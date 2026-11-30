#!r6rs
;;; (techo backup): the imperative shell of `techo backup PATH [--scrub]`
;;; (slice 9a; ADR-0009, amended 2026-11-30). techo.sps calls
;;; backup-command! and exits with what it answers. A straight line, no
;;; table: every step either goes on or ends the run, and every ending
;;; after the copy began removes the copy.
;;;
;;;   1. The source, TECHO_DB_PATH, looked at read-only: refused when it is
;;;      missing (a dangling link too), empty, not Techo's or unreadable.
;;;      A file behind this binary, or not in WAL, is backed up: a backup
;;;      before an upgrade's `migrate` is the main use. A file newer than
;;;      this binary is copied as it is, with a line that says so, but
;;;      `--scrub` refuses it, and a file below version 8, which has no
;;;      search index: both before any file is made.
;;;   2. Refused when PATH is the database's -journal, -wal or -shm (B: by
;;;      name, compared by real directory, beside a link's target, and by
;;;      identity when both are there): SQLite would take the copy as the
;;;      live file's own. Refused when anything else is at PATH, a dangling
;;;      link too (by lstat: Chez's file-exists? follows links), or when
;;;      PATH's directory is not there. A relative PATH's directory is ".".
;;;   3. The copy is made under a name of this run's own beside PATH:
;;;      PATH.<pid>.<16 hex digits>.part. A part another run left is not
;;;      this run's to remove.
;;;   4. VACUUM INTO, on the read-only connection of step 1: one moment of
;;;      the file, beside a running server, no write waiting. The name is a
;;;      bound parameter, so no character of it is SQL. SQLite syncs the
;;;      copy it writes, as synchronous = FULL asks (the spike, by strace).
;;;   5. On the copy, a plain read-write connection of open-techo-db's (not
;;;      the doorway's, which refuses a file not in WAL): a new restore
;;;      mark when it has the `restores` table, so a backup put back by
;;;      hand expires every cursor too (R2); with --scrub, the store's
;;;      rebuild of the search index in one transaction, secure_delete on,
;;;      so no word of a purged node is left in the copy's bytes; the count
;;;      of its live nodes. The copy stays in rollback mode.
;;;   6. Closed, nothing left beside it, the copy gets the name PATH by the
;;;      rename that never replaces ((techo files)): a file that appeared
;;;      at PATH meanwhile, another backup's, refuses it. Then PATH's
;;;      directory is synced: a failed sync removes PATH again.
;;;   7. `backed up to PATH: N nodes, M bytes`.
;;;
;;; Exit status 0 done; 1 refused or failed, a line on standard error, and
;;; no file named PATH. The statements on the node store's tables are its
;;; own, from node-store-statements: none is written here.
;;;
;;; The read-only look at a WAL file that no other connection holds leaves
;;; its -wal and -shm behind, empty (traps.md: a read-only connection that
;;; closes last leaves the -wal). The next read-write close removes them.
(library (techo backup)
  (export backup! backup-command! new-mark write-mark! has-table? remove-copy!)
  (import (rnrs)
          (only (chezscheme) file-directory?)
          (chez-sqlite3)
          (only (techo migrations) latest-version techo-application-id)
          (only (techo db) open-techo-db read-db-facts failure-reason)
          (only (techo node-store) node-store-statements)
          (techo files))

  (define (s+ . xs) (apply string-append xs))
  (define (n->s n) (number->string n))

  ;; store-sql : Symbol -> String     the node store's statement of that name
  (define (store-sql name) (cdr (assq name node-store-statements)))

  ;;; Pieces restore shares

  ;; two63 : Natural
  (define two63 (expt 2 63))

  ;; new-mark : (Natural -> Bytevector) -> Natural
  ;; A restore mark, 1 to 2^63 - 1, from 8 of RANDOM-BYTES's bytes: the
  ;; top bit dropped, and 0, one draw in 2^63, taken as 1.
  (define (new-mark random-bytes)
    (let ((n (bitwise-and (bytevector-u64-ref (random-bytes 8) 0 (endianness big)) (- two63 1))))
      (if (= n 0) 1 n)))

  ;; has-table? : Database String -> Boolean
  ;; Whether the file has a table of that name.
  (define (has-table? db name)
    (= 1 (vector-ref (query-row db "SELECT count(*) FROM sqlite_schema WHERE type = 'table' AND name = ?"
                                name)
                     0)))

  ;; write-mark! : Database (Natural -> Bytevector) -> (U 'written 'no-table)
  ;; A new mark in the file's `restores` row, by the store's statement,
  ;; when it has the table (migration 10); else nothing. Raises what
  ;; SQLite raises.
  (define (write-mark! db random-bytes)
    (if (has-table? db "restores")
        (begin (execute! db (store-sql 'set-restore-mark) (new-mark random-bytes))
               'written)
        'no-table))

  ;; remove-copy! : String -> (U 'done (List 'failed String))
  ;; P, then its -journal, -wal and -shm, each when it is there; the first
  ;; failure is answered.
  (define (remove-copy! p)
    (let loop ((names (list p (s+ p "-journal") (s+ p "-wal") (s+ p "-shm"))))
      (if (null? names)
          'done
          (let ((r (remove-if-present! (car names))))
            (if (eq? r 'done) (loop (cdr names)) r)))))

  ;;; Names

  ;; directory-of : String -> String     "." for a name with no slash
  (define (directory-of path)
    (let loop ((i (- (string-length path) 1)))
      (cond ((< i 0) ".")
            ((char=? (string-ref path i) #\/) (if (= i 0) "/" (substring path 0 i)))
            (else (loop (- i 1))))))

  (define hex-digits "0123456789abcdef")

  ;; temporary-name : String Natural Bytevector -> String
  ;; PATH.<pid>.<the bytes in hex>.part
  (define (temporary-name path pid bytes)
    (s+ path "." (n->s pid) "."
        (apply string-append
               (map (lambda (b) (string (string-ref hex-digits (div b 16)) (string-ref hex-digits (mod b 16))))
                    (bytevector->u8-list bytes)))
        ".part"))

  ;; base-of : String -> String     what follows the last slash
  (define (base-of path)
    (let loop ((i (- (string-length path) 1)))
      (cond ((< i 0) path)
            ((char=? (string-ref path i) #\/) (substring path (+ i 1) (string-length path)))
            (else (loop (- i 1))))))

  ;; real-name : String -> (U String #f)
  ;; P with its directory's real path: the name P has however it is
  ;; written (relative, through a link to its directory); #f when the
  ;; directory cannot be resolved.
  (define (real-name p)
    (let ((dir (real-path (directory-of p))))
      (and dir (s+ (if (string=? dir "/") "" dir) "/" (base-of p)))))

  ;; side-file-of : String String -> (U String #f)
  ;; B: "-journal", "-wal" or "-shm" when PATH is that side file of the
  ;; database at SOURCE, beside its real path (a link's target, where
  ;; SQLite keeps them): by name, compared by real directory, and by
  ;; identity when both are there. A backup there would be taken by
  ;; SQLite as the live file's own: a journal rolled back into it.
  (define (side-file-of source path)
    (let* ((db (or (link-target source) source))
           (db-name (real-name db))
           (path-name (real-name path))
           (path-id (file-identity path)))
      (find (lambda (suf)
              (let ((side-id (file-identity (s+ db suf))))
                (or (and db-name path-name (string=? path-name (s+ db-name suf)))
                    (and (pair? path-id) (number? (car path-id)) (equal? path-id side-id)))))
            '("-journal" "-wal" "-shm"))))

  ;;; The lines

  (define (refused line) (values 1 '() (list line)))

  (define (backed-line path nodes bytes)
    (s+ "backed up to " path ": " (n->s nodes) (if (= nodes 1) " node, " " nodes, ")
        (n->s bytes) " bytes"))

  ;; reason : Any String -> String     what SQLite said of the file at PATH
  (define (reason e path) (failure-reason e path))

  ;;; The command

  ;; Ending : an escape that carries the run's three values. Every step
  ;; after the copy began leaves by `fail`, which removes the copy first.

  ;; backup! : (case-> (String String Boolean (Listof Migration) (Natural -> Bytevector)
  ;;                    Natural (String -> (U 'done (List 'failed String)))
  ;;                    -> (values Natural (Listof String) (Listof String)))
  ;;                   (String String Boolean (Listof Migration) (Natural -> Bytevector)
  ;;                    Natural (String -> (U 'done (List 'failed String)))
  ;;                    (Symbol String -> Any)
  ;;                    -> (values Natural (Listof String) (Listof String))))
  ;; SOURCE (TECHO_DB_PATH) backed up to PATH, scrubbed when SCRUB?: the
  ;; exit status and the lines for standard output and standard error.
  ;; RANDOM-BYTES draws the copy's name and its mark; PID is in its name;
  ;; SYNC! syncs PATH's directory ((techo files)'s sync-directory!). HOOK,
  ;; for the tests, is called with 'copied and the copy's name once the
  ;; copy is made.
  (define backup!
    (case-lambda
      ((source path scrub? ms random-bytes pid sync!)
       (backup! source path scrub? ms random-bytes pid sync! (lambda (stage temp) #f)))
      ((source path scrub? ms random-bytes pid sync! hook)
       (call/cc
        (lambda (return)
          (define (stop status out err) (return status out err))
          (look-at-source source path scrub? (latest-version ms) random-bytes pid sync! hook stop))))))

  ;; look-at-source : ... (Natural List List -> !) -> (values ...)
  ;; Steps 1 and 2, then the copy, on the source's read-only connection,
  ;; which is closed on every way out.
  (define (look-at-source source path scrub? latest random-bytes pid sync! hook stop)
    (define (refuse line) (stop 1 '() (list line)))
    (let ((id (file-identity source)))
      (cond ((or (not id) (eq? (car id) 'dangling))
             (refuse "the database file is missing: nothing to back up"))
            ((eq? (car id) 'failed) (refuse (s+ "cannot read the database: " (cadr id))))
            ((eqv? (file-size source) 0) (refuse "the database file is empty: nothing to back up"))))
    (let ((side (side-file-of source path)))
      (when side
        (refuse (s+ path " is the database's own " side " file: back up to another PATH"))))
    (let ((db (guard (e (#t (refuse (s+ "cannot read the database: " (reason e source)))))
                (open-techo-db source 'read-only))))
      (dynamic-wind
        (lambda () #f)
        (lambda ()
          (let* ((facts (guard (e (#t (refuse (s+ "cannot read the database: " (reason e source)))))
                          (read-db-facts db)))
                 (version (cadr facts))
                 (notes (if (> version latest)
                            (list (s+ "the database is at version " (n->s version) ", newer than this binary's "
                                      (n->s latest) ": it is copied as it is"))
                            '())))
            (cond ((not (= (car facts) techo-application-id))
                   (refuse "not Techo's database: nothing to back up"))
                  ((and scrub? (> version latest))
                   (refuse (s+ "the database is at version " (n->s version) ", newer than this binary's "
                               (n->s latest) ": --scrub needs a techo that knows it")))
                  ((and scrub? (< version 8))
                   (refuse (s+ "the database is at version " (n->s version)
                               ": --scrub needs version 8 or later"))))
            (let ((there (file-identity path)) (dir (directory-of path)))
              (cond ((and (pair? there) (eq? (car there) 'failed))
                     (refuse (s+ "cannot look at " path ": " (cadr there))))
                    (there (refuse (s+ path " is already there: backup never replaces a file")))
                    ((not (file-directory? dir)) (refuse (s+ "the directory " dir " does not exist"))))
              (copy-and-place db source path dir scrub? random-bytes pid sync! hook notes stop))))
        (lambda () (guard (e (#t #f)) (close-database! db))))))

  ;; copy-and-place : ... -> !
  ;; Steps 3 to 7. Every failure removes the copy and its side files, and
  ;; so does a raise: the copy has the name PATH only once it is whole.
  (define (copy-and-place db source path dir scrub? random-bytes pid sync! hook notes stop)
    (let ((temp (temporary-name path pid (random-bytes 8)))
          (placed? #f))
      (define (fail line) (remove-copy! temp) (stop 1 '() (list line)))
      (dynamic-wind
        (lambda () #f)
        (lambda ()
          (guard (e (#t (fail (s+ "cannot copy the database to " temp ": " (reason e source)))))
            (execute! db "VACUUM INTO ?" temp))
          (guard (e (#t (fail (s+ "cannot copy the database to " temp ": " (reason e source)))))
            (close-database! db))
          (hook 'copied temp)
          (let ((nodes (finish-copy temp scrub? random-bytes)))
            (when (string? nodes) (fail nodes))
            (for-each (lambda (side)
                        (when (file-identity (s+ temp side))
                          (fail (s+ "the copy " temp " has a " side " beside it: it is not whole"))))
                      '("-journal" "-wal"))
            (let ((r (rename-no-replace! temp path)))
              (unless (eq? r 'done)
                (fail (s+ "cannot give the copy the name " path ": " (cadr r)))))
            (set! placed? #t)
            (let ((r (sync! dir)))
              (unless (eq? r 'done)
                (remove-if-present! path)
                (stop 1 '() (list (s+ "cannot sync the directory " dir ": " (cadr r) ": " path " was removed")))))
            (stop 0 (append notes (list (backed-line path nodes (or (file-size path) 0)))) '())))
        (lambda () (unless placed? (remove-copy! temp))))))

  ;; finish-copy : String Boolean (Natural -> Bytevector) -> (U Natural String)
  ;; Step 5 on the copy TEMP, a connection of its own: the mark, the scrub
  ;; when asked, and the count of live nodes, which it answers; or the
  ;; line of the step that failed. The connection is closed on every way
  ;; out, before anything removes the copy; a failure of the close itself
  ;; is not raised over the step's.
  (define (finish-copy temp scrub? random-bytes)
    (call/cc
     (lambda (return)
       (let ((db (guard (e (#t (return (s+ "cannot open the copy " temp ": " (reason e temp)))))
                   (open-techo-db temp 'read-write))))
         (let ((count
                (dynamic-wind
                  (lambda () #f)
                  (lambda ()
                    (call/cc
                     (lambda (failed)
                       (guard (e (#t (failed (s+ "cannot write a new restore mark in " temp ": " (reason e temp)))))
                         (write-mark! db random-bytes))
                       (when scrub?
                         (guard (e (#t (guard (e2 (#t #f)) (execute! db "ROLLBACK"))
                                       (failed (s+ "cannot rebuild the search index in " temp ": "
                                                   (reason e temp)))))
                           (execute! db "BEGIN IMMEDIATE")
                           (execute! db (store-sql 'rebuild-index))
                           (execute! db "COMMIT")))
                       (guard (e (#t (failed (s+ "cannot count the nodes in " temp ": " (reason e temp)))))
                         (if (has-table? db "nodes")
                             (vector-ref (query-row db (store-sql 'live-nodes)) 0)
                             0)))))
                  (lambda () (guard (e (#t #f)) (close-database! db))))))
           count)))))

  ;; backup-command! : String String Boolean (Listof Migration) (Natural -> Bytevector)
  ;;                   Natural (String -> (U 'done (List 'failed String))) -> Natural
  ;; backup!, its lines printed: standard output's as they are, standard
  ;; error's after "techo: ", each one write. Answers the status.
  (define (backup-command! source path scrub? ms random-bytes pid sync!)
    (let-values (((status out err) (backup! source path scrub? ms random-bytes pid sync!)))
      (for-each (lambda (l) (say! (current-output-port) (s+ l "\n"))) out)
      (for-each (lambda (l) (say! (current-error-port) (s+ "techo: " l "\n"))) err)
      status))

  ;; say! : TextualOutputPort String -> Void      written and flushed at once
  (define (say! port text)
    (put-string port text)
    (flush-output-port port))
)

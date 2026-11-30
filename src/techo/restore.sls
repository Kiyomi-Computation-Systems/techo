#!r6rs
;;; (techo restore): the imperative shell of `techo restore FILE` (slice
;;; 9a; ADR-0007, ADR-0009 and ADR-0012, amended 2026-11-30). techo.sps
;;; calls restore-command! and exits with what it answers.
;;;
;;; It decides nothing. (techo restore-steps) holds the table; its header
;;; is this library's contract. The loop starts the table, performs the
;;; command each state names, one at a time, answers with what happened,
;;; raw, and steps, until the table has ended; then it prints the Result.
;;; Every line the person reads is the table's.
;;;
;;; What the shell guarantees, command by command:
;;;   look            nothing opened with SQLite, nothing changed: lstat
;;;                   and stat of nine names ((techo files)'s
;;;                   file-identity), the live file's first 100 bytes, and
;;;                   the names in its directory with the set-aside prefix
;;;   inspect-backup  FILE is never written, nor anything made beside it:
;;;                   a FILE in WAL is opened immutable (SQLite's read-only
;;;                   open of a WAL file makes a -wal and -shm and leaves
;;;                   them: traps.md), and a FILE with a -wal beside it,
;;;                   whose content the main file may not hold, is refused
;;;   probe           a dangling link at live cannot be opened; a live
;;;                   file this process may not write answers
;;;                   read-only before SQLite opens it (it would open
;;;                   read-only in silence, and every lock would be free);
;;;                   then the doorway's write check, in a transaction
;;;                   rolled back; then the exclusive lock, in exclusive
;;;                   locking mode, which an idle server's connection
;;;                   refuses too (a plain BEGIN EXCLUSIVE does not), and
;;;                   which folds a leftover -wal and rolls back a hot
;;;                   journal; closed; then the side names looked at
;;;   inspect-part    the part opened read-only, closed, and the -wal and
;;;                   -shm that open made removed: no -wal is left by the
;;;                   inspection itself
;;;   copy            refuses a part that is there; VACUUM INTO on a
;;;                   read-only connection to FILE, opened as
;;;                   inspect-backup opens it, synchronous FULL, so SQLite
;;;                   syncs the part
;;;   mark            a new mark, 1 to 2^63 - 1, by the store's statement,
;;;                   from chez-sodium's bytes, when the part has the table
;;;   set-wal         journal_mode = WAL on a read-write connection, whose
;;;                   close removes the -wal
;;;   rename          (techo files)'s rename that never replaces
;;;   sync-directory  the procedure given, (techo files)'s sync-directory!
;;; No command raises: each failure is the answer its kind takes. The set-
;;; aside stamp is the run's UTC time to the millisecond.
(library (techo restore)
  (export restore! restore-command! restore-stamp)
  (import (rnrs)
          (only (chezscheme) current-directory make-time time-utc->date date-year date-month
                date-day date-hour date-minute date-second)
          (chez-sqlite3)
          (only (techo migrations) latest-version)
          (only (techo db) open-techo-db busy-timeout-ms failure-reason)
          (only (techo backup) write-mark! remove-copy!)
          (techo files)
          (techo restore-steps))

  (define (s+ . xs) (apply string-append xs))

  ;;; The stamp

  ;; pad : Natural Natural -> String     N in decimal, zeros before it to WIDTH
  (define (pad width n)
    (let ((s (number->string n)))
      (if (< (string-length s) width) (s+ (make-string (- width (string-length s)) #\0) s) s)))

  ;; restore-stamp : Natural -> String
  ;; MS, milliseconds since 1970, as UTC to the millisecond:
  ;; YYYYMMDDTHHMMSS.mmmZ. No slash and no colon: it ends a file's name.
  (define (restore-stamp ms)
    (let ((d (time-utc->date (make-time 'time-utc (* 1000000 (mod ms 1000)) (div ms 1000)) 0)))
      (s+ (pad 4 (date-year d)) (pad 2 (date-month d)) (pad 2 (date-day d)) "T"
          (pad 2 (date-hour d)) (pad 2 (date-minute d)) (pad 2 (date-second d))
          "." (pad 3 (mod ms 1000)) "Z")))

  ;;; Small things

  ;; there? : String -> Boolean     anything at the name, a dangling link too
  (define (there? p) (and (file-identity p) #t))

  ;; directory-of : String -> String
  (define (directory-of path)
    (let loop ((i (- (string-length path) 1)))
      (cond ((< i 0) ".")
            ((char=? (string-ref path i) #\/) (if (= i 0) "/" (substring path 0 i)))
            (else (loop (- i 1))))))

  ;; base-of : String -> String     what follows the last slash
  (define (base-of path)
    (let loop ((i (- (string-length path) 1)))
      (cond ((< i 0) path)
            ((char=? (string-ref path i) #\/) (substring path (+ i 1) (string-length path)))
            (else (loop (- i 1))))))

  ;; join : String String -> String
  (define (join dir name)
    (if (and (> (string-length dir) 0) (char=? (string-ref dir (- (string-length dir) 1)) #\/))
        (s+ dir name)
        (s+ dir "/" name)))

  ;; sqlite-text : Any String -> String     what SQLite said, of the file at PATH
  (define (sqlite-text e path) (failure-reason e path))

  ;; with-connection : Database (Database -> A) -> A     closed on every way out
  (define (with-connection db proc)
    (dynamic-wind
      (lambda () #f)
      (lambda () (proc db))
      (lambda () (guard (e (#t #f)) (close-database! db)))))

  ;; first-text : Database String -> String     the first row's first column, as text
  (define (first-text db sql)
    (let ((row (query-row db sql)))
      (if (and row (string? (vector-ref row 0))) (vector-ref row 0) "no answer")))

  (define (pragma-integer db name)
    (vector-ref (query-row db (s+ "PRAGMA " name)) 0))

  ;;; FILE, opened without writing beside it

  ;; absolute : String -> String     a relative name from the current directory
  (define (absolute p)
    (if (and (> (string-length p) 0) (char=? (string-ref p 0) #\/)) p (join (current-directory) p)))

  ;; uri-path : String -> String     % ? # escaped: a URI's path takes the rest
  (define (uri-path p)
    (apply string-append
           (map (lambda (c)
                  (case c
                    ((#\%) "%25") ((#\?) "%3f") ((#\#) "%23")
                    (else (string c))))
                (string->list p))))

  ;; wal-header? : String -> Boolean     the file's header says WAL (bytes 18 and 19 are 2)
  (define (wal-header? p)
    (let ((h (read-head p 20)))
      (and h (= (bytevector-length h) 20) (= (bytevector-u8-ref h 18) 2) (= (bytevector-u8-ref h 19) 2))))

  ;; open-backup : String -> (U Database (List 'failed String))
  ;; FILE read-only, nothing made beside it: refused when a -wal is beside
  ;; it; opened immutable when its header says WAL (no -wal or -shm made,
  ;; none read: there is none); else read-only as open-techo-db opens.
  ;; Either way synchronous is FULL, which VACUUM INTO's output takes.
  (define (open-backup file)
    (cond ((there? (s+ file "-wal"))
           (list 'failed (s+ file "-wal is beside it: restore a file techo backup made")))
          ((wal-header? file)
           (open-database (s+ "file://" (uri-path (absolute file)) "?immutable=1") 'read-only 'uri
                          (list (cons 'busy-timeout busy-timeout-ms) (cons 'synchronous 'full)
                                (cons 'foreign-keys #t))))
          (else (open-techo-db file 'read-only))))

  ;;; The commands

  ;; look : (List String ...) -> Event
  (define (look file live live-wal live-shm live-journal part part-journal part-wal part-shm prefix)
    (let ((ids (map file-identity (list file live live-wal live-shm live-journal
                                        part part-journal part-wal part-shm))))
      (cond ((find (lambda (id) (and (pair? id) (eq? (car id) 'failed))) ids)
             => (lambda (f) (list 'failed (cadr f))))
            (else
             (let* ((dir (directory-of prefix))
                    (names (names-with-prefix dir (base-of prefix))))
               (if (and (pair? names) (eq? (car names) 'failed))
                   (list 'failed (cadr names))
                   (let loop ((ns names) (acc '()))
                     (if (null? ns)
                         (list 'seen ids (live-header live) (reverse acc))
                         (let* ((name (join dir (car ns))) (id (file-identity name)))
                           (cond ((not id) (loop (cdr ns) acc))
                                 ((eq? (car id) 'failed) (list 'failed (cadr id)))
                                 (else (loop (cdr ns) (cons (cons name id) acc)))))))))))))

  (define sqlite-magic (string->utf8 "SQLite format 3\x0;"))

  ;; live-header : String -> (U #f (List Natural Natural Natural))
  ;; From the first 100 bytes, when they begin as SQLite's: the
  ;; application id, the version and the page count, unsigned big-endian
  ;; 32-bit integers at 68, 60 and 28.
  (define (live-header live)
    (let ((h (read-head live 100)))
      (and h (= (bytevector-length h) 100)
           (let loop ((i 0))
             (or (= i 16)
                 (and (= (bytevector-u8-ref h i) (bytevector-u8-ref sqlite-magic i)) (loop (+ i 1)))))
           (list (bytevector-u32-ref h 68 (endianness big))
                 (bytevector-u32-ref h 60 (endianness big))
                 (bytevector-u32-ref h 28 (endianness big))))))

  ;; inspect-backup : String -> Event
  (define (inspect-backup file)
    (guard (e (#t (list 'failed (sqlite-text e file))))
      (let ((db (open-backup file)))
        (if (pair? db)
            db
            (with-connection db
              (lambda (db)
                (list 'read (pragma-integer db "application_id") (pragma-integer db "user_version")
                      (first-text db "PRAGMA quick_check"))))))))

  ;; not-a-database? : Any -> Boolean
  (define (not-a-database? e) (and (sqlite-error? e) (eq? (sqlite-error-code e) 'notadb)))

  ;; probe : String String String String -> Event
  (define (probe live live-wal live-shm live-journal)
    (define (sides kind) (list kind (there? live-wal) (there? live-shm) (there? live-journal)))
    (call/cc
     (lambda (answer)
       (define (classify e)
         (answer (cond ((sqlite-busy? e) (list 'busy (sqlite-text e live)))
                       ((sqlite-read-only? e) '(read-only))
                       ((not-a-database? e) (sides 'not-a-database))
                       (else (list 'cannot-open (sqlite-text e live))))))
       (cond ((not (file-identity live)) '(gone))
             ((eq? (car (file-identity live)) 'dangling) '(cannot-open "it is a link to nothing"))
             ((not (may-write? live)) '(read-only))
             (else
              (let ((db (guard (e (#t (classify e))) (open-techo-db live 'read-write 0))))
                (dynamic-wind
                  (lambda () #f)
                  (lambda ()
                    ;; The doorway's write check: SQLite's read-write open
                    ;; of a file it may not write is read-only in silence.
                    (guard (e (#t (guard (e2 (#t #f)) (execute! db "ROLLBACK")) (classify e)))
                      (execute! db "BEGIN IMMEDIATE")
                      (let ((v (vector-ref (query-row db "PRAGMA user_version") 0)))
                        (execute! db (s+ "PRAGMA user_version = " (number->string v))))
                      (execute! db "ROLLBACK"))
                    ;; The exclusive lock: refused while any other
                    ;; connection holds the file, an idle one too.
                    (guard (e (#t (guard (e2 (#t #f)) (execute! db "ROLLBACK")) (classify e)))
                      (query-row db "PRAGMA locking_mode = EXCLUSIVE")
                      (execute! db "BEGIN EXCLUSIVE")
                      (query-row db "SELECT count(*) FROM sqlite_schema")
                      (execute! db "ROLLBACK")))
                  (lambda () (guard (e (#t #f)) (close-database! db))))
                (sides 'held)))))))

  ;; inspect-part : String String String -> Event
  (define (inspect-part part part-journal part-wal)
    (let* ((part-shm (s+ part "-shm"))
           (wal-before (there? part-wal))
           (shm-before (there? part-shm))
           (r (guard (e (#t (list 'failed (sqlite-text e part))))
                (with-connection (open-techo-db part 'read-only)
                  (lambda (db)
                    (list 'read
                          (string->symbol (string-downcase (first-text db "PRAGMA journal_mode")))
                          (pragma-integer db "application_id") (pragma-integer db "user_version")
                          (first-text db "PRAGMA quick_check")))))))
      ;; The read-only open made these; the part is this run's own.
      (unless wal-before (remove-if-present! part-wal))
      (unless shm-before (remove-if-present! part-shm))
      (if (eq? (car r) 'failed)
          r
          (append r (list (there? part-journal) (there? part-wal))))))

  ;; done-or : (U 'done (List 'failed String)) -> Event
  (define (done-or r) (if (eq? r 'done) '(done) r))

  ;; remove-all : (Listof String) -> Event     each name in order; the first failure
  (define (remove-all names)
    (if (null? names)
        '(done)
        (let ((r (remove-if-present! (car names))))
          (if (eq? r 'done) (remove-all (cdr names)) r))))

  ;; copy : String String -> Event
  (define (copy file part)
    (if (there? part)
        (list 'failed (s+ part " is already there"))
        (guard (e (#t (list 'failed (sqlite-text e file))))
          (let ((db (open-backup file)))
            (if (pair? db)
                db
                (with-connection db
                  (lambda (db) (execute! db "VACUUM INTO ?" part) '(done))))))))

  ;; mark : String (Natural -> Bytevector) -> Event
  (define (mark part random-bytes)
    (guard (e (#t (list 'failed (sqlite-text e part))))
      (with-connection (open-techo-db part 'read-write)
        (lambda (db) (list (write-mark! db random-bytes))))))

  ;; set-wal : String -> Event
  (define (set-wal part)
    (guard (e (#t (list 'failed (sqlite-text e part))))
      (with-connection (open-techo-db part 'read-write)
        (lambda (db)
          (let ((mode (first-text db "PRAGMA journal_mode = WAL")))
            (if (string=? (string-downcase mode) "wal")
                '(done)
                (list 'failed (s+ "the journal mode is " mode ", not wal"))))))))

  ;; perform : Command (Natural -> Bytevector) (String -> SyncAnswer) -> Event
  ;; The command done, its answer raw. A raise none of the above expects
  ;; is the answer its kind takes for a failure.
  (define (perform cmd random-bytes sync!)
    (let ((kind (car cmd)) (args (cdr cmd)))
      (guard (e (#t (let ((text (sqlite-text e "")))
                      (if (eq? kind 'probe) (list 'cannot-open text) (list 'failed text)))))
        (case kind
          ((look) (apply look args))
          ((inspect-backup) (inspect-backup (car args)))
          ((probe) (apply probe args))
          ((inspect-part) (apply inspect-part args))
          ((remove) (remove-all args))
          ((copy) (copy (car args) (cadr args)))
          ((mark) (mark (car args) random-bytes))
          ((set-wal) (set-wal (car args)))
          ((rename) (done-or (rename-no-replace! (car args) (cadr args))))
          ((sync-directory) (done-or (sync! (car args))))
          (else (assertion-violation 'restore! "not a command" cmd))))))

  ;;; The command

  ;; restore! : (case-> (String String (Listof Migration) (-> Natural) (Natural -> Bytevector)
  ;;                     (String -> (U 'done (List 'failed String)))
  ;;                     -> (values Natural (Listof String) (Listof String)))
  ;;                    (String String (Listof Migration) (-> Natural) (Natural -> Bytevector)
  ;;                     (String -> (U 'done (List 'failed String))) (Command Event -> Any)
  ;;                     -> (values Natural (Listof String) (Listof String))))
  ;; FILE put at LIVE (TECHO_DB_PATH: absolute, no trailing slash) by the
  ;; restore table, MIGRATIONS' latest version this binary's: the exit
  ;; status, the lines for standard output and for standard error. NOW-MS
  ;; is the wall clock (milliseconds since 1970, UTC), read once, for the
  ;; set-aside stamp; RANDOM-BYTES draws the mark; SYNC! syncs the live
  ;; file's directory. OBSERVER, for the tests, is called with each
  ;; command and its answer once it is performed.
  (define restore!
    (case-lambda
      ((file live ms now-ms random-bytes sync!)
       (restore! file live ms now-ms random-bytes sync! (lambda (cmd e) #f)))
      ((file live ms now-ms random-bytes sync! observer)
       (let loop ((s (restore-start (list file live (latest-version ms) (restore-stamp (now-ms))))))
         (if (restore-ended? s)
             (let ((result (restore-result s)))
               (values (car result) (cadr result) (caddr result)))
             (let* ((cmd (restore-command s))
                    (e (perform cmd random-bytes sync!)))
               (observer cmd e)
               (let-values (((next next-cmd) (restore-step s e)))
                 (loop next))))))))

  ;; restore-command! : String String (Listof Migration) (-> Natural) (Natural -> Bytevector)
  ;;                    (String -> (U 'done (List 'failed String))) -> Natural
  ;; restore!, its lines printed: standard output's as they are, standard
  ;; error's after "techo: ", each one write. Answers the status.
  (define (restore-command! file live ms now-ms random-bytes sync!)
    (let-values (((status out err) (restore! file live ms now-ms random-bytes sync!)))
      (for-each (lambda (l) (say! (current-output-port) (s+ l "\n"))) out)
      (for-each (lambda (l) (say! (current-error-port) (s+ "techo: " l "\n"))) err)
      status))

  ;; say! : TextualOutputPort String -> Void      written and flushed at once
  (define (say! port text)
    (put-string port text)
    (flush-output-port port))
)

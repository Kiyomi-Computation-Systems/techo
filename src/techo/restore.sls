#!r6rs
;;; (techo restore): the imperative shell of `techo restore FILE` (slice
;;; 9a; ADR-0007, ADR-0009 and ADR-0012, amended 2026-11-30; the fix round
;;; after the build review). techo.sps calls restore-command! and exits
;;; with what it answers.
;;;
;;; It decides nothing. (techo restore-steps) holds the table; its header
;;; is this library's contract. Before the table starts, the shell
;;; resolves TECHO_DB_PATH once: when it is a symbolic link to a file, the
;;; run works beside the link's target, by its real path (V1), and the
;;; table is told the link to name it. It makes the run's own copy name,
;;; <live>.<pid>.<16 hex digits>.part, and the set-aside stamp. The loop
;;; then starts the table, performs the command each state names, one at a
;;; time, answers with what happened, raw, and steps, until the table has
;;; ended; then it prints the Result. Every line the person reads is the
;;; table's.
;;;
;;; What the shell holds, and lets go of: the directory's lock, from the
;;; lock command to the run's end; the held connection, from the hold to
;;; the release. On the way out, by any way, a raise too, it closes a held
;;; connection still open and then lets go of the lock (dynamic-wind). The
;;; table releases before it places, so this close never follows the
;;; placing but after a raise; and a close then removes nothing by name, as
;;; SQLite sees its file has moved (measured).
;;;
;;; What the hold keeps out, and what it does not (F1, measured on 3.45.1
;;; and 3.53.1): every connection that takes a lock on the live file, or
;;; has one, is refused while the hold is on. A program that opened the
;;; file without reading it holds no lock (sqlite3_open takes none: an idle
;;; sqlite3 shell, a script waiting on its busy timeout); once the hold is
;;; let go it reaches the old file, aside by then, and writes its frames by
;;; name to <live>-wal, beside the restored copy. The scan looks for such
;;; programs through /proc and refuses the run when it finds one. It cannot
;;; see one that opens the file after it, nor another user's process when
;;; restore does not run as root, nor a process in another pid namespace
;;; (the host, another container). Restore's precondition stays: no other
;;; program has the database open. techo's own commands are kept out by
;;; the run lock.
;;;
;;; What the shell guarantees, command by command:
;;;   lock            (techo files)'s lock-directory!, exclusive, or the
;;;                   lock hook's answer
;;;   look            nothing opened with SQLite, nothing changed: lstat
;;;                   and stat of nine names ((techo files)'s
;;;                   file-identity), the live file's first 100 bytes, the
;;;                   names in its directory beginning <live>., and the live
;;;                   file's mode, owner and group (file-status)
;;;   inspect-backup  FILE is never written, nor anything made beside it:
;;;                   a FILE in WAL is opened immutable (SQLite's read-only
;;;                   open of a WAL file makes a -wal and -shm and leaves
;;;                   them: traps.md), and a FILE with a -wal beside it,
;;;                   whose content the main file may not hold, is refused
;;;   probe           a dangling link at live cannot be opened; a live
;;;                   file this process may not write answers read-only
;;;                   file, and one in a directory it may not write
;;;                   read-only directory, before SQLite opens it (it would
;;;                   open read-only in silence, and every lock would be
;;;                   free); then the doorway's write check, in a
;;;                   transaction rolled back; then the exclusive lock, in
;;;                   exclusive locking mode, which an idle server's
;;;                   connection refuses too (a plain BEGIN EXCLUSIVE does
;;;                   not), and which folds a leftover -wal and rolls back a
;;;                   hot journal; closed; then the side names looked at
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
;;;   own             chown (the change-owner hook) when the effective user
;;;                   is root or the part's owner and group differ from the
;;;                   old file's; then chmod
;;;   hold            as probe, the locking mode set before the first read,
;;;                   then wal_checkpoint(TRUNCATE); the connection kept
;;;                   open; the live file's identity by stat (the
;;;                   hold-identity hook), and (gone), the connection
;;;                   closed, when the stat finds nothing (F6). Nothing
;;;                   opens the live file by another way while it is held:
;;;                   closing any descriptor of it would drop this
;;;                   process's POSIX locks on it (traps.md)
;;;   scan            scan-processes (or the scan hook): /proc and each
;;;                   process's fd directory listed, each fd stat'ed, never
;;;                   opened; a raise answers unseen
;;;   move-sides      each pair whose first name is there, by the rename
;;;                   that never replaces
;;;   rename          (techo files)'s rename that never replaces; a failure
;;;                   with something at the new name answers taken
;;;   release         the held connection closed (kept, to be closed on the
;;;                   way out, when its close raises); then the four names
;;;                   looked at by lstat
;;;   sync-directory  the procedure given, (techo files)'s sync-directory!
;;; No command raises: each failure is the answer its kind takes. The set-
;;; aside stamp is the run's UTC time to the millisecond, by arithmetic on
;;; the milliseconds: no time zone is read (D).
(library (techo restore)
  (export restore! restore-command! restore-stamp scan-processes)
  (import (rnrs)
          (only (chezscheme) current-directory)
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

  ;; civil : Integer -> (values Integer Natural Natural)
  ;; The proleptic Gregorian year, month and day of DAYS since 1970-01-01
  ;; (Howard Hinnant's days-to-civil, eras of 400 years).
  (define (civil days)
    (let* ((z (+ days 719468))
           (era (div z 146097))
           (doe (- z (* era 146097)))
           (yoe (div (- (+ (- doe (div doe 1460)) (div doe 36524)) (div doe 146096)) 365))
           (doy (- doe (- (+ (* 365 yoe) (div yoe 4)) (div yoe 100))))
           (mp (div (+ (* 5 doy) 2) 153))
           (d (+ (- doy (div (+ (* 153 mp) 2) 5)) 1))
           (m (if (< mp 10) (+ mp 3) (- mp 9)))
           (y (+ yoe (* era 400))))
      (values (if (<= m 2) (+ y 1) y) m d)))

  ;; restore-stamp : Natural -> String
  ;; MS, milliseconds since 1970, as UTC to the millisecond:
  ;; YYYYMMDDTHHMMSS.mmmZ. No slash and no colon: it ends a file's name.
  ;; Arithmetic on MS alone: no call that reads a time zone.
  (define (restore-stamp ms)
    (let* ((secs (div ms 1000)) (sod (mod secs 86400)))
      (let-values (((y m d) (civil (div secs 86400))))
        (s+ (pad 4 y) (pad 2 m) (pad 2 d) "T"
            (pad 2 (div sod 3600)) (pad 2 (div (mod sod 3600) 60)) (pad 2 (mod sod 60))
            "." (pad 3 (mod ms 1000)) "Z"))))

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

  (define hex-digits "0123456789abcdef")

  ;; hex : Bytevector -> String
  (define (hex bytes)
    (apply string-append
           (map (lambda (b) (string (string-ref hex-digits (div b 16)) (string-ref hex-digits (mod b 16))))
                (bytevector->u8-list bytes))))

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
                    (names (names-with-prefix dir (base-of prefix)))
                    (live-id (cadr ids))
                    (owner (if (or (not live-id) (eq? (car live-id) 'dangling)) #f (file-status live))))
               (cond ((and (pair? names) (eq? (car names) 'failed)) (list 'failed (cadr names)))
                     ((and (pair? owner) (eq? (car owner) 'failed)) (list 'failed (cadr owner)))
                     ((and live-id (not (eq? (car live-id) 'dangling)) (not owner))
                      (list 'failed (s+ live " went away while restore looked at it")))
                     (else
                      (let loop ((ns names) (acc '()))
                        (if (null? ns)
                            (list 'seen ids (live-header live) (reverse acc) owner)
                            (let* ((name (join dir (car ns))) (id (file-identity name)))
                              (cond ((not id) (loop (cdr ns) acc))
                                    ((eq? (car id) 'failed) (list 'failed (cadr id)))
                                    (else (loop (cdr ns) (cons (cons name id) acc))))))))))))))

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

  ;; writable : String -> (U #f Event)
  ;; read-only for the live file this process may not write, or (the file
  ;; writable) for its directory; else #f. Before SQLite opens it: SQLite
  ;; would open it read-only in silence, and every lock would be free.
  (define (writable live)
    (cond ((not (may-write? live)) '(read-only file))
          ((not (may-write? (directory-of live))) '(read-only directory))
          (else #f)))

  ;; probe : String String String String -> Event
  (define (probe live live-wal live-shm live-journal)
    (define (sides kind) (list kind (there? live-wal) (there? live-shm) (there? live-journal)))
    (call/cc
     (lambda (answer)
       (define (classify e)
         (answer (cond ((sqlite-busy? e) (list 'busy (sqlite-text e live)))
                       ((sqlite-read-only? e) '(read-only file))
                       ((not-a-database? e) (sides 'not-a-database))
                       (else (list 'cannot-open (sqlite-text e live))))))
       (cond ((not (file-identity live)) '(gone))
             ((eq? (car (file-identity live)) 'dangling) '(cannot-open "it is a link to nothing"))
             ((writable live) => (lambda (r) r))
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

  ;; hold : String (Database -> Void) (String -> Identity) -> Event
  ;; The second probe, which keeps its connection: KEEP! is given it once
  ;; the exclusive lock is held and the -wal folded, and IDENTITY-OF (the
  ;; stat of the live file) finds a file there. On every other way out the
  ;; connection is closed here: (gone) when the stat finds nothing (F6).
  (define (hold live keep! identity-of)
    (call/cc
     (lambda (answer)
       (define (classify e)
         (answer (cond ((sqlite-busy? e) (list 'busy (sqlite-text e live)))
                       ((sqlite-read-only? e) '(read-only file))
                       ((not-a-database? e)
                        (let ((id (identity-of live))) (if id (list 'not-a-database id) '(gone))))
                       (else (list 'cannot-open (sqlite-text e live))))))
       (cond ((not (file-identity live)) '(gone))
             ((eq? (car (file-identity live)) 'dangling) '(cannot-open "it is a link to nothing"))
             ((writable live) => (lambda (r) r))
             (else
              (let ((db (guard (e (#t (classify e))) (open-techo-db live 'read-write 0)))
                    (kept #f))
                (dynamic-wind
                  (lambda () #f)
                  (lambda ()
                    (guard (e (#t (guard (e2 (#t #f)) (execute! db "ROLLBACK")) (classify e)))
                      ;; Before the first read: the lock, once taken, is
                      ;; never let go until the connection closes.
                      (query-row db "PRAGMA locking_mode = EXCLUSIVE")
                      (execute! db "BEGIN IMMEDIATE")
                      (let ((v (vector-ref (query-row db "PRAGMA user_version") 0)))
                        (execute! db (s+ "PRAGMA user_version = " (number->string v))))
                      (execute! db "ROLLBACK")
                      (execute! db "BEGIN EXCLUSIVE")
                      (query-row db "SELECT count(*) FROM sqlite_schema")
                      (execute! db "ROLLBACK")
                      ;; Every frame of a -wal into the main file, the -wal
                      ;; left empty: a kill while the side files move parts
                      ;; no write from its file.
                      (let ((row (query-row db "PRAGMA wal_checkpoint(TRUNCATE)")))
                        (unless (eqv? (vector-ref row 0) 0)
                          (answer (list 'busy "the -wal could not be folded into the file")))))
                    (let ((id (identity-of live)))
                      (if (not id)
                          '(gone)
                          (begin (keep! db) (set! kept #t) (list 'held id)))))
                  (lambda () (unless kept (guard (e (#t #f)) (close-database! db)))))))))))

  ;; digits->natural : String -> (U Natural #f)     a name that is all digits, as a number
  (define (digits->natural name)
    (and (> (string-length name) 0)
         (for-all (lambda (c) (and (char<=? #\0 c) (char<=? c #\9))) (string->list name))
         (string->number name)))

  ;; listing-failed? : Any -> Boolean     names-with-prefix's (failed TEXT)
  (define (listing-failed? names) (and (pair? names) (eq? (car names) 'failed)))

  ;; scan-processes : Identity -> Event
  ;; F1 (the owner's ruling, 2026-11-30): every other process that has the
  ;; file of IDENTITY open. For each name in /proc that is all digits and
  ;; not this process's id, each name in /proc/PID/fd by stat (file-
  ;; identity: lstat, then stat, which follows the link to the open file;
  ;; nothing is opened or read, so the hold's POSIX locks stand). A
  ;; process whose fd directory cannot be listed, or an fd that cannot be
  ;; stat'ed, is skipped in silence (another user's, or one that ended).
  ;; (clear); (open pid ...), ascending; (unseen reason) when /proc cannot
  ;; be listed or does not list this process.
  (define (scan-processes identity)
    (let ((names (names-with-prefix "/proc" "")))
      (if (listing-failed? names)
          (list 'unseen (cadr names))
          (let ((me (process-id))
                (pids (list-sort < (filter (lambda (n) n) (map digits->natural names)))))
            (if (not (memv me pids))
                (list 'unseen "/proc does not list this process")
                (let ((open (filter (lambda (pid) (and (not (= pid me)) (has-open? pid identity))) pids)))
                  (if (null? open) '(clear) (cons 'open open))))))))

  ;; has-open? : Natural Identity -> Boolean     /proc/PID/fd names the file of IDENTITY
  (define (has-open? pid identity)
    (let* ((dir (s+ "/proc/" (number->string pid) "/fd"))
           (fds (names-with-prefix dir "")))
      (and (not (listing-failed? fds))
           (exists (lambda (fd) (equal? (file-identity (s+ dir "/" fd)) identity)) fds))))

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

  ;; own : String Natural Natural Natural (String Natural Natural -> Answer) (-> Natural) -> Event
  ;; V3: the owner and group, when root or when they differ; then the mode.
  (define (own part mode uid gid change-owner! euid)
    (let* ((st (file-status part))
           (same? (and (pair? st) (number? (car st)) (= (cadr st) uid) (= (caddr st) gid)))
           (owned (if (or (= (euid) 0) (not same?)) (change-owner! part uid gid) 'done))
           (moded (change-mode! part mode)))
      (cond ((not (eq? moded 'done)) moded)
            ((not (eq? owned 'done)) (list 'not-owner (cadr owned)))
            (else '(done)))))

  ;; move-sides : (Listof String) -> Event     from, to, from, to...: each FROM there renamed
  (define (move-sides pairs)
    (cond ((null? pairs) '(done))
          ((not (there? (car pairs))) (move-sides (cddr pairs)))
          (else (let ((r (rename-no-replace! (car pairs) (cadr pairs))))
                  (if (eq? r 'done) (move-sides (cddr pairs)) r)))))

  ;; rename : String String -> Event
  (define (rename from to)
    (let ((r (rename-no-replace! from to)))
      (cond ((eq? r 'done) '(done))
            ((there? to) (list 'taken (cadr r)))
            (else r))))

  ;; perform : Command Shell -> Event
  ;; The command done, its answer raw. A raise none of the above expects
  ;; is the answer its kind takes for a failure.
  (define (perform cmd sh)
    (let ((kind (car cmd)) (args (cdr cmd)))
      (guard (e (#t (let ((text (sqlite-text e "")))
                      (case kind
                        ((probe hold) (list 'cannot-open text))
                        ((scan) (list 'unseen text))
                        (else (list 'failed text))))))
        (case kind
          ((lock)
           (let ((r ((shell-lock sh) (car args) 'exclusive)))
             (cond ((directory-lock? r) (shell-held-lock-set! sh r) '(held))
                   ((memq r '(busy unsupported)) (list r))
                   (else r))))
          ((look) (apply look args))
          ((inspect-backup) (inspect-backup (car args)))
          ((probe) (apply probe args))
          ((inspect-part) (apply inspect-part args))
          ((remove) (remove-all args))
          ((copy) (copy (car args) (cadr args)))
          ((mark) (mark (car args) (shell-random-bytes sh)))
          ((set-wal) (set-wal (car args)))
          ((own) (own (car args) (cadr args) (caddr args) (cadddr args)
                      (shell-change-owner sh) (shell-effective-user sh)))
          ((hold) (hold (car args) (lambda (db) (shell-held-db-set! sh db)) (shell-identity sh)))
          ((scan) ((shell-scan sh) (car args)))
          ((move-sides) (move-sides args))
          ((rename) (rename (car args) (cadr args)))
          ((release)
           (let ((db (shell-held-db sh)))
             (when db
               (close-database! db)
               (shell-held-db-set! sh #f))
             (cons 'released (map there? args))))
          ((sync-directory) (done-or ((shell-sync sh) (car args))))
          (else (assertion-violation 'restore! "not a command" cmd))))))

  ;; Shell : the procedures the commands use, and what the run holds
  (define-record-type shell
    (fields random-bytes sync lock change-owner effective-user scan identity
            (mutable held-lock) (mutable held-db)))

  ;; let-go! : Shell -> Void     the held connection closed, then the lock
  (define (let-go! sh)
    (let ((db (shell-held-db sh)))
      (when db
        (shell-held-db-set! sh #f)
        (guard (e (#t #f)) (close-database! db))))
    (let ((lock (shell-held-lock sh)))
      (when lock
        (shell-held-lock-set! sh #f)
        (unlock-directory! lock))))

  ;;; The command

  ;; Hooks : (Listof (Pair Symbol Any)), for the tests, each optional:
  ;;   observer        (Command Event -> Any), called with each command and
  ;;                   its answer once it is performed
  ;;   pid             Natural, the process id in the part's name; default
  ;;                   (techo files)'s process-id
  ;;   lock            (String Symbol -> (U Lock 'busy 'unsupported (List 'failed String))),
  ;;                   default (techo files)'s lock-directory!
  ;;   change-owner    (String Natural Natural -> (U 'done (List 'failed String))),
  ;;                   default (techo files)'s change-owner!
  ;;   effective-user  (-> Natural), default (techo files)'s effective-user-id
  ;;   scan            (Identity -> Event), the scan command's answer,
  ;;                   default scan-processes
  ;;   hold-identity   (String -> Identity), the stat the hold makes of the
  ;;                   live file once it holds it, default (techo files)'s
  ;;                   file-identity

  ;; hook : Hooks Symbol A -> A
  (define (hook hooks name default)
    (let ((h (assq name hooks))) (if h (cdr h) default)))

  ;; database-path : String -> (values String (U String #f))
  ;; V1: LIVE's target's real path and LIVE, when LIVE is a symbolic link
  ;; to a file; else LIVE and #f (a link to nothing too: the look refuses
  ;; it).
  (define (database-path live)
    (let ((target (link-target live)))
      (if target (values target live) (values live #f))))

  ;; restore! : (case-> (String String (Listof Migration) (-> Natural) (Natural -> Bytevector)
  ;;                     (String -> (U 'done (List 'failed String)))
  ;;                     -> (values Natural (Listof String) (Listof String)))
  ;;                    (String String (Listof Migration) (-> Natural) (Natural -> Bytevector)
  ;;                     (String -> (U 'done (List 'failed String))) Hooks
  ;;                     -> (values Natural (Listof String) (Listof String))))
  ;; FILE put at LIVE (TECHO_DB_PATH: absolute, no trailing slash; a link's
  ;; target when it is a link) by the restore table, MIGRATIONS' latest
  ;; version this binary's: the exit status, the lines for standard output
  ;; and for standard error. NOW-MS is the wall clock (milliseconds since
  ;; 1970, UTC), read once, for the set-aside stamp; RANDOM-BYTES draws the
  ;; part's name and the mark; SYNC! syncs the live file's directory.
  ;; HOOKS, for the tests, replace the process id and the calls that cannot
  ;; be made to fail or run for real here.
  (define restore!
    (case-lambda
      ((file live ms now-ms random-bytes sync!)
       (restore! file live ms now-ms random-bytes sync! '()))
      ((file live ms now-ms random-bytes sync! hooks)
       (let-values (((live link) (database-path live)))
         (let* ((observer (hook hooks 'observer (lambda (cmd e) #f)))
                (pid (hook hooks 'pid (process-id)))
                (part (s+ live "." (number->string pid) "." (hex (random-bytes 8)) ".part"))
                (sh (make-shell random-bytes sync! (hook hooks 'lock lock-directory!)
                                (hook hooks 'change-owner change-owner!)
                                (hook hooks 'effective-user effective-user-id)
                                (hook hooks 'scan scan-processes)
                                (hook hooks 'hold-identity file-identity) #f #f)))
           (dynamic-wind
             (lambda () #f)
             (lambda ()
               (let loop ((s (restore-start (list file live (latest-version ms) (restore-stamp (now-ms))
                                                  part link))))
                 (if (restore-ended? s)
                     (let ((result (restore-result s)))
                       (values (car result) (cadr result) (caddr result)))
                     (let* ((cmd (restore-command s))
                            (e (perform cmd sh)))
                       (observer cmd e)
                       (let-values (((next next-cmd) (restore-step s e)))
                         (loop next))))))
             (lambda () (let-go! sh))))))))

  ;; restore-command! : String String (Listof Migration) (-> Natural) (Natural -> Bytevector)
  ;;                    Natural (String -> (U 'done (List 'failed String))) -> Natural
  ;; restore!, with process id PID, its lines printed: standard output's as
  ;; they are, standard error's after "techo: ", each one write. Answers the
  ;; status.
  (define (restore-command! file live ms now-ms random-bytes pid sync!)
    (let-values (((status out err) (restore! file live ms now-ms random-bytes sync!
                                             (list (cons 'pid pid)))))
      (for-each (lambda (l) (say! (current-output-port) (s+ l "\n"))) out)
      (for-each (lambda (l) (say! (current-error-port) (s+ "techo: " l "\n"))) err)
      status))

  ;; say! : TextualOutputPort String -> Void      written and flushed at once
  (define (say! port text)
    (put-string port text)
    (flush-output-port port))
)

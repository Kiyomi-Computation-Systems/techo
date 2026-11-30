#!r6rs
;; Spike 9a item 6: can a restore tell that a server has the file open?
;; Three probes on PATH, each in this process, none with a connection held:
;;  sqlite-x : open-techo-db read-write, busy timeout 0, PRAGMA
;;             locking_mode = EXCLUSIVE, BEGIN EXCLUSIVE, then a read
;;             (WAL holds SHARED on the file while a connection is open)
;;  fcntl-db : F_GETLK for a write lock on SQLite's SHARED range of the db
;;             file (0x40000002, 510 bytes): who holds a read lock there
;;  fcntl-shm: F_GETLK for a write lock on the -shm's DMS byte (128)
;;  ckpt     : PRAGMA wal_checkpoint(TRUNCATE) on a read-write connection
;;   lockprobe.sps PATH PROBE...
(import (rnrs) (only (chezscheme) foreign-procedure foreign-alloc foreign-free foreign-set! foreign-ref)
        (chez-sqlite3) (techo db) (s9))
(define path (cadr (command-line)))
(define c-open (foreign-procedure "open" (string int) int))
(define c-close (foreign-procedure "close" (int) int))
(define c-fcntl (foreign-procedure (__varargs_after 2) "fcntl" (int int void*) int))
(define F_GETLK 5) (define F_WRLCK 1) (define F_UNLCK 2)
;; getlk : String Natural Natural -> (U 'free (List 'held-by Pid Type))
(define (getlk file start len)
  (let ((fd (c-open file 0)))
    (if (< fd 0) 'cannot-open
        (let ((fl (foreign-alloc 32)))
          (do ((i 0 (+ i 1))) ((= i 32)) (foreign-set! 'unsigned-8 fl i 0))
          (foreign-set! 'short fl 0 F_WRLCK) (foreign-set! 'short fl 2 0)
          (foreign-set! 'long fl 8 start) (foreign-set! 'long fl 16 len)
          (let* ((rc (c-fcntl fd F_GETLK fl))
                 (type (foreign-ref 'short fl 0)) (pid (foreign-ref 'int fl 24)))
            (foreign-free fl) (c-close fd)
            (cond ((< rc 0) 'fcntl-failed)
                  ((= type F_UNLCK) 'free)
                  (else (list 'held-by-pid pid (if (= type 0) 'read 'write)))))))))
(define (probe name)
  (case name
    ((sqlite-x)
     (let ((db (open-techo-db path 'read-write 0)))
       (let ((r (guard (e (#t (list 'refused (condition-message e) (if (sqlite-error? e) (sqlite-error-extended-code e) '-))))
                  (query-row db "PRAGMA locking_mode = EXCLUSIVE")
                  (execute! db "BEGIN EXCLUSIVE")
                  (query-row db "SELECT count(*) FROM sqlite_schema")
                  (execute! db "ROLLBACK")
                  'got-it)))
         (guard (e (#t #f)) (execute! db "ROLLBACK"))
         (close-database! db) r)))
    ((fcntl-db) (getlk path #x40000002 510))
    ((fcntl-shm) (if (file-exists? (string-append path "-shm")) (getlk (string-append path "-shm") 128 1) 'no-shm))
    ((ckpt)
     (let* ((db (open-techo-db path 'read-write 0))
            (r (guard (e (#t (list 'raised (condition-message e)))) (query-row db "PRAGMA wal_checkpoint(TRUNCATE)"))))
       (close-database! db) r))
    (else 'unknown)))
(for-each (lambda (p) (show "  " p ": " (probe (string->symbol p)))) (cddr (command-line)))

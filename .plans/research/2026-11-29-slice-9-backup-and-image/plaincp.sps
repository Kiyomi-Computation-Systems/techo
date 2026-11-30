#!r6rs
;; Spike 9a item 8: a plain copy of the database file while a connection
;; holds a read transaction. A writer commits 50 rows with its automatic
;; checkpoint off and stays open; a reader begins and counts; then `cp` of
;; the main file alone, and of the file with its -wal; each copy counted.
;;   plaincp.sps DB
(import (rnrs) (only (chezscheme) system) (chez-sqlite3) (techo db) (s9))
(define p (cadr (command-line)))
(define (q1 db sql . a) (vector-ref (apply query-row db sql a) 0))
(define w (open-techo-db p 'read-write))
(execute! w "PRAGMA wal_autocheckpoint = 0")
(define owner (q1 w "SELECT owner FROM changes LIMIT 1"))
(define base (q1 w "SELECT seq FROM changes WHERE owner = ? ORDER BY seq DESC LIMIT 1" owner))
(do ((i 1 (+ i 1))) ((> i 50))
  (execute! w "INSERT INTO changes(owner, seq, node, revision, op, created) VALUES (?, ?, zeroblob(16), 1, 'update', 1)" owner (+ base i)))
(define r (open-techo-db p 'read-only))
(execute! r "BEGIN")
(show "reader's count in its transaction: " (q1 r "SELECT count(*) FROM changes") "; -wal bytes " (fsize (string-append p "-wal")))
(for-each (lambda (s) (when (file-exists? (string-append p ".cp" s)) (delete-file (string-append p ".cp" s)))
                      (when (file-exists? (string-append p ".cpw" s)) (delete-file (string-append p ".cpw" s)))) '("" "-wal" "-shm"))
(system (string-append "cp " p " " p ".cp"))
(system (string-append "cp " p " " p ".cpw && cp " p "-wal " p ".cpw-wal"))
(execute! r "ROLLBACK")
(close-database! r) (close-database! w)
(for-each (lambda (f)
            (let ((db (open-database f 'read-only)))
              (show f ": count " (q1 db "SELECT count(*) FROM changes") ", integrity " (q1 db "PRAGMA quick_check"))
              (close-database! db)))
          (list (string-append p ".cp") (string-append p ".cpw")))

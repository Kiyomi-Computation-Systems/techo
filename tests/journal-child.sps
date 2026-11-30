#!r6rs
;;; A test program, not a suite: a writer stopped part way, so the parent
;;; can kill it and find a hot rollback journal (slice 9a, the journal's
;;; header; ADR-0012, amended 2026-11-30).
;;;
;;;   journal-child.sps vacuum SRC OUT
;;;       VACUUM INTO OUT from SRC on a read-only connection. The parent
;;;       kills it part way: by `kill -9` once OUT-journal is there, or by
;;;       a file-size limit (SIGXFSZ) it starts it under.
;;;   journal-child.sps write DB READY
;;;       DB, in rollback mode, gets one transaction that spills past its
;;;       two-page cache, so pages are written to DB before the commit;
;;;       then READY is written and it sleeps for an hour, the transaction
;;;       open, for the parent's `kill -9`.
(import (rnrs)
        (only (chezscheme) sleep make-time)
        (chez-sqlite3)
        (techo db))

(let* ((args (cdr (command-line)))
       (mode (car args)))
  (cond
   ((string=? mode "vacuum")
    (let ((db (open-techo-db (cadr args) 'read-only)))
      (execute! db "VACUUM INTO ?" (caddr args))
      (close-database! db)
      (exit 0)))
   ((string=? mode "write")
    (let ((db (open-database (cadr args) '((busy-timeout . 0)))))
      (execute! db "PRAGMA cache_size = 2")
      (execute! db "BEGIN IMMEDIATE")
      (do ((i 0 (+ i 1))) ((= i 400))
        (execute! db "INSERT INTO junk VALUES (randomblob(500))"))
      (call-with-output-file (caddr args) (lambda (p) (put-string p "ready\n")))
      (sleep (make-time 'time-duration 0 3600))))
   (else (exit 3))))

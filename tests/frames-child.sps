#!r6rs
;;; A test program, not a suite: another program writing to a Techo file
;;; and killed with `kill -9` by its own hand once its writes are
;;; committed, so they are in the -wal and not in the main file (slice
;;; 9a's fix round; tests/test-restore.sps runs it between restore's first
;;; probe and its hold, which must fold them into the file it sets aside).
;;;
;;;   frames-child.sps DB N        N rows into a table of its own
(import (rnrs)
        (only (chezscheme) system)
        (chez-sqlite3)
        (techo db)
        (techo files))

(let* ((args (cdr (command-line)))
       (db (open-techo-db (car args) 'read-write 0))
       (n (string->number (cadr args))))
  (execute! db "PRAGMA wal_autocheckpoint = 0")
  (execute! db "CREATE TABLE IF NOT EXISTS frames_probe (x INTEGER)")
  (let loop ((i 0))
    (when (< i n)
      (execute! db "INSERT INTO frames_probe (x) VALUES (?)" i)
      (loop (+ i 1))))
  (system (string-append "kill -9 " (number->string (process-id)))))

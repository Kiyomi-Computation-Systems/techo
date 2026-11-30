#!r6rs
;; Spike 9a item 6: one way to put a backup in place, with the server
;; stopped, each step a system call strace can show:
;;  1. VACUUM INTO LIVE.tmp from the backup (a fresh file, synced by SQLite)
;;  2. journal_mode = WAL on LIVE.tmp, on an open-techo-db 'migrate connection; close
;;  3. the old LIVE, LIVE-wal and LIVE-shm renamed to LIVE.old*
;;  4. LIVE.tmp renamed to LIVE; the directory fsynced (FFI: open, fsync)
;;   place.sps BACKUP LIVE
(import (rnrs) (only (chezscheme) rename-file foreign-procedure path-parent)
        (chez-sqlite3) (techo db) (s9))
(define bk (cadr (command-line))) (define live (caddr (command-line)))
(define tmp (string-append live ".tmp"))
(define c-open (foreign-procedure "open" (string int) int))
(define c-fsync (foreign-procedure "fsync" (int) int))
(define c-close (foreign-procedure "close" (int) int))
(for-each (lambda (s) (when (file-exists? (string-append tmp s)) (delete-file (string-append tmp s)))) '("" "-journal" "-wal" "-shm"))
(let ((db (open-techo-db bk 'read-only)))
  (show "1. vacuum into tmp: " (car (tms (execute! db "VACUUM INTO ?" tmp))) " ms")
  (close-database! db))
(let ((db (open-techo-db tmp 'migrate)))
  (show "2. journal_mode: " (vector-ref (query-row db "PRAGMA journal_mode = WAL") 0))
  (close-database! db))
(show "   tmp files: " (map (lambda (s) (cons s (fsize (string-append tmp s)))) '("" "-wal" "-shm" "-journal")))
(for-each (lambda (s) (when (file-exists? (string-append live s)) (rename-file (string-append live s) (string-append live ".old" s)))) '("" "-wal" "-shm"))
(show "3. old files moved aside")
(rename-file tmp live)
(let* ((dir (path-parent live)) (fd (c-open dir 0)))
  (show "4. renamed; directory fsync rc " (c-fsync fd)) (c-close fd))

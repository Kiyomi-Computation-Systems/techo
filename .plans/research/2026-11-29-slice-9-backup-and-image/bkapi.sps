#!r6rs
;; Spike 9a item 8: SQLite's online backup API, bound here by Chez's
;; foreign-procedure against the libsqlite3 chez-sqlite3 has loaded
;; (chez-sqlite3 binds no backup API). Own sqlite3* handles, opened with
;; sqlite3_open_v2: the source read-only, the destination created.
;;   bkapi.sps SRC DEST PAGES-PER-STEP SLEEP-MS MAX-SECONDS
;; PAGES-PER-STEP -1 copies in one step.
(import (rnrs) (only (chezscheme) foreign-procedure foreign-alloc foreign-free foreign-ref)
        (chez-sqlite3) (s9) (clock9))
(define args (cdr (command-line)))
(define src (car args)) (define dest (cadr args))
(define n (string->number (caddr args))) (define pause (string->number (cadddr args)))
(define max-s (string->number (list-ref args 4)))
(define mem (open-database ":memory:" 'read-write))   ; loads libsqlite3
(show "sqlite " (vector-ref (query-row mem "SELECT sqlite_version()") 0))
(define open-v2 (foreign-procedure "sqlite3_open_v2" (string void* int void*) int))
(define close-v2 (foreign-procedure "sqlite3_close_v2" (void*) int))
(define busy (foreign-procedure "sqlite3_busy_timeout" (void* int) int))
(define errmsg (foreign-procedure "sqlite3_errmsg" (void*) string))
(define b-init (foreign-procedure "sqlite3_backup_init" (void* string void* string) void*))
(define b-step (foreign-procedure "sqlite3_backup_step" (void* int) int))
(define b-remaining (foreign-procedure "sqlite3_backup_remaining" (void*) int))
(define b-pagecount (foreign-procedure "sqlite3_backup_pagecount" (void*) int))
(define b-finish (foreign-procedure "sqlite3_backup_finish" (void*) int))
(define (open path flags)
  (let ((pp (foreign-alloc 8)))
    (let* ((rc (open-v2 path pp flags 0)) (h (foreign-ref 'void* pp 0)))
      (foreign-free pp)
      (unless (= rc 0) (error 'open "sqlite3_open_v2" path rc))
      (busy h 5000) h)))
(when (file-exists? dest) (delete-file dest))
(define s (open src 1))        ; SQLITE_OPEN_READONLY
(define d (open dest 6))       ; READWRITE | CREATE
(define bk (b-init d "main" s "main"))
(define t0 (wall-ms))
(let loop ((steps 0) (restarts 0) (prev #f))
  (let* ((rc (b-step bk n)) (rem (b-remaining bk)) (pc (b-pagecount bk))
         (restarted (and prev (> rem prev))))
    (cond ((= rc 101)   ; SQLITE_DONE
           (show "done: rc " (b-finish bk) " steps " (+ steps 1) " restarts " restarts " pages " pc " in " (- (wall-ms) t0) " ms"))
          ((> (- (wall-ms) t0) (* 1000 max-s))
           (show "GAVE UP after " max-s " s: steps " (+ steps 1) " restarts " restarts " remaining " rem " of " pc)
           (b-finish bk))
          ((memv rc '(0 5 6))   ; OK, BUSY, LOCKED: go on
           (when (> pause 0) (sleep-ms pause))
           (loop (+ steps 1) (if restarted (+ restarts 1) restarts) rem))
          (else (show "step rc " rc " " (errmsg d)) (b-finish bk)))))
(close-v2 s) (close-v2 d)
(close-database! mem)
(let ((db (open-database dest 'read-only)))
  (show "dest: journal_mode " (vector-ref (query-row db "PRAGMA journal_mode") 0)
        " page_count " (vector-ref (query-row db "PRAGMA page_count") 0)
        " freelist " (vector-ref (query-row db "PRAGMA freelist_count") 0)
        " user_version " (vector-ref (query-row db "PRAGMA user_version") 0)
        " bytes " (fsize dest))
  (close-database! db))
(let ((bv (call-with-port (open-file-input-port dest) (lambda (p) (get-bytevector-n p 20)))))
  (show "dest header bytes 18,19: " (bytevector-u8-ref bv 18) " " (bytevector-u8-ref bv 19)))

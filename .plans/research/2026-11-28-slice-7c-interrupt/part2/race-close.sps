#!r6rs
;; Spike 7c item 6, last row: interrupt-database! racing a reader's close.
;; Each trial: a reader connection (doorway-set-up), a thread interrupting it
;; in a tight loop, a read job, then the reader's tear-down (close) while the
;; spammer goes on; the spammer stops 1 ms after the close.   race-close.sps DB N
(import (rnrs) (only (chezscheme) unbox fork-thread thread-join)
        (sp) (chez-sqlite3) (techo doorway))
(define p (cadr (command-line)))
(define n (string->number (caddr (command-line))))
(define closed-by-table 0) (define raised-spam 0) (define raised-close 0) (define jobs-interrupted 0) (define jobs-ok 0) (define sent 0)
(do ((i 0 (+ i 1))) ((= i n))
  (let* ((b (open-r p)) (db (unbox b)) (stop #f)
         (t (fork-thread (lambda ()
                           (let loop ()
                             (unless stop
                               (guard (e (#t (set! raised-spam (+ raised-spam 1))))
                                 (interrupt-database! db))
                               (set! sent (+ sent 1))
                               (loop)))))))
    (guard (e ((sqlite-interrupt? e) (set! jobs-interrupted (+ jobs-interrupted 1)))
              (#t (set! jobs-interrupted (+ jobs-interrupted 1))))
      (R b (lambda (tx) (tx-query-row tx "SELECT count(*) FROM accounts")))
      (set! jobs-ok (+ jobs-ok 1)))
    (unless (unbox b) (set! closed-by-table (+ closed-by-table 1)))
    (guard (e (#t (set! raised-close (+ raised-close 1))))
      (when (unbox b) (doorway-tear-down b)))
    (nap 1)
    (set! stop #t)
    (thread-join t)))
(show "sqlite " (sqlite-version) " trials " n " interrupts sent " sent
      " | raised by interrupt-database! " raised-spam " | raised by the close " raised-close
      " | read jobs ok " jobs-ok ", stopped " jobs-interrupted
      " | connections the read table closed (its ROLLBACK interrupted) " closed-by-table)

#!r6rs
(import (rnrs) (only (chezscheme) unbox) (sp) (chez-sqlite3) (techo doorway) (techo migrations) (techo transaction))
(define r (open-r "build/spike-7c/data/p50.db"))
(define c (make-read-cell))
(define job (lambda (tx) (tx-query-row tx "SELECT count(*) FROM nodes")))
(show "read with a cell: " ((read-worker-job (latest-version migrations) c job) r) " state " (read-cell-state c))
(define c2 (make-read-cell))
(proto-set! 'variant 'fixed)
(read-cell-cancel! c2 'deadline)
(show "cancelled before start (fixed): "
      (guard (e ((db-cancelled? e) (list 'cancelled (condition-message e))) (#t (list 'other e)))
        ((read-worker-job (latest-version migrations) c2 job) r))
      " in-tx " (in-transaction? (unbox r)))
(show "next read: " ((read-worker-job (latest-version migrations) (make-read-cell) job) r))

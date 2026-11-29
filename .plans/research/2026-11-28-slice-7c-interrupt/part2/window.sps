#!r6rs
;; Spike 7c item 4b's last part, and item 8: the windows forced on purpose.
;;  W1 the deadline falls between the handle's cancelled check and the step of
;;     the search statement (the hook cancels from inside the window);
;;  W2 the deadline falls after the reader took the job, before the job
;;     marked its cell running (the cell says waiting);
;;  W3 the deadline falls while the table runs BEGIN (the cell says waiting).
;; Each under the sketch, `fixed` (cancelled set in every state), and the
;; watchdog variants.   window.sps DB
(import (rnrs) (only (chezscheme) format unbox)
        (sp) (chez-sqlite3) (techo doorway) (techo migrations) (techo transaction)
        (techo node-store) (techo search) (only (techo store) key-by-hash account-by-id)
        (only (chez-sodium) blake2b))
(define p (cadr (command-line)))
(define latest (latest-version migrations))
(define A (make-id 1 0))
(define hash (blake2b (string->utf8 (string-downcase (key-token 1))) 32))
(define (job-of state)
  (lambda (tx) (key-by-hash tx hash) (account-by-id tx A)
    (length (search-page tx A (match-text (hex A) (list (cons 'prefix "ba"))) state #f 'any '() #f 101))))
(define b (open-r p))
(show "sqlite " (sqlite-version))
(define (run variant where state)
  (proto-set! 'variant variant)
  (let* ((cell (make-read-cell)) (calls 0) (t-cancel #f)
         (cancel! (lambda () (set! t-cancel (now-us)) (read-cell-cancel! cell 'deadline))))
    (proto-set! 'before-step (and (eq? where 'W1) (lambda () (set! calls (+ calls 1)) (when (= calls 3) (cancel!)))))
    (proto-set! 'before-start (and (eq? where 'W2) cancel!))
    (let* ((obs (and (eq? where 'W3) (lambda (cmd raw) (when (eq? (car cmd) 'begin) (cancel!)))))
           (out (guard (e ((sqlite-interrupt? e) 'stopped:sqlite-interrupt) ((db-cancelled? e) 'refused:db-cancelled)
                          (#t (list 'other (condition-message e))))
                  (let-values (((s c) (read-start latest)))
                    (if obs
                        (run-job! read-step s (make-job-shell b cell) (job-of state) obs)
                        (run-job! read-step s (make-job-shell b cell) (job-of state))))
                  'ran-to-end:answer-dropped))
           (t-end (now-us)))
      (proto-set! 'before-step #f) (proto-set! 'before-start #f)
      (show "  " where " " state " " variant ": " out " | after the deadline ms " (us->ms (- t-end t-cancel))
            " | interrupts sent " (read-cell-interrupts cell) " | connection " (if (unbox b) 'kept 'CLOSED)))))
(for-each (lambda (where)
            (for-each (lambda (state)
                        (for-each (lambda (v) (run v where state)) '(sketch fixed watchdog fixed-watchdog)))
                      (if (eq? where 'W1) '("trashed" "active") '("trashed"))))
          '(W1 W2 W3))

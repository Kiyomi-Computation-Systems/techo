#!r6rs
;; Spike 7c: the prototype's events on stderr, each line one write, with the
;; wall clock in ms (3 decimals) and the thread. SPIKE_VARIANT picks the
;; variant (default sketch), SPIKE_ON_CLOSE=0 turns the client's close off,
;; SPIKE_QUIET=1 logs nothing.
(library (spike-hooks) (export install-hooks!)
  (import (rnrs) (only (chezscheme) getenv current-time time-second time-nanosecond get-thread-id format)
          (chez-sqlite3) (techo doorway))
  (define (wall)
    (let ((t (current-time 'time-utc)))
      (+ (* (time-second t) 1000.0) (/ (time-nanosecond t) 1000000.0))))
  (define (line! . xs)
    (let ((s (call-with-string-output-port
              (lambda (o) (display (format "[proto ~,3f t~a]" (wall) (get-thread-id)) o)
                      (for-each (lambda (x) (display " " o) (display x o)) xs) (newline o)))))
      (put-string (current-error-port) s) (flush-output-port (current-error-port))))
  (define (kind e)
    (cond ((sqlite-interrupt? e) 'sqlite-interrupt) ((db-cancelled? e) 'db-cancelled)
          ((message-condition? e) (condition-message e)) (else e)))
  (define (commands cmd raw)
    (case (car cmd)
      ((run-job rollback close begin read-version)
       (line! (car cmd) (car raw) (if (memq (car raw) '(failed raised busy)) (kind (cadr raw)) "")
              (if (caddr raw) 'open 'closed)))))
  (define (install-hooks!)
    (let ((v (getenv "SPIKE_VARIANT")))
      (when v (proto-set! 'variant (string->symbol v))))
    (when (equal? (getenv "SPIKE_ON_CLOSE") "0") (proto-set! 'on-close #f))
    (line! 'variant (proto-get 'variant) 'on-close (proto-get 'on-close))
    (unless (equal? (getenv "SPIKE_QUIET") "1")
      (proto-set! 'observe (lambda (ev . args) (apply line! ev args)))
      (proto-set! 'commands commands))))

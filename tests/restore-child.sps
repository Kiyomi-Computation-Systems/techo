#!r6rs
;;; A test program, not a suite: `techo restore FILE` to LIVE, killed with
;;; `kill -9` by its own hand just after its K-th command is performed
;;; (slice 9a; tests/test-restore.sps). If the run ends first, it prints
;;; its lines and exits with its status. Its process id names its part.
;;;
;;;   restore-child.sps FILE LIVE K
(import (rnrs)
        (only (chezscheme) system current-time time-second time-nanosecond)
        (only (chez-sodium) random-bytes)
        (techo migrations)
        (techo files)
        (techo restore))

;; wall-clock : -> Natural     milliseconds since 1970, UTC
(define (wall-clock)
  (let ((t (current-time 'time-utc)))
    (+ (* (time-second t) 1000) (div (time-nanosecond t) 1000000))))

(let* ((args (cdr (command-line)))
       (file (car args))
       (live (cadr args))
       (k (string->number (caddr args)))
       (seen 0))
  (let-values (((status out err)
                (restore! file live migrations wall-clock random-bytes sync-directory!
                          (list (cons 'observer
                                      (lambda (command answer)
                                        (set! seen (+ seen 1))
                                        (when (= seen k)
                                          (system (string-append "kill -9 " (number->string (process-id)))))))))))
    (for-each (lambda (l) (put-string (current-output-port) l) (newline (current-output-port))) out)
    (for-each (lambda (l) (put-string (current-error-port) l) (newline (current-error-port))) err)
    (flush-output-port (current-output-port))
    (flush-output-port (current-error-port))
    (exit status)))

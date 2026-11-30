#!r6rs
;;; A test program, not a suite: lock a directory and hold it until killed
;;; (slice 9a's fix round; tests/test-files.sps, tests/test-cli.sps,
;;; tests/test-restore.sps).
;;;
;;;   lock-child.sps DIR MODE        MODE is shared or exclusive
;;;
;;; Prints `locked` once (techo files)'s lock-directory! holds DIR, or
;;; what it answered instead (busy, unsupported, failed: TEXT) and exits
;;; 1. Holding, it sleeps a second at a time, forever: the test kills it.
(import (rnrs)
        (only (chezscheme) sleep make-time)
        (techo files))

(let* ((args (cdr (command-line)))
       (dir (car args))
       (mode (string->symbol (cadr args)))
       (r (lock-directory! dir mode))
       (out (current-output-port)))
  (cond ((directory-lock? r)
         (put-string out "locked\n")
         (flush-output-port out)
         (let loop () (sleep (make-time 'time-duration 0 1)) (loop)))
        (else
         (put-string out (cond ((symbol? r) (symbol->string r))
                               (else (string-append "failed: " (cadr r)))))
         (newline out)
         (flush-output-port out)
         (exit 1))))

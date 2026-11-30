#!r6rs
;;; A test program, not a suite: restore's set-aside stamp of each
;;; argument, milliseconds since 1970, one line each (slice 9a's fix round,
;;; D; tests/test-restore.sps runs it under TZ=JST-9: the stamp is UTC
;;; under any zone).
;;;
;;;   stamp-child.sps MS ...
(import (rnrs)
        (techo restore))

(for-each (lambda (a)
            (put-string (current-output-port) (restore-stamp (string->number a)))
            (newline (current-output-port)))
          (cdr (command-line)))
(flush-output-port (current-output-port))

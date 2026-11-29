#!r6rs
;;; Spike 7c: `techo serve` as techo.sps runs it, with two changes for the
;;; probes: the request's deadline is SPIKE_TIMEOUT_MS (default 10000), and
;;; (spike-hooks) is installed, which is the prototype's event log on stderr
;;; when build/spike-7c/proto is first on the library path, and nothing
;;; otherwise (build/spike-7c/today). Settings as techo's: TECHO_DB_PATH,
;;; TECHO_DB_READERS, CHEZ_HTTP_HOST, CHEZ_HTTP_PORT.
(import (rnrs)
        (only (chezscheme) getenv current-time time-second time-nanosecond)
        (only (chez-sodium) random-bytes)
        (only (circuit http-server) run-server)
        (techo config) (techo doorway) (techo migrations) (techo serve)
        (only (techo app) wrap-server)
        (only (techo hasher) hasher-open! hasher-stop!)
        (only (techo wiring) id-source sodium-hasher program-login-kit program-app duration-clock)
        (spike-hooks))
(define (wall-clock)
  (let ((t (current-time 'time-utc)))
    (+ (* (time-second t) 1000) (div (time-nanosecond t) 1000000))))
(define timeout (let ((v (getenv "SPIKE_TIMEOUT_MS"))) (if v (string->number v) 10000)))
(let-values (((config problems) (read-config getenv)))
  (unless config (put-string (current-error-port) "spike-serve: settings refused\n") (exit 2))
  (install-hooks!)
  (let* ((doorway (make-doorway (config-db-path config) (config-db-readers config) migrations))
         (reader (lambda (job) (db-read doorway job)))
         (writer (lambda (job) (db-write doorway job)))
         (hasher (sodium-hasher random-bytes))
         (kit (program-login-kit hasher (config-behind-proxy config)
                                 (id-source wall-clock random-bytes) stdout-log!)))
    (let-values (((status prints)
                  (serve-loop (config-db-path config) migrations doorway
                              (lambda ()
                                (run-server
                                 (wrap-server (program-app reader writer wall-clock random-bytes kit)
                                              stdout-log! timeout duration-clock
                                              (config-behind-proxy config))))
                              (lambda () (hasher-open! hasher))
                              (lambda () (hasher-stop! hasher)))))
      (print-serve-ends! (current-error-port) prints)
      (exit status))))

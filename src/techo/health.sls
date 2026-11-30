#!r6rs
;;; (techo health): the shell of `techo health` (slice 9b; ADR-0007; the
;;; plan's review, P2). It decides nothing: it reads where the server
;;; listens as the server does, runs (techo health-steps)'s table on a
;;; libuv loop of its own, performs each command and feeds back what
;;; happened, and hands back the table's result.
;;;
;;; It opens no database, takes no run lock and reads no TECHO_DB_PATH.
;;; The only library under src/ that imports chez-libuv (ADR-0001, amended
;;; 2026-11-30); tests/test-app.sps holds it so.
;;;
;;; The address is chez-http-server's own address-from-environment, so its
;;; defaults (127.0.0.1, 8080) and its refusals are the server's; a refusal
;;; is worded by (techo serve)'s server-config-refusal, as serve words it.
;;; A host that is no IP literal is refused by the connect, by libuv's own
;;; parse, the one the server's bind makes.
;;;
;;; The run ends when the table says end: the shell closes the timer and
;;; the connection then, so uv-run returns as soon as their closes are done
;;; (a success never waits for the timer), and call-with-uv-loop closes the
;;; loop. A callback that reports in after the end (a connect or a write
;;; cancelled by the close) is dropped.
(library (techo health)
  (export health-check health-command!)
  (import (rnrs)
          (only (http-server limits) address-from-environment)
          (only (techo serve) server-config-refusal)
          (techo health-steps)
          (libuv))

  ;; health-check : (String -> (U String #f)) -> Result
  ;; Result is (List Status (Listof String) (Listof String)): the exit
  ;; status, the lines for standard output, those for standard error, as
  ;; (techo health-steps) makes them. LOOKUP reads the environment: getenv,
  ;; or a test's.
  (define (health-check lookup)
    (let-values (((state command) (health-start (read-address lookup))))
      (if (health-ended? state)
          (health-result state)
          (run state command))))

  ;; health-command! : (String -> (U String #f)) -> Status
  ;; health-check, its lines printed, each flushed; the status answered.
  (define (health-command! lookup)
    (let ((result (health-check lookup)))
      (for-each (lambda (line) (say (current-output-port) line)) (cadr result))
      (for-each (lambda (line) (say (current-error-port) line)) (caddr result))
      (car result)))

  (define (say port line)
    (put-string port (string-append line "\n"))
    (flush-output-port port))

  ;; read-address : (String -> (U String #f)) -> Address
  ;; Where the server listens, or the server's refusal of a setting.
  (define (read-address lookup)
    (guard (e ((assertion-violation? e) (list 'refused (server-config-refusal e))))
      (let-values (((host port) (address-from-environment lookup)))
        (list 'address host port))))

  ;; why : Condition -> String     libuv's text for an error
  (define (why e)
    (cond ((uv-errno-error? e) (uv-errno-error-message e))
          ((message-condition? e) (condition-message e))
          (else "an error with no message")))

  ;; span : Bytevector Natural Natural -> Bytevector
  (define (span bv start end)
    (let ((piece (make-bytevector (- end start))))
      (bytevector-copy! bv start piece 0 (- end start))
      piece))

  ;; run : State Command -> Result
  ;; The table, from STATE and its first COMMAND, on a loop of its own.
  (define (run state command)
    (call-with-uv-loop
     (lambda (loop)
       (let ((timer (make-uv-timer loop))
             (tcp (make-uv-tcp loop))
             (state state))

         ;; feed! : RawEvent -> Void     dropped once the run has ended
         (define (feed! event)
           (unless (health-ended? state)
             (let-values (((next command) (health-step state event)))
               (set! state next)
               (perform! command))))

         ;; attempt! : (-> Any) (Condition -> RawEvent) -> Void
         ;; THUNK, a verb that may raise at once; a raise it names is fed as
         ;; the event TO-EVENT makes of it, outside the guard.
         (define (attempt! thunk to-event)
           (let ((event (guard (e ((uv-errno-error? e) (to-event e)))
                          (thunk)
                          #f)))
             (when event (feed! event))))

         (define (start! host port ms)
           (uv-timer-start! timer (lambda (t) (feed! '(timer))) ms 0)
           (let ((event (guard (e ((uv-invalid-argument? e) '(bad-address))
                                  ((uv-errno-error? e) (list 'connect-failed (why e))))
                          (uv-tcp-connect! tcp host port
                                           (lambda (err)
                                             (feed! (if err (list 'connect-failed (why err)) '(connected)))))
                          #f)))
             (when event (feed! event))))

         (define (send! bytes)
           (attempt! (lambda ()
                       (uv-write! tcp bytes
                                  (lambda (err) (feed! (if err (list 'send-failed (why err)) '(sent))))))
                     (lambda (e) (list 'send-failed (why e)))))

         (define (read!)
           (attempt! (lambda ()
                       (uv-read-start! tcp
                                       (lambda (bv start end) (feed! (list 'bytes (span bv start end))))
                                       (lambda () (feed! '(end-of-stream)))
                                       (lambda (err) (feed! (list 'read-failed (why err))))))
                     (lambda (e) (list 'read-failed (why e)))))

         ;; perform! : Command -> Void
         (define (perform! command)
           (case (car command)
             ((start) (start! (cadr command) (caddr command) (cadddr command)))
             ((send) (send! (cadr command)))
             ((read) (read!))
             ((wait) (if #f #f))
             ((end) (uv-close! timer) (uv-close! tcp))
             (else (assertion-violation 'health-check "not a command" command))))

         (perform! command)
         (uv-run loop 'default)
         (health-result state)))))
)

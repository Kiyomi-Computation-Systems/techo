#!r6rs
;;; tests/health-server-child.sps HOST MODE ...: for tests/test-health.sps,
;;; a server that is not Techo's. For each MODE, a listener on HOST at a
;;; port the kernel picks; it prints "listening MODE PORT" for each, then,
;;; for each request it has read whole (through its empty line),
;;; "request MODE <the request, as `write` writes a string>". It runs until
;;; it is killed, or for 120 seconds, so a suite that dies leaves nothing
;;; running for long.
;;;
;;; The modes, once a request has come whole:
;;;   ok-open   answers "HTTP/1.1 200 OK\r\n" and holds the connection open
;;;   503       answers a whole 503 and holds the connection open
;;;   pieces    answers "HTTP/1.1 2", then, 200 ms later, "00 OK\r\n", and
;;;             holds it open
;;;   garbage   answers "SSH-2.0-OpenSSH_9.6\r\n" and holds it open
;;;   long      answers "HTTP/1.1 200 " and 300 bytes more, no CRLF, and holds
;;;             it open
;;;   eof       closes the connection: no answer, the request read whole
;;;   silent    never answers
;;; and one more, at once:
;;;   close     closes each connection as it is accepted, nothing read
;;; A connection is closed when its client closes it.
(import (rnrs)
        (libuv))

(define (say . xs)
  (for-each display xs)
  (newline)
  (flush-output-port (current-output-port)))

(define args (cdr (command-line)))
(define host (car args))
(define modes (cdr args))

(define loop (make-uv-loop))

;; text->bytes : String -> Bytevector
(define (text->bytes s) (string->utf8 s))

(define (send! conn text) (uv-write! conn (text->bytes text) (lambda (err) #f)))

;; whole? : String -> Boolean     the request's empty line has come
(define (whole? s)
  (let ((n (string-length s)))
    (let find ((i 0))
      (cond ((> (+ i 4) n) #f)
            ((string=? (substring s i (+ i 4)) "\r\n\r\n") #t)
            (else (find (+ i 1)))))))

(define (written s) (call-with-string-output-port (lambda (p) (write s p))))

;; answer! : String TCP -> Void     what MODE does once the request is whole
(define (answer! mode conn)
  (cond ((string=? mode "ok-open") (send! conn "HTTP/1.1 200 OK\r\n"))
        ((string=? mode "503")
         (send! conn "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\n\r\n"))
        ((string=? mode "pieces")
         (send! conn "HTTP/1.1 2")
         (let ((t (make-uv-timer loop)))
           (uv-timer-start! t
                            (lambda (t)
                              (uv-close! t)
                              (guard (e (#t #f)) (send! conn "00 OK\r\n")))
                            200 0)))
        ((string=? mode "garbage") (send! conn "SSH-2.0-OpenSSH_9.6\r\n"))
        ((string=? mode "long")
         (send! conn (string-append "HTTP/1.1 200 " (make-string 300 #\x))))
        ((string=? mode "eof") (uv-close! conn))
        ((string=? mode "silent") #f)
        (else (say "unknown mode " mode))))

;; listen! : String -> Void
(define (listen! mode)
  (let ((server (make-uv-tcp loop)))
    (uv-tcp-bind! server host 0)
    (uv-listen! server 16
      (lambda (err)
        (unless err
          (let ((conn (uv-accept! server)))
            (if (string=? mode "close")
                (uv-close! conn)
                (let ((got "") (answered? #f))
                  (uv-read-start! conn
                    (lambda (bv start end)
                      (unless answered?
                        (let ((piece (make-bytevector (- end start))))
                          (bytevector-copy! bv start piece 0 (- end start))
                          (set! got (string-append got (utf8->string piece)))
                          (when (whole? got)
                            (set! answered? #t)
                            (say "request " mode " " (written got))
                            (answer! mode conn)))))
                    (lambda () (uv-close! conn))
                    (lambda (e) (uv-close! conn)))))))))
    (say "listening " mode " " (uv-tcp-getsockname-port server))))

(for-each listen! modes)

(let ((t (make-uv-timer loop)))
  (uv-timer-start! t (lambda (t) (exit 0)) 120000 0))

(uv-run loop 'default)

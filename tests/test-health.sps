#!r6rs
;;; The health suite: (techo health), the shell of `techo health` (slice
;;; 9b; the plan's review, P2), with real sockets on loopback, in this
;;; process where a time is measured, and as `techo.sps health` where the
;;; exit status, the two output streams and the environment are the point.
;;;
;;;   the server    a real `techo serve`, on 0.0.0.0: ok, from 127.0.0.1 and
;;;                 from 0.0.0.0, in well under the timer; through techo.sps
;;;                 with TECHO_DB_PATH unset: 0 and ok on standard output
;;;   others        tests/health-server-child.sps plays servers that are not
;;;                 Techo's: the request's bytes as they arrive, 0.0.0.0
;;;                 asked at 127.0.0.1 and :: at [::1]; a 200 with the
;;;                 connection held open ends at once; a status line in two
;;;                 pieces; a 503, garbage, a line too long, a close after
;;;                 the request and one at once: 1 and the line; silence: 1
;;;                 after about 3 seconds
;;;   nothing       nothing listening: 1 and the refused line, through
;;;                 techo.sps too
;;;   settings      CHEZ_HTTP_PORT 0, abc and 70000 and CHEZ_HTTP_HOST
;;;                 localhost: 2 and the line, before any connect; abc in
;;;                 the server's own words, through techo.sps too
;;;   the command   `techo health extra`: 2 and the usage
;;;
;;; Everything that can raise is computed under `attempt`, and a raise
;;; comes out as a value the expectation never is.
(import (rnrs)
        (only (chezscheme) mkdir file-directory? current-directory current-time time-second
                           time-nanosecond system getenv library-directories sleep make-time real-time)
        (srfi :64)
        (techo-testing)
        (libuv)
        (only (techo cli) usage-text)
        (techo health))

(define runner (test-runner-simple))
(test-runner-current runner)

;; A failing test shows what it expected and what it saw.
(let ((simple-end (test-runner-on-test-end runner)))
  (test-runner-on-test-end! runner
    (lambda (r)
      (simple-end r)
      (when (memq (test-result-kind r) '(fail xpass))
        (let ((out (current-output-port)))
          (put-string out "  expected: ") (write (test-result-ref r 'expected-value) out) (newline out)
          (put-string out "  actual:   ") (write (test-result-ref r 'actual-value) out) (newline out)
          (flush-output-port out))))))

;; attempt : (-> A) -> (U A (List 'raised String))
(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

(define (s+ . xs) (apply string-append xs))

;;; Processes

(define (quote-word s)
  (s+ "'" (apply string-append (map (lambda (c) (if (char=? c #\') "'\\''" (string c))) (string->list s))) "'"))
(define (chez) (let ((c (getenv "CHEZ"))) (if (and c (> (string-length c) 0)) c "scheme")))
(define (libdirs)
  (let ((ds (map car (library-directories))))
    (fold-left (lambda (acc d) (s+ acc ":" d)) (car ds) (cdr ds))))
(define (file-text p)
  (guard (e (#t ""))
    (call-with-input-file p (lambda (i) (let ((s (get-string-all i))) (if (eof-object? s) "" s))))))
(define (lines s)
  (let loop ((cs (string->list s)) (cur '()) (acc '()))
    (cond ((null? cs) (reverse (if (null? cur) acc (cons (list->string (reverse cur)) acc))))
          ((char=? (car cs) #\newline) (loop (cdr cs) '() (cons (list->string (reverse cur)) acc)))
          (else (loop (cdr cs) (cons (car cs) cur) acc)))))
(define (words s)
  (let loop ((cs (string->list s)) (cur '()) (acc '()))
    (define (flush) (if (null? cur) acc (cons (list->string (reverse cur)) acc)))
    (cond ((null? cs) (reverse (flush)))
          ((char=? (car cs) #\space) (loop (cdr cs) '() (flush)))
          (else (loop (cdr cs) (cons (car cs) cur) acc)))))
(define (starts? s pre)
  (and (>= (string-length s) (string-length pre)) (string=? (substring s 0 (string-length pre)) pre)))
(define (poll ms step thunk)
  (let ((stop (+ (real-time) ms)))
    (let loop ()
      (or (thunk)
          (and (< (real-time) stop)
               (begin (sleep (make-time 'time-duration (* step 1000000) 0)) (loop)))))))

(define test-dir
  (let ((t (current-time)))
    (guard (e (#t #f))
      (unless (file-directory? "build") (mkdir "build" #o755))
      (system "rm -rf build/test-health")
      (mkdir "build/test-health" #o755)
      (let ((d (s+ "build/test-health/" (number->string (time-second t)) "-"
                   (number->string (time-nanosecond t)))))
        (mkdir d #o755)
        (s+ (current-directory) "/" d)))))

(define (path name) (s+ (or test-dir "/no-test-dir") "/" name))

;; env-words : (Listof (Pair String (U String #f))) -> String
;; For `env`: NAME=VALUE, or -u NAME for #f.
(define (env-words env)
  (fold-left (lambda (acc p)
               (s+ acc " " (if (cdr p) (quote-word (s+ (car p) "=" (cdr p))) (s+ "-u " (quote-word (car p))))))
             "" env))

;; program-line : String (Listof (Pair String (U String #f))) (Listof String) -> String
(define (program-line prog env args)
  (s+ "env" (env-words env) " " (quote-word (chez)) " --libdirs " (quote-word (libdirs))
      " --program " (quote-word prog)
      (fold-left (lambda (acc a) (s+ acc " " (quote-word a))) "" args)))

;; techo : String (Listof (Pair String (U String #f))) (Listof String) -> (List Status String String)
;; techo.sps ARGS, with ENV, standard input empty; NAME names its files.
(define (techo name env args)
  (let ((out (path (s+ name ".out"))) (err (path (s+ name ".err"))) (st (path (s+ name ".status"))))
    (system (s+ (program-line "techo.sps" env args)
                " </dev/null >" (quote-word out) " 2>" (quote-word err) "; echo $? > " (quote-word st)))
    (list (string->number (car (lines (file-text st)))) (file-text out) (file-text err))))

;; spawn : String String (Listof (Pair String (U String #f))) (Listof String) -> String
;; PROG with ARGS and ENV in the background; its pid in NAME.pid, its
;; output in NAME.out and NAME.err. Answers NAME.
(define (spawn name prog env args)
  (system (s+ "( exec " (program-line prog env args) " ) >" (quote-word (path (s+ name ".out")))
              " 2>" (quote-word (path (s+ name ".err"))) " </dev/null & echo $! >"
              (quote-word (path (s+ name ".pid")))))
  name)
(define (child-out name) (file-text (path (s+ name ".out"))))
(define (kill! name sig)
  (system (s+ "kill -" sig " $(cat " (quote-word (path (s+ name ".pid"))) ") >/dev/null 2>&1")))

;; listening : String String -> (U Natural #f)
;; The port the child NAME printed "listening WHAT PORT" for, in 30 s.
(define (listening name what)
  (poll 30000 20
        (lambda ()
          (exists (lambda (l) (let ((ws (words l)))
                                (and (= (length ws) 3) (string=? (car ws) "listening")
                                     (string=? (cadr ws) what) (string->number (caddr ws)))))
                  (lines (child-out name))))))

;; requests : String String -> (Listof String)     what child NAME read for MODE
(define (requests name mode)
  (let ((pre (s+ "request " mode " ")))
    (map (lambda (l) (read (open-string-input-port (substring l (string-length pre) (string-length l)))))
         (filter (lambda (l) (starts? l pre)) (lines (child-out name))))))

;;; In this process

;; lookup : (Listof (Pair String String)) -> (String -> (U String #f))
(define (lookup alist) (lambda (name) (let ((p (assoc name alist))) (and p (cdr p)))))

;; check : (Listof (Pair String String)) -> (List Result Natural)
;; health-check with that environment, and the milliseconds it took.
(define (check alist)
  (attempt (lambda ()
             (let* ((t0 (real-time)) (r (health-check (lookup alist))))
               (list r (- (real-time) t0))))))

(define (port-env port) (list (cons "CHEZ_HTTP_PORT" (number->string port))))
(define (host-port-env host port) (cons (cons "CHEZ_HTTP_HOST" host) (port-env port)))

;; quick : (List Result Natural) -> (U (List Result 'quick) Any)
;; The result, and whether it took under 1.5 s: a run that waited for the
;; timer, or for the end of the stream, takes 3 s or more.
(define (quick r)
  (if (and (pair? r) (= (length r) 2) (number? (cadr r)))
      (list (car r) (if (< (cadr r) 1500) 'quick (list 'slow (cadr r))))
      r))

;; free-port : -> Natural     a port bound and let go of: nothing listens there
(define (free-port)
  (call-with-uv-loop
   (lambda (loop)
     (let ((t (make-uv-tcp loop)))
       (uv-tcp-bind! t "127.0.0.1" 0)
       (let ((p (uv-tcp-getsockname-port t)))
         (uv-close! t)
         p)))))

(define (fails line) (list 1 '() (list line)))
(define (refused-at a) (fails (s+ "health: cannot connect to " a ": connection refused")))
(define (request-to a)
  (s+ "GET /health HTTP/1.1\r\nHost: " a "\r\nConnection: close\r\n\r\n"))

(test-begin "health")

;;; The children: a real server, and the others

(define db (path "techo.db"))
(define migrated (attempt (lambda () (techo "migrate" (list (cons "TECHO_DB_PATH" db)) '("migrate")))))

(test-equal "the database is made for the server"
  0 (and (pair? migrated) (car migrated)))

(define server
  (spawn "serve" "techo.sps"
         (list (cons "TECHO_DB_PATH" db) (cons "CHEZ_HTTP_HOST" "0.0.0.0") (cons "CHEZ_HTTP_PORT" "0"))
         '("serve")))
(define others
  (spawn "others" "tests/health-server-child.sps" '()
         '("127.0.0.1" "ok-open" "503" "pieces" "garbage" "long" "eof" "silent" "close")))
(define others6 (spawn "others6" "tests/health-server-child.sps" '() '("::1" "ok-open")))

;; A child that did not start fails the test below; port 1, where nothing
;; listens, then fails the tests that need it, and none raises.
(define serve-port (or (listening "serve" "0.0.0.0") 1))
(define (port-of mode) (or (listening "others" mode) 1))
(define (port6) (or (listening "others6" "ok-open") 1))

(test-equal "the server and the others listen"
  '(#t #t #t #t)
  (list (> serve-port 1) (> (port-of "ok-open") 1) (> (port-of "close") 1) (> (port6) 1)))

(dynamic-wind
  (lambda () #f)
  (lambda ()

    ;;; Against the real server

    (test-equal "the server, its default host: ok, 0, in well under the timer"
      '((0 ("ok") ()) quick)
      (quick (check (port-env serve-port))))

    (test-equal "the server on 0.0.0.0, health on 0.0.0.0: ok, 0, in well under the timer"
      '((0 ("ok") ()) quick)
      (quick (check (host-port-env "0.0.0.0" serve-port))))

    (test-equal "techo.sps health, TECHO_DB_PATH unset: 0, ok on standard output, nothing on standard error"
      '(0 "ok\n" "")
      (attempt (lambda ()
                 (techo "health-ok"
                        (list (cons "TECHO_DB_PATH" #f) (cons "CHEZ_HTTP_HOST" #f)
                              (cons "CHEZ_HTTP_PORT" (number->string serve-port)))
                        '("health")))))

    ;;; Against the others

    (let ((p (port-of "ok-open")))
      (test-equal "a 200 with the connection held open: ok at once, not at the end of the stream; the request's bytes as they arrive"
        (list '((0 ("ok") ()) quick) (request-to (s+ "127.0.0.1:" (number->string p))))
        (list (quick (check (port-env p)))
              (attempt (lambda () (poll 5000 10 (lambda () (let ((rs (requests "others" "ok-open")))
                                                             (and (= (length rs) 1) (car rs))))))))))

    (let ((p (port-of "ok-open")))
      (test-equal "0.0.0.0 is asked at 127.0.0.1: the Host says so"
        (list '((0 ("ok") ()) quick) (request-to (s+ "127.0.0.1:" (number->string p))))
        (list (quick (check (host-port-env "0.0.0.0" p)))
              (attempt (lambda () (poll 5000 10 (lambda () (let ((rs (requests "others" "ok-open")))
                                                             (and (= (length rs) 2) (cadr rs))))))))))

    (let ((p (port6)))
      (test-equal ":: is asked at ::1, in brackets in the Host"
        (list '((0 ("ok") ()) quick) (request-to (s+ "[::1]:" (number->string p))))
        (list (quick (check (host-port-env "::" p)))
              (attempt (lambda () (poll 5000 10 (lambda () (let ((rs (requests "others6" "ok-open")))
                                                             (and (= (length rs) 1) (car rs))))))))))

    (let ((p (port-of "pieces")))
      (test-equal "a status line in two pieces, 200 ms apart: ok"
        '((0 ("ok") ()) quick)
        (quick (check (port-env p)))))

    (let ((p (port-of "503")))
      (test-equal "a 503: 1, naming it"
        (list (fails (s+ "health: 127.0.0.1:" (number->string p) " answered 503, not 200")) 'quick)
        (quick (check (port-env p)))))

    (let ((p (port-of "garbage")))
      (test-equal "garbage: 1, no status line"
        (list (fails (s+ "health: 127.0.0.1:" (number->string p) " answered with no HTTP/1.x status line"))
              'quick)
        (quick (check (port-env p)))))

    (let ((p (port-of "long")))
      (test-equal "a status line over 256 bytes and no CRLF: 1, not waited for"
        (list (fails (s+ "health: 127.0.0.1:" (number->string p) " answered a status line over 256 bytes"))
              'quick)
        (quick (check (port-env p)))))

    (let ((p (port-of "eof")))
      (test-equal "closed after the request, no answer: 1"
        (list (fails (s+ "health: 127.0.0.1:" (number->string p) " closed the connection before a status line"))
              'quick)
        (quick (check (port-env p)))))

    (let ((p (port-of "close")))
      (test-equal "closed at once, unread: 1, the close met at the write or the read"
        '(1 () #t quick)
        (let ((r (quick (check (port-env p)))))
          (if (and (pair? r) (pair? (car r)) (= (length (car r)) 3))
              (let ((a (s+ "127.0.0.1:" (number->string p))) (res (car r)))
                (list (car res) (cadr res)
                      (and (= (length (caddr res)) 1)
                           (or (string=? (car (caddr res)) (s+ "health: " a " closed the connection before a status line"))
                               (starts? (car (caddr res)) (s+ "health: cannot read the answer from " a ": "))
                               (starts? (car (caddr res)) (s+ "health: cannot send the request to " a ": "))))
                      (cadr r)))
              r))))

    (let ((p (port-of "silent")))
      (test-equal "silence: 1 after about 3 seconds, no answer"
        (list (fails "health: no answer in 3 seconds") #t)
        (let ((r (check (port-env p))))
          (if (and (pair? r) (= (length r) 2) (number? (cadr r)))
              (list (car r) (or (and (>= (cadr r) 2900) (< (cadr r) 3600)) (list 'took (cadr r))))
              r))))

    ;; The connect itself never ends: a listener that accepts nothing, its
    ;; queue filled. The timer covers the connect, and what the connect
    ;; says after the end (it is cancelled) is dropped, not stepped.
    (test-equal "a connect that never completes: 1 after about 3 seconds, no answer"
      (list (fails "health: no answer in 3 seconds") #t)
      (attempt
       (lambda ()
         (let* ((server-loop (make-uv-loop))
                (server (make-uv-tcp server-loop)))
           (uv-tcp-bind! server "127.0.0.1" 0)
           (uv-listen! server 0 (lambda (err) #f))
           (let ((port (uv-tcp-getsockname-port server)))
             (for-each (lambda (i)
                         (let* ((l (make-uv-loop)) (t (make-uv-tcp l)) (tm (make-uv-timer l)))
                           (uv-tcp-connect! t "127.0.0.1" port (lambda (err) #f))
                           (uv-timer-start! tm (lambda (x) (uv-close! x)) 300 0)
                           (uv-run l 'once)))
                       '(1 2 3 4))
             (let ((r (check (port-env port))))
               (if (and (pair? r) (= (length r) 2) (number? (cadr r)))
                   (list (car r) (or (and (>= (cadr r) 2900) (< (cadr r) 3600)) (list 'took (cadr r))))
                   r)))))))

    ;;; Nothing listening

    (let ((p (guard (e (#t 1)) (free-port))))
      (test-equal "nothing listening: 1, refused, at once"
        (list (refused-at (s+ "127.0.0.1:" (number->string p))) 'quick)
        (quick (check (port-env p))))
      (test-equal "techo.sps health, nothing listening: 1, the line on standard error, nothing on standard output"
        (list 1 "" (s+ "health: cannot connect to 127.0.0.1:" (number->string p) ": connection refused\n"))
        (attempt (lambda () (techo "health-refused" (list (cons "TECHO_DB_PATH" #f) (cons "CHEZ_HTTP_HOST" #f)
                                                          (cons "CHEZ_HTTP_PORT" (number->string p)))
                                   '("health"))))))

    ;;; Settings

    (test-equal "CHEZ_HTTP_PORT 0: 2, health cannot know the port"
      '((2 () ("health: CHEZ_HTTP_PORT is 0, so health cannot know the server's port")) quick)
      (quick (check '(("CHEZ_HTTP_PORT" . "0")))))

    (test-equal "CHEZ_HTTP_PORT abc and 70000: 2, in the server's words for each"
      '((2 () ("health: expected a whole number in ASCII digits (CHEZ_HTTP_PORT)"))
        (2 () ("health: expected an exact integer within the field's bounds (CHEZ_HTTP_PORT)")))
      (map (lambda (v) (let ((r (check (list (cons "CHEZ_HTTP_PORT" v))))) (if (pair? r) (car r) r)))
           '("abc" "70000")))

    (test-equal "CHEZ_HTTP_HOST localhost: 2, not an IP literal, judged before any connect"
      '((2 () ("health: CHEZ_HTTP_HOST is not an IPv4 or IPv6 literal")) quick)
      (quick (check (host-port-env "localhost" serve-port))))

    (test-equal "CHEZ_HTTP_PORT abc, through techo.sps: 2, the line on standard error; serve refuses it in the same words"
      (list (list 2 "" "health: expected a whole number in ASCII digits (CHEZ_HTTP_PORT)\n")
            "techo: expected a whole number in ASCII digits (CHEZ_HTTP_PORT)\n")
      (attempt (lambda ()
                 (list (techo "health-abc" (list (cons "TECHO_DB_PATH" #f) (cons "CHEZ_HTTP_PORT" "abc"))
                              '("health"))
                       (caddr (techo "serve-abc" (list (cons "TECHO_DB_PATH" db) (cons "CHEZ_HTTP_PORT" "abc"))
                                     '("serve")))))))

    ;;; The command

    (test-equal "techo health extra: 2, the usage on standard error"
      (list 2 "" (s+ "techo: unexpected argument after health: extra\n" usage-text))
      (attempt (lambda () (techo "health-extra" (list (cons "TECHO_DB_PATH" #f)) '("health" "extra"))))))

  (lambda ()
    (kill! server "TERM")
    (kill! others "KILL")
    (kill! others6 "KILL")))

(test-end "health")

(exit (suite-exit-status runner))

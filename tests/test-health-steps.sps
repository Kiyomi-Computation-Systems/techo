#!r6rs
;;; The health-steps suite: slice 9b's table of `techo health`, (techo
;;; health-steps). All pure.
;;;
;;;   the table      machine-problems; the rows as data; every other pair
;;;                  raises, naming itself; a dropped row is found
;;;   every row      stepped from a state the start and the steps reach: its
;;;                  next state, its command, and the line it ends with
;;;   the start      the address mapping (0.0.0.0, ::), the server's refusal
;;;                  of a setting, port 0, what is no Address
;;;   the request    its bytes, an IPv6 host in brackets
;;;   the reader     several answers split at every point, and a byte at a
;;;                  time: the verdict is the whole answer's; through the
;;;                  step too; the 256-byte bound; a flood is not kept
;;;   the events     a malformed one raises; an ended run takes none
;;;   the diagram    .plans/machines/health.md is what the table renders
;;;
;;; Everything that can raise is computed under `attempt` or `raised-info`,
;;; and a raise comes out as a value the expectation never is.
(import (rnrs)
        (srfi :64)
        (techo-testing)
        (techo machine)
        (techo health-steps))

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

;; raised-info : (-> Any) -> (U 'no-raise (List Symbol String (Listof Any)) (List 'other String))
(define (raised-info thunk)
  (guard (e ((and (who-condition? e) (message-condition? e))
             (list (condition-who e) (condition-message e)
                   (if (irritants-condition? e) (condition-irritants e) '())))
            (#t (list 'other (describe e))))
    (thunk)
    'no-raise))

(define (read-file path)
  (attempt (lambda () (call-with-input-file path get-string-all))))

(define (string-index-of hay needle)
  (let ((n (string-length needle)) (h (string-length hay)))
    (let loop ((i 0))
      (cond ((> (+ i n) h) #f)
            ((string=? (substring hay i (+ i n)) needle) i)
            (else (loop (+ i 1)))))))

(define (s+ . xs) (apply string-append xs))
(define (bytes s) (string->utf8 s))
(define (repeat n s) (if (= n 0) "" (s+ s (repeat (- n 1) s))))

;; slice : Bytevector Natural Natural -> Bytevector
(define (slice bv from to)
  (let ((out (make-bytevector (- to from))))
    (bytevector-copy! bv from out 0 (- to from))
    out))

;;; Written out here, not computed by the library

(define REQ (bytes "GET /health HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nConnection: close\r\n\r\n"))
(define REQ6 (bytes "GET /health HTTP/1.1\r\nHost: [::1]:8080\r\nConnection: close\r\n\r\n"))
(define START '(start "127.0.0.1" 8080 3000))
(define ADDRESS '(address "127.0.0.1" 8080))

(define OK '(end (0 ("ok") ())))
(define (fails line) (list 'end (list 1 '() (list line))))
(define TIMEOUT (fails "health: no answer in 3 seconds"))
(define REFUSED (fails "health: cannot connect to 127.0.0.1:8080: connection refused"))
(define BAD-HOST '(end (2 () ("health: CHEZ_HTTP_HOST is not an IPv4 or IPv6 literal"))))
(define SEND-FAILED (fails "health: cannot send the request to 127.0.0.1:8080: broken pipe"))
(define CLOSED (fails "health: 127.0.0.1:8080 closed the connection before a status line"))
(define READ-FAILED (fails "health: cannot read the answer from 127.0.0.1:8080: connection reset by peer"))
(define GARBLED (fails "health: 127.0.0.1:8080 answered with no HTTP/1.x status line"))
(define TOO-LONG (fails "health: 127.0.0.1:8080 answered a status line over 256 bytes"))
(define (answered n) (fails (s+ "health: 127.0.0.1:8080 answered " n ", not 200")))
(define PORT-ZERO '(end (2 () ("health: CHEZ_HTTP_PORT is 0, so health cannot know the server's port"))))

;;; The driver

;; run : Address (Listof RawEvent) -> (U (List (Listof Command) State) (List 'raised String))
;; The commands, the start's first, and the state the last event left.
(define (run address events)
  (attempt
   (lambda ()
     (let-values (((s0 c0) (health-start address)))
       (let loop ((s s0) (cmds (list c0)) (es events))
         (if (null? es)
             (list (reverse cmds) s)
             (let-values (((s2 c) (health-step s (car es))))
               (loop s2 (cons c cmds) (cdr es)))))))))

;; commands : Address (Listof RawEvent) -> (U (Listof Command) (List 'raised String))
(define (commands address events)
  (let ((r (run address events)))
    (if (eq? (car r) 'raised) r (car r))))

;; state-after : Address (Listof RawEvent) -> (U State (List 'raised String))
(define (state-after address events)
  (let ((r (run address events)))
    (if (eq? (car r) 'raised) r (cadr r))))

;; as-the-shell : Address (Listof RawEvent) -> (U Command (List 'raised String))
;; What the shell does: feeds each event until the run has ended, and drops
;; the rest; an answer that leaves it reading ends with the end of the
;; stream. The last command.
(define (as-the-shell address events)
  (attempt
   (lambda ()
     (let-values (((s0 c0) (health-start address)))
       (let loop ((s s0) (c c0) (es events))
         (cond ((health-ended? s) c)
               ((null? es)
                (let-values (((s2 c2) (health-step s '(end-of-stream)))) c2))
               (else (let-values (((s2 c2) (health-step s (car es))))
                       (loop s2 c2 (cdr es))))))))))

(test-begin "health-steps")

;;; The table

(test-equal "the table has no problems: start connecting, end ended, every other pair listed"
  '()
  (attempt (lambda () (machine-problems health-machine '(connecting) '(ended) health-cant-happen))))

(test-equal "the states and the event kinds"
  '((connecting sending reading ended)
    (connected connect-failed bad-address sent send-failed more ok other-status garbled too-long
     end-of-stream read-failed timer))
  (attempt (lambda () (list health-states health-events))))

(test-equal "the rows, as data: fifteen"
  '((connecting connected sending send)
    (connecting connect-failed ended end)
    (connecting bad-address ended end)
    (connecting timer ended end)
    (sending sent reading read)
    (sending send-failed ended end)
    (sending timer ended end)
    (reading more reading wait)
    (reading ok ended end)
    (reading other-status ended end)
    (reading garbled ended end)
    (reading too-long ended end)
    (reading end-of-stream ended end)
    (reading read-failed ended end)
    (reading timer ended end))
  (attempt (lambda () (map (lambda (r) (list (car r) (cadr r) (caddr r) (cadddr r)))
                           (machine-rows health-machine)))))

(test-equal "dropping a row is found (the check on the table can fail)"
  '((unlisted-gap sending timer))
  (attempt
   (lambda ()
     (filter (lambda (p) (eq? (car p) 'unlisted-gap))
             (machine-problems
              (make-machine (filter (lambda (r) (not (and (eq? (car r) 'sending) (eq? (cadr r) 'timer))))
                                    (machine-rows health-machine)))
              '(connecting) '(ended) health-cant-happen)))))

(test-equal "the can't-happen list is every other pair of a live state: 3 x 13 - 15"
  24
  (attempt (lambda () (length health-cant-happen))))

(test-equal "every can't-happen pair carries a reason"
  '()
  (attempt
   (lambda ()
     (filter (lambda (c) (not (and (= (length c) 3) (string? (caddr c)) (> (string-length (caddr c)) 0))))
             health-cant-happen))))

(test-equal "every can't-happen pair raises in machine-step, naming it"
  '()
  (attempt
   (lambda ()
     (filter (lambda (r) (not (equal? (cadr r) (list 'machine-step "no row for this state and event"
                                                     (list (car (car r)) (cadr (car r)))))))
             (map (lambda (c)
                    (list c (raised-info
                             (lambda () (machine-step health-machine (cons (car c) '()) (cons (cadr c) '()))))))
                  health-cant-happen)))))

(test-equal "no path from the start reaches reading but through sending: nothing is read before the request is sent"
  '(sending)
  (attempt (lambda ()
             (fold-left (lambda (acc r) (if (and (eq? (caddr r) 'reading) (not (eq? (car r) 'reading))
                                                 (not (memq (car r) acc)))
                                            (cons (car r) acc)
                                            acc))
                        '() (machine-rows health-machine)))))

;;; Every row, stepped

(test-equal "start: arm 3 s and connect, from connecting"
  (list (list START) 'connecting)
  (let ((r (run ADDRESS '())))
    (if (eq? (car r) 'raised) r (list (car r) (car (cadr r))))))

(test-equal "connecting, connected: send the request, its bytes written out"
  (list START (list 'send REQ))
  (commands ADDRESS '((connected))))

(test-equal "connecting, connect-failed: ends 1, naming the address and libuv's words"
  (list START REFUSED)
  (commands ADDRESS '((connect-failed "connection refused"))))

(test-equal "connecting, bad-address: ends 2, in the server's words for the host"
  (list START BAD-HOST)
  (commands ADDRESS '((bad-address))))

(test-equal "connecting, timer: ends 1, no answer in 3 seconds"
  (list START TIMEOUT)
  (commands ADDRESS '((timer))))

(test-equal "sending, sent: start reading"
  (list START (list 'send REQ) '(read))
  (commands ADDRESS '((connected) (sent))))

(test-equal "sending, send-failed: ends 1"
  (list START (list 'send REQ) SEND-FAILED)
  (commands ADDRESS '((connected) (send-failed "broken pipe"))))

(test-equal "sending, timer: ends 1"
  (list START (list 'send REQ) TIMEOUT)
  (commands ADDRESS '((connected) (timer))))

(define READING '((connected) (sent)))
(define (reading-then . events) (append READING events))

(test-equal "reading, more: wait; then the rest of a 200's line: ends 0 with ok"
  (list START (list 'send REQ) '(read) '(wait) OK)
  (commands ADDRESS (reading-then (list 'bytes (bytes "HTTP/1.1 2"))
                                  (list 'bytes (bytes "00 OK\r\nContent-Length: 15\r\n")))))

(test-equal "reading, ok at once: ends 0 with ok, nothing after the line looked at"
  OK
  (as-the-shell ADDRESS (reading-then (list 'bytes (bytes "HTTP/1.1 200 OK\r\n\x0;\xff;garbage")))))

(test-equal "reading, other-status: ends 1 naming the status"
  (list START (list 'send REQ) '(read) (answered "503"))
  (commands ADDRESS (reading-then (list 'bytes (bytes "HTTP/1.1 503 Service Unavailable\r\n")))))

(test-equal "reading, garbled: ends 1"
  (list START (list 'send REQ) '(read) GARBLED)
  (commands ADDRESS (reading-then (list 'bytes (bytes "SSH-2.0-OpenSSH_9.6\r\n")))))

(test-equal "reading, too-long: ends 1"
  (list START (list 'send REQ) '(read) TOO-LONG)
  (commands ADDRESS (reading-then (list 'bytes (bytes (s+ "HTTP/1.1 200 " (repeat 300 "x")))))))

(test-equal "reading, end-of-stream: ends 1"
  (list START (list 'send REQ) '(read) CLOSED)
  (commands ADDRESS (reading-then '(end-of-stream))))

(test-equal "reading, end-of-stream after part of a line: ends 1, the same"
  (list START (list 'send REQ) '(read) '(wait) CLOSED)
  (commands ADDRESS (reading-then (list 'bytes (bytes "HTTP/1.1 200 OK")) '(end-of-stream))))

(test-equal "reading, read-failed: ends 1"
  (list START (list 'send REQ) '(read) READ-FAILED)
  (commands ADDRESS (reading-then '(read-failed "connection reset by peer"))))

(test-equal "reading, timer: ends 1"
  (list START (list 'send REQ) '(read) '(wait) TIMEOUT)
  (commands ADDRESS (reading-then (list 'bytes (bytes "HTTP/1.1")) '(timer))))

(test-equal "every ending's state is ended, and its result is its command's"
  '((0 ("ok") ()) #t)
  (let ((s (state-after ADDRESS (reading-then (list 'bytes (bytes "HTTP/1.1 200 OK\r\n"))))))
    (attempt (lambda () (list (health-result s) (health-ended? s))))))

;;; The start

(test-equal "the address mapping: 0.0.0.0 asks 127.0.0.1, :: asks ::1, any other as given"
  '("127.0.0.1" "::1" "127.0.0.1" "10.1.2.3" "::1" "fe80::1" "localhost" "0.0.0.1")
  (attempt (lambda () (map health-connect-host
                           '("0.0.0.0" "::" "127.0.0.1" "10.1.2.3" "::1" "fe80::1" "localhost" "0.0.0.1")))))

(test-equal "the start maps the host: 0.0.0.0 connects to 127.0.0.1, :: to ::1, the port as given"
  '(((start "127.0.0.1" 8080 3000)) ((start "::1" 9 3000)) ((start "10.0.0.2" 65535 3000)))
  (map (lambda (a) (commands a '()))
       '((address "0.0.0.0" 8080) (address "::" 9) (address "10.0.0.2" 65535))))

(test-equal "the start: a setting the server refused ends 2 at once, in the server's words"
  (list '((end (2 () ("health: expected a whole number in ASCII digits (CHEZ_HTTP_PORT)")))) #t)
  (let ((r (run '(refused "expected a whole number in ASCII digits (CHEZ_HTTP_PORT)") '())))
    (if (eq? (car r) 'raised) r (list (car r) (health-ended? (cadr r))))))

(test-equal "the start: port 0 ends 2 at once, health cannot know the port"
  (list (list PORT-ZERO) #t)
  (let ((r (run '(address "127.0.0.1" 0) '())))
    (if (eq? (car r) 'raised) r (list (car r) (health-ended? (cadr r))))))

(test-equal "the start: what is no Address raises, who health-start"
  '(health-start health-start health-start health-start health-start health-start)
  (map (lambda (a) (let ((r (raised-info (lambda () (health-start a))))) (if (pair? r) (car r) r)))
       '((address "127.0.0.1" 65536) (address "127.0.0.1" -1) (address 127 8080)
         (refused 7) (address "127.0.0.1") nonsense)))

;;; The request

(test-equal "the request: exactly GET /health HTTP/1.1, Host, Connection: close"
  REQ
  (attempt (lambda () (health-request "127.0.0.1" 8080))))

(test-equal "the request to an IPv6 host puts it in brackets"
  REQ6
  (attempt (lambda () (health-request "::1" 8080))))

(test-equal "the authority: H:P, an IPv6 host in brackets"
  '("127.0.0.1:8080" "[::1]:8080" "[fe80::1%lo]:1")
  (attempt (lambda () (list (health-authority "127.0.0.1" 8080) (health-authority "::1" 8080)
                            (health-authority "fe80::1%lo" 1)))))

(test-equal "from ::, the request is sent to [::1], and a line names it so"
  (list (list 'start "::1" 8080 3000) (list 'send REQ6)
        '(end (1 () ("health: cannot connect to [::1]:8080: connection refused"))))
  (list (car (commands '(address "::" 8080) '()))
        (cadr (commands '(address "::" 8080) '((connected))))
        (cadr (commands '(address "::" 8080) '((connect-failed "connection refused"))))))

;;; The status-line reader

;; feed-split : Bytevector (Listof Natural) -> Verdict
;; ANSWER cut at the points CUTS (ascending), fed piece by piece; the first
;; verdict that is not more, or more.
(define (feed-split answer cuts)
  (let loop ((kept (make-bytevector 0)) (from 0) (cuts (append cuts (list (bytevector-length answer)))))
    (if (null? cuts)
        'more
        (let* ((kept (status-line-feed kept (slice answer from (car cuts))))
               (v (status-line-verdict kept)))
          (if (eq? v 'more) (loop kept (car cuts) (cdr cuts)) v)))))

(define (iota n) (let loop ((i (- n 1)) (acc '())) (if (< i 0) acc (loop (- i 1) (cons i acc)))))

;; every-split : Bytevector -> (Listof Verdict)    the distinct verdicts over every cut
(define (every-split answer)
  (let ((n (bytevector-length answer)))
    (fold-left (lambda (acc v) (if (member v acc) acc (append acc (list v))))
               '()
               (append (map (lambda (i) (feed-split answer (list i))) (iota (+ n 1)))
                       (list (feed-split answer (iota n)))))))

;; every-pair-split : Bytevector -> (Listof Verdict)    over every two cuts
(define (every-pair-split answer)
  (let ((n (bytevector-length answer)))
    (fold-left (lambda (acc i)
                 (fold-left (lambda (acc j)
                              (let ((v (feed-split answer (list i j))))
                                (if (member v acc) acc (append acc (list v)))))
                            acc (filter (lambda (j) (>= j i)) (iota (+ n 1)))))
               '() (iota (+ n 1)))))

(define line-256 (s+ "HTTP/1.1 200 " (repeat 243 "r")))
(define line-257 (s+ line-256 "r"))

;; The answers, each with the one verdict every split must give.
(define answers
  (list (list "a 200, headers and a body after it"
              (bytes "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 15\r\n\r\n{\"status\":\"ok\"}")
              '(status 200))
        (list "a 503" (bytes "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\n\r\n") '(status 503))
        (list "a 400" (bytes "HTTP/1.1 400 Bad Request\r\n\r\n") '(status 400))
        (list "HTTP/1.0" (bytes "HTTP/1.0 200 OK\r\n\r\n") '(status 200))
        (list "no reason phrase" (bytes "HTTP/1.1 204\r\n\r\n") '(status 204))
        (list "a garbage line" (bytes "SSH-2.0-OpenSSH_9.6\r\n") 'garbled)
        (list "HTTP/2" (bytes "HTTP/2 200\r\n") 'garbled)
        (list "HTTP/2.0" (bytes "HTTP/2.0 200 OK\r\n\r\n") 'garbled)
        (list "HTTP/1,1" (bytes "HTTP/1,1 200 OK\r\n\r\n") 'garbled)
        (list "a two-digit status" (bytes "HTTP/1.1 20 OK\r\n") 'garbled)
        (list "a four-digit status" (bytes "HTTP/1.1 2000 OK\r\n") 'garbled)
        (list "lower case" (bytes "http/1.1 200 OK\r\n") 'garbled)
        (list "two spaces" (bytes "HTTP/1.1  200 OK\r\n") 'garbled)
        (list "an empty line" (bytes "\r\nHTTP/1.1 200 OK\r\n") 'garbled)
        (list "a line of 256 bytes" (bytes (s+ line-256 "\r\n")) '(status 200))
        (list "a line of 257 bytes" (bytes (s+ line-257 "\r\n")) 'too-long)
        (list "300 bytes, no line end" (bytes (s+ "HTTP/1.1 200 " (repeat 300 "x"))) 'too-long)
        (list "a bare LF is no line end" (bytes "HTTP/1.1 200 OK\n") 'more)
        (list "a bare CR is no line end" (bytes "HTTP/1.1 200 OK\rX") 'more)
        (list "an empty stream" (make-bytevector 0) 'more)))

(test-equal "the 256 and 257 byte lines are what they say"
  '(256 257)
  (list (string-length line-256) (string-length line-257)))

(for-each
 (lambda (a)
   (test-equal (s+ "the reader, " (car a) ": the one verdict at every cut and a byte at a time")
     (list (caddr a))
     (attempt (lambda () (every-split (cadr a))))))
 answers)

(for-each
 (lambda (a)
   (when (< (bytevector-length (cadr a)) 100)
     (test-equal (s+ "the reader, " (car a) ": the one verdict at every two cuts")
       (list (caddr a))
       (attempt (lambda () (every-pair-split (cadr a)))))))
 answers)

;; through-the-step : Bytevector (Listof Natural) -> Command
(define (through-the-step answer cuts)
  (let loop ((from 0) (cuts (append cuts (list (bytevector-length answer)))) (events '()))
    (if (null? cuts)
        (as-the-shell ADDRESS (append READING (reverse events)))
        (loop (car cuts) (cdr cuts) (cons (list 'bytes (slice answer from (car cuts))) events)))))

;; The ending each answer must reach through the step, whatever the cut.
(define endings
  (list OK (answered "503") (answered "400") OK (answered "204")
        GARBLED GARBLED GARBLED GARBLED GARBLED GARBLED GARBLED GARBLED GARBLED
        OK TOO-LONG TOO-LONG CLOSED CLOSED CLOSED))

(test-equal "the answers and their endings are as many"
  (length answers) (length endings))

(for-each
 (lambda (a ending)
   (test-equal (s+ "through the step, " (car a) ": the one ending at every cut")
     (list ending)
     (attempt (lambda ()
                (let ((n (bytevector-length (cadr a))))
                  (fold-left (lambda (acc c) (if (member c acc) acc (append acc (list c))))
                             '()
                             (append (map (lambda (i) (through-the-step (cadr a) (list i))) (iota (+ n 1)))
                                     (list (through-the-step (cadr a) (iota n))))))))))
 answers endings)

(test-equal "a flood is not kept: 258 bytes at most, the line's 256, its CRLF"
  '(258 258)
  (attempt (lambda ()
             (let ((k (status-line-feed (make-bytevector 0) (make-bytevector 100000 65))))
               (list (bytevector-length k) (bytevector-length (status-line-feed k (make-bytevector 10 65))))))))

(test-equal "the bound is 256 bytes"
  256
  (attempt (lambda () health-status-line-limit)))

;;; The events

(test-equal "a malformed event raises, who health-step"
  '(health-step health-step health-step health-step health-step health-step)
  (let ((s (state-after ADDRESS READING)))
    (map (lambda (e) (let ((r (raised-info (lambda () (health-step s e))))) (if (pair? r) (car r) r)))
         '((bytes "not bytes") (bytes) (connect-failed) (read-failed 7) (timer now) (nonsense)))))

(test-equal "an ended run takes no event: machine-step's violation"
  '(machine-step "no row for this state and event" (ended timer))
  (let ((s (state-after ADDRESS '((timer)))))
    (raised-info (lambda () (health-step s '(timer))))))

(test-equal "an event its state cannot get raises, naming the pair: bytes before the request is sent"
  '(machine-step "no row for this state and event" (sending more))
  (let ((s (state-after ADDRESS '((connected)))))
    (raised-info (lambda () (health-step s (list 'bytes (bytes "HTTP/1.1 2")))))))

(test-equal "health-result of a run that has not ended raises, who health-result"
  'health-result
  (let ((s (state-after ADDRESS '((connected)))))
    (let ((r (raised-info (lambda () (health-result s))))) (if (pair? r) (car r) r))))

(define (written x) (call-with-string-output-port (lambda (p) (write x p))))

(test-equal "the step is pure: one state stepped twice by one piece gives one next state, and the state stepped from is as it was"
  '(#t #t)
  (attempt (lambda ()
             (let* ((s (state-after ADDRESS (reading-then (list 'bytes (bytes "HTTP/1.1 2")))))
                    (before (written s)))
               (let-values (((a ca) (health-step s (list 'bytes (bytes "0")))))
                 (let-values (((b cb) (health-step s (list 'bytes (bytes "0")))))
                   (list (equal? (list a ca) (list b cb)) (string=? before (written s)))))))))

;;; The diagram, held to its file

(test-equal ".plans/machines/health.md is what the table renders"
  (attempt (lambda () (health-document)))
  (read-file ".plans/machines/health.md"))

(test-equal "the health document shows the diagram, the rows and the endings"
  '(#t #t #t #t #t #t)
  (let ((doc (attempt (lambda () (health-document)))))
    (map (lambda (needle) (and (string? doc) (string-index-of doc needle) #t))
         (list "Generated from the table in `src/techo/health-steps.sls`. Do not edit.\n"
               "stateDiagram-v2\n"
               "    connecting --> sending: connected\n"
               "| reading | more | reading | wait |\n"
               "| other-status | 1 | `health: A answered N, not 200` |\n"
               "| timer | 1 | `health: no answer in 3 seconds` |\n"))))

(test-end "health-steps")

(exit (suite-exit-status runner))

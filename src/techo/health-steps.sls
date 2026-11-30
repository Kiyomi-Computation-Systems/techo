#!r6rs
;;; (techo health-steps): `techo health` as a table and its pure step
;;; (slice 9b; ADR-0007; the plan's review, P2). Nothing here opens a
;;; socket, reads the environment or a clock: (techo health) is the shell,
;;; runs a libuv loop of its own, performs each command and feeds back what
;;; happened. Every line the person reads is made here.
;;;
;;; The shell's loop
;;; ----------------
;;;   (let-values (((s cmd) (health-start address)))
;;;     perform cmd; then, for each event e while (not (health-ended? s)):
;;;       (let-values (((s2 cmd2) (health-step s e))) set s to s2, perform cmd2)
;;;     and (health-result s) once the loop has run out)
;;; An event that comes after the run has ended (a cancelled connect or
;;; write reporting in while the handles close) is dropped by the shell: an
;;; ended state takes no event.
;;;
;;; Address: (U (List 'address String Natural) (List 'refused String))
;;;   what chez-http-server's address-from-environment gave: the host and
;;;   the port; or its refusal of a setting, in the server's own words
;;;   (server-config-refusal's), which ends the run at once with exit 2, as
;;;   does port 0: health cannot know the port the kernel gave the server.
;;;
;;; Command, what the shell performs:
;;;   (start Host Port Ms)  arm a timer for Ms, and connect to Host, Port
;;;   (send Bytevector)     write the request
;;;   (read)                start reading
;;;   (wait)                nothing: wait for the next event
;;;   (end Result)          close the timer and the connection: the run is over
;;;
;;; RawEvent, what the shell feeds back (Why is libuv's text for an error):
;;;   (connected) (connect-failed Why) (bad-address)
;;;   (sent) (send-failed Why)
;;;   (bytes Bytevector) (end-of-stream) (read-failed Why)
;;;   (timer)
;;; bad-address is the connect's refusal of a host that is no IPv4 or IPv6
;;; literal: libuv's own parse, the one the server's bind makes. (bytes
;;; ...) is one piece of the answer as it arrived: the step adds it to what
;;; came before and reads the first line (status-line-verdict), and the
;;; table's event is the verdict: more, ok, other-status, garbled or
;;; too-long.
;;;
;;; Result: (List Status (Listof String) (Listof String))
;;;   the exit status, the lines for standard output, those for standard
;;;   error: (0 ("ok") ()) on a 200, else one line on standard error, 1, or
;;;   2 for a setting refused.
(library (techo health-steps)
  (export health-machine health-states health-events health-cant-happen
          health-status-line-limit health-timeout-ms
          health-connect-host health-authority health-request
          status-line-feed status-line-verdict
          health-start health-step health-ended? health-result health-document)
  (import (rnrs)
          (techo machine))

  (define (s+ . xs) (apply string-append xs))

  ;; health-timeout-ms : Natural
  ;; How long a run may take, from its start: 3 seconds.
  (define health-timeout-ms 3000)

  ;; health-status-line-limit : Natural
  ;; The longest status line waited for, in bytes, without its CRLF.
  (define health-status-line-limit 256)

  ;;; The address and the request

  ;; health-connect-host : String -> String
  ;; The host to connect to for the server's CHEZ_HTTP_HOST: 0.0.0.0, every
  ;; IPv4 address, is asked at 127.0.0.1; ::, every IPv6 one, at ::1. Any
  ;; other as given: the connect judges it.
  (define (health-connect-host host)
    (cond ((string=? host "0.0.0.0") "127.0.0.1")
          ((string=? host "::") "::1")
          (else host)))

  ;; health-authority : String Natural -> String
  ;; HOST:PORT, an IPv6 host (one with a colon) in brackets.
  (define (health-authority host port)
    (let ((p (number->string port)))
      (if (exists (lambda (c) (char=? c #\:)) (string->list host))
          (s+ "[" host "]:" p)
          (s+ host ":" p))))

  ;; health-request : String Natural -> Bytevector
  ;; The request's bytes: GET /health over HTTP/1.1, with Host, which the
  ;; server wants, and Connection: close.
  (define (health-request host port)
    (string->utf8 (s+ "GET /health HTTP/1.1\r\nHost: " (health-authority host port)
                      "\r\nConnection: close\r\n\r\n")))

  ;;; The status-line reader

  ;; kept-limit : Natural     the line's bytes and its CRLF
  (define kept-limit (+ health-status-line-limit 2))

  ;; status-line-feed : Bytevector Bytevector -> Bytevector
  ;; KEPT, the bytes kept so far, with PIECE after them, up to kept-limit
  ;; bytes in all: no byte past the longest line and its CRLF is kept.
  (define (status-line-feed kept piece)
    (let* ((have (bytevector-length kept))
           (take (min (bytevector-length piece) (max 0 (- kept-limit have))))
           (out (make-bytevector (+ have take))))
      (bytevector-copy! kept 0 out 0 have)
      (bytevector-copy! piece 0 out have take)
      out))

  ;; Verdict is (U 'more (List 'status Natural) 'garbled 'too-long)

  ;; status-line-verdict : Bytevector -> Verdict
  ;; The verdict on the answer's first bytes, KEPT. more: no CRLF yet, and
  ;; the line could still be short enough. A line through its CRLF, of at
  ;; most health-status-line-limit bytes: (status N) when it is HTTP/1.x,
  ;; a space and a three-digit status, then the end or a space; else
  ;; garbled. too-long: the line passes the limit with no CRLF. Once it is
  ;; not more, no byte added after changes it, so a verdict does not
  ;; depend on where the answer was cut.
  (define (status-line-verdict kept)
    (let ((n (min (bytevector-length kept) kept-limit)))
      (let find ((i 0))
        (cond ((>= (+ i 1) n) (if (>= n kept-limit) 'too-long 'more))
              ((and (= (bytevector-u8-ref kept i) 13) (= (bytevector-u8-ref kept (+ i 1)) 10))
               (judge-line kept i))
              (else (find (+ i 1)))))))

  (define (digit? b) (and (>= b 48) (<= b 57)))
  (define (byte-at bv i) (bytevector-u8-ref bv i))

  ;; judge-line : Bytevector Natural -> Verdict
  ;; The first LEN bytes of BV, a whole line.
  (define (judge-line bv len)
    (let ((prefix (string->utf8 "HTTP/1.")))
      (if (and (>= len 12)
               (let loop ((i 0))
                 (or (= i 7) (and (= (byte-at bv i) (byte-at prefix i)) (loop (+ i 1)))))
               (digit? (byte-at bv 7))
               (= (byte-at bv 8) 32)
               (digit? (byte-at bv 9)) (digit? (byte-at bv 10)) (digit? (byte-at bv 11))
               (or (= len 12) (= (byte-at bv 12) 32)))
          (list 'status (+ (* 100 (- (byte-at bv 9) 48))
                           (* 10 (- (byte-at bv 10) 48))
                           (- (byte-at bv 11) 48)))
          'garbled)))

  ;;; The table

  ;; Data of a live state: (List Host Port Kept), the host connected to, its
  ;; port and the answer's bytes so far. Of ended: the Result.
  (define (d-host d) (car d))
  (define (d-port d) (cadr d))
  (define (d-kept d) (caddr d))
  (define (authority d) (health-authority (d-host d) (d-port d)))

  ;; health-states : (Listof Symbol)
  (define health-states '(connecting sending reading ended))

  ;; health-events : (Listof Symbol)     the table's event kinds
  (define health-events
    '(connected connect-failed bad-address sent send-failed more ok other-status garbled too-long
      end-of-stream read-failed timer))

  ;; endings : (Listof (List Symbol Natural (String String -> String) String))
  ;; For each event that ends a run: its exit status, its line from the
  ;; address A and the event's word W, and what W is, for the document.
  (define endings
    (list
     (list 'ok 0 (lambda (a w) "ok") "")
     (list 'connect-failed 1 (lambda (a w) (s+ "health: cannot connect to " a ": " w)) "WHY")
     (list 'bad-address 2 (lambda (a w) "health: CHEZ_HTTP_HOST is not an IPv4 or IPv6 literal") "")
     (list 'send-failed 1 (lambda (a w) (s+ "health: cannot send the request to " a ": " w)) "WHY")
     (list 'other-status 1 (lambda (a w) (s+ "health: " a " answered " w ", not 200")) "N")
     (list 'garbled 1 (lambda (a w) (s+ "health: " a " answered with no HTTP/1.x status line")) "")
     (list 'too-long 1
           (lambda (a w) (s+ "health: " a " answered a status line over "
                             (number->string health-status-line-limit) " bytes"))
           "")
     (list 'end-of-stream 1 (lambda (a w) (s+ "health: " a " closed the connection before a status line")) "")
     (list 'read-failed 1 (lambda (a w) (s+ "health: cannot read the answer from " a ": " w)) "WHY")
     (list 'timer 1
           (lambda (a w) (s+ "health: no answer in " (number->string (div health-timeout-ms 1000)) " seconds"))
           "")))

  ;; ending : Symbol String String -> Result
  (define (ending kind a w)
    (let ((e (assq kind endings)))
      (let ((line ((caddr e) a w)))
        (if (= (cadr e) 0)
            (list 0 (list line) '())
            (list (cadr e) '() (list line))))))

  ;;; The rows' updates: (Data EventData -> Data)

  (define (same d e) d)
  ;; ends : Symbol (EventData -> String) -> Update     to ended: the Result
  (define (ends kind word)
    (lambda (d e) (ending kind (authority d) (word e))))
  (define (no-word e) "")
  (define (why e) (car e))                              ; (Why)
  (define (status-of e) (number->string (cadr (cadr e)))) ; (Kept (status N))
  ;; keep : Update     the bytes so far, the piece added
  (define (keep d e) (list (d-host d) (d-port d) (car e)))

  ;; health-rows : (Listof Row)
  ;; Row is (state event next command update), as (techo machine) takes it.
  (define health-rows
    (list
     (list 'connecting 'connected 'sending 'send same)
     (list 'connecting 'connect-failed 'ended 'end (ends 'connect-failed why))
     (list 'connecting 'bad-address 'ended 'end (ends 'bad-address no-word))
     (list 'connecting 'timer 'ended 'end (ends 'timer no-word))
     (list 'sending 'sent 'reading 'read same)
     (list 'sending 'send-failed 'ended 'end (ends 'send-failed why))
     (list 'sending 'timer 'ended 'end (ends 'timer no-word))
     (list 'reading 'more 'reading 'wait keep)
     (list 'reading 'ok 'ended 'end (ends 'ok no-word))
     (list 'reading 'other-status 'ended 'end (ends 'other-status status-of))
     (list 'reading 'garbled 'ended 'end (ends 'garbled no-word))
     (list 'reading 'too-long 'ended 'end (ends 'too-long no-word))
     (list 'reading 'end-of-stream 'ended 'end (ends 'end-of-stream no-word))
     (list 'reading 'read-failed 'ended 'end (ends 'read-failed why))
     (list 'reading 'timer 'ended 'end (ends 'timer no-word))))

  ;; health-machine : Machine
  (define health-machine (make-machine health-rows))

  ;; possible : (Listof (Pair Symbol (Listof Symbol)))
  ;; The event kinds the shell can feed in each live state: it connects
  ;; once, writes once the connect is made, and reads once the write is
  ;; done; the timer runs throughout.
  (define possible
    '((connecting connected connect-failed bad-address timer)
      (sending sent send-failed timer)
      (reading more ok other-status garbled too-long end-of-stream read-failed timer)))

  ;; health-cant-happen : (Listof (List Symbol Symbol String))
  ;; Every other pair of a live state and an event kind, with its reason.
  (define health-cant-happen
    (apply append
           (map (lambda (entry)
                  (map (lambda (k)
                         (list (car entry) k
                               (s+ "the shell never feeds " (symbol->string k) " in "
                                   (symbol->string (car entry)))))
                       (filter (lambda (k) (not (memq k (cdr entry)))) health-events)))
                possible)))

  ;;; The steps

  (define (port-number? p) (and (integer? p) (exact? p) (<= 0 p 65535)))

  ;; health-start : Address -> (values State Command)
  ;; Raises an assertion violation, who health-start, on what is no Address.
  (define (health-start address)
    (cond
      ((and (list? address) (= (length address) 2) (eq? (car address) 'refused)
            (string? (cadr address)))
       (ended-at-once (list 2 '() (list (s+ "health: " (cadr address))))))
      ((and (list? address) (= (length address) 3) (eq? (car address) 'address)
            (string? (cadr address)) (port-number? (caddr address)))
       (let ((port (caddr address)))
         (if (= port 0)
             (ended-at-once
              (list 2 '() (list "health: CHEZ_HTTP_PORT is 0, so health cannot know the server's port")))
             (let ((host (health-connect-host (cadr address))))
               (values (cons 'connecting (list host port (make-bytevector 0)))
                       (list 'start host port health-timeout-ms))))))
      (else (assertion-violation 'health-start "not an Address" address))))

  (define (ended-at-once result)
    (values (cons 'ended result) (list 'end result)))

  ;; event? : Any -> Boolean     a RawEvent
  (define (event? e)
    (and (pair? e) (list? e)
         (case (car e)
           ((connected bad-address sent end-of-stream timer) (null? (cdr e)))
           ((connect-failed send-failed read-failed) (and (= (length e) 2) (string? (cadr e))))
           ((bytes) (and (= (length e) 2) (bytevector? (cadr e))))
           (else #f))))

  ;; verdict-kind : Verdict -> Symbol
  (define (verdict-kind v)
    (cond ((eq? v 'more) 'more)
          ((equal? v '(status 200)) 'ok)
          ((pair? v) 'other-status)
          (else v)))

  ;; table-event : State RawEvent -> Event
  ;; The table's event: a piece of the answer becomes the verdict's kind,
  ;; carrying the bytes so far and the verdict; any other is as fed.
  (define (table-event s e)
    (if (and (eq? (car e) 'bytes) (pair? s) (memq (car s) '(connecting sending reading)))
        (let* ((kept (status-line-feed (d-kept (cdr s)) (cadr e)))
               (v (status-line-verdict kept)))
          (list (verdict-kind v) kept v))
        e))

  ;; health-step : State RawEvent -> (values State Command)
  ;; The next state, and its command. An assertion violation, who
  ;; health-step, for what is no RawEvent; machine-step's, naming the
  ;; pair, for an event the state cannot get, and for any event once the
  ;; run has ended.
  (define (health-step s e)
    (unless (event? e)
      (assertion-violation 'health-step "not an event" e))
    (let-values (((next command) (machine-step health-machine s (table-event s e))))
      (values next (shell-command command))))

  ;; shell-command : (Pair Symbol Data) -> Command
  (define (shell-command c)
    (case (car c)
      ((send) (list 'send (health-request (d-host (cdr c)) (d-port (cdr c)))))
      ((end) (list 'end (cdr c)))
      (else (list (car c)))))

  ;; health-ended? : State -> Boolean
  (define (health-ended? s) (and (pair? s) (eq? (car s) 'ended)))

  ;; health-result : State -> Result
  ;; Raises, who health-result, on a state that has not ended.
  (define (health-result s)
    (unless (health-ended? s)
      (assertion-violation 'health-result "the run has not ended" s))
    (cdr s))

  ;;; The document

  (define (table-line cells)
    (string-append "| " (fold-left (lambda (acc c) (string-append acc " | " c))
                                  (car cells) (cdr cells))
                   " |\n"))

  ;; health-document : -> String
  ;; The text of .plans/machines/health.md, rendered from the table.
  (define (health-document)
    (string-append
     "# The health machine\n\n"
     "Generated from the table in `src/techo/health-steps.sls`. Do not edit.\n"
     "Regenerate with `scripts/guix-env make machines`; "
     "a test fails when this file differs.\n\n"
     "`techo health`: one request to the running server's `/health`, on a libuv\n"
     "loop of its own. It opens no database and takes no lock. It asks where the\n"
     "server listens by the server's own reading, chez-http-server's\n"
     "`address-from-environment`: `CHEZ_HTTP_HOST` (`0.0.0.0` is asked at\n"
     "`127.0.0.1`, `::` at `::1`) and `CHEZ_HTTP_PORT`. A setting the server\n"
     "refuses ends the run before the table, in the server's words, and so does\n"
     "port 0: both exit 2.\n\n"
     "The start arms a timer of " (number->string (div health-timeout-ms 1000)) " seconds and connects. "
     "The request is\n"
     "`GET /health HTTP/1.1` with `Host` and `Connection: close`; the answer is read\n"
     "once it is sent. The run ends at the first whole status line, through its\n"
     "CRLF, and never waits for the end of the stream. Each piece of the answer is\n"
     "added to what came before; at most the line's "
     (number->string health-status-line-limit) " bytes and its CRLF are\n"
     "kept. The event is the verdict on the first line: `more` (no whole line\n"
     "yet), `ok` (a 200), `other-status`, `garbled` (no HTTP/1.x status line) or\n"
     "`too-long`. At the end the shell closes the timer and the connection, so a\n"
     "success never waits for the timer, and drops whatever reports in after.\n\n"
     "```mermaid\n"
     (machine->mermaid health-machine)
     "```\n\n"
     "## The rows\n\n"
     "Any other pair cannot happen: the step raises.\n\n"
     (table-line '("State" "Event" "Next" "Command"))
     "|---|---|---|---|\n"
     (apply string-append
            (map (lambda (r)
                   (table-line (map symbol->string (list (car r) (cadr r) (caddr r) (cadddr r)))))
                 health-rows))
     "\n## What each ending says\n\n"
     "`A` is the address asked, `HOST:PORT`, an IPv6 host in brackets. `WHY` is\n"
     "libuv's text for the error, `N` the status. Exit 0 prints on standard\n"
     "output; any other on standard error.\n\n"
     (table-line '("Ending" "Exit" "Line"))
     "|---|---|---|\n"
     (table-line (list "a setting the server refuses" "2" "`health: ` and the server's reason"))
     (table-line (list "port 0" "2"
                       (s+ "`" (car (caddr (let-values (((s c) (health-start '(address "H" 0))))
                                             (health-result s))))
                           "`")))
     (apply string-append
            (map (lambda (e)
                   (table-line (list (symbol->string (car e)) (number->string (cadr e))
                                     (s+ "`" ((caddr e) "A" (cadddr e)) "`"))))
                 endings))))
)

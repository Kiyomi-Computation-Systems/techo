#!r6rs
;;; The normalise routes suite (slice 12, task 1): POST /v1/tags/normalise
;;; of (techo node-routes), served as tests/test-node-routes.sps serves
;;; the tag routes: a router of node-routes inside the whole stack
;;; (wrap-server), against real SQLite through the test doorway, raw HTTP
;;; bytes in through circuit's test host. A suite of its own, so that the
;;; route suite's minute does not grow.
;;;
;;;   the answer     200 {"stored": [...]}: each word's stored form or
;;;                  null, in the order sent, duplicates kept: words past
;;;                  ASCII, refused words, a word of 257 characters; [] for
;;;                  none; the same for another account
;;;   the headers    exactly those of a JSON answer: no Techo-Mark, ETag,
;;;                  Location or Cache-Control, on the 200 and each refusal
;;;   the order      each check in turn, each answered while every later
;;;                  one would refuse too: the key's shape (401, no job),
;;;                  the key's read job (401), 415, 413, 400 invalid_json,
;;;                  400 invalid_request, 200; one read job and no write
;;;                  job from the key's job on
;;;   the caps       50 entries 200, 51 400; 16,384 bytes 200, 16,385 413;
;;;                  the head alone, 2 MB declared: 401 or 413 at once
;;;   nothing        written: every table, each key's last_used, the same
;;;                  before and after; a create after them is seen
;;;   the log        the account and db_ms, never a word
;;;   ignored        Techo-Request-Id, If-Match, If-None-Match and
;;;                  Techo-Mark, good, bad or twice: the same answer, no echo
;;;   the same fold  contract item 7 on the real routes: for each of 26
;;;                  words, the answer is the tag of a node created with that
;;;                  one tag, and the tag a rename to it leaves on a node;
;;;                  item 6: each word sent alone gets its answer in the batch
;;;   methods        GET and PUT: the router's 405, allow POST, no job
;;;
;;; Each test gets a file of its own (a rig), seeded through the store's
;;; own procedures: account A with key 1, account B with key 3; neither key
;;; has a last_used. Node n's id is a v7 UUID whose last twelve hex digits
;;; are n. The stored forms expected are written out here by the plan's
;;; rule, never read from (techo tags). Everything that can raise is
;;; computed under `attempt`.
(import (rnrs)
        (srfi :64)
        (techo-testing)
        (circuit)
        (only (circuit router) make-router)
        (only (jsonparse easy) json->string)
        (http-support)
        (techo errors)
        (only (techo keys) key-secret id->string)
        (except (techo store) key-hash)
        (only (techo auth) key-hash)
        (only (techo doorway) tx-query)
        (only (techo nodes) parse-node-id)
        (only (techo node-store) insert-node!)
        (only (techo app) wrap-server)
        (techo node-routes))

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

(define dir (fresh-dir "test-normalise-routes"))

(define acct-a (make-bytevector 16 #xA1))
(define acct-b (make-bytevector 16 #xB2))
(define (kid n) (make-bytevector 16 n))
(define (secret-of n) (key-secret (make-bytevector 32 n)))
(define now0 1795515226123)

(define (seed! tx)
  (insert-account! tx acct-a "alice" "alice@example.com" "argon2id-hash-of-alice" 1000)
  (insert-account! tx acct-b "bob" "bob@example.com" "argon2id-hash-of-bob" 2000)
  (insert-key! tx (kid 1) acct-a "laptop" (key-hash (secret-of 1)) 1100)
  (insert-key! tx (kid 3) acct-b "bob's" (key-hash (secret-of 3)) 1300))

;;; Ids and paths

;; hex12 : Natural -> String     N as twelve lower-case hex digits
(define (hex12 n)
  (let ((s (string-downcase (number->string n 16))))
    (string-append (make-string (- 12 (string-length s)) #\0) s)))

;; nid-text : Natural -> String     node N's id, a v7 UUID, lower case
(define (nid-text n) (string-append "0190b3a4-5c6d-7e8f-9a0b-" (hex12 n)))
(define (nid n) (parse-node-id (nid-text n)))
(define (node-path n) (string-append "/v1/nodes/" (nid-text n)))

(define normalise-path "/v1/tags/normalise")

;;; The rig

;; A rig: CALL sends a request and answers what the client read; READS and
;; WRITES count each runner's jobs; ORDER is each job's runner, read or
;; write, oldest first; LINES are the log's lines; STORE is the file;
;; HANDLER is the whole stack, for exchange-steps.
(define-record-type rig (fields call reads writes order lines store handler))

(define (not-found req) (problem-res 'not_found))

;; with-rig : String (Rig -> A) -> A
;; A fresh seeded file NAME, and a router of node-routes on it inside
;; wrap-server, its runners counted; the wall clock fixed at now0.
(define (with-rig name body)
  (let ((s (open-test-store dir name)))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (run-write s seed!)
        (let*-values (((order) (vector '()))
                      ((note!) (lambda (which) (vector-set! order 0 (cons which (vector-ref order 0)))))
                      ((read reads) (counting (lambda (job) (note! 'read) ((store-reader s) job))))
                      ((write writes) (counting (lambda (job) (note! 'write) ((store-writer s) job)))))
          (let* ((lines '())
                 (clock (step-clock 0 1))
                 (h (wrap-server (make-router (node-routes read write (lambda () now0) clock) not-found)
                                 (lambda (l) (set! lines (cons l lines)))
                                 10000 clock)))
            (body (make-rig (case-lambda
                              ((method target headers text) (exchange h method target headers text))
                              ((method target headers) (exchange h method target headers)))
                            reads writes
                            (lambda () (reverse (vector-ref order 0)))
                            (lambda () (reverse lines))
                            s h)))))
      (lambda () (close-test-store! s)))))

;; jobs-of : Rig -> (List Natural Natural)     the read jobs and the write jobs so far
(define (jobs-of g) (list ((rig-reads g)) ((rig-writes g))))

;; seed-tagged! : Rig Bytevector Natural (Listof String) -> Void
;; A Note N for OWNER carrying TAGS (stored forms), through the store.
(define (seed-tagged! g owner n tags)
  (run-write (rig-store g)
             (lambda (tx) (insert-node! tx (nid n) owner "note" "seed" "seed body" "text/plain" "{}" #f tags 5000))))

;; every-table : Rig -> (List (Listof (Pair String (Listof Vector))) (Listof Vector))
;; Every table of the file whole, by name, the search index's too; and
;; each key's id and last_used.
(define (every-table g)
  (run-read (rig-store g)
            (lambda (tx)
              (list (map (lambda (r)
                           (let ((name (vector-ref r 0)))
                             (cons name (tx-query tx (string-append "SELECT * FROM \"" name "\"")))))
                         (tx-query tx "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name"))
                    (tx-query tx "SELECT id, last_used FROM api_keys ORDER BY id")))))

;;; Requests and answers

(define (key-h n) (bearer (secret-of n)))
(define json-type (cons "Content-Type" "application/json"))

;; fold! : Rig Natural (Listof Header) String -> Answer     WHO's POST of TEXT, JSON, with EXTRA headers
(define (fold! g who extra text)
  ((rig-call g) 'POST normalise-path (append (list (key-h who) json-type) extra) text))

;; words-text : (Listof String) -> String     {"tags": [WORDS ...]}, as the JSON writer writes it
(define (words-text words) (json->string (list (cons "tags" (list->vector words)))))

(define (member-of j name) (let ((m (and (list? j) (assoc name j)))) (if m (cdr m) 'absent)))

;; status+code : Answer -> (List Natural Any)
(define (status+code a)
  (list (answer-status a)
        (let ((j (answer-json a)))
          (if (and (list? j) (assoc "code" j)) (cdr (assoc "code" j)) j))))

;; stored-of : Answer -> Any     the answer's stored member, as the client reads it
(define (stored-of a) (member-of (answer-json a) "stored"))

;; header-names : Answer -> (Listof String)     the answer's header names, in order, lower case
(define (header-names a) (map car (answer-headers a)))

;; whole : Answer -> (List Natural (Listof Header) String)
(define (whole a) (list (answer-status a) (answer-headers a) (answer-body a)))

(define (chars . points) (list->string (map integer->char points)))

;; text-bytes : String -> Natural     its UTF-8 length
(define (text-bytes s) (bytevector-length (string->utf8 s)))

;; padded : String Natural -> String     the JSON object TEXT made N bytes, spaces after its {
(define (padded text n)
  (string-append "{" (make-string (- n (text-bytes text)) #\space) (substring text 1 (string-length text))))

;; numbered : Natural -> (Listof String)     t0 to tN-1
(define (numbered n)
  (let loop ((i (- n 1)) (acc '()))
    (if (< i 0) acc (loop (- i 1) (cons (string-append "t" (number->string i)) acc)))))

;; make-list-of : Natural Any -> (Listof Any)     N of X
(define (make-list-of n x) (if (= n 0) '() (cons x (make-list-of (- n 1) x))))

;; in-order : (A -> B) (Listof A) -> (Listof B)     PROC of each, first to last (never map: traps.md)
(define (in-order proc l)
  (let loop ((l l) (acc '()))
    (if (null? l) (reverse acc) (loop (cdr l) (cons (proc (car l)) acc)))))

(test-begin "normalise-routes")

;;; The answer

;; The words a client sends, and their stored forms, written out by the
;; plan's rule: NFKC, lower case, NFKC, dashes to -, trim, spaces to -;
;; refused (null) for a variation selector, a word of 257 characters
;; sent, a tab and an empty word.
(define mixed-words
  (list "Work" (chars #x65E5 #x672C) (chars #x2764 #xFE0F) (chars #xFF37 #xFF2F #xFF32 #xFF2B)
        " Home  Life " "Stra\xDF;e" (chars #x3A3 #x391 #x3A3) (string-append (chars #xFB01) "le")
        "Work" (string-append "a" (make-string 256 #\space)) "a\tb" (chars #x1F600) (chars #x41 #x30A) ""
        "a\x2014;b"))

(define mixed-stored
  (vector "work" (chars #x65E5 #x672C) 'null "work" "home-life" "stra\xDF;e" (chars #x3C3 #x3B1 #x3C2)
          "file" "work" 'null 'null (chars #x1F600) (chars #xE5) 'null "a-b"))

(define mixed-text
  (string-append "{\"stored\":[\"work\",\"" (chars #x65E5 #x672C) "\",null,\"work\",\"home-life\",\"stra\xDF;e\",\""
                 (chars #x3C3 #x3B1 #x3C2) "\",\"file\",\"work\",null,null,\"" (chars #x1F600) "\",\""
                 (chars #xE5) "\",null,\"a-b\"]}"))

(test-equal "answer: 200 {\"stored\": [...]}: each word's stored form or null, in the order sent, duplicates kept, past ASCII too; a word of 257 characters is null; the text exactly; one read job, no write"
  (list 200 (list (cons "stored" mixed-stored)) mixed-text '(1 0))
  (attempt
   (lambda ()
     (with-rig "answer.db"
       (lambda (g)
         (let ((a (fold! g 1 '() (words-text mixed-words))))
           (list (answer-status a) (answer-json a) (answer-body a) (jobs-of g))))))))

(test-equal "answer: [] is {\"stored\":[]}, never an object; the order sent is kept, never sorted"
  (list (list 200 "{\"stored\":[]}") (list 200 "{\"stored\":[\"b\",\"a\",\"c\"]}"))
  (attempt
   (lambda ()
     (with-rig "answer-empty.db"
       (lambda (g)
         (in-order (lambda (words) (let ((a (fold! g 1 '() (words-text words))))
                                     (list (answer-status a) (answer-body a))))
                   (list '() '("b" "A" "c"))))))))

(test-equal "answer: another account gets the same answer, byte for byte"
  '(#t 200)
  (attempt
   (lambda ()
     (with-rig "answer-other.db"
       (lambda (g)
         (let* ((a (fold! g 1 '() (words-text mixed-words)))
                (b (fold! g 3 '() (words-text mixed-words))))
           (list (equal? (whole a) (whole b)) (answer-status b))))))))

;;; The headers

(test-equal "headers: the 200 has exactly date, content-type application/json and content-length: no Techo-Mark, ETag, Location or Cache-Control"
  '(("date" "content-type" "content-length") "application/json" "19")
  (attempt
   (lambda ()
     (with-rig "headers.db"
       (lambda (g)
         (let ((a (fold! g 1 '() (words-text '("Work")))))
           (list (header-names a) (answer-header a "content-type") (answer-header a "content-length"))))))))

;; The stack closes the connection after an answer made before the body
;; was read (the 401s, the 415) or past its cap (the 413).
(test-equal "headers: each refusal has exactly the format's headers, and none of Techo-Mark, ETag, Location or Cache-Control: 401 (no key; a key in no row), 415, 413, 400 invalid_json, 400 invalid_request"
  '(("date" "content-type" "www-authenticate" "content-length" "connection")
    ("date" "content-type" "www-authenticate" "content-length" "connection")
    ("date" "content-type" "content-length" "connection") ("date" "content-type" "content-length" "connection")
    ("date" "content-type" "content-length") ("date" "content-type" "content-length"))
  (attempt
   (lambda ()
     (with-rig "headers-refused.db"
       (lambda (g)
         (in-order (lambda (send) (header-names (send)))
                   (list (lambda () ((rig-call g) 'POST normalise-path (list json-type) (words-text '("a"))))
                         (lambda () ((rig-call g) 'POST normalise-path (list (key-h 9) json-type) (words-text '("a"))))
                         (lambda () ((rig-call g) 'POST normalise-path (list (key-h 1)) (words-text '("a"))))
                         (lambda () (fold! g 1 '() (padded (words-text '("a")) 16385)))
                         (lambda () (fold! g 1 '() "{\"tags\": nope"))
                         (lambda () (fold! g 1 '() "{\"tags\": [1]}")))))))))

;;; The order of checks

(test-equal "order: each check answers while every later one would refuse too: no key 401 with no job; a key in no row, and a revoked one, 401 after one read job; text/plain 415; over the cap 413; JSON that does not parse 400 invalid_json; a body of the wrong shape 400 invalid_request; else 200; one read job a request from the key's on, never a write"
  (list '(401 "unauthorized" (0 0))
        '(401 "unauthorized" (1 0))
        '(401 "unauthorized" (1 0))
        '(415 "unsupported_media_type" (1 0))
        '(415 "unsupported_media_type" (1 0))
        '(413 "payload_too_large" (1 0))
        '(400 "invalid_json" (1 0))
        '(400 "invalid_request" (1 0))
        (list 200 (list (cons "stored" (vector "a"))) '(1 0)))
  (attempt
   (lambda ()
     (let* ((over (string-append (padded (words-text (numbered 51)) 16385) "{nope"))
            (bad-json (string-append (words-text (append (numbered 50) '("x"))) " nope"))
            (bad-shape (json->string (list (cons "tags" (list->vector (append (numbered 51) (list 5))))))))
       (in-order
        (lambda (send)
          (with-rig "order.db"
            (lambda (g)
              (run-write (rig-store g) (lambda (tx) (insert-key! tx (kid 2) acct-a "old" (key-hash (secret-of 2)) 1200)
                                         (revoke-key! tx acct-a (kid 2) 1300)))
              (let ((a (send g)))
                (if (= (answer-status a) 200)
                    (list 200 (answer-json a) (jobs-of g))
                    (append (status+code a) (list (jobs-of g))))))))
        (list (lambda (g) ((rig-call g) 'POST normalise-path (list (cons "Content-Type" "text/plain")) over))
              (lambda (g) ((rig-call g) 'POST normalise-path (list (key-h 9) (cons "Content-Type" "text/plain")) over))
              (lambda (g) ((rig-call g) 'POST normalise-path (list (key-h 2) (cons "Content-Type" "text/plain")) over))
              (lambda (g) ((rig-call g) 'POST normalise-path (list (key-h 1) (cons "Content-Type" "text/plain")) over))
              (lambda (g) ((rig-call g) 'POST normalise-path (list (key-h 1)) over))
              (lambda (g) (fold! g 1 '() over))
              (lambda (g) (fold! g 1 '() bad-json))
              (lambda (g) (fold! g 1 '() bad-shape))
              (lambda (g) (fold! g 1 '() (words-text '("A"))))))))))

(test-equal "order: the body's shapes refused, each 400 invalid_request after the one read job: an entry that is a number, null, true, a list or an object; tags a string, null, an object; another member; the member twice; tags in capitals; an array; null; an empty body"
  (make-list-of 14 '(400 "invalid_request" (1 0)))
  (attempt
   (lambda ()
     (in-order
      (lambda (text)
        (with-rig "shapes.db"
          (lambda (g) (let ((a (fold! g 1 '() text))) (append (status+code a) (list (jobs-of g)))))))
      (list "{\"tags\":[\"a\",1]}" "{\"tags\":[null]}" "{\"tags\":[true]}" "{\"tags\":[[\"a\"]]}"
            "{\"tags\":[{\"a\":\"b\"}]}" "{\"tags\":\"a\"}" "{\"tags\":null}" "{\"tags\":{}}"
            "{\"tags\":[\"a\"],\"x\":1}" "{\"tags\":[\"a\"],\"tags\":[\"b\"]}" "{\"Tags\":[\"a\"]}"
            "[\"a\"]" "null" "")))))

(test-equal "order: a lone surrogate escape in a word is JSON the reader refuses: 400 invalid_json for the whole request"
  '(400 "invalid_json" (1 0))
  (attempt
   (lambda ()
     (with-rig "surrogate.db"
       (lambda (g) (let ((a (fold! g 1 '() "{\"tags\":[\"a\",\"\\ud800\"]}")))
                     (append (status+code a) (list (jobs-of g)))))))))

;;; The caps

(test-equal "caps: 50 entries are 200 with 50 answers; 51 are 400 invalid_request; 51 that fold to one are 400 too"
  '((200 50) (400 "invalid_request") (400 "invalid_request"))
  (attempt
   (lambda ()
     (with-rig "caps.db"
       (lambda (g)
         (let* ((a (fold! g 1 '() (words-text (numbered 50))))
                (b (fold! g 1 '() (words-text (numbered 51))))
                (c (fold! g 1 '() (words-text (vector->list (make-vector 51 "A"))))))
           (list (list (answer-status a) (vector-length (stored-of a))) (status+code b) (status+code c))))))))

(test-equal "caps: a body of 16,384 bytes passes the size check, 200; one byte more is 413 after the one read job"
  (list (list 200 (list (cons "stored" (vector "a"))) '(1 0)) '(413 "payload_too_large" (1 0)))
  (attempt
   (lambda ()
     (list (with-rig "cap-at.db"
             (lambda (g) (let ((a (fold! g 1 '() (padded (words-text '("A")) 16384))))
                           (list (answer-status a) (answer-json a) (jobs-of g)))))
           (with-rig "cap-over.db"
             (lambda (g) (let ((a (fold! g 1 '() (padded (words-text '("A")) 16385))))
                           (append (status+code a) (list (jobs-of g))))))))))

(test-equal "caps: the head alone, 2 MB declared: a key in no row is 401 at once from the read job; A's key 413 at once after it"
  (list (list '((401 "unauthorized")) '(read)) (list '((413 "payload_too_large")) '(read)))
  (attempt
   (lambda ()
     (in-order
      (lambda (k)
        (with-rig "head.db"
          (lambda (g)
            (let-values (((answers waiting? closed?)
                          (exchange-steps (rig-handler g)
                                          (list (request-bytes 'POST normalise-path
                                                               (list (key-h k) json-type
                                                                     (cons "Content-Length" "2000000")))))))
              (list (map status+code answers) ((rig-order g)))))))
      '(9 1)))))

;;; Nothing written

(test-equal "nothing: every table and each key's last_used are the same after a 200, each refusal and another account's 200; a create after them is seen (the check sees a write)"
  '(#t #t (200 200 400 400 413 415 401 200) #f)
  (attempt
   (lambda ()
     (with-rig "nothing.db"
       (lambda (g)
         (seed-tagged! g acct-a 1 '("work" "home"))
         (let* ((before (every-table g))
                (as (in-order (lambda (send) (send))
                              (list (lambda () (fold! g 1 '() (words-text mixed-words)))
                                    (lambda () (fold! g 1 '() (words-text '("Work" "home"))))
                                    (lambda () (fold! g 1 '() "{\"tags\":[1]}"))
                                    (lambda () (fold! g 1 '() "{nope"))
                                    (lambda () (fold! g 1 '() (padded (words-text '("a")) 16385)))
                                    (lambda () ((rig-call g) 'POST normalise-path (list (key-h 1)) (words-text '("a"))))
                                    (lambda () (fold! g 9 '() (words-text '("a"))))
                                    (lambda () (fold! g 3 '() (words-text '("a")))))))
                (after (every-table g))
                (made ((rig-call g) 'PUT (node-path 2) (list (key-h 1) json-type (cons "If-None-Match" "*"))
                       "{\"kind\":\"note\",\"title\":\"t\",\"body\":\"b\",\"content_type\":\"text/plain\",\"tags\":[\"x\"]}")))
           (list (equal? before after)
                 (and (= (length (cadr after)) 2)
                      (for-all (lambda (r) (not (integer? (vector-ref r 1)))) (cadr after)))
                 (map answer-status as)
                 (equal? after (every-table g)))))))))

;; digit-after? : String String -> Boolean
;; Whether LINE holds MARK with a digit right after it: a db_ms that is a
;; number, not the "-" of a request with no job (the review's M2).
(define (digit-after? line mark)
  (let ((n (string-length line)) (m (string-length mark)))
    (let loop ((i 0))
      (cond ((> (+ i m) n) #f)
            ((string=? (substring line i (+ i m)) mark)
             (and (< (+ i m) n) (char<=? #\0 (string-ref line (+ i m)) #\9)))
            (else (loop (+ i 1)))))))

(test-equal "log: a 200 and a 400 name the account and a db_ms; a 401 for a key in no row names none; no line holds a word sent"
  (list 3 2 #t #f)
  (attempt
   (lambda ()
     (with-rig "log.db"
       (lambda (g)
         (fold! g 1 '() (words-text '("Zqword-One")))
         (fold! g 1 '() "{\"tags\":[\"zqword-two\",1]}")
         (fold! g 9 '() (words-text '("zqword-three")))
         (let* ((lines ((rig-lines g)))
                (text (apply string-append lines)))
           (list (length lines)
                 (length (filter (lambda (l) (contains? l (string-append "account=" (id->string acct-a)))) lines))
                 (for-all (lambda (l) (digit-after? l " db_ms=")) lines)
                 (contains? (string-downcase text) "zqword"))))))))

;; The review's M1: the media type's rule is the other routes': a +json
;; type is no JSON here, and a parameter or capitals are.
(test-equal "order: application/problem+json and application/merge-patch+json are 415; application/json with a charset, and in capitals, are 200"
  '((415 "unsupported_media_type") (415 "unsupported_media_type") 200 200)
  (attempt
   (lambda ()
     (with-rig "media.db"
       (lambda (g)
         (let ((send (lambda (type)
                       ((rig-call g) 'POST normalise-path (list (key-h 1) (cons "Content-Type" type))
                                     (words-text '("A"))))))
           (let* ((a (send "application/problem+json"))
                  (b (send "application/merge-patch+json"))
                  (c (send "application/json; charset=utf-8"))
                  (d (send "APPLICATION/JSON")))
             (list (status+code a) (status+code b) (answer-status c) (answer-status d)))))))))

;;; Ignored headers

;; ignored-headers : (Listof (Pair String (Listof Header)))
;; What a read ignores, good, bad and twice; its sibling tag commands
;; refuse the first three with a 400.
(define ignored-headers
  (list (cons "a good Techo-Request-Id" (list (cons "Techo-Request-Id" "5f0c1d2e-3a4b-4c5d-8e6f-000000000001")))
        (cons "a bad Techo-Request-Id" (list (cons "Techo-Request-Id" "nope")))
        (cons "Techo-Request-Id twice" (list (cons "Techo-Request-Id" "5f0c1d2e-3a4b-4c5d-8e6f-000000000001")
                                             (cons "Techo-Request-Id" "5f0c1d2e-3a4b-4c5d-8e6f-000000000002")))
        (cons "If-Match \"1\"" (list (cons "If-Match" "\"1\"")))
        (cons "If-Match *" (list (cons "If-Match" "*")))
        (cons "If-Match of a bad shape" (list (cons "If-Match" "W/\"1\"")))
        (cons "If-None-Match *" (list (cons "If-None-Match" "*")))
        (cons "If-Match and If-None-Match" (list (cons "If-Match" "\"1\"") (cons "If-None-Match" "*")))
        (cons "a good Techo-Mark" (list (cons "Techo-Mark" "1111222233334444")))
        (cons "a Techo-Mark in capitals" (list (cons "Techo-Mark" "ABCDEF0123456789")))
        (cons "a Techo-Mark of a bad shape" (list (cons "Techo-Mark" "nope")))
        (cons "Techo-Mark twice" (list (cons "Techo-Mark" "1111222233334444") (cons "Techo-Mark" "1111222233334444")))
        (cons "all of them at once" (list (cons "Techo-Request-Id" "nope") (cons "If-Match" "*")
                                          (cons "If-None-Match" "*") (cons "Techo-Mark" "nope")))))

(for-each
 (lambda (h)
   (test-equal (string-append "ignored: " (car h) ": the same 200, headers and body, as without; no echo; one read job")
     '(#t #f (1 0))
     (attempt
      (lambda ()
        (with-rig "ignored.db"
          (lambda (g)
            (let* ((plain (fold! g 1 '() (words-text mixed-words)))
                   (j (jobs-of g))
                   (a (fold! g 1 (cdr h) (words-text mixed-words)))
                   (j2 (jobs-of g)))
              (list (equal? (whole plain) (whole a)) (answer-header a "techo-request-id") (map - j2 j)))))))))
 ignored-headers)

;;; The same fold as a write and a rename (contract items 6 and 7)

;; same-fold-words : (Listof String)
;; 26 words the fold takes, past ASCII most of them: full width, a
;; ligature, a capital before a combining mark, the dotted I, the Kelvin
;; and ohm signs, enclosed and squared forms, half-width katakana,
;; emoji, a dash, compatibility jamo, U+FDFA (18 times longer folded),
;; Cherokee, a titlecase digraph; and two that fold to one form.
(define same-fold-words
  (list "Work" (chars #xFF37 #xFF2F #xFF32 #xFF2B) (chars #x65E5 #x672C) " Home  Life " "Stra\xDF;e"
        (chars #x3A3 #x391 #x3A3) (string-append (chars #xFB01) "le") (chars #x41 #x30A) (chars #x57 #x30A)
        (string-append (chars #x130) "stanbul") (string-append (chars #x212A) "elvin") (chars #x2460 #x2461)
        (chars #x337F) (chars #xFF76 #xFF9E) (chars #x1F600) (chars #x2764) "c++" "C#" (chars #x78 #xB2)
        (chars #x216B) "a\x2014;b" (chars #x3131 #x314F) (chars #xFDFA) (chars #x13A0) (chars #x1C5)
        (string-append (chars #x2126) "mega")))

(test-equal "same fold: for each of 26 words, the answer is a stored form, the one tag of a node created with that word, and the one tag a rename to that word leaves on a node; each word sent alone is answered as in the batch"
  (list 26 'ok)
  (attempt
   (lambda ()
     (with-rig "same-fold.db"
       (lambda (g)
         (let* ((batch (fold! g 1 '() (words-text same-fold-words)))
                (stored (stored-of batch)))
           (let loop ((ws same-fold-words) (i 0))
             (if (null? ws)
                 (list i 'ok)
                 (let* ((w (car ws))
                        (s (and (vector? stored) (= (vector-length stored) 26) (vector-ref stored i)))
                        (alone (stored-of (fold! g 1 '() (words-text (list w)))))
                        (made ((rig-call g) 'PUT (node-path (+ 100 i))
                               (list (key-h 1) json-type (cons "If-None-Match" "*"))
                               (json->string (list (cons "kind" "note") (cons "title" "t") (cons "body" "b")
                                                   (cons "content_type" "text/plain")
                                                   (cons "tags" (vector w))))))
                        (from (string-append "zq-from-" (number->string i)))
                        (seeded (seed-tagged! g acct-a (+ 200 i) (list from)))
                        (renamed ((rig-call g) 'POST "/v1/tags/rename" (list (key-h 1) json-type)
                                  (json->string (list (cons "from" from) (cons "to" w)))))
                        (after ((rig-call g) 'GET (node-path (+ 200 i)) (list (key-h 1)))))
                   (cond ((not (string? s)) (list 'not-taken i s))
                         ((not (equal? alone (vector s))) (list 'alone-differs i alone s))
                         ((not (and (= (answer-status made) 201) (equal? (member-of (answer-json made) "tags") (vector s))))
                          (list 'write-differs i (answer-status made) (member-of (answer-json made) "tags") s))
                         ((not (and (= (answer-status renamed) 200)
                                    (equal? (answer-json renamed) '(("renamed" . 1) ("left" . 0)))
                                    (equal? (member-of (answer-json after) "tags") (vector s))))
                          (list 'rename-differs i (answer-json renamed) (member-of (answer-json after) "tags") s))
                         (else (loop (cdr ws) (+ i 1)))))))))))))

(test-equal "same fold: the stored forms of the 26, as the plan's rule writes them"
  (vector "work" "work" (chars #x65E5 #x672C) "home-life" "stra\xDF;e" (chars #x3C3 #x3B1 #x3C2) "file"
          (chars #xE5) (chars #x1E98) (string-append "i" (chars #x307) "stanbul") "kelvin" "12"
          (chars #x682A #x5F0F #x4F1A #x793E) (chars #x30AC) (chars #x1F600) (chars #x2764) "c++" "c#" "x2"
          "xii" "a-b" (chars #xAC00)
          (chars #x635 #x644 #x649 #x2D #x627 #x644 #x644 #x647 #x2D #x639 #x644 #x64A #x647 #x2D #x648 #x633 #x644 #x645)
          (chars #xAB70) (chars #x64 #x17E) (string-append (chars #x3C9) "mega"))
  (attempt
   (lambda ()
     (with-rig "same-fold-forms.db"
       (lambda (g) (stored-of (fold! g 1 '() (words-text same-fold-words))))))))

;;; Methods

(test-equal "methods: GET and PUT on the path are the router's 405, allow POST, with no job"
  '((405 "method_not_allowed" "POST") (405 "method_not_allowed" "POST") (0 0))
  (attempt
   (lambda ()
     (with-rig "methods.db"
       (lambda (g)
         (let* ((a ((rig-call g) 'GET normalise-path (list (key-h 1))))
                (b ((rig-call g) 'PUT normalise-path (list (key-h 1) json-type) (words-text '("a")))))
           (list (list (answer-status a) (member-of (answer-json a) "code") (answer-header a "allow"))
                 (list (answer-status b) (member-of (answer-json b) "code") (answer-header b "allow"))
                 (jobs-of g))))))))

(test-end "normalise-routes")

(exit (suite-exit-status runner))

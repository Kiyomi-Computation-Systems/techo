#!r6rs
;;; The request routes suite (slice 10, task 4; ADR-0014): a write's
;;; Techo-Request-Id on the routes of (techo node-routes), served as
;;; tests/test-node-routes.sps serves them: a router of node-routes inside
;;; the whole stack (wrap-server), against real SQLite through the test
;;; doorway, raw HTTP bytes in through circuit's test host.
;;;
;;;   the header     judged after the path and the preconditions, before
;;;                  the key's job and any body: a bad shape or the field
;;;                  twice is the 400; a bad key's shape is the 401 first;
;;;                  spaces trimmed; upper case refused; any version
;;;   the thirteen   each replays: 200, Techo-Replayed: true, the feed's
;;;                  item for its change (its seq, its request), no ETag,
;;;                  Cache-Control: no-store, the tables and the newest seq
;;;                  unchanged; positive controls, the first send applied
;;;   409            the ID on another node, op, If-Match or link, each a
;;;                  request that applies without it
;;;   not kept       a refusal, a link's PUT that changed nothing, a job
;;;                  that raises after its change row: the ID stays free
;;;   the echo       on every answer the routes make to a good ID
;;;   the three      move-children and a tag's rename and removal: 400
;;;   the lookup     GET /v1/requests/:id: the item, unknown_request, 400,
;;;                  401, 405; its 500, 503 and 504 none of its own codes
;;;   the feed       an item's request; a cursor of a file at version 10,
;;;                  made by slice 9's digest, still pages after migration 11
;;;   at once        layer 4: two copies of one write on two connections
;;;                  truly at once, through the real doorway: one applies,
;;;                  the other replays, one change row
;;;
;;; Each test gets a file of its own (a rig), seeded through the store's
;;; own procedures: account A with key 1, account B with key 3, as the
;;; route suite seeds them. Node n's id is a v7 UUID whose last twelve hex
;;; digits are n. Everything that can raise is computed under `attempt`.
;;; What a rig, a request and an answer are here is what layers 2 and 3
;;; (test-request-replay.sps, test-request-sync.sps) can lift: with-rig,
;;; rid-h, the senders of the thirteen (sends), replay-of and tables-of.
(import (rnrs)
        (srfi :64)
        (only (chezscheme) make-mutex make-condition with-mutex condition-wait condition-broadcast
              make-time real-time)
        (techo-testing)
        (circuit)
        (only (circuit router) make-router)
        (only (circuit http-server) circuit->handler &deadline-passed)
        (only (http-server testing) make-test-host test-host-connect! test-client-send! test-host-advance!
              test-client-responses test-response-status test-response-headers test-response-body)
        (only (jsonparse easy) json->string string->json)
        (only (chez-sqlite3) open-database close-database! execute! sql-null? query query-row)
        (http-support)
        (techo errors)
        (only (techo keys) key-secret)
        (except (techo store) key-hash)
        (only (techo auth) key-hash)
        (only (techo doorway) tx-query tx-query-row make-doorway doorway-open-writer! doorway-open-readers!
              doorway-stop-readers! doorway-stop-writer! db-read db-write make-test-doorway &db-unavailable)
        (only (techo db) migrate!)
        (only (techo migrations) migrations)
        (only (techo nodes) parse-node-id)
        (only (techo node-store) insert-node! write-node! set-node-state! insert-link!)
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

(define dir (fresh-dir "test-request-routes"))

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

;;; Ids, paths and request IDs

;; hex12 : Natural -> String     N as twelve lower-case hex digits
(define (hex12 n)
  (let ((s (string-downcase (number->string n 16))))
    (string-append (make-string (- 12 (string-length s)) #\0) s)))

;; nid-text : Natural -> String     node N's id, a v7 UUID, lower case
(define (nid-text n) (string-append "0190b3a4-5c6d-7e8f-9a0b-" (hex12 n)))
(define (nid n) (parse-node-id (nid-text n)))

;; rid : Natural -> String     request ID K: a v4 UUID, lower case
(define (rid k) (string-append "5f0c1d2e-3a4b-4c5d-8e6f-" (hex12 k)))

;; rid-bytes : Natural -> Bytevector     its 16 bytes, as the row holds them
(define (rid-bytes k)
  (let ((t (string-append "5f0c1d2e3a4b4c5d8e6f" (hex12 k))))
    (u8-list->bytevector
     (let loop ((i 0) (acc '()))
       (if (= i 32) (reverse acc)
           (loop (+ i 2) (cons (string->number (substring t i (+ i 2)) 16) acc)))))))

(define (node-path n) (string-append "/v1/nodes/" (nid-text n)))
(define (link-path s type t) (string-append (node-path s) "/links/" type "/" (nid-text t)))
(define (request-path text) (string-append "/v1/requests/" text))

;;; The rig

;; A rig: CALL sends a request and answers what the client read; READS and
;; WRITES count each runner's jobs; STORE is the file; SET-NOW! moves the
;; wall clock; RAW sends bytes as they are, and answers every response the
;; client read (exchange-bytes).
(define-record-type rig (fields call reads writes store set-now! raw))

(define (not-found req) (problem-res 'not_found))

;; with-rig : String (Rig -> A) -> A
;; A fresh seeded file NAME, and a router of node-routes on it inside
;; wrap-server, its runners counted; the wall clock fixed at now0 and
;; moved by SET-NOW!.
(define (with-rig name body)
  (let ((s (open-test-store dir name)))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (run-write s seed!)
        (let*-values (((read reads) (counting (store-reader s)))
                      ((write writes) (counting (store-writer s))))
          (let* ((now now0)
                 (clock (step-clock 0 1))
                 (h (wrap-server (make-router (node-routes read write (lambda () now) clock) not-found)
                                 (lambda (l) #f) 10000 clock)))
            (body (make-rig (case-lambda
                              ((method target headers text) (exchange h method target headers text))
                              ((method target headers) (exchange h method target headers)))
                            reads writes s (lambda (t) (set! now t))
                            (lambda (bytes) (exchange-bytes h bytes)))))))
      (lambda () (close-test-store! s)))))

;; jobs-of : Rig -> (List Natural Natural)     the read jobs and the write jobs so far
(define (jobs-of g) (list ((rig-reads g)) ((rig-writes g))))

;; with-raw : Rig (Database -> A) -> A
;; A plain connection to the rig's file, beside its doorway: for a trigger.
(define (with-raw g f)
  (let ((db (open-database (store-path (rig-store g)) '((busy-timeout . 1000)))))
    (dynamic-wind (lambda () #f) (lambda () (f db)) (lambda () (close-database! db)))))

;;; Seeding, through the store

;; seed-node! : Rig Bytevector Natural String -> Void
;; Node N for OWNER, of KIND, at revision 1, made at 5000 at the top level.
(define (seed-node! g owner n kind)
  (run-write (rig-store g)
             (lambda (tx) (insert-node! tx (nid n) owner kind "seed" "seed body" "text/plain" "{}" #f '() 5000))))

;; seed-under! : Rig Bytevector Natural String Natural -> Void     as seed-node!, under node P
(define (seed-under! g owner n kind p)
  (run-write (rig-store g)
             (lambda (tx) (insert-node! tx (nid n) owner kind "seed" "seed body" "text/plain" "{}" (nid p) '() 5000))))

;; seed-state! : Rig Bytevector Natural String Symbol -> Void
;; Node N of KIND at revision 1, then moved to STATE (archived or trashed)
;; at revision 2.
(define (seed-state! g owner n kind state)
  (seed-node! g owner n kind)
  (run-write (rig-store g)
             (lambda (tx) (set-node-state! tx (nid n) owner 1 (symbol->string state)
                                           (if (eq? state 'archived) "archive" "trash") 6000))))

;; seed-replaced! : Rig Bytevector Natural -> Void     node N, a Note at revision 2 (a replace)
(define (seed-replaced! g owner n)
  (seed-node! g owner n "note")
  (run-write (rig-store g)
             (lambda (tx) (write-node! tx (nid n) owner 1 "seed 2" "seed body 2" "text/plain" "{}" 'keep "update" 5500))))

;; seed-link! : Rig Bytevector Natural String Natural -> Void     the link from S to T of TYPE
(define (seed-link! g owner s type t)
  (run-write (rig-store g)
             (lambda (tx) (insert-link! tx owner (nid s) type (nid t) 1 7000))))

;;; Requests

(define (key-h n) (bearer (secret-of n)))
(define json-type (cons "Content-Type" "application/json"))
(define none-match (cons "If-None-Match" "*"))
(define (match-h r) (cons "If-Match" (string-append "\"" (number->string r) "\"")))

;; rid-h : Natural -> Header     the header of request ID K
(define (rid-h k) (cons "Techo-Request-Id" (rid k)))
(define (raw-rid-h text) (cons "Techo-Request-Id" text))

;; content : String String -> String     a Note's JSON, TITLE and BODY
(define (content title body)
  (json->string (list (cons "kind" "note") (cons "title" title) (cons "body" body)
                      (cons "content_type" "text/plain"))))

;; send : Rig Symbol String (Listof Header) [(U String #f)] -> Answer
(define (send g method path headers . body)
  ((rig-call g) method path headers (if (null? body) #f (car body))))

;; Write = (Rig Natural (Listof Header) -> Answer)
;; One of the thirteen, its node, revision and body fixed, sent by account
;; WHO's key with the EXTRA headers (the ID's, say). Each sender here is
;; the request a test sends twice.

;; create-of : Natural String -> Write     a create of node N titled TITLE
(define (create-of n title)
  (lambda (g who extra)
    (send g 'PUT (node-path n) (append (list (key-h who) json-type none-match) extra) (content title "b"))))

;; replace-of : Natural Natural String -> Write     a replace of N at If-Match REV
(define (replace-of n rev title)
  (lambda (g who extra)
    (send g 'PUT (node-path n) (append (list (key-h who) json-type (match-h rev)) extra) (content title "b2"))))

;; event-of : Symbol Natural Natural -> Write     EVENT on N at REV: a lifecycle event, a Task's command, purge
(define (event-of event n rev)
  (lambda (g who extra)
    (if (eq? event 'purge)
        (send g 'DELETE (node-path n) (append (list (key-h who) (match-h rev)) extra))
        (send g 'POST (string-append (node-path n) "/" (symbol->string event))
              (append (list (key-h who) (match-h rev)) extra)))))

;; move-of : Natural Natural (U Natural #f) -> Write     N at REV moved under P (#f: the top level)
(define (move-of n rev p)
  (lambda (g who extra)
    (send g 'POST (string-append (node-path n) "/move") (append (list (key-h who) json-type (match-h rev)) extra)
          (json->string (list (cons "parent" (if p (nid-text p) 'null)))))))

;; restore-of : Natural Natural Natural -> Write     N's revision R restored at REV
(define (restore-of n r rev)
  (lambda (g who extra)
    (send g 'POST (string-append (node-path n) "/revisions/" (number->string r) "/restore")
          (append (list (key-h who) (match-h rev)) extra))))

;; link-of : Symbol Natural String Natural -> Write     a link's PUT (link) or DELETE (unlink)
(define (link-of event s type t)
  (lambda (g who extra)
    (send g (if (eq? event 'link) 'PUT 'DELETE) (link-path s type t) (cons (key-h who) extra))))

;;; What answers look like

(define (member-of j name) (let ((m (and (list? j) (assoc name j)))) (if m (cdr m) 'absent)))

;; in-order : (A -> B) (Listof A) -> (Listof B)     F of each, left to right (Chez's map is not)
(define (in-order f xs)
  (if (null? xs) '() (let ((v (f (car xs)))) (cons v (in-order f (cdr xs))))))

;; status+code : Answer -> (List Natural Any)
(define (status+code a)
  (list (answer-status a)
        (let ((j (answer-json a)))
          (if (and (list? j) (assoc "code" j)) (cdr (assoc "code" j)) j))))

;; echo-of, replayed-of, etag-of, store-of : Answer -> (U String #f)
(define (echo-of a) (answer-header a "techo-request-id"))
(define (replayed-of a) (answer-header a "techo-replayed"))
(define (etag-of a) (answer-header a "etag"))
(define (store-of a) (answer-header a "cache-control"))

;; applied-of : Answer -> (List Natural (U String #f) (U String #f))     status, echo, Techo-Replayed
(define (applied-of a) (list (answer-status a) (echo-of a) (replayed-of a)))

;; replay-of : Answer -> (List ...)
;; A replay's evidence: status, Techo-Replayed, the echo, the ETag, the
;; Cache-Control, and the item's request.
(define (replay-of a)
  (list (answer-status a) (replayed-of a) (echo-of a) (etag-of a) (store-of a)
        (member-of (answer-json a) "request")))

;; replayed : Natural -> (List ...)     replay-of's answer for a replay of ID K
(define (replayed k) (list 200 "true" (rid k) #f "no-store" (rid k)))

;; seq-of : Answer -> Any     the item's seq
(define (seq-of a) (member-of (answer-json a) "seq"))

;; refused-of : Answer -> (List Natural Any (U String #f) (U String #f))
;; A refusal's status, code, echo and Techo-Replayed.
(define (refused-of a) (append (status+code a) (list (echo-of a) (replayed-of a))))

;;; What the file holds

;; tables-of : Rig -> (List ...)
;; The tables a write may change, whole: nodes, revisions, changes, links,
;; node_tags.
(define (tables-of g)
  (run-read (rig-store g)
            (lambda (tx)
              (list (tx-query tx "SELECT * FROM nodes ORDER BY num")
                    (tx-query tx "SELECT * FROM revisions ORDER BY node, revision")
                    (tx-query tx "SELECT * FROM changes ORDER BY owner, seq")
                    (tx-query tx "SELECT * FROM links ORDER BY owner, source, type, target")
                    (tx-query tx "SELECT * FROM node_tags ORDER BY owner, tag, node")))))

;; newest : Rig Bytevector -> Natural     OWNER's newest seq, 0 for none
(define (newest g owner)
  (run-read (rig-store g)
            (lambda (tx) (vector-ref (tx-query-row tx "SELECT coalesce(max(seq), 0) FROM changes WHERE owner = ?" owner) 0))))

;; stamped : Rig Bytevector -> (Listof (List Natural Natural String Natural))
;; OWNER's change rows that hold an ID: seq, the node's n, op, revision,
;; and the ID's K (rid-bytes's), by seq.
(define (stamped g owner)
  (run-read (rig-store g)
            (lambda (tx)
              (map (lambda (r)
                     (list (vector-ref r 0) (bytevector-u8-ref (vector-ref r 1) 15) (vector-ref r 2) (vector-ref r 3)
                           (bytevector-u8-ref (vector-ref r 4) 15)))
                   (tx-query tx "SELECT seq, node, op, revision, request FROM changes WHERE owner = ? AND request IS NOT NULL ORDER BY seq"
                             owner)))))

;; feed-item-at : Rig Natural Natural -> (U Alist #f)     WHO's feed item at SEQ, as GET /v1/changes gives it
(define (feed-item-at g who seq)
  (let ((a (send g 'GET "/v1/changes?limit=1000" (list (key-h who)))))
    (find (lambda (i) (equal? (member-of i "seq") seq)) (vector->list (member-of (answer-json a) "items")))))

;; lookup : Rig Natural String -> Answer     WHO's GET /v1/requests/TEXT
(define (lookup g who text) (send g 'GET (request-path text) (list (key-h who))))

(test-begin "request-routes")

;;; The thirteen replay
;;;
;;; Each case: its seeding, its write, the status it applies with. The
;;; write is sent with ID 1: it applies, with the echo and no
;;; Techo-Replayed. Sent again exactly (its If-Match now stale, its create
;;; now on a used id, its link now there or gone): 200, Techo-Replayed:
;;; true, the echo, no ETag, Cache-Control: no-store, the feed's item for
;;; its change, exactly as GET /v1/changes shows it, its request ID 1; the
;;; tables, the newest seq among them, unchanged; one write job.

;; Case = (List Symbol (Rig -> Void) Write Natural)
(define thirteen
  (list (list 'create (lambda (g) #f) (create-of 1 "made") 201)
        (list 'replace (lambda (g) (seed-node! g acct-a 1 "note")) (replace-of 1 1 "again") 200)
        (list 'purge (lambda (g) (seed-state! g acct-a 1 "note" 'trashed)) (event-of 'purge 1 2) 204)
        (list 'archive (lambda (g) (seed-node! g acct-a 1 "note")) (event-of 'archive 1 1) 200)
        (list 'unarchive (lambda (g) (seed-state! g acct-a 1 "note" 'archived)) (event-of 'unarchive 1 2) 200)
        (list 'trash (lambda (g) (seed-node! g acct-a 1 "note")) (event-of 'trash 1 1) 200)
        (list 'untrash (lambda (g) (seed-state! g acct-a 1 "note" 'trashed)) (event-of 'untrash 1 2) 200)
        (list 'done (lambda (g) (seed-node! g acct-a 1 "task")) (event-of 'done 1 1) 200)
        (list 'wontdo (lambda (g) (seed-node! g acct-a 1 "task")) (event-of 'wontdo 1 1) 200)
        (list 'reopen (lambda (g) (seed-node! g acct-a 1 "task")
                              (run-write (rig-store g)
                                         (lambda (tx) (write-node! tx (nid 1) acct-a 1 "seed" "seed body" "text/plain"
                                                                   "{\"status\":\"DONE\",\"closed\":6000}" 'keep "done" 6000))))
              (event-of 'reopen 1 2) 200)
        (list 'move (lambda (g) (seed-node! g acct-a 2 "project") (seed-node! g acct-a 1 "note")) (move-of 1 1 2) 200)
        (list 'restore (lambda (g) (seed-replaced! g acct-a 1)) (restore-of 1 1 2) 200)
        (list 'link (lambda (g) (seed-node! g acct-a 1 "note") (seed-node! g acct-a 2 "note")) (link-of 'link 1 "related" 2) 201)
        (list 'unlink (lambda (g) (seed-node! g acct-a 1 "note") (seed-node! g acct-a 2 "note")
                              (seed-link! g acct-a 1 "related" 2))
              (link-of 'unlink 1 "related" 2) 204)))

(test-equal "the thirteen are thirteen routes, fourteen cases: PUT's create and replace"
  14 (length thirteen))

;; list-head* : (Listof A) Natural -> (Listof A)     the first N
(define (list-head* xs n) (if (or (= n 0) (null? xs)) '() (cons (car xs) (list-head* (cdr xs) (- n 1)))))

;; replay-case : Case -> (List ...)
;; The first send's status, echo and Techo-Replayed; the second's
;; replay-of; whether its item's seq is the newest after the first, and
;; its body the feed's item at that seq; whether the tables are as they
;; were; its write jobs; and the rows that hold an ID: seq, node n, K.
(define (replay-case c)
  (with-rig (string-append "replay-" (symbol->string (car c)) ".db")
    (lambda (g)
      ((cadr c) g)
      (let* ((w (caddr c))
             (first (w g 1 (list (rid-h 1))))
             (seq (newest g acct-a))
             (before (tables-of g))
             (jobs (jobs-of g))
             (again (w g 1 (list (rid-h 1))))
             (jobs2 (jobs-of g))
             (after (tables-of g)))
        (list (applied-of first)
              (replay-of again)
              (equal? (seq-of again) seq)
              (equal? (answer-json again) (feed-item-at g 1 seq))
              (equal? before after)
              (- (cadr jobs2) (cadr jobs))
              (map (lambda (r) (list (car r) (cadr r) (list-ref r 4))) (stamped g acct-a))
              seq)))))

(for-each
 (lambda (c)
   (test-equal (string-append "replay: " (symbol->string (car c))
                              ": the first applies (echo, no Techo-Replayed); sent again, 200 Techo-Replayed: true, the echo, no ETag, no-store, the newest seq's item exactly as the feed has it, its request; the tables and the newest seq unchanged; one write job; one row stamped, on node 1, the path's")
     (list (list (cadddr c) (rid 1) #f) (replayed 1) #t #t #t 1 'one-row)
     (attempt (lambda ()
                (let ((r (replay-case c)))
                  (if (and (list? r) (= (length r) 8))
                      (append (list-head* r 6)
                              (list (if (equal? (list-ref r 6) (list (list (list-ref r 7) 1 1))) 'one-row (list-ref r 6))))
                      r))))))
 thirteen)


(test-equal "replay: a purge's replay has node null, its op purge and its revision the purge's"
  '(204 200 "true" "purge" 3 null)
  (attempt
   (lambda ()
     (with-rig "replay-purge-null.db"
       (lambda (g)
         (seed-state! g acct-a 1 "note" 'trashed)
         (let* ((first ((event-of 'purge 1 2) g 1 (list (rid-h 1))))
                (a ((event-of 'purge 1 2) g 1 (list (rid-h 1)))) (j (answer-json a)))
           (list (answer-status first) (answer-status a) (replayed-of a) (member-of j "op") (member-of j "revision")
                 (member-of j "node"))))))))

(test-equal "replay: after a later write it shows the later head: the item's revision the request's (2), its node's revision the head's (3)"
  '((200 "true" 2 3) (200 "true" 1 null))
  (attempt
   (lambda ()
     (list
      (with-rig "replay-later-head.db"
        (lambda (g)
          (seed-node! g acct-a 1 "note")
          ((replace-of 1 1 "mine") g 1 (list (rid-h 1)))
          ((replace-of 1 2 "theirs") g 1 '())
          (let* ((a ((replace-of 1 1 "mine") g 1 (list (rid-h 1)))) (j (answer-json a)))
            (list (answer-status a) (replayed-of a) (member-of j "revision")
                  (member-of (member-of j "node") "revision")))))
      (with-rig "replay-create-purged.db"
        (lambda (g)
          ((create-of 1 "made") g 1 (list (rid-h 1)))
          ((event-of 'trash 1 1) g 1 '())
          ((event-of 'purge 1 2) g 1 '())
          (let* ((a ((create-of 1 "made") g 1 (list (rid-h 1)))) (j (answer-json a)))
            (list (answer-status a) (replayed-of a) (member-of j "revision") (member-of j "node")))))))))

(test-equal "replay: a PUT whose props would now be refused in the job is replayed: a Task's replace claiming TODO applies; once done, the same request is a replay, though sent with a new ID it is 412 at its If-Match and 409 status_fixed at the head's"
  '((200 #f) (200 "true") (412 "precondition_failed") (409 "status_fixed"))
  (attempt
   (lambda ()
     (with-rig "replay-props.db"
       (lambda (g)
         (seed-node! g acct-a 1 "task")
         (let* ((claim (lambda (rev k)
                         (send g 'PUT (node-path 1) (list (key-h 1) json-type (match-h rev) (rid-h k))
                               "{\"title\":\"t\",\"body\":\"b\",\"content_type\":\"text/plain\",\"props\":{\"status\":\"TODO\"}}")))
                (first (claim 1 1))
                (done ((event-of 'done 1 2) g 1 '()))
                (again (claim 1 1))
                (stale (claim 1 2))
                (fixed (claim 3 3)))
           (list (list (answer-status first) (replayed-of first))
                 (list (answer-status again) (replayed-of again))
                 (status+code stale) (status+code fixed))))))))

(test-equal "replay: needs a request that passes the checks before the job: a create's ID sent again with a body parse-content refuses is the 400, with the echo"
  '((201 #f) (400 "invalid_request" "5f0c1d2e-3a4b-4c5d-8e6f-000000000001" #f))
  (attempt
   (lambda ()
     (with-rig "replay-bad-body.db"
       (lambda (g)
         (let* ((first ((create-of 1 "made") g 1 (list (rid-h 1))))
                (bad (send g 'PUT (node-path 1) (list (key-h 1) json-type none-match (rid-h 1)) "{\"kind\":\"note\"}")))
           (list (list (answer-status first) (replayed-of first)) (refused-of bad))))))))

(test-equal "replay: two IDs on two rows of one account: each replays its own change; the rows hold them by seq"
  '((201 201) ((200 "true" 1) (200 "true" 2)) ((1 1 "create" 1 1) (2 2 "create" 1 2)))
  (attempt
   (lambda ()
     (with-rig "replay-two-ids.db"
       (lambda (g)
         (let* ((a ((create-of 1 "one") g 1 (list (rid-h 1))))
                (b ((create-of 2 "two") g 1 (list (rid-h 2))))
                (a2 ((create-of 1 "one") g 1 (list (rid-h 1))))
                (b2 ((create-of 2 "two") g 1 (list (rid-h 2)))))
           (list (map answer-status (list a b))
                 (map (lambda (x) (list (answer-status x) (replayed-of x) (seq-of x))) (list a2 b2))
                 (stamped g acct-a))))))))

;;; 409 request_id_reused
;;;
;;; The ID on another change: another node, another op, another If-Match,
;;; another link (type, target, or the other way). Each second request
;;; would apply without the ID, as the control after it shows: so the 409
;;; is the ID's, not a 412 or a 404 in its place. Each 409 carries the
;;; echo, no Techo-Replayed, changes nothing, and runs one write job.

;; reused : Rig Answer (-> Answer) -> (List ...)
;; The 409's status, code, echo and Techo-Replayed; whether the tables
;; were unchanged by it; then the status of CONTROL, the same request sent
;; with no ID.
(define (reused-case name seed first second control)
  (with-rig name
    (lambda (g)
      (seed g)
      (first g)
      (let* ((before (tables-of g))
             (r (second g))
             (after (tables-of g)))
        (list (refused-of r) (equal? before after) (answer-status (control g)))))))

(define reuse (list 409 "request_id_reused" (rid 1) #f))

(test-equal "409: the ID on another node: a create of node 2 with the ID of node 1's create; without it, 201"
  (list reuse #t 201)
  (attempt (lambda ()
             (reused-case "reuse-node.db" (lambda (g) #f)
                          (lambda (g) ((create-of 1 "one") g 1 (list (rid-h 1))))
                          (lambda (g) ((create-of 2 "two") g 1 (list (rid-h 1))))
                          (lambda (g) ((create-of 2 "two") g 1 '()))))))

(test-equal "409: the ID on another op: a trash of node 1 at its head with the ID of its archive; without it, 200"
  (list reuse #t 200)
  (attempt (lambda ()
             (reused-case "reuse-op.db" (lambda (g) (seed-node! g acct-a 1 "note"))
                          (lambda (g) ((event-of 'archive 1 1) g 1 (list (rid-h 1))))
                          (lambda (g) ((event-of 'trash 1 2) g 1 (list (rid-h 1))))
                          (lambda (g) ((event-of 'trash 1 2) g 1 '()))))))

(test-equal "409: the ID on another If-Match: a replace of node 1 at its head (2) with the ID of its replace at 1; without it, 200"
  (list reuse #t 200)
  (attempt (lambda ()
             (reused-case "reuse-match.db" (lambda (g) (seed-node! g acct-a 1 "note"))
                          (lambda (g) ((replace-of 1 1 "one") g 1 (list (rid-h 1))))
                          (lambda (g) ((replace-of 1 2 "two") g 1 (list (rid-h 1))))
                          (lambda (g) ((replace-of 1 2 "two") g 1 '()))))))

(test-equal "409: the ID on another link: of another target, of another type, the DELETE of the same link; without it, 201, 201 and 204"
  (list (list reuse #t 201) (list reuse #t 201) (list reuse #t 204))
  (attempt
   (lambda ()
     (let ((seed (lambda (g) (for-each (lambda (n) (seed-node! g acct-a n "note")) '(1 2 3))))
           (first (lambda (g) ((link-of 'link 1 "related" 2) g 1 (list (rid-h 1))))))
       (list (reused-case "reuse-target.db" seed first
                          (lambda (g) ((link-of 'link 1 "related" 3) g 1 (list (rid-h 1))))
                          (lambda (g) ((link-of 'link 1 "related" 3) g 1 '())))
             (reused-case "reuse-type.db" seed first
                          (lambda (g) ((link-of 'link 1 "mentions" 2) g 1 (list (rid-h 1))))
                          (lambda (g) ((link-of 'link 1 "mentions" 2) g 1 '())))
             (reused-case "reuse-unlink.db" seed first
                          (lambda (g) ((link-of 'unlink 1 "related" 2) g 1 (list (rid-h 1))))
                          (lambda (g) ((link-of 'unlink 1 "related" 2) g 1 '()))))))))

(test-equal "409: one write job, no key's last_used moved by it; then the lookup of the ID answers the first change"
  '((409 "request_id_reused") (1 1) #t (200 1 "create" "0190b3a4-5c6d-7e8f-9a0b-000000000001"))
  (attempt
   (lambda ()
     (with-rig "reuse-lookup.db"
       (lambda (g)
         ((create-of 1 "one") g 1 (list (rid-h 1)))
         ((rig-set-now! g) (+ now0 (* 3 86400000)))
         (let* ((jobs (jobs-of g))
                (used (run-read (rig-store g) (lambda (tx) (tx-query tx "SELECT id, last_used FROM api_keys ORDER BY id"))))
                (r ((create-of 2 "two") g 1 (list (rid-h 1))))
                (jobs2 (jobs-of g))
                (used2 (run-read (rig-store g) (lambda (tx) (tx-query tx "SELECT id, last_used FROM api_keys ORDER BY id"))))
                (l (lookup g 1 (rid 1))))
           (list (status+code r) (map - jobs2 jobs) (equal? used used2)
                 (list (answer-status l) (seq-of l) (member-of (answer-json l) "op")
                       (member-of (answer-json l) "id")))))))))

;;; Kept only on a change

(test-equal "not kept: a refusal is not remembered (the review's F1): a create under a trashed parent is 409 invalid_parent with the echo, its ID unknown; the parent untrashed, the same request applies; again, a replay; a second create of the node under a new ID is 412 with the echo; the lookup has the first ID's item and unknown_request for the second"
  (list (list 409 "invalid_parent" (rid 1) #f)
        (list 404 "unknown_request")
        (list 201 (rid 1) #f)
        (list 200 "true")
        (list 412 "precondition_failed" (rid 2) #f)
        (list 200 (rid 1) "create")
        (list 404 "unknown_request"))
  (attempt
   (lambda ()
     (with-rig "not-kept-refusal.db"
       (lambda (g)
         (seed-state! g acct-a 5 "project" 'trashed)
         (let* ((make (lambda (k)
                        (send g 'PUT (node-path 1) (list (key-h 1) json-type none-match (rid-h k))
                              (json->string (list (cons "kind" "note") (cons "title" "t") (cons "body" "b")
                                                  (cons "content_type" "text/plain") (cons "parent" (nid-text 5)))))))
                (refused (make 1))
                (unknown (lookup g 1 (rid 1)))
                (untrash ((event-of 'untrash 5 2) g 1 '()))
                (applied (make 1))
                (again (make 1))
                (second (make 2))
                (l1 (lookup g 1 (rid 1)))
                (l2 (lookup g 1 (rid 2))))
           (list (refused-of refused) (status+code unknown) (applied-of applied)
                 (list (answer-status again) (replayed-of again))
                 (refused-of second)
                 (list (answer-status l1) (member-of (answer-json l1) "request") (member-of (answer-json l1) "op"))
                 (status+code l2))))))))

(test-equal "not kept: a link's PUT that found the link there is 200 with the echo and no Techo-Replayed, writes no row, keeps no ID; sent again, kept again; the link removed, the same request applies (links are not fenced) and is then replayed"
  (list (list 200 (rid 1) #f) #t (list 404 "unknown_request") (list 200 (rid 1) #f)
        (list 201 (rid 1) #f) (list 200 "true"))
  (attempt
   (lambda ()
     (with-rig "not-kept-link.db"
       (lambda (g)
         (seed-node! g acct-a 1 "note") (seed-node! g acct-a 2 "note")
         (seed-link! g acct-a 1 "related" 2)
         (let* ((put (link-of 'link 1 "related" 2))
                (before (newest g acct-a))
                (kept (put g 1 (list (rid-h 1))))
                (same (= before (newest g acct-a)))
                (unknown (lookup g 1 (rid 1)))
                (kept2 (put g 1 (list (rid-h 1))))
                (gone ((link-of 'unlink 1 "related" 2) g 1 '()))
                (made (put g 1 (list (rid-h 1))))
                (again (put g 1 (list (rid-h 1)))))
           (list (applied-of kept) same (status+code unknown) (applied-of kept2) (applied-of made)
                 (list (answer-status again) (replayed-of again)))))))))

(test-equal "not kept: a link's DELETE that found none is 404 not_found with the echo, keeps no ID; the link made, the same request applies"
  (list (list 404 "not_found" (rid 1) #f) (list 404 "unknown_request") (list 204 (rid 1) #f))
  (attempt
   (lambda ()
     (with-rig "not-kept-unlink.db"
       (lambda (g)
         (seed-node! g acct-a 1 "note") (seed-node! g acct-a 2 "note")
         (let* ((del (link-of 'unlink 1 "related" 2))
                (none (del g 1 (list (rid-h 1))))
                (unknown (lookup g 1 (rid 1))))
           (seed-link! g acct-a 1 "related" 2)
           (list (refused-of none) (status+code unknown) (applied-of (del g 1 (list (rid-h 1)))))))))))

(test-equal "not kept: a job that raises after its change row is written (the stamp refused by a trigger) is a 500 and keeps nothing: no node, no change row, the ID unknown; the trigger gone, the same request applies, and is then replayed"
  (list 500 '(0 0) (list 404 "unknown_request") (list 201 (rid 1) #f) (list 200 "true"))
  (attempt
   (lambda ()
     (with-rig "not-kept-raise.db"
       (lambda (g)
         (with-raw g (lambda (db) (execute! db "CREATE TRIGGER no_stamp BEFORE UPDATE OF request ON changes BEGIN SELECT RAISE(ABORT, 'no stamp'); END")))
         (let-values (((raised out) (capture-output (lambda () ((create-of 1 "made") g 1 (list (rid-h 1)))))))
           (let* ((rows (run-read (rig-store g)
                                  (lambda (tx) (list (vector-ref (tx-query-row tx "SELECT count(*) FROM nodes") 0)
                                                     (vector-ref (tx-query-row tx "SELECT count(*) FROM changes") 0)))))
                  (unknown (lookup g 1 (rid 1))))
             (with-raw g (lambda (db) (execute! db "DROP TRIGGER no_stamp")))
             (let* ((applied ((create-of 1 "made") g 1 (list (rid-h 1))))
                    (again ((create-of 1 "made") g 1 (list (rid-h 1)))))
               (list (answer-status raised) rows (status+code unknown) (applied-of applied)
                     (list (answer-status again) (replayed-of again)))))))))))

(test-equal "accounts: another account's same ID applies: B's create with A's ID is 201; each, sent again, replays its own change; each account's lookup has its own"
  (list 201 201 (list 200 "true" (nid-text 2)) (list 200 "true" (nid-text 1))
        (list (nid-text 1) (nid-text 2)))
  (attempt
   (lambda ()
     (with-rig "accounts.db"
       (lambda (g)
         (let* ((a ((create-of 1 "a's") g 1 (list (rid-h 1))))
                (b ((create-of 2 "b's") g 3 (list (rid-h 1))))
                (b2 ((create-of 2 "b's") g 3 (list (rid-h 1))))
                (a2 ((create-of 1 "a's") g 1 (list (rid-h 1))))
                (la (lookup g 1 (rid 1)))
                (lb (lookup g 3 (rid 1))))
           (list (answer-status a) (answer-status b)
                 (list (answer-status b2) (replayed-of b2) (member-of (answer-json b2) "id"))
                 (list (answer-status a2) (replayed-of a2) (member-of (answer-json a2) "id"))
                 (list (member-of (answer-json la) "id") (member-of (answer-json lb) "id")))))))))

;;; The header, judged before any job

;; the bad shapes: upper case, braces, a urn, no dashes, 35 and 37
;; characters, a list of two in one field, a space inside, a tab inside,
;; empty, a g, a dash out of place
(define bad-ids
  (list (string-upcase (rid 1))
        (string-append "{" (rid 1) "}")
        (string-append "urn:uuid:" (rid 1))
        "5f0c1d2e3a4b4c5d8e6f000000000001"
        (substring (rid 1) 0 35)
        (string-append (rid 1) "0")
        (string-append (rid 1) ", " (rid 2))
        "5f0c1d2e-3a4b-4c5d-8e6f 000000000001"
        "5f0c1d2e-3a4b-4c5d-8e6f\t000000000001"
        ""
        "5f0c1d2e-3a4b-4c5d-8e6f-00000000000g"
        "5f0c1d2e3-a4b-4c5d-8e6f-000000000001"))

(test-equal "header: every bad shape on a PUT is the 400 invalid_request before any job, the key's read job too, with no echo; nothing written"
  (map (lambda (x) (list 400 "invalid_request" #f '(0 0))) bad-ids)
  (attempt
   (lambda ()
     (with-rig "header-bad.db"
       (lambda (g)
         (let ((t0 (tables-of g)))
           (let loop ((xs bad-ids) (acc '()))
             (if (null? xs)
                 (if (equal? t0 (tables-of g)) (reverse acc) (list 'written (reverse acc)))
                 (let* ((j (jobs-of g))
                        (a ((create-of 1 "t") g 1 (list (raw-rid-h (car xs)))))
                        (j2 (jobs-of g)))
                   (loop (cdr xs) (cons (list (answer-status a) (member-of (answer-json a) "code") (echo-of a)
                                              (map - j2 j))
                                        acc)))))))))))

(test-equal "header: a bad shape on each of the thirteen is the 400 before any job, with no echo; nothing written"
  (map (lambda (c) (list (car c) 400 "invalid_request" #f '(0 0) #t)) thirteen)
  (attempt
   (lambda ()
     (in-order (lambda (c)
            (with-rig (string-append "header-bad-" (symbol->string (car c)) ".db")
              (lambda (g)
                ((cadr c) g)
                (let* ((t0 (tables-of g)) (j (jobs-of g))
                       (a ((caddr c) g 1 (list (raw-rid-h (string-upcase (rid 1))))))
                       (j2 (jobs-of g)))
                  (list (car c) (answer-status a) (member-of (answer-json a) "code") (echo-of a) (map - j2 j)
                        (equal? t0 (tables-of g)))))))
          thirteen))))

(test-equal "header: the field twice is the 400 before any job, the same good ID both times or two good IDs, on a PUT and on an archive"
  (map (lambda (x) (list 400 "invalid_request" #f '(0 0))) '(1 2 3 4))
  (attempt
   (lambda ()
     (with-rig "header-twice.db"
       (lambda (g)
         (seed-node! g acct-a 2 "note")
         (in-order (lambda (headers)
                     (let* ((j (jobs-of g))
                            (a (if (eq? (car headers) 'put)
                                   ((create-of 1 "t") g 1 (cdr headers))
                                   ((event-of 'archive 2 1) g 1 (cdr headers))))
                            (j2 (jobs-of g)))
                       (list (answer-status a) (member-of (answer-json a) "code") (echo-of a) (map - j2 j))))
                   (list (list 'put (rid-h 1) (rid-h 1)) (list 'put (rid-h 1) (rid-h 2))
                         (list 'archive (rid-h 1) (rid-h 1)) (list 'archive (rid-h 1) (rid-h 2)))))))))

(test-equal "header, the stack as a whole: a value sent with spaces and tabs around it is accepted, and the write applies echoing the ID alone (the HTTP server takes a field's spaces and tabs off before any handler; test-request-id.sps holds (techo request-id)'s own trim)"
  (list 201 (rid 1) (list (list 1 1 1)))
  (attempt
   (lambda ()
     (with-rig "header-spaces.db"
       (lambda (g)
         (let ((a ((create-of 1 "t") g 1 (list (raw-rid-h (string-append " \t" (rid 1) "\t "))))))
           (list (answer-status a) (echo-of a)
                 (map (lambda (r) (list (car r) (cadr r) (list-ref r 4))) (stamped g acct-a)))))))))

(test-equal "header: any version and variant: node 1's own id as its create's ID applies and replays; the nil UUID applies; upper case is the 400"
  (list (list 201 (nid-text 1)) (list 200 "true" (nid-text 1))
        (list 201 "00000000-0000-0000-0000-000000000000")
        (list 400 "invalid_request"))
  (attempt
   (lambda ()
     (with-rig "header-versions.db"
       (lambda (g)
         (let* ((a ((create-of 1 "t") g 1 (list (raw-rid-h (nid-text 1)))))
                (a2 ((create-of 1 "t") g 1 (list (raw-rid-h (nid-text 1)))))
                (b ((create-of 2 "t") g 1 (list (raw-rid-h "00000000-0000-0000-0000-000000000000"))))
                (c ((create-of 3 "t") g 1 (list (raw-rid-h (string-upcase (nid-text 3)))))))
           (list (list (answer-status a) (echo-of a)) (list (answer-status a2) (replayed-of a2) (member-of (answer-json a2) "request"))
                 (list (answer-status b) (echo-of b)) (status+code c))))))))

(test-equal "order: a bad key's shape with a bad header is the 401, no job; an unknown key with a bad header the 400, no job; no If-Match with a bad header the 428; a bad header the 400 before the media type, the body's JSON and its cap, no job"
  '((401 "unauthorized" (0 0)) (400 "invalid_request" (0 0)) (428 "precondition_required" (0 0))
    (400 "invalid_request" (0 0)) (400 "invalid_request" (0 0)) (400 "invalid_request" (0 0)))
  (attempt
   (lambda ()
     (with-rig "header-order.db"
       (lambda (g)
         (seed-node! g acct-a 2 "note")
         (let ((bad (raw-rid-h (string-upcase (rid 1)))))
           (in-order (lambda (thunk)
                       (let* ((j (jobs-of g)) (a (thunk)) (j2 (jobs-of g)))
                         (append (status+code a) (list (map - j2 j)))))
                     (list (lambda () (send g 'PUT (node-path 1) (list (cons "Authorization" "Bearer nope") json-type none-match bad)
                                            (content "t" "b")))
                           (lambda () (send g 'PUT (node-path 1) (list (key-h 9) json-type none-match bad) (content "t" "b")))
                           (lambda () (send g 'POST (string-append (node-path 2) "/archive") (list (key-h 1) bad)))
                           (lambda () (send g 'PUT (node-path 1) (list (key-h 1) (cons "Content-Type" "text/plain") none-match bad)
                                            "hello"))
                           (lambda () (send g 'PUT (node-path 1) (list (key-h 1) json-type none-match bad) "{nope"))
                           (lambda () (send g 'PUT (node-path 1) (list (key-h 1) json-type none-match bad)
                                            (make-string (+ (* 2 1024 1024) 1) #\space)))))))))))

(test-equal "header: on a read it is ignored, a bad one too: the node, the list, its revisions, its links, the feed, latest and the tags answer as without it, with no echo"
  '(#t #t)
  (attempt
   (lambda ()
     (with-rig "header-reads.db"
       (lambda (g)
         ((create-of 1 "t") g 1 (list (rid-h 1)))
         (let* ((paths (list (node-path 1) "/v1/nodes" (string-append (node-path 1) "/revisions")
                             (string-append (node-path 1) "/links") "/v1/changes" "/v1/changes/latest" "/v1/tags"
                             "/v1/search?q=t"))
                (seen (lambda (extra)
                        (in-order (lambda (p) (let ((a (send g 'GET p (cons (key-h 1) extra))))
                                           (list (answer-status a) (answer-json a) (echo-of a))))
                             paths)))
                (plain (seen '())))
           (list (equal? plain (seen (list (rid-h 2))))
                 (equal? plain (seen (list (raw-rid-h "nope") (raw-rid-h "nope")))))))))))

(test-equal "the three: move-children, a tag's rename and its removal refuse the header, a good ID too: 400 invalid_request before any job, no echo; a bad one the same; without, each answers 200"
  '(((400 "invalid_request" #f (0 0)) (400 "invalid_request" #f (0 0)) 200)
    ((400 "invalid_request" #f (0 0)) (400 "invalid_request" #f (0 0)) 200)
    ((400 "invalid_request" #f (0 0)) (400 "invalid_request" #f (0 0)) 200))
  (attempt
   (lambda ()
     (with-rig "the-three.db"
       (lambda (g)
         (seed-node! g acct-a 1 "project")
         (run-write (rig-store g)
                    (lambda (tx) (insert-node! tx (nid 2) acct-a "note" "s" "b" "text/plain" "{}" (nid 1) '("x") 5000)))
         (let* ((routes
                 (list (lambda (extra)
                         (send g 'POST (string-append (node-path 1) "/move-children")
                               (append (list (key-h 1) json-type (match-h 1)) extra) "{\"parent\":null}"))
                       (lambda (extra)
                         (send g 'POST "/v1/tags/rename" (append (list (key-h 1) json-type) extra)
                               "{\"from\":\"x\",\"to\":\"y\"}"))
                       (lambda (extra)
                         (send g 'POST "/v1/tags/remove" (append (list (key-h 1) json-type) extra) "{\"tag\":\"y\"}"))))
                (refusal (lambda (thunk)
                           (let* ((j (jobs-of g)) (a (thunk)) (j2 (jobs-of g)))
                             (list (answer-status a) (member-of (answer-json a) "code") (echo-of a) (map - j2 j))))))
           (in-order (lambda (r)
                       (list (refusal (lambda () (r (list (rid-h 1)))))
                             (refusal (lambda () (r (list (raw-rid-h "nope")))))
                             (answer-status (r '()))))
                     routes)))))))

;;; The echo
;;;
;;; Every answer a route that takes the header makes to a request with a
;;; good ID carries it back (K7, K9): applied, replayed, kept, and every
;;; refusal the route makes, the body's cap's 413 among them. The 401,
;;; 500, 503 and 504 are promised none, and no test here asks.

(test-equal "echo: on every answer the routes make to a good ID: 201, a replay, a link kept, 400 (a bad path id, a bad body, no JSON), 404, 409 (a state's, a reused ID's), 412, 413 (the body's cap, the props' cap, the request's cap), 415, 428; and on none of them without the header"
  (list (map (lambda (x) (list (car x) (cadr x) (rid (caddr x))))
             '((201 #f 10) (200 #f 10) (200 #f 11) (400 "invalid_request" 12) (400 "invalid_request" 13)
               (400 "invalid_json" 14) (404 "not_found" 15) (409 "wrong_state" 16) (409 "request_id_reused" 10)
               (412 "precondition_failed" 17) (413 "payload_too_large" 18) (413 "props_too_large" 19)
               (413 "payload_too_large" 20) (415 "unsupported_media_type" 21) (428 "precondition_required" 22)))
        (list (list 201 #f #f) (list 412 "precondition_failed" #f) (list 404 "not_found" #f)
              (list 413 "payload_too_large" #f) (list 428 "precondition_required" #f)))
  (attempt
   (lambda ()
     (with-rig "echo.db"
       (lambda (g)
         (seed-node! g acct-a 2 "note") (seed-node! g acct-a 3 "note") (seed-link! g acct-a 2 "related" 3)
         (let* ((seen (lambda (a) (list (answer-status a)
                                        (let ((c (member-of (answer-json a) "code"))) (if (string? c) c #f))
                                        (echo-of a))))
                (put (lambda (n extra pre body)
                       (send g 'PUT (node-path n) (append (list (key-h 1) json-type pre) extra) body)))
                (big-body (json->string (list (cons "kind" "note") (cons "title" "t")
                                              (cons "body" (make-string (+ (* 1024 1024) 1) #\a))
                                              (cons "content_type" "text/plain"))))
                (big-props (json->string
                            (list (cons "kind" "contact") (cons "title" "t") (cons "body" "b")
                                  (cons "content_type" "text/plain")
                                  (cons "props"
                                        (list (cons "emails"
                                                    (map (lambda (i)
                                                           (cons (string-append "e" (number->string i))
                                                                 (list (cons "address" "a@b")
                                                                       (cons "label" (make-string 1000 #\x)))))
                                                         '(1 2 3 4 5))))))))
                (huge (make-string (+ (* 2 1024 1024) 1) #\space))
                (with-id
                 (in-order (lambda (p) (seen ((cdr p) (list (rid-h (car p))))))
                           (list (cons 10 (lambda (x) (put 1 x none-match (content "t" "b"))))
                                 (cons 10 (lambda (x) (put 1 x none-match (content "t" "b"))))
                                 (cons 11 (lambda (x) ((link-of 'link 2 "related" 3) g 1 x)))
                                 (cons 12 (lambda (x) (send g 'POST "/v1/nodes/nope/archive" (append (list (key-h 1) (match-h 1)) x))))
                                 (cons 13 (lambda (x) (put 4 x none-match "{\"kind\":\"note\"}")))
                                 (cons 14 (lambda (x) (put 4 x none-match "{nope")))
                                 (cons 15 (lambda (x) ((event-of 'archive 9 1) g 1 x)))
                                 (cons 16 (lambda (x) ((event-of 'unarchive 2 1) g 1 x)))
                                 (cons 10 (lambda (x) ((event-of 'archive 3 1) g 1 x)))
                                 (cons 17 (lambda (x) ((event-of 'archive 2 5) g 1 x)))
                                 (cons 18 (lambda (x) (put 4 x none-match big-body)))
                                 (cons 19 (lambda (x) (put 4 x none-match big-props)))
                                 (cons 20 (lambda (x) (put 4 x none-match huge)))
                                 (cons 21 (lambda (x) (send g 'PUT (node-path 4) (append (list (key-h 1) (cons "Content-Type" "text/plain") none-match) x) "t")))
                                 (cons 22 (lambda (x) (send g 'POST (string-append (node-path 2) "/archive") (cons (key-h 1) x)))))))
                (without
                 (in-order (lambda (thunk) (seen (thunk)))
                           (list (lambda () (put 5 '() none-match (content "t" "b")))
                                 (lambda () ((event-of 'archive 2 5) g 1 '()))
                                 (lambda () ((event-of 'archive 9 1) g 1 '()))
                                 (lambda () (put 4 '() none-match huge))
                                 (lambda () (send g 'POST (string-append (node-path 2) "/archive") (list (key-h 1))))))))
           (list with-id without)))))))

;; B1 (task 4): a body's failure is answered by the route's own read-body,
;; so it carries the echo; its status is the failure's own, not always the
;; cap's 413. A chunk size that is no hex is the server's 400.
(test-equal "B1: a body's failure is answered with its own status: a malformed chunked body is the 400, not a 413; on a node's PUT with a good ID it carries the echo, on move-children (which takes no ID) none; one response each, after the key's read job, and no write job"
  (list (list 400 "invalid_request" (rid 1) '(1 0)) (list 400 "invalid_request" #f '(1 0)))
  (attempt
   (lambda ()
     (with-rig "body-failed.db"
       (lambda (g)
         (seed-node! g acct-a 2 "note")
         (let ((malformed (lambda (method path headers)
                            (let* ((j (jobs-of g))
                                   (as ((rig-raw g)
                                        (string->utf8
                                         (string-append
                                          (utf8->string
                                           (request-bytes method path
                                                          (append headers (list (cons "Transfer-Encoding" "chunked")))))
                                          "zz\r\n"))))
                                   (j2 (jobs-of g)))
                              (if (= (length as) 1)
                                  (let ((a (car as)))
                                    (list (answer-status a) (member-of (answer-json a) "code") (echo-of a) (map - j2 j)))
                                  (list 'responses (length as)))))))
           (in-order (lambda (thunk) (thunk))
                     (list (lambda () (malformed 'PUT (node-path 1) (list (key-h 1) json-type none-match (rid-h 1))))
                           (lambda () (malformed 'POST (string-append (node-path 2) "/move-children")
                                                 (list (key-h 1) json-type (match-h 1))))))))))))

;;; GET /v1/requests/:id

(test-equal "lookup: an ID used is 200 and the feed's item for its change, exactly as GET /v1/changes has it, with Cache-Control: no-store, no Techo-Replayed, no echo, one read job and no write job"
  (list 200 #t "no-store" #f #f '(1 0))
  (attempt
   (lambda ()
     (with-rig "lookup-used.db"
       (lambda (g)
         ((create-of 1 "t") g 1 (list (rid-h 1)))
         ((replace-of 1 1 "u") g 1 (list (rid-h 2)))
         (let* ((j (jobs-of g))
                (a (send g 'GET (request-path (rid 1)) (list (key-h 1) (rid-h 3))))
                (j2 (jobs-of g)))
           (list (answer-status a) (equal? (answer-json a) (feed-item-at g 1 1)) (store-of a) (replayed-of a)
                 (echo-of a) (map - j2 j))))))))

(test-equal "lookup: an ID never used, and another account's ID, are 404 unknown_request (never not_found), with Cache-Control: no-store, one read job each"
  (list (list 404 "unknown_request" "no-store" '(1 0)) (list 404 "unknown_request" "no-store" '(1 0))
        (list 200 (nid-text 1)))
  (attempt
   (lambda ()
     (with-rig "lookup-unknown.db"
       (lambda (g)
         ((create-of 1 "t") g 1 (list (rid-h 1)))
         (let ((ask (lambda (who k)
                      (let* ((j (jobs-of g)) (a (lookup g who (rid k))) (j2 (jobs-of g)))
                        (append (status+code a) (list (store-of a) (map - j2 j)))))))
           (list (ask 1 2) (ask 3 1)
                 (let ((a (lookup g 1 (rid 1)))) (list (answer-status a) (member-of (answer-json a) "id"))))))))))

(test-equal "lookup: a bad ID is the 400 with Cache-Control: no-store and no job: upper case, 35 characters, 37, no dashes, a g, a node's word"
  (map (lambda (x) (list 400 "invalid_request" "no-store" '(0 0))) '(1 2 3 4 5 6))
  (attempt
   (lambda ()
     (with-rig "lookup-bad.db"
       (lambda (g)
         (in-order (lambda (text)
                (let* ((j (jobs-of g)) (a (lookup g 1 text)) (j2 (jobs-of g)))
                  (append (status+code a) (list (store-of a) (map - j2 j)))))
              (list (string-upcase (rid 1)) (substring (rid 1) 0 35) (string-append (rid 1) "0")
                    "5f0c1d2e3a4b4c5d8e6f000000000001" "5f0c1d2e-3a4b-4c5d-8e6f-00000000000g" "nope")))))))

(test-equal "lookup: no key is the 401 with no job; an unknown key the 401 from its read job; each with Cache-Control: no-store; POST, PUT and DELETE are 405, allow GET, HEAD"
  '((401 "unauthorized" "no-store" (0 0)) (401 "unauthorized" "no-store" (1 0))
    (405 "method_not_allowed" "GET, HEAD") (405 "method_not_allowed" "GET, HEAD") (405 "method_not_allowed" "GET, HEAD"))
  (attempt
   (lambda ()
     (with-rig "lookup-key.db"
       (lambda (g)
         (let* ((j0 (jobs-of g))
                (a (send g 'GET (request-path (rid 1)) '()))
                (j1 (jobs-of g))
                (b (lookup g 9 (rid 1)))
                (j2 (jobs-of g)))
           (append (list (append (status+code a) (list (store-of a) (map - j1 j0)))
                         (append (status+code b) (list (store-of b) (map - j2 j1))))
                   (in-order (lambda (m) (let ((x (send g m (request-path (rid 1)) (list (key-h 1)))))
                                      (append (status+code x) (list (answer-header x "allow")))))
                        '(POST PUT DELETE)))))))))

(test-equal "lookup: a purged node's change has node null; a link's change its link"
  (list (list "purge" 'null) (list "link" (list (cons "type" "blocks") (cons "target" (nid-text 2)))))
  (attempt
   (lambda ()
     (with-rig "lookup-shapes.db"
       (lambda (g)
         (seed-node! g acct-a 1 "note") (seed-node! g acct-a 2 "note") (seed-state! g acct-a 3 "note" 'trashed)
         ((link-of 'link 1 "blocks" 2) g 1 (list (rid-h 2)))
         ((event-of 'purge 3 2) g 1 (list (rid-h 1)))
         (in-order (lambda (kf)
                     (let ((j (answer-json (lookup g 1 (rid (car kf))))))
                       (list (member-of j "op") (member-of j (cdr kf)))))
                   '((1 . "node") (2 . "link"))))))))

;;; The feed

(test-equal "feed: an item whose write carried an ID has its text as request; one without, null"
  (list (rid 1) 'null)
  (attempt
   (lambda ()
     (with-rig "feed-request.db"
       (lambda (g)
         ((create-of 1 "t") g 1 (list (rid-h 1)))
         ((create-of 2 "t") g 1 '())
         (in-order (lambda (s) (member-of (feed-item-at g 1 s) "request")) '(1 2)))))))

;;; The lookup's other answers (the client's Q2): made outside the route,
;;; each in the format with a code of its own, never not_found nor
;;; unknown_request.

;; with-fault-rig : String (Rig (Any -> Void) -> A) -> A
;; with-rig's file and router, its read runner raising the condition
;; FAULT! last set (none: it runs the job), as the database or a deadline
;; would raise it.
(define (with-fault-rig name body)
  (let ((s (open-test-store dir name))
        (fault (vector #f)))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (run-write s seed!)
        (let* ((read (lambda (job) (let ((f (vector-ref fault 0))) (if f (raise f) ((store-reader s) job)))))
               (clock (step-clock 0 1))
               (h (wrap-server (make-router (node-routes read (store-writer s) (lambda () now0) clock) not-found)
                               (lambda (l) #f) 10000 clock)))
          (body (lambda (method target headers) (exchange h method target headers))
                (lambda (c) (vector-set! fault 0 c)))))
      (lambda () (close-test-store! s)))))

(define (condition-of rtd . fields)
  (apply (record-constructor (make-record-constructor-descriptor rtd #f #f)) fields))

(test-equal "lookup: its read raising is the 500 internal, the database unavailable the 503 unavailable, its deadline the 504 timeout: never not_found or unknown_request"
  '((500 "internal") (503 "unavailable") (504 "timeout") (404 "unknown_request"))
  (attempt
   (lambda ()
     (with-fault-rig "lookup-faults.db"
       (lambda (call fault!)
         (let ((ask (lambda () (status+code (call 'GET (request-path (rid 1)) (list (key-h 1)))))))
           (fault! (condition (make-error) (make-message-condition "a stand-in for a failed read")))
           (let-values (((a out) (capture-output ask)))
             (fault! (condition-of (record-type-descriptor &db-unavailable) 'busy #f #f))
             (let ((b (ask)))
               (fault! (condition-of (record-type-descriptor &deadline-passed)))
               (let ((c (ask)))
                 (fault! #f)
                 (list a b c (ask)))))))))))

;;; A cursor made before migration 11

;; fnv-row : Natural Natural Bytevector Natural String (U String #f) (U Bytevector #f) -> Natural
;; A change row's check as the server of slice 9 made it, written again
;; here, not (techo feed)'s: 64-bit FNV-1a over seq and created (8 bytes
;; each, big-endian), the node's 16 bytes, revision (8), then op, type and
;; target, each 255 for none, else a length byte and its bytes.
(define (fnv-row seq created node revision op type target)
  (let* ((be8 (lambda (n) (let loop ((i 0) (acc '()))
                            (if (= i 8) acc
                                (loop (+ i 1) (cons (bitwise-and (bitwise-arithmetic-shift-right n (* 8 i)) 255) acc))))))
         (field (lambda (x) (if (not x) '(255)
                                (let ((bv (if (string? x) (string->utf8 x) x)))
                                  (cons (bytevector-length bv) (bytevector->u8-list bv))))))
         (bytes (append (be8 seq) (be8 created) (bytevector->u8-list node) (be8 revision)
                        (field op) (field type) (field target))))
    (fold-left (lambda (h b) (mod (* (bitwise-xor h b) 1099511628211) (expt 2 64))) 14695981039346656037 bytes)))

(define (hex16 n)
  (let ((s (string-downcase (number->string n 16))))
    (string-append (make-string (- 16 (string-length s)) #\0) s)))

(test-equal "feed: a cursor of a file at version 10, made as the server of slice 9 made it (resume 1, bound to row 3, a link's), still pages after migration 11: rows 2 and 3, their request null; one bound to a digest of another row expires"
  '((applied (11) #f 11) 200 ((2 "create" null) (3 "link" null)) 410)
  (attempt
   (lambda ()
     (let* ((p (string-append dir "/cursor-v10.db"))
            (ten (filter (lambda (m) (<= (car m) 10)) migrations)))
       (for-each (lambda (x) (when (file-exists? (string-append p x)) (delete-file (string-append p x)))) '("" "-wal" "-shm"))
       (migrate! p ten)
       (let ((d (make-test-doorway p ten 100)))
         (dynamic-wind
           (lambda () #f)
           (lambda ()
             (in-host (lambda ()
                        (db-write d (lambda (tx)
                                      (seed! tx)
                                      (insert-node! tx (nid 1) acct-a "note" "t" "b" "text/plain" "{}" #f '() 5000)
                                      (insert-node! tx (nid 2) acct-a "note" "t" "b" "text/plain" "{}" #f '() 5001)
                                      (insert-link! tx acct-a (nid 1) "related" (nid 2) 1 5002))))))
           (lambda () (guard (e (#t #f)) (doorway-stop-readers! d)) (guard (e (#t #f)) (doorway-stop-writer! d)))))
       (let* ((db (open-database p '((busy-timeout . 1000))))
              (row (query-row db "SELECT seq, created, node, revision, op, type, target FROM changes WHERE owner = ? AND seq = 3" acct-a))
              (mark (vector-ref (query-row db "SELECT mark FROM restores WHERE id = 1") 0))
              (digest (fnv-row (vector-ref row 0) (vector-ref row 1) (vector-ref row 2) (vector-ref row 3)
                               (vector-ref row 4) (vector-ref row 5) (vector-ref row 6))))
         (close-database! db)
         (let* ((applied (migrate! p migrations))
                (cursor (string-append (hex16 1) (hex16 3) (hex16 digest) (hex16 mark)))
                (other (string-append (hex16 1) (hex16 3) (hex16 (bitwise-xor digest 1)) (hex16 mark)))
                (d (make-test-doorway p migrations 100)))
           (dynamic-wind
             (lambda () #f)
             (lambda ()
               (let* ((clock (step-clock 0 1))
                      (h (wrap-server (make-router (node-routes (lambda (job) (db-read d job)) (lambda (job) (db-write d job))
                                                                (lambda () now0) clock)
                                                   not-found)
                                      (lambda (l) #f) 10000 clock))
                      (a (exchange h 'GET (string-append "/v1/changes?after=" cursor) (list (key-h 1))))
                      (b (exchange h 'GET (string-append "/v1/changes?after=" other) (list (key-h 1)))))
                 (list applied (answer-status a)
                       (map (lambda (i) (list (member-of i "seq") (member-of i "op") (member-of i "request")))
                            (let ((v (member-of (answer-json a) "items"))) (if (vector? v) (vector->list v) '())))
                       (answer-status b))))
             (lambda () (guard (e (#t #f)) (doorway-stop-readers! d)) (guard (e (#t #f)) (doorway-stop-writer! d))))))))))

;;; Layer 4: two copies of one write truly at once
;;;
;;; The real doorway (make-doorway: a write thread, a read thread, the
;;; queue) and one test host with two clients, each sending the same
;;; write. The writer's first job waits, on the write thread, until the
;;; second copy's job has been handed to the writer: so both copies are in
;;; flight at once, the second queued behind the first. Then each answers.
;;; One applies; the other is the replay; one change row, holding the ID.
;;; Without an ID, the same two copies are one write and a 412: the ID is
;;; what makes the second a replay.

;; Flag : a boolean a thread sets and another waits for, under a mutex.
(define-record-type flag (fields mx cv (mutable on?)))
(define (new-flag) (make-flag (make-mutex) (make-condition) #f))
(define (flag-set! f)
  (with-mutex (flag-mx f) (flag-on?-set! f #t) (condition-broadcast (flag-cv f))))

;; await-flag : Flag Natural -> Boolean     set within MS ms of real time?
(define (await-flag f ms)
  (let ((stop (+ (real-time) ms)))
    (with-mutex (flag-mx f)
      (let loop ()
        (cond ((flag-on? f) #t)
              ((>= (real-time) stop) #f)
              (else (condition-wait (flag-cv f) (flag-mx f) (make-time 'time-duration 5000000 0))
                    (loop)))))))

(define (unset name) #f)

;; latin-1 : Bytevector -> String
(define (latin-1 bv) (list->string (map integer->char (bytevector->u8-list bv))))

;; seen-of : TestResponse -> (List Natural (U String #f) (U String #f) Boolean)
;; Its status, Techo-Replayed, the echo, and whether it carries an ETag.
(define (seen-of r)
  (let ((h (lambda (name)
             (let ((p (find (lambda (p) (string-ci=? (latin-1 (car p)) name)) (test-response-headers r))))
               (and p (latin-1 (cdr p)))))))
    (list (test-response-status r) (h "techo-replayed") (h "techo-request-id") (and (h "etag") #t))))

;; status<? : (List Natural ...) (List Natural ...) -> Boolean     by status, then by Techo-Replayed
(define (seen<? a b)
  (or (< (car a) (car b))
      (and (= (car a) (car b)) (not (cadr a)) (cadr b) #t)))

;; at-once : String (Tx -> Void) Bytevector -> (List ...)
;; A fresh seeded file NAME, SEED! run on it; then BYTES, one request,
;; sent on two connections of one host before either is answered, through
;; the real doorway and wrap-server. Whether the first write job saw the
;; second handed over while it waited; the write jobs handed over; each
;; answer's seen-of, sorted; and A's change rows: seq, op, and the ID's
;; last byte (#f for none).
(define (at-once name seed-more! bytes)
  (let* ((s (open-test-store dir name))
         (path (store-path s)))
    (run-write s seed!)
    (run-write s seed-more!)
    (close-test-store! s)
    (let ((d (make-doorway path 1 migrations))
          (outcome #f))
      (dynamic-wind
        (lambda () #f)
        (lambda ()
          (doorway-open-writer! d)
          (doorway-open-readers! d)
          (let* ((second (new-flag))
                 (waited (vector 'not-run))
                 (handed 0)
                 (read (lambda (job) (db-read d job)))
                 (write (lambda (job)
                          (set! handed (+ handed 1))
                          (let ((k handed))
                            (when (= k 2) (flag-set! second))
                            (db-write d (if (= k 1)
                                            (lambda (tx)
                                              (vector-set! waited 0 (await-flag second 5000))
                                              (job tx))
                                            job)))))
                 (clock (step-clock 0 1))
                 (h (wrap-server (make-router (node-routes read write (lambda () now0) clock) not-found)
                                 (lambda (l) #f) 10000 clock))
                 (host (make-test-host (circuit->handler h unset) unset))
                 (c1 (test-host-connect! host))
                 (c2 (test-host-connect! host)))
            (test-client-send! c1 bytes)
            (test-client-send! c2 bytes)
            (let ((stop (+ (real-time) 10000)))
              (let loop ()
                (test-host-advance! host 0)
                (unless (or (and (pair? (test-client-responses c1)) (pair? (test-client-responses c2)))
                            (> (real-time) stop))
                  (loop))))
            (set! outcome
                  (list (vector-ref waited 0) handed
                        (list-sort seen<? (map seen-of (append (test-client-responses c1) (test-client-responses c2))))))))
        (lambda ()
          (guard (e (#t #f)) (doorway-stop-readers! d))
          (guard (e (#t #f)) (doorway-stop-writer! d))))
      (let ((db (open-database path '((busy-timeout . 1000)))))
        (dynamic-wind
          (lambda () #f)
          (lambda ()
            (append outcome
                    (list (map (lambda (r) (list (vector-ref r 0) (vector-ref r 1)
                                                 (let ((q (vector-ref r 2))) (and (bytevector? q) (bytevector-u8-ref q 15)))))
                               (query db "SELECT seq, op, request FROM changes WHERE owner = ? ORDER BY seq" acct-a)))))
          (lambda () (close-database! db)))))))

(test-equal "at once: two copies of a create with one ID on two connections, both in flight: one 201 with the echo, one replay (200, Techo-Replayed, the echo, no ETag); one change row, holding the ID"
  (list #t 2 (list (list 200 "true" (rid 1) #f) (list 201 #f (rid 1) #t)) '((1 "create" 1)))
  (attempt
   (lambda ()
     (at-once "at-once-create.db" (lambda (tx) #f)
              (request-bytes 'PUT (node-path 1) (list (key-h 1) json-type none-match (rid-h 1)) (content "t" "b"))))))

(test-equal "at once: two copies of an archive with one ID: one 200 with its ETag, one replay; one change row past the seed's, holding the ID"
  (list #t 2 (list (list 200 #f (rid 1) #t) (list 200 "true" (rid 1) #f)) '((1 "create" #f) (2 "archive" 1)))
  (attempt
   (lambda ()
     (at-once "at-once-archive.db"
              (lambda (tx) (insert-node! tx (nid 1) acct-a "note" "seed" "b" "text/plain" "{}" #f '() 5000))
              (request-bytes 'POST (string-append (node-path 1) "/archive") (list (key-h 1) (match-h 1) (rid-h 1)))))))

(test-equal "at once, the control: the same two copies of a create with no ID are one 201 and one 412; one change row, no ID"
  (list #t 2 (list (list 201 #f #f #t) (list 412 #f #f #f)) '((1 "create" #f)))
  (attempt
   (lambda ()
     (at-once "at-once-control.db" (lambda (tx) #f)
              (request-bytes 'PUT (node-path 1) (list (key-h 1) json-type none-match) (content "t" "b"))))))

(test-end "request-routes")

(exit (suite-exit-status runner))

#!r6rs
;;; The mark routes suite (slice 11, task 2): the file's restore mark on
;;; the routes of (techo node-routes), served as tests/test-node-routes.sps
;;; serves them: a router of node-routes inside the whole stack
;;; (wrap-server), against real SQLite through the test doorway, raw HTTP
;;; bytes in through circuit's test host.
;;;
;;;   the sixteen    every write route (PUT's create and replace apart)
;;;                  with Techo-Mark absent, the file's, another, badly
;;;                  shaped, sent twice: status, code, the answer's mark,
;;;                  what was written, the jobs; absent and same answer
;;;                  alike, whole; another is 412 restored, nothing
;;;                  written, no ID kept, and the same ID with the file's
;;;                  mark then applies
;;;   shown          every answer made inside a job carries the file's
;;;                  mark, read in that one job: each read's 200 and 404,
;;;                  the feed's 410, the lookup's 200 and 404, each write's
;;;                  404, 409 and 412; the answers made before any job,
;;;                  the router's, the stack's 500, 503 and 504, the key
;;;                  routes and health carry none
;;;   the change     after the file's mark changes (set-restore-mark!, in
;;;                  a write job, as a restore changes it), the old mark is
;;;                  refused and the new one applies; no mark still applies
;;;   request IDs    the ID first, then the mark: a replay whatever mark;
;;;                  request_id_reused whatever mark; restored keeps no ID
;;;                  and carries the echo
;;;   the hole       the plan's lost edit on the real routes, two files
;;;                  standing for the history before and after a restore
;;;   reads          a sent mark, right, wrong or malformed, changes no read
;;;   accounts       the mark is the file's, the same for every account
;;;
;;; Each test gets a file of its own (a rig), seeded through the store's
;;; own procedures: account A with key 1, account B with key 3. Node n's id
;;; is a v7 UUID whose last twelve hex digits are n. The mark a test sends
;;; is written here (hex16), never by (techo feed). Everything that can
;;; raise is computed under `attempt`.
(import (rnrs)
        (srfi :64)
        (only (chezscheme) make-list)
        (techo-testing)
        (circuit)
        (only (circuit router) make-router)
        (only (circuit http-server) &deadline-passed)
        (only (jsonparse easy) json->string)
        (http-support)
        (techo errors)
        (only (techo keys) key-secret)
        (except (techo store) key-hash)
        (only (techo auth) key-hash)
        (only (techo doorway) tx-query tx-query-row &db-unavailable)
        (only (techo nodes) parse-node-id)
        (only (techo node-store) insert-node! write-node! set-node-state! insert-link! restore-mark
              set-restore-mark!)
        (only (techo app) wrap-server make-app)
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

(define dir (fresh-dir "test-mark-routes"))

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

;;; Ids, paths, request IDs and marks

;; hex12 : Natural -> String     N as twelve lower-case hex digits
(define (hex12 n)
  (let ((s (string-downcase (number->string n 16))))
    (string-append (make-string (- 12 (string-length s)) #\0) s)))

;; hex16 : Natural -> String     N as sixteen lower-case hex digits: a mark's text
(define (hex16 n)
  (let ((s (string-downcase (number->string n 16))))
    (string-append (make-string (- 16 (string-length s)) #\0) s)))

;; nid-text : Natural -> String     node N's id, a v7 UUID, lower case
(define (nid-text n) (string-append "0190b3a4-5c6d-7e8f-9a0b-" (hex12 n)))
(define (nid n) (parse-node-id (nid-text n)))

;; rid : Natural -> String     request ID K: a v4 UUID, lower case
(define (rid k) (string-append "5f0c1d2e-3a4b-4c5d-8e6f-" (hex12 k)))

(define (node-path n) (string-append "/v1/nodes/" (nid-text n)))
(define (link-path s type t) (string-append (node-path s) "/links/" type "/" (nid-text t)))

;; Two marks a test sets by hand, and one more, each 1 to 2^63 - 1.
(define m0 #x1111222233334444)
(define m1 #x5555666677778888)
(define m2 #x0123456789abcdef)

;; another-mark : Natural -> Natural     a mark that is not M
(define (another-mark m) (if (= m m2) m1 m2))

;;; The rig

;; A rig: CALL sends a request and answers what the client read; READS and
;; WRITES count each runner's jobs; STORE is the file.
(define-record-type rig (fields call reads writes store))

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
        (let*-values (((read reads) (counting (store-reader s)))
                      ((write writes) (counting (store-writer s))))
          (let* ((clock (step-clock 0 1))
                 (h (wrap-server (make-router (node-routes read write (lambda () now0) clock) not-found)
                                 (lambda (l) #f) 10000 clock)))
            (body (make-rig (case-lambda
                              ((method target headers text) (exchange h method target headers text))
                              ((method target headers) (exchange h method target headers)))
                            reads writes s)))))
      (lambda () (close-test-store! s)))))

;; jobs-of : Rig -> (List Natural Natural)     the read jobs and the write jobs so far
(define (jobs-of g) (list ((rig-reads g)) ((rig-writes g))))

;; file-mark : Rig -> Natural     the file's restore mark, read in a job of its own
(define (file-mark g) (run-read (rig-store g) restore-mark))

;; set-mark! : Rig Natural -> Void
;; The file's mark set to M in a write job, as `techo restore` sets a
;; restored file's (and so every cursor, and every mark held, is of
;; another history).
(define (set-mark! g m) (run-write (rig-store g) (lambda (tx) (set-restore-mark! tx m))))

;;; Seeding, through the store

(define (seed-node! g owner n kind)
  (run-write (rig-store g)
             (lambda (tx) (insert-node! tx (nid n) owner kind "seed" "seed body" "text/plain" "{}" #f '() 5000))))

(define (seed-under! g owner n kind p)
  (run-write (rig-store g)
             (lambda (tx) (insert-node! tx (nid n) owner kind "seed" "seed body" "text/plain" "{}" (nid p) '() 5000))))

;; seed-tagged! : Rig Bytevector Natural (Listof String) -> Void     a Note carrying TAGS
(define (seed-tagged! g owner n tags)
  (run-write (rig-store g)
             (lambda (tx) (insert-node! tx (nid n) owner "note" "seed" "seed body" "text/plain" "{}" #f tags 5000))))

(define (seed-state! g owner n kind state)
  (seed-node! g owner n kind)
  (run-write (rig-store g)
             (lambda (tx) (set-node-state! tx (nid n) owner 1 (symbol->string state)
                                           (if (eq? state 'archived) "archive" "trash") 6000))))

(define (seed-replaced! g owner n)
  (seed-node! g owner n "note")
  (run-write (rig-store g)
             (lambda (tx) (write-node! tx (nid n) owner 1 "seed 2" "seed body 2" "text/plain" "{}" 'keep "update" 5500))))

(define (seed-done! g owner n)
  (seed-node! g owner n "task")
  (run-write (rig-store g)
             (lambda (tx) (write-node! tx (nid n) owner 1 "seed" "seed body" "text/plain"
                                       "{\"status\":\"DONE\",\"closed\":6000}" 'keep "done" 6000))))

(define (seed-link! g owner s type t)
  (run-write (rig-store g)
             (lambda (tx) (insert-link! tx owner (nid s) type (nid t) 1 7000))))

;;; Requests

(define (key-h n) (bearer (secret-of n)))
(define json-type (cons "Content-Type" "application/json"))
(define none-match (cons "If-None-Match" "*"))
(define (match-h r) (cons "If-Match" (string-append "\"" (number->string r) "\"")))
(define (rid-h k) (cons "Techo-Request-Id" (rid k)))

;; mark-h : Natural -> Header     Techo-Mark: M's sixteen digits
(define (mark-h m) (cons "Techo-Mark" (hex16 m)))
(define (raw-mark-h text) (cons "Techo-Mark" text))

(define (content title body)
  (json->string (list (cons "kind" "note") (cons "title" title) (cons "body" body)
                      (cons "content_type" "text/plain"))))

;; send : Rig Symbol String (Listof Header) [(U String #f)] -> Answer
(define (send g method path headers . body)
  ((rig-call g) method path headers (if (null? body) #f (car body))))

;; Write = (Rig Natural (Listof Header) -> Answer)
;; One write route, its node, revision and body fixed, sent by account
;; WHO's key with the EXTRA headers.

(define (create-of n title)
  (lambda (g who extra)
    (send g 'PUT (node-path n) (append (list (key-h who) json-type none-match) extra) (content title "b"))))

(define (replace-of n rev title)
  (lambda (g who extra)
    (send g 'PUT (node-path n) (append (list (key-h who) json-type (match-h rev)) extra) (content title "b2"))))

(define (event-of event n rev)
  (lambda (g who extra)
    (if (eq? event 'purge)
        (send g 'DELETE (node-path n) (append (list (key-h who) (match-h rev)) extra))
        (send g 'POST (string-append (node-path n) "/" (symbol->string event))
              (append (list (key-h who) (match-h rev)) extra)))))

(define (move-of n rev p)
  (lambda (g who extra)
    (send g 'POST (string-append (node-path n) "/move") (append (list (key-h who) json-type (match-h rev)) extra)
          (json->string (list (cons "parent" (if p (nid-text p) 'null)))))))

(define (restore-of n r rev)
  (lambda (g who extra)
    (send g 'POST (string-append (node-path n) "/revisions/" (number->string r) "/restore")
          (append (list (key-h who) (match-h rev)) extra))))

(define (link-of event s type t)
  (lambda (g who extra)
    (send g (if (eq? event 'link) 'PUT 'DELETE) (link-path s type t) (cons (key-h who) extra))))

(define (move-children-of n rev p)
  (lambda (g who extra)
    (send g 'POST (string-append (node-path n) "/move-children")
          (append (list (key-h who) json-type (match-h rev)) extra)
          (json->string (list (cons "parent" (if p (nid-text p) 'null)))))))

(define (rename-of from to)
  (lambda (g who extra)
    (send g 'POST "/v1/tags/rename" (append (list (key-h who) json-type) extra)
          (json->string (list (cons "from" from) (cons "to" to))))))

(define (remove-of tag)
  (lambda (g who extra)
    (send g 'POST "/v1/tags/remove" (append (list (key-h who) json-type) extra)
          (json->string (list (cons "tag" tag))))))

;;; What answers look like

(define (member-of j name) (let ((m (and (list? j) (assoc name j)))) (if m (cdr m) 'absent)))

;; in-order : (A -> B) (Listof A) -> (Listof B)     F of each, left to right (Chez's map is not)
(define (in-order f xs)
  (if (null? xs) '() (let ((v (f (car xs)))) (cons v (in-order f (cdr xs))))))

;; code-of : Answer -> Any     a problem's code, or 'ok for any other answer
(define (code-of a)
  (let ((j (answer-json a)))
    (if (and (list? j) (pair? j) (pair? (car j)) (assoc "code" j)) (cdr (assoc "code" j)) 'ok)))

(define (mark-of a) (answer-header a "techo-mark"))
(define (echo-of a) (answer-header a "techo-request-id"))
(define (replayed-of a) (answer-header a "techo-replayed"))

;; whole : Answer -> (List Natural (Listof Header) Bytevector)
(define (whole a) (list (answer-status a) (answer-headers a) (answer-body a)))

;;; What the file holds

;; tables-of : Rig -> (List ...)
;; The tables a write may change, whole: nodes, revisions, changes (the
;; request IDs among them), links, node_tags; and each key's last_used,
;; which a write job sets first: a refusal that did not roll its job back
;; shows there and nowhere else (the review's S3).
(define (tables-of g)
  (run-read (rig-store g)
            (lambda (tx)
              (list (tx-query tx "SELECT * FROM nodes ORDER BY num")
                    (tx-query tx "SELECT * FROM revisions ORDER BY node, revision")
                    (tx-query tx "SELECT * FROM changes ORDER BY owner, seq")
                    (tx-query tx "SELECT * FROM links ORDER BY owner, source, type, target")
                    (tx-query tx "SELECT * FROM node_tags ORDER BY owner, tag, node")
                    (tx-query tx "SELECT id, last_used FROM api_keys ORDER BY id")))))

;; stamped : Rig Bytevector -> (Listof (List Natural String Natural))
;; OWNER's change rows that hold an ID: the node's n, op, and the ID's K.
(define (stamped g owner)
  (run-read (rig-store g)
            (lambda (tx)
              (map (lambda (r)
                     (list (bytevector-u8-ref (vector-ref r 0) 15) (vector-ref r 1)
                           (bytevector-u8-ref (vector-ref r 2) 15)))
                   (tx-query tx "SELECT node, op, request FROM changes WHERE owner = ? AND request IS NOT NULL ORDER BY seq"
                             owner)))))

;; node-row : Rig Natural -> (List Natural String)     node N's revision and its newest title
(define (node-row g n)
  (run-read (rig-store g)
            (lambda (tx)
              (let ((r (tx-query-row tx "SELECT n.revision, (SELECT title FROM revisions r WHERE r.node = n.id ORDER BY r.revision DESC LIMIT 1) FROM nodes n WHERE n.id = ?"
                                     (nid n))))
                (list (vector-ref r 0) (vector-ref r 1))))))

(test-begin "mark-routes")

;;; The sixteen
;;;
;;; Case = (List Symbol (Rig -> Void) Write Natural Boolean Boolean)
;;; its name, its seeding, its write, the status it applies with, whether
;;; it reads a body (so its key is checked in a read job first: two jobs),
;;; and whether it takes Techo-Request-Id (the thirteen).

(define sixteen
  (list (list 'create (lambda (g) #f) (create-of 1 "made") 201 #t #t)
        (list 'replace (lambda (g) (seed-node! g acct-a 1 "note")) (replace-of 1 1 "again") 200 #t #t)
        (list 'purge (lambda (g) (seed-state! g acct-a 1 "note" 'trashed)) (event-of 'purge 1 2) 204 #f #t)
        (list 'archive (lambda (g) (seed-node! g acct-a 1 "note")) (event-of 'archive 1 1) 200 #f #t)
        (list 'unarchive (lambda (g) (seed-state! g acct-a 1 "note" 'archived)) (event-of 'unarchive 1 2) 200 #f #t)
        (list 'trash (lambda (g) (seed-node! g acct-a 1 "note")) (event-of 'trash 1 1) 200 #f #t)
        (list 'untrash (lambda (g) (seed-state! g acct-a 1 "note" 'trashed)) (event-of 'untrash 1 2) 200 #f #t)
        (list 'done (lambda (g) (seed-node! g acct-a 1 "task")) (event-of 'done 1 1) 200 #f #t)
        (list 'wontdo (lambda (g) (seed-node! g acct-a 1 "task")) (event-of 'wontdo 1 1) 200 #f #t)
        (list 'reopen (lambda (g) (seed-done! g acct-a 1)) (event-of 'reopen 1 2) 200 #f #t)
        (list 'move (lambda (g) (seed-node! g acct-a 2 "project") (seed-node! g acct-a 1 "note")) (move-of 1 1 2) 200 #t #t)
        (list 'restore (lambda (g) (seed-replaced! g acct-a 1)) (restore-of 1 1 2) 200 #f #t)
        (list 'link (lambda (g) (seed-node! g acct-a 1 "note") (seed-node! g acct-a 2 "note")) (link-of 'link 1 "related" 2) 201 #f #t)
        (list 'unlink (lambda (g) (seed-node! g acct-a 1 "note") (seed-node! g acct-a 2 "note")
                              (seed-link! g acct-a 1 "related" 2))
              (link-of 'unlink 1 "related" 2) 204 #f #t)
        (list 'move-children (lambda (g) (seed-node! g acct-a 2 "project") (seed-node! g acct-a 3 "project")
                                     (seed-under! g acct-a 4 "note" 3))
              (move-children-of 3 1 2) 200 #t #f)
        (list 'tags-rename (lambda (g) (seed-tagged! g acct-a 1 '("old"))) (rename-of "old" "new") 200 #t #f)
        (list 'tags-remove (lambda (g) (seed-tagged! g acct-a 1 '("old"))) (remove-of "old") 200 #t #f)))

(test-equal "the sixteen: sixteen routes, seventeen cases (PUT's create and replace)"
  17 (length sixteen))

;; case-jobs : Case -> (List Natural Natural)     the jobs a write of CASE makes once past the checks
(define (case-jobs c) (if (list-ref c 4) '(1 1) '(0 1)))

;; variant : Case Symbol -> (List ...)
;; CASE's write sent once in a fresh rig, with the mark VARIANT names:
;; absent (none), same (the file's), other (another), bad (upper case),
;; twice (the file's, two fields). Its status, its code ('ok for an answer
;; that is no problem), its Techo-Mark against the file's ('file when it
;; is the file's text, else what it is), whether the tables changed, and
;; the jobs it made.
(define (variant c which)
  (with-rig (string-append "sixteen-" (symbol->string (car c)) "-" (symbol->string which) ".db")
    (lambda (g)
      ((cadr c) g)
      ;; A file's first mark is random, and one with no letter is its own
      ;; upper case: the bad variant pins a mark that has letters.
      (when (eq? which 'bad) (set-mark! g #x0abcdef012345678))
      (let* ((m (file-mark g))
             (extra (case which
                      ((absent) '())
                      ((same) (list (mark-h m)))
                      ((other) (list (mark-h (another-mark m))))
                      ((bad) (list (raw-mark-h (string-upcase (hex16 m)))))
                      ((twice) (list (mark-h m) (mark-h m)))))
             (before (tables-of g))
             (j (jobs-of g))
             (a ((caddr c) g 1 extra))
             (j2 (jobs-of g))
             (after (tables-of g)))
        (list (answer-status a) (code-of a)
              (let ((shown (mark-of a))) (if (equal? shown (hex16 m)) 'file shown))
              (not (equal? before after))
              (map - j2 j))))))

(for-each
 (lambda (c)
   (let ((name (symbol->string (car c))) (applied (cadddr c)) (jobs (case-jobs c)))
     (test-equal (string-append "the sixteen: " name ": no mark applies, the answer showing the file's mark; the file's own applies the same")
       (list (list applied 'ok 'file #t jobs) (list applied 'ok 'file #t jobs))
       (attempt (lambda () (list (variant c 'absent) (variant c 'same)))))
     (test-equal (string-append "the sixteen: " name ": another mark is 412 restored, showing the file's mark, nothing written, in the write's own job")
       (list 412 "restored" 'file #f jobs)
       (attempt (lambda () (variant c 'other))))
     (test-equal (string-append "the sixteen: " name ": a mark in upper case, or sent twice, is 400 invalid_request before any job: no mark shown, nothing written")
       (list (list 400 "invalid_request" #f #f '(0 0)) (list 400 "invalid_request" #f #f '(0 0)))
       (attempt (lambda () (list (variant c 'bad) (variant c 'twice)))))))
 sixteen)

;; twin : Case (Listof Header) -> (List Natural (Listof Header) Bytevector)
;; CASE's write in a fresh rig whose mark is set to m0 first, sent with
;; EXTRA, answered whole.
(define (twin c extra-of tag)
  (with-rig (string-append "twin-" (symbol->string (car c)) "-" tag ".db")
    (lambda (g)
      (set-mark! g m0)
      ((cadr c) g)
      (whole ((caddr c) g 1 (extra-of g))))))

(for-each
 (lambda (c)
   (test-equal (string-append "the sixteen: " (symbol->string (car c)) ": no mark and the file's own answer alike, byte for byte, headers and body, in twin files")
     #t
     (attempt (lambda () (equal? (twin c (lambda (g) '()) "absent")
                                 (twin c (lambda (g) (list (mark-h m0))) "same"))))))
 sixteen)

;; The thirteen that take an ID: another mark with an ID keeps no ID; the
;; same ID with the file's mark then applies, its first time, and stamps.
(for-each
 (lambda (c)
   (when (list-ref c 5)
     (test-equal (string-append "the sixteen: " (symbol->string (car c)) ": another mark with an ID is 412 restored with the echo, keeps no ID; the same ID with the file's mark then applies, no Techo-Replayed, and is kept")
       (list (list 412 "restored" (rid 7) #f '()) (list (cadddr c) (rid 7) #f '((1 7))))
       (attempt
        (lambda ()
          (with-rig (string-append "sixteen-id-" (symbol->string (car c)) ".db")
            (lambda (g)
              ((cadr c) g)
              (let* ((m (file-mark g))
                     (refused ((caddr c) g 1 (list (rid-h 7) (mark-h (another-mark m)))))
                     (kept (stamped g acct-a))
                     (applied ((caddr c) g 1 (list (rid-h 7) (mark-h m)))))
                (list (list (answer-status refused) (code-of refused) (echo-of refused) (replayed-of refused) kept)
                      (list (answer-status applied) (echo-of applied) (replayed-of applied)
                            (map (lambda (r) (list (car r) (caddr r))) (stamped g acct-a))))))))))))
 sixteen)

(test-equal "the sixteen: a bad mark is judged after the path and the preconditions: no If-Match with a bad mark is the 428; a bad path the 400"
  '((428 "precondition_required" #f) (400 "invalid_request" #f))
  (attempt
   (lambda ()
     (with-rig "order-428.db"
       (lambda (g)
         (seed-node! g acct-a 1 "note")
         (let ((a (send g 'POST (string-append (node-path 1) "/archive") (list (key-h 1) (raw-mark-h "nope"))))
               (b (send g 'POST "/v1/nodes/nope/archive" (list (key-h 1) (match-h 1) (raw-mark-h "nope")))))
           (list (list (answer-status a) (code-of a) (mark-of a)) (list (answer-status b) (code-of b) (mark-of b)))))))))

(test-equal "the sixteen: a bad mark with a good request ID is the 400 with the echo (the route made it), and no mark"
  '(400 "invalid_request" "5f0c1d2e-3a4b-4c5d-8e6f-000000000005" #f (0 0))
  (attempt
   (lambda ()
     (with-rig "bad-mark-echo.db"
       (lambda (g)
         (seed-node! g acct-a 1 "note")
         (let* ((j (jobs-of g))
                (a ((event-of 'archive 1 1) g 1 (list (rid-h 5) (raw-mark-h "0000000000000000"))))
                (j2 (jobs-of g)))
           (list (answer-status a) (code-of a) (echo-of a) (mark-of a) (map - j2 j))))))))

(test-equal "the sixteen: refused shapes on a write, each 400 with no job: 15 and 17 digits, a g, 16 zeros, 2^63, two values in one field, empty"
  (make-list 7 '(400 "invalid_request" (0 0)))
  (attempt
   (lambda ()
     (with-rig "bad-shapes.db"
       (lambda (g)
         (seed-node! g acct-a 1 "note")
         (in-order (lambda (text)
                     (let* ((j (jobs-of g))
                            (a ((event-of 'archive 1 1) g 1 (list (raw-mark-h text))))
                            (j2 (jobs-of g)))
                       (list (answer-status a) (code-of a) (map - j2 j))))
                   (list "000000000000001" "00000000000000001" "000000000000000g" "0000000000000000"
                         "8000000000000000" "0000000000000001, 0000000000000001" "")))))))

(test-equal "the sixteen: the stack trims a field before any handler: the file's mark with spaces and a tab around it applies (the parser's own refusal of white space is test-feed's)"
  '(200 ok)
  (attempt
   (lambda ()
     (with-rig "trimmed.db"
       (lambda (g)
         (seed-node! g acct-a 1 "note")
         (let ((a ((event-of 'archive 1 1) g 1 (list (raw-mark-h (string-append "  " (hex16 (file-mark g)) "\t"))))))
           (list (answer-status a) (code-of a))))))))

;;; Shown: the file's mark on every answer made inside a job

;; Shown = (List String (Rig -> Void) (Rig -> Answer) Natural Any (List Natural Natural))
;; a name, its seeding, its request, its status, its code ('ok for no
;; problem), and its jobs.

(define (get g path) (send g 'GET path (list (key-h 1))))

(define shown
  (list
   (list "GET a node: 200" (lambda (g) (seed-node! g acct-a 1 "note")) (lambda (g) (get g (node-path 1))) 200 'ok '(1 0))
   (list "GET a node: 404" (lambda (g) #f) (lambda (g) (get g (node-path 1))) 404 "not_found" '(1 0))
   (list "the list: 200" (lambda (g) (seed-node! g acct-a 1 "note")) (lambda (g) (get g "/v1/nodes")) 200 'ok '(1 0))
   (list "the list: a parent that is no node, 404" (lambda (g) #f)
         (lambda (g) (get g (string-append "/v1/nodes?parent=" (nid-text 9)))) 404 "not_found" '(1 0))
   (list "search: 200" (lambda (g) (seed-node! g acct-a 1 "note")) (lambda (g) (get g "/v1/search?q=seed")) 200 'ok '(1 0))
   (list "search: a parent that is no node, 404" (lambda (g) #f)
         (lambda (g) (get g (string-append "/v1/search?q=seed&parent=" (nid-text 9)))) 404 "not_found" '(1 0))
   (list "the revisions: 200" (lambda (g) (seed-node! g acct-a 1 "note"))
         (lambda (g) (get g (string-append (node-path 1) "/revisions"))) 200 'ok '(1 0))
   (list "the revisions: 404" (lambda (g) #f)
         (lambda (g) (get g (string-append (node-path 1) "/revisions"))) 404 "not_found" '(1 0))
   (list "a revision: 200" (lambda (g) (seed-node! g acct-a 1 "note"))
         (lambda (g) (get g (string-append (node-path 1) "/revisions/1"))) 200 'ok '(1 0))
   (list "a revision: 404" (lambda (g) (seed-node! g acct-a 1 "note"))
         (lambda (g) (get g (string-append (node-path 1) "/revisions/5"))) 404 "not_found" '(1 0))
   (list "the links: 200" (lambda (g) (seed-node! g acct-a 1 "note"))
         (lambda (g) (get g (string-append (node-path 1) "/links"))) 200 'ok '(1 0))
   (list "the links: 404" (lambda (g) #f)
         (lambda (g) (get g (string-append (node-path 1) "/links"))) 404 "not_found" '(1 0))
   (list "the tags: 200" (lambda (g) (seed-tagged! g acct-a 1 '("t"))) (lambda (g) (get g "/v1/tags")) 200 'ok '(1 0))
   (list "the feed: 200" (lambda (g) (seed-node! g acct-a 1 "note")) (lambda (g) (get g "/v1/changes")) 200 'ok '(1 0))
   (list "the feed: a cursor of another mark, 410" (lambda (g) #f)
         (lambda (g) (get g (string-append "/v1/changes?after=" (make-string 48 #\0) (hex16 (another-mark (file-mark g))))))
         410 "cursor_expired" '(1 0))
   (list "the feed: a slice 8 cursor, 410" (lambda (g) #f)
         (lambda (g) (get g (string-append "/v1/changes?after=" (make-string 48 #\0)))) 410 "cursor_expired" '(1 0))
   (list "latest: 200" (lambda (g) #f) (lambda (g) (get g "/v1/changes/latest")) 200 'ok '(1 0))
   (list "the lookup: 200" (lambda (g) (seed-node! g acct-a 1 "note") ((event-of 'archive 1 1) g 1 (list (rid-h 4))))
         (lambda (g) (get g (string-append "/v1/requests/" (rid 4)))) 200 'ok '(1 0))
   (list "the lookup: 404" (lambda (g) #f)
         (lambda (g) (get g (string-append "/v1/requests/" (rid 4)))) 404 "unknown_request" '(1 0))
   (list "a replace: 404" (lambda (g) #f) (lambda (g) ((replace-of 1 1 "x") g 1 '())) 404 "not_found" '(1 1))
   (list "a replace: 412" (lambda (g) (seed-node! g acct-a 1 "note"))
         (lambda (g) ((replace-of 1 7 "x") g 1 '())) 412 "precondition_failed" '(1 1))
   (list "a create on a used id: 412" (lambda (g) (seed-node! g acct-a 1 "note"))
         (lambda (g) ((create-of 1 "x") g 1 '())) 412 "precondition_failed" '(1 1))
   (list "a replace of another kind: 409 kind_fixed" (lambda (g) (seed-node! g acct-a 1 "task"))
         (lambda (g) ((replace-of 1 1 "x") g 1 '())) 409 "kind_fixed" '(1 1))
   (list "archive a trashed node: 409 wrong_state" (lambda (g) (seed-state! g acct-a 1 "note" 'trashed))
         (lambda (g) ((event-of 'archive 1 2) g 1 '())) 409 "wrong_state" '(0 1))
   (list "done on a Note: 409 not_a_task" (lambda (g) (seed-node! g acct-a 1 "note"))
         (lambda (g) ((event-of 'done 1 1) g 1 '())) 409 "not_a_task" '(0 1))
   (list "purge a node with children: 409 has_children"
         (lambda (g) (seed-state! g acct-a 1 "project" 'trashed) (seed-under! g acct-a 2 "note" 1))
         (lambda (g) ((event-of 'purge 1 2) g 1 '())) 409 "has_children" '(0 1))
   (list "a move under its own child: 409 would_loop"
         (lambda (g) (seed-node! g acct-a 1 "project") (seed-under! g acct-a 2 "project" 1))
         (lambda (g) ((move-of 1 1 2) g 1 '())) 409 "would_loop" '(1 1))
   (list "a restore of no such revision: 404" (lambda (g) (seed-node! g acct-a 1 "note"))
         (lambda (g) ((restore-of 1 5 1) g 1 '())) 404 "not_found" '(0 1))
   (list "a link to no node: 404" (lambda (g) (seed-node! g acct-a 1 "note"))
         (lambda (g) ((link-of 'link 1 "related" 2) g 1 '())) 404 "not_found" '(0 1))
   (list "move-children of no node: 404" (lambda (g) #f)
         (lambda (g) ((move-children-of 3 1 #f) g 1 '())) 404 "not_found" '(1 1))
   (list "an ID on another change: 409 request_id_reused"
         (lambda (g) (seed-node! g acct-a 1 "note") ((event-of 'archive 1 1) g 1 (list (rid-h 4))))
         (lambda (g) ((event-of 'trash 1 2) g 1 (list (rid-h 4)))) 409 "request_id_reused" '(0 1))
   (list "another mark: 412 restored" (lambda (g) (seed-node! g acct-a 1 "note"))
         (lambda (g) ((event-of 'archive 1 1) g 1 (list (mark-h (another-mark (file-mark g)))))) 412 "restored" '(0 1))))

(for-each
 (lambda (s)
   (test-equal (string-append "shown: " (car s) ", in a job: the file's mark, the jobs no more than the route's")
     (list (list-ref s 3) (list-ref s 4) 'file (list-ref s 5))
     (attempt
      (lambda ()
        (with-rig "shown.db"
          (lambda (g)
            ((cadr s) g)
            (let* ((m (file-mark g))
                   (j (jobs-of g))
                   (a ((caddr s) g))
                   (j2 (jobs-of g)))
              (list (answer-status a) (code-of a)
                    (let ((shown (mark-of a))) (if (equal? shown (hex16 m)) 'file shown))
                    (map - j2 j)))))))))
 shown)

(test-equal "shown: the cursors the feed and latest answer end in the mark the answer shows"
  '(#t #t)
  (attempt
   (lambda ()
     (with-rig "shown-cursors.db"
       (lambda (g)
         (seed-node! g acct-a 1 "note")
         (let ((f (get g "/v1/changes")) (l (get g "/v1/changes/latest")))
           (map (lambda (a) (let ((c (member-of (answer-json a) "cursor")))
                              (and (string? c) (string=? (substring c 48 64) (mark-of a)))))
                (list f l))))))))

;; Not shown: answers made before any job, and those the stack makes.

(define (no-mark-case name thunk-of)
  (test-equal (string-append "not shown: " name)
    #f
    (attempt
     (lambda ()
       (with-rig "not-shown.db"
         (lambda (g)
           (seed-node! g acct-a 1 "note")
           (let ((a ((thunk-of g))))
             (if (< (answer-status a) 400) (list 'not-refused (answer-status a)) (mark-of a)))))))))

(no-mark-case "a 401 with no key, before any job" (lambda (g) (lambda () (send g 'GET (node-path 1) '()))))
(no-mark-case "a 401 for a key no row holds, in the job (D5's check refuses before the work reads the mark)"
              (lambda (g) (lambda () (send g 'GET (node-path 1) (list (key-h 9))))))
(no-mark-case "a write's 401 in its job" (lambda (g) (lambda () ((event-of 'archive 1 1) g 9 '()))))
(no-mark-case "a PUT's 401 in its key's read job" (lambda (g) (lambda () ((replace-of 1 1 "x") g 9 '()))))
(no-mark-case "a 400 for a bad id" (lambda (g) (lambda () (send g 'GET "/v1/nodes/nope" (list (key-h 1))))))
(no-mark-case "a 400 for a bad limit" (lambda (g) (lambda () (send g 'GET "/v1/nodes?limit=0" (list (key-h 1))))))
(no-mark-case "the lookup's 400" (lambda (g) (lambda () (send g 'GET "/v1/requests/nope" (list (key-h 1))))))
(no-mark-case "a 428" (lambda (g) (lambda () (send g 'POST (string-append (node-path 1) "/archive") (list (key-h 1))))))
(no-mark-case "a 415" (lambda (g) (lambda () (send g 'PUT (node-path 1) (list (key-h 1) (match-h 1)) (content "t" "b")))))
(no-mark-case "a 413, a move's body past its cap"
              (lambda (g) (lambda () (send g 'POST (string-append (node-path 1) "/move") (list (key-h 1) json-type (match-h 1))
                                           (string-append "{\"parent\":null,\"x\":\"" (make-string 20000 #\a) "\"}")))))
(no-mark-case "a PUT's 400 for its body" (lambda (g) (lambda () (send g 'PUT (node-path 1) (list (key-h 1) json-type (match-h 1)) "{}"))))
(no-mark-case "the router's 404" (lambda (g) (lambda () (send g 'GET "/v1/nope" (list (key-h 1))))))
(no-mark-case "the router's 405" (lambda (g) (lambda () (send g 'PATCH (node-path 1) (list (key-h 1))))))

;; The tags' fold (slice 12) reads nothing from the database, so its
;; answers are true in any history: its 200 and each refusal carry no
;; mark, with the file's mark sent, another, or none.
(test-equal "not shown: POST /v1/tags/normalise: its 200, with no mark sent, the file's, another; its 401s, 415, 413 and 400s"
  '((200 #f) (200 #f) (200 #f) (401 #f) (401 #f) (415 #f) (413 #f) (400 #f) (400 #f))
  (attempt
   (lambda ()
     (with-rig "not-shown-normalise.db"
       (lambda (g)
         (let ((m (file-mark g))
               (fold (lambda (headers text) (send g 'POST "/v1/tags/normalise" headers text)))
               (good "{\"tags\":[\"Work\"]}"))
           (in-order (lambda (thunk) (let ((a (thunk))) (list (answer-status a) (mark-of a))))
                     (list (lambda () (fold (list (key-h 1) json-type) good))
                           (lambda () (fold (list (key-h 1) json-type (mark-h m)) good))
                           (lambda () (fold (list (key-h 1) json-type (mark-h (another-mark m))) good))
                           (lambda () (fold (list json-type) good))
                           (lambda () (fold (list (key-h 9) json-type) good))
                           (lambda () (fold (list (key-h 1)) good))
                           (lambda () (fold (list (key-h 1) json-type)
                                            (string-append "{\"tags\":[\"" (make-string 20000 #\a) "\"]}")))
                           (lambda () (fold (list (key-h 1) json-type) "{nope"))
                           (lambda () (fold (list (key-h 1) json-type) "{\"tags\":[1]}"))))))))))

;; with-fault-rig : String (Rig-call (Any -> Void) -> A) -> A
;; with-rig's file and router, each runner raising the condition FAULT!
;; last set (none: it runs the job), as the database or a deadline would.
(define (with-fault-rig name body)
  (let ((s (open-test-store dir name))
        (fault (vector #f)))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (run-write s seed!)
        (run-write s (lambda (tx) (insert-node! tx (nid 1) acct-a "note" "seed" "b" "text/plain" "{}" #f '() 5000)))
        (let* ((faulty (lambda (run) (lambda (job) (let ((f (vector-ref fault 0))) (if f (raise f) (run job))))))
               (clock (step-clock 0 1))
               (h (wrap-server (make-router (node-routes (faulty (store-reader s)) (faulty (store-writer s))
                                                         (lambda () now0) clock)
                                            not-found)
                               (lambda (l) #f) 10000 clock)))
          (body (lambda (method target headers) (exchange h method target headers))
                (lambda (c) (vector-set! fault 0 c)))))
      (lambda () (close-test-store! s)))))

(define (condition-of rtd . fields)
  (apply (record-constructor (make-record-constructor-descriptor rtd #f #f)) fields))

(test-equal "not shown: a read's and a write's 500, 503 and 504, made by the stack, carry no mark; the read once the fault is gone does"
  '(((500 #f) (503 #f) (504 #f)) ((500 #f) (503 #f) (504 #f)) (200 #t))
  (attempt
   (lambda ()
     (with-fault-rig "faults.db"
       (lambda (call fault!)
         (let* ((read (lambda () (call 'GET (node-path 1) (list (key-h 1)))))
                (write (lambda () (call 'POST (string-append (node-path 1) "/archive") (list (key-h 1) (match-h 1)))))
                (three (lambda (ask)
                         (fault! (condition (make-error) (make-message-condition "a stand-in for a failed job")))
                         (let-values (((a out) (capture-output ask)))
                           (fault! (condition-of (record-type-descriptor &db-unavailable) 'busy #f #f))
                           (let ((b (ask)))
                             (fault! (condition-of (record-type-descriptor &deadline-passed)))
                             (let ((c (ask)))
                               (fault! #f)
                               (map (lambda (x) (list (answer-status x) (mark-of x))) (list a b c))))))))
           (let* ((r (three read)) (w (three write)) (ok (read)))
             (list r w (list (answer-status ok) (string? (mark-of ok)))))))))))

(test-equal "not shown: through make-app, /health and a key route carry no mark; a node's GET does"
  '((200 #f) (200 #f) (200 #t))
  (attempt
   (lambda ()
     (let ((s (open-test-store dir "app.db")))
       (dynamic-wind
         (lambda () #f)
         (lambda ()
           (run-write s seed!)
           (run-write s (lambda (tx) (insert-node! tx (nid 1) acct-a "note" "seed" "b" "text/plain" "{}" #f '() 5000)))
           (let ((app (make-app (store-reader s) (store-writer s) (lambda () now0) (byte-sequence) (step-clock 0 1))))
             (in-order (lambda (req)
                         (let ((a (exchange app 'GET (car req) (cdr req))))
                           (list (answer-status a) (and (mark-of a) #t))))
                       (list (cons "/health" '()) (cons "/v1/keys" (list (key-h 1)))
                             (cons (node-path 1) (list (key-h 1)))))))
         (lambda () (close-test-store! s)))))))

;;; Before the node: the mark is judged before the work, so another mark
;;; wins over each refusal the node would make. With the file's own mark
;;; each is the node's refusal, as with none.

;; Precedes = (List String (Rig -> Void) (Rig (Listof Header) -> Answer) (List Natural String))
(define precedes
  (list (list "a stale If-Match" (lambda (g) (seed-node! g acct-a 1 "note"))
              (lambda (g extra) ((replace-of 1 7 "x") g 1 extra)) '(412 "precondition_failed"))
        (list "a create on a used id" (lambda (g) (seed-node! g acct-a 1 "note"))
              (lambda (g extra) ((create-of 1 "x") g 1 extra)) '(412 "precondition_failed"))
        (list "no such node" (lambda (g) #f)
              (lambda (g extra) ((event-of 'archive 1 1) g 1 extra)) '(404 "not_found"))
        (list "a wrong state" (lambda (g) (seed-state! g acct-a 1 "note" 'trashed))
              (lambda (g extra) ((event-of 'archive 1 2) g 1 extra)) '(409 "wrong_state"))
        (list "a link to no node" (lambda (g) (seed-node! g acct-a 1 "note"))
              (lambda (g extra) ((link-of 'link 1 "related" 2) g 1 extra)) '(404 "not_found"))
        (list "move-children of no node" (lambda (g) #f)
              (lambda (g extra) ((move-children-of 3 1 #f) g 1 extra)) '(404 "not_found"))))

(for-each
 (lambda (p)
   (test-equal (string-append "before the node: " (car p) " with another mark is 412 restored; with the file's own, the node's refusal")
     (list (list 412 "restored") (cadddr p))
     (attempt
      (lambda ()
        (with-rig "precedes.db"
          (lambda (g)
            ((cadr p) g)
            (let* ((m (file-mark g))
                   (other ((caddr p) g (list (mark-h (another-mark m)))))
                   (own ((caddr p) g (list (mark-h m)))))
              (list (list (answer-status other) (code-of other))
                    (list (answer-status own) (code-of own))))))))))
 precedes)

;;; The change: the mark read in the job, never kept between jobs

(test-equal "the change: after the file's mark changes, a read shows the new one; a write with the old is 412 restored, nothing written, showing the new; with the new it applies; with none it applies too (the limit: a client that sends no mark is not covered)"
  (list (hex16 m0) (hex16 m1)
        (list 412 "restored" (hex16 m1) '(1 "seed"))
        (list 200 (hex16 m1) '(2 "with the new"))
        (list 200 (hex16 m1) '(3 "with none")))
  (attempt
   (lambda ()
     (with-rig "change.db"
       (lambda (g)
         (set-mark! g m0)
         (seed-node! g acct-a 1 "note")
         (let* ((before (mark-of (get g (node-path 1))))
                (changed (begin (set-mark! g m1) (mark-of (get g (node-path 1)))))
                (old ((replace-of 1 1 "with the old") g 1 (list (mark-h m0))))
                (old-row (node-row g 1))
                (new ((replace-of 1 1 "with the new") g 1 (list (mark-h m1))))
                (new-row (node-row g 1))
                (none ((replace-of 1 2 "with none") g 1 '()))
                (none-row (node-row g 1)))
           (list before changed
                 (list (answer-status old) (code-of old) (mark-of old) old-row)
                 (list (answer-status new) (mark-of new) new-row)
                 (list (answer-status none) (mark-of none) none-row))))))))

(test-equal "the change: a restore that left a node as it was (same revision, new mark): the held write with the old mark is refused; read again, the same revision under the new mark, it is sent with that and applies"
  (list (list 412 "restored") (list 1 (hex16 m1)) (list 200 2))
  (attempt
   (lambda ()
     (with-rig "change-same-node.db"
       (lambda (g)
         (set-mark! g m0)
         (seed-node! g acct-a 1 "note")
         (let* ((held (get g (node-path 1)))
                (held-mark (mark-of held)))
           (set-mark! g m1)
           (let* ((refused ((replace-of 1 1 "mine") g 1 (list (raw-mark-h held-mark))))
                  (again (get g (node-path 1)))
                  (sent ((replace-of 1 (member-of (answer-json again) "revision") "mine") g 1
                         (list (raw-mark-h (mark-of again))))))
             (list (list (answer-status refused) (code-of refused))
                   (list (member-of (answer-json again) "revision") (mark-of again))
                   (list (answer-status sent) (member-of (answer-json sent) "revision"))))))))))

(test-equal "the change: the bulk routes too: move-children and a tag's rename with the old mark are 412 restored and move nothing; with the new they apply"
  '((412 "restored" 412 "restored" (4 3) ("old")) (200 200 (4 2) ("new")))
  (attempt
   (lambda ()
     (with-rig "change-bulk.db"
       (lambda (g)
         (set-mark! g m0)
         (seed-node! g acct-a 2 "project")
         (seed-node! g acct-a 3 "project")
         (seed-under! g acct-a 4 "note" 3)
         (seed-tagged! g acct-a 5 '("old"))
         (set-mark! g m1)
         (let* ((parent-of (lambda (n) (run-read (rig-store g)
                                                 (lambda (tx) (let ((r (tx-query-row tx "SELECT parent FROM nodes WHERE id = ?" (nid n))))
                                                                (bytevector-u8-ref (vector-ref r 0) 15))))))
                (tags-of (lambda () (map (lambda (r) (vector-ref r 0))
                                         (run-read (rig-store g) (lambda (tx) (tx-query tx "SELECT tag FROM node_tags"))))))
                (mc ((move-children-of 3 1 2) g 1 (list (mark-h m0))))
                (rn ((rename-of "old" "new") g 1 (list (mark-h m0))))
                (first (list (answer-status mc) (code-of mc) (answer-status rn) (code-of rn) (list 4 (parent-of 4)) (tags-of)))
                (mc2 ((move-children-of 3 1 2) g 1 (list (mark-h m1))))
                (rn2 ((rename-of "old" "new") g 1 (list (mark-h m1)))))
           (list first (list (answer-status mc2) (answer-status rn2) (list 4 (parent-of 4)) (tags-of)))))))))

;;; Request IDs: the ID first, then the mark

(test-equal "request IDs: refused restored with an ID keeps no ID, and carries the echo and the file's mark; the same ID with the file's mark applies, not a replay"
  (list (list 412 "restored" (rid 1) (hex16 m1) '()) (list 200 (rid 1) #f (hex16 m1) '((1 "archive" 1))))
  (attempt
   (lambda ()
     (with-rig "rid-restored.db"
       (lambda (g)
         (set-mark! g m1)
         (seed-node! g acct-a 1 "note")
         (let* ((a ((event-of 'archive 1 1) g 1 (list (rid-h 1) (mark-h m0))))
                (kept (stamped g acct-a))
                (b ((event-of 'archive 1 1) g 1 (list (rid-h 1) (mark-h m1)))))
           (list (list (answer-status a) (code-of a) (echo-of a) (mark-of a) kept)
                 (list (answer-status b) (echo-of b) (replayed-of b) (mark-of b) (stamped g acct-a)))))))))

(test-equal "request IDs: a write that landed, sent again after the mark changed with its old mark, is the replay: Techo-Replayed, the echo, the file's new mark; nothing written"
  (list 200 "true" (rid 1) (hex16 m1) #t)
  (attempt
   (lambda ()
     (with-rig "rid-replay.db"
       (lambda (g)
         (set-mark! g m0)
         (seed-node! g acct-a 1 "note")
         ((replace-of 1 1 "mine") g 1 (list (rid-h 1) (mark-h m0)))
         (set-mark! g m1)
         (let* ((before (tables-of g))
                (a ((replace-of 1 1 "mine") g 1 (list (rid-h 1) (mark-h m0)))))
           (list (answer-status a) (replayed-of a) (echo-of a) (mark-of a) (equal? before (tables-of g)))))))))

(test-equal "request IDs: a replay with a malformed mark is still the 400 before any job (the shape is judged before the ID is looked up)"
  '(400 "invalid_request" (0 0))
  (attempt
   (lambda ()
     (with-rig "rid-replay-bad.db"
       (lambda (g)
         (seed-node! g acct-a 1 "note")
         ((event-of 'archive 1 1) g 1 (list (rid-h 1)))
         (let* ((j (jobs-of g))
                (a ((event-of 'archive 1 1) g 1 (list (rid-h 1) (raw-mark-h "x"))))
                (j2 (jobs-of g)))
           (list (answer-status a) (code-of a) (map - j2 j))))))))

(test-equal "request IDs: an ID on another change, sent with another mark, is 409 request_id_reused, with the echo and the file's mark"
  (list 409 "request_id_reused" (rid 1) (hex16 m1))
  (attempt
   (lambda ()
     (with-rig "rid-reused.db"
       (lambda (g)
         (set-mark! g m1)
         (seed-node! g acct-a 1 "note")
         ((event-of 'archive 1 1) g 1 (list (rid-h 1)))
         (let ((a ((event-of 'trash 1 2) g 1 (list (rid-h 1) (mark-h m0)))))
           (list (answer-status a) (code-of a) (echo-of a) (mark-of a))))))))

(test-equal "request IDs: the lookup of a request refused restored is 404 unknown_request, showing the file's mark"
  (list 404 "unknown_request" (hex16 m1))
  (attempt
   (lambda ()
     (with-rig "rid-lookup.db"
       (lambda (g)
         (set-mark! g m1)
         (seed-node! g acct-a 1 "note")
         ((event-of 'archive 1 1) g 1 (list (rid-h 1) (mark-h m0)))
         (let ((a (get g (string-append "/v1/requests/" (rid 1)))))
           (list (answer-status a) (code-of a) (mark-of a))))))))

;;; The hole, on the real routes
;;;
;;; Two files stand for one database before and after a restore: no route
;;; suite can put a backup back (task 3's rig does, with techo restore's
;;; own steps). File P, mark m0, is the history the client read: A made,
;;; then replaced to revision 2, the client's read of it under m0. File Q,
;;; mark m1, is the restored file: A as the backup held it, revision 1,
;;; then another device's replace, revision 2 again with other text. The
;;; client's held write, If-Match "2", is sent to Q. Not shown here: that a
;;; real restore gives the file a new mark, that the server is restarted,
;;; that a request in flight meets the swap.

;; held-read : -> (List String (U String #f))
;; File P: A made, replaced to revision 2 ("my base"), and read: the
;; ETag and the Techo-Mark the client holds.
(define (held-read)
  (with-rig "hole-before.db"
    (lambda (g)
      (set-mark! g m0)
      ((create-of 1 "base") g 1 '())
      ((replace-of 1 1 "my base") g 1 '())
      (let ((a (get g (node-path 1))))
        (list (answer-header a "etag") (mark-of a))))))

;; with-restored : String (Rig -> A) -> A
;; File Q: its mark m1, A as the backup held it (made, revision 1), then
;; another device's replace, revision 2 ("theirs"); then BODY.
(define (with-restored name body)
  (with-rig name
    (lambda (g)
      (set-mark! g m1)
      ((create-of 1 "base") g 1 '())
      ((replace-of 1 1 "theirs") g 1 '())
      (body g))))

(test-equal "the hole, reproduced: the held write, If-Match \"2\" of the old history, sent to the restored file with no mark, is a plain 200 over the other device's revision 2: its text is replaced, unseen (the limit: today's build, and a client that sends no mark)"
  (list "\"2\"" (list 200 'ok '(2 "theirs") '(3 "mine")))
  (attempt
   (lambda ()
     (list (car (held-read))
           (with-restored "hole-limit.db"
             (lambda (g)
               (let* ((before (node-row g 1))
                      (a ((replace-of 1 2 "mine") g 1 '())))
                 (list (answer-status a) (code-of a) before (node-row g 1)))))))))

(test-equal "the hole, closed: the held write sent with the mark it was read with is 412 restored, showing the restored file's mark; A keeps the other device's text"
  (list (list "\"2\"" (hex16 m0)) (list 412 "restored" (hex16 m1) '(2 "theirs")))
  (attempt
   (lambda ()
     (let ((held (held-read)))
       (list held
             (with-restored "hole-closed.db"
               (lambda (g)
                 (let ((a ((replace-of 1 2 "mine") g 1 (list (raw-mark-h (cadr held))))))
                   (list (answer-status a) (code-of a) (mark-of a) (node-row g 1))))))))))

;;; Reads ignore a sent mark

(test-equal "reads: a node's GET with the file's mark, another, an upper-case one or two fields answers exactly as with none, in one read job"
  '(#t #t #t #t (4 0))
  (attempt
   (lambda ()
     (with-rig "reads.db"
       (lambda (g)
         (seed-node! g acct-a 1 "note")
         (let* ((m (file-mark g))
                (plain (whole (get g (node-path 1))))
                (j (jobs-of g))
                (seen (in-order (lambda (extra) (whole (send g 'GET (node-path 1) (cons (key-h 1) extra))))
                                (list (list (mark-h m)) (list (mark-h (another-mark m)))
                                      (list (raw-mark-h (string-upcase (hex16 m)))) (list (mark-h m) (mark-h m)))))
                (j2 (jobs-of g)))
           (append (map (lambda (s) (equal? s plain)) seen) (list (map - j2 j)))))))))

(test-equal "reads: the list, search, the feed and the lookup with another mark answer as with none"
  '(#t #t #t #t)
  (attempt
   (lambda ()
     (with-rig "reads-more.db"
       (lambda (g)
         (seed-node! g acct-a 1 "note")
         ((event-of 'archive 1 1) g 1 (list (rid-h 2)))
         (let ((other (mark-h (another-mark (file-mark g)))))
           (in-order (lambda (path)
                       (equal? (whole (send g 'GET path (list (key-h 1))))
                               (whole (send g 'GET path (list (key-h 1) other)))))
                     (list "/v1/nodes?state=archived" "/v1/search?q=seed&state=archived" "/v1/changes"
                           (string-append "/v1/requests/" (rid 2))))))))))

;;; Accounts: the mark is the file's

(test-equal "accounts: A's and B's answers show the same mark, the file's; B's write with it applies, with another is 412 restored"
  (list 'file 'file (list 201 'file) (list 412 "restored" 'file))
  (attempt
   (lambda ()
     (with-rig "accounts.db"
       (lambda (g)
         (seed-node! g acct-a 1 "note")
         (let* ((m (file-mark g))
                (is-file (lambda (a) (if (equal? (mark-of a) (hex16 m)) 'file (mark-of a))))
                (a (send g 'GET "/v1/nodes" (list (key-h 1))))
                (b (send g 'GET "/v1/nodes" (list (key-h 3))))
                (made ((create-of 2 "bob's") g 3 (list (mark-h m))))
                (refused ((create-of 3 "bob's") g 3 (list (mark-h (another-mark m))))))
           (list (is-file a) (is-file b)
                 (list (answer-status made) (is-file made))
                 (list (answer-status refused) (code-of refused) (is-file refused)))))))))

;; The review's M1: a 400 a job itself makes carries the mark, as the
;; job's 404, 409 and 412 do. A replace that names no kind and sends props
;; only a Task takes is refused by the job, once it has read the node.
(test-equal "shown: a job's own 400 (a Note's replace with a Task's props, no kind) carries the file's mark; nothing written"
  '(400 "invalid_request" file #f)
  (attempt
   (lambda ()
     (with-rig "job-400.db"
       (lambda (g)
         (seed-node! g acct-a 1 "note")
         (set-mark! g m0)
         (let* ((before (tables-of g))
                (a (send g 'PUT (node-path 1) (list (key-h 1) json-type (match-h 1))
                         (json->string (list (cons "title" "t") (cons "body" "b")
                                             (cons "content_type" "text/plain")
                                             (cons "props" (list (cons "status" "TODO")))))))
                (after (tables-of g)))
           (list (answer-status a) (code-of a)
                 (if (equal? (mark-of a) (hex16 m0)) 'file (mark-of a))
                 (not (equal? before after)))))))))

(test-end "mark-routes")

(exit (suite-exit-status runner))

#!r6rs
;;; The request replay suite: slice 10's layer 2 (the plan's "The protocol,
;;; modelled and verified"). (request-model)'s traces, made real: each is
;;; followed in the model, step by step, and each step that reaches a
;;; server is sent to the real one, make-app inside wrap-server on a real
;;; SQLite file behind the test doorway ((request-rig)). Nothing yet held
;;; that the model's server answers as the real routes on real SQLite do:
;;; this does.
;;;
;;;   the translation  a trace gets an account of its own: the client's
;;;                    key and the peer's, another device of the same
;;;                    account. The start world's nodes are made by real
;;;                    creates, by the peer, with no ID, in the order of
;;;                    the model's start rows, so their change rows are the
;;;                    model's to the seq. Each model node (A, P, ...) is a
;;;                    real id of the run's; each model ID (x1, ...) a real
;;;                    UUID. A copy in flight needs no real concurrency: the
;;;                    model's arrive is the moment the server sees it, so
;;;                    the request is sent then. A peer step is the peer's
;;;                    request, at the revision the model names, and must
;;;                    apply
;;;   compared         at every arrive (a copy sent: the client's key, its
;;;                    route, its If-Match, its Techo-Request-Id): the
;;;                    status, the code, Techo-Replayed, the echo, the
;;;                    revision a put or a move made or a replay's item
;;;                    names, a replay's item's node's revision (null once
;;;                    purged), its request and its seq. At every lookup
;;;                    (ask, and a probe): the status, the code, the item's
;;;                    revision, its node's, and its seq. At every head the client reads (rule 9's
;;;                    read, a merge's): the revision, state and parent, or
;;;                    the 404. At every peer step: that it applied. At the
;;;                    end: each node's revision, state and parent against
;;;                    its row, the links, and every change row of the
;;;                    account, the start's among them, in order: seq, node,
;;;                    op, revision, a link's type and target, the ID on it
;;;   not compared     a body's text, a node's content (a blind write's
;;;                    content is the model's merge, not the body sent),
;;;                    the times, ETags, Cache-Control, a replay's item
;;;                    beyond its revision, node revision, request and seq
;;;   which traces     every trace (explore-traces: every world within the
;;;                    depth lies on one) of the right server, the client
;;;                    free to give one request up, in each of the eight
;;;                    scenarios, to a depth of its own; of trash-purge (the
;;;                    client trashes A, then purges it), the client keeping
;;;                    every request too; of replace, with a
;;;                    wrong client that sends a used ID on another request
;;;                    (the real request_id_reused); and every named trace
;;;                    whose server is right and keeps to the new build.
;;;                    The rest are counted by reason: a restore from a
;;;                    backup, the old build and its upgrade, and a server
;;;                    before this slice (v2) the real server cannot be; the
;;;                    wrong-server variants (v1, v3, v4, v6, v7) are
;;;                    replayed for their disagreement
;;;   teeth            each wrong-server variant's named trace, replayed
;;;                    against the real server, disagrees where the variant
;;;                    is wrong, at the step named; and so does v6-purge's
;;;                    (no ID on a purge's row), whose trace is this
;;;                    suite's own
;;;
;;; Its file is build/test-request-replay/<unique>/replay.db. Everything
;;; that can raise is computed under `attempt`.
(import (rnrs)
        (srfi :64)
        (only (chezscheme) real-time format)
        (techo-testing)
        (explore)
        (request-client)
        (request-model)
        (request-traces)
        (request-rig)
        (only (http-support) answer-status answer-json))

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

(define started (real-time))

;; attempt : (-> A) -> (U A (List 'raised String))
(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

(define g (attempt (lambda () (open-rig "test-request-replay" "replay.db"))))

(test-begin "request-replay")

;;; Following a trace

;; wire-new : Wire Wire -> (Listof Item)     what AFTER holds that BEFORE did not, as multisets
(define (wire-new before after)
  (let loop ((after after) (before before) (acc '()))
    (cond ((null? after) (reverse acc))
          ((member (car after) before)
           (loop (cdr after) (let drop ((b before)) (if (equal? (car b) (car after)) (cdr b) (cons (car b) (drop (cdr b)))))
                 acc))
          (else (loop (cdr after) before (cons (car after) acc))))))

;; node-revision : Server Symbol -> (U Natural 'null)
;; The node's revision as a replay's or a found lookup's item shows it:
;; null once purged, or never made.
(define (node-revision s node)
  (let ((n (assq node (server-nodes s))))
    (if (and n (cadr n) (not (eq? (caddr n) 'purged))) (cadr n) 'null)))

;; model-seq : Server Symbol -> (U Natural 'null)     the seq of the model's row that holds ID X
(define (model-seq s x)
  (let ((r (find (lambda (r) (eq? (list-ref r 6) x)) (server-changes s)))) (if r (car r) 'null)))

;; head-fields : (U Head #f) -> (U (List Natural Symbol (U Symbol #f)) #f)     a head's revision, state, parent
(define (head-fields h) (and h (list (car h) (caddr h) (cadddr h))))

;; peer-status : Symbol -> Natural     the status a peer's act applies with
(define (peer-status what)
  (case what ((create link) 201) ((purge unlink) 204) (else 200)))

;; Counts = (arrivals lookups heads peers)

;; Outcome = (List 'agree Counts)
;;         | (List 'disagree Where Label Symbol Any Any)
;;   Where the step's index from 0, or 'start, or 'end; the field; what
;;   the model answered and what the real server did

;; replay : Config (Listof Label) -> Outcome
;; The trace LABELS from the model's start, made real on a new account of
;; the rig: the first disagreement, or the counts of what was compared.
(define (replay cfg labels)
  (call/cc
   (lambda (return)
     (let* ((a (new-account! g))
            (w0 (model-start cfg))
            (s0 (world-server w0))
            (kind-of (lambda (sym) (list-ref (assq sym (server-nodes s0)) 5)))
            (counts (vector 0 0 0 0)))
       (define (disagree where label field model real)
         (return (list 'disagree where label field model real)))
       (define (count! i) (vector-set! counts i (+ 1 (vector-ref counts i))))
       ;; The start: each node the model's start rows made, by the peer's
       ;; create, in seq order; every start node is active at 1, no link.
       (unless (null? (server-links s0)) (assertion-violation 'replay "a start with links" s0))
       (for-each (lambda (row)
                   (let* ((sym (list-ref row 1)) (n (assq sym (server-nodes s0)))
                          (ans (send-peer g a (list 'create sym (list-ref n 3)) #f (list-ref n 4) kind-of)))
                     (unless (and (equal? (list-ref n 1) 1) (eq? (list-ref n 2) 'active))
                       (assertion-violation 'replay "a start node that is not active at 1" n))
                     (unless (= (answer-status ans) 201)
                       (disagree 'start (list 'create sym) 'status 201 (list (answer-status ans) (answer-json ans))))))
                 (reverse (server-changes s0)))
       ;; The steps
       (let loop ((w w0) (ls labels) (i 0))
         (if (null? ls)
             ;; The end
             (let* ((s (world-server w))
                    (real (real-state g a (map car (server-nodes s)))))
               (let ((model (map (lambda (n) (list-head n 4)) (server-nodes s))))
                 (unless (equal? model (car real)) (disagree 'end #f 'nodes model (car real))))
               (let ((model (server-links s)))
                 (unless (equal? model (cadr real)) (disagree 'end #f 'links model (cadr real))))
               (let ((model (map (lambda (r) (list-head r 7)) (reverse (server-changes s)))))
                 (unless (equal? model (caddr real)) (disagree 'end #f 'changes model (caddr real))))
               (list 'agree (vector->list counts)))
             (let* ((label (car ls))
                    (hit (assoc label (model-next cfg w))))
               (unless hit (assertion-violation 'replay "a step the model does not offer" i label))
               (let* ((w2 (cdr hit)) (s (world-server w)) (c (world-client w))
                      (request-of (lambda (x) (entry-request (client-entry c x)))))
                 (case (car label)
                   ((arrive)
                    (let* ((x (cadr label))
                           (how (and (pair? (cddr label)) (caddr label)))
                           (req (if how (reused-request cfg (request-of x) how) (request-of x)))
                           (m (let ((new (filter (lambda (i) (and (eq? (car i) 'answer) (eq? (cadr i) x)))
                                                 (wire-new (world-wire w) (world-wire w2)))))
                                (if (= (length new) 1)
                                    (caddr (car new))
                                    (assertion-violation 'replay "not one new answer" label new))))
                           (ans (send-request g a req kind-of (cons "Techo-Request-Id" (rid-text x))))
                           (real (answer-view ans req))
                           (model (model-answer-view m req x (node-revision (world-server w2) (request-node req))
                                                     (model-seq (world-server w2) x))))
                      (count! 0)
                      (unless (equal? model real) (disagree i label 'answer model real))))
                   ((ask probe)
                    (let* ((x (if (eq? (car label) 'ask) (cadr label) 'x0))
                           (m (if (eq? (car label) 'ask) (caddr label) (cadr label)))
                           (real (lookup-view (send-lookup g a x)))
                           (model (if (eq? (car label) 'ask)
                                      (model-lookup-view m (node-revision s (request-node (request-of x))) (model-seq s x))
                                      (model-lookup-view m 'null 'null))))
                      (count! 1)
                      (unless (equal? model real) (disagree i label 'lookup model real))))
                   ((read merge)
                    (let* ((node (if (eq? (car label) 'read) (cadr label) (request-node (request-of (cadr label)))))
                           (real (head-fields (real->head a (send-head g a (acct-client a) node))))
                           (model (head-fields (head-view s node))))
                      (count! 2)
                      (unless (equal? model real) (disagree i label 'head model real))))
                   ((peer)
                    (let* ((act (cdr label)) (sym (cadr act))
                           (before (assq sym (server-nodes s))) (after (assq sym (server-nodes (world-server w2))))
                           (ans (send-peer g a act (list-ref before 1) (list-ref after 4) kind-of)))
                      (count! 3)
                      (unless (= (answer-status ans) (peer-status (car act)))
                        (disagree i label 'peer (peer-status (car act)) (list (answer-status ans) (answer-json ans))))))
                   ((restore upgrade)
                    (assertion-violation 'replay "a step the real server cannot take" label))
                   (else #f))
                 (loop w2 (cdr ls) (+ i 1))))))))))

;; list-head : (Listof A) Natural -> (Listof A)
(define (list-head xs n) (if (or (= n 0) (null? xs)) '() (cons (car xs) (list-head (cdr xs) (- n 1)))))

;; replay-all : Config (Listof (Listof Label)) -> (Listof (Pair (Listof Label) Outcome))
;; Each trace replayed, in order (a loop: Chez's map is not), each under
;; attempt.
(define (replay-all cfg traces)
  (let loop ((ts traces) (acc '()))
    (if (null? ts)
        (reverse acc)
        (loop (cdr ts) (cons (cons (car ts) (attempt (lambda () (replay cfg (car ts))))) acc)))))

(define (agreed? o) (and (pair? (cdr o)) (eq? (cadr o) 'agree)))

;; disagreements : (Listof (Pair Trace Outcome)) -> (Listof Any)
;; The first three that did not agree, each with its trace, and how many.
(define (disagreements results)
  (let ((bad (filter (lambda (o) (not (agreed? o))) results)))
    (if (null? bad) '() (list (length bad) (list-head bad 3)))))

;; total : (Listof (Pair Trace Outcome)) Natural -> Natural     count I over those that agreed
(define (total results i)
  (apply + (map (lambda (o) (if (agreed? o) (list-ref (caddr o) i) 0)) results)))

;;; Every trace to a depth, scenario by scenario

;; depths : (Listof (List String Natural Settings String))
;; Each run: its scenario, its depth, the client's settings, and what the
;; client is. The eight scenarios with the reference client free to give
;; one request up; trash-purge with it keeping every request, to the
;; depth where a purge's second copy is answered (the review of task 10-6:
;; no layer held a purge's stamp); and replace with a wrong client that
;; sends a used ID on another request (its If-Match one up, or another
;; node): the real request_id_reused, which the reference client never
;; meets.
(define depths
  '(("replace" 7 ((flags . (give-up))) "the client free to give one request up")
    ("replace-twice" 5 ((flags . (give-up))) "the client free to give one request up")
    ("create" 8 ((flags . (give-up))) "the client free to give one request up")
    ("link" 6 ((flags . (give-up))) "the client free to give one request up")
    ("move" 6 ((flags . (give-up))) "the client free to give one request up")
    ("create-purged" 8 ((flags . (give-up))) "the client free to give one request up")
    ("two-nodes" 6 ((flags . (give-up))) "the client free to give one request up")
    ("trash-purge" 7 ((flags . (give-up))) "the client free to give one request up")
    ("trash-purge" 9 () "the client keeping every request")
    ("replace" 5 ((flags . (reuse-id))) "a wrong client that sends a used ID on another request")))

;; depth-results : (Listof (List String Natural Natural (Listof (Pair Trace Outcome)) String))
;; Each run's scenario, depth, time in ms, results and client.
(define depth-results
  (let loop ((ds depths) (acc '()))
    (if (null? ds)
        (reverse acc)
        (let* ((name (car (car ds))) (depth (cadr (car ds)))
               (t0 (real-time))
               (cfg (model-config (scenario-of-name name) (caddr (car ds))))
               (traces (explore-traces (model-start cfg) (lambda (w) (model-next cfg w)) depth model-hash))
               (results (replay-all cfg traces)))
          (loop (cdr ds) (cons (list name depth (- (real-time) t0) results (cadddr (car ds))) acc))))))

(for-each
 (lambda (d)
   (test-equal (format "~a: every trace to depth ~a of the right server, ~a, agrees with the real routes at every arrive, lookup, head and peer step and at the end"
                       (car d) (cadr d) (list-ref d 4))
     '() (disagreements (cadddr d))))
 depth-results)

(test-equal "the depth runs met: every scenario's traces arrive, and lookups, heads and peer steps are compared somewhere"
  '(#t #t #t #t)
  (let ((all (apply append (map cadddr depth-results))))
    (list (for-all (lambda (d) (> (total (cadddr d) 0) 0)) depth-results)
          (> (total all 1) 0) (> (total all 2) 0) (> (total all 3) 0))))

;;; The named traces

;; skip-reason : Named -> (U String #f)
;; Why the real server cannot replay N, or #f when it can.
(define (skip-reason n)
  (let ((cfg (named-config n)) (labels (named-trace n)))
    (cond ((member '(restore) labels) "a restore from a backup")
          ((or (eq? (config-ref cfg 'mode) 'old) (member '(upgrade) labels)) "the old build and its upgrade")
          ((eq? (config-ref cfg 'server) 'v2) "a server before this slice (v2)")
          ((not (eq? (config-ref cfg 'server) 'right))
           (string-append "a wrong server (" (symbol->string (config-ref cfg 'server)) "): replayed for its disagreement"))
          (else #f))))

(define right-named (filter (lambda (n) (not (skip-reason n))) named-traces))

(define named-results
  (let loop ((ns right-named) (acc '()))
    (if (null? ns)
        (reverse acc)
        (loop (cdr ns)
              (cons (cons (named-name (car ns))
                          (attempt (lambda () (replay (named-config (car ns)) (named-trace (car ns))))))
                    acc)))))

(test-equal "every named trace whose server is right agrees with the real routes"
  '() (filter (lambda (o) (not (agreed? o))) named-results))

;; skipped : (Listof (Pair String Natural))     each reason and its count
(define skipped
  (fold-left (lambda (acc n)
               (let ((r (skip-reason n)))
                 (cond ((not r) acc)
                       ((assoc r acc) (map (lambda (p) (if (equal? (car p) r) (cons r (+ (cdr p) 1)) p)) acc))
                       (else (append acc (list (cons r 1)))))))
             '() named-traces))

(test-equal "the named traces: those replayed and those skipped are all of them, and the right server's are more than a few"
  (list (length named-traces) #t)
  (list (+ (length right-named) (apply + (map cdr skipped))) (>= (length right-named) 10)))

;;; Teeth: each wrong server's named trace, against the real server

(define (rid x) (rid-text x))

;; variant-expect : (Listof (Pair String Outcome))
;; Each variant's named trace and where it must disagree: the real server
;; answers as the right one does, the variant does not.
(define variant-expect
  (list
   (cons "V1: the lookup after the precondition"
         (list 'disagree 3 '(arrive x1) 'answer
               (list 412 "precondition_failed" #f (rid 'x1) 'null 'null 'null 'null)
               (list 200 'null "true" (rid 'x1) 2 2 (rid 'x1) 3)))
   (cons "V1, on a create, S4 alone"
         (list 'disagree 3 '(arrive x1) 'answer
               (list 412 "precondition_failed" #f (rid 'x1) 'null 'null 'null 'null)
               (list 200 'null "true" (rid 'x1) 1 1 (rid 'x1) 2)))
   (cons "V3: the echo only where an ID was kept, the reference client"
         (list 'disagree 3 '(arrive x1) 'answer
               (list 412 "precondition_failed" #f #f 'null 'null 'null 'null)
               (list 412 "precondition_failed" #f (rid 'x1) 'null 'null 'null 'null)))
   (cons "V3, K3's caveat client"
         (list 'disagree 2 '(arrive x1) 'answer
               (list 412 "precondition_failed" #f #f 'null 'null 'null 'null)
               (list 412 "precondition_failed" #f (rid 'x1) 'null 'null 'null 'null)))
   (cons "V4: a refusal remembered"
         (list 'disagree 6 '(arrive x1) 'answer
               (list 409 "invalid_parent" #f (rid 'x1) 'null 'null 'null 'null)
               (list 201 'null #f (rid 'x1) 1 'null 'null 'null)))
   (cons "V4, the user free to give up once: the successor is kept, and never applies"
         (list 'disagree 7 '(arrive x2) 'answer
               (list 409 "invalid_parent" #f (rid 'x2) 'null 'null 'null 'null)
               (list 201 'null #f (rid 'x2) 1 'null 'null 'null)))
   (cons "V6: the stamp on no row"
         (list 'disagree 3 '(arrive x1) 'answer
               (list 412 "precondition_failed" #f (rid 'x1) 'null 'null 'null 'null)
               (list 200 'null "true" (rid 'x1) 2 2 (rid 'x1) 3)))
   (cons "V6: the stamp on the row before"
         (list 'disagree 'end #f 'changes
               '((1 P "create" 1 #f #f #f) (2 A "create" 1 #f #f x1) (3 A "update" 2 #f #f #f))
               '((1 P "create" 1 #f #f #f) (2 A "create" 1 #f #f #f) (3 A "update" 2 #f #f x1))))
   (cons "V7: a link's revision compared"
         (list 'disagree 4 '(arrive x1) 'answer
               (list 409 "request_id_reused" #f (rid 'x1) 'null 'null 'null 'null)
               (list 200 'null "true" (rid 'x1) 1 2 (rid 'x1) 3)))))

(define variant-named
  (filter (lambda (n) (memq (config-ref (named-config n) 'server) '(v1 v3 v4 v6-none v6-wrong v7))) named-traces))

(test-equal "teeth: every wrong-server variant of the model but v2 has a named trace here, each once"
  (map car variant-expect) (map named-name variant-named))

(for-each
 (lambda (n)
   (test-equal (string-append "teeth: " (named-name n) ": replayed against the real server, it disagrees where the variant is wrong")
     (cdr (assoc (named-name n) variant-expect))
     (attempt (lambda () (replay (named-config n) (named-trace n))))))
 variant-named)

;;; A purge by the client (the review of task 10-6): the model's client
;;; purged nothing, so a purge's stamp was held by no layer, and a server
;;; that put no ID on a purge's row passed layers 2 and 3

;; purge-trace : (Listof Label)
;; x1 trashes A, x2 purges it, and x2's second copy arrives: the review's
;; trace, but its last step.
(define purge-trace
  '((send x1) (arrive x1) (deliver x1 (applied 2 #t)) (next x2) (send x2) (arrive x2) (send x2) (arrive x2)))

(test-equal "purge: x1 trashes A, x2 purges it, x2's second copy is replayed at 3 and that answer delivered: the real routes agree at each of the three arrivals and at the end"
  '(agree (3 0 0 0))
  (attempt (lambda () (replay (model-config scenario-trash-purge '()) (append purge-trace '((deliver x2 (replay 3 #t))))))))

(test-equal "teeth: V6 on a purge (no ID on a purge's row): its shortest trace, replayed against the real server, disagrees at the purge's second copy: the model's 404, the real replay"
  (list 'disagree 7 '(arrive x2) 'answer
        (list 404 "not_found" #f (rid 'x2) 'null 'null 'null 'null)
        (list 200 'null "true" (rid 'x2) 3 'null (rid 'x2) 4))
  (attempt (lambda () (replay (model-config scenario-trash-purge '((server . v6-purge)))
                              (append purge-trace '((deliver x2 (refused not_found #t))))))))

;;; What ran

(for-each
 (lambda (d)
   (display (format "request replay: ~a, depth ~a, ~a: ~a traces, ~a arrivals, ~a lookups, ~a heads, ~a peer steps, in ~a ms\n"
                    (car d) (cadr d) (list-ref d 4) (length (cadddr d)) (total (cadddr d) 0) (total (cadddr d) 1)
                    (total (cadddr d) 2) (total (cadddr d) 3) (caddr d))))
 depth-results)
(let ((rs (map (lambda (o) (cons #f (cdr o))) named-results)))
  (display (format "request replay: named, server right: ~a traces, ~a arrivals, ~a lookups, ~a heads, ~a peer steps\n"
                   (length named-results) (total rs 0) (total rs 1) (total rs 2) (total rs 3))))
(for-each (lambda (p) (display (format "request replay: skipped, ~a: ~a\n" (car p) (cdr p)))) skipped)
(display (format "request replay: in ~a ms\n" (- (real-time) started)))

(attempt (lambda () (close-rig! g)))

(test-end "request-replay")

(exit (suite-exit-status runner))

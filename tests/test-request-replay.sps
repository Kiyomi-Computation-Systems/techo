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
;;;                    The rest are counted by reason: the old build and
;;;                    its upgrade, and a server before this slice (v2),
;;;                    the real server cannot be; the wrong-server variants
;;;                    (v1, v3, v4, v6, v7) are replayed for their
;;;                    disagreement
;;;   teeth            each wrong-server variant's named trace, replayed
;;;                    against the real server, disagrees where the variant
;;;                    is wrong, at the step named; and so does v6-purge's
;;;                    (no ID on a purge's row), whose trace is this
;;;                    suite's own
;;;   the mark         slice 11. Every copy is sent with the Techo-Mark of
;;;                    the mark it carries (none for none), in every trace,
;;;                    slice 10's too; every answer's mark is compared, by
;;;                    name (m0, m1: the rig's order of first appearance),
;;;                    with the model's: an arrive's, a lookup's, each head
;;;                    the client reads (a read, a merge, each read of a
;;;                    sync), a peer's, and the start's (the peer's creates,
;;;                    and the client's first read of the file). What the
;;;                    client is delivered, or loses, is what the real server
;;;                    answered at that copy's arrive. A trace with a restore
;;;                    has the file backed up as it starts, by backup!, and
;;;                    each restore is restore! of that backup, the server
;;;                    stopped and started again ((request-rig)); the file
;;;                    is then compared with the model's, as at the end.
;;;                    Those traces: the plan's hole, first; a covering set
;;;                    of right runs, each the model's shortest to what it
;;;                    names (explore-find: a replay that wins over a wrong
;;;                    mark, a sync that sends again unchanged and one that
;;;                    merges, a create, a link, a move, a trash and a lookup
;;;                    across a restore), and the unlink's mirror; every
;;;                    named trace of the restore runs, each wrong client's
;;;                    among them, against the right server; and every trace
;;;                    with a restore of the export's three restore depth
;;;                    runs. They run on a fresh file (rig-renew!): a backup
;;;                    and a restore copy the whole file. Teeth: the model's
;;;                    wrong servers of slice 11 (mark-ignored, mark-first,
;;;                    mark-after, mark-late) each disagree where they are
;;;                    wrong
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

;; how? : Any -> Boolean     reuse-id's HOW, in a copy's label
(define (how? x) (and (memq x '(if-match node)) #t))

;; copy-mark-of : Label -> (U Mark 'none)
;; The mark the copy an arrive (or a drop) names carries: its label's
;; last element but a HOW; m0 when it shows none ((request-model) leaves
;; the start's mark out of a label).
(define (copy-mark-of label) (or (find (lambda (v) (not (how? v))) (cddr label)) start-mark))

;; restores-done : the restores the replays made, for the report
(define restores-done (vector 0))

;; Counts = (arrivals lookups heads peers)

;; Outcome = (List 'agree Counts)
;;         | (List 'disagree Where Label Symbol Any Any)
;;   Where the step's index from 0, or 'start, or 'end; the field; what
;;   the model answered and what the real server did

;; replay : Config (Listof Label) -> Outcome
;; The trace LABELS from the model's start, made real on a new account of
;; the rig: the first disagreement, or the counts of what was compared.
;; Slice 11: every copy is sent with the mark it carries (none for none),
;; and every answer's mark is compared, by name (the rig's order of first
;; appearance), with the model's: an arrive's, a lookup's, a head's (a
;; read, a merge, each of a sync's), a peer's. What the client is
;; delivered (or loses) is what the real server answered at that copy's
;; arrive, mark and all. A trace with a restore has the file backed up as
;; it starts (rig-backup!, after the start is made and read), and each
;; restore puts that backup back by restore! (rig-restore!); the file is
;; then compared with the model's, as at the end.
(define (replay cfg labels)
  (call/cc
   (lambda (return)
     (let* ((a (new-account! g))
            (w0 (model-start cfg))
            (s0 (world-server w0))
            (kind-of (lambda (sym) (list-ref (assq sym (server-nodes s0)) 5)))
            (counts (vector 0 0 0 0))
            (answered '())          ; (item . real answer): each answer the model put on the wire, as the client takes it
            (backup #f))
       (define (disagree where label field model real)
         (return (list 'disagree where label field model real)))
       (define (count! i) (vector-set! counts i (+ 1 (vector-ref counts i))))
       (define (same-mark! where label model ans)
         (let ((real (answer-mark-name a ans)))
           (unless (eq? model real) (disagree where label 'mark model real))))
       ;; same-file! : Where Label Server -> Void     the run's nodes, links and change rows, the model's
       (define (same-file! where label s)
         (let ((real (real-state g a (map car (server-nodes s)))))
           (let ((model (map (lambda (n) (list-head n 4)) (server-nodes s))))
             (unless (equal? model (car real)) (disagree where label 'nodes model (car real))))
           (let ((model (server-links s)))
             (unless (equal? model (cadr real)) (disagree where label 'links model (cadr real))))
           (let ((model (map (lambda (r) (list-head r 7)) (reverse (server-changes s)))))
             (unless (equal? model (caddr real)) (disagree where label 'changes model (caddr real))))))
       ;; head! : Natural Label Server Symbol -> Void     the client's GET of NODE: its head and mark
       (define (head! i label s node)
         (let* ((ans (send-head g a (acct-client a) node))
                (real (head-fields (real->head a ans)))
                (model (head-fields (head-view s node))))
           (count! 2)
           (unless (equal? model real) (disagree i label 'head model real))
           (same-mark! i label (server-mark s) ans)))
       ;; The start: each node the model's start rows made, by the peer's
       ;; create, in seq order; every start node is active at 1, no link.
       ;; Each answer, and the client's read of the file that follows,
       ;; carries the start's mark, m0.
       (unless (null? (server-links s0)) (assertion-violation 'replay "a start with links" s0))
       (for-each (lambda (row)
                   (let* ((sym (list-ref row 1)) (n (assq sym (server-nodes s0)))
                          (ans (send-peer g a (list 'create sym (list-ref n 3)) #f (list-ref n 4) kind-of)))
                     (unless (and (equal? (list-ref n 1) 1) (eq? (list-ref n 2) 'active))
                       (assertion-violation 'replay "a start node that is not active at 1" n))
                     (unless (= (answer-status ans) 201)
                       (disagree 'start (list 'create sym) 'status 201 (list (answer-status ans) (answer-json ans))))
                     (same-mark! 'start (list 'create sym) start-mark ans)))
                 (reverse (server-changes s0)))
       (let ((m (start-mark! g a)))
         (unless (eq? m start-mark) (disagree 'start '(read) 'mark start-mark m)))
       (when (member '(restore) labels) (set! backup (rig-backup! g)))
       ;; The steps
       (let loop ((w w0) (ls labels) (i 0))
         (if (null? ls)
             ;; The end
             (begin (same-file! 'end #f (world-server w))
                    (list 'agree (vector->list counts)))
             (let* ((label (car ls))
                    (hit (assoc label (model-next cfg w))))
               (unless hit (assertion-violation 'replay "a step the model does not offer" i label))
               (let* ((w2 (cdr hit)) (s (world-server w)) (c (world-client w))
                      (request-of (lambda (x) (entry-request (client-entry c x)))))
                 (case (car label)
                   ((arrive)
                    (let* ((x (cadr label))
                           (how (find how? (cddr label)))
                           (req (if how (reused-request cfg (request-of x) how) (request-of x)))
                           (item (let ((new (filter (lambda (i) (and (eq? (car i) 'answer) (eq? (cadr i) x)))
                                                    (wire-new (world-wire w) (world-wire w2)))))
                                   (if (= (length new) 1)
                                       (car new)
                                       (assertion-violation 'replay "not one new answer" label new))))
                           (m (caddr item))
                           (ans (send-request g a req kind-of (cons "Techo-Request-Id" (rid-text x)) (copy-mark-of label)))
                           (real (answer-view ans req))
                           (model (model-answer-view m req x (node-revision (world-server w2) (request-node req))
                                                     (model-seq (world-server w2) x))))
                      (count! 0)
                      (unless (equal? model real) (disagree i label 'answer model real))
                      (same-mark! i label (answer-mark m) ans)
                      (set! answered (cons (cons item (real->marked-answer a ans req x)) answered))))
                   ((deliver lose)
                    (let* ((item (let ((gone (filter (lambda (i) (eq? (car i) 'answer))
                                                     (wire-new (world-wire w2) (world-wire w)))))
                                   (if (= (length gone) 1)
                                       (car gone)
                                       (assertion-violation 'replay "not one answer gone" label gone))))
                           (p (assoc item answered)))
                      (unless p (assertion-violation 'replay "an answer no arrive made" label item))
                      (unless (equal? (caddr label) (cdr p)) (disagree i label 'delivered (caddr label) (cdr p)))
                      (set! answered (let drop ((xs answered)) (if (eq? (car xs) p) (cdr xs) (cons (car xs) (drop (cdr xs))))))))
                   ((ask probe)
                    (let* ((x (if (eq? (car label) 'ask) (cadr label) 'x0))
                           (m (if (eq? (car label) 'ask) (caddr label) (cadr label)))
                           (ans (send-lookup g a x))
                           (real (lookup-view ans))
                           (model (if (eq? (car label) 'ask)
                                      (model-lookup-view m (node-revision s (request-node (request-of x))) (model-seq s x))
                                      (model-lookup-view m 'null 'null))))
                      (count! 1)
                      (unless (equal? model real) (disagree i label 'lookup model real))
                      (same-mark! i label (lookup-mark m) ans)))
                   ((read merge)
                    (head! i label s (if (eq? (car label) 'read) (cadr label) (request-node (request-of (cadr label))))))
                   ((sync)
                    (for-each (lambda (node) (head! i (list 'sync node) s node)) (client-sync-nodes c)))
                   ((peer)
                    (let* ((act (cdr label)) (sym (cadr act))
                           (before (assq sym (server-nodes s))) (after (assq sym (server-nodes (world-server w2))))
                           (ans (send-peer g a act (list-ref before 1) (list-ref after 4) kind-of)))
                      (count! 3)
                      (unless (= (answer-status ans) (peer-status (car act)))
                        (disagree i label 'peer (peer-status (car act)) (list (answer-status ans) (answer-json ans))))
                      (same-mark! i label (server-mark (world-server w2)) ans)))
                   ((restore)
                    (unless backup (assertion-violation 'replay "a restore with no backup" i))
                    (rig-restore! g backup)
                    (vector-set! restores-done 0 (+ 1 (vector-ref restores-done 0)))
                    (same-file! i label (world-server w2)))
                   ((upgrade)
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
    (cond ((or (eq? (config-ref cfg 'mode) 'old) (member '(upgrade) labels)) "the old build and its upgrade")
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

;;; The restore mark (slice 11): the model's traces with a restore, made
;;; real. A restore is the real one ((request-rig)'s rig-restore!: restore!
;;; with the server stopped, the backup backup! took as the run started);
;;; every copy carries its mark, every answer's mark is compared by name.

;; restore-cfg : String Settings -> Config     the scenario NAME with one restore, the restore properties, MORE over them
(define (restore-cfg name more)
  (model-config (scenario-of-name name) (append more (list '(restores . 1) (cons 'properties restore-props)))))

;; replay-counting : Config (Listof Label) -> (List Outcome Natural)     the outcome, and the restores the rig made
(define (replay-counting cfg labels)
  (let* ((before (rig-restores g)) (o (replay cfg labels)))
    (list o (- (rig-restores g) before))))

;; The runs with a restore get a fresh file: a backup and a restore copy
;; the whole file, which the runs above filled (some 15 MB).
(attempt (lambda () (rig-renew! g)))

(define hole-trace (named-trace (car restore-traces)))

(test-equal "the hole: the plan's nine steps, a real restore between them: every step agrees with the model's right server; x2's copy, sent with the mark its base came with, is 412 restored with the file's new mark, and nothing is written"
  '((agree (2 0 1 2)) 1)
  (attempt (lambda () (replay-counting (named-config (car restore-traces)) hole-trace))))

;; restored? : Answer -> Boolean
(define (restored? a) (and (eq? (car a) 'refused) (eq? (cadr a) 'restored)))
;; landed-in-m1? : Answer -> Boolean     an applied answer or a replay from the restored file
(define (landed-in-m1? a) (and (memq (car a) '(applied replay)) (eq? (answer-mark a) 'm1)))
;; across? : Entry -> Boolean     a request refused restored, then landed in the restored file
(define (across? e) (and (exists restored? (entry-answers e)) (exists landed-in-m1? (entry-answers e))))
(define (entries-of w) (client-entries (world-client w)))

;; covering : (Listof (List String String Settings (World -> Boolean)))
;; The right runs' traces with a restore that layer 2 replays, each the
;; model's shortest to a world PICK names (explore-find): its name, its
;; scenario, settings over one restore and the restore properties.
(define covering
  (list
   (list "a replay wins over a wrong mark: x1's copy with m0 replayed in m1, where its copy with m1 landed" "replace" '()
         (lambda (w) (exists (lambda (i) (and (eq? (car i) 'answer) (eq? (car (caddr i)) 'replay)
                                              (eq? (answer-mark (caddr i)) 'm1) (null? (cddddr i))))
                             (world-wire w))))
   (list "a sync that sends a replace again unchanged: refused restored, A read again as its base, x1 sent with m1 and landed" "replace" '()
         (lambda (w) (exists across? (entries-of w))))
   (list "a sync that merges: refused restored, A read changed, x1 lost and merged as x2, which lands with m1" "replace" '()
         (lambda (w) (let ((es (entries-of w)))
                       (exists (lambda (e) (and (eq? (entry-mark e) 'lost) (not (entry-given-up? e))
                                                (exists (lambda (e2) (and (memq (request-id (entry-request e))
                                                                                (request-carries (entry-request e2)))
                                                                          (exists landed-in-m1? (entry-answers e2))))
                                                        es)))
                               es))))
   (list "a create across a restore: refused restored, sent again with m1, landed" "create" '()
         (lambda (w) (exists across? (entries-of w))))
   (list "a link across a restore: refused restored, sent again with m1, landed" "link" '()
         (lambda (w) (exists across? (entries-of w))))
   (list "a move across a restore" "move" '((copies . 1))
         (lambda (w) (exists across? (entries-of w))))
   (list "a trash across a restore" "trash-purge" '((copies . 1))
         (lambda (w) (exists across? (entries-of w))))
   (list "a lookup across a restore: x1 given up after the sync, its lookup answered with m1" "replace"
         '((flags . (give-up)) (copies . 1))
         (lambda (w) (exists (lambda (e) (and (entry-given-up? e)
                                              (exists (lambda (a) (and (memq (car a) '(found unknown)) (eq? (answer-mark a) 'm1)))
                                                      (entry-answers e))))
                             (entries-of w))))))

(for-each
 (lambda (c)
   (test-equal (string-append "restore, the right run: " (car c) ": the model's shortest such trace, a real restore in it, agrees with the real routes at every step and at the end")
     '(agree 1)
     (attempt (lambda ()
                (let* ((cfg (restore-cfg (cadr c) (caddr c)))
                       (r (explore-find (model-start cfg) (lambda (w) (model-next cfg w)) (cadddr c) model-hash)))
                  (unless (eq? (car r) 'found) (assertion-violation 'covering "no such trace" (car c) r))
                  (let ((o (replay-counting cfg (cadr r))))
                    (list (car (car o)) (cadr o))))))))
 covering)

;; The mirror's named trace is kept-any-mark's, which has no lookup after
;; the sync; the right client asks it there (N10), and x2's unknown_request
;; with m1 sends it again.
(define unlink-mirror
  (let loop ((t (named-trace (list-ref restore-traces 4))) (acc '()))
    (cond ((null? t) (reverse acc))
          ((equal? (car t) '(sync))
           (append (reverse (cons '(sync) acc)) (cons '(ask x2 (unknown unknown_request m1)) (cdr t))))
          (else (loop (cdr t) (cons (car t) acc))))))

(test-equal "restore, the right run: the unlink's mirror, the right client: x2's unlink refused restored, the peer making the link in m1, x2's 404 from m0 delivered after the sync: every step agrees"
  '(agree 1)
  (attempt (lambda () (let ((o (replay-counting (restore-cfg "link" '()) unlink-mirror))) (list (car (car o)) (cadr o))))))

;; restore-results : (Listof (Pair String Outcome))     each restore run's named trace, replayed
(define restore-results
  (let loop ((ns restore-traces) (acc '()))
    (if (null? ns)
        (reverse acc)
        (loop (cdr ns)
              (cons (cons (named-name (car ns)) (attempt (lambda () (replay (named-config (car ns)) (named-trace (car ns))))))
                    acc)))))

(test-equal "restore: every named trace of the restore runs, the hole and each wrong client's (any-mark, landed-any-mark, kept-any-mark and the unlink's mirror, one-mark, no-reread) and the no-mark limit, replayed against the right real server, agrees with the model's right server: the wrong belief is the client's"
  (list (length restore-traces) '())
  (list (length restore-results) (filter (lambda (o) (not (agreed? o))) restore-results)))

;; restore-depth-results : (Listof (List String Natural Natural (Listof (Pair Trace Outcome))))
;; Each of the export's restore depth runs (restore-depth-runs): every
;; trace with a restore in it, replayed; its file, the traces, the time.
(define restore-depth-results
  (let loop ((rs restore-depth-runs) (acc '()))
    (if (null? rs)
        (reverse acc)
        (let* ((run (car rs)) (t0 (real-time))
               (cfg (model-config (scenario-of-name (cadr run)) (caddr run)))
               (traces (filter (lambda (t) (member '(restore) t))
                               (explore-traces (model-start cfg) (lambda (w) (model-next cfg w)) (cadddr run) model-hash)))
               (results (replay-all cfg traces)))
          (loop (cdr rs) (cons (list (car run) (length traces) (- (real-time) t0) results) acc))))))

(for-each
 (lambda (d)
   (test-equal (format "restore: ~a, the export's depth run: every trace with a restore in it agrees with the real routes at every step and at the end"
                       (car d))
     '() (disagreements (cadddr d))))
 restore-depth-results)

;;; Teeth: the model's wrong servers of slice 11, against the real server

;; mark-teeth : (Listof (List String Symbol Trace Outcome))
;; Each wrong server's trace on replace with one restore, and where the
;; real server must disagree with it: the real one answers as the right
;; one does. mark-late's answer is the right one's when made; it is what
;; the client is delivered that differs.
(define mark-teeth
  (list
   (list "mark-ignored, today's build: the hole's x2 written blind" 'mark-ignored hole-trace
         (list 'disagree 8 '(arrive x2) 'answer
               (list 200 'null #f (rid 'x2) 3 'null 'null 'null)
               (list 412 "restored" #f (rid 'x2) 'null 'null 'null 'null)))
   (list "mark-first, the mark judged before the request ID: a true replay refused restored" 'mark-first
         ;; the lookup after the sync (N10) holds x1 back until its unknown_request
         '((restore) (send x1) (arrive x1) (send x1) (deliver x1 (refused restored #t m1)) (sync)
           (ask x1 (unknown unknown_request m1)) (send x1) (arrive x1 m1) (arrive x1))
         (list 'disagree 9 '(arrive x1) 'answer
               (list 412 "restored" #f (rid 'x1) 'null 'null 'null 'null)
               (list 200 'null "true" (rid 'x1) 2 2 (rid 'x1) 3)))
   (list "mark-after, the mark judged once the work is done: x1 written, then answered restored" 'mark-after
         '((restore) (send x1) (arrive x1))
         (list 'disagree 'end #f 'nodes '((A 2 active #f) (P 1 active #f)) '((A 1 active #f) (P 1 active #f))))
   (list "mark-late, the mark taken as the answer is delivered: an answer made in m0 delivered as m1's" 'mark-late
         '((send x1) (arrive x1) (restore) (deliver x1 (applied 2 #t m1)))
         (list 'disagree 3 '(deliver x1 (applied 2 #t m1)) 'delivered '(applied 2 #t m1) '(applied 2 #t)))))

(for-each
 (lambda (t)
   (test-equal (string-append "teeth, slice 11: " (car t) ": replayed against the real server, it disagrees where the variant is wrong")
     (cadddr t)
     (attempt (lambda () (replay (restore-cfg "replace" (list (cons 'server (cadr t)))) (caddr t))))))
 mark-teeth)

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
(let ((rs (map (lambda (o) (cons #f (cdr o))) restore-results)))
  (display (format "request replay: the restore runs' named traces: ~a traces, ~a arrivals, ~a lookups, ~a heads, ~a peer steps\n"
                   (length restore-results) (total rs 0) (total rs 1) (total rs 2) (total rs 3))))
(for-each
 (lambda (d)
   (display (format "request replay: ~a, the traces with a restore: ~a traces, ~a arrivals, ~a lookups, ~a heads, ~a peer steps, in ~a ms\n"
                    (car d) (cadr d) (total (cadddr d) 0) (total (cadddr d) 1) (total (cadddr d) 2) (total (cadddr d) 3)
                    (caddr d))))
 restore-depth-results)
(display (format "request replay: ~a real restores (restore!, of a backup backup! took as the run started), ~a of them in a replay\n"
                 (rig-restores g) (vector-ref restores-done 0)))
(display (format "request replay: in ~a ms\n" (- (real-time) started)))

(attempt (lambda () (close-rig! g)))

(test-end "request-replay")

(exit (suite-exit-status runner))

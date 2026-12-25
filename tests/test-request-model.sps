#!r6rs
;;; The request model's suite: slice 10's layer 1, the plan's "The protocol,
;;; modelled and verified". (request-model) is explored whole, its server
;;; deciding by the real functions from src/, its client the reference
;;; client of (request-client): rules 1 to 9, L2, G1 to G6, C3. Pure: no
;;; file, no SQLite. It runs:
;;;
;;;   clauses    the model's server and client, step by step
;;;   reach      every sequence the plan, both reviews and the client's
;;;              check describe is reachable within the bounds
;;;              (explore-find)
;;;   right      the contract holds, S1 to S5, R1 and the final check, with
;;;              no cycle, scenario by scenario: the client keeping every
;;;              request (two copies in flight), and free to give one up
;;;              (one copy: see the bounds); the suite prints the worlds
;;;   rule 9     C1's sequence ends never; without C1's widening it stays
;;;              unknown; a server before this slice breaks nothing (L2)
;;;   named      (request-traces)'s named traces: a shortest is the
;;;              explorer's own, and each, replayed from the start, breaks
;;;              what it is held to break: rule 9's and L2's variants, the
;;;              plan's V1 to V7 (V5 below), this suite's own two, the two
;;;              limits
;;;   variants   V5, and C3's rule dropped: what they break (nothing)
;;;   new        one fault for each property in each new scenario (move,
;;;              two nodes): which property each breaks
;;;   export     each named trace's export, written as JSON and read back,
;;;              is the trace held
;;;   purge      the client trashes A, then purges it (trash-purge): the
;;;              steps clause by clause; the contract holds, keeping every
;;;              request, free to give one up, and across the upgrade; a
;;;              server that puts no ID on a purge's row (v6-purge) breaks
;;;              S2 (the review of task 10-6)
;;;   pipelining a replace sent while its node's create is pending, its
;;;              If-Match guessed (the client's pipeline flag): its 404 and
;;;              412 are not final, and the contract holds; judged as
;;;              before (seen-at-belief) S2 breaks; given up, the guessed
;;;              replace lands blind, a limit (the review's finding 2)
;;;   upgrade    a server before this slice, then the new build on the same
;;;              data: the step, the covered rule's flag, covered bits and
;;;              probe clause by clause; the five scenarios explored with
;;;              the covered rule, keeping every request and free to give
;;;              one up; the first-send-only variant (4(i)); a successor
;;;              and rule 9 across the upgrade (4(ii)); the final check's
;;;              bite on an uncovered request and a covered one (4(iii));
;;;              the export's additions (node_revision, the new steps, the
;;;              wrong client's request_id_reused, the files)
;;;
;;; The properties are (request-model)'s: S1 to S5, R1 (rule 1: a copy is
;;; applied or replayed, never refused as reused), S2k (rule 3's limit, run
;;; alone), S1o (S1 with the old build's changes counted, a limit, run
;;; alone) and the final check. S5 reads: a final belief needs the echo, or
;;; the lookup's own answer (its unknown_request or its 200).
;;;
;;; Everything that can raise is computed under `attempt`, and a raise comes
;;; out as a value the expectation never is.
(import (rnrs)
        (srfi :64)
        (techo-testing)
        (explore)
        (request-client)
        (request-model)
        (request-traces)
        (only (jsonparse easy) json->string string->json)
        (only (chezscheme) real-time))

(define runner (test-runner-simple))
(test-runner-current runner)

;; attempt : (-> A) -> (U A (List 'raised String))
(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

(define (s+ . xs) (apply string-append xs))

(define started (real-time))

;; The worlds the explorations that held explored, for the report.
(define worlds (make-eq-hashtable))
(define (count! n) (hashtable-update! worlds 'total (lambda (k) (+ k n)) 0))

;; split : String String -> (Listof String)
(define (split s sep)
  (let ((n (string-length s)) (k (string-length sep)))
    (let loop ((i 0) (from 0) (acc '()))
      (cond ((> (+ i k) n) (reverse (cons (substring s from n) acc)))
            ((string=? (substring s i (+ i k)) sep)
             (loop (+ i k) (+ i k) (cons (substring s from i) acc)))
            (else (loop (+ i 1) from acc))))))

;; property-of : String -> Symbol     "S2: ..." -> S2
(define (property-of seg)
  (let loop ((i 0))
    (cond ((= i (string-length seg)) (string->symbol seg))
          ((char=? (string-ref seg i) #\:) (string->symbol (substring seg 0 i)))
          (else (loop (+ i 1))))))

(define (properties-of msg) (map property-of (split msg " | ")))

;; verdict : Result -> Any
;; (ok) for a world space that holds, counted; (violated props trace) for
;; a violation, the properties it names; anything else as it is.
(define (verdict r)
  (cond ((and (pair? r) (eq? (car r) 'ok)) (count! (cadr r)) '(ok))
        ((and (pair? r) (eq? (car r) 'violated)) (list 'violated (properties-of (cadr r)) (caddr r)))
        (else r)))

;; explored : Scenario Settings -> Any
(define (explored sc settings)
  (attempt (lambda () (verdict (model-explore (model-config sc settings))))))

;; replayed : Config (Listof Label) -> Any
;; The properties broken at the world TRACE leads to from the start: the
;; invariant's, and final when no step is left there and the final check
;; fails; or where the replay found no such step.
(define (replayed c trace)
  (attempt
   (lambda ()
     (let ((r (model-replay c trace)))
       (if (eq? (car r) 'world)
           (let* ((w (cadr r)) (inv (model-invariant c w))
                  (fin (and (null? (model-next c w)) (model-final c w))))
             (append (if inv (properties-of inv) '()) (if fin (properties-of fin) '())))
           r)))))

;; end-world : Config (Listof Label) -> World
(define (end-world c trace)
  (let ((r (model-replay c trace))) (if (eq? (car r) 'world) (cadr r) (raise r))))

;;; Picks on a world, for the reachability tests

(define (answers w id)
  (let ((e (client-entry (world-client w) id))) (if e (entry-answers e) '())))
(define (answered? w id kind . code)
  (exists (lambda (a) (and (eq? (car a) kind) (or (null? code) (eq? (cadr a) (car code)))))
          (answers w id)))
(define (in-flight? w id kind)
  (exists (lambda (i) (and (eq? (car i) 'answer) (eq? (cadr i) id) (eq? (car (caddr i)) kind)))
          (world-wire w)))
(define (made w id) (filter (lambda (r) (eq? (list-ref r 7) id)) (server-changes (world-server w))))
(define (given-up? w id) (let ((e (client-entry (world-client w) id))) (and e (entry-given-up? e))))
(define (request w id) (let ((e (client-entry (world-client w) id))) (and e (entry-request e))))
(define (node w sym) (assq sym (server-nodes (world-server w))))
(define (peer-after? w id)
  (let ((mine (made w id)))
    (and (pair? mine)
         (exists (lambda (r) (and (eq? (list-ref r 7) 'peer) (> (car r) (car (car mine)))))
                 (server-changes (world-server w))))))
(define (belief-of c w id)
  (let ((e (client-entry (world-client w) id)))
    (client-belief (config-ref c 'flags) (world-client w) e)))

;; reach : Scenario Settings (World -> Boolean) -> Any
;; found when a world PICK is true of is reachable from the start.
(define (reach sc settings pick)
  (attempt
   (lambda ()
     (let* ((c (model-config sc settings))
            (r (explore-find (model-start c) (lambda (w) (model-next c w)) pick model-hash)))
       (if (eq? (car r) 'found) 'found r)))))

(test-begin "request-model")

;;; The model's own clauses: its server, by the real functions

(define replace-cfg (model-config scenario-replace '()))

(test-equal "clause: the start: x1 frozen and nothing on the wire"
  '(1 ())
  (attempt (lambda ()
             (let ((w (model-start replace-cfg)))
               (list (length (client-entries (world-client w))) (world-wire w))))))

(test-equal "clause: a copy that applies makes one change row, revision 2, x1 stamped on it, answered with the echo"
  '(((answer x1 (applied 2 #t) 3)) (3 A "update" 2 #f #f x1 x1 #f))
  (attempt (lambda ()
             (let ((w (end-world replace-cfg '((send x1) (arrive x1)))))
               (list (world-wire w) (car (server-changes (world-server w))))))))

(test-equal "clause: a second copy is replayed at that revision, and changes nothing"
  '(((answer x1 (applied 2 #t) 3) (answer x1 (replay 2 #t) 3)) 3)
  (attempt (lambda ()
             (let ((w (end-world replace-cfg '((send x1) (send x1) (arrive x1) (arrive x1)))))
               (list (world-wire w) (length (server-changes (world-server w))))))))

(test-equal "clause: after a peer's write, x1 is a 412 with the echo; a server before this slice answers it with none and keeps no ID"
  '((answer x1 (refused precondition_failed #t) 3) (answer x1 (refused precondition_failed #f) 3))
  (attempt (lambda ()
             (map (lambda (c) (car (world-wire (end-world c '((peer write A) (send x1) (arrive x1))))))
                  (list replace-cfg (model-config scenario-replace '((server . v2))))))))

(test-equal "clause: a server before this slice applies a copy and puts no ID on its row"
  '(3 A "update" 2 #f #f #f x1 #f)
  (attempt (lambda ()
             (car (server-changes
                   (world-server (end-world (model-config scenario-replace '((server . v2)))
                                            '((send x1) (arrive x1)))))))))

(test-equal "clause: a create under a trashed P is refused invalid_parent, and after the untrash the same request applies"
  '((applied 1 #t) (refused invalid_parent #t))
  (attempt (lambda ()
             (answers (end-world (model-config scenario-create '())
                                 '((peer trash P) (send x1) (arrive x1) (deliver x1 (refused invalid_parent #t))
                                   (peer untrash P) (send x1) (arrive x1) (deliver x1 (applied 1 #t))))
                      'x1))))

(test-equal "clause: a move is refused would_loop while P1 is under A, and invalid_parent while P1 is trashed"
  '((answer x1 (refused would_loop #t) 4) (answer x1 (refused invalid_parent #t) 4))
  (attempt (lambda ()
             (map (lambda (act) (car (world-wire (end-world (model-config scenario-move '())
                                                            (list act '(send x1) '(arrive x1))))))
                  '((peer move P1 A) (peer trash P1))))))

(test-equal "clause: a move that applies puts A under P1 at revision 2, its content kept"
  '(A 2 active P1 (a0) "project")
  (attempt (lambda () (node (end-world (model-config scenario-move '()) '((send x1) (arrive x1))) 'A))))

(test-equal "clause: the client sends again only once the server has changed since an answer it holds"
  '(#f #t)
  (attempt (lambda ()
             (let* ((c (model-config scenario-create '()))
                    (trace '((peer trash P) (send x1) (arrive x1) (deliver x1 (refused invalid_parent #t)))))
               (list (and (assoc '(send x1) (model-next c (end-world c trace))) #t)
                     (and (assoc '(send x1) (model-next c (end-world c (append trace '((peer untrash P))))))
                          #t))))))

(test-equal "clause: beliefs: an echoed 412 or 404 is never, one with no echo unknown, an echoed wrong_state never, an applied answer landed with or without the echo, an echoed request_id_reused never (G1)"
  '(never unknown never unknown never (landed 2) (landed 2) never)
  (attempt (lambda ()
             (let* ((c (world-client (model-start replace-cfg)))
                    (belief (lambda (a) (let ((c2 (client-receive '() c 'x1 a)))
                                          (client-belief '() c2 (client-entry c2 'x1))))))
               (map belief '((refused precondition_failed #t) (refused precondition_failed #f)
                             (refused not_found #t) (refused not_found #f)
                             (refused wrong_state #t) (applied 2 #t) (applied 2 #f)
                             (refused request_id_reused #t)))))))

(test-equal "clause: a node's wrong_state is never only with the echo; any other 409 is unknown; a link's wrong_state is unknown, as an end can leave the trash"
  '(never unknown unknown unknown unknown)
  (attempt (lambda ()
             (let* ((c (world-client (model-start replace-cfg)))
                    (l (world-client (model-start (model-config scenario-link '()))))
                    (belief (lambda (c a) (let ((c2 (client-receive '() c 'x1 a)))
                                            (client-belief '() c2 (client-entry c2 'x1))))))
               (list (belief c '(refused wrong_state #t)) (belief c '(refused wrong_state #f))
                     (belief c '(refused invalid_parent #t)) (belief c '(refused has_children #t))
                     (belief l '(refused wrong_state #t)))))))

(test-equal "reach: a replace merged onto a trashed node is refused wrong_state and believed never, and no property breaks; its late copy, the node untrashed, is a 412"
  '(never () (refused precondition_failed #t))
  (attempt (lambda ()
             (let* ((to-refusal '((peer trash A) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t))
                                  (merge x1 x2) (send x2) (send x2) (arrive x2) (deliver x2 (refused wrong_state #t))))
                    (c (world-client (end-world replace-cfg to-refusal)))
                    (late (append to-refusal '((peer untrash A) (arrive x2)))))
               (list (client-belief '() c (client-entry c 'x2))
                     (replayed replace-cfg late)
                     (caddr (assq 'answer (world-wire (end-world replace-cfg late)))))))))

(test-equal "a link's wrong_state taken as final (final-link-wrong-state): S2 breaks, the end back from the trash"
  'S2
  (let ((r (explored scenario-link '((flags . (final-link-wrong-state)) (properties . (S2))))))
    (if (and (pair? r) (eq? (car r) 'violated)) (car (cadr r)) r)))

(test-equal "clause: a link's 200 that found it, and an unlink's 404, are kept with the echo, unknown without (G2, G3, L2)"
  '(kept unknown kept unknown)
  (attempt (lambda ()
             (let* ((c0 (world-client (model-start (model-config scenario-link '()))))
                    (belief (lambda (c a) (let ((c2 (client-receive '() c 'x1 a)))
                                            (client-belief '() c2 (client-entry c2 'x1)))))
                    (unlink (client-start (client-views c0) '((unlink A "related" P)) 'x1)))
               (list (belief c0 '(kept #f #t)) (belief c0 '(kept #f #f))
                     (belief unlink '(refused not_found #t)) (belief unlink '(refused not_found #f)))))))

(test-equal "clause: rule 9: a lookup's own 404 is never only once what the client knew showed the precondition passed"
  '(unknown never)
  (attempt (lambda ()
             (let* ((c (world-client (model-start replace-cfg)))
                    (c (client-give-up c 'x1 #f))
                    (belief (lambda (c) (let ((c2 (client-lookup-answer '() c 'x1 '(unknown unknown_request))))
                                          (client-belief '() c2 (client-entry c2 'x1))))))
               (list (belief c) (belief (client-read c 'A '(2 (a0 p1) active #f))))))))

(test-equal "clause: the lookup's 200 is landed; a 404 from a server with no such route is nothing"
  '((landed 1) unknown)
  (attempt (lambda ()
             (let* ((c (client-give-up (world-client (model-start (model-config scenario-create '()))) 'x1 #f))
                    (belief (lambda (a) (let ((c2 (client-lookup-answer '() c 'x1 a)))
                                          (client-belief '() c2 (client-entry c2 'x1))))))
               (map belief '((found 1) (unknown not_found)))))))

(test-equal "clause: C3: the child's create is frozen at once, and sent only once the parent's is final"
  '((x1 x2) (x1) (x2))
  (attempt (lambda ()
             (let* ((c (model-config scenario-two-nodes '()))
                    (w (end-world c '((next x2))))
                    (w2 (end-world c '((next x2) (send x1) (arrive x1) (deliver x1 (applied 1 #t))))))
               (list (map (lambda (e) (request-id (entry-request e))) (client-entries (world-client w)))
                     (client-would-send '() (world-client w))
                     (client-would-send '() (world-client w2)))))))

;;; A purge by the client (the review of task 10-6): the model's client
;;; purged nothing, so a purge's stamp was held by no layer

(define purge-cfg (model-config scenario-trash-purge '()))

(test-equal "clause: x1, a trash, applies at revision 2; x2, the purge frozen after it at 2, applies: A purged at 3, answered with no revision, x2 on its row; x2's second copy is replayed at 3"
  '((A 3 purged #f () "note") (3 A "trash" 2 #f #f x1 x1 #f) (4 A "purge" 3 #f #f x2 x2 #f)
    ((answer x2 (applied #f #t) 4) (answer x2 (replay 3 #t) 4)))
  (attempt (lambda ()
             (let ((w (end-world purge-cfg '((send x1) (arrive x1) (deliver x1 (applied 2 #t)) (next x2)
                                             (send x2) (arrive x2) (send x2) (arrive x2)))))
               (list (node w 'A) (cadr (server-changes (world-server w))) (car (server-changes (world-server w)))
                     (world-wire w))))))

(test-equal "clause: the client's view after its trash lands is A trashed at 2; after its purge lands, by a replay too, A gone"
  '((A 2 (a0) trashed #t #f) (A gone () #f #t #f) (A gone () #f #t #f))
  (attempt (lambda ()
             (let* ((trace '((send x1) (arrive x1) (deliver x1 (applied 2 #t)) (next x2) (send x2) (arrive x2)
                             (send x2) (arrive x2)))
                    (view (lambda (more) (client-view (world-client (end-world purge-cfg (append trace more))) 'A))))
               (list (view '()) (view '((deliver x2 (applied #f #t)))) (view '((deliver x2 (replay 3 #t)))))))))

(test-equal "clause: a purge's 404 for a node the client has seen, echoed, is never; a trash's 412, echoed, is never and merged as a trash at the head"
  '(never never (trash 2 ()))
  (attempt (lambda ()
             (let* ((w (end-world purge-cfg '((send x1) (arrive x1) (deliver x1 (applied 2 #t)) (next x2))))
                    (c (world-client w))
                    (c404 (client-receive '() c 'x2 '(refused not_found #t)))
                    (w412 (end-world purge-cfg '((peer write A) (send x1) (arrive x1)
                                                 (deliver x1 (refused precondition_failed #t)) (merge x1 x2))))
                    (r (request w412 'x2)))
               (list (client-belief '() c404 (client-entry c404 'x2)) (belief-of purge-cfg w412 'x1)
                     (list (request-operation r) (request-pre r) (request-carries r)))))))

;;; Reach: every sequence the plan, the reviews and the client's check describe

(test-equal "reach: K7's sequence on this slice's server: x1 lands, its answer is lost, a peer writes after it, and x1 sent again is replayed, not a 412"
  'found
  (reach scenario-replace '()
         (lambda (w) (and (answered? w 'x1 'replay) (not (answered? w 'x1 'applied)) (peer-after? w 'x1)))))

(test-equal "reach: the client's F1: x1 refused invalid_parent and given up, x2 a new create, x1's copy lands, x2 answered 412"
  'found
  (reach scenario-create '((flags . (give-up)) (copies . 1))
         (lambda (w) (and (answered? w 'x1 'refused 'invalid_parent) (given-up? w 'x1) (pair? (made w 'x1))
                          (answered? w 'x2 'refused 'precondition_failed)))))

(test-equal "reach: L1 under rule 9: x2's 412, the head read, x1 found by the lookup, and the merge lands carrying x2 alone"
  'found
  (reach scenario-create '((flags . (give-up)) (copies . 1))
         (lambda (w) (and (given-up? w 'x1) (answered? w 'x1 'found) (pair? (made w 'x3))
                          (equal? (list-ref (request w 'x3) 5) '(x2))))))

(test-equal "reach: C2: a move refused for another node's sake, given up for another parent with the same If-Match, its first copy lands late"
  'found
  (reach scenario-move '((flags . (give-up)) (copies . 1))
         (lambda (w) (and (or (answered? w 'x1 'refused 'would_loop) (answered? w 'x1 'refused 'invalid_parent))
                          (given-up? w 'x1) (pair? (made w 'x1))
                          (request w 'x2) (eq? (list-ref (request w 'x2) 7) 'P2)
                          (equal? (list-ref (request w 'x2) 3) 1)))))

(test-equal "reach: C2 under rule 9: the late move is found, and the merge moves A to P2 knowing it"
  'found
  (reach scenario-move '((flags . (give-up)) (copies . 1))
         (lambda (w) (and (given-up? w 'x1) (answered? w 'x1 'found) (pair? (made w 'x3))
                          (eq? (cadddr (node w 'A)) 'P2)))))

(test-equal "reach: C3: two requests unresolved on two nodes at once, and both land"
  'found
  (reach scenario-two-nodes '()
         (lambda (w) (and (pair? (made w 'x1)) (pair? (made w 'x2))))))

(test-equal "reach: C1: the peer makes A and purges it, a given-up create is settled never by the lookup"
  'found
  (reach scenario-create-purged '((flags . (give-up)) (copies . 1))
         (lambda (w) (and (given-up? w 'x1) (answered? w 'x1 'unknown 'unknown_request)
                          (eq? (caddr (node w 'A)) 'purged)
                          (eq? (client-belief '(give-up) (world-client w) (client-entry (world-client w) 'x1))
                               'never)))))

(test-equal "reach: the client's F2 (rule 3): a link's PUT answered kept, and a late copy of it makes the link"
  'found
  (reach scenario-link '() (lambda (w) (and (answered? w 'x1 'kept) (pair? (made w 'x1))))))

(test-equal "reach: the client's F3: a refusal and an applied answer for one ID, the refusal first"
  'found
  (reach scenario-create '() (lambda (w) (and (answered? w 'x1 'refused) (in-flight? w 'x1 'applied)))))

(test-equal "reach: the client's F3: the same, the applied answer first"
  'found
  (reach scenario-create '() (lambda (w) (and (answered? w 'x1 'applied) (in-flight? w 'x1 'refused)))))

(test-equal "reach: a purge's replay: x1 replayed after A was purged"
  'found
  (reach scenario-replace '() (lambda (w) (and (answered? w 'x1 'replay) (eq? (caddr (node w 'A)) 'purged)))))

(test-equal "reach: two copies of one write: one applies and one replays"
  'found
  (reach scenario-replace '() (lambda (w) (and (answered? w 'x1 'applied) (answered? w 'x1 'replay)))))

(test-equal "reach: a refusal is not remembered: x1 refused invalid_parent, then the same request applies"
  'found
  (reach scenario-create '() (lambda (w) (and (answered? w 'x1 'refused 'invalid_parent) (answered? w 'x1 'applied)))))

(test-equal "reach: a node's own 404 for a node the client has seen: A purged, x1 answered not_found"
  'found
  (reach scenario-replace '() (lambda (w) (answered? w 'x1 'refused 'not_found))))

(test-equal "reach: the client restarts with an answer in flight, and learns of its write by a replay"
  'found
  (reach scenario-replace '()
         (lambda (w) (and (= 0 (list-ref (world-budgets w) 2)) (answered? w 'x1 'replay)
                          (not (answered? w 'x1 'applied))))))

(test-equal "reach: rule 4: a 412, then the merge lands"
  'found
  (reach scenario-replace '() (lambda (w) (and (answered? w 'x1 'refused 'precondition_failed) (pair? (made w 'x2))))))

(test-equal "reach: G5: a request given up before any answer, its copy in flight, lands, and rule 9 finds it"
  'found
  (reach scenario-replace '((flags . (give-up)) (copies . 1))
         (lambda (w) (and (given-up? w 'x1) (null? (filter (lambda (a) (memq (car a) '(applied replay refused)))
                                                           (answers w 'x1)))
                          (pair? (made w 'x1)) (answered? w 'x1 'found)))))

(test-equal "reach: a link's replay after its source moved on (P7: no revision compared)"
  'found
  (reach scenario-link '()
         (lambda (w) (and (answered? w 'x1 'replay) (pair? (made w 'x1))
                          (> (cadr (node w 'A)) (list-ref (car (made w 'x1)) 3))))))

(test-equal "reach: the next write is based on a landing learned from a replay alone, and lands"
  'found
  (reach scenario-replace-twice '()
         (lambda (w) (and (answered? w 'x1 'replay) (not (answered? w 'x1 'applied))
                          (pair? (made w 'x2))
                          (= (list-ref (car (made w 'x2)) 3) (+ 1 (list-ref (car (made w 'x1)) 3)))))))

;;; Right: the contract holds

(define all-scenarios
  (list scenario-replace scenario-replace-twice scenario-create scenario-link scenario-move
        scenario-create-purged scenario-two-nodes scenario-trash-purge scenario-create-replace))

(for-each
 (lambda (sc)
   (test-equal (s+ "right: " (scenario-name sc) ", the client keeping every request: S1 to S5, R1 and the final check hold in every world, with no cycle")
     '(ok)
     (explored sc '())))
 all-scenarios)

(for-each
 (lambda (sc)
   (test-equal (s+ "right: " (scenario-name sc) ", the user free to give one request up, one copy in flight: every property holds, with no cycle")
     '(ok)
     (explored sc '((flags . (give-up)) (copies . 1)))))
 all-scenarios)

(for-each
 (lambda (sc)
   (test-equal (s+ "right: " (scenario-name sc) ", a server before this slice: L2 leaves no false belief")
     '(ok)
     (explored sc '((server . v2)))))
 (list scenario-replace scenario-create))

(test-equal "V6 on a purge: a server that puts no ID on a purge's row breaks S2: the purge's second copy is applied again, a 404, and taken never"
  '(violated (S2) ((send x1) (arrive x1) (deliver x1 (applied 2 #t)) (next x2) (send x2) (arrive x2) (send x2)
                   (arrive x2) (deliver x2 (refused not_found #t))))
  (explored scenario-trash-purge '((server . v6-purge))))

;;; Rule 9: C1

(define c1(find (lambda (n) (string=? (substring (named-name n) 0 3) "C1:")) named-traces))

(test-equal "C1: a given-up create of a node the peer made and purged: the head reads 404, the lookup unknown_request, and x1 ends never"
  '(never #f)
  (attempt (lambda ()
             (let* ((c (named-config c1)) (w (end-world c (named-trace c1))))
               (list (belief-of c w 'x1) (head-view (world-server w) 'A))))))

(test-equal "C1: by rule 9's first wording, a head that shows the node, x1 stays unknown for ever"
  'unknown
  (attempt (lambda ()
             (let* ((c (model-config scenario-create-purged '((flags . (give-up rule9-head-only)))))
                    (w (end-world c (named-trace c1))))
               (belief-of c w 'x1)))))

;;; The named traces: each shortest the explorer's own; each breaks what it should

(for-each
 (lambda (n)
   (when (eq? (named-kind n) 'shortest)
     (test-equal (s+ (named-name n) ": violated, with its shortest trace")
       (list 'violated (named-expect n) (named-trace n))
       (attempt (lambda () (verdict (model-explore (named-config n)))))))
   (test-equal (s+ (named-name n) ": its trace, replayed from the start, breaks "
                   (if (null? (named-expect n)) "nothing" "it"))
     (named-expect n)
     (replayed (named-config n) (named-trace n))))
 named-traces)

;;; Variants: V5, and C3's rule dropped

(test-equal "V5, a given-up ID sent again, before rule 9: its shortest violation is no rule 9's own"
  (list 'violated '(S3)
        (named-trace (find (lambda (n) (string=? (named-name n) "no rule 9: the shortest")) named-traces)))
  (explored scenario-create '((flags . (give-up resend-given-up no-rule-9)))))

(test-equal "V5 under rule 9: a given-up ID sent again breaks nothing the properties see (one copy)"
  '(ok)
  (explored scenario-create '((flags . (give-up resend-given-up)) (copies . 1))))

(test-equal "C3's rule dropped, a child's create sent before its parent's is final: nothing breaks (a 409, not final, then the create)"
  '(ok)
  (explored scenario-two-nodes '((flags . (no-dependency)))))

;;; New scenarios: one fault for each property

(for-each
 (lambda (case)
   (test-equal (s+ "new: " (car case) ": " (symbol->string (caddr case)) " breaks")
     (caddr case)
     (let ((r (explored (scenario-of-name (car case)) (cadr case))))
       (if (and (pair? r) (eq? (car r) 'violated) (memq (caddr case) (cadr r))) (caddr case) r))))
 '(("move" ((server . v6-wrong)) S1)
   ("move" ((server . v1)) S2)
   ("move" ((flags . (give-up no-rule-9))) S3)
   ("move" ((server . v2) (flags . (trust-412)) (properties . (S5))) S5)
   ("move" ((server . v4)) final)
   ("two-nodes" ((server . v6-wrong) (properties . (S1))) S1)
   ("two-nodes" ((server . v1)) S2)
   ("two-nodes" ((flags . (give-up no-rule-9))) S3)
   ("two-nodes" ((server . v1) (properties . (S4))) S4)
   ("two-nodes" ((server . v2) (flags . (trust-412)) (properties . (S5))) S5)
   ("two-nodes" ((server . v4)) final)))

;;; The export: each named trace, written and read back, is the trace held

(for-each
 (lambda (n)
   (test-equal (s+ "export: " (named-name n) ": its steps, written as JSON and read back, are its labels")
     (named-trace n)
     (attempt (lambda ()
                (steps->labels (string->json (json->string (list->vector (trace-steps (named-config n) (named-trace n))))))))))
 named-traces)

(test-equal "export: every file named is one the script can make, and the named traces' files hold every named trace, slice 11's restore runs' too"
  (+ (length named-traces) (length restore-traces))
  (attempt (lambda ()
             (apply + (map (lambda (name)
                             (if (string=? (substring name 0 (min 6 (string-length name))) "depth-")
                                 0
                                 (let ((runs (cdr (assoc "runs" (export-file name)))))
                                   (apply + (map (lambda (r) (vector-length (cdr (assoc "traces" r))))
                                                 (vector->list runs))))))
                           export-names)))))

;;; The end's changes: which ID is on which change, so a wrong stamp shows

;; end-changes : String String -> (Listof (List Natural String String Natural (U String 'null)))
;; The end's changes of the trace NAMEd in FILE: seq, node, op, revision, request.
(define (end-changes file name)
  (let* ((runs (vector->list (cdr (assoc "runs" (export-file file)))))
         (traces (apply append (map (lambda (r) (vector->list (cdr (assoc "traces" r)))) runs)))
         (t (find (lambda (t) (string=? (cdr (assoc "name" t)) name)) traces)))
    (map (lambda (c) (map (lambda (k) (cdr (assoc k c))) '("seq" "node" "op" "revision" "request")))
         (vector->list (cdr (assoc "changes" (cdr (assoc "end" t))))))))

(test-equal "export: the end's changes, oldest first: V6's stamp is on the row before the write's own"
  '((1 "P" "create" 1 null) (2 "A" "create" 1 "x1") (3 "A" "update" 2 null))
  (attempt (lambda () (end-changes "v6" "V6: the stamp on the row before"))))

(test-equal "export: the end's changes: a right server's create and replace each have their ID on their own row"
  '((1 "P" "create" 1 null) (2 "A" "create" 1 "x1") (3 "A" "update" 2 "x3"))
  (attempt (lambda () (end-changes "rule-9" "no rule 9: the shortest"))))

;;; The upgrade, and the covered rule

(define upgrade-cfg (model-config scenario-replace '((mode . old) (upgrades . 1))))
(define (contract-of w) (client-contract (world-client w)))
(define (uncovered-of w id) (let ((e (client-entry (world-client w) id))) (and e (entry-uncovered e))))

(test-equal "clause: the old build applies x1 without the echo and puts no ID on its row; the upgrade keeps the row as it was, and x1 sent again is an echoed 412"
  '(new (3 A "update" 2 #f #f #f x1 #f)
        ((answer x1 (applied 2 #f) 3) (answer x1 (refused precondition_failed #t) 4)))
  (attempt (lambda ()
             (let ((w (end-world upgrade-cfg '((send x1) (arrive x1) (upgrade) (send x1) (arrive x1)))))
               (list (world-mode w) (car (server-changes (world-server w))) (world-wire w))))))

(test-equal "clause: the send bound: a request answered on the old build may be sent again once it is upgraded, as after any change"
  '(#f #t)
  (attempt (lambda ()
             (let ((trace '((peer write A) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #f)))))
               (list (and (assoc '(send x1) (model-next upgrade-cfg (end-world upgrade-cfg trace))) #t)
                     (and (assoc '(send x1) (model-next upgrade-cfg (end-world upgrade-cfg (append trace '((upgrade))))))
                          #t))))))

(test-equal "clause: the client starts with the flag set on a new build, fresh on an old one"
  '(set fresh)
  (attempt (lambda () (map (lambda (c) (contract-of (model-start c))) (list replace-cfg upgrade-cfg)))))

(test-equal "clause: the flag: cleared by a write's answer without the echo, set by one with it, and by the lookup's unknown_request or 200; the lookup's plain not_found leaves it"
  '(clear set set set clear)
  (attempt (lambda ()
             (let* ((c (world-client (model-start replace-cfg)))
                    (clear (client-receive '() c 'x1 '(applied 2 #f)))
                    (g (client-give-up clear 'x1 #f)))
               (list (client-contract clear)
                     (client-contract (client-receive '() clear 'x1 '(refused precondition_failed #t)))
                     (client-contract (client-lookup-answer '() g 'x1 '(unknown unknown_request)))
                     (client-contract (client-lookup-answer '() g 'x1 '(found 2)))
                     (client-contract (client-lookup-answer '() g 'x1 '(unknown not_found))))))))

(test-equal "clause: a copy sent while the flag is not set makes its request uncovered for life, the flag set after or not; one sent while it is set does not; a fresh flag is clear after the first send"
  '((#f set) (#t clear) (#t set))
  (attempt (lambda ()
             (let* ((fresh (world-client (model-start upgrade-cfg)))
                    (sent-fresh (client-sent '() fresh 'x1)))
               (map (lambda (c) (list (entry-uncovered (client-entry c 'x1)) (client-contract c)))
                    (list (client-sent '() (world-client (model-start replace-cfg)) 'x1)
                          sent-fresh
                          (client-sent '() (client-receive '() sent-fresh 'x1 '(refused precondition_failed #t))
                                       'x1)))))))

(test-equal "clause: an uncovered request's echoed 412 and 404 are not final, nor its lookup's unknown_request after the head, nor an unlink's echoed 404; its applied answer and its replay are"
  '(unknown unknown (landed 2) (landed 2) unknown unknown)
  (attempt (lambda ()
             (let* ((u (client-sent '() (world-client (model-start upgrade-cfg)) 'x1))
                    (belief (lambda (c a) (let ((c2 (client-receive '() c 'x1 a)))
                                            (client-belief '() c2 (client-entry c2 'x1)))))
                    (g (client-read (client-give-up u 'x1 #f) 'A '(2 (a0 x1) active #f)))
                    (looked (client-lookup-answer '() g 'x1 '(unknown unknown_request)))
                    (unlink (client-sent '() (client-start (client-views u) '((unlink A "related" P)) 'x1 'fresh) 'x1)))
               (list (belief u '(refused precondition_failed #t)) (belief u '(refused not_found #t))
                     (belief u '(applied 2 #f)) (belief u '(replay 2 #t))
                     (client-belief '() looked (client-entry looked 'x1))
                     (belief unlink '(refused not_found #t)))))))

(test-equal "clause: no-covered-rule, the client before it: no flag kept, nothing uncovered, an echoed 412 final"
  '(fresh #f never)
  (attempt (lambda ()
             (let* ((f '(no-covered-rule))
                    (c (client-sent f (world-client (model-start upgrade-cfg)) 'x1))
                    (c2 (client-receive f c 'x1 '(refused precondition_failed #t))))
               (list (client-contract c) (entry-uncovered (client-entry c 'x1))
                     (client-belief f c2 (client-entry c2 'x1)))))))

(test-equal "clause: review: an uncovered request holding an echoed 412 or an echoed wrong_state is in review; holding another 409 alone, or covered, it is not"
  '(#t #t #f #f)
  (attempt (lambda ()
             (let* ((u (client-sent '() (world-client (model-start upgrade-cfg)) 'x1))
                    (cov (client-sent '() (world-client (model-start replace-cfg)) 'x1))
                    (review (lambda (c a) (let ((c2 (client-receive '() c 'x1 a)))
                                            (client-review? '() c2 (client-entry c2 'x1))))))
               (list (review u '(refused precondition_failed #t)) (review u '(refused wrong_state #t))
                     (review u '(refused invalid_parent #t))
                     (review cov '(refused precondition_failed #t)))))))

(test-equal "clause: the probe: offered while the flag is fresh, not once a copy is sent, nor to the client before the rule; its unknown_request sets the flag, a plain not_found leaves it fresh"
  '(#t #f #f set fresh)
  (attempt (lambda ()
             (let ((fresh (world-client (model-start upgrade-cfg))))
               (list (client-may-probe? '() fresh) (client-may-probe? '() (client-sent '() fresh 'x1))
                     (client-may-probe? '(no-covered-rule) fresh)
                     (client-contract (client-probe '() fresh '(unknown unknown_request)))
                     (client-contract (client-probe '() fresh '(unknown not_found))))))))

(test-equal "clause: the probe is a step only where it tells something: none on the old build, (probe (unknown unknown_request)) on the new"
  '(#f #t)
  (attempt (lambda ()
             (let ((probe? (lambda (w) (exists (lambda (p) (eq? (caar p) 'probe)) (model-next upgrade-cfg w)))))
               (list (probe? (model-start upgrade-cfg))
                     (and (assoc '(probe (unknown unknown_request))
                                 (model-next upgrade-cfg (end-world upgrade-cfg '((upgrade)))))
                          #t))))))

(test-equal "clause: the flag and the covered bits are durable: a restart keeps them"
  '(#t clear #t)
  (attempt (lambda ()
             (let* ((before (end-world upgrade-cfg '((send x1) (arrive x1))))
                    (after (end-world upgrade-cfg '((send x1) (arrive x1) (restart)))))
               (list (uncovered-of after 'x1) (contract-of after)
                     (equal? (world-client before) (world-client after)))))))

;;; The upgrade: the covered rule holds

(define upgrade-scenarios
  (list scenario-replace scenario-create scenario-create-purged scenario-move scenario-link))

;; kept-settings : Scenario -> Settings
;; An old build at the start and one upgrade, the client keeping every
;; request: two copies in flight, but on the link, one (its two requests'
;; two copies across an upgrade are 1,123,395 worlds, 47 s; two copies
;; across the upgrade are explored in the other four).
(define (kept-settings sc)
  (append '((mode . old) (upgrades . 1)) (if (eq? sc scenario-link) '((copies . 1)) '())))

(define give-up-settings '((mode . old) (upgrades . 1) (flags . (give-up)) (copies . 1)))

(for-each
 (lambda (sc)
   (test-equal (s+ "upgrade: " (scenario-name sc) ", the old build then the new, the client keeping every request: S1 to S5, R1 and the final check hold, with no cycle")
     '(ok)
     (explored sc (kept-settings sc))))
 upgrade-scenarios)

(for-each
 (lambda (sc)
   (test-equal (s+ "upgrade: " (scenario-name sc) ", the user free to give one request up, one copy in flight: every property holds, with no cycle")
     '(ok)
     (explored sc give-up-settings)))
 upgrade-scenarios)

(test-equal "upgrade: trash-purge, the old build then the new, the user free to give one request up, one copy in flight: every property holds, with no cycle"
  '(ok)
  (explored scenario-trash-purge give-up-settings))

(for-each
 (lambda (sc)
   (test-equal (s+ "upgrade, 4(i): " (scenario-name sc) ", covered when the flag was set at the first send alone: holds too, as no build goes back")
     '(ok)
     (explored sc '((mode . old) (upgrades . 1) (flags . (covered-first-send))))))
 (list scenario-replace scenario-create scenario-create-purged scenario-move))

;; Finding F (layer 3, seeds 90, 137, 153): a merge must also drop an intent
;; that a landed merge or successor of its request carried, not only one
;; whose own request landed. Three IDs hide it: the shortest trace needs a
;; fourth, for the merge after a given-up merge landed.
(for-each
 (lambda (sc)
   (test-equal (s+ "four IDs: " (scenario-name sc) ", the user free to give one request up, one copy in flight: every property holds; a merge carries no intent that a landed request of the client's on the node carried")
     '(ok)
     (explored sc '((flags . (give-up)) (ids . 4) (copies . 1)))))
 (list scenario-replace scenario-replace-twice))

;; A create with one give-up never uses a fourth ID: it explores the same
;; 8,820 worlds as with three (the review of task 10-6). With two give-ups
;; the fourth is used (185,572 worlds with three IDs, 443,712 with four),
;; and a merge without finding F's fix breaks S3 there in 12 steps.
(test-equal "four IDs: create, the user free to give two requests up, one copy in flight: every property holds; a merge carries no intent that a landed request of the client's on the node carried"
  '(ok)
  (explored scenario-create '((flags . (give-up)) (ids . 4) (copies . 1) (give-ups . 2))))

(define (review? c w id)
  (let ((e (client-entry (world-client w) id)))
    (and e (client-review? (config-ref c 'flags) (world-client w) e))))

(define give-up-cfg (model-config scenario-replace give-up-settings))

(test-equal "reach, 4(ii): x1 sent to the old build lands and is given up; x2, sent once the flag is set, is covered and its 412 final; x1's lookup unknown_request is not, so the merge waits"
  'found
  (reach scenario-replace give-up-settings
         (lambda (w) (and (given-up? w 'x1) (uncovered-of w 'x1) (pair? (made w 'x1))
                          (request w 'x2) (not (uncovered-of w 'x2))
                          (eq? (belief-of give-up-cfg w 'x2) 'never)
                          (answered? w 'x1 'unknown 'unknown_request)
                          (eq? (belief-of give-up-cfg w 'x1) 'unknown)))))

(test-equal "reach, 4(ii): x1 sent to the old build lands and is given up; a successor sent before the flag is set is uncovered too, and its echoed 412 leaves it in review"
  'found
  (reach scenario-replace give-up-settings
         (lambda (w) (and (given-up? w 'x1) (uncovered-of w 'x1) (pair? (made w 'x1))
                          (uncovered-of w 'x2) (review? give-up-cfg w 'x2)))))

(test-equal "reach, 4(iii): a world with no step left where a request is in review: uncovered, holding an echoed 412"
  'found
  (let ((c (model-config scenario-replace (kept-settings scenario-replace))))
    (reach scenario-replace (kept-settings scenario-replace)
           (lambda (w) (and (review? c w 'x1) (answered? w 'x1 'refused 'precondition_failed)
                            (null? (model-next c w)))))))

(test-equal "reach, 4(iii): a world with no step left where x1, covered by the probe, is resolved never by its echoed 412"
  'found
  (let ((c (model-config scenario-replace (kept-settings scenario-replace))))
    (reach scenario-replace (kept-settings scenario-replace)
           (lambda (w) (and (not (uncovered-of w 'x1)) (answered? w 'x1 'refused 'precondition_failed)
                            (eq? (belief-of c w 'x1) 'never) (null? (model-next c w)))))))

(test-equal "4(iii): the final check bites on an uncovered request: a client that sends again only on a change it can see leaves x1 with an unechoed 412, not in review"
  '(violated (final) ((peer write A) (peer write A) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #f))
                      (upgrade)))
  (explored scenario-replace '((mode . old) (upgrades . 1) (upgrade-seen . #f))))

(test-equal "4(iii): and on a covered one: a new build that remembers a refusal (V4) breaks the final check across the upgrade"
  '(violated (final) ((upgrade) (peer trash P) (send x1) (arrive x1) (deliver x1 (refused invalid_parent #t))
                      (peer untrash P) (send x1) (arrive x1) (deliver x1 (refused invalid_parent #t))))
  (explored scenario-create '((mode . old) (upgrades . 1) (server . v4))))

;; S1's "twice" and the final check's "landed" now leave out the changes a
;; server without the contract made (outside). Held from the other side: a
;; new build that stamps nothing is no such server, and is still caught.
(test-equal "scope: S1's \"changed the server twice\" still counts a new build's changes: one that stamps nothing (v6-none) makes a link twice"
  '(violated (S1) ((send x1) (arrive x1) (peer unlink A "related" P) (send x1) (arrive x1)))
  (explored scenario-link '((server . v6-none) (properties . (S1)))))

(test-equal "scope: the final check's \"landed, and the client never learned it\" still counts a new build's changes"
  '(violated (final) ((send x1) (arrive x1) (lose x1 (applied #f #t)) (peer unlink A "related" P) (peer trash P)
                      (send x1) (arrive x1) (deliver x1 (refused wrong_state #t))))
  (explored scenario-link '((server . v6-none) (properties . ()))))

;;; Pipelining (the review of task 10-6, finding 2): a replace sent before
;;; its node's create is answered, its If-Match 1 guessed. The guide: its
;;; 404 and its 412 are then not final; final, with the echo, only "when
;;; your If-Match was a revision the server gave you"

(define pipe-cfg (model-config scenario-create-replace '((flags . (pipeline)))))
(define pipe-start '((peer trash P) (send x1) (arrive x1) (deliver x1 (refused invalid_parent #t)) (peer untrash P)))

(test-equal "clause: pipelining: x1 pending, the pipelining client freezes the replace x2 at If-Match 1, guessed, on A as x1 would make it; the reference client freezes nothing"
  '((x2 put A 1 #t (1 (x1) active P)) #f)
  (attempt (lambda ()
             (let ((w (end-world pipe-cfg (append pipe-start '((next x2)))))
                   (ref (model-config scenario-create-replace '())))
               (list (let ((r (request w 'x2)))
                       (list (request-id r) (request-operation r) (request-node r) (request-pre r)
                             (request-guessed? r) (request-assumed r)))
                     (and (assoc '(next x2) (model-next ref (end-world ref pipe-start))) #t))))))

(test-equal "clause: a guessed If-Match: its echoed 404, the node seen, its echoed 412 and its echoed wrong_state are unknown; the same answers to a request on a revision the server gave are never"
  '(unknown unknown unknown never never never)
  (attempt (lambda ()
             (let* ((w (end-world pipe-cfg (append pipe-start '((next x2) (send x1) (arrive x1)
                                                                 (deliver x1 (applied 1 #t))))))
                    (c (world-client w))
                    (given (client-start (client-views c) '((put-update A)) 'x2))
                    (belief (lambda (c a) (let ((c2 (client-receive '(pipeline) c 'x2 a)))
                                            (client-belief '(pipeline) c2 (client-entry c2 'x2))))))
               (list (belief c '(refused not_found #t)) (belief c '(refused precondition_failed #t))
                     (belief c '(refused wrong_state #t))
                     (belief given '(refused not_found #t)) (belief given '(refused precondition_failed #t))
                     (belief given '(refused wrong_state #t)))))))

(test-equal "right: create-replace, a pipelining client keeping every request: S1 to S5, R1 and the final check hold, with no cycle"
  '(ok)
  (explored scenario-create-replace '((flags . (pipeline)))))

(test-equal "pipelining, the 404 judged by whether the node was seen when the belief is formed (seen-at-belief): S2 breaks"
  '(violated (S2) ((peer trash P) (send x1) (arrive x1) (deliver x1 (refused invalid_parent #t)) (peer untrash P)
                   (send x1) (next x2) (send x2) (arrive x2) (arrive x1) (deliver x1 (applied 1 #t)) (send x2)
                   (arrive x2) (deliver x2 (refused not_found #t))))
  (explored scenario-create-replace '((flags . (pipeline seen-at-belief)))))

(test-equal "limit: a pipelining client free to give its create up: the guessed replace lands on the successor's node blind (S3), as the guide's \"do not send a write to a node before its create is answered\" warns"
  '(violated (S3) ((peer trash P) (send x1) (arrive x1) (deliver x1 (refused invalid_parent #t)) (peer untrash P)
                   (next x2) (send x2) (give-up x1 x3) (send x3) (arrive x3) (arrive x2)))
  (explored scenario-create-replace '((flags . (pipeline give-up)) (copies . 1))))

;;; The export's additions

;; steps-of : Config (Listof Label) -> (Listof Object)
(define (steps-of c trace) (trace-steps c trace))
;; prefix? : String String -> Boolean
(define (prefix? p s) (and (<= (string-length p) (string-length s)) (string=? p (substring s 0 (string-length p)))))
(define (field o k) (let ((p (assoc k o))) (if p (cdr p) 'absent)))

(test-equal "export: a replay's answer shows its node's revision when the server made it, delivered after a peer's write or not, and null once the node is purged; no other answer has it"
  '((replay 2) (replay 2) (replay null) (applied absent))
  (attempt (lambda ()
             (let* ((s1 (steps-of replace-cfg '((send x1) (send x1) (arrive x1) (arrive x1) (peer write A)
                                                (deliver x1 (replay 2 #t)))))
                    (s2 (steps-of replace-cfg '((send x1) (send x1) (arrive x1) (peer trash A) (peer purge A)
                                                (arrive x1)))))
               (map (lambda (o) (let ((a (field o "answer"))) (list (string->symbol (field a "kind")) (field a "node_revision"))))
                    (list (list-ref s1 3) (list-ref s1 5) (list-ref s2 5) (list-ref s1 2)))))))

(test-equal "export: a found lookup shows the node's revision now"
  '(found 2 3)
  (attempt (lambda ()
             (let ((a (field (list-ref (steps-of (model-config scenario-replace '((flags . (give-up))))
                                                 '((send x1) (arrive x1) (give-up x1) (peer write A)
                                                   (ask x1 (found 2))))
                                       4)
                             "answer")))
               (list (string->symbol (field a "kind")) (field a "revision") (field a "node_revision"))))))

(test-equal "export: the upgrade's and the probe's steps, and the run's mode and the client's flag at the start"
  '((("step" . "upgrade")) (("step" . "probe") ("answer" ("kind" . "unknown") ("status" . 404) ("code" . "unknown_request") ("revision" . null)))
    "old" "fresh")
  (attempt (lambda ()
             (let* ((runs (vector->list (cdr (assoc "runs" (export-file "upgrade")))))
                    (t (find (lambda (t) (prefix? "the covered rule: the probe" (cdr (assoc "name" t))))
                             (apply append (map (lambda (r) (vector->list (cdr (assoc "traces" r)))) runs))))
                    (r (find (lambda (r) (memq t (vector->list (cdr (assoc "traces" r))))) runs))
                    (steps (vector->list (cdr (assoc "steps" t)))))
               (list (car steps) (cadr steps) (cdr (assoc "mode" r)) (cdr (assoc "contract" r)))))))

(test-equal "export: each wrong client's trace ends with its copy refused 409 request_id_reused, with the echo"
  '((409 "request_id_reused" #t) (409 "request_id_reused" #t))
  (attempt (lambda ()
             (map (lambda (t)
                    (let ((a (cdr (assoc "answer" (car (reverse (vector->list (cdr (assoc "steps" t)))))))))
                      (list (cdr (assoc "status" a)) (cdr (assoc "code" a)) (cdr (assoc "echo" a)))))
                  (vector->list (cdr (assoc "traces" (vector-ref (cdr (assoc "runs" (export-file "reused"))) 0))))))))

;; depth-traces : String -> (Listof Object)     the traces of a depth run's file
(define (depth-traces file)
  (vector->list (cdr (assoc "traces" (vector-ref (cdr (assoc "runs" (export-file file))) 0)))))

;; steps-where : (Listof Object) (Object -> Boolean) -> Natural
;; How many steps of TRACES PICK is true of.
(define (steps-where traces pick)
  (apply + (map (lambda (t) (length (filter pick (vector->list (cdr (assoc "steps" t)))))) traces)))

(define (member-of o k) (let ((p (assoc k o))) (and p (cdr p))))

(test-equal "export: the end's links: in the link run, some trace ends with a link and some with none; a link is source, type, target"
  '(#t #t ("source" "type" "target"))
  (attempt (lambda ()
             (let* ((ends (map (lambda (t) (vector->list (cdr (assoc "links" (cdr (assoc "end" t))))))
                               (depth-traces "depth-link")))
                    (made (filter pair? ends)))
               (list (pair? made) (pair? (filter null? ends)) (and (pair? made) (map car (caar made))))))))

(test-equal "export: the trash-then-purge run: a client's purge that applies is a 204 with no revision, and some copy is replayed"
  '(#t #t)
  (attempt (lambda ()
             (let ((ts (depth-traces "depth-trash-purge")))
               (list (> (steps-where ts (lambda (s)
                                          (let ((a (member-of s "answer")))
                                            (and (equal? (member-of s "step") "arrive") a
                                                 (equal? (member-of a "status") 204)
                                                 (eq? (member-of a "revision") 'null)))))
                        0)
                     (> (steps-where ts (lambda (s)
                                          (let ((a (member-of s "answer")))
                                            (and (equal? (member-of s "step") "arrive") a
                                                 (equal? (member-of a "kind") "replay")))))
                        0))))))

(test-equal "export: the early-write run: some request is frozen with its If-Match guessed, at 1; another run's start requests are not guessed"
  '(#t (("guessed" . #f)))
  (attempt (lambda ()
             (let ((ts (depth-traces "depth-create-replace")))
               (list (> (steps-where ts (lambda (s)
                                          (let ((r (member-of s "request")))
                                            (and (pair? r) (eq? (member-of r "guessed") #t)
                                                 (equal? (member-of r "if_match") 1)))))
                        0)
                     (map (lambda (r) (assoc "guessed" r))
                          (vector->list (cdr (assoc "requests" (cdr (assoc "start" (vector-ref (cdr (assoc "runs" (export-file "depth-replace-twice"))) 0))))))))))))

(test-equal "export: the files: the nine depth runs', then the named traces' twelve; then slice 11's restore runs' six (tests/test-request-mark.sps holds them)"
  '("depth-replace" "depth-replace-twice" "depth-create" "depth-link" "depth-move" "depth-create-purged"
    "depth-two-nodes" "depth-trash-purge" "depth-create-replace" "rule-9" "l2" "v1" "v2" "v3" "v4" "v6" "v7" "own" "limits" "upgrade" "reused"
    "depth-restore-replace" "depth-restore-create" "depth-restore-link" "restore-hole" "restore-clients" "restore-limits")
  export-names)

(display (s+ "request model: " (number->string (hashtable-ref worlds 'total 0))
             " distinct worlds explored in the runs that hold, "
             (number->string (- (real-time) started)) " ms in all\n"))

(test-end "request-model")

(exit (suite-exit-status runner))

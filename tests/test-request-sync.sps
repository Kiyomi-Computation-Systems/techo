#!r6rs
;;; The request sync suite: slice 10's layer 3 (the plan's "The protocol,
;;; modelled and verified"). The reference client of (request-client),
;;; its own decision functions, not a copy, drives the real routes
;;; (make-app inside wrap-server on a real SQLite file behind the test
;;; doorway, (request-rig)), at random and seeded, as
;;; tests/test-feed-sync.sps drives the feed: a second device of the same
;;; account writes between the client's requests, answers are dropped,
;;; copies are sent two and three at a time and arrive in any order, the
;;; client restarts, and the user gives requests up, which rule 9 settles
;;; (the head read, then the lookup).
;;;
;;;   a run      a seed picks a scenario: one of (request-model)'s seven,
;;;              or mixed, six nodes and eight intents at once; its
;;;              budgets: the peer's writes, losses, restarts, give-ups,
;;;              copies in flight; and a weight for each kind of step, so
;;;              that some seeds favour the races the others rarely reach
;;;              (swarm testing). Each step is drawn from those the model
;;;              would offer (model-next's, the server the real one): a
;;;              copy arrives (the request sent then, with its ID); an
;;;              answer is delivered or lost; a copy is dropped; the client
;;;              restarts, every answer in flight lost; the peer writes at
;;;              the head; the client sends, or sends again while it holds
;;;              no answer judged since the last change; gives a request
;;;              up, with or without a successor; reads a head and asks the
;;;              lookup (rule 9), where that changes what it knows; merges
;;;              (rule 4); freezes its script's next intent. It ends when
;;;              no step is left: the wire empty, nothing to send
;;;   the oracle the file, read with SQL, and the harness's own record of
;;;              which change row each step made (the model's ghosts: the
;;;              maker and the blindness)
;;;   it holds   per seed:
;;;              (a)  every final belief is true of the change rows, at the
;;;                   end: landed at r, a row carries its ID at r (a link's:
;;;                   a row carries it); never, no row carries it. And (a')
;;;                   of the harness's record after every step, as the
;;;                   model's S2 holds in every world: landed at r, the
;;;                   request made a row at r; never, it made none. A false
;;;                   belief that a later answer corrects is false all the
;;;                   same: the client acts on it
;;;              (b)  every ID is on at most one change row, and no request
;;;                   made two
;;;              (c)  no blind write: a client's write that applied replaced
;;;                   the node as its request took it to be and carried no
;;;                   intent the node held, by (request-model)'s blindness,
;;;                   judged on the real head just before; and a merge that
;;;                   landed knew every change the client's own requests had
;;;                   made on its node when it was frozen
;;;              (d)  a true copy is never answered request_id_reused
;;;              (e)  each row a request made carries its ID, and no other
;;;                   row carries one; every answer is one the contract
;;;                   names (no 400, no 500)
;;;   finding F  the reference client broke (c) by itself, outside the
;;;              model's bounds (four IDs): its merge dropped a carried
;;;              intent only when the request that intent marks was
;;;              believed landed, so it carried again an intent that a
;;;              merge or a successor of that request landed. Fixed in the
;;;              client (carried-landed?). That breakage is still told
;;;              apart from the rest of (c): a test of its own holds that
;;;              no seed of the fixed list meets it, as the model holds
;;;              it with four IDs
;;;   teeth      planted faults, each broken by some seed of the fixed
;;;              list: a server before this slice (the ID dropped on the
;;;              way in, no echo, no lookup route) against a client that
;;;              trusts a 412 without the echo, where the reference client
;;;              holds; a server that keeps no ID; a client without rule
;;;              9; a client that takes a 409 as final. A client that
;;;              judges the lookup's 404 by a head read after it (the
;;;              model breaks it in 7 steps) is broken by none of 2,000
;;;              seeds: its race is too narrow for these runs
;;;
;;; Seeds: TECHO_REQUEST_SYNC_TRIALS (default 500) runs from
;;; TECHO_REQUEST_SYNC_SEED (default 1); TRIALS=1 SEED=k runs seed k alone.
;;; The tests over the fixed list, 1 to 500 (finding F, what the runs met,
;;; the teeth), run only when the seeds cover it.
;;; Set them inside the container (traps.md). A failing seed prints its
;;; seed, its scenario, what broke and its trace. Its file is
;;; build/test-request-sync/<unique>/sync.db. Everything that can raise is
;;; computed under `attempt`.
(import (rnrs)
        (srfi :64)
        (only (chezscheme) real-time format getenv)
        (techo-testing)
        (request-client)
        (request-model)
        (request-rig)
        (only (techo doorway) tx-execute!)
        (only (http-support) answer-status answer-json))

(define runner (test-runner-simple))
(test-runner-current runner)

;; A failing test shows what it expected and what it saw: a failing seed,
;; what broke, and its trace.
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

(define (env-number name default)
  (let* ((s (getenv name)) (n (and s (string->number s))))
    (if (and n (integer? n) (> n 0)) n default)))

(define trials (env-number "TECHO_REQUEST_SYNC_TRIALS" 500))
(define first-seed (env-number "TECHO_REQUEST_SYNC_SEED" 1))

(define g (attempt (lambda () (open-rig "test-request-sync" "sync.db"))))

(test-begin "request-sync")

;;; Helpers

(define (from-to a b) (if (> a b) '() (cons a (from-to (+ a 1) b))))
(define (take* xs n) (if (or (null? xs) (= n 0)) '() (cons (car xs) (take* (cdr xs) (- n 1)))))
(define (count-if p xs) (length (filter p xs)))

;; distinct : (Listof A) -> (Listof A)     each once, first seen first
(define (distinct xs)
  (let loop ((xs xs) (acc '()))
    (cond ((null? xs) (reverse acc))
          ((member (car xs) acc) (loop (cdr xs) acc))
          (else (loop (cdr xs) (cons (car xs) acc))))))

;; remove-one : A (Listof A) -> (Listof A)     one copy of X removed
(define (remove-one x xs)
  (cond ((null? xs) '()) ((equal? x (car xs)) (cdr xs)) (else (cons (car xs) (remove-one x (cdr xs))))))

;;; Randomness: xorshift32, seeded, as the feed's sync suite has it. Every
;;; draw is sequenced by a let*: Chez's order of arguments is unspecified.

(define mask32 #xFFFFFFFF)
(define (xorshift32 x)
  (let* ((x (bitwise-and mask32 (bitwise-xor x (bitwise-arithmetic-shift-left x 13))))
         (x (bitwise-xor x (bitwise-arithmetic-shift-right x 17)))
         (x (bitwise-and mask32 (bitwise-xor x (bitwise-arithmetic-shift-left x 5)))))
    x))
(define (make-rng seed)
  (let ((x (let ((s (bitwise-and mask32 (+ (* (+ seed 1) 2654435761) 12345)))) (if (= s 0) 1 s))))
    (for-each (lambda (i) (set! x (xorshift32 x))) (from-to 1 8))
    (lambda () (set! x (xorshift32 x)) x)))
(define (below rng n) (mod (rng) n))

;; shuffle : Rng (Listof A) -> (Listof A)
(define (shuffle rng xs)
  (let loop ((xs xs) (acc '()))
    (if (null? xs)
        acc
        (let ((x (list-ref xs (below rng (length xs)))))
          (loop (remove-one x xs) (cons x acc))))))

;; Option = (List Natural Label (-> Void))     a weight, what it does, and doing it

;; pick : Rng (Listof Option) -> Option
(define (pick rng options)
  (let loop ((r (below rng (apply + (map car options)))) (os options))
    (if (< r (caar os)) (car os) (loop (- r (caar os)) (cdr os)))))

;;; The scenarios: (request-model)'s seven, and mixed

;; mixed: A, a Note holding a0, and B, a Note holding b0; P, P1 and P2,
;; Projects; C, a Note not made. The client replaces A twice, links A to P
;; and unlinks them, moves B under P1 (else P2), creates C under P and
;; replaces B and C: requests on four nodes unresolved at once. The peer
;; writes A, B and C, trashes and untrashes P, P1 and A, links and unlinks
;; A and P, makes C at the top level, purges A.
(define scenario-mixed
  (let ((node (lambda (sym rev content kind) (list sym rev (and rev 'active) #f content kind)))
        (row (lambda (seq sym) (list seq sym "create" 1 #f #f #f 'start #f)))
        (view (lambda (sym rev content) (list sym rev content (and rev 'active) (and rev #t) #f))))
    (list "mixed"
          (list (list (node 'A 1 '(a0) "note") (node 'P 1 '() "project") (node 'P1 1 '() "project")
                      (node 'P2 1 '() "project") (node 'C #f '() "note") (node 'B 1 '(b0) "note"))
                '()
                (list (row 5 'B) (row 4 'P2) (row 3 'P1) (row 2 'P) (row 1 'A))
                '())
          (list (view 'A 1 '(a0)) (view 'P 1 '()) (view 'P1 1 '()) (view 'P2 1 '()) (view 'C #f '())
                (view 'B 1 '(b0)))
          '((put-update A) (link A "related" P) (move B P1 P2) (put-create C P) (put-update B)
            (unlink A "related" P) (put-update A) (put-update C))
          '((write A) (write B) (write C) (trash P) (untrash P) (trash P1) (untrash P1) (trash A) (untrash A)
            (link A "related" P) (unlink A "related" P) (create C #f) (purge A))
          '())))

(define scenarios
  (list scenario-replace scenario-replace-twice scenario-create scenario-link scenario-move
        scenario-create-purged scenario-two-nodes scenario-mixed))

;; scenario-of-seed : Natural -> Scenario
;; Of ten seeds in a row, one for each of the model's seven and three for
;; mixed, the richest.
(define (scenario-of-seed seed)
  (let ((k (mod seed 10))) (if (< k 7) (list-ref scenarios k) scenario-mixed)))

;;; A run

;; Outcome: the seed, the scenario's name, the steps taken, what broke
;; ('() for nothing), the trace (each step and what the server said),
;; and the stats: an alist of counts.
(define-record-type outcome (fields seed scenario steps broke trace stats))

;; run : Natural Flags (Listof Symbol) (U 'all 'harness) -> Outcome
;; Seed SEED's run of the client with FLAGS (give-up always: the user may
;; give up while the budget lasts) against the real server, with FAULTS
;; planted: old-server (writes go without their ID, the lookup is a plain
;; 404 not_found: a server before this slice) and unstamp (every ID is
;; taken off the change rows after each arrival: a server that keeps
;; none). WHICH names the properties judged: all, or harness (a' alone:
;; what a client owes against a server without the contract).
(define (run seed flags faults which)
  (let* ((rng (make-rng seed))
         (sc (scenario-of-seed seed))
         (cfg (model-config sc '()))
         (w0 (model-start cfg))
         (s0 (world-server w0))
         (kind-of (lambda (sym) (list-ref (assq sym (server-nodes s0)) 5)))
         (syms (map car (server-nodes s0)))
         (a (new-account! g))
         (old? (and (memq 'old-server faults) #t))
         (unstamp? (and (memq 'unstamp faults) #t))
         (peer-budget (+ 2 (below rng 5)))
         (losses (below rng 4))
         (restarts (below rng 3))
         (give-ups (below rng 3))
         (copies (+ 1 (below rng 3)))
         ;; Each kind of step's weight, 1, 2, 4 or 8, drawn for the seed
         ;; (swarm testing: a race the even weights rarely reach, some
         ;; seeds' weights favour). A loop: Chez's map is not in order.
         (weights (let loop ((ks '(arrive deliver lose drop restart peer send give-up successor read ask merge next))
                             (acc '()))
                    (if (null? ks)
                        acc
                        (let ((x (list-ref '(1 2 4 8) (below rng 4))))
                          (loop (cdr ks) (cons (cons (car ks) x) acc)))))))
    (define (w kind) (cdr (assq kind weights)))
    (define wire '())                    ; (copy x) and (answer x answer epoch)
    (define c (world-client w0))
    (define judged '())                  ; (x . epoch): the latest epoch an answer received for x was judged at
    (define epoch 0)                     ; the account's newest seq
    (define made '())                    ; (seq maker blind rev): who made each change row, S3's verdict, its revision
    (define ghost '())                   ; (new . ids): a merge's, the client's own changes it did not know of
    (define reused '())                  ; a copy answered request_id_reused
    (define faulty '())                  ; an answer the contract does not name
    (define trace '())
    (define stats '())
    (define marks 0)
    (define (note! x) (set! trace (cons x trace)))
    (define (bump! name) (set! stats (let ((p (assq name stats)))
                                       (if p
                                           (map (lambda (q) (if (eq? (car q) name) (cons name (+ (cdr q) 1)) q)) stats)
                                           (cons (cons name 1) stats)))))
    (define (newest!) (set! epoch (real-newest g a)))
    (define (request-of x) (entry-request (client-entry c x)))
    (define (new-id) (string->symbol (string-append "x" (number->string (+ 1 (length (client-entries c)))))))
    (define (outstanding x) (count-if (lambda (i) (eq? (cadr i) x)) wire))
    (define (judged-of x) (cond ((assq x judged) => cdr) (else -1)))
    (define (judge! x e)
      (set! judged (cons (cons x (max e (judged-of x))) (filter (lambda (p) (not (eq? (car p) x))) judged))))
    ;; head-of : Symbol Header -> (U Head #f)
    ;; GET of the node by AUTH; a status the contract does not name is
    ;; recorded as a fault, and read as no head.
    (define (head-of sym auth)
      (let ((h (real->head a (send-head g a auth sym))))
        (if (and (pair? h) (eq? (car h) 'fault))
            (begin (set! faulty (cons (list 'head sym h) faulty)) #f)
            h)))
    ;; record-made! : Natural Natural Any (U String #f) -> Void
    ;; Rows FROM+1 .. TO made by MAKER, each with its revision as the file
    ;; holds it.
    (define (record-made! from to maker blind)
      (when (> (- to from) 1)
        (set! faulty (cons (list 'more-than-one-row maker (- to from)) faulty)))
      (let ((rows (if (> to from) (real-changes g a) '())))
        (let loop ((s (+ from 1)))
          (when (<= s to)
            (set! made (cons (list s maker blind (list-ref (find (lambda (r) (= (car r) s)) rows) 3)) made))
            (loop (+ s 1))))))
    ;; early : (Listof Any)
    ;; (a') as the model's S2 has it, in every world: after each step, a
    ;; final belief that the harness's record of what each request made
    ;; does not bear out. Each once.
    (define early '())
    (define (check-beliefs!)
      (for-each (lambda (e)
                  (let* ((x (request-id (entry-request e))) (b (client-belief flags c e))
                         (rows (map (lambda (m) (list (car m) (cadddr m))) (filter (lambda (m) (eq? (cadr m) x)) made)))
                         (bad (cond ((and (pair? b) (not (and (pair? rows) (or (not (cadr b)) (assv-rev (cadr b) rows)))))
                                     (list 'a2 x 'believed b 'made rows))
                                    ((and (eq? b 'never) (pair? rows)) (list 'a2 x 'believed 'never 'made rows))
                                    (else #f))))
                    (when (and bad (not (member bad early)))
                      (set! early (cons bad early)))))
                (client-entries c)))
    (define (assv-rev r rows) (exists (lambda (p) (= (cadr p) r)) rows))
    ;; fmarks : (Listof (Pair Symbol (Listof Symbol)))
    ;; For a request a merge or a give-up froze: the intents it carries
    ;; that another request of the client's on its node, believed landed
    ;; when it was frozen, carried too. The reference client's merge once
    ;; dropped an intent only when the request it marks was believed
    ;; landed, so it carried again an intent that a merge or a successor
    ;; of that request landed (finding F, outside the model's three IDs;
    ;; fixed, and held by its own test below).
    (define fmarks '())
    (define (mark-f! new)
      (let* ((r (request-of new))
             (held (apply append
                          (map (lambda (e)
                                 (let ((q (entry-request e)))
                                   (if (and (eq? (request-node q) (request-node r)) (not (eq? (request-id q) new))
                                            (pair? (client-belief flags c e)))
                                       (request-carries q)
                                       '())))
                               (client-entries c))))
             (f (filter (lambda (m) (memq m held)) (request-carries r))))
        (unless (null? f) (set! fmarks (cons (cons new f) fmarks)))))
    ;; s3 : Request (U Head #f) -> (U String (List 'f String) #f)
    ;; S3's verdict on REQ, which just applied over BEFORE, the head the
    ;; peer read just before it: (request-model)'s blindness, on a server
    ;; of that one node. A write that took the node as it was and carried
    ;; an intent it held, that intent one of finding F's, is (f reason).
    (define (s3 req before)
      (let* ((node (request-node req))
             (n (if (pair? before)
                    (list node (car before) (caddr before) (cadddr before) (cadr before) (kind-of node))
                    (list node #f #f #f '() (kind-of node))))
             (v (blindness (list (list n) '() '() '()) req)))
        (if (and v (pair? before) (not (eq? (request-pre req) 'create)) (equal? (request-assumed req) before))
            (let ((dup (find (lambda (m) (memq m (cadr before))) (request-carries req)))
                  (f (cond ((assq (request-id req) fmarks) => cdr) (else '()))))
              (if (and dup (memq dup f)) (list 'f v) v))
            v)))
    ;; start! : -> Void
    ;; The scenario's start rows, by the peer, in seq order, each made by
    ;; the start.
    (define (start!)
      (for-each (lambda (row)
                  (let* ((sym (list-ref row 1)) (n (assq sym (server-nodes s0)))
                         (ans (send-peer g a (list 'create sym (list-ref n 3)) #f (list-ref n 4) kind-of)))
                    (unless (= (answer-status ans) 201)
                      (assertion-violation 'run "a start node was not made" sym (answer-status ans)))))
                (reverse (server-changes s0)))
      (newest!)
      (set! made (map (lambda (s) (list s 'start #f 1)) (from-to 1 epoch))))
    ;; The steps
    (define (arrive! item)
      (let* ((x (cadr item)) (req (request-of x))
             (before (and (memq (request-operation req) '(put move)) (not (eq? (request-pre req) 'create))
                          (head-of (request-node req) (acct-peer a))))
             (from epoch)
             (ans (send-request g a req kind-of (and (not old?) (cons "Techo-Request-Id" (rid-text x)))))
             (m (real->answer ans req x)))
        (set! wire (remove-one item wire))
        (newest!)
        (when (and unstamp? (> epoch from))
          (rig-write g (lambda (tx) (tx-execute! tx "UPDATE changes SET request = NULL WHERE owner = ? AND request IS NOT NULL"
                                                 (acct-owner a)))))
        (note! (list 'arrive x m))
        (bump! 'arrivals)
        (when (> epoch from)
          (record-made! from epoch x (and (memq (request-operation req) '(put move)) (s3 req before))))
        (cond ((eq? (car m) 'fault) (set! faulty (cons (list 'arrive x m) faulty)))
              (else
               (when (eq? (car m) 'replay) (bump! 'replays))
               (when (and (eq? (car m) 'refused) (eq? (cadr m) 'precondition_failed)) (bump! 'refused-412))
               (when (and (eq? (car m) 'refused) (memq (cadr m) '(invalid_parent would_loop wrong_state))) (bump! 'refused-409))
               (when (and (eq? (car m) 'refused) (eq? (cadr m) 'request_id_reused)) (set! reused (cons x reused)))
               (set! wire (cons (list 'answer x m epoch) wire))))))
    (define (peer! )
      (let loop ((acts (shuffle rng (scenario-peer sc))))
        (unless (null? acts)
          (let* ((act (car acts)) (sym (cadr act)) (head (head-of sym (acct-peer a)))
                 (mark (string->symbol (string-append "p" (number->string (+ marks 1)))))
                 (from epoch)
                 (ans (cond ((memq (car act) '(write move trash untrash archive unarchive purge))
                             (and head (send-peer g a act (car head) (append (cadr head) (list mark)) kind-of)))
                            ((eq? (car act) 'create) (send-peer g a act #f (list mark) kind-of))
                            (else (send-peer g a act #f '() kind-of)))))
            (if (and ans (memv (answer-status ans) '(200 201 204)))
                (begin (newest!)
                       (set! marks (+ marks 1))
                       (record-made! from epoch 'peer #f)
                       (note! (cons 'peer act))
                       (bump! 'peer))
                (loop (cdr acts)))))))
    (define (options)
      (let* ((items (distinct wire))
             (copies-on (filter (lambda (i) (eq? (car i) 'copy)) items))
             (answers-on (filter (lambda (i) (eq? (car i) 'answer)) items)))
        (append
         (map (lambda (i) (list (w 'arrive) (list 'arrive (cadr i)) (lambda () (arrive! i)))) copies-on)
         (apply append
                (map (lambda (i)
                       (cons (list (w 'deliver) (list 'deliver (cadr i))
                                   (lambda ()
                                     (set! wire (remove-one i wire))
                                     (set! c (client-receive flags c (cadr i) (caddr i)))
                                     (judge! (cadr i) (cadddr i))
                                     (note! (list 'deliver (cadr i) (caddr i)))))
                             (if (> losses 0)
                                 (list (list (w 'lose) (list 'lose (cadr i))
                                             (lambda ()
                                               (set! wire (remove-one i wire)) (set! losses (- losses 1))
                                               (note! (list 'lose (cadr i) (caddr i))) (bump! 'losses))))
                                 '())))
                     answers-on))
         (if (> losses 0)
             (map (lambda (i) (list (w 'drop) (list 'drop (cadr i))
                                    (lambda () (set! wire (remove-one i wire)) (set! losses (- losses 1))
                                            (note! (list 'drop (cadr i))) (bump! 'losses))))
                  copies-on)
             '())
         (if (and (> restarts 0) (pair? answers-on))
             (list (list (w 'restart) '(restart)
                         (lambda () (set! wire (filter (lambda (i) (eq? (car i) 'copy)) wire))
                                 (set! restarts (- restarts 1)) (note! '(restart)) (bump! 'restarts))))
             '())
         (if (> peer-budget 0)
             (list (list (w 'peer) '(peer) (lambda () (set! peer-budget (- peer-budget 1)) (peer!))))
             '())
         (map (lambda (x) (list (w 'send) (list 'send x)
                                (lambda () (set! wire (cons (list 'copy x) wire)) (set! c (client-sent flags c x))
                                        (note! (list 'send x)) (bump! 'sends))))
              (filter (lambda (x) (and (< (outstanding x) copies) (< (judged-of x) epoch)))
                      (client-would-send flags c)))
         (if (> give-ups 0)
             (apply append
                    (map (lambda (x)
                           (cons (list (w 'give-up) (list 'give-up x)
                                       (lambda () (set! c (client-give-up c x #f)) (set! give-ups (- give-ups 1))
                                               (note! (list 'give-up x)) (bump! 'give-ups)))
                                 (if (client-successor? (request-of x))
                                     (list (list (w 'successor) (list 'give-up x 'new)
                                                 (lambda ()
                                                   (let ((new (new-id)))
                                                     (set! c (client-give-up c x new)) (mark-f! new) (set! give-ups (- give-ups 1))
                                                     (note! (list 'give-up x new)) (bump! 'give-ups)))))
                                     '())))
                         (client-may-give-up flags c)))
             '())
         ;; rule 9: the head read, where it changes what the client knows
         (fold-right (lambda (node acc)
                       (let* ((h (head-of node (acct-client a))) (c2 (client-read c node h)))
                         (if (equal? c2 c)
                             acc
                             (cons (list (w 'read) (list 'read node)
                                         (lambda () (set! c c2) (note! (list 'read node h)) (bump! 'reads)))
                                   acc))))
                     '() (client-settling flags c))
         ;; rule 2: the lookup, where it changes what the client knows
         (fold-right (lambda (x acc)
                       (let* ((l (if old? '(unknown not_found) (real->lookup (send-lookup g a x))))
                              (c2 (if (eq? (car l) 'fault) c (client-lookup-answer flags c x l))))
                         (when (eq? (car l) 'fault) (set! faulty (cons (list 'ask x l) faulty)))
                         (if (equal? c2 c)
                             acc
                             (cons (list (w 'ask) (list 'ask x)
                                         (lambda () (set! c c2) (note! (list 'ask x l)) (bump! 'asks)))
                                   acc))))
                     '() (client-may-ask flags c))
         ;; rule 4: a merge on a live node
         (fold-right (lambda (x acc)
                       (let* ((node (request-node (request-of x))) (h (head-of node (acct-client a))))
                         (if h
                             (cons (list (w 'merge) (list 'merge x)
                                         (lambda ()
                                           (let* ((new (new-id))
                                                  (unknown (filter (lambda (id)
                                                                     (and (exists (lambda (m) (and (eq? (cadr m) id)
                                                                                                   (eq? (row-node m) node)))
                                                                                  made)
                                                                          (not (pair? (client-belief flags c (client-entry c id))))))
                                                                   (map (lambda (e) (request-id (entry-request e))) (client-entries c)))))
                                             (unless (null? unknown) (set! ghost (cons (cons new unknown) ghost)))
                                             (set! c (client-merge flags c x h new)) (mark-f! new)
                                             (note! (list 'merge x new h)) (bump! 'merges))))
                                   acc)
                             acc)))
                     '() (client-mergeable flags c))
         ;; the script's next intent
         (if (< (client-next c) (length (scenario-script sc)))
             (let ((open (real-live g a)))
               (if (client-may-next flags c (scenario-script sc) open)
                   (list (list (w 'next) '(next)
                               (lambda () (let ((new (new-id)))
                                            (set! c (client-next-intent c (scenario-script sc) new))
                                            (note! (list 'next new)) (bump! 'nexts)))))
                   '()))
             '()))))
    ;; row-node : Made -> Symbol     the node of the change row M records
    (define row-nodes '())
    (define (row-node m)
      (cond ((assv (car m) row-nodes) => cdr)
            (else (let ((n (cadr (find (lambda (r) (= (car r) (car m))) (real-changes g a)))))
                    (set! row-nodes (cons (cons (car m) n) row-nodes))
                    n))))
    (start!)
    (let loop ((steps 0))
      (let ((os (options)))
        (cond
         ((null? os)
          (let ((broke (let ((end (judge flags c (real-changes g a) made ghost reused faulty which)))
                         (append end (filter (lambda (v) (not (member v end))) (reverse early))))))
            (make-outcome seed (scenario-name sc) steps broke (reverse trace)
                          (append (beliefs flags c) stats))))
         ((>= steps 2000)
          (make-outcome seed (scenario-name sc) steps '((did-not-end)) (reverse trace) stats))
         (else
          (let ((o (pick rng os)))
            ((caddr o))
            (check-beliefs!)
            (loop (+ steps 1)))))))))

;; beliefs : Flags Client -> (Listof (Pair Symbol Natural))     how the client's requests ended
(define (beliefs flags c)
  (let ((bs (map (lambda (e) (let ((b (client-belief flags c e)))
                               (cond ((pair? b) 'landed)
                                     ((and (eq? b 'unknown) (client-review? flags c e)) 'review)
                                     (else b))))
                 (client-entries c))))
    (map (lambda (k) (cons k (count-if (lambda (b) (eq? b k)) bs))) '(landed never kept unknown review))))

;;; The properties

;; judge : Flags Client Rows Made Ghost (Listof Symbol) (Listof Any) Symbol -> (Listof Any)
;; What broke, (a) to (e), at the end of a run; ROWS the account's change
;; rows by seq, (seq node op revision type target id). Under WHICH harness,
;; (a') alone.
(define (judge flags c rows made ghost reused faulty which)
  (let* ((ids (map (lambda (e) (request-id (entry-request e))) (client-entries c)))
         (row-at (lambda (seq) (find (lambda (r) (= (car r) seq)) rows)))
         (carrying (lambda (x) (filter (lambda (r) (eq? (list-ref r 6) x)) rows)))
         (made-by (lambda (x) (filter (lambda (r) r)
                                      (map (lambda (m) (and (eq? (cadr m) x) (row-at (car m)))) made))))
         (true-of (lambda (b rs) (and (pair? rs) (or (not (cadr b)) (exists (lambda (r) (= (list-ref r 3) (cadr b))) rs)))))
         (a (apply append
                   (map (lambda (e)
                          (let* ((x (request-id (entry-request e))) (b (client-belief flags c e)))
                            (append
                             (if (eq? which 'all)
                                 (cond ((and (pair? b) (not (true-of b (carrying x))))
                                        (list (list 'a x 'believed b 'rows-carrying (carrying x))))
                                       ((and (eq? b 'never) (pair? (carrying x)))
                                        (list (list 'a x 'believed 'never 'rows-carrying (carrying x))))
                                       (else '()))
                                 '())
                             (cond ((and (pair? b) (not (true-of b (made-by x))))
                                    (list (list 'a2 x 'believed b 'rows-made (made-by x))))
                                   ((and (eq? b 'never) (pair? (made-by x)))
                                    (list (list 'a2 x 'believed 'never 'rows-made (made-by x))))
                                   (else '())))))
                        (client-entries c))))
         (b (if (eq? which 'all)
                (append
                 (filter (lambda (v) v)
                         (map (lambda (x) (and (> (length (carrying x)) 1) (list 'b x 'on-rows (carrying x))))
                              (distinct (filter (lambda (v) v) (map (lambda (r) (list-ref r 6)) rows)))))
                 (filter (lambda (v) v)
                         (map (lambda (x) (and (> (length (made-by x)) 1) (list 'b x 'made (made-by x)))) ids)))
                '()))
         (cc (if (eq? which 'all)
                 (append
                  (filter (lambda (v) v)
                          (map (lambda (m) (and (memq (cadr m) ids) (caddr m) (if (string? (caddr m)) (list 'c (caddr m)) (caddr m)))) made))
                  (filter (lambda (v) v)
                          (map (lambda (gh) (and (pair? (made-by (car gh)))
                                                 (list 'c (car gh) 'merged-not-knowing (cdr gh))))
                               ghost)))
                 '()))
         (d (if (eq? which 'all) (map (lambda (x) (list 'd x 'refused-reused)) reused) '()))
         (e (if (eq? which 'all)
                (append
                 (filter (lambda (v) v)
                         (map (lambda (m)
                                (let ((r (row-at (car m))))
                                  (and (memq (cadr m) ids) (not (and r (eq? (list-ref r 6) (cadr m))))
                                       (list 'e (cadr m) 'made r))))
                              made))
                 (filter (lambda (v) v)
                         (map (lambda (r)
                                (let ((m (assv (car r) made)))
                                  (and (list-ref r 6) (not (and m (eq? (cadr m) (list-ref r 6))))
                                       (list 'e 'row r 'made-by (and m (cadr m))))))
                              rows))
                 (map (lambda (f) (list 'e 'fault f)) faulty))
                '())))
    (append a b cc d e)))

;;; The runs

(define (seeds-from k n) (from-to k (+ k n -1)))
(define seeds (seeds-from first-seed trials))

;; run-all : (Natural -> Outcome) (Listof Natural) -> (Listof (U Outcome (List 'raised String)))
(define (run-all f seeds)
  (let loop ((ss seeds) (acc '()))
    (if (null? ss) (reverse acc) (loop (cdr ss) (cons (attempt (lambda () (f (car ss)))) acc)))))

;; broke : Outcome -> (Listof Any)
;; What a run broke but finding F, which is the reference client's own and
;; held by a test of its own below.
(define (broke o) (filter (lambda (b) (not (eq? (car b) 'f))) (outcome-broke o)))

;; failures : (Listof (U Outcome Raised)) -> (Listof Any)
;; Each run that broke something: its seed, scenario, what broke, trace.
(define (failures outs)
  (filter (lambda (v) v)
          (map (lambda (o)
                 (cond ((not (outcome? o)) o)
                       ((pair? (broke o))
                        (list 'seed (outcome-seed o) (outcome-scenario o) (broke o) 'trace (outcome-trace o)))
                       (else #f)))
               outs)))

;; first-caught : (Natural -> Outcome) (Listof Natural) -> (U (List Natural Scenario Broke) #f)
;; The first seed of SEEDS whose run breaks something: the fault's catch.
(define (first-caught f seeds)
  (let loop ((ss seeds))
    (if (null? ss)
        #f
        (let ((o (attempt (lambda () (f (car ss))))))
          (cond ((not (outcome? o)) (list (car ss) 'raised o))
                ((pair? (broke o)) (list (car ss) (outcome-scenario o) (take* (broke o) 2)))
                (else (loop (cdr ss))))))))

(define (total outs name)
  (apply + (map (lambda (o) (if (outcome? o) (cond ((assq name (outcome-stats o)) => cdr) (else 0)) 0)) outs)))

(define reference '(give-up))

;; fixed? : Boolean
;; Whether the seeds run cover the fixed list, 1 to 500: the tests that
;; hold over the list, what the runs met, finding F and the teeth, run
;; only then; a narrower run from the environment (one seed, say) prints
;; that they were skipped.
(define fixed-list (seeds-from 1 500))
(define fixed? (for-all (lambda (k) (memv k seeds)) fixed-list))

(define t-main (real-time))
(define main (run-all (lambda (k) (run k reference '() 'all)) seeds))
(define main-ms (- (real-time) t-main))

(test-equal "the reference client against the real routes, a peer writing, answers lost, copies twice and out of order, restarts, give-ups and rule 9: every seed holds (a) to (e)"
  '() (failures main))

;; finding F: the runs where the reference client broke S3 by finding F
;; alone, each its seed, scenario and trace.
(define finding-f
  (filter (lambda (o) (and (outcome? o) (null? (broke o)) (pair? (outcome-broke o)))) main))

(define t-teeth (real-time))

(define old-reference
  (if fixed? (run-all (lambda (k) (run k reference '(old-server) 'harness)) (take* fixed-list 100)) '()))

;; Each planted fault: its name and the first seed of the fixed list that
;; breaks it, with what broke.
(define teeth
  (if fixed?
      (list (list "a client that trusts a 412 without the echo, against a server before this slice"
                  (first-caught (lambda (k) (run k '(give-up trust-412) '(old-server) 'harness)) fixed-list))
            (list "a server that keeps no ID (every stamp taken off after each arrival)"
                  (first-caught (lambda (k) (run k reference '(unstamp) 'all)) fixed-list))
            (list "a client without rule 9"
                  (first-caught (lambda (k) (run k '(give-up no-rule-9) '() 'all)) fixed-list))
            (list "a client that takes a 409 as final"
                  (first-caught (lambda (k) (run k '(give-up final-409) '() 'all)) fixed-list)))
      '()))

(define teeth-ms (- (real-time) t-teeth))

(when fixed?
  (test-equal "finding F, fixed in the reference client: no seed of the fixed list has a merge carry again an intent that a merge or a successor of its own landed (S3; the model holds it with four IDs)"
    '()
    (map outcome-seed finding-f))

  (test-equal "the runs met: replays, echoed 412s, 409s, merges, give-ups settled by rule 9's reads and lookups, restarts, losses, peer writes; beliefs landed, never and kept; every scenario"
    '(#t #t #t #t #t #t #t #t #t #t #t #t #t #t)
    (list (> (total main 'replays) 300) (> (total main 'refused-412) 250) (> (total main 'refused-409) 200)
          (> (total main 'merges) 100) (> (total main 'give-ups) 200) (> (total main 'reads) 25) (> (total main 'asks) 300)
          (> (total main 'restarts) 100) (> (total main 'losses) 250) (> (total main 'peer) 800)
          (> (total main 'landed) 400) (> (total main 'never) 200) (> (total main 'kept) 20)
          (for-all (lambda (sc) (exists (lambda (o) (and (outcome? o) (equal? (outcome-scenario o) (scenario-name sc)))) main))
                   scenarios)))

  (test-equal "teeth, the control: against a server before this slice (no ID kept, no echo, no lookup route), the reference client's final beliefs are true (a'), on the first hundred seeds: it trusts no 412 or 404 without the echo"
    '() (failures old-reference))

  (for-each
   (lambda (t)
     (test-equal (string-append "teeth: " (car t) ": some seed of the fixed list breaks it")
       #t (let ((c (cadr t))) (and c (number? (car c)) (not (eq? (cadr c) 'raised))))))
   teeth))

;;; What ran

(display (format "request sync: ~a seeds from ~a, ~a steps (~a to ~a a seed), ~a arrivals, ~a replays, ~a 412s, ~a 409s, ~a merges, ~a give-ups, ~a reads, ~a lookups, ~a restarts, ~a losses, ~a peer writes; beliefs: ~a landed, ~a never, ~a kept, ~a unknown, ~a in review; in ~a ms\n"
                 (length seeds) first-seed
                 (apply + (map (lambda (o) (if (outcome? o) (outcome-steps o) 0)) main))
                 (apply min (cons 100000 (map (lambda (o) (if (outcome? o) (outcome-steps o) 100000)) main)))
                 (apply max (cons 0 (map (lambda (o) (if (outcome? o) (outcome-steps o) 0)) main)))
                 (total main 'arrivals) (total main 'replays) (total main 'refused-412) (total main 'refused-409)
                 (total main 'merges) (total main 'give-ups) (total main 'reads) (total main 'asks)
                 (total main 'restarts) (total main 'losses) (total main 'peer)
                 (total main 'landed) (total main 'never) (total main 'kept) (total main 'unknown) (total main 'review)
                 main-ms))
(if fixed?
    (for-each (lambda (t) (display (format "request sync: teeth, ~a: caught by ~s\n" (car t) (cadr t)))) teeth)
    (display "request sync: the seeds do not cover the fixed list (1 to 500): finding F, what the runs met and the teeth skipped\n"))
(display (format "request sync: teeth and their control in ~a ms\n" teeth-ms))
(display (format "request sync: finding F (the reference client's merge carries again an intent its own merge or successor landed) in ~a seeds~a\n"
                 (length finding-f)
                 (if (pair? finding-f)
                     (format ", the first seed ~a (~a): ~s; its trace: ~s" (outcome-seed (car finding-f))
                             (outcome-scenario (car finding-f)) (outcome-broke (car finding-f)) (outcome-trace (car finding-f)))
                     "")))
(display (format "request sync: in ~a ms\n" (- (real-time) started)))

(attempt (lambda () (close-rig! g)))

(test-end "request-sync")

(exit (suite-exit-status runner))

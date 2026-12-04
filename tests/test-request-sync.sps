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
;;;   a restore  slice 11: each run (but against a server before slice 10)
;;;              has one restore among its steps: the backup backup! took
;;;              as the run started, put back by restore! with the server
;;;              stopped, then started again ((request-rig)'s rig-backup!
;;;              and rig-restore!). The wire and the client are kept. A
;;;              copy carries the mark the client sends it with (M2), every
;;;              answer's mark is read by name (m0, then m1: the rig's order
;;;              of first appearance), and the client syncs (M3) when an
;;;              answer shows a mark not its own: it reads each node it has
;;;              a request on. After every step, besides (a'): S2m, every
;;;              landed answer the client holds whose mark is the file's
;;;              now is true of it, and a never belief; S6 and S6k, a landed
;;;              or kept belief rests on the file now serving when a copy
;;;              went to it; S3, no blind write and no merge from a stale
;;;              base in the file now serving; S4m, mine is mine; (b) in
;;;              the file now serving. As each answer is made: R2, a copy
;;;              of a write that landed in the file now serving is never
;;;              answered restored; and M, its mark is the file's: m0 until
;;;              the restore, m1 after (the mark changes at a restore, and
;;;              only then). (a') is S2 as the model's, and holds only until
;;;              the restore: S2 breaks at the restore itself; at the end,
;;;              after a restore, (a) is S2m on the change rows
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
;;; Each seed runs twice: with its restore, and with none (slice 10's runs,
;;; whose races a restore in every run would crowd out: with it, the 500
;;; seeds met 215 echoed 412s and 7 rule-9 reads, against 250 and 25 the
;;; test of what the runs met asks).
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
;; planted: old-server (writes go without their ID and their mark, the
;; lookup is a plain 404 not_found, no answer's mark is read: a server
;; before slice 10, which is never restored) and unstamp (every ID is
;; taken off the change rows after each arrival: a server that keeps
;; none). WHICH names the properties judged: all, or harness (a' alone:
;; what a client owes against a server without the contract).
;; Slice 11: the run has one restore (none against old-server), the real
;; one (rig-restore!: restore! with the server stopped), of the backup
;; backup! took as the run started; a copy carries the mark the client
;; sends it with; every answer's mark is read, by name; the client syncs
;; when an answer shows a mark not its own.
;; run* : Natural Flags (Listof Symbol) (U 'all 'harness) Natural -> Outcome
;; run with BUDGET restores (0: slice 10's runs; none against old-server).
(define (run seed flags faults which) (run* seed flags faults which 1))

(define (run* seed flags faults which budget)
  (let* ((rng (make-rng seed))
         (sc (scenario-of-seed seed))
         (cfg (model-config sc '()))
         (w0 (model-start cfg))
         (s0 (world-server w0))
         (kind-of (lambda (sym) (list-ref (assq sym (server-nodes s0)) 5)))
         (syms (map car (server-nodes s0)))
         ;; a fresh file every fifty runs: each run backs it up and restores it
         (a (begin (when (>= (rig-accounts g) 50) (rig-renew! g)) (new-account! g)))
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
         (weights (let loop ((ks '(arrive deliver lose drop restart peer send give-up successor read ask merge next
                                   restore sync))
                             (acc '()))
                    (if (null? ks)
                        acc
                        (let ((x (list-ref '(1 2 4 8) (below rng 4))))
                          (loop (cdr ks) (cons (cons (car ks) x) acc))))))
         (restores (if old? 0 budget)))
    (define (w kind) (cdr (assq kind weights)))
    (define wire '())                    ; (copy x mark) and (answer x answer clock mark), MARK the copy's
    (define c (world-client w0))
    (define judged '())                  ; ((x . mark) . clock): the latest clock an answer received to a copy of x with mark was judged at
    (define epoch 0)                     ; the account's newest seq
    (define restored 0)                  ; the restores made so far
    (define backup #f)                   ; the backup taken as the run started
    (define made '())                    ; (seq maker blind rev node op): who made each change row of the file now serving, S3's verdict, its revision, node and op
    (define start-made '())              ; made as the run started: what a restore puts back
    (define sent '())                    ; (x . mark): each copy sent (S6's, S6k's)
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
    ;; clock : -> Natural     what an answer is judged at: the newest seq, and a thousand a restore (the model's)
    (define (clock) (+ epoch (* 1000 restored)))
    ;; file-mark : -> Mark     the name of the file now serving's mark, by the restores made: m0, then m1
    (define (file-mark) (list-ref '(m0 m1 m2 m3) restored))
    (define (request-of x) (entry-request (client-entry c x)))
    (define (new-id) (string->symbol (string-append "x" (number->string (+ 1 (length (client-entries c)))))))
    (define (outstanding x) (count-if (lambda (i) (eq? (cadr i) x)) wire))
    (define (judged-of key) (cond ((assoc key judged) => cdr) (else -1)))
    (define (judge! key e)
      (set! judged (cons (cons key (max e (judged-of key))) (filter (lambda (p) (not (equal? (car p) key))) judged))))
    ;; early : (Listof Any)
    ;; What broke after some step, each once: (a') while no restore was
    ;; made; S2m, S3, S4m, S6, S6k, R2, (b) in the file now serving, and M,
    ;; every answer's mark the file's, by the restores made.
    (define early '())
    (define (violation! v) (unless (member v early) (set! early (cons v early))))
    ;; mark-check! : Any (U Mark #f) -> Void
    ;; M: an answer made now shows the mark of the file now serving: m0
    ;; until the run's restore, m1 after. Against old-server no mark is read.
    (define (mark-check! what m)
      (unless (or old? (eq? m (file-mark)))
        (violation! (list 'M what 'shows m 'file (file-mark)))))
    ;; read-of : Symbol Header -> (List (U Head #f) (U Mark #f))
    ;; GET of the node by AUTH, its head and the name of its mark (M
    ;; checked); a status the contract does not name is recorded as a
    ;; fault, and read as no head.
    (define (read-of sym auth)
      (let* ((ans (send-head g a auth sym))
             (h (real->head a ans))
             (m (if old? start-mark (answer-mark-name a ans))))
        (mark-check! (list 'head sym) m)
        (if (and (pair? h) (eq? (car h) 'fault))
            (begin (set! faulty (cons (list 'head sym h) faulty)) (list #f m))
            (list h m))))
    (define (head-of sym auth) (car (read-of sym auth)))
    ;; record-made! : Natural Natural Any (U String #f) -> Void
    ;; Rows FROM+1 .. TO made by MAKER, each with its revision, node and op
    ;; as the file holds them.
    (define (record-made! from to maker blind)
      (when (> (- to from) 1)
        (set! faulty (cons (list 'more-than-one-row maker (- to from)) faulty)))
      (let ((rows (if (> to from) (real-changes g a) '())))
        (let loop ((s (+ from 1)))
          (when (<= s to)
            (let ((r (find (lambda (r) (= (car r) s)) rows)))
              (set! made (cons (list s maker blind (list-ref r 3) (list-ref r 1) (list-ref r 2)) made)))
            (loop (+ s 1))))))
    (define (assv-rev r rows) (exists (lambda (p) (= (cadr p) r)) rows))
    (define (landed-answer? an) (and (memq (car an) '(applied replay found)) #t))
    ;; check! : -> Void
    ;; The properties, after every step, of the harness's record of the
    ;; file now serving (made) and the client: (a') as the model's S2, until
    ;; a restore (S2 breaks at the restore itself); S2m, every landed answer
    ;; the client holds whose mark is the file's now true of it, and a never
    ;; belief true; S6, a landed belief, nothing of it in flight, of which a
    ;; copy was sent with the file's mark (or none), made a change in it;
    ;; S6k, a kept belief so, rests on a kept answer from the file; (b), no
    ;; request made two changes in it; S3, no blind write in it, and no
    ;; merge from a stale base; S4m, mine is mine. R2 and M are checked as
    ;; each answer is made.
    (define (check!)
      (let ((ids (map (lambda (e) (request-id (entry-request e))) (client-entries c))) (fm (file-mark)))
        (for-each
         (lambda (e)
           (let* ((x (request-id (entry-request e))) (b (client-belief flags c e))
                  (rows (map (lambda (m) (list (car m) (cadddr m))) (filter (lambda (m) (eq? (cadr m) x)) made)))
                  (out? (= 0 (outstanding x)))
                  (sent-here? (or (member (cons x fm) sent) (member (cons x 'none) sent))))
             (when (= restored 0)
               (cond ((and (pair? b) (not (and (pair? rows) (or (not (cadr b)) (assv-rev (cadr b) rows)))))
                      (violation! (list 'a2 x 'believed b 'made rows)))
                     ((and (eq? b 'never) (pair? rows)) (violation! (list 'a2 x 'believed 'never 'made rows)))))
             (for-each (lambda (an)
                         (when (and (landed-answer? an) (eq? (answer-mark an) fm)
                                    (not (and (pair? rows) (or (not (cadr an)) (assv-rev (cadr an) rows)))))
                           (violation! (list 'S2m x 'holds an 'made rows))))
                       (entry-answers e))
             (when (and (eq? b 'never) (pair? rows)) (violation! (list 'S2m x 'believed 'never 'made rows)))
             (when (and (pair? b) out? sent-here? (null? rows))
               (violation! (list 'S6 x 'believed b 'sent-to fm 'made-nothing-there)))
             (when (and (eq? b 'kept) out? sent-here?
                        (not (exists (lambda (an) (and (eq? (answer-mark an) fm) (caddr an)
                                                       (or (eq? (car an) 'kept)
                                                           (and (eq? (request-operation (entry-request e)) 'unlink)
                                                                (eq? (car an) 'refused) (eq? (cadr an) 'not_found)))))
                                     (entry-answers e))))
               (violation! (list 'S6k x 'believed 'kept 'sent-to fm 'no-kept-answer-from-it)))
             (when (> (length rows) 1) (violation! (list 'b x 'made rows)))))
         (client-entries c))
        (for-each (lambda (m) (when (and (memq (cadr m) ids) (caddr m))
                                (violation! (if (string? (caddr m)) (list 'c (caddr m)) (caddr m)))))
                  made)
        (for-each (lambda (gh)
                    (let ((there (filter (lambda (id) (exists (lambda (m) (eq? (cadr m) id)) made)) (cdr gh))))
                      (when (and (exists (lambda (m) (eq? (cadr m) (car gh))) made) (pair? there))
                        (violation! (list 'c (car gh) 'merged-not-knowing there)))))
                  ghost)
        (for-each (lambda (sym)
                    (let* ((mine (client-mine flags c sym))
                           (made-by-me? (exists (lambda (m) (and (memq (cadr m) ids) (eq? (list-ref m 4) sym)
                                                                 (equal? (list-ref m 5) "create")))
                                                made))
                           (mine-here? (exists (lambda (e)
                                                 (let ((r (entry-request e)))
                                                   (and (eq? (request-node r) sym) (eq? (request-pre r) 'create)
                                                        (exists (lambda (an) (and (landed-answer? an) (eq? (answer-mark an) fm)))
                                                                (entry-answers e)))))
                                               (client-entries c))))
                      (cond ((and (eq? mine 'mine) mine-here? (not made-by-me?))
                             (violation! (list 'S4m sym 'taken-for-the-clients 'none-of-its-ids-made-it)))
                            ((and (eq? mine 'not-mine) made-by-me?)
                             (violation! (list 'S4m sym 'taken-for-anothers 'one-of-its-ids-made-it))))))
                  syms)))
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
    ;; the start; the client's first read of the file (its mark, m0); and,
    ;; for a run with a restore, the backup, backup! beside the server.
    (define (start!)
      (for-each (lambda (row)
                  (let* ((sym (list-ref row 1)) (n (assq sym (server-nodes s0)))
                         (ans (send-peer g a (list 'create sym (list-ref n 3)) #f (list-ref n 4) kind-of)))
                    (unless (= (answer-status ans) 201)
                      (assertion-violation 'run "a start node was not made" sym (answer-status ans)))))
                (reverse (server-changes s0)))
      (newest!)
      (set! made (map (lambda (r) (list (car r) 'start #f (list-ref r 3) (list-ref r 1) (list-ref r 2))) (real-changes g a)))
      (set! start-made made)
      (unless old? (mark-check! '(start) (start-mark! g a)))
      (when (> restores 0) (set! backup (rig-backup! g))))
    ;; The steps
    (define (arrive! item)
      (let* ((x (cadr item)) (mark (caddr item)) (req (request-of x))
             (before (and (memq (request-operation req) '(put move)) (not (eq? (request-pre req) 'create))
                          (head-of (request-node req) (acct-peer a))))
             (from epoch)
             (ans (send-request g a req kind-of (and (not old?) (cons "Techo-Request-Id" (rid-text x)))
                                (and (not old?) mark)))
             (m (if old? (real->answer ans req x) (real->marked-answer a ans req x))))
        (set! wire (remove-one item wire))
        (newest!)
        (when (and unstamp? (> epoch from))
          (rig-write g (lambda (tx) (tx-execute! tx "UPDATE changes SET request = NULL WHERE owner = ? AND request IS NOT NULL"
                                                 (acct-owner a)))))
        (note! (list 'arrive x mark m))
        (bump! 'arrivals)
        (when (> epoch from)
          (record-made! from epoch x (and (memq (request-operation req) '(put move)) (s3 req before))))
        (cond ((eq? (car m) 'fault) (set! faulty (cons (list 'arrive x m) faulty)))
              (else
               (mark-check! (list 'arrive x) (answer-mark m))
               (when (eq? (car m) 'replay) (bump! 'replays))
               (when (and (eq? (car m) 'refused) (eq? (cadr m) 'precondition_failed)) (bump! 'refused-412))
               (when (and (eq? (car m) 'refused) (memq (cadr m) '(invalid_parent would_loop wrong_state))) (bump! 'refused-409))
               (when (and (eq? (car m) 'refused) (eq? (cadr m) 'request_id_reused)) (set! reused (cons x reused)))
               (when (and (eq? (car m) 'refused) (eq? (cadr m) 'restored))
                 (bump! 'restored)
                 ;; R2: a copy of a write that landed in the file now serving is never answered restored
                 (when (exists (lambda (r) (eq? (list-ref r 6) x)) (real-changes g a))
                   (violation! (list 'R2 x 'answered 'restored 'and-is-on-a-change-in-the-file-now-serving))))
               (when (and (landed-answer? m) (not (eq? (answer-mark m) start-mark))) (bump! 'landed-after-restore))
               (set! wire (cons (list 'answer x m (clock) mark) wire))))))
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
                       (unless old? (mark-check! (cons 'peer act) (answer-mark-name a ans)))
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
                                     (judge! (cons (cadr i) (list-ref i 4)) (cadddr i))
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
                                            (note! (list 'drop (cadr i) (caddr i))) (bump! 'losses))))
                  copies-on)
             '())
         (if (and (> restarts 0) (pair? answers-on))
             (list (list (w 'restart) '(restart)
                         (lambda () (set! wire (filter (lambda (i) (eq? (car i) 'copy)) wire))
                                 (set! restarts (- restarts 1)) (note! '(restart)) (bump! 'restarts))))
             '())
         ;; the restore: the backup taken as the run started put back by
         ;; restore!, the server stopped and started again; what is on the
         ;; wire, and the client, are kept
         (if (and (> restores 0) backup)
             (list (list (w 'restore) '(restore)
                         (lambda ()
                           (rig-restore! g backup)
                           (set! restores (- restores 1))
                           (set! restored (+ restored 1))
                           (newest!)
                           (set! made start-made)
                           (note! '(restore)) (bump! 'restores))))
             '())
         ;; the sync (M3): each node the client has a request on, read, all
         ;; from one file
         (if (and (not old?) (client-may-sync? flags c))
             (list (list (w 'sync) '(sync)
                         (lambda ()
                           (let loop ((ns (client-sync-nodes c)) (acc '()))
                             (if (pair? ns)
                                 (loop (cdr ns) (cons (cons (car ns) (read-of (car ns) (acct-client a))) acc))
                                 (let* ((reads (reverse acc)) (ms (distinct (map caddr reads))))
                                   (unless (= (length ms) 1) (set! faulty (cons (list 'sync-marks ms) faulty)))
                                   (set! c (client-sync flags c (map (lambda (r) (cons (car r) (cadr r))) reads) (car ms)))
                                   (note! (list 'sync (car ms) reads)) (bump! 'syncs)))))))
             '())
         (if (> peer-budget 0)
             (list (list (w 'peer) '(peer) (lambda () (set! peer-budget (- peer-budget 1)) (peer!))))
             '())
         (apply append
                (map (lambda (x)
                       (let ((m (client-copy-mark flags c x)))
                         (if (and (< (outstanding x) copies) (< (judged-of (cons x m)) (clock)))
                             (list (list (w 'send) (list 'send x)
                                         (lambda () (set! wire (cons (list 'copy x m) wire)) (set! c (client-sent flags c x))
                                                 (unless (member (cons x m) sent) (set! sent (cons (cons x m) sent)))
                                                 (note! (list 'send x m)) (bump! 'sends)
                                                 (unless (eq? m start-mark) (bump! 'sends-after-restore)))))
                             '())))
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
                       (let* ((r (read-of node (acct-client a))) (h (car r))
                              (c2 (if old? (client-read c node h) (client-read-at flags c node h (cadr r)))))
                         (if (equal? c2 c)
                             acc
                             (cons (list (w 'read) (list 'read node)
                                         (lambda () (set! c c2) (note! (list 'read node h (cadr r))) (bump! 'reads)))
                                   acc))))
                     '() (client-settling flags c))
         ;; rule 2: the lookup, where it changes what the client knows
         (fold-right (lambda (x acc)
                       (let* ((l (if old? '(unknown not_found) (real->marked-lookup a (send-lookup g a x))))
                              (c2 (if (eq? (car l) 'fault) c (client-lookup-answer flags c x l))))
                         (if (eq? (car l) 'fault)
                             (set! faulty (cons (list 'ask x l) faulty))
                             (mark-check! (list 'ask x) (if old? (file-mark) (lookup-mark l))))
                         (if (equal? c2 c)
                             acc
                             (cons (list (w 'ask) (list 'ask x)
                                         (lambda () (set! c c2) (note! (list 'ask x l)) (bump! 'asks)))
                                   acc))))
                     '() (client-may-ask flags c))
         ;; rule 4: a merge on a live node
         (fold-right (lambda (x acc)
                       (let* ((node (request-node (request-of x))) (r (read-of node (acct-client a))) (h (car r)))
                         (if h
                             (cons (list (w 'merge) (list 'merge x)
                                         (lambda ()
                                           (let* ((new (new-id))
                                                  (unknown (filter (lambda (id)
                                                                     (and (exists (lambda (m) (and (eq? (cadr m) id)
                                                                                                   (eq? (list-ref m 4) node)))
                                                                                  made)
                                                                          (not (pair? (client-belief flags c (client-entry c id))))))
                                                                   (map (lambda (e) (request-id (entry-request e))) (client-entries c)))))
                                             (unless (null? unknown) (set! ghost (cons (cons new unknown) ghost)))
                                             (set! c (if old? (client-merge flags c x h new) (client-merge flags c x h new (cadr r))))
                                             (mark-f! new)
                                             (note! (list 'merge x new h (cadr r))) (bump! 'merges))))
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
    (start!)
    (let loop ((steps 0))
      (let ((os (options)))
        (cond
         ((null? os)
          (let ((broke (let ((end (judge flags c (real-changes g a) made ghost reused faulty which (file-mark))))
                         (append end (filter (lambda (v) (not (member v end))) (reverse early))))))
            (make-outcome seed (scenario-name sc) steps broke (reverse trace)
                          (append (beliefs flags c) stats))))
         ((>= steps 2000)
          (make-outcome seed (scenario-name sc) steps '((did-not-end)) (reverse trace) stats))
         (else
          (let ((o (pick rng os)))
            ((caddr o))
            (check!)
            (loop (+ steps 1)))))))))

;; beliefs : Flags Client -> (Listof (Pair Symbol Natural))     how the client's requests ended
(define (beliefs flags c)
  (let ((bs (map (lambda (e) (let ((b (client-belief flags c e)))
                               (cond ((pair? b) 'landed)
                                     ((and (eq? b 'unknown) (client-review? flags c e)) 'review)
                                     (else b))))
                 (client-entries c))))
    (append (map (lambda (k) (cons k (count-if (lambda (b) (eq? b k)) bs))) '(landed never kept unknown review))
            (list (cons 'lost (count-if (lambda (e) (eq? (entry-mark e) 'lost)) (client-entries c)))))))

;;; The properties

;; judge : Flags Client Rows Made Ghost (Listof Symbol) (Listof Any) Symbol Mark -> (Listof Any)
;; What broke, (a) to (e), at the end of a run; ROWS the account's change
;; rows by seq, (seq node op revision type target id). Under WHICH harness,
;; (a') alone. FM is the mark of the file now serving: after a restore (not
;; m0), (a) is S2m on ROWS: every landed answer the client holds whose mark
;; is FM is true of them, and a never belief; and (a') is left to check!'s
;; S2m and S6, every step (a belief from the file a restore replaced may
;; be false of this one: S2 breaks at the restore itself).
(define (judge flags c rows made ghost reused faulty which fm)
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
                             (if (and (eq? which 'all) (not (eq? fm start-mark)))
                                 (append
                                  (filter (lambda (v) v)
                                          (map (lambda (an) (and (memq (car an) '(applied replay found)) (eq? (answer-mark an) fm)
                                                                 (not (true-of (list 'landed (cadr an)) (carrying x)))
                                                                 (list 'a x 'holds an 'rows-carrying (carrying x))))
                                               (entry-answers e)))
                                  (if (and (eq? b 'never) (pair? (carrying x)))
                                      (list (list 'a x 'believed 'never 'rows-carrying (carrying x)))
                                      '()))
                                 '())
                             (if (and (eq? which 'all) (eq? fm start-mark))
                                 (cond ((and (pair? b) (not (true-of b (carrying x))))
                                        (list (list 'a x 'believed b 'rows-carrying (carrying x))))
                                       ((and (eq? b 'never) (pair? (carrying x)))
                                        (list (list 'a x 'believed 'never 'rows-carrying (carrying x))))
                                       (else '()))
                                 '())
                             (cond ((not (eq? fm start-mark)) '())
                                   ((and (pair? b) (not (true-of b (made-by x))))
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
                          (map (lambda (gh)
                                 (let ((there (filter (lambda (id) (pair? (made-by id))) (cdr gh))))
                                   (and (pair? (made-by (car gh))) (pair? there)
                                        (list 'c (car gh) 'merged-not-knowing there))))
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

;; plain : the same seeds with no restore: slice 10's runs, whose races a
;; restore in every run would crowd out (echoed 412s, rule 9's reads)
(define t-plain (real-time))
(define plain (run-all (lambda (k) (run* k reference '() 'all 0)) seeds))
(define plain-ms (- (real-time) t-plain))

(test-equal "the reference client against the real routes, a peer writing, answers lost, copies twice and out of order, restarts, give-ups and rule 9, and a real restore: every seed holds (a) to (e), and S2m, S3, S4m, S6, S6k, R2 and M after every step"
  '() (failures main))

(test-equal "the same seeds with no restore (slice 10's runs): every seed holds (a) to (e), and S2m, S3, S4m, S6, S6k and M after every step"
  '() (failures plain))

;; finding F: the runs where the reference client broke S3 by finding F
;; alone, each its seed, scenario and trace.
(define finding-f
  (filter (lambda (o) (and (outcome? o) (null? (broke o)) (pair? (outcome-broke o)))) (append main plain)))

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
            ;; slice 10's runs, with no restore: with one in every run, N10's
            ;; lookup after the sync moves each seed's later choices, and no
            ;; seed of the fixed list meets this fault (seed 26 did before)
            (list "a client that takes a 409 as final"
                  (first-caught (lambda (k) (run* k '(give-up final-409) '() 'all 0)) fixed-list))
            ;; slice 11's wrong clients that these runs reach; any-mark,
            ;; landed-any-mark and kept-any-mark need an old copy's answer
            ;; delivered after the sync: no seed of the fixed list meets
            ;; that, and layer 1 breaks each
            (list "slice 11, a client that sends no mark (the limit)"
                  (first-caught (lambda (k) (run k '(give-up no-mark) '() 'all)) fixed-list))
            (list "slice 11, one mark for the whole copy, from any answer (one-mark)"
                  (first-caught (lambda (k) (run k '(give-up one-mark) '() 'all)) fixed-list))
            (list "slice 11, a new mark taken for the file's, old revisions sent with it unread (no-reread)"
                  (first-caught (lambda (k) (run k '(give-up no-reread) '() 'all)) fixed-list)))
      '()))

(define teeth-ms (- (real-time) t-teeth))

(when fixed?
  (test-equal "finding F, fixed in the reference client: no seed of the fixed list has a merge carry again an intent that a merge or a successor of its own landed (S3; the model holds it with four IDs)"
    '()
    (map outcome-seed finding-f))

  (test-equal "the runs met, slice 10's (with no restore): replays, echoed 412s, 409s, merges, give-ups settled by rule 9's reads and lookups, restarts, losses, peer writes; beliefs landed, never and kept; every scenario"
    '(#t #t #t #t #t #t #t #t #t #t #t #t #t #t)
    (list (> (total plain 'replays) 300) (> (total plain 'refused-412) 250) (> (total plain 'refused-409) 200)
          (> (total plain 'merges) 100) (> (total plain 'give-ups) 200) (> (total plain 'reads) 25) (> (total plain 'asks) 300)
          (> (total plain 'restarts) 100) (> (total plain 'losses) 250) (> (total plain 'peer) 800)
          (> (total plain 'landed) 400) (> (total plain 'never) 200) (> (total plain 'kept) 20)
          (for-all (lambda (sc) (exists (lambda (o) (and (outcome? o) (equal? (outcome-scenario o) (scenario-name sc)))) plain))
                   scenarios)))

  (test-equal "the runs met, slice 11's: a real restore in every run, copies refused restored, syncs, copies sent with the new mark, landed answers from the restored file, requests lost at a sync; every scenario; and none of these with no restore"
    '(#t #t #t #t #t #t #t (0 0 0 0))
    (list (= (total main 'restores) (length fixed-list)) (> (total main 'restored) 600) (> (total main 'syncs) 300)
          (> (total main 'sends-after-restore) 1000) (> (total main 'landed-after-restore) 600) (> (total main 'lost) 300)
          (for-all (lambda (sc) (exists (lambda (o) (and (outcome? o) (equal? (outcome-scenario o) (scenario-name sc)))) main))
                   scenarios)
          (map (lambda (k) (total plain k)) '(restores restored syncs sends-after-restore))))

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
(display (format "request sync: slice 11: ~a restores, ~a copies refused restored, ~a syncs, ~a copies sent with the new mark, ~a landed answers from the restored file, ~a requests lost at a sync\n"
                 (total main 'restores) (total main 'restored) (total main 'syncs) (total main 'sends-after-restore)
                 (total main 'landed-after-restore) (total main 'lost)))
(display (format "request sync: the same seeds with no restore: ~a steps, ~a arrivals, ~a replays, ~a 412s, ~a 409s, ~a merges, ~a give-ups, ~a reads, ~a lookups, ~a restarts, ~a losses, ~a peer writes; beliefs: ~a landed, ~a never, ~a kept, ~a unknown, ~a in review; in ~a ms\n"
                 (apply + (map (lambda (o) (if (outcome? o) (outcome-steps o) 0)) plain))
                 (total plain 'arrivals) (total plain 'replays) (total plain 'refused-412) (total plain 'refused-409)
                 (total plain 'merges) (total plain 'give-ups) (total plain 'reads) (total plain 'asks)
                 (total plain 'restarts) (total plain 'losses) (total plain 'peer)
                 (total plain 'landed) (total plain 'never) (total plain 'kept) (total plain 'unknown) (total plain 'review)
                 plain-ms))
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

#!r6rs
;;; (request-model): slice 10's protocol, modelled and explored whole
;;; (the plan's "The protocol, modelled and verified", layer 1). A world is
;;; a server, the wire, the reference client of (request-client), a peer,
;;; and the budgets that bound them. tests/test-request-model.sps runs it,
;;; tests/test-request-mark.sps runs it with a restore (slice 11), and
;;; (request-traces) exports its traces. Test-only: it lives in tests/.
;;; Pure: no clock, no file, no SQLite.
;;;
;;; The server decides with the real functions from src/, called, not
;;; copied: request-command (and same-request? in it), request-made and
;;; request-step of (techo request-id); found, found-for-create,
;;; write-event, parent-verdict and node-command of (techo nodes);
;;; link-command of (techo links); request-op names a row's op. Only the
;;; storage is modelled: each node's revision, state, parent and content,
;;; the links, and the change rows, each with the ID on it.
;;;
;;; Slice 11 adds the file's restore mark: the server holds one, a restore
;;; gives it one it never had (m0 at the start, then m1, m2), every answer
;;; made in a job carries it, and a copy may carry one (see server-receive
;;; for the order it is judged in). The client keeps its marks
;;; ((request-client)'s M1 to M4) and syncs.
;;;
;;; The world: (server wire client judged budgets ghost mode outside sent backup)
;;;   server   (nodes links changes memo mark)
;;;     nodes    each (sym rev state parent content kind); rev #f for a
;;;              node never made; content the marks of the writes in its
;;;              lineage, a0 for the start's, p1 p2 p3 for the peer's, a
;;;              request's ID for the intent it carried
;;;     links    sorted (source type target)
;;;     changes  newest first, each (seq node op rev type target id maker
;;;              blind): ID the request ID on it or #f; MAKER, a ghost, the
;;;              request that made it, peer or start; BLIND, a ghost, why a
;;;              client's write that made it was blind (S3), or #f
;;;     memo     V4's remembered refusals, (id . code)
;;;     mark     the file's restore mark
;;;   wire     sorted: (copy id [mark]), a copy of request ID on its way to
;;;            the server; (answer id answer epoch [mark]), its answer on
;;;            the way back, judged at EPOCH; MARK the copy's, left out when
;;;            it is m0 (so a trace from before slice 11 reads as it did),
;;;            none from a client that sends none
;;;   client   (request-client)'s Client: every part of it is durable
;;;   judged   sorted (id . epoch): the latest epoch an answer the client
;;;            received for ID was judged at; ((id mark) . epoch) for its
;;;            copies with a mark not m0, another message. A ghost for the
;;;            scheduler's fairness, never read by the client
;;;   budgets  (peer losses restarts restores give-ups upgrades) left
;;;   ghost    sorted (id . ids): for a request a merge froze, the client's
;;;            own requests that had landed on its node then, and that the
;;;            client did not know had (S3's base)
;;;   mode     the build that serves the data: old, a server before this
;;;            slice (it answers as v2: no lookup, no stamp, no echo, and
;;;            no lookup route), or new (it answers as the run's server,
;;;            right by default)
;;;   outside  a ghost: the seqs, newest first, of the client's change rows
;;;            that a server without the contract made (v2, or the old
;;;            build), which S1's "changes the server twice" does not owe.
;;;            They are exactly the client's rows with no ID on them, so it
;;;            parts no worlds; it is kept so as not to lean on that
;;;   sent     a ghost, sorted (id . mark): every copy sent with a mark not
;;;            m0 (S6's); empty in a run with no restore
;;; The epoch is the count of change rows: every change to the server makes
;;; one (V4's memo aside). The clock, which an answer is judged at, is the
;;; epoch, plus one once the run's old build was upgraded: an upgrade
;;; changes every answer, so it is a change for the send bound below; and a
;;; thousand for each restore, which changes every answer too.
;;;
;;; The steps:
;;;   (arrive id)          a copy reaches the server, now or after any other
;;;                        step; its answer is put on the wire
;;;   (deliver id answer)  an answer reaches the client
;;;   (lose id answer)     an answer is lost (a budget)
;;;   (drop id)            a copy is lost before the server (the same budget)
;;;   (restart)            the client restarts: every answer in flight is
;;;                        lost; it keeps its record (a budget)
;;;   (restore)            the server is put back to the start's state, a
;;;                        backup's, with a mark it never had (rule 7's
;;;                        limit: a budget, 0 unless a run asks for it)
;;;   (sync)               slice 11's: an answer carried a mark not the one
;;;                        the client synced to, and it reads each node it
;;;                        has a request on (client-sync)
;;;   (upgrade)            the old build is replaced by the new, on the
;;;                        same data: nodes, links and change rows kept,
;;;                        the rows made while old with no ID on them (a
;;;                        budget, 0 unless a run asks for it; no downgrade)
;;;   (peer act ...)       the peer writes, trashes or untrashes, purges,
;;;                        moves, creates, links or unlinks, always at the
;;;                        head, through the real tables (a budget)
;;;   (send id)            the client sends a copy, or another
;;;   (give-up id [new])   the user gives a request up, and may freeze a
;;;                        successor NEW
;;;   (read node)          rule 9: the head read before the lookups
;;;   (ask id answer)      GET /v1/requests/{id} for a given-up request:
;;;                        (found r) or (unknown code)
;;;   (probe answer)       the covered rule's probe: GET /v1/requests/x0, an
;;;                        ID no request uses, while the flag is fresh;
;;;                        offered only where it changes the client
;;;   (merge id new)       rule 4: the head read, a merge frozen as NEW
;;;   (next new)           the script's next intent frozen as NEW
;;;   (reuse id how)       a wrong client (flag reuse-id) sends ID, a put's,
;;;                        on another request: HOW if-match, its If-Match
;;;                        one up (a create's: 1); node, on the scenario's
;;;                        other node. The right client never does
;;;   (arrive id how)      such a copy reaches the server
;;;
;;; Bounds, and why (the brief's start, adjusted):
;;;   - two nodes, but the move's three and the two-node scenario's two
;;;     made by the client; three IDs; two peer steps (three where a node
;;;     is made and purged); one restart; one loss; one give-up a run
;;;     (G5 lets the user give up at any moment: two made replace's space
;;;     too large to explore; every sequence the plan and the reviews
;;;     describe gives up once).
;;;   - copies: at most two of a request in flight, its copies and answers
;;;     counted. The client sends again only while it holds no answer
;;;     judged at the server's present epoch: a copy sent sooner is answered
;;;     alike, or reaches the server after a change, as one sent after the
;;;     change does. So "send it again later" (rule 2) is possible after
;;;     every change, and the sends are finite: epochs and losses are.
;;;   - the final check runs at a world with no step left. With give-up,
;;;     giving up is a step while a request is unresolved, so the final
;;;     check bites in the runs without it, where the client keeps every
;;;     request.
;;;   - a merge reads the head and freezes in one step. Rule 9's head read
;;;     is a step of its own, before the lookups it serves.
;;;   - the scenarios: replace (A, once and twice), create (A under P),
;;;     link (A to P, then not), move (A under P1, else P2), create-purged
;;;     (a create of A that the peer makes and purges: C1), two-nodes (P,
;;;     then C under it: C3), trash-purge (A trashed, then purged, by the
;;;     client: a purge's own stamp), create-replace (A created, then
;;;     replaced: under the client's pipeline flag, the replace sent
;;;     before the create is answered). The client sends puts, moves,
;;;     trashes, purges, links and unlinks; the peer the rest. The other
;;;     routes' rows are held by test-request-id.sps's same-request?
;;;     tests, not here.
;;;   - the client never reuses an ID (rule 8), so same-request?'s other
;;;     answers only a fault (V7, or reuse-id's wrong client); J3 is not met.
;;;   - the upgrade: one, from a start on the old build. The client starts
;;;     with the flag set on a new build (it has seen it keep the contract
;;;     already, so every run before the upgrade is as it was), and fresh on
;;;     an old one; a run may say otherwise (contract).
;;;
;;; The properties (the plan's S1 to S5, and this suite's R1 and S2k):
;;;   S1   no ID is on two changes, nor on a change its request did not
;;;        make, and no request changes the server twice: a server without
;;;        the contract (v2, the old build) owes no such thing, so its
;;;        changes are not counted (outside). A link sent twice to the old
;;;        build is made twice, as today
;;;   S1o  S1's "twice" with those changes counted: a limit, run alone. A
;;;        link's request that the old build applied is applied again
;;;        after the upgrade, if the link was removed between: no
;;;        precondition stops it, and the new build cannot know the old's
;;;        change (rule 3's kind of limit)
;;;   S2   a final belief is true: landed at r, its change is at r; never,
;;;        it made no change (in this world; the next worlds check the rest)
;;;   S3   no blind write: a client's write that applies replaces the node
;;;        as its request took it to be, (rev content state parent) as a
;;;        GET shows it, a move's parent included; carries no intent the
;;;        node holds already; and, when a merge froze it, was frozen
;;;        knowing every change the client's own requests had made on the
;;;        node (its base). A move keeps no content, so for a move "seen"
;;;        is the node's revision, state and parent, and its base
;;;   S4   mine is mine: the client takes a node for its own when one of
;;;        its creates made it, and for another's only when none did
;;;   S5   the echo is the promise: a final belief needs the echo, or the
;;;        lookup's own answer (its unknown_request or its 200), which no
;;;        server without the contract gives. So a never or a kept belief
;;;        that rests on a refusal or a kept answer (a 412, a node's 404,
;;;        request_id_reused, a link's 200 that found it, an unlink's 404)
;;;        rests on one that carried the echo. A landed belief needs
;;;        neither: an answer that applied, or a replay, is true on any
;;;        server (N5). Nor does a never by a base lost to a restore
;;;        (slice 11): it rests on the marks the server showed
;;;   R1   rule 1: a copy of the client's request is never refused as
;;;        reused
;;;   S2k  rule 3's limit: a link's request resolved kept made no change
;;;   S2m  S2 across a restore (slice 11): a landed answer the client holds
;;;        whose mark is the file's now is true of it; one from a file no
;;;        longer serving is not judged (the model keeps no gone file, and
;;;        every answer from now on carries the new mark). A never belief
;;;        as S2. S2 itself is kept as it was: a restore breaks it at once,
;;;        before any answer can tell the client (the limit's named trace)
;;;   S4m  S4 across a restore: "mine" judged only when a landed answer to
;;;        a create of the node carries the file's mark now
;;;   R2   slice 11's order: a copy of a write that landed in the file now
;;;        serving is never answered restored
;;;   S6   a landed belief is kept across a restore (the owner's N9): a
;;;        request the client believes landed, nothing of it in flight,
;;;        made a change in the file now serving, unless no copy of it went
;;;        out with that file's mark (or none): the restore removed it, and
;;;        it was not sent again since
;;;   S6k  S6's sibling for a kept belief: a request the client believes
;;;        kept, nothing of it in flight, of which a copy went out with the
;;;        file's mark (or none), holds a kept answer from that file
;;;   final  at a world with no step left, every request the client holds
;;;        is resolved; or is in review (uncovered, holding an answer that
;;;        would be final were it covered: client-review?); or did not land
;;;        and the server's decisions refuse it now with a refusal the
;;;        rules call not final; on a server without the contract (V2, or
;;;        the old build) nothing is owed
(library (request-model)
  (export model-config config-ref config-scenario
          scenario-replace scenario-replace-twice scenario-create scenario-link
          scenario-move scenario-create-purged scenario-two-nodes scenario-trash-purge
          scenario-create-replace scenario-move3 scenario-states scenario-name scenario-of-name
          model-start model-next model-invariant model-final model-explore model-replay
          model-hash world-server world-wire world-client world-budgets world-ghost world-mode
          server-nodes server-links server-changes server-mark head-view start-contract other-node reused-request
          node-ids scenario-script scenario-peer blindness)
  (import (rnrs)
          (explore)
          (request-client)
          (only (techo request-id) request-command request-step request-made request-op)
          (only (techo nodes) found found-for-create write-event node-command parent-verdict)
          (only (techo links) link-command))

  (define (s+ . xs) (apply string-append xs))
  (define (sym->s x) (symbol->string x))
  (define (show x) (call-with-string-output-port (lambda (p) (write x p))))

  ;;; Configuration

  ;; model-config : Scenario (Listof (Pair Symbol Any)) -> Config
  ;; A run: the scenario, then settings over the scenario's own and the
  ;; defaults: server (right, v1, v2, v3, v4, v6-none, v6-wrong, v6-purge,
  ;; v7, mark-ignored, mark-after, mark-first, mark-late: the new build's),
  ;; flags (the client's, '()), properties (S1 S2 S3 S4 S5 R1; S2m S4m S6
  ;; S6k R2 for a run with a restore), final (#t), ids (3), copies (2), peer (2), losses (1),
  ;; restarts (1), restores (0), give-ups (1); mode (new: the build at the start,
  ;; or old), upgrades (0), contract (the client's flag at the start: set,
  ;; clear or fresh; by-mode, set on a new build and fresh on an old one),
  ;; upgrade-seen (#t: the send bound counts the upgrade as a change).
  (define (model-config scenario settings)
    (cons scenario settings))

  (define defaults
    '((server . right) (flags . ()) (properties . (S1 S2 S3 S4 S5 R1)) (final . #t)
      (ids . 3) (copies . 2) (peer . 2) (losses . 1) (restarts . 1) (restores . 0) (give-ups . 1)
      (mode . new) (upgrades . 0) (contract . by-mode) (upgrade-seen . #t)
      (backup . start) (restore-mark . fresh)))

  ;; config-ref : Config Symbol -> Any
  (define (config-ref cfg key)
    (cond ((assq key (cdr cfg)) => cdr)
          ((assq key (scenario-settings (car cfg))) => cdr)
          ((assq key defaults) => cdr)
          (else (assertion-violation 'config-ref "no such setting" key))))

  ;; config-scenario : Config -> Scenario
  (define (config-scenario cfg) (car cfg))

  ;; start-contract : Config -> (U 'set 'clear 'fresh)
  ;; The client's flag at the start: the run's, else by the start's mode.
  (define (start-contract cfg)
    (let ((c (config-ref cfg 'contract)))
      (cond ((not (eq? c 'by-mode)) c)
            ((eq? (config-ref cfg 'mode) 'new) 'set)
            (else 'fresh))))

  ;;; The nodes' ids, for the real functions

  ;; node-ids : (Listof (Pair Symbol Bytevector))
  ;; Each node's 16 bytes, as the real functions take them.
  (define node-ids
    (map (lambda (p) (cons (car p) (u8-list->bytevector (append '(1 147 161 178 195 212 126 95 138 155 12 29 46 63)
                                                                (cdr p)))))
         '((A 74 91) (P 75 1) (P1 75 2) (P2 75 3) (C 75 4))))

  (define (bv-of sym)
    (cond ((assq sym node-ids) => cdr)
          (else (assertion-violation 'bv-of "no such node" sym))))

  (define all-ids '(x1 x2 x3 x4 x5))

  ;;; Scenarios: (name server views script peer-acts settings)

  ;; scenario-name : Scenario -> String
  ;; scenario-script : Scenario -> (Listof Intent)     scenario-peer : Scenario -> (Listof Act)
  (define (scenario-name sc) (car sc))
  (define (scenario-server sc) (list-ref sc 1))
  (define (scenario-views sc) (list-ref sc 2))
  (define (scenario-script sc) (list-ref sc 3))
  (define (scenario-peer sc) (list-ref sc 4))
  (define (scenario-settings sc) (list-ref sc 5))

  (define (start-row seq node) (list seq node "create" 1 #f #f #f 'start #f))
  (define (view node rev content state) (list node rev content state (and rev #t) #f))

  (define a-p-server
    (list (list (list 'A 1 'active #f '(a0) "note") (list 'P 1 'active #f '() "project"))
          '() (list (start-row 2 'A) (start-row 1 'P)) '()))
  (define a-p-views (list (view 'A 1 '(a0) 'active) (view 'P 1 '() 'active)))

  ;; scenario-replace : Scenario
  ;; A, a Note at revision 1 holding a0, which the client has seen; P a
  ;; Project. The client replaces A. The peer writes A, trashes and
  ;; untrashes it, purges it.
  (define scenario-replace
    (list "replace" a-p-server a-p-views '((put-update A))
          '((write A) (trash A) (untrash A) (purge A)) '()))

  ;; scenario-replace-twice : Scenario
  ;; As scenario-replace, and the client replaces A twice: the second
  ;; request is based on what the client learned of the first, a landing
  ;; at a revision, or a merge.
  (define scenario-replace-twice
    (list "replace-twice" a-p-server a-p-views '((put-update A) (put-update A))
          '((write A) (trash A) (untrash A) (purge A)) '()))

  ;; scenario-create : Scenario
  ;; P, a Project; A not made. The client creates A under P. The peer
  ;; trashes and untrashes P.
  (define scenario-create
    (list "create"
          (list (list (list 'A #f #f #f '() "note") (list 'P 1 'active #f '() "project"))
                '() (list (start-row 1 'P)) '())
          (list (view 'A #f '() #f) (view 'P 1 '() 'active))
          '((put-create A P))
          '((trash P) (untrash P)) '()))

  ;; scenario-link : Scenario
  ;; A and P, both seen. The client links A to P, then unlinks them. The
  ;; peer links and unlinks them, trashes and untrashes P, writes A.
  (define scenario-link
    (list "link" a-p-server a-p-views
          '((link A "related" P) (unlink A "related" P))
          '((link A "related" P) (unlink A "related" P) (trash P) (untrash P) (write A)) '()))

  ;; scenario-move : Scenario
  ;; A, P1 and P2, Projects at the top level, seen. The client moves A
  ;; under P1, and its successor, if the user gives the move up, under P2
  ;; (C2). The peer trashes and untrashes P1 (invalid_parent), or moves P1
  ;; under A and back (would_loop): refusals for another node's sake while
  ;; A's own If-Match holds.
  (define scenario-move
    (list "move"
          (list (list (list 'A 1 'active #f '(a0) "project") (list 'P1 1 'active #f '() "project")
                      (list 'P2 1 'active #f '() "project"))
                '() (list (start-row 3 'P2) (start-row 2 'P1) (start-row 1 'A)) '())
          (list (view 'A 1 '(a0) 'active) (view 'P1 1 '() 'active) (view 'P2 1 '() 'active))
          '((move A P1 P2))
          '((trash P1) (untrash P1) (move P1 A) (move P1 #f)) '()))

  ;; scenario-create-purged : Scenario
  ;; P, a Project; A not made. The client creates A under P. The peer may
  ;; make A, at the top level, trash it and purge it: the id is then taken
  ;; for ever, and a head reads 404 (C1). Three peer steps.
  (define scenario-create-purged
    (list "create-purged"
          (list (list (list 'A #f #f #f '() "note") (list 'P 1 'active #f '() "project"))
                '() (list (start-row 1 'P)) '())
          (list (view 'A #f '() #f) (view 'P 1 '() 'active))
          '((put-create A P))
          '((create A #f) (trash A) (purge A)) '((peer . 3))))

  ;; scenario-two-nodes : Scenario
  ;; Neither P nor C made. The client creates P, a Project, at the top
  ;; level, then C, a Note, under it: two requests unresolved on two nodes
  ;; at once, C's sent only once P's is final (C3). The peer trashes and
  ;; untrashes P.
  (define scenario-two-nodes
    (list "two-nodes"
          (list (list (list 'P #f #f #f '() "project") (list 'C #f #f #f '() "note")) '() '() '())
          (list (view 'P #f '() #f) (view 'C #f '() #f))
          '((put-create P #f) (put-create C P))
          '((trash P) (untrash P)) '()))

  ;; scenario-trash-purge : Scenario
  ;; A, a Note at revision 1 holding a0, seen; P a Project. The client
  ;; trashes A, then purges it (the review of task 10-6: the model's
  ;; client purged nothing, so a purge's stamp was held by no layer).
  ;; The peer writes A, untrashes, trashes and purges it.
  (define scenario-trash-purge
    (list "trash-purge" a-p-server a-p-views '((trash A) (purge A))
          '((write A) (untrash A) (trash A) (purge A)) '()))

  ;; scenario-create-replace : Scenario
  ;; P, a Project; A not made. The client creates A under P, then replaces
  ;; it. Under the client's pipeline flag the replace may be frozen and
  ;; sent while the create is pending, its If-Match 1 guessed (the review
  ;; of task 10-6, finding 2). The peer trashes and untrashes P.
  (define scenario-create-replace
    (list "create-replace"
          (list (list (list 'A #f #f #f '() "note") (list 'P 1 'active #f '() "project"))
                '() (list (start-row 1 'P)) '())
          (list (view 'A #f '() #f) (view 'P 1 '() 'active))
          '((put-create A P) (put-update A))
          '((trash P) (untrash P)) '()))

  ;; scenario-move3 : Scenario
  ;; A, P1, P2 and P, Projects at the top level, seen. The client moves A
  ;; under P1, or P2 for a successor. The peer moves A itself, under P2 or
  ;; P: so after a restore A can be at the same revision with the same
  ;; content under another parent (the closing review's B2: a sync that
  ;; compares revision and content alone takes it for the move's base).
  (define scenario-move3
    (list "move3"
          (list (list (list 'A 1 'active #f '(a0) "project") (list 'P1 1 'active #f '() "project")
                      (list 'P2 1 'active #f '() "project") (list 'P 1 'active #f '() "project"))
                '() (list (start-row 4 'P) (start-row 3 'P2) (start-row 2 'P1) (start-row 1 'A)) '())
          (list (view 'A 1 '(a0) 'active) (view 'P1 1 '() 'active) (view 'P2 1 '() 'active) (view 'P 1 '() 'active))
          '((move A P1 P2))
          '((move A P2) (move A P)) '()))

  ;; scenario-states : Scenario
  ;; As scenario-replace, but the peer trashes or archives A: either takes
  ;; A to revision 2 with its content and parent, in another state. A write
  ;; is refused on a trashed node and allowed on an archived one, so a
  ;; replace merged onto A trashed in one file can land on A archived in
  ;; the next (a sync that compares the base without its state).
  (define scenario-states
    (list "states" a-p-server a-p-views '((put-update A))
          '((trash A) (archive A)) '()))

  ;; scenario-of-name : String -> Scenario
  (define (scenario-of-name name)
    (or (find (lambda (sc) (string=? (scenario-name sc) name))
              (list scenario-replace scenario-replace-twice scenario-create scenario-link
                    scenario-move scenario-create-purged scenario-two-nodes scenario-trash-purge
                    scenario-create-replace scenario-move3 scenario-states))
        (assertion-violation 'scenario-of-name "no such scenario" name)))

  ;;; The world

  (define (make-world server wire client judged budgets ghost mode outside sent backup)
    (list server wire client judged budgets ghost mode outside sent backup))
  ;; world-server : World -> Server
  ;; world-wire : World -> (Listof Item)
  ;; world-client : World -> Client
  ;; world-budgets : World -> (List Natural Natural Natural Natural Natural Natural)
  ;;   peer, losses, restarts, restores, give-ups and upgrades left
  ;; world-ghost : World -> (Listof (Pair Symbol (Listof Symbol)))
  ;; world-mode : World -> (U 'old 'new)
  ;; world-outside : World -> (Listof Natural)
  (define (world-server w) (list-ref w 0))
  (define (world-wire w) (list-ref w 1))
  (define (world-client w) (list-ref w 2))
  (define (world-judged w) (list-ref w 3))
  (define (world-budgets w) (list-ref w 4))
  (define (world-ghost w) (list-ref w 5))
  (define (world-mode w) (list-ref w 6))
  (define (world-outside w) (list-ref w 7))
  ;; world-sent : World -> (Listof (Pair Symbol (U Mark 'none)))
  (define (world-sent w) (list-ref w 8))
  ;; world-backup : World -> (U Server #f)
  ;; Under (backup . any), the server as the run's one (backup) step found
  ;; it, or #f before; always #f under (backup . start).
  (define (world-backup w) (list-ref w 9))

  ;; sent-add : (Listof (Pair Symbol (U Mark 'none))) Symbol (U Mark 'none) -> (Listof ...)
  ;; S6's ghost: the (id . mark) of every copy sent with a mark not the
  ;; start's, a set. A copy with the start's mark is not kept: in the
  ;; start's file S2m asks what S6 would, and so a run with no restore has
  ;; this ghost empty, and its worlds as they were.
  (define (sent-add sent id mark)
    (if (or (eq? mark start-mark) (member (cons id mark) sent))
        sent
        (list-sort datum<? (cons (cons id mark) sent))))

  ;; variant : Config (U 'old 'new) -> Symbol
  ;; The server's variant that answers in MODE: the old build is v2's, a
  ;; server before this slice; the new build the run's.
  (define (variant cfg mode) (if (eq? mode 'old) 'v2 (config-ref cfg 'server)))

  ;; other-node : Config Symbol -> Symbol
  ;; The scenario's first node that is not NODE: where reuse-id's wrong
  ;; client sends a used ID on another node.
  (define (other-node cfg node)
    (car (find (lambda (n) (not (eq? (car n) node))) (server-nodes (scenario-server (config-scenario cfg))))))

  ;; remake : Server Nodes Links Changes Memo -> Server     the same file's (S's mark)
  (define (remake s nodes links changes memo) (list nodes links changes memo (server-mark s)))
  ;; server-nodes : Server -> (Listof (List Symbol (U Natural #f) Symbol (U Symbol #f) (Listof Symbol) String))
  ;; server-links : Server -> (Listof (List Symbol String Symbol))
  ;; server-changes : Server -> (Listof Row), newest first, Row as the header says
  ;; server-mark : Server -> Mark
  (define (server-nodes s) (list-ref s 0))
  (define (server-links s) (list-ref s 1))
  (define (server-changes s) (list-ref s 2))
  (define (server-memo s) (list-ref s 3))
  (define (server-mark s) (list-ref s 4))

  ;; marks : (Listof Mark)     in the order the file takes them: the start's, then one a restore
  (define marks '(m0 m1 m2 m3 m4))

  ;; mark-index : Mark -> Natural
  (define (mark-index m)
    (let loop ((ms marks) (i 0))
      (cond ((null? ms) (assertion-violation 'mark-index "no such mark" m))
            ((eq? (car ms) m) i)
            (else (loop (cdr ms) (+ i 1))))))

  ;; file-of : Scenario Mark -> Server     the scenario's start, a file with MARK
  (define (file-of sc mark) (append (scenario-server sc) (list mark)))

  (define (node-of s sym) (assq sym (server-nodes s)))
  (define (node-rev n) (list-ref n 1))
  (define (node-state n) (list-ref n 2))
  (define (node-parent n) (list-ref n 3))
  (define (node-content n) (list-ref n 4))
  (define (node-kind n) (list-ref n 5))

  (define (set-node s n)
    (remake s (map (lambda (old) (if (eq? (car old) (car n)) n old)) (server-nodes s))
                 (server-links s) (server-changes s) (server-memo s)))

  (define (row-seq r) (list-ref r 0))
  (define (row-node r) (list-ref r 1))
  (define (row-op r) (list-ref r 2))
  (define (row-rev r) (list-ref r 3))
  (define (row-type r) (list-ref r 4))
  (define (row-target r) (list-ref r 5))
  (define (row-id r) (list-ref r 6))
  (define (row-maker r) (list-ref r 7))
  (define (row-blind r) (list-ref r 8))

  ;; epoch : Server -> Natural     the count of change rows
  (define (epoch s) (length (server-changes s)))

  ;; add-row : Server Symbol String Natural (U String #f) (U Symbol #f) Symbol (U String #f) -> Server
  (define (add-row s node op rev type target maker blind)
    (remake s (server-nodes s) (server-links s)
                 (cons (list (+ (epoch s) 1) node op rev type target #f maker blind) (server-changes s))
                 (server-memo s)))

  ;; node-head : Server Symbol -> (U (List Natural String Symbol) #f)
  ;; As the store's node-head reads it: none for a node never made or
  ;; purged.
  (define (node-head s sym)
    (let ((n (node-of s sym)))
      (and (node-rev n) (not (eq? (node-state n) 'purged))
           (list (node-rev n) (node-kind n) (node-state n)))))

  ;; head-view : Server Symbol -> (U Head #f)
  ;; What a GET of the node shows, (rev content state parent), or #f for
  ;; its 404.
  (define (head-view s sym)
    (let ((n (node-of s sym)))
      (and (node-head s sym) (list (node-rev n) (node-content n) (node-state n) (node-parent n)))))

  (define (link-there? s source type target)
    (and (member (list source type target) (server-links s)) #t))

  ;; ancestors : Server Symbol -> (Listof Symbol)
  ;; The nodes above SYM, nearest first, as the store's ancestors answers.
  (define (ancestors s sym)
    (let loop ((p (node-parent (node-of s sym))) (acc '()) (k 0))
      (if (or (not p) (> k 64)) (reverse acc) (loop (node-parent (node-of s p)) (cons p acc) (+ k 1)))))

  ;;; The decisions, by the real functions

  ;; verdict-of : Server (U Symbol #f) Symbol String -> Verdict
  ;; parent-verdict on PARENT for CHILD of KIND, with the parent's
  ;; ancestors as judge-parent reads them.
  (define (verdict-of s parent child kind)
    (if (not parent)
        (parent-verdict #f #f '() (bv-of child) kind)
        (let ((h (node-head s parent)))
          (parent-verdict (bv-of parent) (and h (list (cadr h) (caddr h)))
                          (map bv-of (ancestors s parent)) (bv-of child) kind))))

  ;; lifecycle-decision : Server Request -> (values Symbol (U Symbol #f))
  ;; A trash's or a purge's command and the state it names, as
  ;; lifecycle-work asks node-command: what was found at its If-Match, the
  ;; stored state, the event, ok, and for a purge whether the node has
  ;; children.
  (define (lifecycle-decision s req)
    (let* ((op (request-operation req)) (node (request-node req)) (head (node-head s node)))
      (node-command (found (and head (car head)) (request-pre req)) (and head (caddr head)) op 'ok
                    (and (eq? op 'purge) (has-children? s node)))))

  ;; decide : Server Request -> Symbol
  ;; The command the route's work names, with no ID asked: put-work's,
  ;; move-work's, lifecycle-work's and link-work's facts, then node-command
  ;; or link-command.
  (define (decide s req)
    (let ((op (request-operation req)) (node (request-node req)) (pre (request-pre req)))
      (case op
        ((put)
         (let* ((head (node-head s node))
                (create? (eq? pre 'create))
                (found-kind (if create?
                                (found-for-create (and (node-rev (node-of s node)) #t))
                                (found (and head (car head)) pre)))
                (event (write-event 'put pre (if create? (node-kind (node-of s node)) #f)
                                    (and head (cadr head)) #f))
                (verdict (if create? (verdict-of s (request-parent req) node (node-kind (node-of s node))) 'ok)))
           (let-values (((command next) (node-command found-kind (and head (caddr head)) event verdict #f)))
             command)))
        ((move)
         (let* ((head (node-head s node))
                (verdict (if head (verdict-of s (request-parent req) node (cadr head)) 'ok)))
           (let-values (((command next) (node-command (found (and head (car head)) pre)
                                                      (and head (caddr head)) 'move verdict #f)))
             command)))
        ((trash purge)
         (let-values (((command next) (lifecycle-decision s req))) command))
        ((link unlink)
         (let* ((head (node-head s node))
                (type (car (request-link req))) (target (cadr (request-link req)))
                (target-head (and (eq? op 'link) (node-head s target))))
           (link-command (and head (caddr head)) (and target-head (caddr target-head)) op
                         (link-there? s node type target))))
        (else (assertion-violation 'decide "the model's client sends put, move, trash, purge, link and unlink"
                                   op)))))

  (define refusal-codes
    '((refuse-404 . not_found) (refuse-409 . kind_fixed) (refuse-412 . precondition_failed)
      (refuse-wrong-state . wrong_state) (refuse-invalid-parent . invalid_parent)
      (refuse-would-loop . would_loop) (refuse-has-children . has_children)))

  (define (refusal? command) (and (assq command refusal-codes) #t))

  ;; blindness : Server Request -> (U String #f)
  ;; S3's first two, judged as a put or a move applies: what its request
  ;; took the node to be is not the node it replaces, or it carries an
  ;; intent the node holds.
  (define (blindness s req)
    (let* ((n (node-of s (request-node req)))
           (create? (eq? (request-pre req) 'create))
           (now (if create? 'none (list (node-rev n) (node-content n) (node-state n) (node-parent n))))
           (held (if create? '() (node-content n)))
           (dup (find (lambda (m) (memq m held)) (request-carries req))))
      (cond ((not (equal? now (request-assumed req)))
             (s+ (sym->s (request-id req)) " replaced " (show now) " taking it for "
                 (show (request-assumed req))))
            (dup (s+ (sym->s (request-id req)) " carried " (sym->s dup) " onto a node that holds it"))
            (else #f))))

  ;; work : Server Request -> (values Server Symbol Any Natural)
  ;; The route's work: the command decided and performed on the storage,
  ;; with the answer's kind and argument, and the change rows it made.
  (define (work s req)
    (let* ((command (decide s req))
           (id (request-id req)) (node (request-node req)) (n (node-of s node))
           (op-string (request-op (request-operation req) (request-pre req))))
      (case command
        ((insert)
         (let ((blind (blindness s req)))
           (values (add-row (set-node s (list node 1 'active (request-parent req) (request-carries req)
                                              (node-kind n)))
                            node op-string 1 #f #f id blind)
                   'applied 1 1)))
        ((write move)
         (let ((blind (blindness s req)) (rev (+ (node-rev n) 1)))
           (values (add-row (set-node s (if (eq? command 'move)
                                            (list node rev (node-state n) (request-parent req)
                                                  (node-content n) (node-kind n))
                                            (list node rev (node-state n) (node-parent n)
                                                  (append (node-content n) (request-carries req))
                                                  (node-kind n))))
                            node op-string rev #f #f id blind)
                   'applied rev 1)))
        ((set-state)
         (let-values (((command next) (lifecycle-decision s req)))
           (let ((blind (blindness s req)) (rev (+ (node-rev n) 1)))
             (values (add-row (set-node s (list node rev next (node-parent n) (node-content n) (node-kind n)))
                              node op-string rev #f #f id blind)
                     'applied rev 1))))
        ((purge)
         ;; as the peer's purge: the node emptied at its revision plus one,
         ;; its links gone; the answer a 204, no revision
         (let* ((blind (blindness s req)) (rev (+ (node-rev n) 1))
                (s2 (set-node s (list node rev 'purged #f '() (node-kind n)))))
           (values (add-row (remake s2 (server-nodes s2)
                                         (filter (lambda (l) (not (or (eq? (car l) node) (eq? (caddr l) node))))
                                                 (server-links s2))
                                         (server-changes s2) (server-memo s2))
                            node op-string rev #f #f id blind)
                   'applied #f 1)))
        ((link unlink)
         (let* ((type (car (request-link req))) (target (cadr (request-link req)))
                (l (list node type target))
                (links (if (eq? command 'link)
                           (list-sort datum<? (cons l (server-links s)))
                           (remove l (server-links s))))
                (s2 (remake s (server-nodes s) links (server-changes s) (server-memo s))))
           (values (add-row s2 node op-string (node-rev n) type target id #f) 'applied #f 1)))
        ((keep) (values s 'kept #f 0))
        (else
         (if (refusal? command)
             (values s 'refused (cdr (assq command refusal-codes)) 0)
             (assertion-violation 'work "no action for this command" command))))))

  ;; stamp : Symbol Server Symbol -> Server
  ;; request-step's stamp, on server variant V: the ID on the work's one
  ;; new row, the newest. v6-none stamps nothing; v6-wrong stamps the row
  ;; before it, when it has no ID (the shell's UPDATE ... AND request IS
  ;; NULL); v6-purge stamps nothing when the new row is a purge's.
  (define (stamp v s id)
    (let* ((target (case v
                     ((v6-none) #f)
                     ((v6-wrong) (- (epoch s) 1))
                     ((v6-purge) (if (string=? (row-op (car (server-changes s))) "purge") #f (epoch s)))
                     (else (epoch s)))))
      (remake s (server-nodes s) (server-links s)
                   (map (lambda (r)
                          (if (and target (= (row-seq r) target) (not (row-id r)))
                              (list (row-seq r) (row-node r) (row-op r) (row-rev r) (row-type r)
                                    (row-target r) id (row-maker r) (row-blind r))
                              r))
                        (server-changes s))
                   (server-memo s))))

  ;; id-row : Server Symbol -> (U Row #f)     the change row that holds ID
  (define (id-row s id) (find (lambda (r) (eq? (row-id r) id)) (server-changes s)))

  ;; row-list : Row -> ChangeRow     as (techo request-id) takes it
  (define (row-list r)
    (list (bv-of (row-node r)) (row-op r) (row-rev r) (row-type r)
          (and (row-target r) (bv-of (row-target r)))))

  ;; req-list : Request -> (techo request-id)'s Request
  (define (req-list req)
    (let ((l (request-link req)))
      (list (bv-of (request-node req)) (request-operation req) (request-pre req)
            (and l (car l)) (and l (bv-of (cadr l))))))

  ;; v7-command : Server Row Request -> Symbol
  ;; V7's mutant, built on the real request-command: a link's row is the
  ;; same only at the source's revision as the replay's job reads it.
  (define (v7-command s row req)
    (let ((cmd (request-command (row-list row) (req-list req))))
      (if (and (eq? cmd 'replay) (memq (request-operation req) '(link unlink))
               (not (eqv? (row-rev row) (node-rev (node-of s (request-node req))))))
          (let-values (((next command) (request-step 'used 'other))) command)
          cmd)))

  ;; server-receive : Symbol Server Request -> (values Server Answer)
  ;; A copy of REQ in its job: the lookup, then the work, then the stamp,
  ;; as the table names them; with the server's variant V:
  ;;   v1  the precondition judged before the lookup: a 412 first
  ;;   v2  a server before this slice: no lookup, no stamp, no echo
  ;;   v3  the echo only on an answer that stamped or replayed (K3)
  ;;   v4  a refusal remembered: the ID kept with it, and answered again
  ;;   v6-none, v6-wrong  the stamp on no row, or on the row before
  ;;   v6-purge  no stamp on a purge's row (the review of task 10-6)
  ;;   v7  a link's revision compared (v7-command)
  ;; MARK is the copy's (none for a client that sends none). Slice 11: every
  ;; answer carries the file's mark, read in the same job as its data (the
  ;; work's: a restore never comes between); a copy whose mark is not the
  ;; file's is refused restored, with the echo, after the request ID (a
  ;; replay wins) and before the node: nothing written, no ID kept. A copy
  ;; with no mark is judged as before. The wrong servers:
  ;;   mark-ignored  the mark shown and never judged (today's build, on a write)
  ;;   mark-after    the mark judged once the work is done and stamped
  ;;   mark-first    the mark judged before the request ID (a replay refused)
  ;;   mark-late     as the right one; its answers take the file's mark as
  ;;                 they are delivered (model-next), not as they are made
  ;; v2, a server before slice 10, judges and shows no mark.
  (define (server-receive v s req mark)
    (let* ((id (request-id req)) (m (server-mark s))
           (other-mark? (and (not (memq v '(v2 mark-ignored))) (not (eq? mark 'none)) (not (eq? mark m)))))
      (define (answer kind arg stamped?)
        (marked (list kind arg (case v ((v2) #f) ((v3) stamped?) (else #t)))
                (if (eq? v 'v2) start-mark m)))
      (define (restored) (answer 'refused 'restored #t))
      (cond
       ((eq? v 'v2)
        (let-values (((s2 kind arg made) (work s req)))
          (values s2 (answer kind arg #f))))
       ((and (eq? v 'mark-first) other-mark?)
        (values s (restored)))
       ((and (eq? v 'v1) (eq? (decide s req) 'refuse-412))
        (values s (answer 'refused 'precondition_failed #f)))
       ((and (eq? v 'v4) (assq id (server-memo s)))
        => (lambda (m) (values s (answer 'refused (cdr m) #t))))
       (else
        (let* ((row (id-row s id))
               (cmd (if (and row (eq? v 'v7))
                        (v7-command s row req)
                        (request-command (and row (row-list row)) (req-list req)))))
          (case cmd
            ((replay) (values s (answer 'replay (row-rev row) #t)))
            ((refuse-reused) (values s (answer 'refused 'request_id_reused #f)))
            ((apply)
             (if (and other-mark? (not (eq? v 'mark-after)))
                 (values s (restored))
                 (let-values (((s2 kind arg made) (work s req)))
                   (let-values (((next command) (request-step 'unused (request-made made))))
                     (let* ((s3 (if (eq? command 'stamp) (stamp v s2 id) s2))
                            (s4 (if (and (eq? v 'v4) (eq? kind 'refused))
                                    (remake s3 (server-nodes s3) (server-links s3) (server-changes s3)
                                            (list-sort datum<? (cons (cons id arg) (server-memo s3))))
                                    s3)))
                       (values s4 (if other-mark? (restored) (answer kind arg (eq? command 'stamp)))))))))
            (else (assertion-violation 'server-receive "no action for this command" cmd))))))))

  ;; server-lookup : Symbol Server Symbol -> (U (List 'found Natural [Mark]) (List 'unknown Symbol [Mark]))
  ;; GET /v1/requests/{id} on server variant V: the item's revision, or the
  ;; lookup's own 404, each with the file's mark (left out when the
  ;; start's); a server before this slice has no such route (not_found).
  (define (server-lookup v s id)
    (cond ((eq? v 'v2) (list 'unknown 'not_found))
          ((id-row s id) => (lambda (r) (marked (list 'found (row-rev r)) (server-mark s))))
          (else (marked (list 'unknown 'unknown_request) (server-mark s)))))

  ;;; The peer: another device, writing at the head, through the real tables

  (define (has-children? s sym)
    (exists (lambda (n) (and (eq? (node-parent n) sym) (node-rev n) (not (eq? (node-state n) 'purged))))
            (server-nodes s)))

  ;; peer-apply : Server (List Symbol ...) Symbol -> (U Server #f)
  ;; The peer's act, at the node's head, when its table allows it; #f when
  ;; it would be refused (the peer then does something else). MARK is its
  ;; write's content.
  (define (peer-apply s act mark)
    (let* ((what (car act)) (sym (cadr act)) (head (node-head s sym)) (n (node-of s sym)))
      (case what
        ((write)
         (and head
              (let-values (((command next) (node-command 'match (caddr head) 'replace 'ok #f)))
                (and (eq? command 'write)
                     (add-row (set-node s (list sym (+ (node-rev n) 1) (node-state n) (node-parent n)
                                                (append (node-content n) (list mark)) (node-kind n)))
                              sym "update" (+ (node-rev n) 1) #f #f 'peer #f)))))
        ((create)
         (let ((parent (caddr act)))
           (let-values (((command next)
                         (node-command (found-for-create (and (node-rev n) #t)) #f 'create
                                       (verdict-of s parent sym (node-kind n)) #f)))
             (and (eq? command 'insert)
                  (add-row (set-node s (list sym 1 'active parent (list mark) (node-kind n)))
                           sym "create" 1 #f #f 'peer #f)))))
        ((move)
         (and head
              (let-values (((command next) (node-command 'match (caddr head) 'move
                                                         (verdict-of s (caddr act) sym (cadr head)) #f)))
                (and (eq? command 'move)
                     (add-row (set-node s (list sym (+ (node-rev n) 1) (node-state n) (caddr act)
                                                (node-content n) (node-kind n)))
                              sym "move" (+ (node-rev n) 1) #f #f 'peer #f)))))
        ((trash untrash archive unarchive purge)
         (and head
              (let-values (((command next) (node-command 'match (caddr head) what 'ok
                                                         (has-children? s sym))))
                (case command
                  ((set-state)
                   (add-row (set-node s (list sym (+ (node-rev n) 1) next (node-parent n) (node-content n)
                                              (node-kind n)))
                            sym (request-op what (node-rev n)) (+ (node-rev n) 1) #f #f 'peer #f))
                  ((purge)
                   (let ((s2 (set-node s (list sym (+ (node-rev n) 1) 'purged #f '() (node-kind n)))))
                     (add-row (remake s2 (server-nodes s2)
                                           (filter (lambda (l) (not (or (eq? (car l) sym) (eq? (caddr l) sym))))
                                                   (server-links s2))
                                           (server-changes s2) (server-memo s2))
                              sym "purge" (+ (node-rev n) 1) #f #f 'peer #f)))
                  (else #f)))))
        ((link unlink)
         (let* ((type (caddr act)) (target (cadddr act)) (target-head (node-head s target))
                (command (link-command (and head (caddr head)) (and target-head (caddr target-head))
                                       what (link-there? s sym type target)))
                (l (list sym type target)))
           (and (eq? command what)
                (add-row (remake s (server-nodes s)
                                      (if (eq? what 'link)
                                          (list-sort datum<? (cons l (server-links s)))
                                          (remove l (server-links s)))
                                      (server-changes s) (server-memo s))
                         sym (request-op what #f) (node-rev n) type target 'peer #f))))
        (else (assertion-violation 'peer-apply "no such act" act)))))

  ;;; The wire

  (define (wire-add item wire)
    (let loop ((w wire))
      (cond ((null? w) (list item))
            ((datum<? item (car w)) (cons item w))
            (else (cons (car w) (loop (cdr w)))))))

  ;; wire-remove : Item Wire -> Wire     one copy of ITEM removed
  (define (wire-remove item wire)
    (cond ((null? wire) '())
          ((equal? item (car wire)) (cdr wire))
          (else (cons (car wire) (wire-remove item (cdr wire))))))

  (define (distinct items)
    (fold-right (lambda (x acc) (if (and (pair? acc) (equal? x (car acc))) acc (cons x acc))) '() items))

  (define (outstanding wire id)
    (length (filter (lambda (item) (eq? (cadr item) id)) wire)))

  ;; The items, each with the copy's mark as its last element, left out
  ;; when it is the start's, so a label from before slice 11 reads as it
  ;; did: (copy id [how] [mark]), (answer id answer clock [mark]).
  (define (how? x) (and (memq x '(if-match node)) #t))

  ;; copy-item : Symbol (U Symbol #f) (U Mark 'none) -> Item
  (define (copy-item id how mark)
    (append (list 'copy id) (if how (list how) '()) (if (eq? mark start-mark) '() (list mark))))

  ;; item-how : Item -> (U Symbol #f)     a copy's: reuse-id's HOW
  (define (item-how item) (find how? (cddr item)))

  ;; item-mark : Item -> (U Mark 'none)     a copy's
  (define (item-mark item) (or (find (lambda (x) (not (how? x))) (cddr item)) start-mark))

  ;; answer-item : Symbol Answer Natural (U Mark 'none) -> Item
  (define (answer-item id a clock mark)
    (append (list 'answer id a clock) (if (eq? mark start-mark) '() (list mark))))

  ;; answer-item-mark : Item -> (U Mark 'none)     the mark of the copy it answers
  (define (answer-item-mark item) (if (pair? (cddddr item)) (car (cddddr item)) start-mark))

  ;; The send bound's key: a copy with another mark is another message, not
  ;; answered alike (a restored refusal to one says nothing of the other).
  (define (judge-key id mark) (if (eq? mark start-mark) id (list id mark)))

  (define (judged-of judged key) (cond ((assoc key judged) => cdr) (else -1)))

  (define (judged-set judged key e)
    (list-sort datum<? (cons (cons key (max e (judged-of judged key)))
                             (filter (lambda (p) (not (equal? (car p) key))) judged))))

  (define (budget-index which)
    (case which ((peer) 0) ((losses) 1) ((restarts) 2) ((restores) 3) ((give-ups) 4) ((upgrades) 5)))
  (define (budget b which) (list-ref b (budget-index which)))
  (define (budget-less b which)
    (let ((i (budget-index which)))
      (let loop ((k 0) (b b))
        (if (= k i) (cons (- (car b) 1) (cdr b)) (cons (car b) (loop (+ k 1) (cdr b)))))))

  ;;; The start and the steps

  ;; model-start : Config -> World
  ;; The file at the start has the start's mark. A server that shows no mark
  ;; (v2, the old build) is never restored: its answers are taken for the
  ;; start's mark's, true only while the mark is not changed.
  (define (model-start cfg)
    (let ((sc (config-scenario cfg)))
      (when (and (> (config-ref cfg 'restores) 0)
                 (or (eq? (config-ref cfg 'mode) 'old) (eq? (config-ref cfg 'server) 'v2)))
        (assertion-violation 'model-start "a server that shows no mark is never restored" cfg))
      (make-world (file-of sc start-mark) '()
                  (client-start (scenario-views sc) (scenario-script sc) (car all-ids) (start-contract cfg))
                  '()
                  (list (config-ref cfg 'peer) (config-ref cfg 'losses) (config-ref cfg 'restarts)
                        (config-ref cfg 'restores) (config-ref cfg 'give-ups) (config-ref cfg 'upgrades))
                  '()
                  (config-ref cfg 'mode)
                  '()
                  '()
                  #f)))

  ;; clock : Config Server (U 'old 'new) -> Natural
  ;; What an answer is judged at: the epoch, plus one once the run's old
  ;; build was upgraded. It grows by one at each change, the upgrade one.
  ;; Under upgrade-seen #f the upgrade is not counted: a client that sends
  ;; again only on a change it can see (the final check's own variant).
  ;; A restore changes every answer too, and puts the epoch back: each of
  ;; the file's marks adds a thousand, more than any run's change rows.
  (define (clock cfg s mode)
    (+ (epoch s) (if (and (eq? mode 'new) (eq? (config-ref cfg 'mode) 'old) (config-ref cfg 'upgrade-seen))
                     1 0)
       (* 1000 (mark-index (server-mark s)))))

  (define (ids-left cfg c) (< (length (client-entries c)) (config-ref cfg 'ids)))
  (define (new-id c) (list-ref all-ids (length (client-entries c))))

  (define (request-of c id) (entry-request (client-entry c id)))

  ;; reused-request : Config Request Symbol -> Request
  ;; reuse-id's wrong request: REQ's ID on another put. HOW if-match: its
  ;; If-Match one up, or 1 for a create; node: the same on the scenario's
  ;; other node.
  (define (reused-request cfg req how)
    (let ((pre (request-pre req)))
      (make-request (request-id req) 'put
                    (if (eq? how 'node) (other-node cfg (request-node req)) (request-node req))
                    (cond ((eq? how 'node) pre) ((eq? pre 'create) 1) (else (+ pre 1)))
                    #f (request-carries req) (request-assumed req) (request-parent req) '())))

  ;; copy-request : Config Client Item -> Request     the request a copy on the wire carries
  (define (copy-request cfg c item)
    (let ((req (request-of c (cadr item))) (how (item-how item)))
      (if how (reused-request cfg req how) req)))

  (define (client-ids c) (map (lambda (e) (request-id (entry-request e))) (client-entries c)))

  (define (rows-made-by s id) (filter (lambda (r) (eq? (row-maker r) id)) (server-changes s)))

  ;; unknown-own : Config Server Client Symbol -> (Listof Symbol)
  ;; The client's own requests that have made a change on NODE, and that
  ;; the client does not believe landed: what a merge frozen now would not
  ;; know of.
  (define (unknown-own cfg s c node)
    (let ((flags (config-ref cfg 'flags)))
      (filter (lambda (id)
                (and (exists (lambda (r) (eq? (row-node r) node)) (rows-made-by s id))
                     (not (pair? (client-belief flags c (client-entry c id))))))
              (client-ids c))))

  ;; model-next : Config World -> (Listof (Pair Label World))
  (define (model-next cfg w)
    (let* ((s (world-server w)) (wire (world-wire w)) (c (world-client w))
           (judged (world-judged w)) (b (world-budgets w)) (ghost (world-ghost w)) (mode (world-mode w))
           (outside (world-outside w)) (v (variant cfg mode)) (sent (world-sent w)) (backup (world-backup w))
           (flags (config-ref cfg 'flags)) (sc (config-scenario cfg))
           (items (distinct wire))
           (copies (filter (lambda (i) (eq? (car i) 'copy)) items))
           (answers (filter (lambda (i) (eq? (car i) 'answer)) items)))
      (define (world s wire c judged b) (make-world s wire c judged b ghost mode outside sent backup))
      (append
       ;; a copy reaches the server
       (map (lambda (item)
              (let ((id (cadr item)) (m (item-mark item)))
                (let-values (((s2 a) (server-receive v s (copy-request cfg c item) m)))
                  (cons (cons 'arrive (cdr item))
                        (make-world s2 (wire-add (answer-item id a (clock cfg s2 mode) m) (wire-remove item wire))
                                    c judged b ghost mode
                                    (if (and (eq? v 'v2) (> (epoch s2) (epoch s))) (cons (epoch s2) outside) outside)
                                    sent backup)))))
            copies)
       ;; an answer reaches the client, or is lost; mark-late's takes the
       ;; file's mark as it is delivered
       (apply append
              (map (lambda (item)
                     (let* ((id (cadr item)) (e (cadddr item))
                            (a (if (eq? v 'mark-late)
                                   (marked (list (car (caddr item)) (cadr (caddr item)) (caddr (caddr item)))
                                           (server-mark s))
                                   (caddr item))))
                       (cons (cons (list 'deliver id a)
                                   (world s (wire-remove item wire) (client-receive flags c id a)
                                          (judged-set judged (judge-key id (answer-item-mark item)) e) b))
                             (if (> (budget b 'losses) 0)
                                 (list (cons (list 'lose id (caddr item))
                                             (world s (wire-remove item wire) c judged (budget-less b 'losses))))
                                 '()))))
                   answers))
       ;; a copy is lost
       (if (> (budget b 'losses) 0)
           (map (lambda (item)
                  (cons (cons 'drop (cdr item))
                        (world s (wire-remove item wire) c judged (budget-less b 'losses))))
                copies)
           '())
       ;; the client restarts: every answer in flight is lost
       (if (and (> (budget b 'restarts) 0) (pair? answers))
           (list (cons '(restart)
                       (world s (filter (lambda (i) (eq? (car i) 'copy)) wire) c judged
                              (budget-less b 'restarts))))
           '())
       ;; a backup is taken, once a run, under (backup . any): the server
       ;; as it is now, to be put back by a restore
       (if (and (eq? (config-ref cfg 'backup) 'any) (not backup) (> (budget b 'restores) 0))
           (list (cons '(backup) (make-world s wire c judged b ghost mode outside sent s)))
           '())
       ;; the server is restored from a backup (rule 7's limit): the start's
       ;; under (backup . start), else the one the (backup) step took; it
       ;; takes a mark it never had, as techo restore marks the file afresh
       ;; each time (under (restore-mark . kept), a wrong restore, the
       ;; backup's own mark: never the real one's)
       (if (and (> (budget b 'restores) 0) (or (eq? (config-ref cfg 'backup) 'start) backup))
           (let* ((m (list-ref marks (+ 1 (- (config-ref cfg 'restores) (budget b 'restores)))))
                  (file (if (eq? (config-ref cfg 'backup) 'start)
                            (file-of sc m)
                            (list (server-nodes backup) (server-links backup) (server-changes backup)
                                  (server-memo backup)
                                  (if (eq? (config-ref cfg 'restore-mark) 'kept) (server-mark backup) m)))))
             (list (cons '(restore) (world file wire c judged (budget-less b 'restores)))))
           '())
       ;; slice 11's sync: the client reads each node it has a request on
       (if (client-may-sync? flags c)
           (list (cons '(sync)
                       (world s wire
                              (client-sync flags c (map (lambda (n) (cons n (head-view s n))) (client-sync-nodes c))
                                           (server-mark s))
                              judged b)))
           '())
       ;; the old build is upgraded to the new, on the same data
       (if (and (eq? mode 'old) (> (budget b 'upgrades) 0))
           (list (cons '(upgrade) (make-world s wire c judged (budget-less b 'upgrades) ghost 'new outside sent backup)))
           '())
       ;; the peer
       (if (> (budget b 'peer) 0)
           (let ((mark (list-ref '(p1 p2 p3 p4) (- (config-ref cfg 'peer) (budget b 'peer)))))
             (fold-right (lambda (act acc)
                           (let ((s2 (peer-apply s act mark)))
                             (if s2
                                 (cons (cons (cons 'peer act) (world s2 wire c judged (budget-less b 'peer)))
                                       acc)
                                 acc)))
                         '() (scenario-peer sc)))
           '())
       ;; the client sends, or sends again
       (fold-right (lambda (id acc)
                     (let ((m (client-copy-mark flags c id)))
                       (if (and (< (outstanding wire id) (config-ref cfg 'copies))
                                (< (judged-of judged (judge-key id m)) (clock cfg s mode)))
                           (cons (cons (list 'send id)
                                       (make-world s (wire-add (copy-item id #f m) wire) (client-sent flags c id) judged b
                                                   ghost mode outside (sent-add sent id m) backup))
                                 acc)
                           acc)))
                   '() (client-would-send flags c))
       ;; reuse-id's wrong client: a used ID sent on another put
       (if (memq 'reuse-id flags)
           (apply append
                  (map (lambda (id)
                         (if (and (eq? (request-operation (request-of c id)) 'put)
                                  (< (outstanding wire id) (config-ref cfg 'copies)))
                             (map (lambda (how)
                                    (cons (list 'reuse id how)
                                          (world s (wire-add (copy-item id how (client-copy-mark flags c id)) wire) c judged b)))
                                  '(if-match node))
                             '()))
                       (client-ids c)))
           '())
       ;; the user gives a request up, with or without a successor
       (apply append
              (map (lambda (id)
                     (cons (cons (list 'give-up id) (world s wire (client-give-up c id #f) judged (budget-less b 'give-ups)))
                           (if (and (ids-left cfg c) (client-successor? (request-of c id)))
                               (let ((new (new-id c)))
                                 (list (cons (list 'give-up id new)
                                             (world s wire (client-give-up c id new) judged (budget-less b 'give-ups)))))
                               '())))
                   (if (> (budget b 'give-ups) 0) (client-may-give-up flags c) '())))
       ;; rule 9: the head read before the lookups
       (fold-right (lambda (node acc)
                     (let ((c2 (client-read-at flags c node (head-view s node) (server-mark s))))
                       (if (equal? c2 c) acc (cons (cons (list 'read node) (world s wire c2 judged b)) acc))))
                   '() (client-settling flags c))
       ;; rule 2: the lookup for a given-up request
       (fold-right (lambda (id acc)
                     (let* ((a (server-lookup v s id))
                            (c2 (client-lookup-answer flags c id a)))
                       (if (equal? c2 c)
                           acc
                           (cons (cons (list 'ask id a) (world s wire c2 judged b)) acc))))
                   '() (client-may-ask flags c))
       ;; the covered rule's probe: the lookup for x0, an ID no request uses
       (if (client-may-probe? flags c)
           (let* ((a (server-lookup v s 'x0)) (c2 (client-probe flags c a)))
             (if (equal? c2 c) '() (list (cons (list 'probe a) (world s wire c2 judged b)))))
           '())
       ;; rule 4: a merge, on each node that has one
       (if (ids-left cfg c)
           (fold-right (lambda (id acc)
                         (let* ((node (request-node (request-of c id))) (head (head-view s node)))
                           (if head
                               (let* ((new (new-id c))
                                      (unknown (unknown-own cfg s c node)))
                                 (cons (cons (list 'merge id new)
                                             (make-world s wire (client-merge flags c id head new (server-mark s)) judged b
                                                         (if (null? unknown)
                                                             ghost
                                                             (list-sort datum<? (cons (cons new unknown) ghost)))
                                                         mode outside sent backup))
                                       acc))
                               acc)))
                       '() (client-mergeable flags c))
           '())
       ;; the script's next intent
       (let ((open (if (ids-left cfg c)
                       (filter (lambda (n) (head-view s n)) (map car (server-nodes s)))
                       '())))
         (if (and (ids-left cfg c) (client-may-next flags c (scenario-script sc) open))
             (let ((new (new-id c)))
               (list (cons (list 'next new)
                           (world s wire (client-next-intent c (scenario-script sc) new) judged b))))
             '())))))

  ;;; The properties

  (define (join strs sep)
    (if (null? strs) "" (fold-left (lambda (acc x) (s+ acc sep x)) (car strs) (cdr strs))))

  ;; first-of : (Listof (U String #f)) -> (U String #f)
  (define (first-of xs) (find string? xs))

  ;; s1 : Config World -> (U String #f)
  (define (s1 cfg w)
    (let* ((s (world-server w)) (c (world-client w)) (rows (server-changes s))
           (with-id (filter row-id rows)))
      (first-of
       (append
        (map (lambda (r)
               (cond ((> (length (filter (lambda (q) (eq? (row-id q) (row-id r))) with-id)) 1)
                      (s+ "S1: " (sym->s (row-id r)) " is on two changes"))
                     ((not (eq? (row-maker r) (row-id r)))
                      (s+ "S1: " (sym->s (row-id r)) " is on change " (number->string (row-seq r))
                          ", which " (sym->s (row-maker r)) " made"))
                     (else #f)))
             with-id)
        (map (lambda (id)
               (and (> (length (filter (lambda (r) (not (memv (row-seq r) (world-outside w))))
                                       (rows-made-by s id)))
                       1)
                    (s+ "S1: " (sym->s id) " changed the server twice")))
             (client-ids c))))))

  ;; s1o : Config World -> (U String #f)
  ;; S1's "twice", the changes of a server without the contract counted
  ;; too: a limit, run alone.
  (define (s1o cfg w)
    (let ((s (world-server w)))
      (first-of
       (map (lambda (id)
              (let ((made (rows-made-by s id)))
                (and (> (length made) 1)
                     (s+ "S1o: " (sym->s id) " changed the server "
                         (number->string (length made)) " times, "
                         (number->string (length (filter (lambda (r) (memv (row-seq r) (world-outside w))) made)))
                         " of them on a build without the contract"))))
            (client-ids (world-client w))))))

  (define (s2 cfg w kept?)
    (let* ((s (world-server w)) (c (world-client w)) (flags (config-ref cfg 'flags)))
      (first-of
       (map (lambda (e)
              (let* ((id (request-id (entry-request e))) (b (client-belief flags c e))
                     (made (rows-made-by s id)))
                (cond (kept?
                       (and (eq? b 'kept) (pair? made)
                            (s+ "S2k: " (sym->s id) " was resolved kept, and changed the server at "
                                (number->string (row-rev (car made))))))
                      ((pair? b)
                       (cond ((null? made) (s+ "S2: " (sym->s id) " is believed landed, and made no change"))
                             ((and (cadr b) (not (= (cadr b) (row-rev (car made)))))
                              (s+ "S2: " (sym->s id) " is believed landed at " (number->string (cadr b))
                                  ", and made revision " (number->string (row-rev (car made)))))
                             (else #f)))
                      ((eq? b 'never)
                       (and (pair? made)
                            (s+ "S2: " (sym->s id) " is believed never to land, and landed at "
                                (number->string (row-rev (car made))))))
                      (else #f))))
            (client-entries c)))))

  (define (s3 cfg w)
    (let* ((s (world-server w)) (ids (client-ids (world-client w))))
      (first-of
       (append
        (map (lambda (r) (and (memq (row-maker r) ids) (row-blind r) (s+ "S3: " (row-blind r))))
             (server-changes s))
        ;; a base is stale in the file that holds the changes it missed: a
        ;; restore that removed them leaves none (with no restore, every
        ;; ID the ghost names is on a change, as it was at the merge)
        (map (lambda (g)
               (let ((there (filter (lambda (id) (pair? (rows-made-by s id))) (cdr g))))
                 (and (pair? (rows-made-by s (car g))) (pair? there)
                      (s+ "S3: " (sym->s (car g)) " was merged from a stale base: it did not know "
                          (join (map sym->s there) " and ") " had landed"))))
             (world-ghost w))))))

  ;; s2m : Config World -> (U String #f)
  ;; S2 across a restore: every landed answer the client holds (applied,
  ;; replay, found) whose mark is the file's now is true of it, its
  ;; request's change at the revision it names, whether or not it settles
  ;; the request (M5): it is the server's word, read with its mark. One from
  ;; a file no longer serving is about that file, which the model no longer
  ;; holds, and any answer from now on tells the client of the new one. A
  ;; never belief is judged as S2 judges it, whatever file it came from.
  (define (s2m cfg w)
    (let* ((s (world-server w)) (c (world-client w)) (flags (config-ref cfg 'flags)) (m (server-mark s)))
      (first-of
       (map (lambda (e)
              (let* ((id (request-id (entry-request e))) (made (rows-made-by s id))
                     (here (filter (lambda (a) (and (memq (car a) '(applied replay found)) (eq? (answer-mark a) m)))
                                   (entry-answers e)))
                     (wrong (find (lambda (a) (or (null? made) (and (cadr a) (not (= (cadr a) (row-rev (car made)))))))
                                  here)))
                (cond (wrong
                       (if (null? made)
                           (s+ "S2m: " (sym->s id) " holds an answer that it landed in the file now serving,"
                               " and made no change")
                           (s+ "S2m: " (sym->s id) " holds an answer that it landed at " (number->string (cadr wrong))
                               " in the file now serving, and made revision " (number->string (row-rev (car made))))))
                      ((eq? (client-belief flags c e) 'never)
                       (and (pair? made)
                            (s+ "S2m: " (sym->s id) " is believed never to land, and landed at "
                                (number->string (row-rev (car made))))))
                      (else #f))))
            (client-entries c)))))

  (define (s4 cfg w)
    (let* ((s (world-server w)) (c (world-client w)) (flags (config-ref cfg 'flags)) (ids (client-ids c)))
      (first-of
       (map (lambda (n)
              (let* ((sym (car n)) (mine (client-mine flags c sym))
                     (made-by-me? (exists (lambda (r) (and (eq? (row-node r) sym) (string=? (row-op r) "create")
                                                           (memq (row-maker r) ids)))
                                          (server-changes s))))
                (cond ((and (eq? mine 'mine) (not made-by-me?))
                       (s+ "S4: the client takes " (sym->s sym) " for its own, and none of its IDs made it"))
                      ((and (eq? mine 'not-mine) made-by-me?)
                       (s+ "S4: the client takes " (sym->s sym) " for another's, and one of its IDs made it"))
                      (else #f))))
            (server-nodes s)))))

  ;; s4m : Config World -> (U String #f)
  ;; S4 across a restore: "mine" is judged only when a landed answer to one
  ;; of the client's creates of the node carries the file's mark now (else
  ;; it is of a file no longer serving); "not mine" as S4 judges it.
  (define (s4m cfg w)
    (let* ((s (world-server w)) (c (world-client w)) (flags (config-ref cfg 'flags)) (ids (client-ids c))
           (m (server-mark s)))
      (first-of
       (map (lambda (n)
              (let* ((sym (car n)) (mine (client-mine flags c sym))
                     (made-by-me? (exists (lambda (r) (and (eq? (row-node r) sym) (string=? (row-op r) "create")
                                                           (memq (row-maker r) ids)))
                                          (server-changes s)))
                     (mine-here? (exists (lambda (e)
                                           (let ((r (entry-request e)))
                                             (and (eq? (request-node r) sym) (eq? (request-pre r) 'create)
                                                  (exists (lambda (a) (and (memq (car a) '(applied replay found))
                                                                           (eq? (answer-mark a) m)))
                                                          (entry-answers e)))))
                                         (client-entries c))))
                (cond ((and (eq? mine 'mine) mine-here? (not made-by-me?))
                       (s+ "S4m: the client takes " (sym->s sym) " for its own in the file now serving, and none of its IDs made it"))
                      ((and (eq? mine 'not-mine) made-by-me?)
                       (s+ "S4m: the client takes " (sym->s sym) " for another's, and one of its IDs made it"))
                      (else #f))))
            (server-nodes s)))))

  ;; s6 : Config World -> (U String #f)
  ;; A landed belief is kept (slice 11, the owner's N9): a request the
  ;; client believes landed, with nothing of it on the wire, made a change
  ;; in the file now serving, unless no copy of it was ever sent with that
  ;; file's mark, or with none: then the restore removed it, and it was not
  ;; sent again since. In the start's file S2m asks it (world-sent keeps no
  ;; copy with the start's mark).
  (define (s6 cfg w)
    (let* ((s (world-server w)) (c (world-client w)) (flags (config-ref cfg 'flags)) (m (server-mark s))
           (sent (world-sent w)))
      (first-of
       (map (lambda (e)
              (let ((id (request-id (entry-request e))))
                (and (pair? (client-belief flags c e))
                     (= 0 (outstanding (world-wire w) id))
                     (or (member (cons id m) sent) (member (cons id 'none) sent))
                     (null? (rows-made-by s id))
                     (s+ "S6: " (sym->s id) " is believed landed, a copy of it went to the file now serving,"
                         " and it made no change there"))))
            (client-entries c)))))

  ;; s6k : Config World -> (U String #f)
  ;; S6's sibling for a kept belief: a request the client believes kept,
  ;; with nothing of it on the wire, of which a copy went out with the
  ;; file's mark (or with none), holds a kept answer from that file: a
  ;; link's PUT that found the link, or an unlink's 404, echoed and carrying
  ;; the file's mark. A kept answer is a fact of the file it came from (the
  ;; link there, or not, as it answered): one from a file a restore replaced
  ;; says nothing of the request sent again to the file now serving. (The
  ;; link itself is no test: the peer may change it after a true answer.)
  (define (s6k cfg w)
    (let* ((s (world-server w)) (c (world-client w)) (flags (config-ref cfg 'flags)) (m (server-mark s))
           (sent (world-sent w)))
      (first-of
       (map (lambda (e)
              (let* ((r (entry-request e)) (id (request-id r)) (op (request-operation r)))
                (and (eq? (client-belief flags c e) 'kept)
                     (= 0 (outstanding (world-wire w) id))
                     (or (member (cons id m) sent) (member (cons id 'none) sent))
                     (not (exists (lambda (a) (and (eq? (answer-mark a) m) (caddr a)
                                                   (or (eq? (car a) 'kept)
                                                       (and (eq? op 'unlink) (eq? (car a) 'refused)
                                                            (eq? (cadr a) 'not_found)))))
                                  (entry-answers e)))
                     (s+ "S6k: " (sym->s id) " is believed kept, a copy of it went to the file now serving,"
                         " and that file never answered it kept"))))
            (client-entries c)))))

  ;; r2 : Config World -> (U String #f)
  ;; Slice 11's order: a copy of a write that landed in the file now
  ;; serving is never answered restored (a replay wins over the mark). An
  ;; answer on the wire judged at the clock now (nothing changed since it
  ;; was made) that refused its copy as restored, its ID on a change now.
  (define (r2 cfg w)
    (let* ((s (world-server w)) (now (clock cfg s (world-mode w))))
      (first-of
       (map (lambda (item)
              (and (eq? (car item) 'answer)
                   (eq? (car (caddr item)) 'refused) (eq? (cadr (caddr item)) 'restored)
                   (= (cadddr item) now)
                   (id-row s (cadr item))
                   (s+ "R2: a copy of " (sym->s (cadr item))
                       " was answered restored, and its request is on a change in the file now serving")))
            (world-wire w)))))

  ;; echo-basis? : Flags Client Entry -> Boolean
  ;; Whether a never or a kept belief rests on an answer that carried the
  ;; echo, of the kind it rests on: the lookup's own answer needs none (its
  ;; unknown_request here; its 200 makes a landed belief), as no server
  ;; without the contract gives it. S5 asks no more: the covered rule is
  ;; judged by what it guards, S2 to S4.
  (define (echo-basis? flags c e)
    (let ((answers (entry-answers e)) (b (client-belief flags c e)))
      (define (echoed code) (exists (lambda (a) (and (eq? (car a) 'refused) (eq? (cadr a) code) (caddr a))) answers))
      (if (eq? b 'kept)
          (or (exists (lambda (a) (and (eq? (car a) 'kept) (caddr a))) answers) (echoed 'not_found))
          (case (client-never-basis flags c e)
            ((lost) #t)
            ((412) (echoed 'precondition_failed))
            ((404) (echoed 'not_found))
            ((wrong-state) (echoed 'wrong_state))
            ((reused) (echoed 'request_id_reused))
            (else #t)))))

  (define (s5 cfg w)
    (let* ((c (world-client w)) (flags (config-ref cfg 'flags)))
      (first-of
       (map (lambda (e)
              (and (memq (client-belief flags c e) '(never kept))
                   (not (echo-basis? flags c e))
                   (s+ "S5: " (sym->s (request-id (entry-request e))) " is taken "
                       (sym->s (client-belief flags c e)) " on an answer that carried no echo")))
            (client-entries c)))))

  (define (r1 cfg w)
    (let ((reused? (lambda (a) (and (eq? (car a) 'refused) (eq? (cadr a) 'request_id_reused)))))
      (first-of
       (append
        (map (lambda (item) (and (eq? (car item) 'answer) (reused? (caddr item))
                                 (s+ "R1: a copy of " (sym->s (cadr item)) " was refused as reused")))
             (world-wire w))
        (map (lambda (e) (and (exists reused? (entry-answers e))
                              (s+ "R1: a copy of " (sym->s (request-id (entry-request e)))
                                  " was refused as reused")))
             (client-entries (world-client w)))))))

  ;; model-invariant : Config World -> (U #f String)
  ;; Every property the configuration names, each "P: what", joined by
  ;; " | "; #f when all hold.
  (define (model-invariant cfg w)
    (let* ((props (config-ref cfg 'properties))
           (msgs (filter string?
                         (list (and (memq 'S1 props) (s1 cfg w))
                               (and (memq 'S1o props) (s1o cfg w))
                               (and (memq 'S2 props) (s2 cfg w #f))
                               (and (memq 'S2m props) (s2m cfg w))
                               (and (memq 'S2k props) (s2 cfg w #t))
                               (and (memq 'S3 props) (s3 cfg w))
                               (and (memq 'S4 props) (s4 cfg w))
                               (and (memq 'S4m props) (s4m cfg w))
                               (and (memq 'S5 props) (s5 cfg w))
                               (and (memq 'R1 props) (r1 cfg w))
                               (and (memq 'S6 props) (s6 cfg w))
                               (and (memq 'S6k props) (s6k cfg w))
                               (and (memq 'R2 props) (r2 cfg w))))))
      (and (pair? msgs) (join msgs " | "))))

  ;; model-final : Config World -> (U #f String)
  ;; At a world with no step left: every request the client holds is
  ;; resolved; or it is in review: uncovered, and holding an answer that
  ;; would be final were it covered (client-review?), so the client has
  ;; learned all the contract can tell it; or it made no change under the
  ;; contract (a change the old build made is outside it: no rule can
  ;; tell the client of it), and the server's decisions, asked of it now
  ;; with no ID, refuse it with a refusal the rules call not final (a 412,
  ;; or a 404 on a node's own route for a node the client has seen, would
  ;; be final, so a request refused so must be resolved, or in review;
  ;; neither is final for a request whose If-Match was guessed); or the
  ;; server keeps no contract (v2, or the old build).
  (define (model-final cfg w)
    (and (config-ref cfg 'final)
         (let* ((s (world-server w)) (c (world-client w)) (flags (config-ref cfg 'flags)))
           (first-of
            (map (lambda (e)
                   (let* ((req (entry-request e)) (id (request-id req)))
                     (cond ((entry-given-up? e) #f)
                           ((client-resolved? flags c e) #f)
                           ((eq? (variant cfg (world-mode w)) 'v2) #f)
                           ((client-review? flags c e) #f)
                           ((exists (lambda (r) (not (memv (row-seq r) (world-outside w)))) (rows-made-by s id))
                            (s+ "final: " (sym->s id) " landed, and the client never learned it"))
                           ((let ((m (client-copy-mark flags c id)))
                              (and (not (memq (variant cfg (world-mode w)) '(v2 mark-ignored)))
                                   (not (eq? m 'none)) (not (eq? m (server-mark s)))))
                            (s+ "final: " (sym->s id) " is unresolved, and every copy it sends now is refused restored"))
                           (else
                            (let ((command (decide s req)))
                              (cond ((not (refusal? command))
                                     (s+ "final: " (sym->s id) " is unresolved, and would apply now"))
                                    ((and (not (request-guessed? req))
                                          (or (eq? command 'refuse-412)
                                              (and (eq? command 'refuse-404)
                                                   (memq (request-operation req) '(put move trash purge))
                                                   (list-ref (client-view c (request-node req)) 4))))
                                     (s+ "final: " (sym->s id) " is unresolved, and its refusal now, "
                                         (sym->s (cdr (assq command refusal-codes))) ", is final"))
                                    (else #f)))))))
                 (client-entries c))))))

  ;;; The hash: equal-hash reads only a structure's start (traps.md)

  (define (mix h v) (fxand (fx+ (fx* (fxand h #xFFFFF) 31) (fxand v #xFFFFFF)) #x3FFFFFFF))

  ;; model-hash : World -> Fixnum     the same for equal? worlds
  (define (model-hash x)
    (let walk ((x x) (h 17))
      (cond ((pair? x) (walk (cdr x) (walk (car x) (mix h 3))))
            ((null? x) (mix h 5))
            ((symbol? x) (mix h (symbol-hash x)))
            ((string? x) (mix h (string-hash x)))
            ((fixnum? x) (mix h x))
            ((boolean? x) (mix h (if x 7 11)))
            (else (mix h (equal-hash x))))))

  ;; model-explore : Config -> (U (List 'ok Natural) (List 'violated String (Listof Label))
  ;;                              (List 'cycle (Listof Label)))
  (define (model-explore cfg)
    (explore (model-start cfg)
             (lambda (w) (model-next cfg w))
             (lambda (w) (model-invariant cfg w))
             (lambda (w) (model-final cfg w))
             model-hash))

  ;; model-replay : Config (Listof Label) -> (U (List 'world World) (List 'no-step Natural Label))
  ;; The world a trace leads to from the start, each label a step offered
  ;; where it is taken (explore-follow); else the index and label of the
  ;; first step that was not offered.
  (define (model-replay cfg labels)
    (let ((r (explore-follow (model-start cfg) (lambda (w) (model-next cfg w)) labels)))
      (if (eq? (car r) 'path)
          (list 'world (car (reverse (cadr r))))
          r)))
)

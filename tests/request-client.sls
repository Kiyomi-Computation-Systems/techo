#!r6rs
;;; (request-client): the reference client of slice 10's contract, as pure
;;; data and functions. It follows the plan's rules 1 to 9, as both reviews,
;;; K7, layer 1's L1 and L2 and the client's check (C1) have them, and the
;;; gaps G1 to G6 as the plan's table proposes them, to the letter and
;;; nothing more. tests/request-model.sls runs it against the model's
;;; server, and the guide's rules are to be written from it. Test-only: it
;;; lives in tests/. Pure: no clock, no file, no network.
;;;
;;; What it does, rule by rule:
;;;   1  a request it holds and has not resolved it may send again, with the
;;;      same ID, route and If-Match, whatever it was or was not answered;
;;;   2  an answer that applied, or a replay, is the truth whenever it
;;;      arrives, before or after a refusal, on any server: it reports a
;;;      change made. Final too, but only with the echo (L2), and only when
;;;      the If-Match was a revision the server gave (not guessed): a 412,
;;;      and on a node's own routes a 404 for a node it has seen. Any other
;;;      refusal leaves the ID live: it may send it again later, or give the request
;;;      up. For an ID it gave up it asks GET /v1/requests/{id}, and never
;;;      sends the write again; a 404 there is "not so far", but rule 9;
;;;   3  a link's PUT that found the link (200), and an unlink's 404, echoed,
;;;      are resolved, as kept: nothing changed and no ID was kept, and a
;;;      late copy may still act (rule 3's limit) (G2, G3);
;;;   4  a 412 is final only on an answer that carried Techo-Request-Id
;;;      (K7), to a request whose If-Match was not guessed (rule 2): the
;;;      request did not land; the client merges from the revision
;;;      the request expected, with the head, as a new request. A create's
;;;      412 merges from no node (G4, the contract's statement: the real
;;;      client, its check says, stops there for a review instead);
;;;   5  one account here;
;;;   6  no window: what it knows it keeps for ever;
;;;   7  a restore from a backup is the model's stated limit, not a rule
;;;      here;
;;;   8  a new intent (a successor after giving up, a merge, the next
;;;      intent) gets a new ID;
;;;   9  before a merge on a node, every ID given up on that node is
;;;      settled: the head is read, then the lookup is asked for each.
;;;      Found: it landed, and its revision is the base. The lookup's own
;;;      404 (unknown_request) is final once what the client knew before
;;;      asking shows the request's precondition passed: for a replace or a
;;;      move, a head above its If-Match, or the node read gone; for a
;;;      create, a head that shows the node, or an echoed 412 to any create
;;;      of that node (C1: the id is taken, or purged, for ever). The head
;;;      first: knowledge gathered after the lookup's answer settles
;;;      nothing (a copy may have landed between).
;;; And the gaps, as rules:
;;;   G1  request_id_reused, echoed, is final for that ID: it is spent, and
;;;       the client has a fault;
;;;   G5  a request with no answer may be given up; its ID is then one to
;;;       settle by rule 9;
;;;   G6  a node the client has seen is one it holds a revision of: from a
;;;       read, an answer that carried one, or the lookup's item.
;;; And C3, the client's queue: one frozen request a node, not one in all;
;;; a create whose parent the client is creating is sent only once that
;;; parent's create is final (landed, or every create of it resolved).
;;; And the covered rule (the client's review of the upgrade, 2026-12-01):
;;; a server before this slice applies a write and keeps no ID, so a copy
;;; that landed there and is sent again after the upgrade gets an echoed
;;; 412, and its lookup unknown_request: both false. The client keeps a
;;; durable flag, "this server keeps the contract": set by an answer that
;;; carried the echo, or by the lookup's own unknown_request or 200;
;;; cleared by an answer without the echo from a route that should carry
;;; one (no 401, 500, 503 or 504 here: the model has none). A request is
;;; covered when every copy of it was sent while the flag was set (so, the
;;; flag set before its first send, and at every send since). One send
;;; made while the flag was not set, and the request is uncovered for
;;; life: its applied answers and replays are still true, but its 412, its
;;; 404 (a node's, or an unlink's) and its unknown_request are never final;
;;; it stays unknown, and the real client hands it to a human review
;;; (client-review?). The probe: before its first send, the client may ask
;;; the lookup for a fresh ID no request uses; unknown_request sets the
;;; flag, a plain not_found does not.
;;;
;;; The data, plain lists (so a world is compared with equal?):
;;;   Request = (id op node pre link carries assumed parent alts guessed)
;;;     id       a symbol, x1 x2 x3
;;;     op       put, move, trash, purge, link or unlink: a route's
;;;              operation, as (techo request-id)'s request-operations
;;;              names it
;;;     node     the node its path names, a symbol (a link's source)
;;;     pre      'create, a revision, or #f for a link
;;;     link     #f, or (type target) for a link and an unlink
;;;     carries  the intents its body carries, each the mark of the request
;;;              that first made it: a put's own ID, and what a merge or a
;;;              successor carries on; '() for a move, a trash, a purge and
;;;              a link: none sends content
;;;     assumed  what the client took the node to be at PRE, (rev content
;;;              state parent); 'none for a create; #f for a link. The
;;;              model's S3 compares it with the node a write replaces
;;;     parent   a create's parent, or a move's new parent: a symbol, or #f
;;;              for the top level
;;;     alts     a move's other parents, in the order the user would choose
;;;              them for a successor; '() for anything else
;;;     guessed  #t when PRE is an If-Match the client guessed, not a
;;;              revision the server gave it in an answer it read: a
;;;              replace pipelined on its node's pending create (pipeline),
;;;              and its successors; else #f. Its 412 and its 404 are then
;;;              never final (the guide's rule 3)
;;;   Answer = (kind arg echo)
;;;     (applied r e)   201, 200 or 204: R the revision the write made, #f
;;;                     for a link's
;;;     (replay r e)    Techo-Replayed: the feed's item, R its revision
;;;     (kept #f e)     a link's PUT that found the link there
;;;     (refused code e)  the code; e whether Techo-Request-Id was echoed
;;;     (found r #f)    GET /v1/requests/{id}'s 200: the item, R its revision
;;;     (unknown code p)  its 404: unknown_request, or not_found from a
;;;                     server that has no such route; P whether rule 9
;;;                     made it final when it arrived
;;;   Entry = (request answers given-up? uncovered)
;;;     answers    the distinct answers received, sorted: the durable record
;;;     uncovered  #t once a copy was sent while the flag was not set: for
;;;                life; else #f, sent or not (and 'covered under the
;;;                covered-first-send variant, once its first copy went
;;;                while the flag was set)
;;;   View = (node rev content state seen? parent)
;;;     the client's latest knowledge of a node: REV #f for none known, gone
;;;     when a read found none; SEEN? whether it has ever held a revision of
;;;     it (G6)
;;;   Client = (entries views next contract)
;;;     entries in freeze order; NEXT the index of the next intent in the
;;;     run's script; CONTRACT the flag: set, clear, or fresh (clear, and
;;;     nothing sent yet, so the probe is still worth making)
;;;   Why so: the flag is the client's knowledge of the server, so one value
;;;   for the client, not one a request; and a request's coverage is fixed
;;;   by its sends, which leave no answer of their own (and the answers are
;;;   a set, unordered), so it cannot be read back from the record: one bit
;;;   an entry, which only ever goes from #f to #t. An unsent request and a
;;;   covered one share #f: an unsent one has no answer to judge, but the
;;;   lookup's of a given-up one, which is true (no copy of it exists).
;;;   Fresh is the flag's own value, not a second field: it can only be the
;;;   start's, as the flag is set only by an answer or the probe, and
;;;   cleared only by an answer, which needs a send. Everything here is
;;;   durable, so a restart keeps it.
;;;   Intent = (put-update node) | (put-create node parent)
;;;          | (link node type target) | (unlink node type target)
;;;          | (move node parent alt ...) | (trash node) | (purge node)
;;;   Head = (rev content state parent) of a live node, or #f
;;;   Flags: a list of symbols, the variants of the client the model runs.
;;;     The reference client has none.
;;;     give-up          the user may give a request up (G5: at any time),
;;;                      a personality, not a variant: without it the
;;;                      client keeps every request until it is resolved
;;;     pipeline         a personality too, against the guide's advice: a
;;;                      replace may be frozen and sent while its node's
;;;                      create is pending (sent, answered with a refusal
;;;                      that is not final, held), its If-Match 1 guessed
;;;     trust-412        a 412 is final without the echo (V2's client)
;;;     trust-after-echo a 412 is final once this server has shown an echo
;;;                      or the lookup's own 404 (K3's caveat, V3's client)
;;;     trust-404        a node's 404 is final without the echo (before L2)
;;;     resend-given-up  a given-up request is sent again (V5)
;;;     no-rule-9        the merge waits for nothing, and the lookup's 404
;;;                      is never final (before rule 9: L1)
;;;     lookup-first     the lookup's 404 is judged by what the client knows
;;;                      when it decides, a head read after the answer too
;;;     rule9-head-only  a create's precondition is passed only by a head
;;;                      that shows the node (rule 9 before C1)
;;;     final-409        a 409 is final (rule 2 says it is not)
;;;     final-link-404   a link's 404 is final, as never (rule 2 says it is
;;;                      not)
;;;     no-dependency    a child's create is sent before its parent's is
;;;                      final (C3's rule dropped)
;;;     no-covered-rule  the client before the covered rule: every request
;;;                      covered, no flag kept, no probe (the upgrade's
;;;                      flaw)
;;;     covered-first-send  a request is covered when the flag was set at
;;;                      its first send, whatever it was at the later ones
;;;                      (the brief's question 4(i))
;;;     seen-at-belief   a node's 404 is final once the node is seen,
;;;                      whether or not the If-Match was guessed (the 404
;;;                      as judged before the review of task 10-6)
(library (request-client)
  (export make-request request-id request-operation request-node request-pre request-link
          request-carries request-assumed request-parent request-alts request-guessed?
          entry-request entry-answers entry-given-up? entry-uncovered
          client-entries client-views client-next client-contract client-entry client-view
          client-start client-belief client-never-basis client-resolved? client-mine
          client-passed? client-successor? client-covered? client-review?
          client-sent client-may-probe? client-probe
          client-receive client-lookup-answer client-read
          client-would-send client-may-give-up client-give-up
          client-mergeable client-settling client-merge client-may-ask
          client-may-next client-next-intent
          datum<?)
  (import (rnrs))

  ;;; Requests

  ;; make-request : Symbol Symbol Symbol (U 'create Natural #f) (U (List String Symbol) #f)
  ;;                (Listof Symbol) Any (U Symbol #f) (Listof (U Symbol #f)) [Boolean] -> Request
  ;; GUESSED is #f when not given.
  (define make-request
    (case-lambda
      ((id op node pre link carries assumed parent alts)
       (make-request id op node pre link carries assumed parent alts #f))
      ((id op node pre link carries assumed parent alts guessed)
       (list id op node pre link carries assumed parent alts guessed))))
  ;; request-id, request-operation, ... : Request -> the field
  (define (request-id r) (list-ref r 0))
  (define (request-operation r) (list-ref r 1))
  (define (request-node r) (list-ref r 2))
  (define (request-pre r) (list-ref r 3))
  (define (request-link r) (list-ref r 4))
  (define (request-carries r) (list-ref r 5))
  (define (request-assumed r) (list-ref r 6))
  (define (request-parent r) (list-ref r 7))
  (define (request-alts r) (list-ref r 8))
  ;; request-guessed? : Request -> Boolean
  (define (request-guessed? r) (list-ref r 9))

  ;; entry-request, entry-answers, entry-given-up?, entry-uncovered : Entry -> the field
  (define (entry-request e) (car e))
  (define (entry-answers e) (cadr e))
  (define (entry-given-up? e) (caddr e))
  (define (entry-uncovered e) (cadddr e))
  (define (make-entry r answers given-up? uncovered) (list r answers given-up? uncovered))

  ;; client-entries, client-views, client-next, client-contract : Client -> the field
  (define (client-entries c) (car c))
  (define (client-views c) (cadr c))
  (define (client-next c) (caddr c))
  (define (client-contract c) (cadddr c))
  (define (make-client entries views next contract) (list entries views next contract))

  ;; with-entries, with-views : Client X -> Client     the client with that field
  (define (with-entries c entries) (make-client entries (client-views c) (client-next c) (client-contract c)))
  (define (with-views c views) (make-client (client-entries c) views (client-next c) (client-contract c)))
  (define (with-contract c contract)
    (make-client (client-entries c) (client-views c) (client-next c) contract))

  ;; client-entry : Client Symbol -> (U Entry #f)
  (define (client-entry c id)
    (find (lambda (e) (eq? (request-id (entry-request e)) id)) (client-entries c)))

  ;; client-view : Client Symbol -> View
  (define (client-view c node) (assq node (client-views c)))

  (define (seen? c node) (list-ref (client-view c node) 4))

  ;; client-start : (Listof View) (Listof Intent) Symbol [(U 'set 'clear 'fresh)] -> Client
  ;; The client with the views it began with, and its script's first intent
  ;; frozen as request FIRST, written down before its first send (the
  ;; client's review, answer 5). CONTRACT is the flag it starts with: set
  ;; when not given, a client that has seen this server keep the contract
  ;; already (an earlier write's echo, or a probe before the run); fresh
  ;; for one that has heard nothing from it.
  (define client-start
    (case-lambda
      ((views script first) (client-start views script first 'set))
      ((views script first contract)
       (client-next-intent (make-client '() views 0 contract) script first))))

  ;;; A total order on data, so a set is one list

  (define (rank x)
    (cond ((null? x) 0) ((boolean? x) 1) ((number? x) 2) ((symbol? x) 3) ((string? x) 4)
          ((pair? x) 5) (else 6)))

  ;; datum<? : Any Any -> Boolean
  ;; A total order on the data a world holds: by kind, then by value; a
  ;; list by its elements in order.
  (define (datum<? a b)
    (let ((ra (rank a)) (rb (rank b)))
      (cond ((< ra rb) #t)
            ((> ra rb) #f)
            (else
             (case ra
               ((0) #f)
               ((1) (and (not a) b))
               ((2) (< a b))
               ((3) (string<? (symbol->string a) (symbol->string b)))
               ((4) (string<? a b))
               ((5) (or (datum<? (car a) (car b))
                        (and (equal? (car a) (car b)) (datum<? (cdr a) (cdr b)))))
               (else #f))))))

  ;; set-add : A (Listof A) -> (Listof A)     X in the sorted set XS
  (define (set-add x xs)
    (cond ((null? xs) (list x))
          ((equal? x (car xs)) xs)
          ((datum<? x (car xs)) (cons x xs))
          (else (cons (car xs) (set-add x (cdr xs))))))

  ;;; What the client believes

  (define (flag? flags f) (and (memq f flags) #t))
  (define (link-op? op) (and (memq op '(link unlink)) #t))
  (define (node-op? op) (and (memq op '(put move trash purge)) #t))

  (define (answer-of kind answers) (find (lambda (a) (eq? (car a) kind)) answers))
  (define (refused? a code) (and (eq? (car a) 'refused) (eq? (cadr a) code)))
  (define (echoed? a) (caddr a))

  (define codes-409 '(kind_fixed wrong_state invalid_parent would_loop has_children not_a_task
                      wrong_status status_fixed))

  ;; echo-seen? : Client -> Boolean
  ;; Whether any answer the client holds carried the echo, or is the
  ;; lookup's own 404: what K3's caveat let a client trust a server by.
  (define (echo-seen? c)
    (exists (lambda (e)
              (exists (lambda (a) (or (and (memq (car a) '(applied replay kept refused)) (caddr a))
                                      (and (eq? (car a) 'unknown) (eq? (cadr a) 'unknown_request))))
                      (entry-answers e)))
            (client-entries c)))

  ;; client-covered? : Flags Entry -> Boolean
  ;; The covered rule: no copy of the request was sent while the flag was
  ;; not set. Under no-covered-rule, every request.
  (define (client-covered? flags e)
    (or (flag? flags 'no-covered-rule) (not (eq? (entry-uncovered e) #t))))

  ;; trusted-412? : Flags Client Entry Answer -> Boolean
  ;; Rule 4 as K7 rules it: a 412 is final when it carried the echo, to a
  ;; covered request whose If-Match the server gave (not guessed: the
  ;; guide's "when your If-Match was a revision the server gave you").
  ;; Under trust-412, always; under trust-after-echo, once the server has
  ;; shown an echo anywhere.
  (define (trusted-412? flags c e a)
    (or (and (echoed? a) (client-covered? flags e) (not (request-guessed? (entry-request e))))
        (flag? flags 'trust-412)
        (and (flag? flags 'trust-after-echo) (echo-seen? c))))

  ;; creates-of : Client Symbol -> (Listof Entry)
  (define (creates-of c node)
    (filter (lambda (e) (let ((r (entry-request e)))
                          (and (eq? (request-operation r) 'put) (eq? (request-pre r) 'create)
                               (eq? (request-node r) node))))
            (client-entries c)))

  ;; client-passed? : Flags Client Request -> Boolean
  ;; Rule 9 (with C1): whether what the client knows now shows the
  ;; request's precondition passed, so that no copy of it can apply: for a
  ;; create, a view that holds a revision of the node, or an echoed 412 to
  ;; any create of it (but under rule9-head-only); for a replace or a
  ;; move, a view above its If-Match, or the node read gone. Never for a
  ;; link, which has no precondition.
  (define (client-passed? flags c req)
    (let* ((v (client-view c (request-node req))) (rev (cadr v)) (pre (request-pre req)))
      (cond ((not (node-op? (request-operation req))) #f)
            ((eq? pre 'create)
             (or (number? rev)
                 (and (not (flag? flags 'rule9-head-only))
                      (exists (lambda (e) (exists (lambda (a) (and (refused? a 'precondition_failed) (echoed? a)))
                                                  (entry-answers e)))
                              (creates-of c (request-node req))))))
            (else (or (eq? rev 'gone) (and (number? rev) (> rev pre)))))))

  ;; client-never-basis : Flags Client Entry -> (U '412 '404 'reused 'lookup 'refusal #f)
  ;; The answer a final "did not land" rests on: an echoed 412 (rule 4);
  ;; an echoed 404 on a node's own route for a node the client has seen
  ;; (rule 2, L2); an echoed request_id_reused (G1); the lookup's own 404
  ;; that rule 9 made final; or, for the variants, what they take as final.
  ;; The 412, the 404 and the lookup's only for a covered request; the 412
  ;; and the 404 only for one whose If-Match the server gave, not guessed
  ;; (a pipelined replace): the node seen now does not make a guess the
  ;; server's (the review of task 10-6, finding 2). Under seen-at-belief,
  ;; the 404 as it was judged before: the node seen when the belief is
  ;; formed, whatever the If-Match. #f when none is there.
  (define (client-never-basis flags c e)
    (let ((answers (entry-answers e)) (r (entry-request e)) (covered (client-covered? flags e)))
      (cond ((exists (lambda (a) (and (refused? a 'precondition_failed) (trusted-412? flags c e a))) answers)
             '412)
            ((and (node-op? (request-operation r))
                  (exists (lambda (a) (and (refused? a 'not_found)
                                           (or (and (echoed? a) covered) (flag? flags 'trust-404))))
                          answers)
                  (seen? c (request-node r))
                  (or (not (request-guessed? r)) (flag? flags 'seen-at-belief)))
             '404)
            ((exists (lambda (a) (and (refused? a 'request_id_reused) (echoed? a))) answers) 'reused)
            ((and (not (flag? flags 'no-rule-9)) covered
                  (exists (lambda (a) (and (eq? (car a) 'unknown) (eq? (cadr a) 'unknown_request)
                                           (if (flag? flags 'lookup-first)
                                               (client-passed? flags c r)
                                               (caddr a))))
                          answers))
             'lookup)
            ((and (flag? flags 'final-409)
                  (exists (lambda (a) (and (eq? (car a) 'refused) (memq (cadr a) codes-409))) answers))
             'refusal)
            ((and (flag? flags 'final-link-404) (link-op? (request-operation r))
                  (exists (lambda (a) (refused? a 'not_found)) answers))
             'refusal)
            (else #f))))

  ;; kept? : Flags Client Entry -> Boolean
  ;; G2 and G3: a link's PUT that found the link, or an unlink's 404, each
  ;; with the echo; the unlink's, a 404, only for a covered request.
  (define (kept? flags c e)
    (let ((answers (entry-answers e)) (op (request-operation (entry-request e))))
      (or (exists (lambda (a) (and (eq? (car a) 'kept) (echoed? a))) answers)
          (and (eq? op 'unlink) (client-covered? flags e)
               (exists (lambda (a) (and (refused? a 'not_found) (echoed? a))) answers)))))

  ;; client-belief : Flags Client Entry -> (U (List 'landed (U Natural #f)) 'kept 'never 'unknown)
  ;; What the client believes of a request, from its answers alone. An
  ;; applied answer, a replay or the lookup's 200 is the truth whenever it
  ;; arrives: landed, at the revision it names (#f for a link's 201). Else
  ;; kept (G2, G3). Else a final refusal: never. Else unknown. Under
  ;; final-link-404 a link's 404 is never, before kept.
  (define (client-belief flags c e)
    (let ((answers (entry-answers e)) (op (request-operation (entry-request e))))
      (cond ((or (answer-of 'applied answers) (answer-of 'replay answers) (answer-of 'found answers))
             => (lambda (a) (list 'landed (cadr a))))
            ((and (flag? flags 'final-link-404) (link-op? op)
                  (exists (lambda (a) (refused? a 'not_found)) answers))
             'never)
            ((kept? flags c e) 'kept)
            ((client-never-basis flags c e) 'never)
            (else 'unknown))))

  ;; client-resolved? : Flags Client Entry -> Boolean
  (define (client-resolved? flags c e) (not (eq? (client-belief flags c e) 'unknown)))

  ;; client-review? : Flags Client Entry -> Boolean
  ;; The covered rule's dead end: the request is uncovered and unknown, and
  ;; an answer it holds would be final were it covered (an echoed 412, a
  ;; node's or an unlink's echoed 404, the lookup's unknown_request that
  ;; rule 9 judged). The real client hands it to a human review; the model
  ;; keeps it unknown, and the final check accepts it so, and only so.
  (define (client-review? flags c e)
    (and (not (client-covered? flags e))
         (eq? (client-belief flags c e) 'unknown)
         (not (eq? (client-belief (cons 'no-covered-rule flags) c e) 'unknown))))

  (define (landed? flags c e) (pair? (client-belief flags c e)))

  ;; client-mine : Flags Client Symbol -> (U 'mine 'not-mine 'unknown)
  ;; Whether NODE is the client's own, from its creates of it: mine when one
  ;; landed; not-mine when it made creates of it and every one is never
  ;; (so the node exists, by a 412, and none of them made it); else unknown.
  (define (client-mine flags c node)
    (let ((creates (creates-of c node)))
      (cond ((exists (lambda (e) (landed? flags c e)) creates) 'mine)
            ((and (pair? creates)
                  (for-all (lambda (e) (eq? (client-belief flags c e) 'never)) creates))
             'not-mine)
            (else 'unknown))))

  ;;; What an answer does

  ;; replace-entry : Client Entry -> Client
  (define (replace-entry c new)
    (let ((id (request-id (entry-request new))))
      (with-entries c (map (lambda (e) (if (eq? (request-id (entry-request e)) id) new e))
                           (client-entries c)))))

  ;; set-view : Client View -> Client
  (define (set-view c v)
    (with-views c (map (lambda (old) (if (eq? (car old) (car v)) v old)) (client-views c))))

  ;; written-view : Flags Client Entry -> Client
  ;; Once a put, a move or a trash is believed landed at R, the client
  ;; knows the node at R: for a put the content it sent (what it took the
  ;; node to hold, and the intents it carried), for a move or a trash the
  ;; content it took the node to hold, under the new parent for a move;
  ;; the state it took it in (active for a create, trashed for a trash).
  ;; Kept when the view is already at R or past it. Once a purge is
  ;; believed landed, by any answer (its own 204 names no revision), the
  ;; node is gone, as a read would show it.
  (define (written-view flags c e)
    (let ((r (entry-request e)) (b (client-belief flags c e)))
      (cond
       ((and (eq? (request-operation r) 'purge) (pair? b))
        (if (eq? (cadr (client-view c (request-node r))) 'gone)
            c
            (set-view c (list (request-node r) 'gone '() #f #t #f))))
       ((and (node-op? (request-operation r)) (pair? b) (cadr b))
        (let* ((rev (cadr b)) (v (client-view c (request-node r)))
               (create? (eq? (request-pre r) 'create))
               (move? (eq? (request-operation r) 'move))
               (trash? (eq? (request-operation r) 'trash))
               (assumed (request-assumed r)))
          (if (and (number? (cadr v)) (>= (cadr v) rev))
              c
              (set-view c (list (request-node r) rev
                                (cond (create? (request-carries r))
                                      ((or move? trash?) (cadr assumed))
                                      (else (append (cadr assumed) (request-carries r))))
                                (cond (create? 'active) (trash? 'trashed) (else (caddr assumed)))
                                #t
                                (if (or create? move?) (request-parent r) (cadddr assumed)))))))
       (else c))))

  ;; contract-after : Flags (U 'set 'clear 'fresh) Answer -> (U 'set 'clear 'fresh)
  ;; The flag after an answer: set by one that carried the echo, by the
  ;; lookup's 200 or its own unknown_request; cleared by a write's answer
  ;; without the echo; a plain not_found from the lookup leaves it. Under
  ;; no-covered-rule, no flag is kept: it stays as it was.
  (define (contract-after flags contract a)
    (cond ((flag? flags 'no-covered-rule) contract)
          ((memq (car a) '(applied replay kept refused)) (if (echoed? a) 'set 'clear))
          ((or (eq? (car a) 'found) (and (eq? (car a) 'unknown) (eq? (cadr a) 'unknown_request))) 'set)
          (else contract)))

  ;; client-receive : Flags Client Symbol Answer -> Client
  ;; An answer to a copy of request ID arrives, or the lookup's for it: it
  ;; is written to the record, the flag follows it, and the view follows
  ;; the belief.
  (define (client-receive flags c id a)
    (let* ((e (client-entry c id))
           (e2 (make-entry (entry-request e) (set-add a (entry-answers e)) (entry-given-up? e)
                           (entry-uncovered e)))
           (c2 (with-contract (replace-entry c e2) (contract-after flags (client-contract c) a))))
      (written-view flags c2 e2)))

  ;; client-sent : Flags Client Symbol -> Client
  ;; A copy of request ID is sent. Sent while the flag is not set, the
  ;; request is uncovered for life (under covered-first-send, only when it
  ;; is its first send); and a fresh flag is clear from now on: the probe
  ;; is for before the first send. Under no-covered-rule, nothing changes.
  (define (client-sent flags c id)
    (if (flag? flags 'no-covered-rule)
        c
        (let* ((e (client-entry c id)) (u (entry-uncovered e)) (set? (eq? (client-contract c) 'set))
               (u2 (cond ((not (flag? flags 'covered-first-send)) (or u (not set?)))
                         (u u)
                         (set? 'covered)
                         (else #t))))
          (with-contract (replace-entry c (make-entry (entry-request e) (entry-answers e) (entry-given-up? e) u2))
                         (if (eq? (client-contract c) 'fresh) 'clear (client-contract c))))))

  ;; client-may-probe? : Flags Client -> Boolean
  ;; Whether the client may probe: the flag is fresh (clear, and nothing
  ;; sent yet), and it keeps the covered rule.
  (define (client-may-probe? flags c)
    (and (not (flag? flags 'no-covered-rule)) (eq? (client-contract c) 'fresh)))

  ;; client-probe : Flags Client (U (List 'found Natural) (List 'unknown Symbol)) -> Client
  ;; The lookup's answer for a fresh ID that no request uses: its own
  ;; unknown_request sets the flag (a 200 would too, though none can come);
  ;; a plain not_found, from a server with no such route, leaves it fresh.
  (define (client-probe flags c a)
    (if (or (eq? (car a) 'found) (eq? (cadr a) 'unknown_request))
        (with-contract c 'set)
        c))

  ;; client-lookup-answer : Flags Client Symbol (U (List 'found Natural) (List 'unknown Symbol)) -> Client
  ;; GET /v1/requests/{id}'s answer for a given-up request. Rule 9: the
  ;; lookup's own 404 is written down final when what the client knows as
  ;; it arrives shows the precondition passed. Under lookup-first the
  ;; judging waits for the belief; under no-rule-9 there is none.
  (define (client-lookup-answer flags c id a)
    (let ((req (entry-request (client-entry c id))))
      (client-receive flags c id
                      (if (eq? (car a) 'found)
                          (list 'found (cadr a) #f)
                          (list 'unknown (cadr a)
                                (and (eq? (cadr a) 'unknown_request)
                                     (not (flag? flags 'no-rule-9)) (not (flag? flags 'lookup-first))
                                     (client-passed? flags c req)))))))

  ;; client-read : Client Symbol Head -> Client
  ;; A GET of NODE: the view takes the head, seen; or gone, for a 404.
  (define (client-read c node head)
    (let ((v (client-view c node)))
      (set-view c (if head
                      (list node (car head) (cadr head) (caddr head) #t (cadddr head))
                      (list node 'gone '() #f (list-ref v 4) #f)))))

  ;;; What the client may do

  ;; held : Client -> (Listof Entry)     the entries not given up
  (define (held c) (filter (lambda (e) (not (entry-given-up? e))) (client-entries c)))

  ;; waiting? : Flags Client Entry -> Boolean
  ;; C3's rule: a create whose parent the client is creating waits until
  ;; that parent's create is final: one landed, or every one resolved.
  (define (waiting? flags c e)
    (let ((r (entry-request e)))
      (and (not (flag? flags 'no-dependency))
           (eq? (request-operation r) 'put) (eq? (request-pre r) 'create) (request-parent r)
           (let ((parents (creates-of c (request-parent r))))
             (and (pair? parents)
                  (not (exists (lambda (p) (landed? flags c p)) parents))
                  (not (for-all (lambda (p) (client-resolved? flags c p)) parents)))))))

  ;; client-would-send : Flags Client -> (Listof Symbol)
  ;; The requests the client may send, or send again (rules 1 and 2): each
  ;; it holds and has not resolved, but a child's create while its parent's
  ;; is not final (C3). Under resend-given-up (V5), a given-up one too,
  ;; where rule 2 says ask.
  (define (client-would-send flags c)
    (map (lambda (e) (request-id (entry-request e)))
         (filter (lambda (e) (and (or (not (entry-given-up? e)) (flag? flags 'resend-given-up))
                                  (not (client-resolved? flags c e))
                                  (not (waiting? flags c e))))
                 (client-entries c))))

  ;; client-may-give-up : Flags Client -> (Listof Symbol)
  ;; Under give-up, the requests the user may give up: held and unresolved,
  ;; answered or not (G5).
  (define (client-may-give-up flags c)
    (if (flag? flags 'give-up)
        (map (lambda (e) (request-id (entry-request e)))
             (filter (lambda (e) (not (client-resolved? flags c e))) (held c)))
        '()))

  ;; client-successor? : Request -> Boolean
  ;; Whether giving the request up may freeze a successor: a put (its body
  ;; edited), or a move with another parent to choose. A link's would be
  ;; the same request.
  (define (client-successor? r)
    (or (eq? (request-operation r) 'put)
        (and (eq? (request-operation r) 'move) (pair? (request-alts r)))))

  ;; client-give-up : Client Symbol (U Symbol #f) -> Client
  ;; ID given up, and, with NEW, a successor frozen (rule 8), on the node
  ;; as ID took it, at its precondition (guessed when ID's was): a put
  ;; whose body is edited, so it carries what ID carried and NEW's own
  ;; intent; a move to the next of its other parents.
  (define (client-give-up c id new)
    (let* ((e (client-entry c id)) (r (entry-request e))
           (c2 (replace-entry c (make-entry r (entry-answers e) #t (entry-uncovered e)))))
      (if new
          (with-entries
           c2
           (append (client-entries c2)
                   (list (make-entry
                          (if (eq? (request-operation r) 'move)
                              (make-request new 'move (request-node r) (request-pre r) #f '()
                                            (request-assumed r) (car (request-alts r))
                                            (cdr (request-alts r)))
                              (make-request new (request-operation r) (request-node r) (request-pre r)
                                            (request-link r) (append (request-carries r) (list new))
                                            (request-assumed r) (request-parent r) '() (request-guessed? r)))
                          '() #f #f))))
          c2)))

  ;; newest-on : Client Symbol -> (U Entry #f)     the last entry on NODE
  (define (newest-on c node)
    (let loop ((es (client-entries c)) (last #f))
      (cond ((null? es) last)
            ((eq? (request-node (entry-request (car es))) node) (loop (cdr es) (car es)))
            (else (loop (cdr es) last)))))

  (define (nodes-of c)
    (fold-left (lambda (acc e) (let ((n (request-node (entry-request e)))) (if (memq n acc) acc (append acc (list n)))))
               '() (client-entries c)))

  ;; merge-wanted? : Flags Client Entry -> Boolean
  ;; Rule 4: a put or a move, held, never by a 412.
  (define (merge-wanted? flags c e)
    (let ((r (entry-request e)))
      (and (node-op? (request-operation r)) (not (entry-given-up? e))
           (eq? (client-never-basis flags c e) '412))))

  ;; unsettled : Flags Client Symbol -> (Listof Entry)     the given-up ones on NODE not resolved
  (define (unsettled flags c node)
    (filter (lambda (g) (and (entry-given-up? g) (eq? (request-node (entry-request g)) node)
                             (not (client-resolved? flags c g))))
            (client-entries c)))

  ;; client-mergeable : Flags Client -> (Listof Symbol)
  ;; For each node, its newest request when rule 4 has it merge, once rule
  ;; 9 has settled every ID given up on the node (under no-rule-9, at
  ;; once). The model checks that the node is there, and that an ID is
  ;; left.
  (define (client-mergeable flags c)
    (fold-right (lambda (node acc)
                  (let ((e (newest-on c node)))
                    (if (and (merge-wanted? flags c e)
                             (or (flag? flags 'no-rule-9) (null? (unsettled flags c node))))
                        (cons (request-id (entry-request e)) acc)
                        acc)))
                '() (nodes-of c)))

  ;; client-settling : Flags Client -> (Listof Symbol)
  ;; Rule 9: the nodes whose head the client reads before it asks the
  ;; lookup, those where a merge waits on IDs given up there.
  (define (client-settling flags c)
    (if (flag? flags 'no-rule-9)
        '()
        (filter (lambda (node) (and (merge-wanted? flags c (newest-on c node))
                                    (pair? (unsettled flags c node))))
                (nodes-of c))))

  ;; carried-landed? : Flags Client Symbol Symbol -> Boolean
  ;; Whether a request of the client's on NODE that it believes landed
  ;; carried the intent M: the node then holds M, by a merge or a successor
  ;; of M's own request (finding F).
  (define (carried-landed? flags c node m)
    (exists (lambda (e) (and (eq? (request-node (entry-request e)) node)
                             (landed? flags c e)
                             (memq m (request-carries (entry-request e)))
                             #t))
            (client-entries c)))

  ;; client-merge : Flags Client Symbol Head Symbol -> Client
  ;; Rule 4: the head read, and a new request NEW frozen at the head's
  ;; revision: for a put, its body the merge of what ID carried with the
  ;; head's, from the revision ID expected (rule 9: a landed given-up ID's
  ;; revision is then the base), carrying ID's intents but those the client
  ;; believes landed, or that a request of its own believed landed on the node
  ;; carried (finding F); for a move, the same new parent; for a trash or a
  ;; purge, the same event, carrying nothing. The view takes the head.
  (define (client-merge flags c id head new)
    (let* ((r (entry-request (client-entry c id)))
           (move? (eq? (request-operation r) 'move))
           (bare? (memq (request-operation r) '(move trash purge)))
           (carries (filter (lambda (m) (let ((g (client-entry c m)))
                                          (not (or (and g (landed? flags c g))
                                                   (carried-landed? flags c (request-node r) m)))))
                            (request-carries r)))
           (c2 (client-read c (request-node r) head)))
      (with-entries c2
                    (append (client-entries c2)
                            (list (make-entry (make-request new (request-operation r) (request-node r)
                                                            (car head) #f (if bare? '() carries) head
                                                            (if move? (request-parent r) #f) '())
                                              '() #f #f))))))

  ;; client-may-ask : Flags Client -> (Listof Symbol)
  ;; Rule 2: the given-up requests not resolved, whose fate the client may
  ;; ask of GET /v1/requests/{id}.
  (define (client-may-ask flags c)
    (map (lambda (e) (request-id (entry-request e)))
         (filter (lambda (e) (and (entry-given-up? e) (not (client-resolved? flags c e))))
                 (client-entries c))))

  ;; client-may-next : Flags Client (Listof Intent) (Listof Symbol) -> Boolean
  ;; Whether the client may freeze its script's next intent: there is one,
  ;; and its node holds no request, or its newest there is done with:
  ;; landed, kept, given up, or never with no merge to come. OPEN is the
  ;; nodes where the model would let a merge come: live, with an ID left.
  ;; One frozen request a node (C3): another node's request does not wait.
  ;; A replace or a move needs a revision to name: none is frozen on a
  ;; node the client knows only as gone, or not at all (no rule says what
  ;; a client does then; this one does nothing). But under pipeline, a
  ;; replace is frozen on a node whose create is pending, its If-Match
  ;; guessed (client-next-intent).
  (define (client-may-next flags c script open)
    (and (< (client-next c) (length script))
         (let* ((intent (list-ref script (client-next c))) (node (cadr intent)))
           (or (and (eq? (car intent) 'put-update) (pending-create flags c node) #t)
               (and (or (not (memq (car intent) '(put-update move trash purge)))
                        (number? (cadr (client-view c node))))
                    (let ((e (newest-on c node)))
                      (or (not e)
                          (let ((b (client-belief flags c e)))
                            (or (entry-given-up? e) (pair? b) (eq? b 'kept)
                                (and (eq? b 'never)
                                     (not (and (memq (request-node (entry-request e)) open)
                                               (merge-wanted? flags c e)))))))))))))

  ;; pending-create : Flags Client Symbol -> (U Entry #f)
  ;; Under pipeline, NODE's newest request when it is a create the client
  ;; holds, has had an answer to, and does not know the fate of: a
  ;; pipelining client freezes a replace on it before it is answered
  ;; applied, against the guide's advice. #f under any other client.
  (define (pending-create flags c node)
    (let ((e (newest-on c node)))
      (and e (flag? flags 'pipeline)
           (let ((r (entry-request e)))
             (and (eq? (request-operation r) 'put) (eq? (request-pre r) 'create)
                  (not (entry-given-up? e)) (pair? (entry-answers e))
                  (eq? (client-belief flags c e) 'unknown)
                  e)))))

  ;; client-next-intent : Client (Listof Intent) Symbol -> Client
  ;; The script's next intent frozen as request NEW, on the client's view:
  ;; a replace, a move, a trash or a purge at the view's revision; a
  ;; create; a link or an unlink. A replace of a node the client holds no
  ;; revision of is pipelined (client-may-next allows it only under
  ;; pipeline, on a pending create): its If-Match is 1, guessed, the node
  ;; taken to be as that create would make it.
  (define (client-next-intent c script new)
    (let* ((intent (list-ref script (client-next c)))
           (node (cadr intent))
           (v (client-view c node))
           (as-seen (list (cadr v) (caddr v) (cadddr v) (list-ref v 5)))
           (r (case (car intent)
                ((put-update)
                 (if (number? (cadr v))
                     (make-request new 'put node (cadr v) #f (list new) as-seen #f '())
                     (let ((ce (newest-on c node)))
                       (unless (and ce (eq? (request-operation (entry-request ce)) 'put)
                                    (eq? (request-pre (entry-request ce)) 'create))
                         (assertion-violation 'client-next-intent "a replace with no revision, and no create to guess on"))
                       (let ((cr (entry-request ce)))
                         (make-request new 'put node 1 #f (list new)
                                       (list 1 (request-carries cr) 'active (request-parent cr)) #f '() #t)))))
                ((put-create) (make-request new 'put node 'create #f (list new) 'none (caddr intent) '()))
                ((move) (make-request new 'move node (cadr v) #f '() as-seen (caddr intent) (cdddr intent)))
                ((trash purge) (make-request new (car intent) node (cadr v) #f '() as-seen #f '()))
                ((link unlink) (make-request new (car intent) node #f (list (caddr intent) (cadddr intent))
                                             '() #f #f '()))
                (else (assertion-violation 'client-next-intent "not an intent" intent)))))
      (make-client (append (client-entries c) (list (make-entry r '() #f #f)))
                   (client-views c) (+ (client-next c) 1) (client-contract c))))
)

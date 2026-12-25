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
;;;      and on a node's own routes a 404 for a node it has seen, and a
;;;      wrong_state (the node was at that revision in a state that refuses
;;;      the request, and a state changes only with the revision; a link's
;;;      wrong_state is not final, as an end can leave the trash). Any other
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
;;; And slice 11's restore mark (its plan's points 1 to 7, as the client's
;;; review has them): the server shows the file's mark on every answer made
;;; in a job, and refuses a write whose mark is not the file's (restored).
;;;   M1  the client keeps a mark with every revision it holds, the one from
;;;       the same answer (a view's mark);
;;;   M2  a write sends the mark its base revision came with; a write that
;;;       names no revision (a create, a link) sends the mark of the file
;;;       the client last synced to, the newest it holds a copy under;
;;;   M3  an answer whose mark is not that one (a restored refusal, or any
;;;       other) tells the client the file was restored: it syncs. It reads
;;;       again each node it has a request on (the sync, one step: each read
;;;       its own answer, all from one file);
;;;   M4  a lookup's answer whose mark is not the mark of the node's read is
;;;       no proof either way: it is not written down, and the client syncs;
;;;   M5  the owner's N9 (2026-12-02), a rule this model found missing: an
;;;       answer settles a request only when it carries the mark the request
;;;       is now judged under: its entry's. For a write with a base, the
;;;       mark that base came with (the view's when frozen, the head's for a
;;;       merge, its predecessor's for a successor); for a create or a link,
;;;       the mark the client was synced to when it froze it; after a sync,
;;;       the sync's (N10). So an applied answer, a replay, any refusal, a
;;;       link's kept answer, the lookup's found or its 404, from another
;;;       file, settles nothing (its mark is still noted, M3);
;;;   N10 proposed to the owner (2026-12-03, the closing review's B1), and
;;;       followed here: after a sync, each request not settled and sent
;;;       with another mark, held or given up, is judged under the sync's
;;;       mark (so an answer the file now serving gave it, a replay say,
;;;       settles it), and is held back: sent no more and merged into
;;;       nothing until the file now serving settles it, by such an answer
;;;       or by the lookup, GET /v1/requests/{id}. Found: it landed, at that
;;;       revision. unknown_request: it did not and never will, as each copy
;;;       of it carried another mark, which this file refuses (and no file
;;;       takes a mark it had before). Then a held one whose base the sync
;;;       read (the node as a GET shows it: revision, content, state,
;;;       parent; for a create, no node; a link names none) is sent again
;;;       unchanged, same ID, with the new mark; any other is lost: never,
;;;       and a held one is merged into the head as after a 412 (rule 4),
;;;       with a new ID. A revision is never sent with a mark it was not
;;;       read with.
;;; The marks are m0 (the start's), m1, m2 in the order the server takes
;;; them; the client never compares them but for equality.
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
;;;     each with a fourth element, its mark, left out when it is m0 (so a
;;;     trace from before slice 11 reads as it did): (applied 2 #t m1). A
;;;     server before slice 11 shows none; the model never restores one
;;;   Mark = m0 | m1 | m2 ...; a copy of a client that sends none carries
;;;     none
;;;   Entry = (request answers given-up? uncovered mark)
;;;     answers    the distinct answers received, sorted: the durable record
;;;     uncovered  #t once a copy was sent while the flag was not set: for
;;;                life; else #f, sent or not (and 'covered under the
;;;                covered-first-send variant, once its first copy went
;;;                while the flag was set)
;;;     mark       the mark its copies are sent with (M2), changed only by
;;;                a sync (M3); lost once a sync found its base gone, or it
;;;                was given up under another mark: it is then never
;;;   View = (node rev content state seen? parent)
;;;     the client's latest knowledge of a node: REV #f for none known, gone
;;;     when a read found none; SEEN? whether it has ever held a revision of
;;;     it (G6)
;;;   Client = (entries views next contract marks)
;;;     entries in freeze order; NEXT the index of the next intent in the
;;;     run's script; CONTRACT the flag: set, clear, or fresh (clear, and
;;;     nothing sent yet, so the probe is still worth making)
;;;     marks = (synced doubt view-marks): SYNCED the mark of the file the
;;;     client last synced to (m0 at the start); DOUBT #f, or the latest
;;;     mark an answer carried that was not SYNCED (M3: a sync is due);
;;;     VIEW-MARKS each view's mark, (node . mark), in the views' order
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
;;;     final-link-wrong-state  a link's echoed wrong_state is final, as a
;;;                      node's is (rule 2 says it is not)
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
;;;     no-mark          slice 11's limit: the client sends no mark, and
;;;                      reads none (a client from before slice 11)
;;;     one-mark         a wrong client: one mark for its whole copy, taken
;;;                      from every answer as it arrives, sent with every
;;;                      write; no sync
;;;     any-mark         a wrong client, the plan's first rules: any answer
;;;                      settles a request, whatever its mark (M5 dropped)
;;;     no-sync-lookup   a wrong client, the sync as N9 had it (before N10):
;;;                      each request sent with another mark is decided at
;;;                      once on the sync's read, sent again if the read is
;;;                      its base, else lost; a given-up one lost; no lookup.
;;;                      any-mark, landed-any-mark and kept-any-mark are
;;;                      built on it
;;;     revision-content a wrong client: the base compared by revision and
;;;                      content alone (the guide's first words), not the
;;;                      node's state and parent (the closing review's B2)
;;;     no-state         a wrong client: the base compared by revision,
;;;                      content and parent, not its state
;;;     unmarked-before-sync  its copies carry no mark until its first sync
;;;                      (an attack on N10's finality, not a client of the
;;;                      guide's)
;;;     kept-any-mark    a wrong client: M5 but for a link's kept answer (a
;;;                      PUT that found the link, an unlink's echoed 404),
;;;                      which settles a request from any file
;;;     landed-any-mark  a wrong client: M5 for refusals and kept answers
;;;                      only; an applied answer, a replay or a found from
;;;                      any file settles a request as landed, one the sync
;;;                      sent again with the new mark too
;;;     no-reread        a wrong client: on a mark not its own it takes that
;;;                      mark for the file's and sends its held writes again
;;;                      with it, their old revisions unread (its sync reads
;;;                      nothing)
(library (request-client)
  (export make-request request-id request-operation request-node request-pre request-link
          request-carries request-assumed request-parent request-alts request-guessed?
          entry-request entry-answers entry-given-up? entry-uncovered entry-mark
          client-entries client-views client-next client-contract client-entry client-view
          start-mark marked answer-mark lookup-mark
          client-synced client-doubt client-view-mark client-copy-mark
          client-may-sync? client-sync client-sync-nodes client-read-at client-judge-mark client-checking?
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
  ;; entry-mark : Entry -> (U Mark 'lost)
  (define (entry-request e) (car e))
  (define (entry-answers e) (cadr e))
  (define (entry-given-up? e) (caddr e))
  (define (entry-uncovered e) (cadddr e))
  (define (entry-mark e) (list-ref e 4))
  (define (make-entry r answers given-up? uncovered mark) (list r answers given-up? uncovered mark))
  (define (with-mark e mark)
    (make-entry (entry-request e) (entry-answers e) (entry-given-up? e) (entry-uncovered e) mark))

  ;; client-entries, client-views, client-next, client-contract : Client -> the field
  (define (client-entries c) (car c))
  (define (client-views c) (cadr c))
  (define (client-next c) (caddr c))
  (define (client-contract c) (cadddr c))
  (define (client-marks c) (list-ref c 4))
  (define (make-client entries views next contract marks) (list entries views next contract marks))

  ;; with-entries, with-views : Client X -> Client     the client with that field
  (define (with-entries c entries)
    (make-client entries (client-views c) (client-next c) (client-contract c) (client-marks c)))
  (define (with-views c views)
    (make-client (client-entries c) views (client-next c) (client-contract c) (client-marks c)))
  (define (with-contract c contract)
    (make-client (client-entries c) (client-views c) (client-next c) contract (client-marks c)))
  (define (with-marks c synced doubt view-marks)
    (make-client (client-entries c) (client-views c) (client-next c) (client-contract c)
                 (list synced doubt view-marks)))

  ;;; The restore mark (slice 11)

  ;; start-mark : Mark     the start's file's mark
  (define start-mark 'm0)

  ;; marked : Answer Mark -> Answer
  ;; The answer with MARK as its last element, left out when it is the
  ;; start's (so a trace from before slice 11 reads as it did).
  (define (marked a mark) (if (eq? mark start-mark) a (append a (list mark))))

  ;; answer-mark : Answer -> Mark     a write's, or a recorded lookup's (its fourth)
  (define (answer-mark a) (if (pair? (cdddr a)) (cadddr a) start-mark))

  ;; lookup-mark : (U (List 'found Natural) (List 'unknown Symbol)) -> Mark
  ;; The server's lookup answer's (its third).
  (define (lookup-mark a) (if (pair? (cddr a)) (caddr a) start-mark))

  ;; client-synced : Client -> Mark     the mark of the file it last synced to
  ;; client-doubt : Client -> (U Mark #f)     a mark not SYNCED an answer carried since
  (define (client-synced c) (car (client-marks c)))
  (define (client-doubt c) (cadr (client-marks c)))
  (define (view-marks c) (caddr (client-marks c)))

  ;; client-view-mark : Client Symbol -> Mark     the mark NODE's view came with (M1)
  (define (client-view-mark c node) (cdr (assq node (view-marks c))))

  (define (set-view-mark c node mark)
    (with-marks c (client-synced c) (client-doubt c)
                (map (lambda (p) (if (eq? (car p) node) (cons node mark) p)) (view-marks c))))

  ;; tracks-marks? : Flags -> Boolean
  ;; Whether the client keeps a mark a revision (M1): all but no-mark and
  ;; one-mark.
  (define (tracks-marks? flags) (not (or (flag? flags 'no-mark) (flag? flags 'one-mark))))

  ;; note-mark : Flags Client Mark -> Client
  ;; An answer carried MARK: under one-mark it is the client's one mark from
  ;; now; a client that tracks marks doubts when it is not the synced one
  ;; (M3); under no-mark nothing.
  (define (note-mark flags c mark)
    (cond ((flag? flags 'no-mark) c)
          ((flag? flags 'one-mark)
           (if (eq? mark (client-synced c)) c (with-marks c mark (client-doubt c) (view-marks c))))
          ((eq? mark (client-synced c)) c)
          (else (with-marks c (client-synced c) mark (view-marks c)))))

  ;; client-copy-mark : Flags Client Symbol -> (U Mark 'none)
  ;; The mark a copy of request ID sent now carries: its entry's (M2);
  ;; under one-mark the client's one mark; under no-mark none.
  (define (client-copy-mark flags c id)
    (cond ((flag? flags 'no-mark) 'none)
          ((and (flag? flags 'unmarked-before-sync) (eq? (client-synced c) start-mark)) 'none)
          (else (client-judge-mark flags c id))))

  ;; client-judge-mark : Flags Client Symbol -> (U Mark 'lost)
  ;; The mark request ID is now judged under (M5, N10): its entry's, the
  ;; one a sync judges it under while it is held back to be checked
  ;; (client-checking?); under one-mark the client's one mark.
  (define (client-judge-mark flags c id)
    (if (flag? flags 'one-mark)
        (client-synced c)
        (let ((m (entry-mark (client-entry c id)))) (if (pair? m) (cadr m) m))))

  ;; client-checking? : Entry -> Boolean
  ;; N10: a sync found the request sent with another mark and not settled:
  ;; it is held back, sent no more and merged into nothing, until an answer
  ;; from the file now serving settles it, the lookup's if no other.
  (define (client-checking? e) (pair? (entry-mark e)))

  ;; sync-lookup? : Flags -> Boolean
  ;; Whether the client's sync holds a request back to be checked (N10): not
  ;; under no-sync-lookup (the sync as N9 had it), nor under the wrong
  ;; clients built on that (any-mark, landed-any-mark, kept-any-mark).
  (define (sync-lookup? flags)
    (not (or (flag? flags 'no-sync-lookup) (flag? flags 'any-mark) (flag? flags 'landed-any-mark)
             (flag? flags 'kept-any-mark))))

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
  ;; for one that has heard nothing from it. Every view came with the
  ;; start's mark, the file the client is synced to.
  (define client-start
    (case-lambda
      ((views script first) (client-start views script first 'set))
      ((views script first contract)
       (client-next-intent (make-client '() views 0 contract
                                        (list start-mark #f (map (lambda (v) (cons (car v) start-mark)) views)))
                           script first))))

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

  ;; client-never-basis : Flags Client Entry -> (U 'lost '412 '404 'wrong-state 'reused 'lookup 'refusal #f)
  ;; The answer a final "did not land" rests on: the marks, when a sync
  ;; found its base lost to a restore (M3: no copy carries the file's
  ;; mark); an echoed 412 (rule 4);
  ;; an echoed 404 on a node's own route for a node the client has seen
  ;; (rule 2, L2); an echoed wrong_state on a node's own route (rule 2;
  ;; under final-link-wrong-state on a link's too); an echoed
  ;; request_id_reused (G1); the lookup's own 404
  ;; that rule 9 made final; or, for the variants, what they take as final.
  ;; The 412, the 404, the wrong_state and the lookup's only for a covered
  ;; request; the 412, the 404 and a node's wrong_state only for one whose
  ;; If-Match the server gave, not guessed
  ;; (a pipelined replace): the node seen now does not make a guess the
  ;; server's (the review of task 10-6, finding 2). Under seen-at-belief,
  ;; the 404 as it was judged before: the node seen when the belief is
  ;; formed, whatever the If-Match. #f when none is there.
  (define (client-never-basis flags c e)
    (let ((answers (settling flags c e)) (r (entry-request e)) (covered (client-covered? flags e)))
      (cond ((eq? (entry-mark e) 'lost) 'lost)
            ((exists (lambda (a) (and (refused? a 'precondition_failed) (trusted-412? flags c e a))) answers)
             '412)
            ((and (node-op? (request-operation r))
                  (exists (lambda (a) (and (refused? a 'not_found)
                                           (or (and (echoed? a) covered) (flag? flags 'trust-404))))
                          answers)
                  (seen? c (request-node r))
                  (or (not (request-guessed? r)) (flag? flags 'seen-at-belief)))
             '404)
            ((and covered
                  (exists (lambda (a) (and (refused? a 'wrong_state) (echoed? a))) answers)
                  (or (and (node-op? (request-operation r)) (not (request-guessed? r)))
                      (and (flag? flags 'final-link-wrong-state) (link-op? (request-operation r)))))
             'wrong-state)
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

  ;; settling : Flags Client Entry -> (Listof Answer)
  ;; M5 (the owner's N9): an answer settles a request only when it carries
  ;; the mark the request is now sent with (client-copy-mark: its entry's,
  ;; M2 and M3). These are the answers a never or a kept belief may rest
  ;; on. An answer is a fact of one file: a 412 from the file a restore
  ;; replaced says nothing of a copy sent again with the new mark (the
  ;; review's E). Under any-mark (the plan's first rules) and no-mark (which
  ;; reads no mark), every answer.
  (define (settling flags c e)
    (if (or (flag? flags 'any-mark) (flag? flags 'no-mark))
        (entry-answers e)
        (let ((m (client-judge-mark flags c (request-id (entry-request e)))))
          (filter (lambda (a) (eq? (answer-mark a) m)) (entry-answers e)))))

  ;; landing : Flags Client Entry -> (Listof Answer)
  ;; The answers a landed belief may rest on: settling's (M5); under
  ;; landed-any-mark, a wrong client, every one.
  (define (landing flags c e)
    (if (flag? flags 'landed-any-mark) (entry-answers e) (settling flags c e)))

  ;; kept? : Flags Client Entry -> Boolean
  ;; G2 and G3: a link's PUT that found the link, or an unlink's 404, each
  ;; with the echo; the unlink's, a 404, only for a covered request. Only
  ;; one that carries the mark the request is now sent with (M5, settling);
  ;; under kept-any-mark, a wrong client, any.
  (define (kept? flags c e)
    (let ((answers (if (flag? flags 'kept-any-mark) (entry-answers e) (settling flags c e)))
          (op (request-operation (entry-request e))))
      (or (exists (lambda (a) (and (eq? (car a) 'kept) (echoed? a))) answers)
          (and (eq? op 'unlink) (client-covered? flags e)
               (exists (lambda (a) (and (refused? a 'not_found) (echoed? a))) answers)))))

  ;; client-belief : Flags Client Entry -> (U (List 'landed (U Natural #f)) 'kept 'never 'unknown)
  ;; What the client believes of a request, from its answers alone. An
  ;; applied answer, a replay or the lookup's 200 is the truth whenever it
  ;; arrives: landed, at the revision it names (#f for a link's 201); but
  ;; only one that carries the mark the request is now sent with settles it
  ;; (M5, landing). Else kept (G2, G3). Else a final refusal: never. Else
  ;; unknown. Under final-link-404 a link's 404 is never, before kept.
  (define (client-belief flags c e)
    (let ((answers (entry-answers e)) (landed (landing flags c e)) (op (request-operation (entry-request e))))
      (cond ((or (answer-of 'applied landed) (answer-of 'replay landed) (answer-of 'found landed))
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
  ;; node is gone, as a read would show it. A client that keeps a mark a
  ;; revision (M1) takes only the answers from the file its view is of: an
  ;; answer from another file leaves the view, and the sync reads it. And
  ;; only those that settle the request (M5): one that settles nothing
  ;; moves no view (else a read and a lookup that does not settle could
  ;; move it back and forth for ever).
  (define (written-view flags c e)
    (let* ((r (entry-request e))
           (answers (if (tracks-marks? flags)
                        (let ((m (client-view-mark c (request-node r)))
                              (j (client-judge-mark flags c (request-id r))))
                          (filter (lambda (a) (and (eq? (answer-mark a) m) (eq? (answer-mark a) j))) (entry-answers e)))
                        (entry-answers e)))
           (b (cond ((or (answer-of 'applied answers) (answer-of 'replay answers) (answer-of 'found answers))
                     => (lambda (a) (list 'landed (cadr a))))
                    (else #f))))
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
  ;; Its mark is noted (note-mark): one not the synced one makes a sync due.
  (define (client-receive flags c id a)
    (let* ((e (client-entry c id))
           (e2 (make-entry (entry-request e) (set-add a (entry-answers e)) (entry-given-up? e)
                           (entry-uncovered e) (entry-mark e)))
           (c2 (with-contract (replace-entry c e2) (contract-after flags (client-contract c) a))))
      (note-mark flags (written-view flags c2 e2) (answer-mark a))))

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
          (with-contract (replace-entry c (make-entry (entry-request e) (entry-answers e) (entry-given-up? e) u2
                                                      (entry-mark e)))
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
  ;; Its mark is noted, as any answer's.
  (define (client-probe flags c a)
    (note-mark flags
               (if (or (eq? (car a) 'found) (eq? (cadr a) 'unknown_request))
                   (with-contract c 'set)
                   c)
               (lookup-mark a)))

  ;; client-lookup-answer : Flags Client Symbol (U (List 'found Natural) (List 'unknown Symbol)) -> Client
  ;; GET /v1/requests/{id}'s answer for a given-up request. Rule 9: the
  ;; lookup's own 404 is written down final when what the client knows as
  ;; it arrives shows the precondition passed. Under lookup-first the
  ;; judging waits for the belief; under no-rule-9 there is none.
  ;; M4: an answer whose mark is not the mark of the node's view (rule 9's
  ;; read) is no proof either way: it is not written down, its mark noted.
  (define (client-lookup-answer flags c id a)
    (let* ((e (client-entry c id)) (req (entry-request e)) (m (lookup-mark a)))
      (cond
       ((and (tracks-marks? flags) (not (eq? m (client-view-mark c (request-node req)))))
        (note-mark flags c m))
       ((client-checking? e)
        ;; N10: held back by a sync to (cadr mark), settled by the file now
        ;; serving: found, it landed; unknown_request, it did not and never
        ;; will (each copy carried another mark): then, held and its base
        ;; read, it is sent again unchanged with the new mark; else lost,
        ;; never, merged as after a 412 if held. An answer with another mark
        ;; settles nothing (M5)
        (let ((r (cadr (entry-mark e))))
          (cond ((not (eq? m r)) (note-mark flags c m))
                ((eq? (car a) 'found)
                 (let ((c2 (client-receive flags c id (marked (list 'found (cadr a) #f) m))))
                   (replace-entry c2 (with-mark (client-entry c2 id) r))))
                ((eq? (cadr a) 'unknown_request)
                 (let ((c2 (client-receive flags c id (marked (list 'unknown (cadr a) #f) m))))
                   (replace-entry c2 (with-mark (client-entry c2 id)
                                                (if (and (not (entry-given-up? e)) (base-read? flags c2 req))
                                                    r
                                                    'lost)))))
                (else (client-receive flags c id (marked (list 'unknown (cadr a) #f) m))))))
       (else
          (client-receive flags c id
                          (marked (if (eq? (car a) 'found)
                                      (list 'found (cadr a) #f)
                                      (list 'unknown (cadr a)
                                            (and (eq? (cadr a) 'unknown_request)
                                                 (not (flag? flags 'no-rule-9)) (not (flag? flags 'lookup-first))
                                                 (client-passed? flags c req))))
                                  m))))))

  ;; client-read : Client Symbol Head -> Client
  ;; A GET of NODE: the view takes the head, seen; or gone, for a 404.
  ;; Its mark is the synced one: client-read-at's, for a read that tells
  ;; nothing of the file.
  (define (client-read c node head)
    (client-read-at '() c node head (client-synced c)))

  ;; client-read-at : Flags Client Symbol Head Mark -> Client
  ;; A GET of NODE whose answer carried MARK: the view and its mark (M1),
  ;; the mark noted.
  (define (client-read-at flags c node head mark)
    (note-mark flags (read-view c node head mark) mark))

  ;; read-view : Client Symbol Head Mark -> Client     the view and its mark, nothing noted
  (define (read-view c node head mark)
    (let ((v (client-view c node)))
      (set-view-mark (set-view c (if head
                                     (list node (car head) (cadr head) (caddr head) #t (cadddr head))
                                     (list node 'gone '() #f (list-ref v 4) #f)))
                     node mark)))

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
                                  (not (client-checking? e))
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
  ;; as ID took it, at its precondition (guessed when ID's was), with ID's
  ;; mark, the one that base came with (M2): a put
  ;; whose body is edited, so it carries what ID carried and NEW's own
  ;; intent; a move to the next of its other parents.
  (define (client-give-up c id new)
    (let* ((e (client-entry c id)) (r (entry-request e))
           (c2 (replace-entry c (make-entry r (entry-answers e) #t (entry-uncovered e) (entry-mark e)))))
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
                          '() #f #f (entry-mark e)))))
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
  ;; Rule 4: a put or a move, held, never by a 412, or by its base lost to
  ;; a restore (M3: merged as after a 412).
  (define (merge-wanted? flags c e)
    (let ((r (entry-request e)))
      (and (node-op? (request-operation r)) (not (entry-given-up? e))
           (memq (client-never-basis flags c e) '(412 lost))
           #t)))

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

  ;; client-merge : Flags Client Symbol Head Symbol [Mark] -> Client
  ;; Rule 4: the head read, and a new request NEW frozen at the head's
  ;; revision: for a put, its body the merge of what ID carried with the
  ;; head's, from the revision ID expected (rule 9: a landed given-up ID's
  ;; revision is then the base), carrying ID's intents but those the client
  ;; believes landed, or that a request of its own believed landed on the node
  ;; carried (finding F); for a move, the same new parent; for a trash or a
  ;; purge, the same event, carrying nothing. The view takes the head.
  ;; MARK is the head's read's (the synced one when not given): the view's
  ;; and NEW's (M1, M2), and noted.
  (define client-merge
    (case-lambda
      ((flags c id head new) (client-merge flags c id head new (client-synced c)))
      ((flags c id head new mark) (merge-at flags c id head new mark))))

  (define (merge-at flags c id head new mark)
    (let* ((r (entry-request (client-entry c id)))
           (move? (eq? (request-operation r) 'move))
           (bare? (memq (request-operation r) '(move trash purge)))
           (carries (filter (lambda (m) (let ((g (client-entry c m)))
                                          (not (or (and g (landed? flags c g))
                                                   (carried-landed? flags c (request-node r) m)))))
                            (request-carries r)))
           (c2 (client-read-at flags c (request-node r) head mark)))
      (with-entries c2
                    (append (client-entries c2)
                            (list (make-entry (make-request new (request-operation r) (request-node r)
                                                            (car head) #f (if bare? '() carries) head
                                                            (if move? (request-parent r) #f) '())
                                              '() #f #f mark))))))

  ;; client-may-ask : Flags Client -> (Listof Symbol)
  ;; Rule 2: the given-up requests not resolved, whose fate the client may
  ;; ask of GET /v1/requests/{id}.
  (define (client-may-ask flags c)
    (map (lambda (e) (request-id (entry-request e)))
         (filter (lambda (e) (and (or (entry-given-up? e) (client-checking? e)) (not (client-resolved? flags c e))))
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
                (else (assertion-violation 'client-next-intent "not an intent" intent))))
           ;; M2: a revision from the view goes with the view's mark; a
           ;; create, a link, a guessed If-Match with the synced one
           (mark (if (and (number? (request-pre r)) (not (request-guessed? r)))
                     (client-view-mark c node)
                     (client-synced c))))
      (make-client (append (client-entries c) (list (make-entry r '() #f #f mark)))
                   (client-views c) (+ (client-next c) 1) (client-contract c) (client-marks c))))

  ;;; The sync (slice 11, M3)

  ;; client-may-sync? : Flags Client -> Boolean
  ;; A sync is due: an answer carried a mark not the synced one. Never
  ;; under no-mark or one-mark, which keep no mark a revision.
  (define (client-may-sync? flags c)
    (and (tracks-marks? flags) (client-doubt c) #t))

  ;; client-sync-nodes : Client -> (Listof Symbol)
  ;; The nodes a sync reads: those the client has a request on. Another
  ;; view names no revision a write of its sends: a revision-less write
  ;; sends the synced mark, and a write frozen on a view not read since
  ;; goes with that view's mark, and is refused restored.
  (define (client-sync-nodes c) (nodes-of c))

  ;; client-sync : Flags Client (Listof (Pair Symbol Head)) Mark -> Client
  ;; M3: READS, each node's head (#f for its 404), all read from the file
  ;; whose mark is MARK: each view and its mark take its read; MARK is the
  ;; synced one, and no sync is due. Then each request sent with another
  ;; mark and not resolved: given up, it is lost (never); held, it is sent
  ;; again with MARK when it names no revision, or when it is a create and
  ;; the read shows no node, or when the read is its base, the node as it
  ;; took it (revision, content, state and parent); else lost, and merged
  ;; as after a 412. Under no-reread nothing is read: the mark the doubt
  ;; holds is taken for the file's, every view's too, and every held
  ;; request is sent again with it, its base unread.
  (define (client-sync flags c reads mark)
    (if (flag? flags 'no-reread)
        (let ((m (client-doubt c)))
          (remark flags (with-marks c m #f (map (lambda (p) (cons (car p) m)) (view-marks c))) c m #f))
        (let ((c2 (fold-left (lambda (acc r) (read-view acc (car r) (cdr r) mark)) c reads)))
          (remark flags (with-marks c2 mark #f (view-marks c2)) c mark #t))))

  ;; remark : Flags Client Client Mark Boolean -> Client
  ;; C2's entries judged after a sync to MARK (client-sync), each resolved
  ;; or not as BEFORE, the client before the sync, has it; COMPARE? whether
  ;; a held request's base is compared with C2's view.
  (define (remark flags c2 before mark compare?)
    (with-entries
     c2
     (map (lambda (e)
            (let ((em (entry-mark e)) (r (entry-request e)))
              (cond ((or (eq? em 'lost) (eq? em mark) (equal? em (list 'check mark))) e)
                    ((client-resolved? flags before e) e)
                    ((and compare? (sync-lookup? flags)) (with-mark e (list 'check mark)))
                    ((entry-given-up? e) (with-mark e 'lost))
                    ((or (not compare?) (base-read? flags c2 r)) (with-mark e mark))
                    (else (with-mark e 'lost)))))
          (client-entries c2))))

  ;; base-read? : Flags Client Request -> Boolean
  ;; Whether the client's view of REQ's node is REQ's base: any for a link
  ;; or an unlink, which names none; no node for a create; else the node
  ;; as REQ took it, (rev content state parent).
  (define (base-read? flags c r)
    (let ((v (client-view c (request-node r))))
      (cond ((link-op? (request-operation r)) #t)
            ((eq? (request-pre r) 'create) (not (number? (cadr v))))
            ((flag? flags 'revision-content)
             (and (number? (cadr v)) (equal? (list (cadr v) (caddr v)) (list-head2 (request-assumed r)))))
            ((flag? flags 'no-state)
             (let ((a (request-assumed r)))
               (and (number? (cadr v)) (equal? (list (cadr v) (caddr v) (list-ref v 5)) (list (car a) (cadr a) (cadddr a))))))
            (else (and (number? (cadr v))
                       (equal? (list (cadr v) (caddr v) (cadddr v) (list-ref v 5)) (request-assumed r)))))))

  (define (list-head2 xs) (list (car xs) (cadr xs)))
)

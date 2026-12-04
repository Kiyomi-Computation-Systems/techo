#!r6rs
;;; (techo node-routes): the node routes, slice 4's (D3), slice 4b's
;;; lifecycle (L3, L6), slice 5a's tree (T3, T4, T7, T9), slice 5b's links
;;; (K3), slice 6's props and a Task's three commands (P7, P10, P11),
;;; slice 7a's tags (G1 to G8), slice 7b's search (R1, R5, R8), slice 8's
;;; change feed (F1 to F8, E1, E3), slice 10's request IDs (ADR-0014),
;;; slice 11's restore mark on answers and writes, and slice 12's fold of
;;; tags. The imperative shell.
;;;
;;;   PUT    /v1/nodes/:id                       create, with If-None-Match: * (201), under
;;;                                              the JSON's parent when it names one;
;;;                                              or replace, with If-Match: "N" (200)
;;;   GET    /v1/nodes/:id                       the node, with its ETag
;;;   DELETE /v1/nodes/:id                       purge, with If-Match: "N" (204, no body)
;;;   GET    /v1/nodes?state=&parent=&tag=       the account's nodes in one state (active
;;;                                              unless named): all of them, a node's
;;;                                              children, or the top level (null); with
;;;                                              ?tag=, repeated, those that carry every
;;;                                              tag named; paged, no bodies
;;;   GET    /v1/nodes/:id/revisions             its snapshots, newest first, no bodies
;;;   GET    /v1/nodes/:id/revisions/:n          one snapshot, whole
;;;   POST   /v1/nodes/:id/revisions/:n/restore  snapshot n copied as a new revision (200)
;;;   POST   /v1/nodes/:id/archive               a state change, with If-Match: "N": 200,
;;;   POST   /v1/nodes/:id/unarchive             the node without its body, and its ETag
;;;   POST   /v1/nodes/:id/trash
;;;   POST   /v1/nodes/:id/untrash
;;;   POST   /v1/nodes/:id/move                  {"parent": id or null}, with If-Match: "N":
;;;                                              200, the node without its body, its ETag
;;;   POST   /v1/nodes/:id/move-children         {"parent": id or null}, with the node's
;;;                                              If-Match: "N": 200, {"moved": N, "left": M},
;;;                                              no ETag
;;;   PUT    /v1/nodes/:id/links/:type/:target   make the link from :id to :target: 201 and
;;;                                              the link when made, 200 and the link, its
;;;                                              stored created, when it was there
;;;   DELETE /v1/nodes/:id/links/:type/:target   remove it: 204, no body
;;;   GET    /v1/nodes/:id/links?direction=&type= the node's links, out (unless named) or
;;;                                              in, of one type or all; paged, each item
;;;                                              {"type", "created", "node"}: the other
;;;                                              node without its body
;;;   POST   /v1/nodes/:id/done                  a Task's status, with If-Match: "N": 200,
;;;   POST   /v1/nodes/:id/wontdo                the node without its body, and its ETag
;;;   POST   /v1/nodes/:id/reopen
;;;   GET    /v1/tags                            the account's tags, each with its count
;;;                                              stopped at 1,000; paged, after a tag
;;;   POST   /v1/tags/rename                     {"from","to"}: a step of at most 500 nodes,
;;;                                              200, {"renamed": N, "left": M}, no ETag
;;;   POST   /v1/tags/remove                     {"tag"}: a step, 200, {"removed": N,
;;;                                              "left": M}, no ETag
;;;   POST   /v1/tags/normalise                  {"tags": [...]}: 200, {"stored": [...]}, each
;;;                                              word's stored form or null, in the order
;;;                                              sent; nothing read but the key, nothing
;;;                                              written; no ETag, no Techo-Mark
;;;   GET    /v1/search?q=&kind=&state=&parent=&tag=
;;;                                              the account's nodes the query finds, with
;;;                                              the list's filters and a kind; newest made
;;;                                              first, paged, no bodies, each item the
;;;                                              list's and its excerpt (a string)
;;;   GET    /v1/changes?after=&limit=           the account's changes after the cursor,
;;;                                              by seq, each with its node now (no body)
;;;                                              or null; {"items", "cursor", "latest"}
;;;   GET    /v1/changes/latest                  {"cursor", "seq"}: where the newest change
;;;                                              is, and its seq; the zero cursor and 0
;;;                                              for an account with none
;;;   GET    /v1/requests/:id                    the feed's item for the change the request
;;;                                              ID made (200), or 404 unknown_request
;;;
;;; Every node in an answer has its parent after its state: the id, or
;;; null at the top level. A snapshot has none. A node's tags follow its
;;; props, and a whole snapshot's: an array of stored forms, sorted, []
;;; for none; the revisions list shows none. A node's props and a
;;; snapshot's are as stored, with the kind's defaults filled in by
;;; stored-props->json: a Task's status, TODO, when none is stored (P9). A
;;; snapshot is shown by its node's kind, which its job reads with the
;;; node's head. Stored props that are no JSON object are a 500, and the
;;; raise names none of them. A link in an answer is
;;; {"source": id, "type": name, "target": id, "created": ms}. No link
;;; answer carries an ETag or a Location.
;;;
;;; Each handler is exactly one call of (techo auth): the PUT's, the two
;;; moves' and a tag's command's are db-write-with-body-as, and the fold's
;;; db-read-with-body-as, so no body is read before its key is known to be
;;; good; each of the others' is db-read-as or db-write-as. On
;;; the loop's thread, the prepare thunk makes the cheap checks, and the
;;; Reader of a write with a body reads it once the key has passed, so the
;;; order of checks is:
;;;
;;;   1. the key's shape (401), by (techo auth) itself, with no job;
;;;   2. the path's id, the path's revision, a link's type and target,
;;;      a search's `q` and `kind`, `limit`, `after`, `state`, `parent`,
;;;      `tag`, `direction`, `type` (400); a link whose source is its own
;;;      target, and a list's `after` of another type than its `type`
;;;      (400);
;;;   3. the preconditions: 428 for none, 400 for a bad shape (and for
;;;      If-None-Match on any write but a create); a link and a tag's
;;;      command take none, and If-Match or If-None-Match on one is the 400,
;;;      never 428 (on a GET, as on every GET, they are ignored);
;;;   3a. the request ID (slice 10, the review's P8): on the thirteen
;;;      routes that take Techo-Request-Id, a bad shape or the field twice
;;;      is the 400; on move-children and a tag's rename and removal, the
;;;      field at all is the 400 (J2); every other route ignores it;
;;;   3b. the mark (slice 11): on every write route, the sixteen, a
;;;      Techo-Mark of a bad shape (parse-mark's 'invalid) or the field
;;;      twice is the 400; a read ignores it;
;;;   4. the key of a write with a body, and of the fold (401), by a read
;;;      job of its own;
;;;   5. its Content-Type (415), then its body through wrap-json-body, under
;;;      request-cap for a PUT and move-body-cap for a move, a tag's
;;;      command and the fold (413; 400 invalid_json for JSON that does not
;;;      parse), then
;;;      for a PUT parse-content (400), then request-props (400: the props,
;;;      for the kind named, or for every kind when a replace names none),
;;;      then request-tags (400), then a body over body-cap (413
;;;      payload_too_large), then props over props-cap (413
;;;      props_too_large); for a move, parse-move-body (400); for a tag's
;;;      command, parse-rename-body or parse-remove-body (400); for the
;;;      fold, parse-normalise-body (400), and then its answer, on the
;;;      loop's thread, with no job after the key's. Props and
;;;      tags are judged here, before the job (the plans' reviews): a
;;;      request refused for its props or its tags makes no write job (R15,
;;;      L10);
;;;   6. the job: the key (401; again for a write with a body, as it may
;;;      have been revoked while the body came), then the file's restore
;;;      mark read (slice 11), then, for a request with an ID, its lookup
;;;      (the replay, or 409 request_id_reused), then the mark sent judged
;;;      against the file's (412 restored), then the work. A PUT's:
;;;      404, 412, wrong_state, kind_fixed, then the props' refusal
;;;      (invalid_request for props only another kind takes, when a replace
;;;      named none; props_too_large; status_fixed). A transition's: 404,
;;;      412, wrong_state, not_a_task, wrong_status. A list's and a
;;;      search's with a parent: 404 for none. A tag's command's: the
;;;      step, never 404 or 412.
;;;
;;; A write with a body reads its time once the body has come, so a slow
;;; upload is stamped with when it arrived; a restore, a state change, a
;;; transition and a link's PUT or DELETE, with no body, read it first.
;;; None of them reads a body or a Content-Type.
;;;
;;; A write's work finds the node (its revision, kind, state and parent, or
;;; none), and for a create or a move with a parent, the parent's head and
;;; its ancestors, which parent-verdict judges; for a purge, whether the
;;; node has children. It names the event, asks (techo nodes)' node-command,
;;; by which the write's table and the lifecycle's answer it, and performs
;;; the command it names: insert, write, copy, set-state, purge, move or
;;; move-children, or a refusal raised as a &refusal, so the job rolls
;;; back, the key's last_used with it. The answer follows from the command
;;; alone; the handler decides none of its own (ADR-0007). A missing node on
;;; a read is a &refusal too, and so is a list's ?parent= naming no node of
;;; the account. A state is a symbol in (techo nodes) and a string in the
;;; store; the work converts.
;;;
;;; The props a write stores come from (techo props), in the job, and judge
;;; nothing there but a Task's status and closed: an insert's and a write's
;;; from props-command, of the Draft for the kind made or the stored kind
;;; and, for a write, the stored props props-of reads (P11: none sent keeps
;;; them); a restore's from restore-props, the snapshot's with the node's
;;; status and closed (P10). A transition asks (techo tasks)' task-command,
;;; of what was found, the state, the kind and a Task's stored status; only
;;; once it names close, keep or open does the job read the node with its
;;; body, and write it as the next revision with the props transition-props
;;; makes and a change row named for the event. A refused transition reads
;;; no body (R16).
;;;
;;; A bulk move moves, in id order, up to move-children-cap of the node's
;;; children that may move under the new parent, each at its own revision,
;;; a revision and a change row each; the node itself is not written.
;;;
;;; A node's tags (slice 7a) are judged on the loop's thread by (techo
;;; tags), and only their stored forms enter a job. A create stores the
;;; request's ('() for none); a replace stores the list sent, or keeps the
;;; node's when none was sent (G2); a restore stores the snapshot's, as
;;; stored, never folded again (L11); a Task's transition keeps them. A
;;; filter's tags and a command's are judged the same way, before any job.
;;; A tag's command is one step of the store's rename-tag! or remove-tag!,
;;; of at most tag-step-cap nodes, in every state retag-states names: each
;;; touched node is bumped with a change row, op tags, and no snapshot.
;;;
;;; A link's work finds the source's head, for a PUT the target's too (a
;;; DELETE reads no target: a link's ends are live nodes of its owner, so
;;; "no such link" covers a bad one), and whether the link is there. It
;;; asks (techo links)' link-command, by which the lifecycle's table judges
;;; each end, and performs the command it names: link (the row and a change
;;; row on the source at its revision; no node row, no snapshot), keep
;;; (nothing written; the stored created answered), unlink, or a refusal
;;; raised as a &refusal. A link's list reads the node's head first, as the
;;; revisions list does: no node of the account is the 404, not an empty
;;; page; a trashed or an archived node's links are listed.
;;;
;;; A node's answer shows its stored state. A purged node is never found:
;;; the store leaves it out of every read, so it is a 404, and a create on
;;; its id a 412; as a parent, it is invalid_parent, as a missing one is.
;;;
;;; A job's work closes over plain data only: the id, the precondition, the
;;; kind, title, body and content type, the props' Drafts (request-props'
;;; answer: a canonical text, or a Task's record of checked values), the
;;; tags' stored forms, a parent's id, the path's revision, the event, the
;;; time, a link's type, target, direction and cursor, a search's terms.
;;; Never the request, never the parsed JSON, never the props or the tags
;;; as read, never q as sent. Nothing waits in a job: a body is read in its
;;; Reader, between its two jobs.
;;;
;;; A search (slice 7b) judges q by (techo search)'s parse-query, a kind
;;; against node-kinds, and the list's own parameters by node-filters,
;;; which the list uses too, all on the loop's thread. Its job reads a
;;; parent as the list's does, then hands search-page match-text of the
;;; key's own account, its hex, so no text of q is SQLite's syntax and no
;;; search reaches another account. A node is found by its own state, not
;;; its folder's (R5). An `after` that is no node of the account is an
;;; empty page, as the store answers it (B11); a purged one pages on.
;;;
;;; The feed (slice 8) is a read, one job a request, so latest and the
;;; items come from one snapshot. `after` is a cursor of 64 hex digits
;;; (slice 9a): the resume seq, the newest seq, the digest of the whole
;;; change row at the newest seq (type and target too), and the file's
;;; restore mark. It is parsed before any job by (techo feed)'s
;;; parse-cursor: refused, or given twice, the 400, as a limit the list
;;; refuses is. A cursor of slice 8, 48 digits its parser took, is the 410
;;; cursor_expired, raised in the job, so a bad key is a 401 first. The
;;; job reads the file's restore mark and the account's newest change row;
;;; with an after, the row at the cursor's newest seq when that is above
;;; 0; cursor-verdict judges the cursor by them and the mark, and expired
;;; is the 410 cursor_expired, raised as a &refusal. A cursor of another
;;; mark is expired, the zero cursor too; no after is judged by nothing and
;;; never expires: it reads from the start. Then the job reads LIMIT rows
;;; after the resume seq. Each item is change-item's: the change's seq,
;;; op, id, revision and created; link on a link or unlink row (null on
;;; one from before migration 9); node, the node as the list shows it now,
;;; without its body, and then snapshot, its newest snapshot's revision;
;;; null once it is purged. The page's cursor resumes after its last item,
;;; bound to the newest row the job read; an empty page gives the after as
;;; it was sent back (the zero cursor of the mark for none). Every cursor answered carries the file's mark. latest
;;; is that newest seq alone (E3). /v1/changes/latest answers, from one job
;;; too, the cursor bound to the newest row, resuming there, and its seq:
;;; the zero cursor of the mark and 0 for an account with no change.
;;;
;;; A request ID (slice 10, ADR-0014) is judged in the prepare, as 3a
;;; above, and its 16 bytes reach the job as plain data: a write with a
;;; body carries them in its Reader's data (the Upload, the Shift). The
;;; thirteen routes' plans are each wrapped by `judged`, around the
;;; whole plan, work and answer: in the write's job, after the key, the ID
;;; is looked up among the account's change rows (change-of-request), and
;;; (techo request-id)'s request-command answers: replay (the feed's item
;;; for that row, 200, Techo-Replayed: true, Cache-Control: no-store, no
;;; ETag); refuse-reused (409 request_id_reused, raised: the job rolls
;;; back); or apply: the work runs between two reads of the account's
;;; newest seq, and request-step names, of request-made's event, stamp
;;; (stamp-request! puts the ID on the one new row) or nothing. Nothing is
;;; caught around the work. Each of the thirteen handlers is `echoed`:
;;; every answer it makes to a request with a good ID carries it back as
;;; Techo-Request-Id (K7, K9). GET /v1/requests/:id is the lookup as a
;;; read job.
;;;
;;; The fold (slice 12) is no command and has no plan: it judges no
;;; precondition, request ID or mark (each ignored, of any shape, as a read
;;; ignores them), its one job is the key's check, and its answer comes
;;; from its body alone, so it is true in any history and carries no mark.
;;;
;;; The restore mark (slice 11). Every plan here is `marked`: its job reads
;;; the file's restore mark (restore-mark) first, after the key and before
;;; any other read, and every answer that job leads to carries it as
;;; Techo-Mark, the 2xx and each refusal its work raises (404, 409, 410,
;;; 412), so the mark and the answer's data come from one transaction. The
;;; key's 401, raised before the work, carries none; nor does any answer
;;; made before the job, or by the stack (500, 503, 504, the router's 404
;;; and 405). A write's plan is `judged`: a Techo-Mark sent, judged in the
;;; prepare as 3b above, reaches the job as plain data (an Upload's, a
;;; Shift's, a tag command's), and is judged there by (techo request-id)'s
;;; table, after the request ID and before the node: mark-verdict names it
;;; absent, same or other against the file's; request-command (an ID) or
;;; mark-command (none) answers; refuse-restored is the 412 restored,
;;; raised, so nothing is written and no ID is kept. A replay or a 409
;;; request_id_reused stands whatever mark was sent.
;;;
;;; Nothing raised here carries a title, a body, props, a tag or q. The
;;; database is reached only through db-read-as, db-write-as,
;;; db-write-with-body-as, db-read-with-body-as and (techo node-store).
(library (techo node-routes)
  (export node-routes)
  (import (rnrs)
          (only (circuit) make-res res-set-header req-header-values)
          (only (circuit http-server) body-failed? body-failed-status)
          (only (circuit json) make-json-res wrap-json-body req-json? req-json)
          (only (circuit router) route GET PUT POST DELETE req-path-param)
          (only (techo errors) problem-res status-problem-res make-refusal refusal? refusal-code)
          (only (techo keys) parse-limit)
          (only (techo store) account-id)
          (only (techo auth) make-plan db-read-as db-write-as db-write-with-body-as db-read-with-body-as)
          (only (techo requests) query-one query-all take json-type? bad-request)
          (only (techo nodes) node-kinds request-cap parse-node-id node-id->string parse-revision etag
                precondition parse-content content-kind content-title content-body
                content-content-type content-parent found found-for-create
                write-event node-command node-state->string string->node-state parse-state-param
                event-op depth-cap move-children-cap move-body-cap parse-move-body
                parse-parent-param parent-verdict child-kind-filter)
          (only (techo props) request-props draft-for props-command restore-props transition-props
                stored-props->json)
          (only (techo tasks) task-command)
          (only (techo search) parse-query match-text)
          (only (techo tags) request-tags filter-tags normalise-tag parse-rename-body
                parse-remove-body parse-normalise-body json->tags tag-step-cap tag-step-bytes)
          (only (techo links) parse-link-type parse-type-param parse-direction parse-link-cursor
                link-cursor link-command)
          (only (techo feed) zero-cursor make-cursor parse-cursor row-digest cursor-verdict change-item
                mark->string parse-mark)
          (only (techo node-store) node-in-use? node-head props-of node-of-owner nodes-page
                snapshot-exists? snapshot-of snapshots-page insert-node! write-node!
                set-node-state! purge-node! move-node! ancestors has-children? count-children
                children-heads link-of insert-link! delete-link! links-page
                tags-page rename-tag! remove-tag! search-page
                changes-newest change-at changes-page restore-mark change-of-request stamp-request!
                node-id node-kind node-title node-body node-content-type node-props
                node-revision node-created node-updated node-state node-parent node-tags
                snapshot-revision snapshot-title snapshot-body snapshot-content-type
                snapshot-props snapshot-created snapshot-tags
                change-row-seq change-row-created change-row-id change-row-revision change-row-op
                change-row-type change-row-target change-row-request
                feed-row-seq feed-row-op feed-row-id feed-row-revision feed-row-created
                feed-row-type feed-row-target feed-row-request feed-row-snapshot feed-row-node)
          (only (techo request-id) parse-request-id request-id->string request-command request-made
                request-step mark-verdict mark-command))

  ;; Runner = ((Tx -> Any) -> Any)
  ;; Clock = (-> Integer)

  ;;; Answers

  ;; node->json : Node Boolean -> Alist
  ;; id (lower case), kind, state (the stored one), parent (its id in lower
  ;; case, or null at the top level), title, body when BODY?, content_type,
  ;; props (as stored, with its kind's defaults filled in: a Task's status),
  ;; tags (its rows, sorted, as a vector: the writer writes a list as an
  ;; object, the empty one too, traps.md), revision, created, updated.
  ;; Never num, the owner or the author. Stored props that are no JSON
  ;; object raise, naming none of them: a 500.
  (define (node->json n body?)
    (append (list (cons "id" (node-id->string (node-id n)))
                  (cons "kind" (node-kind n))
                  (cons "state" (node-state n))
                  (cons "parent" (let ((p (node-parent n))) (if p (node-id->string p) 'null)))
                  (cons "title" (node-title n)))
            (if body? (list (cons "body" (node-body n))) '())
            (list (cons "content_type" (node-content-type n))
                  (cons "props" (stored-props->json (node-kind n) (node-props n)))
                  (cons "tags" (list->vector (node-tags n)))
                  (cons "revision" (node-revision n))
                  (cons "created" (node-created n))
                  (cons "updated" (node-updated n)))))

  ;; snapshot->json : String Snapshot Boolean -> Alist
  ;; revision, title, body when BODY?, content_type, props (as stored, with
  ;; the defaults of KIND, its node's kind, filled in), tags when BODY? (the
  ;; snapshot whole: its stored text read by json->tags, as a vector; a
  ;; list page has none), created. Stored tags that are no JSON array of
  ;; strings raise, naming none of them: a 500.
  (define (snapshot->json kind s body?)
    (append (list (cons "revision" (snapshot-revision s))
                  (cons "title" (snapshot-title s)))
            (if body? (list (cons "body" (snapshot-body s))) '())
            (list (cons "content_type" (snapshot-content-type s))
                  (cons "props" (stored-props->json kind (snapshot-props s))))
            (if body? (list (cons "tags" (list->vector (json->tags (snapshot-tags s))))) '())
            (list (cons "created" (snapshot-created s)))))

  ;; node-answer : Natural Node -> Res     STATUS, the node whole, its ETag
  (define (node-answer status n)
    (res-set-header (make-json-res status (node->json n #t)) "etag" (etag (node-revision n))))

  ;; page-answer : Natural (A -> Alist) (A -> Any) -> ((Listof A) -> Res)
  ;; ROWS is what the store gave for LIMIT + 1: a row past LIMIT says there
  ;; is a next page, which starts after the last row shown, NEXT of it.
  (define (page-answer limit ->json next-of)
    (lambda (rows)
      (let ((shown (take rows limit)))
        (make-json-res 200
                       (list (cons "items" (list->vector (map ->json shown)))
                             (cons "next" (if (> (length rows) limit)
                                              (next-of (car (reverse shown)))
                                              'null)))))))

  ;; written : (Pair CommandKind (U Node #f (Pair Natural Natural))) -> Res
  ;; A write's answer, by the command its job performed: insert is 201 with
  ;; Location, the id in lower case; write and copy are 200, each with the
  ;; node whole and its ETag; set-state and move are 200, the node without
  ;; its body (the client has it, and the job read none), and its ETag; a
  ;; Task's transition, close, keep or open, is 200 the same way, the node
  ;; without the body it copied (P7); purge is
  ;; 204, no body and no ETag, as nothing is left to tag; move-children is
  ;; 200, {"moved": N, "left": M}, of the pair (N . M), and no ETag, as the
  ;; node was not written. Any other command is an assertion violation.
  (define (written outcome)
    (let ((command (car outcome)) (n (cdr outcome)))
      (case command
        ((insert) (res-set-header (node-answer 201 n) "location"
                                  (string-append "/v1/nodes/" (node-id->string (node-id n)))))
        ((write copy) (node-answer 200 n))
        ((set-state move close keep open)
         (res-set-header (make-json-res 200 (node->json n #f)) "etag" (etag (node-revision n))))
        ((purge) (make-res 204 '() #f))
        ((move-children) (make-json-res 200 (list (cons "moved" (car n)) (cons "left" (cdr n)))))
        (else (assertion-violation 'node-routes "a write's answer has no such command" command)))))

  ;; link->json : Bytevector String Bytevector Natural -> Alist
  ;; source, type, target (each id in lower case), created.
  (define (link->json source type target created)
    (list (cons "source" (node-id->string source)) (cons "type" type)
          (cons "target" (node-id->string target)) (cons "created" created)))

  ;; linked : Bytevector String Bytevector -> ((Pair Symbol (U Natural #f)) -> Res)
  ;; A link's answer, by the command its job performed, of the link from
  ;; SOURCE to TARGET of TYPE: link is 201 and keep 200, each with the link
  ;; and the created its job answered (now for link, the stored one for
  ;; keep); unlink is 204, no body. No ETag and no Location: a link is no
  ;; node's revision, and has no route of its own to read. Any other
  ;; command is an assertion violation.
  (define (linked source type target)
    (lambda (outcome)
      (let ((command (car outcome)) (created (cdr outcome)))
        (case command
          ((link) (make-json-res 201 (link->json source type target created)))
          ((keep) (make-json-res 200 (link->json source type target created)))
          ((unlink) (make-res 204 '() #f))
          (else (assertion-violation 'node-routes "a link's answer has no such command" command))))))

  ;; link-item->json : (List String Natural Node) -> Alist
  ;; A link list's item, of links-page's row: type, created, and the node
  ;; at the other end as the nodes list gives it, without its body.
  (define (link-item->json row)
    (list (cons "type" (car row)) (cons "created" (cadr row)) (cons "node" (node->json (caddr row) #f))))

  ;; link-item-next : (List String Natural Node) -> String
  ;; The next of a page ending on ROW: its type and the other node's id.
  (define (link-item-next row) (link-cursor (car row) (node-id (caddr row))))

  ;; tag-item->json : (Pair String Natural) -> Alist
  ;; A tags list's item, of tags-page's row: tag, and count, the store's
  ;; count stopped at 1,000 (H6).
  (define (tag-item->json row) (list (cons "tag" (car row)) (cons "count" (cdr row))))

  ;; search-item->json : (Pair Node String) -> Alist
  ;; A search's item, of search-page's row: the node as the list shows it,
  ;; without its body, and then excerpt, 240 of its newest body's
  ;; characters around the first match, or its opening (search-page; D4):
  ;; a string, "" for an empty body.
  (define (search-item->json row)
    (append (node->json (car row) #f)
            (list (cons "excerpt" (cdr row)))))

  ;; search-item-next : (Pair Node String) -> String
  ;; The next of a page ending on ROW: its node's id, as the list's.
  (define (search-item-next row) (node-id->string (node-id (car row))))

  ;; retagged : String -> ((Pair Natural Natural) -> Res)
  ;; A tag's command's answer, of its step's (touched . left): 200,
  ;; {WORD: touched, "left": left}, WORD renamed or removed. No ETag: a step
  ;; names no one node.
  (define (retagged word)
    (lambda (step) (make-json-res 200 (list (cons word (car step)) (cons "left" (cdr step))))))

  ;; stored-answer : (Listof (U String #f)) -> Res
  ;; The fold's answer (slice 12), of parse-normalise-body's: 200,
  ;; {"stored": [...]}, each word's stored form, or null for one refused,
  ;; in the order sent; an array, [] for none (the writer writes a list as
  ;; an object, traps.md). No ETag, Location, Cache-Control or Techo-Mark:
  ;; it is made from the body alone, so it is true in any history.
  (define (stored-answer forms)
    (make-json-res 200 (list (cons "stored" (list->vector (map (lambda (t) (or t 'null)) forms))))))

  ;;; The feed's answers (slice 8): pure, of what its job read

  ;; change-digest : ChangeRow -> Natural
  ;; The row's check, (techo feed)'s row-digest of the whole row: its seq,
  ;; created, node, revision, op, type and target, and its request ID
  ;; where it has one (slice 10).
  (define (change-digest r)
    (row-digest (change-row-seq r) (change-row-created r) (change-row-id r) (change-row-revision r)
                (change-row-op r) (change-row-type r) (change-row-target r) (change-row-request r)))

  ;; newest-seq : (U ChangeRow #f) -> Natural     NEWEST's seq, 0 for no row
  (define (newest-seq newest) (if newest (change-row-seq newest) 0))

  ;; newest-cursor : Natural (U ChangeRow #f) -> String
  ;; The cursor at NEWEST, the account's newest row: resume and newest its
  ;; seq, its digest, and MARK, the file's; the zero cursor of MARK for an
  ;; account with no change.
  (define (newest-cursor mark newest)
    (if newest
        (make-cursor (change-row-seq newest) (change-row-seq newest) (change-digest newest) mark)
        (zero-cursor mark)))

  ;; page-cursor : (U String #f) Natural (U ChangeRow #f) (Listof FeedRow) -> String
  ;; Where a page of ROWS resumes: after its last row, bound to NEWEST, the
  ;; newest row its job read (there is one when there is a row), with MARK,
  ;; the file's. When it has none: AFTER, the text sent, which the verdict
  ;; found to carry MARK; or, when none was sent, the zero cursor of MARK.
  ;; Never null: a loop that pages until null would never end.
  (define (page-cursor after mark newest rows)
    (cond ((pair? rows)
           (make-cursor (feed-row-seq (car (reverse rows))) (change-row-seq newest) (change-digest newest) mark))
          (after after)
          (else (zero-cursor mark))))

  ;; feed-link : FeedRow -> (U (Pair String String) 'none 'unknown)
  ;; change-item's link of R: 'none but on a link or unlink row; there, its
  ;; type and its other end's id, lower case; 'unknown when the row names
  ;; neither (written before migration 9).
  (define (feed-link r)
    (cond ((not (member (feed-row-op r) '("link" "unlink"))) 'none)
          ((and (feed-row-type r) (feed-row-target r))
           (cons (feed-row-type r) (node-id->string (feed-row-target r))))
          (else 'unknown)))

  ;; feed-item->json : FeedRow -> Alist
  ;; An item, change-item's of R: request is the ID on the row, its text,
  ;; or null (slice 10); node is the node as the list shows it,
  ;; node->json without its body, then snapshot, the revision of its
  ;; newest snapshot; JSON null when the row carries no node (purged).
  (define (feed-item->json r)
    (let ((n (feed-row-node r)) (request (feed-row-request r)))
      (change-item (feed-row-seq r) (feed-row-op r) (node-id->string (feed-row-id r)) (feed-row-revision r)
                   (feed-row-created r) (feed-link r)
                   (if n (append (node->json n #f) (list (cons "snapshot" (feed-row-snapshot r)))) 'null)
                   (and request (request-id->string request)))))

  ;; latest-answer : (Pair Natural (U ChangeRow #f)) -> Res
  ;; 200, {"cursor", "seq"} of what latest's job read, the file's mark and
  ;; the newest row, as newest-cursor and newest-seq make them.
  (define (latest-answer found)
    (let ((mark (car found)) (newest (cdr found)))
      (make-json-res 200 (list (cons "cursor" (newest-cursor mark newest)) (cons "seq" (newest-seq newest))))))

  ;; feed-answer : (U String #f) -> ((List Natural (U ChangeRow #f) (Listof FeedRow)) -> Res)
  ;; A page's answer, of AFTER as sent (#f for none) and what its job read,
  ;; the file's mark, the newest row and the page's rows: 200, {"items",
  ;; "cursor", "latest": {"seq"}}.
  (define (feed-answer after)
    (lambda (found)
      (let ((mark (car found)) (newest (cadr found)) (rows (caddr found)))
        (make-json-res 200 (list (cons "items" (list->vector (map feed-item->json rows)))
                                 (cons "cursor" (page-cursor after mark newest rows))
                                 (cons "latest" (list (cons "seq" (newest-seq newest)))))))))

  ;;; The file's restore mark (slice 11)

  ;; mark-header : Req -> (U Natural #f 'invalid)
  ;; parse-mark of REQ's one Techo-Mark field: #f for none, the mark for
  ;; one good one; 'invalid for a bad shape, or the field twice.
  (define (mark-header req)
    (let ((vs (req-header-values req "techo-mark")))
      (cond ((null? vs) #f)
            ((null? (cdr vs)) (parse-mark (car vs)))
            (else 'invalid))))

  ;; &marked : the file's mark, read in a job, beside a &refusal its work
  ;; raised. Only the mark: nothing of the request.
  (define-condition-type &marked &condition make-marked marked? (mark marked-mark))

  ;; with-mark : Res Natural -> Res     RES with Techo-Mark, MARK's text
  (define (with-mark res mark) (res-set-header res "techo-mark" (mark->string mark)))

  ;; refused-with-mark : &refusal -> Res
  ;; A marked plan's answer to a refusal: its code in the format, with
  ;; Techo-Mark when the refusal carries the mark its job read (one the
  ;; work raised); the key's 401, raised before the work, carries none.
  (define (refused-with-mark e)
    (let ((res (problem-res (refusal-code e))))
      (if (marked? e) (with-mark res (marked-mark e)) res)))

  ;; MarkedWork = (Tx Account Key Natural -> A)
  ;;   a Work handed the file's mark, read in its job

  ;; marked : MarkedWork (A -> Res) -> Plan
  ;; The plan of every route here: its work, in the job, after the key,
  ;; reads the file's restore mark once, first, and is handed it; ANSWER
  ;; of what the work returned, and the answer to every refusal the work
  ;; raises, carry it as Techo-Mark (refused-with-mark), so an answer's
  ;; mark and its data come from one transaction, never two jobs. Nothing
  ;; is caught: a &refusal the work raises is raised again at once, from
  ;; where it was raised, with the mark beside it (&marked), so the job
  ;; still raises and rolls back; anything else goes on as it was raised.
  (define (marked work answer)
    (make-plan
     (lambda (tx account key)
       (let ((mark (restore-mark tx)))
         (with-exception-handler
          (lambda (e)
            (if (refusal? e)
                (raise (condition e (make-marked mark)))
                (raise-continuable e)))
          (lambda () (cons mark (work tx account key mark))))))
     (lambda (found) (with-mark (answer (cdr found)) (car found)))
     refused-with-mark))

  ;; unmarked : Work -> MarkedWork     WORK, the mark handed it unused
  (define (unmarked work) (lambda (tx account key mark) (work tx account key)))

  ;;; A write's request ID (slice 10, ADR-0014)

  ;; Request = (List Bytevector Symbol (U 'create Natural #f) (U String #f) (U Bytevector #f))
  ;;   (techo request-id)'s: the node the path names (a link's source), the
  ;;   route's operation, its precondition ('create, the If-Match, or #f
  ;;   for a link), and a link's type and target (#f, #f for any other)

  ;; request-header : Req -> (U Bytevector #f 'invalid)
  ;; parse-request-id of every Techo-Request-Id field REQ carries: #f for
  ;; none, the ID's 16 bytes for one good one, else 'invalid.
  (define (request-header req) (parse-request-id (req-header-values req "techo-request-id")))

  ;; echoed : Handler -> Handler
  ;; One of the thirteen routes that take the header: HANDLER's answer,
  ;; whatever it is, with Techo-Request-Id set to the ID's text when REQ
  ;; carried one good ID (K7, K9): the echo says this server keeps the
  ;; contract. Only what HANDLER answers carries it: a raise goes on as it
  ;; was raised, so a 500, a 503 or a 504, made outside the route, has
  ;; none.
  (define (echoed handler)
    (lambda (req)
      (let* ((res (handler req))
             (rid (request-header req)))
        (if (bytevector? rid)
            (res-set-header res "techo-request-id" (request-id->string rid))
            res))))

  ;; feed-change : FeedRow -> (List Bytevector String Natural (U String #f) (U Bytevector #f))
  ;; R as same-request? judges a change row: its node, op, revision, and
  ;; a link's type and target.
  (define (feed-change r)
    (list (feed-row-id r) (feed-row-op r) (feed-row-revision r) (feed-row-type r) (feed-row-target r)))

  ;; replay-answer : FeedRow -> Res
  ;; A replay's answer: 200, the feed's item for R exactly as GET
  ;; /v1/changes shows it (its revision the one the request produced, its
  ;; node as it is now, null once purged, its request), Techo-Replayed:
  ;; true and Cache-Control: no-store (K12). No ETag: the item's node may
  ;; be past that revision.
  (define (replay-answer r)
    (res-set-header (res-set-header (make-json-res 200 (feed-item->json r)) "techo-replayed" "true")
                    "cache-control" "no-store"))

  ;; judged : (U Bytevector #f) (U Request #f) (U Natural #f) Work (A -> Res) -> Plan
  ;; The plan of every write route, the sixteen: WORK and ANSWER as they
  ;; are for a request with no ID and no mark, marked: the file's mark read
  ;; first in the write's own job, after the key, and shown on every answer
  ;; the job leads to. Then, in that job and before the node is read (so
  ;; before the 404, the 412 and every 409): with RID, one of the thirteen
  ;; routes' request IDs, its REQUEST, the ID looked up among the account's
  ;; change rows (change-of-request) and request-command asked of that
  ;; row, REQUEST and the verdict on SENT, the mark the request carried
  ;; (#f for none), against the file's (mark-verdict); with no ID,
  ;; mark-command of that verdict alone. replay answers the row's change
  ;; and writes nothing, whatever mark was sent; refuse-reused is the 409
  ;; request_id_reused, and refuse-restored the 412 restored, each raised
  ;; so the job rolls back: nothing written, no ID kept. apply runs WORK:
  ;; with no ID as it is; with one, between two reads of the account's
  ;; newest seq, then performs the command request-step names for unused
  ;; and the event request-made names of the rows WORK made: stamp puts RID
  ;; on the one new row, in the same transaction; nothing keeps no trace
  ;; (a link's PUT that found the link). More than one row is
  ;; request-made's assertion violation. Nothing is caught around WORK: a
  ;; refusal it raises rolls the job back, and nothing is stamped
  ;; (traps.md). Its answer is replay-answer's for a replay, ANSWER's of
  ;; what WORK returned for the rest.
  (define (judged rid request sent work answer)
    (marked
     (lambda (tx account key mark)
       (let* ((owner (account-id account))
              (found (and rid (change-of-request tx owner rid)))
              (verdict (mark-verdict sent mark)))
         (case (if rid
                   (request-command (and found (feed-change found)) request verdict)
                   (mark-command verdict))
           ((replay) (cons 'replay found))
           ((refuse-reused) (raise (make-refusal 'request_id_reused owner)))
           ((refuse-restored) (raise (make-refusal 'restored owner)))
           ((apply)
            (if rid
                (let* ((before (newest-seq (changes-newest tx owner)))
                       (done (work tx account key))
                       (after (newest-seq (changes-newest tx owner))))
                  (let-values (((next command) (request-step 'unused (request-made (- after before)))))
                    (case command
                      ((stamp) (stamp-request! tx owner after rid))
                      ((nothing) #f)
                      (else (assertion-violation 'node-routes "the request machine named no command here"
                                                 command))))
                  (cons 'applied done))
                (cons 'applied (work tx account key))))
           (else (assertion-violation 'node-routes "the request machine has no such answer here")))))
     (lambda (outcome)
       (if (eq? (car outcome) 'replay)
           (replay-answer (cdr outcome))
           (answer (cdr outcome))))))

  ;;; The work of a write, in its job

  ;; refusal-codes : (Listof (Pair CommandKind Symbol))
  ;; Each refusal a job may meet, of node-command, task-command and
  ;; props-command, and its code.
  (define refusal-codes
    '((refuse-404 . not_found) (refuse-409 . kind_fixed) (refuse-412 . precondition_failed)
      (refuse-wrong-state . wrong_state) (refuse-invalid-parent . invalid_parent)
      (refuse-would-loop . would_loop) (refuse-has-children . has_children)
      (refuse-invalid-props . invalid_request) (refuse-props-too-large . props_too_large)
      (refuse-status-fixed . status_fixed) (refuse-not-a-task . not_a_task)
      (refuse-wrong-status . wrong_status)))

  ;; refuse : CommandKind Bytevector -> !
  ;; The refusal COMMAND names, raised as a &refusal for OWNER, so the job
  ;; rolls back. It carries the code and the account only.
  (define (refuse command owner)
    (raise (make-refusal (cdr (assq command refusal-codes)) owner)))

  ;; props-text : (U (Pair 'write String) Symbol) Bytevector -> String
  ;; props-command's answer: the text to store, or its refusal raised for
  ;; OWNER. Any other answer is an assertion violation with no irritant:
  ;; none of the request's props leave in a raise.
  (define (props-text answer owner)
    (cond ((and (pair? answer) (eq? (car answer) 'write)) (cdr answer))
          ((memq answer '(refuse-invalid-props refuse-props-too-large refuse-status-fixed))
           (refuse answer owner))
          (else (assertion-violation 'node-routes "props-command has no such answer"))))

  ;; Head = (List Natural String String (U Bytevector #f))
  ;;   node-head's revision, kind, state and parent

  ;; head-state : (U Head #f) -> (U Symbol #f)
  ;; The stored state as (techo nodes) names it; #f for no node.
  (define (head-state head)
    (and head (string->node-state (caddr head))))

  ;; judge-parent : Tx Bytevector (U Bytevector #f) Bytevector (U String #f)
  ;;                -> (values Verdict (U String #f))
  ;; The verdict on PARENT, the new parent of a create, a move or a bulk
  ;; move for OWNER, and the parent's kind. For an id, its head (owner's
  ;; alone: missing, another account's and purged all read as none) and up
  ;; to depth-cap of its ancestors are read; for the top level (#f),
  ;; nothing. parent-verdict judges them, with KEEP-OUT, the id that may
  ;; not be the parent or among its ancestors, and KIND, the kind going in
  ;; (#f for a bulk move). The kind is #f for the top level and for none.
  (define (judge-parent tx owner parent keep-out kind)
    (if parent
        (let ((head (node-head tx owner parent)))
          (values (parent-verdict parent (and head (list (cadr head) (head-state head)))
                                  (ancestors tx owner parent depth-cap) keep-out kind)
                  (and head (cadr head))))
        (values (parent-verdict #f #f '() keep-out kind) #f)))

  ;; verdict-of : Tx Bytevector (U Bytevector #f) Bytevector (U String #f) -> Verdict
  ;; judge-parent's verdict alone.
  (define (verdict-of tx owner parent keep-out kind)
    (let-values (((verdict parent-kind) (judge-parent tx owner parent keep-out kind)))
      verdict))

  ;; put-work : Bytevector Precondition (U String #f) String String String
  ;;            (U (Listof (Pair String Draft)) 'absent) (U (Listof String) 'keep)
  ;;            (U Bytevector #f) Natural -> Work
  ;; A PUT's work: what the job found (node-in-use? for a create, node-head
  ;; for a replace), the stored state, the event, for a create the verdict
  ;; on its PARENT (the id made kept out, its kind going in; ok for the top
  ;; level), node-command, and the command it names performed. A replace's
  ;; PARENT is #f: parse-content refuses one. DRAFTS are request-props'
  ;; answer, judged before the job; only once node-command names insert or
  ;; write does props-command make the text to store, of the kind's Draft:
  ;; for an insert the kind made, for a write the stored kind and the
  ;; stored props, which props-of reads. So the order is 404, 412,
  ;; wrong_state, kind_fixed, then the props' refusal: invalid_request for
  ;; props that suit another kind (a replace that named none),
  ;; props_too_large, status_fixed. TAGS, request-tags' stored forms judged
  ;; before the job, are an insert's (a list: '() for none sent) and a
  ;; write's (a list replaces the node's, 'keep, none sent, keeps them:
  ;; G2); they refuse nothing here. Answers the command and the node; a
  ;; refusal is raised. A command a PUT has no action for is an assertion
  ;; violation.
  (define (put-work id pre kind title body type drafts tags parent now)
    (lambda (tx account key)
      (let* ((owner (account-id account))
             (create? (eq? pre 'create))
             (head (and (not create?) (node-head tx owner id)))
             (found-kind (if create?
                             (found-for-create (node-in-use? tx id))
                             (found (and head (car head)) pre)))
             (event (write-event 'put pre kind (and head (cadr head)) #f))
             (verdict (if create? (verdict-of tx owner parent id kind) 'ok)))
        (let-values (((command next) (node-command found-kind (head-state head) event verdict #f)))
          (case command
            ((insert)
             (let ((props (props-text (props-command kind (draft-for drafts kind) #f #t now) owner)))
               (cons command (insert-node! tx id owner kind title body type props parent tags now))))
            ((write)
             (let* ((stored-kind (cadr head))
                    (stored (props-of tx owner id))
                    (props (props-text (props-command stored-kind (draft-for drafts stored-kind)
                                                      stored #f now)
                                       owner)))
               (cons command (write-node! tx id owner pre title body type props tags "update" now))))
            ((refuse-404 refuse-409 refuse-412 refuse-wrong-state refuse-invalid-parent
              refuse-would-loop)
             (refuse command owner))
            (else (assertion-violation 'node-routes "a PUT has no action for this command"
                                       command)))))))

  ;; restore-work : Bytevector Natural Natural Natural -> Work
  ;; A restore's work: the node's head and what was found; whether the node
  ;; has snapshot N, asked by snapshot-exists? whenever a node was found, at
  ;; the revision given or another, so the event is restore when it has it;
  ;; restore-unknown when no node was found (none x restore cannot happen);
  ;; node-command, with the stored state; and the command performed. Only
  ;; copy reads the snapshot whole, and writes its title, body and content
  ;; type as the next revision, with the props restore-props makes of the
  ;; snapshot's and the node's stored ones: a Task keeps its status and
  ;; closed (P10); and the snapshot's tags as stored, its JSON text, which
  ;; the store expands, never folded again (L11): a snapshot from before
  ;; migration 7 holds [] and clears them.
  (define (restore-work id pre n now)
    (lambda (tx account key)
      (let* ((owner (account-id account))
             (head (node-head tx owner id))
             (found-kind (found (and head (car head)) pre))
             (event (write-event 'restore pre #f #f (and head (snapshot-exists? tx owner id n)))))
        (let-values (((command next) (node-command found-kind (head-state head) event 'ok #f)))
          (case command
            ((copy)
             (let* ((snap (snapshot-of tx owner id n))
                    (props (restore-props (cadr head) (snapshot-props snap) (props-of tx owner id))))
               (cons command
                     (write-node! tx id owner pre (snapshot-title snap) (snapshot-body snap)
                                  (snapshot-content-type snap) props (snapshot-tags snap) "restore"
                                  now))))
            ((refuse-404 refuse-412 refuse-wrong-state) (refuse command owner))
            (else (assertion-violation 'node-routes "a restore has no action for this command"
                                       command)))))))

  ;; task-status : String -> Symbol
  ;; A Task's stored props text: its status, as stored-props->json answers
  ;; it, TODO filled in when none is stored, as the task table's symbol.
  (define (task-status stored)
    (string->symbol (cdr (assoc "status" (stored-props->json "task" stored)))))

  ;; task-work : Bytevector Natural Symbol Natural -> Work
  ;; A transition's work, EVENT done, wontdo or reopen: the node's head and
  ;; what was found; for a node found at the revision given whose kind is
  ;; task, in any state, its stored props (props-of) and its status; else no
  ;; status. task-command answers, of what was found, the state, the kind,
  ;; the status and EVENT: 404, 412, wrong_state, not_a_task, wrong_status,
  ;; in that order, or close, keep or open and the next status. Only then is
  ;; the node read with its body (node-of-owner), and written as the next
  ;; revision: the same title, body, content type and tags, the props
  ;; transition-props makes, and a change row whose op is EVENT's name. So a
  ;; refused transition reads no body (R16). Answers the command and the
  ;; node, a refusal raised; any other command is an assertion violation.
  (define (task-work id pre event now)
    (lambda (tx account key)
      (let* ((owner (account-id account))
             (head (node-head tx owner id))
             (found-kind (found (and head (car head)) pre))
             (kind (and head (cadr head)))
             (stored (and (eq? found-kind 'match) (string=? kind "task") (props-of tx owner id)))
             (status (and stored (task-status stored))))
        (let-values (((command next) (task-command found-kind (head-state head) kind status event)))
          (case command
            ((close keep open)
             (let ((n (node-of-owner tx owner id)))
               (cons command
                     (write-node! tx id owner pre (node-title n) (node-body n) (node-content-type n)
                                  (transition-props stored next command now) 'keep (symbol->string event)
                                  now))))
            ((refuse-404 refuse-412 refuse-wrong-state refuse-not-a-task refuse-wrong-status)
             (refuse command owner))
            (else (assertion-violation 'node-routes "a transition has no action for this command"
                                       command)))))))

  ;; lifecycle-work : Bytevector Natural Symbol Natural -> Work
  ;; A state change's or a purge's work: the node's head and what was
  ;; found, node-command with the stored state, EVENT, one of
  ;; lifecycle-events, and for a purge whether the node has children (any
  ;; row under it: purged rows have no parent), and the command performed.
  ;; set-state stores the state node-command names, with EVENT's op, and
  ;; answers the node as it now is, with no body; purge empties the node and
  ;; answers #f. Neither writes or reads a snapshot's body.
  (define (lifecycle-work id pre event now)
    (lambda (tx account key)
      (let* ((owner (account-id account))
             (head (node-head tx owner id))
             (children? (and (eq? event 'purge) (has-children? tx owner id))))
        (let-values (((command next)
                      (node-command (found (and head (car head)) pre) (head-state head) event 'ok
                                    children?)))
          (case command
            ((set-state)
             (cons command (set-node-state! tx id owner pre (node-state->string next)
                                            (event-op event) now)))
            ((purge) (purge-node! tx id owner pre now) (cons command #f))
            ((refuse-404 refuse-412 refuse-wrong-state refuse-has-children) (refuse command owner))
            (else (assertion-violation 'node-routes "a state change has no action for this command"
                                       command)))))))

  ;; move-work : Bytevector Natural (U Bytevector #f) Natural -> Work
  ;; A move's work: the node's head and what was found; when there is a
  ;; node, the verdict on PARENT (#f: the top level), the node kept out of
  ;; its ancestors and its kind going in; when there is none, ok, as
  ;; node-command looks at no verdict for none; node-command with the
  ;; stored state and move; and the command performed. move sets the
  ;; parent, with no snapshot, and answers the node as it now is, with no
  ;; body.
  (define (move-work id pre parent now)
    (lambda (tx account key)
      (let* ((owner (account-id account))
             (head (node-head tx owner id))
             (verdict (if head (verdict-of tx owner parent id (cadr head)) 'ok)))
        (let-values (((command next)
                      (node-command (found (and head (car head)) pre) (head-state head) 'move verdict
                                    #f)))
          (case command
            ((move) (cons command (move-node! tx id owner pre parent now)))
            ((refuse-404 refuse-412 refuse-wrong-state refuse-invalid-parent refuse-would-loop)
             (refuse command owner))
            (else (assertion-violation 'node-routes "a move has no action for this command"
                                       command)))))))

  ;; move-children-work : Bytevector Natural (U Bytevector #f) Natural -> Work
  ;; A bulk move's work: the node's head and what was found; when there is
  ;; a node, the verdict on PARENT with the node kept out of its ancestors
  ;; and no kind going in; node-command with the stored state and
  ;; move-children; and the command performed. move-children takes up to
  ;; move-children-cap of the node's children that may go under PARENT
  ;; (active or archived, of a kind it holds: child-kind-filter of its
  ;; kind), in id order, and moves each in that order at its own revision;
  ;; then counts the children left under the node. The node's own row is
  ;; not written. Answers the pair (moved . left).
  (define (move-children-work id pre parent now)
    (lambda (tx account key)
      (let* ((owner (account-id account))
             (head (node-head tx owner id)))
        (let*-values (((verdict parent-kind)
                       (if head (judge-parent tx owner parent id #f) (values 'ok #f)))
                      ((command next)
                       (node-command (found (and head (car head)) pre) (head-state head) 'move-children
                                     verdict #f)))
          (case command
            ((move-children)
             (let ((heads (children-heads tx owner id (child-kind-filter parent-kind)
                                          move-children-cap)))
               (for-each (lambda (h) (move-node! tx (car h) owner (cdr h) parent now)) heads)
               (cons command (cons (length heads) (count-children tx owner id)))))
            ((refuse-404 refuse-412 refuse-wrong-state refuse-invalid-parent refuse-would-loop)
             (refuse command owner))
            (else (assertion-violation 'node-routes "a bulk move has no action for this command"
                                       command)))))))

  ;; link-work : Bytevector String Bytevector Symbol Natural -> Work
  ;; A link's work, EVENT link for the PUT or unlink for the DELETE, of the
  ;; link from SOURCE to TARGET of TYPE: the source's head (owner's alone:
  ;; missing, another account's and purged all read as none); for link the
  ;; target's head the same way, for unlink none (#f, not read); whether
  ;; the link is there, link-of's created or #f; link-command of the two
  ;; stored states, EVENT and that, as a boolean; and the command performed.
  ;; link writes the row and its change row at the source's revision as its
  ;; head read it, at NOW, and answers NOW; keep writes nothing and answers
  ;; the stored created; unlink deletes the row, with its change row, and
  ;; answers #f. A refusal is raised. A command a link has no action for is
  ;; an assertion violation.
  (define (link-work source type target event now)
    (lambda (tx account key)
      (let* ((owner (account-id account))
             (head (node-head tx owner source))
             (target-head (and (eq? event 'link) (node-head tx owner target)))
             (created (link-of tx owner source type target))
             (command (link-command (head-state head) (head-state target-head) event
                                    (and created #t))))
        (case command
          ((link) (insert-link! tx owner source type target (car head) now) (cons command now))
          ((keep) (cons command created))
          ((unlink) (delete-link! tx owner source type target (car head) now) (cons command #f))
          ((refuse-404 refuse-wrong-state) (refuse command owner))
          (else (assertion-violation 'node-routes "a link has no action for this command"
                                     command))))))

  ;;; The work of a read, in its job

  ;; missing : Bytevector -> !     the 404, raised as a &refusal for OWNER
  (define (missing owner) (raise (make-refusal 'not_found owner)))

  ;; node-work : Bytevector -> Work
  (define (node-work id)
    (lambda (tx account key)
      (let ((owner (account-id account)))
        (or (node-of-owner tx owner id) (missing owner)))))

  ;; nodes-work : Symbol (U 'any #f Bytevector) (Listof String) (U Bytevector #f) Natural -> Work
  ;; STATE's page: of every node ('any), the top level (#f), or the
  ;; children of the node PARENT names; with TAGS (filter-tags' stored
  ;; forms, '() for none), only those that carry every one. That node
  ;; first: one that is no node of the account, or is purged, is the 404,
  ;; not an empty page.
  (define (nodes-work state parent tags after limit)
    (lambda (tx account key)
      (let ((owner (account-id account)))
        (parent-found! tx owner parent)
        (nodes-page tx owner (node-state->string state) parent tags after (+ limit 1)))))

  ;; parent-found! : Tx Bytevector (U 'any #f Bytevector) -> Void
  ;; A list's or a search's PARENT, read before its page: an id that is no
  ;; node of OWNER, or is purged, is the 404, not an empty page; 'any and
  ;; the top level (#f) read nothing.
  (define (parent-found! tx owner parent)
    (when (and (bytevector? parent) (not (node-head tx owner parent)))
      (missing owner)))

  ;; hex-digits : String
  (define hex-digits "0123456789abcdef")

  ;; owner-hex : Bytevector -> String
  ;; OWNER's bytes in lower-case hex, two digits each: the owner as the
  ;; index's view writes it, lower(hex(owner)).
  (define (owner-hex owner)
    (apply string-append
           (map (lambda (b) (string (string-ref hex-digits (div b 16)) (string-ref hex-digits (mod b 16))))
                (bytevector->u8-list owner))))

  ;; search-work : (Listof Term) Symbol (U String #f) (U 'any #f Bytevector) (Listof String)
  ;;               (U Bytevector #f) Natural -> Work
  ;; A search for TERMS, parse-query's answer judged before the job, in
  ;; STATE, of KIND (#f: any), under PARENT and with TAGS as the list's,
  ;; after AFTER, LIMIT + 1 rows. The parent first, as the list's; then
  ;; search-page with match-text of the key's own account's hex, which the
  ;; store names again on nodes: the match is the key's owner's, never one
  ;; the request names (S2). Each row is a node without its body and its
  ;; excerpt.
  (define (search-work terms state kind parent tags after limit)
    (lambda (tx account key)
      (let ((owner (account-id account)))
        (parent-found! tx owner parent)
        (search-page tx owner (match-text (owner-hex owner) terms) (node-state->string state) kind
                     parent tags after (+ limit 1)))))

  ;; tags-work : (U String #f) Natural -> Work
  ;; The account's tags after AFTER, a stored form (#f: from the first),
  ;; LIMIT + 1 of them, each with its count stopped at 1,000.
  (define (tags-work after limit)
    (lambda (tx account key)
      (tags-page tx (account-id account) after (+ limit 1))))

  ;; rename-work : (Pair String String) Natural -> Work
  ;; One step of renaming FROM to TO, the pair's stored forms judged before
  ;; the job, on at most tag-step-cap of the account's nodes, and past the
  ;; first only while their newest bodies come to tag-step-bytes, at NOW:
  ;; (renamed . left). The store's step takes a node in each state of
  ;; retag-states and raises only with counts.
  (define (rename-work names now)
    (let ((from (car names)) (to (cdr names)))
      (lambda (tx account key)
        (rename-tag! tx (account-id account) from to tag-step-cap tag-step-bytes now))))

  ;; remove-work : String Natural -> Work
  ;; One step of taking TAG, a stored form, off at most tag-step-cap of the
  ;; account's nodes, bounded by tag-step-bytes as a rename is, at NOW:
  ;; (removed . left).
  (define (remove-work tag now)
    (lambda (tx account key)
      (remove-tag! tx (account-id account) tag tag-step-cap tag-step-bytes now)))

  ;; revisions-work : Bytevector (U Natural #f) Natural -> Work
  ;; The node first: a missing one is the 404, not an empty page. Answers
  ;; the node's kind, which its snapshots' props are shown by, and the page.
  (define (revisions-work id before limit)
    (lambda (tx account key)
      (let* ((owner (account-id account))
             (head (node-head tx owner id)))
        (if head
            (cons (cadr head) (snapshots-page tx owner id before (+ limit 1)))
            (missing owner)))))

  ;; links-work : Bytevector (U 'out 'in) (U String #f) (U (Pair String Bytevector) #f) Natural
  ;;              -> Work
  ;; The node first: one that is no node of the account, or is purged, is
  ;; the 404, not an empty page. Then its links in DIRECTION, of TYPE (#f
  ;; for all), after AFTER, LIMIT + 1 of them.
  (define (links-work id direction type after limit)
    (lambda (tx account key)
      (let ((owner (account-id account)))
        (if (node-head tx owner id)
            (links-page tx owner id direction type after (+ limit 1))
            (missing owner)))))

  ;; snapshot-work : Bytevector Natural -> Work
  ;; The node's head first, as revisions-work reads it, for its kind; then
  ;; snapshot N. Answers the kind and the snapshot; no node, or no such
  ;; snapshot, is the 404.
  (define (snapshot-work id n)
    (lambda (tx account key)
      (let* ((owner (account-id account))
             (head (node-head tx owner id))
             (s (and head (snapshot-of tx owner id n))))
        (if s (cons (cadr head) s) (missing owner)))))

  ;; request-work : Bytevector -> Work
  ;; GET /v1/requests/:id's: the account's change row that holds RID, as
  ;; the feed has it; none, never used or another account's, is the 404
  ;; unknown_request, raised as a &refusal (K3).
  (define (request-work rid)
    (lambda (tx account key)
      (let ((owner (account-id account)))
        (or (change-of-request tx owner rid) (raise (make-refusal 'unknown_request owner))))))

  ;; latest-work : MarkedWork
  ;; MARK, the file's restore mark as marked read it, and the account's
  ;; newest change row, or #f, in the one job.
  (define (latest-work tx account key mark)
    (cons mark (changes-newest tx (account-id account))))

  ;; changes-work : (U (List Natural Natural Natural Natural) 'old 'none) Natural -> MarkedWork
  ;; A page of the feed after CURSOR, LIMIT rows at most, in one read job.
  ;; CURSOR is parse-cursor's (resume newest digest mark); 'old, a cursor
  ;; of slice 8, is the 410, raised for the account here in the job, so a
  ;; bad key is a 401 first; 'none, no after, reads from the start and is
  ;; judged by nothing: it never expires. Else the job takes the file's
  ;; mark as marked read it, and reads the account's newest row; with a
  ;; cursor, the row at its newest seq when that is above 0 (none read at
  ;; 0), and its digest, and cursor-verdict of those and the mark: expired
  ;; is the 410. Answers the mark, the newest row and the rows after the
  ;; resume seq.
  (define (changes-work cursor limit)
    (lambda (tx account key mark)
      (let ((owner (account-id account)))
        (when (eq? cursor 'old)
          (raise (make-refusal 'cursor_expired owner)))
        (let ((newest (changes-newest tx owner)))
          (if (eq? cursor 'none)
              (list mark newest (changes-page tx owner 0 limit))
              (let ((at (and (> (cadr cursor) 0) (change-at tx owner (cadr cursor)))))
                (case (cursor-verdict cursor (newest-seq newest) (and at (change-digest at)) mark)
                  ((page) (list mark newest (changes-page tx owner (car cursor) limit)))
                  (else (raise (make-refusal 'cursor_expired owner))))))))))

  ;;; The list's filters

  ;; Filters : what a list of nodes and a search share, judged on the
  ;; loop's thread (node-filters): the page's limit, after (a node's id,
  ;; or #f), the state's symbol, the parent (parse-parent-param's) and the
  ;; tags (filter-tags' stored forms). Plain data.
  (define-record-type filters (fields limit after state parent tags))

  ;;; The PUT's upload

  ;; Upload : what a PUT's Reader hands on, read on the loop's thread: the
  ;; node's id, the precondition, the parsed content, the props' Drafts
  ;; request-props made of the request, the tags request-tags made of it,
  ;; their stored forms or 'absent, the request ID's 16 bytes, or #f, and
  ;; the mark sent, or #f (plain data, already judged).
  (define-record-type upload (fields id pre content drafts tags request mark))

  ;; put-plan : Upload Natural -> Plan
  ;; The PUT's plan, of what its Reader read and NOW, the time read once
  ;; the body had come: its work closed over the id, the precondition, the
  ;; kind, title, body and content type, the Drafts, the tags (a list, or
  ;; 'keep for 'absent: none sent on a replace), the parent and NOW alone,
  ;; judged for the request ID, if any, and the mark sent. The content's
  ;; props and tags as read never reach the job.
  (define (put-plan u now)
    (let ((c (upload-content u))
          (tags (upload-tags u)))
      (judged (upload-request u) (list (upload-id u) 'put (upload-pre u) #f #f) (upload-mark u)
              (put-work (upload-id u) (upload-pre u) (content-kind c) (content-title c)
                        (content-body c) (content-content-type c) (upload-drafts u)
                        (if (eq? tags 'absent) 'keep tags) (content-parent c) now)
              written)))

  ;;; A move's body

  ;; Shift : what a move's or a bulk move's Reader hands on, read on the
  ;; loop's thread: the node's id, the precondition, the new parent (#f
  ;; for the top level), the request ID's 16 bytes, or #f (a bulk move's
  ;; always #f: it refuses the header), and the mark sent, or #f.
  (define-record-type shift (fields id pre parent request mark))

  ;; shift-plan : (Bytevector Natural (U Bytevector #f) Natural -> Work) (U 'move #f)
  ;;              -> (Shift Natural -> Plan)
  ;; A move's plan, of what its Reader read and NOW, the time read once the
  ;; body had come: WORK-OF's work, closed over the id, the precondition,
  ;; the parent and NOW alone; judged for the mark sent and, for a move
  ;; (OPERATION move), the request ID, if any; a bulk move's (#f) for the
  ;; mark alone.
  (define (shift-plan work-of operation)
    (lambda (m now)
      (judged (shift-request m) (and operation (list (shift-id m) operation (shift-pre m) #f #f))
              (shift-mark m) (work-of (shift-id m) (shift-pre m) (shift-parent m) now) written)))

  ;;; The routes

  ;; node-routes : Runner Runner (-> Natural) Clock -> (Listof Route)
  ;; The routes the header lists, for make-router. READ and WRITE
  ;; run a job each; WALL-CLOCK is whole milliseconds since 1970, UTC;
  ;; CLOCK reads milliseconds for db_ms. Both clocks are read on the loop's
  ;; thread only.
  (define (node-routes read write wall-clock clock)

    ;; path-id : Req -> (U Bytevector 'invalid)
    (define (path-id req) (parse-node-id (req-path-param req "id")))

    ;; path-revision : Req -> (U Natural 'invalid)
    (define (path-revision req) (parse-revision (req-path-param req "n")))

    ;; json-body : Middleware     the PUT's body, under request-cap
    (define json-body (wrap-json-body request-cap))

    ;; move-json-body : Middleware     a move's body, under move-body-cap
    (define move-json-body (wrap-json-body move-body-cap))

    ;; preconditions : Req -> (U Precondition 'missing 'invalid)
    (define (preconditions req)
      (precondition (req-header-values req "if-match") (req-header-values req "if-none-match")))

    ;; query-after : Req (String -> (U A 'invalid)) -> (U A #f 'invalid)
    (define (query-after req parse)
      (let ((a (query-one req "after")))
        (if a (parse a) #f)))

    ;; node-filters : Req -> (U Filters 'invalid)
    ;; The list's ?limit=, ?after=, ?state=, ?parent= and ?tag=, which a
    ;; search takes too. limit and after as every list's (after a node's
    ;; id); state one of active, archived and trashed, active when not
    ;; given; parent a node's id, or null for the top level, every node
    ;; when not given; tag, repeated, names tags a node must carry, every
    ;; one: at most tag-filter-cap as sent, each folded as a stored tag is
    ;; (filter-tags), once the others have passed. 'invalid for any one
    ;; refused, or (but tag) given twice.
    (define (node-filters req)
      (let ((limit (parse-limit (query-one req "limit")))
            (after (query-after req parse-node-id))
            (state (parse-state-param (query-one req "state")))
            (parent (parse-parent-param (query-one req "parent"))))
        (if (or (eq? limit 'invalid) (eq? after 'invalid) (eq? state 'invalid)
                (eq? parent 'invalid))
            'invalid
            (let ((tags (filter-tags (query-all req "tag"))))
              (if (eq? tags 'invalid)
                  'invalid
                  (make-filters limit after state parent tags))))))

    ;; parse-kind : (U String #f 'invalid) -> (U String #f 'invalid)
    ;; A search's ?kind=, as query-one gives it: not given (#f) is any
    ;; kind; one of node-kinds, exactly as written there, is itself.
    ;; 'invalid for anything else: another case, "", a kind given twice.
    (define (parse-kind x)
      (cond ((not x) #f)
            ((and (string? x) (member x node-kinds)) x)
            (else 'invalid)))

    ;; put-content : Req Bytevector Precondition (U Bytevector #f) (U Natural #f) -> (U Res Upload)
    ;; The body wrap-json-body read, judged here on the loop's thread (the
    ;; plans' reviews), in this order: no JSON (an empty body) or what
    ;; parse-content refuses is 400; then what request-props refuses of the
    ;; props, for the kind named or for every kind, 400; then what
    ;; request-tags refuses of the tags, 400; then a body over body-cap,
    ;; 413 payload_too_large; then props over props-cap for every kind
    ;; that takes them, 413 props_too_large. request-props and request-tags
    ;; are asked even of a body over its cap: their 400 comes first. Else
    ;; the upload: the id, the precondition, the content, the Drafts, the
    ;; tags, RID and SENT, the request ID and the mark judged before the
    ;; body.
    (define (put-content r id pre rid sent)
      (if (req-json? r)
          (let* ((json (req-json r))
                 (create? (eq? pre 'create))
                 (c (parse-content json create?)))
            (if (eq? c 'invalid)
                (bad-request)
                (let ((d (request-props json create?)))
                  (if (eq? d 'invalid)
                      (bad-request)
                      (let ((t (request-tags json create?)))
                        (cond ((eq? t 'invalid) (bad-request))
                              ((eq? c 'too-large) (problem-res 'payload_too_large))
                              ((eq? d 'too-large) (problem-res 'props_too_large))
                              (else (make-upload id pre c d t rid sent))))))))
          (bad-request)))

    ;; move-content : Req Bytevector Precondition (U Bytevector #f) (U Natural #f) -> (U Res Shift)
    ;; The body wrap-json-body read: no JSON (an empty body) or what
    ;; parse-move-body refuses is 400. Else the shift: the id, the
    ;; precondition, the new parent, RID and SENT.
    (define (move-content r id pre rid sent)
      (let ((p (if (req-json? r) (parse-move-body (req-json r)) 'invalid)))
        (if (eq? p 'invalid) (bad-request) (make-shift id pre p rid sent))))

    ;; read-body : Middleware (Req -> (U Res A)) Req -> (U Res A)
    ;; The body under BODY's cap, as login's handler reads it, handed to
    ;; CONTENT: wrap-json-body's plain 400 for JSON that does not parse,
    ;; answered before its handler ran, is invalid_json here. The body's
    ;; failure, the server's &body-failed (past the cap, 413), is answered
    ;; here in the format with its own status, as wrap-catch and
    ;; wrap-errors would answer it, so it is the route's own answer and
    ;; carries the echo (slice 10, K7); the server closes the connection
    ;; after it either way. Anything else raised goes on as it was raised,
    ;; by raise-continuable, before anything unwinds (circuit's pattern).
    (define (read-body body content req)
      (call/cc
       (lambda (k)
         (with-exception-handler
          (lambda (e)
            (if (body-failed? e)
                (k (status-problem-res (body-failed-status e)))
                (raise-continuable e)))
          (lambda ()
            (let* ((ran? #f)
                   (step ((body (lambda (r) (set! ran? #t) (content r))) req)))
              (if ran? step (problem-res 'invalid_json))))))))

    ;; with-request-id : Req ((U Bytevector #f) -> (U Res A)) -> (U Res A)
    ;; The header of a route that takes it, judged on the loop's thread
    ;; after the path and the preconditions, before the key's job and any
    ;; body (the review's P8): a bad shape, or the field twice, is the 400;
    ;; else THEN of the ID's 16 bytes, or #f for none.
    (define (with-request-id req then)
      (let ((rid (request-header req)))
        (if (eq? rid 'invalid) (bad-request) (then rid))))

    ;; refusing-request-id : Req ((U Bytevector #f) -> (U Res A)) -> (U Res A)
    ;; The header of a route that refuses it (J2: one call makes many change
    ;; rows): any Techo-Request-Id field, of any shape, a good one too, is
    ;; the 400; else THEN of #f.
    (define (refusing-request-id req then)
      (if (pair? (req-header-values req "techo-request-id")) (bad-request) (then #f)))

    ;; with-sent-mark : Req ((U Natural #f) -> (U Res A)) -> (U Res A)
    ;; A write's Techo-Mark (slice 11), judged on the loop's thread after
    ;; the request ID, before the key's job and any body: a bad shape, or
    ;; the field twice, is the 400; else THEN of the mark, or #f for none.
    (define (with-sent-mark req then)
      (let ((sent (mark-header req)))
        (if (eq? sent 'invalid) (bad-request) (then sent))))

    ;; with-body : Req (Precondition -> Boolean) Boolean
    ;;             (Req Bytevector Precondition (U Bytevector #f) (U Natural #f) -> (U Res A))
    ;;             -> (-> (U Res Reader))
    ;; The prepare of a write with a body: the path's id (400), then the
    ;; preconditions (428 for none; 400 for a bad shape, or one ALLOWED?
    ;; refuses), then the request ID (400: with-request-id when TAKES?,
    ;; refusing-request-id when not), then the mark sent (400,
    ;; with-sent-mark); then its Reader, called once the key has passed:
    ;; the media type (415), then READER-OF's read of the body, handed the
    ;; ID and the mark.
    (define (with-body req allowed? takes? reader-of)
      (lambda ()
        (let ((id (path-id req)))
          (if (eq? id 'invalid)
              (bad-request)
              (let ((pre (preconditions req)))
                (cond ((eq? pre 'missing) (problem-res 'precondition_required))
                      ((or (eq? pre 'invalid) (not (allowed? pre))) (bad-request))
                      (else ((if takes? with-request-id refusing-request-id)
                             req
                             (lambda (rid)
                               (with-sent-mark
                                req
                                (lambda (sent)
                                  (lambda ()
                                    (if (json-type? req)
                                        (reader-of req id pre rid sent)
                                        (problem-res 'unsupported_media_type))))))))))))))

    ;; PUT /v1/nodes/:id
    ;; prepare checks the id and the preconditions, a create's or a
    ;; replace's; its Reader, called once the key has passed, the media
    ;; type and the body.
    (define (put-node req)
      (db-write-with-body-as read write clock wall-clock req
                             (with-body req
                                        (lambda (pre) #t)
                                        #t
                                        (lambda (r id pre rid sent)
                                          (read-body json-body (lambda (r) (put-content r id pre rid sent)) r)))
                             put-plan))

    ;; mover : (Bytevector Natural (U Bytevector #f) Natural -> Work) (U 'move #f) -> Handler
    ;; POST /v1/nodes/:id/move, of move-work and OPERATION move, which
    ;; takes the header, and /move-children, of move-children-work and #f,
    ;; which refuses it: the PUT's checks and order, with If-Match alone
    ;; (If-None-Match is the 400, as a state change's), and the body under
    ;; move-body-cap, read by parse-move-body.
    (define (mover work-of operation)
      (lambda (req)
        (db-write-with-body-as read write clock wall-clock req
                               (with-body req
                                          (lambda (pre) (not (eq? pre 'create)))
                                          (and operation #t)
                                          (lambda (r id pre rid sent)
                                            (read-body move-json-body
                                                       (lambda (r) (move-content r id pre rid sent)) r)))
                               (shift-plan work-of operation))))

    ;; revision-plan : Req (Natural (U Bytevector #f) (U Natural #f) -> Plan) -> (U Res Plan)
    ;; A write with no body: REQ's If-Match, one revision, then its request
    ;; ID, then its mark, handed to PLAN-OF. No If-Match is the 428;
    ;; If-None-Match (a create's), or any other shape, is the 400; then a
    ;; bad ID the 400 (with-request-id); then a bad mark (with-sent-mark).
    (define (revision-plan req plan-of)
      (let ((pre (preconditions req)))
        (cond ((eq? pre 'missing) (problem-res 'precondition_required))
              ((or (eq? pre 'invalid) (eq? pre 'create)) (bad-request))
              (else (with-request-id
                     req
                     (lambda (rid) (with-sent-mark req (lambda (sent) (plan-of pre rid sent)))))))))

    ;; POST /v1/nodes/:id/revisions/:n/restore
    ;; No body is read, and no Content-Type looked at.
    (define (restore-node req)
      (let ((now (wall-clock)))
        (db-write-as write clock now req
                     (lambda ()
                       (let ((id (path-id req))
                             (n (path-revision req)))
                         (if (or (eq? id 'invalid) (eq? n 'invalid))
                             (bad-request)
                             (revision-plan req
                                            (lambda (pre rid sent)
                                              (judged rid (list id 'restore pre #f #f) sent
                                                      (restore-work id pre n now) written)))))))))

    ;; bodiless : (Bytevector Natural Natural -> Work) Symbol -> Handler
    ;; A write to the node :id with no body, one db-write-as call: the time
    ;; read first; the id (400), then the precondition, as a restore's (428
    ;; for none; If-None-Match or a bad shape 400), then the request ID
    ;; (400), then the mark (400); then WORK-OF's work of the id, the
    ;; revision and the time, judged for the ID as OPERATION's and the
    ;; mark. No body is read, and no Content-Type looked at.
    (define (bodiless work-of operation)
      (lambda (req)
        (let ((now (wall-clock)))
          (db-write-as write clock now req
                       (lambda ()
                         (let ((id (path-id req)))
                           (if (eq? id 'invalid)
                               (bad-request)
                               (revision-plan req
                                              (lambda (pre rid sent)
                                                (judged rid (list id operation pre #f #f) sent
                                                        (work-of id pre now) written))))))))))

    ;; lifecycle : Symbol -> Handler
    ;; EVENT's route: POST /v1/nodes/:id/archive, /unarchive, /trash and
    ;; /untrash, and DELETE /v1/nodes/:id for purge.
    (define (lifecycle event)
      (bodiless (lambda (id pre now) (lifecycle-work id pre event now)) event))

    ;; transition : Symbol -> Handler
    ;; EVENT's route: POST /v1/nodes/:id/done, /wontdo and /reopen, a Task's
    ;; status (P7), as a state change is asked: 200, the node without its
    ;; body, and its ETag.
    (define (transition event)
      (bodiless (lambda (id pre now) (task-work id pre event now)) event))

    ;; GET /v1/nodes/:id
    (define (get-node req)
      (db-read-as read clock req
                  (lambda ()
                    (let ((id (path-id req)))
                      (if (eq? id 'invalid)
                          (bad-request)
                          (marked (unmarked (node-work id)) (lambda (n) (node-answer 200 n))))))))

    ;; GET /v1/nodes?limit=&after=&state=&parent=&tag=
    ;; The query as node-filters judges it, on the loop's thread; refused,
    ;; it is the 400, with no job.
    (define (list-nodes req)
      (db-read-as read clock req
                  (lambda ()
                    (let ((f (node-filters req)))
                      (if (eq? f 'invalid)
                          (bad-request)
                          (let ((limit (filters-limit f)))
                            (marked (unmarked (nodes-work (filters-state f) (filters-parent f) (filters-tags f)
                                                          (filters-after f) limit))
                                    (page-answer limit
                                                 (lambda (n) (node->json n #f))
                                                 (lambda (n) (node-id->string (node-id n)))))))))))

    ;; GET /v1/search?q=&kind=&limit=&after=&state=&parent=&tag=
    ;; q is required, once: parse-query's terms (R8: 1 to 256 characters,
    ;; no U+0000, 1 to 10 terms and 16 words, at most one prefix, of 2
    ;; letters or digits); kind one kind (parse-kind); the rest the
    ;; list's, as node-filters judges them. All on the loop's thread, q and
    ;; kind first; any one refused is the 400, with no job (S9). The answer
    ;; is the list's page, newest made first, each item with its excerpt;
    ;; next is the last item's id, as the list's.
    (define (search-nodes req)
      (db-read-as read clock req
                  (lambda ()
                    (let ((terms (parse-query (query-one req "q")))
                          (kind (parse-kind (query-one req "kind"))))
                      (if (or (eq? terms 'invalid) (eq? kind 'invalid))
                          (bad-request)
                          (let ((f (node-filters req)))
                            (if (eq? f 'invalid)
                                (bad-request)
                                (let ((limit (filters-limit f)))
                                  (marked (unmarked (search-work terms (filters-state f) kind (filters-parent f)
                                                                 (filters-tags f) (filters-after f) limit))
                                          (page-answer limit search-item->json
                                                       search-item-next))))))))))

    ;; GET /v1/nodes/:id/revisions?limit=&after=
    (define (list-revisions req)
      (db-read-as read clock req
                  (lambda ()
                    (let ((id (path-id req))
                          (limit (parse-limit (query-one req "limit")))
                          (after (query-after req parse-revision)))
                      (if (or (eq? id 'invalid) (eq? limit 'invalid) (eq? after 'invalid))
                          (bad-request)
                          (marked (unmarked (revisions-work id after limit))
                                  (lambda (page)
                                       ((page-answer limit
                                                     (lambda (s) (snapshot->json (car page) s #f))
                                                     snapshot-revision)
                                        (cdr page)))))))))

    ;; GET /v1/nodes/:id/revisions/:n
    (define (get-revision req)
      (db-read-as read clock req
                  (lambda ()
                    (let ((id (path-id req))
                          (n (path-revision req)))
                      (if (or (eq? id 'invalid) (eq? n 'invalid))
                          (bad-request)
                          (marked (unmarked (snapshot-work id n))
                                  (lambda (found)
                                       (make-json-res 200 (snapshot->json (car found) (cdr found) #t)))))))))

    ;; preconditioned? : Req -> Boolean
    ;; Whether REQ carries an If-Match or an If-None-Match field, of any
    ;; shape, even empty.
    (define (preconditioned? req)
      (or (pair? (req-header-values req "if-match"))
          (pair? (req-header-values req "if-none-match"))))

    ;; link-change : Symbol -> Handler
    ;; PUT /v1/nodes/:id/links/:type/:target, EVENT link, and its DELETE,
    ;; unlink. Before the job: the path's id, type and target, then a
    ;; source that is its own target (the same sixteen bytes), then any
    ;; precondition, then the request ID, then the mark, each the 400. The
    ;; work is judged for the ID, with the link's type and target, and the
    ;; mark.
    ;; No body is read, and no Content-Type looked at; the time is read
    ;; first.
    (define (link-change event)
      (lambda (req)
        (let ((now (wall-clock)))
          (db-write-as write clock now req
                       (lambda ()
                         (let ((source (path-id req))
                               (type (parse-link-type (req-path-param req "type")))
                               (target (parse-node-id (req-path-param req "target"))))
                           (cond ((or (eq? source 'invalid) (eq? type 'invalid) (eq? target 'invalid))
                                  (bad-request))
                                 ((bytevector=? source target) (bad-request))
                                 ((preconditioned? req) (bad-request))
                                 (else (with-request-id
                                        req
                                        (lambda (rid)
                                          (with-sent-mark
                                           req
                                           (lambda (sent)
                                             (judged rid (list source event #f type target) sent
                                                     (link-work source type target event now)
                                                     (linked source type target))))))))))))))

    ;; GET /v1/nodes/:id/links?direction=&type=&limit=&after=
    ;; direction is out (the node is each link's source) unless it is in;
    ;; type is one of link-types, every type when not given; after is a
    ;; page's next, and with a type, of that type, or the 400.
    (define (list-links req)
      (db-read-as read clock req
                  (lambda ()
                    (let ((id (path-id req))
                          (direction (parse-direction (query-one req "direction")))
                          (type (parse-type-param (query-one req "type")))
                          (limit (parse-limit (query-one req "limit")))
                          (after (query-after req parse-link-cursor)))
                      (cond ((or (eq? id 'invalid) (eq? direction 'invalid) (eq? type 'invalid)
                                 (eq? limit 'invalid) (eq? after 'invalid))
                             (bad-request))
                            ((and type after (not (string=? type (car after)))) (bad-request))
                            (else (marked (unmarked (links-work id direction type after limit))
                                          (page-answer limit link-item->json link-item-next))))))))

    ;; GET /v1/tags?limit=&after=
    ;; after is a page's next, a tag, folded as a stored one is
    ;; (normalise-tag): one refused, or given twice, is the 400, as a bad
    ;; limit is, with no job.
    (define (list-tags req)
      (db-read-as read clock req
                  (lambda ()
                    (let ((limit (parse-limit (query-one req "limit")))
                          (after (query-after req normalise-tag)))
                      (if (or (eq? limit 'invalid) (eq? after 'invalid))
                          (bad-request)
                          (marked (unmarked (tags-work after limit))
                                  (page-answer limit tag-item->json car)))))))

    ;; GET /v1/changes/latest
    (define (latest-changes req)
      (db-read-as read clock req (lambda () (marked latest-work latest-answer))))

    ;; GET /v1/changes?after=&limit=
    ;; after is a cursor (parse-cursor's: 64 hex digits, lower case), or
    ;; none; limit the list's. Either refused, or given twice, is the 400,
    ;; with no job. A cursor of slice 8 is no refusal here: its 410 is the
    ;; job's, after the key. The job's work closes over the parsed cursor
    ;; ('none when not given) and the limit; the answer over the after as
    ;; sent (#f when not given).
    (define (list-changes req)
      (db-read-as read clock req
                  (lambda ()
                    (let* ((limit (parse-limit (query-one req "limit")))
                           (text (query-one req "after"))
                           (cursor (if text (parse-cursor text) 'none)))
                      (if (or (eq? limit 'invalid) (not cursor))
                          (bad-request)
                          (marked (changes-work cursor limit) (feed-answer text)))))))

    ;; GET /v1/requests/:id
    ;; The lookup as a read (J7, K3, K12): the path's ID, exactly 36
    ;; characters of parse-request-id's shape, else the 400 with no job;
    ;; then one read job, the key checked: the feed's item for the change
    ;; row of the key's account that holds it, 200; none, an ID never used
    ;; or another account's, the 404 unknown_request. Every answer it makes
    ;; carries Cache-Control: no-store; none carries Techo-Replayed or the
    ;; echo: its own answer is the promise.
    (define (get-request req)
      (res-set-header
       (db-read-as read clock req
                   (lambda ()
                     (let* ((text (req-path-param req "id"))
                            (rid (and (= (string-length text) 36) (parse-request-id (list text)))))
                       (if (bytevector? rid)
                           (marked (unmarked (request-work rid)) (lambda (r) (make-json-res 200 (feed-item->json r))))
                           (bad-request)))))
       "cache-control" "no-store"))

    ;; command-content : (Any -> (U A 'invalid)) (U Natural #f) -> (Req -> (U Res (Pair (U Natural #f) A)))
    ;; A tag's command's body, as wrap-json-body read it: no JSON (an empty
    ;; body) or what PARSE refuses is 400. Else SENT, the mark judged before
    ;; the body, and PARSE's answer, the stored forms.
    (define (command-content parse sent)
      (lambda (r)
        (let ((p (if (req-json? r) (parse (req-json r)) 'invalid)))
          (if (eq? p 'invalid) (bad-request) (cons sent p)))))

    ;; retagger : (Any -> (U A 'invalid)) (A Natural -> Work) String -> Handler
    ;; POST /v1/tags/rename, of parse-rename-body and rename-work, and
    ;; /v1/tags/remove, of parse-remove-body and remove-work: a bulk move's
    ;; checks and order, with no path and no precondition. Before any job,
    ;; an If-Match or an If-None-Match field, of any shape, is the 400,
    ;; never 428: a step names no one node; then a Techo-Request-Id field,
    ;; of any shape, the 400 (J2); then a bad Techo-Mark the 400. Then the
    ;; key's read job (401); then its Reader: the media type (415), the
    ;; body under move-body-cap (413; invalid_json), PARSE's judgement
    ;; (400). The write job's work is WORK-OF's, of the stored forms and
    ;; the time read once the body had come, judged for the mark; its
    ;; answer WORD's counts.
    (define (retagger parse work-of word)
      (lambda (req)
        (db-write-with-body-as read write clock wall-clock req
                               (lambda ()
                                 (if (preconditioned? req)
                                     (bad-request)
                                     (refusing-request-id
                                      req
                                      (lambda (rid)
                                        (with-sent-mark
                                         req
                                         (lambda (sent)
                                           (lambda ()
                                             (if (json-type? req)
                                                 (read-body move-json-body (command-content parse sent) req)
                                                 (problem-res 'unsupported_media_type)))))))))
                               (lambda (data now)
                                 (judged #f #f (car data) (work-of (cdr data) now) (retagged word))))))

    ;; normalise-content : Req -> (U Res (Listof (U String #f)))
    ;; The fold's body, as wrap-json-body read it: no JSON (an empty body)
    ;; or what parse-normalise-body refuses is 400. Else its answer, each
    ;; word's stored form or #f.
    (define (normalise-content r)
      (let ((p (if (req-json? r) (parse-normalise-body (req-json r)) 'invalid)))
        (if (eq? p 'invalid) (bad-request) p)))

    ;; POST /v1/tags/normalise
    ;; What would be stored for each word sent (slice 12): one
    ;; db-read-with-body-as call, so its body is read only once its key is
    ;; known good, by one read job, the key's check alone, and no other
    ;; job: nothing but the key and its account is read from the database,
    ;; and nothing written to it, last_used neither. It has no path, takes
    ;; no precondition and judges no header
    ;; but the key's and the media type: If-Match, If-None-Match,
    ;; Techo-Request-Id and Techo-Mark, of any shape, are ignored, as a
    ;; read ignores them, so prepare answers its Reader at once. Its
    ;; Reader: the media type (415), the body under move-body-cap (413;
    ;; invalid_json), parse-normalise-body's judgement (400). The answer,
    ;; stored-answer's, is made on the loop's thread from the body alone.
    ;; It is not marked, judged or echoed: no answer it makes carries
    ;; Techo-Mark or Techo-Request-Id.
    (define (normalise-tags req)
      (db-read-with-body-as read clock req
                            (lambda ()
                              (lambda ()
                                (if (json-type? req)
                                    (read-body move-json-body normalise-content req)
                                    (problem-res 'unsupported_media_type))))
                            stored-answer))

    (list (route "/v1/nodes" (GET list-nodes))
          (route "/v1/nodes/:id" (GET get-node) (PUT (echoed put-node)) (DELETE (echoed (lifecycle 'purge))))
          (route "/v1/nodes/:id/archive" (POST (echoed (lifecycle 'archive))))
          (route "/v1/nodes/:id/unarchive" (POST (echoed (lifecycle 'unarchive))))
          (route "/v1/nodes/:id/trash" (POST (echoed (lifecycle 'trash))))
          (route "/v1/nodes/:id/untrash" (POST (echoed (lifecycle 'untrash))))
          (route "/v1/nodes/:id/done" (POST (echoed (transition 'done))))
          (route "/v1/nodes/:id/wontdo" (POST (echoed (transition 'wontdo))))
          (route "/v1/nodes/:id/reopen" (POST (echoed (transition 'reopen))))
          (route "/v1/nodes/:id/move" (POST (echoed (mover move-work 'move))))
          (route "/v1/nodes/:id/move-children" (POST (mover move-children-work #f)))
          (route "/v1/nodes/:id/revisions" (GET list-revisions))
          (route "/v1/nodes/:id/revisions/:n" (GET get-revision))
          (route "/v1/nodes/:id/revisions/:n/restore" (POST (echoed restore-node)))
          (route "/v1/nodes/:id/links" (GET list-links))
          (route "/v1/nodes/:id/links/:type/:target" (PUT (echoed (link-change 'link)))
                 (DELETE (echoed (link-change 'unlink))))
          (route "/v1/tags" (GET list-tags))
          (route "/v1/tags/rename" (POST (retagger parse-rename-body rename-work "renamed")))
          (route "/v1/tags/remove" (POST (retagger parse-remove-body remove-work "removed")))
          (route "/v1/tags/normalise" (POST normalise-tags))
          (route "/v1/search" (GET search-nodes))
          (route "/v1/changes" (GET list-changes))
          (route "/v1/changes/latest" (GET latest-changes))
          (route "/v1/requests/:id" (GET get-request))))
)

#!r6rs
;;; (techo node-store): each SQL statement slice 4 needs for nodes, as a
;;; procedure of a Tx, the handle a job gets from (techo doorway). Like
;;; (techo store) it runs inside a job: it holds no connection, reads no
;;; clock and makes no id. Ids, text and times arrive as arguments. A job
;;; never begins or ends a transaction here (ADR-0013).
;;;
;;; Every statement it runs is in `node-store-statements`, by name, and each
;;; procedure takes its SQL from there, so a test reads exactly what runs.
;;; tests/test-node-store.sps reads the list, and reads this file for SQL
;;; written anywhere else.
;;;
;;; Every statement but `node-in-use?`'s, the INSERTs, `SELECT changes()`,
;;; the search index's rebuild, count and check, the restore mark's read
;;; and write, and the count of live nodes names the owner in its WHERE
;;; (ADR-0003, H19): another account's node is a node that is not there.
;;; A snapshot has no owner column; it is reached through its node's
;;; owner, by a join. No statement holds an OR: a filter is a coalesce or
;;; a CASE.
;;;
;;; A link (slice 5b) is a row of `links`: owner, source, type, target, created.
;;; It bumps no node's revision and writes no snapshot; it writes a change row
;;; on the source, `link` or `unlink`, at the source's revision as the job read
;;; it. Every statement that reads or deletes by target names the index
;;; `links_target`, and every out statement leaves it alone (traps.md).
;;;
;;; A node's props (slice 6) are read by `props-of`, from `nodes` alone, for
;;; a replace, a restore and a Task's transition: `node-head` reads none.
;;;
;;; The body lives only in `revisions` (D11): a node's body is its newest
;;; snapshot's, which is not the one at the node's revision once a change of
;;; state (no snapshot) has bumped it. `nodes` has an integer key, `num`, that no record holds and
;;; no answer shows. A list never selects `body`, nor does `snapshot-exists?`.
;;;
;;; A node's tags (slice 7a) are its rows in `node_tags`: owner, tag,
;;; node. They are its present tags, and the one truth for them; a node's
;;; row holds none. Every Node is made with its tags: `insert-node!` from
;;; its argument, every other path by `tags-of`. A snapshot holds its tags
;;; as a JSON array, written by `insert-snapshot` from the rows in the same
;;; statement, after they are written: so a snapshot and the rows agree by
;;; construction (L3). A rename or removal of a tag is a step (`rename-tag!`,
;;; `remove-tag!`): at most CAP nodes, and past the first only while their
;;; newest bodies come to at most BUDGET bytes, each bumped, a change row
;;; `tags` each, no snapshot. Every statement on `node_tags` names the
;;; owner; none is `INSERT OR IGNORE` (traps.md). This library does not
;;; import (techo tags): it stores and reads what it is handed, and a
;;; restore's tags are read from the snapshot's JSON text by SQLite's
;;; json_each.
;;;
;;; The search index (slice 7b) is `nodes_fts`, FTS5 over the view
;;; `nodes_text`, its rowid a node's `num`. No trigger keeps it: each write
;;; that changes a node's title, body, tags or words has the index forget
;;; the node's row of the view before the change and learn it after, in
;;; the same transaction (`write-node!` on every path, a create's learn, a
;;; purge's forget, a step's forget and learn over its nodes). A change of
;;; state, a move and a link change no word and touch no index. A
;;; Contact's words are `nodes.words`, which the statements that write
;;; props compute by migration 8's own expression. `search-page` reads a
;;; body only for its excerpt, the passage around its first match, which
;;; FTS5's highlight finds, and only in a body of at most 16 KiB. A row
;;; written straight into the tables, as a test's seed is, wants
;;; `rebuild-index!` before anything forgets it.
;;;
;;; The feed (slice 8) reads `changes`: the owner's newest row, the row at
;;; a seq, and a page of the rows after a seq, each with its node as it now
;;; is (the list's Node) or none once the node is purged, and the revision
;;; of the node's newest snapshot. A link's and an unlink's row names the
;;; link's type and other end (migration 9); every other row, and a link
;;; row from before it, names neither. No statement on `changes` holds
;;; both min and max: together they read every row of the owner (traps.md).
;;; The newest row and the row at a seq are read whole, type and target
;;; too: the feed's digest covers the whole row (slice 9a). A link's type
;;; is at most 254 bytes of UTF-8, which `insert-change!` holds.
;;;
;;; The restore mark (slice 9a) is the one row of `restores` (migration
;;; 10), the file's, not an account's: `restore-mark` reads it, and
;;; `set-restore-mark!` writes a new one, 1 to 2^63 - 1. Every cursor the
;;; feed answers carries it.
;;;
;;; A change row's request (slice 10, migration 11) is the ID the write
;;; that made it carried, kept by `stamp-request!`: the owner's row at a
;;; seq, only while it holds none, exactly one row. It is the one UPDATE
;;; on `changes`, and no store procedure takes an ID: a write's wrapper
;;; reads the owner's newest seq (`changes-newest`) before and after its
;;; work, and stamps the one row the work made, in the same job. The
;;; index `changes_request` makes an ID unique in its account; the lookup,
;;; `change-of-request`, searches it and answers the row as the feed's
;;; page has it. The newest row, the row at a seq and a page read the
;;; request too: the feed's digest covers it where there is one.
;;;
;;; No condition raised here carries a title, a body, props, a tag or a
;;; search's match text: a job's raise is logged whole. A refused write
;;; holds the node id and the expected revision, nothing else; a refused
;;; step, two counts.
;;;
;;; Rows.
;;;   Node = (id owner author kind title body content-type props revision
;;;           created updated state parent tags)
;;;     id, owner, author: Bytevector (16)  kind, title, content-type, props:
;;;     String (props is the JSON text as stored)  body: (U String #f), #f in
;;;     a list page  revision: Natural  created, updated: Natural (whole
;;;     milliseconds since 1970, UTC)  state: String, "active", "archived",
;;;     "trashed" or "purged" (a purged node is never answered to a client)
;;;     parent: (U Bytevector #f), the node it sits under, #f at the top
;;;     level (NULL in the table). A purged row has none.
;;;     tags: (Listof String), its rows in node_tags, sorted by code point
;;;     (SQLite's BINARY order, which is string<?'s)
;;;   Snapshot = (node revision author title body content-type props created
;;;               tags)
;;;     body: (U String #f), #f in a list page
;;;     tags: (U String #f), the JSON array as stored; #f in a list page
;;;   ChangeRow = (seq created id revision op type target request)
;;;     a row of `changes`, whole, as change-at and changes-newest answer
;;;     it: seq: Natural, the owner's number  created: Natural (whole
;;;     milliseconds)  id: Bytevector (16), the node's  revision: Natural,
;;;     the change's  op: String  type: (U String #f)  target: (U Bytevector
;;;     #f)  request: (U Bytevector #f), as in a FeedRow
;;;   FeedRow = (seq op id revision created type target request snapshot node)
;;;     a row of a page, or the lookup's: seq, op, id, revision, created as
;;;     in a ChangeRow  type: (U String #f)  target: (U Bytevector #f), a
;;;     link's type and other end on a link or unlink row; #f on every other
;;;     row, and on a link row written before migration 9  request: (U
;;;     Bytevector #f), the 16 bytes of the ID the write carried, #f where
;;;     it carried none and on every row written before migration 11
;;;     snapshot: (U Natural #f), the revision of the node's newest snapshot
;;;     now  node: (U Node #f), the node as it now is, body #f, with its
;;;     tags. Both #f once the node is purged.
(library (techo node-store)
  (export node-in-use? node-head props-of node-of-owner nodes-page snapshot-exists? snapshot-of
          snapshots-page insert-node! write-node! set-node-state! purge-node!
          move-node! ancestors has-children? count-children children-heads
          link-of insert-link! delete-link! links-page
          tags-of tag-count-capped tags-page rename-tag! remove-tag! retag-store-states
          rarest-first tag-counts tagged-query
          search-page rebuild-index! index-intact?
          changes-newest change-at changes-page change-of-request stamp-request!
          restore-mark set-restore-mark! live-node-count
          node-store-statements
          node? node-id node-owner node-author node-kind node-title node-body
          node-content-type node-props node-revision node-created node-updated
          node-state node-parent node-tags
          snapshot? snapshot-node snapshot-revision snapshot-author
          snapshot-title snapshot-body snapshot-content-type snapshot-props
          snapshot-created snapshot-tags
          change-row? change-row-seq change-row-created change-row-id
          change-row-revision change-row-op change-row-type change-row-target change-row-request
          feed-row? feed-row-seq feed-row-op feed-row-id feed-row-revision
          feed-row-created feed-row-type feed-row-target feed-row-request feed-row-snapshot
          feed-row-node)
  (import (rnrs)
          (only (chez-sqlite3) sql-null sql-null?)
          (only (techo doorway) tx-execute! tx-query tx-query-row)
          (only (techo search) excerpt-cap excerpt-lead excerpt-body-cap))

  ;;; Rows

  ;; node? : Any -> Boolean
  ;; node-id, node-owner, node-author : Node -> Bytevector
  ;; node-kind, node-title, node-content-type, node-props : Node -> String
  ;; node-body : Node -> (U String #f)
  ;; node-revision, node-created, node-updated : Node -> Natural
  ;; node-state : Node -> String
  ;; node-parent : Node -> (U Bytevector #f)
  ;; node-tags : Node -> (Listof String)
  (define-record-type (node make-node node?)
    (sealed #t)
    (fields (immutable id node-id)
            (immutable owner node-owner)
            (immutable author node-author)
            (immutable kind node-kind)
            (immutable title node-title)
            (immutable body node-body)
            (immutable content-type node-content-type)
            (immutable props node-props)
            (immutable revision node-revision)
            (immutable created node-created)
            (immutable updated node-updated)
            (immutable state node-state)
            (immutable parent node-parent)
            (immutable tags node-tags)))

  ;; snapshot? : Any -> Boolean
  ;; snapshot-node, snapshot-author : Snapshot -> Bytevector
  ;; snapshot-title, snapshot-content-type, snapshot-props : Snapshot -> String
  ;; snapshot-body : Snapshot -> (U String #f)
  ;; snapshot-revision, snapshot-created : Snapshot -> Natural
  ;; snapshot-tags : Snapshot -> (U String #f)
  (define-record-type (snapshot make-snapshot snapshot?)
    (sealed #t)
    (fields (immutable node snapshot-node)
            (immutable revision snapshot-revision)
            (immutable author snapshot-author)
            (immutable title snapshot-title)
            (immutable body snapshot-body)
            (immutable content-type snapshot-content-type)
            (immutable props snapshot-props)
            (immutable created snapshot-created)
            (immutable tags snapshot-tags)))

  ;; change-row? : Any -> Boolean
  ;; change-row-seq, change-row-created, change-row-revision : ChangeRow -> Natural
  ;; change-row-id : ChangeRow -> Bytevector
  ;; change-row-op : ChangeRow -> String
  ;; change-row-type : ChangeRow -> (U String #f)
  ;; change-row-target : ChangeRow -> (U Bytevector #f)
  ;; change-row-request : ChangeRow -> (U Bytevector #f)
  (define-record-type (change-row make-change-row change-row?)
    (sealed #t)
    (fields (immutable seq change-row-seq)
            (immutable created change-row-created)
            (immutable id change-row-id)
            (immutable revision change-row-revision)
            (immutable op change-row-op)
            (immutable type change-row-type)
            (immutable target change-row-target)
            (immutable request change-row-request)))

  ;; feed-row? : Any -> Boolean
  ;; feed-row-seq, feed-row-revision, feed-row-created : FeedRow -> Natural
  ;; feed-row-op : FeedRow -> String
  ;; feed-row-id : FeedRow -> Bytevector
  ;; feed-row-type : FeedRow -> (U String #f)
  ;; feed-row-target : FeedRow -> (U Bytevector #f)
  ;; feed-row-request : FeedRow -> (U Bytevector #f)
  ;; feed-row-snapshot : FeedRow -> (U Natural #f)
  ;; feed-row-node : FeedRow -> (U Node #f)
  (define-record-type (feed-row make-feed-row feed-row?)
    (sealed #t)
    (fields (immutable seq feed-row-seq)
            (immutable op feed-row-op)
            (immutable id feed-row-id)
            (immutable revision feed-row-revision)
            (immutable created feed-row-created)
            (immutable type feed-row-type)
            (immutable target feed-row-target)
            (immutable request feed-row-request)
            (immutable snapshot feed-row-snapshot)
            (immutable node feed-row-node)))

  ;; col : Any -> Any      NULL reads as #f
  (define (col v) (if (sql-null? v) #f v))

  ;; node-small : String
  ;; The columns of a Node's row in `nodes`, in the record's order but for
  ;; the body, which a row-reader takes from elsewhere. The parent is last.
  (define node-small
    "n.id, n.owner, n.author, n.kind, n.title, n.content_type, n.props, n.revision, n.created, n.updated, n.state, n.parent")

  ;; row->node : Tx (U (Vectorof Any) #f) Boolean -> (U Node #f)
  ;; A row of node-small, and the body at index 12 when BODY? . The tags are
  ;; the node's rows, read by tags-of with the row's owner and id.
  (define (row->node tx r body?)
    (and r
         (let ((c (lambda (i) (col (vector-ref r i)))))
           (make-node (c 0) (c 1) (c 2) (c 3) (c 4)
                      (and body? (c 12))
                      (c 5) (c 6) (c 7) (c 8) (c 9) (c 10) (c 11)
                      (tags-of tx (c 1) (c 0))))))

  ;; node-with-body : Node (U String #f) -> Node
  (define (node-with-body n body)
    (make-node (node-id n) (node-owner n) (node-author n) (node-kind n)
               (node-title n) body (node-content-type n) (node-props n)
               (node-revision n) (node-created n) (node-updated n)
               (node-state n) (node-parent n) (node-tags n)))

  ;; row->snapshot : (U (Vectorof Any) #f) Boolean -> (U Snapshot #f)
  ;; A row of: node, revision, author, title, content_type, props, created,
  ;; and when BODY? the body at index 7 and the tags at index 8.
  (define (row->snapshot r body?)
    (and r
         (let ((c (lambda (i) (col (vector-ref r i)))))
           (make-snapshot (c 0) (c 1) (c 2) (c 3)
                          (and body? (c 7))
                          (c 4) (c 5) (c 6)
                          (and body? (c 8))))))

  ;;; The statements

  ;; retag-store-states : (Listof String)
  ;; The states a rename or removal of a tag touches: every live one. A tag
  ;; left on a trashed node would never let a step's `left` reach 0. The
  ;; step's UPDATE is written from this list, and a test holds it equal to
  ;; the lifecycle table's retag-states.
  (define retag-store-states '("active" "archived" "trashed"))

  ;; quoted-list : (Listof String) -> String     ("a" "b") -> "'a','b'"
  (define (quoted-list xs)
    (let loop ((xs xs) (acc ""))
      (if (null? xs)
          acc
          (loop (cdr xs) (string-append acc (if (string=? acc "") "" ",")
                                        "'" (car xs) "'")))))

  ;; tagged-page-sql : Natural (U 'any 'top 'of) -> String
  ;; A page of the nodes that carry K tags (1 to 10), every one: the
  ;; statement nodes-page runs for K tags, by PARENT. Every other tag is
  ;; joined before nodes, so no node's row is read until its tags match
  ;; (the review's blocker 6). 'any and 'top drive from the first tag's rows,
  ;; t, by the primary key from the cursor (nodes-page binds the rarest tag
  ;; there), then each other tag by the key, then the node by its id; 'top
  ;; adds parent IS NULL. 'of drives from nodes_parent, the node's children
  ;; from the cursor, and asks each tag of each child by the key. Every
  ;; index but t's key is named (INDEXED BY): left to choose, SQLite 3.45.1
  ;; sorted nodes-tagged-10 and nodes-tagged-top-9 in a temp b-tree
  ;; (traps.md). Arguments: owner, state, cursor, [parent for 'of], the K
  ;; tags, the limit.
  (define (tagged-page-sql k mode)
    (let* ((others (let loop ((j (- k 1)) (acc '()))
                     (if (= j 0) acc (loop (- j 1) (cons (string-append "u" (number->string j)) acc)))))
           (key (if (eq? mode 'of) "n.id" "t.node"))
           (owner (if (eq? mode 'of) "n.owner" "t.owner"))
           (joins (apply string-append
                         (map (lambda (u) (string-append " CROSS JOIN node_tags " u " INDEXED BY node_tags_node")) others)))
           (terms (apply string-append
                         (map (lambda (u) (string-append " AND " u ".owner = " owner " AND " u ".tag = ? AND "
                                                         u ".node = " key))
                              others))))
      (if (eq? mode 'of)
          (string-append "SELECT " node-small " FROM nodes n INDEXED BY nodes_parent CROSS JOIN node_tags t INDEXED BY node_tags_node" joins
                         " WHERE n.owner = ? AND n.state = ? AND n.state <> 'purged' AND n.id > ?"
                         " AND n.parent = ? AND t.owner = n.owner AND t.tag = ? AND t.node = n.id"
                         terms " ORDER BY n.id LIMIT ?")
          (string-append "SELECT " node-small " FROM node_tags t" joins " CROSS JOIN nodes n INDEXED BY nodes_owner"
                         " WHERE t.owner = ? AND n.state = ? AND n.state <> 'purged' AND t.node > ?"
                         " AND t.tag = ?" terms
                         " AND n.id = t.node AND n.owner = t.owner"
                         (if (eq? mode 'top) " AND n.parent IS NULL" "")
                         " ORDER BY t.node LIMIT ?"))))

  ;; contact-words-of : String -> String
  ;; A Contact's searchable words, as an SQL expression over PROPS (an SQL
  ;; expression of the props' JSON text): migration 8's own, every string
  ;; in document order, joined by spaces, but the values of the members
  ;; that are JSContact's own words (H1). json_tree runs here, in the
  ;; statement that writes the props, never in the index's view
  ;; (traps.md). Computed by SQLite, so a job parses no props (B5).
  (define (contact-words-of props)
    (string-append "coalesce((SELECT group_concat(value, ' ') FROM json_tree(" props ")"
                   " WHERE type = 'text' AND coalesce(key, '') NOT IN"
                   " ('kind', 'grammaticalGender', 'organizationId', 'countryCode')), '')"))

  ;; newest-length : String
  ;; The bytes of node n's newest body, as an SQL expression: octet_length
  ;; (SQLite 3.43 and later) answers from the record, reading no text.
  (define newest-length
    (string-append "(SELECT octet_length(r.body) FROM revisions r WHERE r.node = n.id"
                   " AND r.revision = (SELECT max(revision) FROM revisions WHERE node = n.id))"))

  ;; fts-body-column : Natural
  ;; The body's column in nodes_fts, counted from 0, as migration 8
  ;; declares it: owner, title, body, tags, props. The store's suite holds
  ;; it against the table.
  (define fts-body-column 2)

  ;; excerpt : String
  ;; A search's excerpt of node n's newest body, as an SQL expression (D4,
  ;; E1 to E4): one substr of excerpt-cap characters, so text, never NULL,
  ;; "" for an empty body. It starts at 1, the opening, when the body is
  ;; over excerpt-body-cap bytes (octet_length, which reads no text) or
  ;; holds U+0001. Else at excerpt-lead characters before the body's first
  ;; match, moved back to fill excerpt-cap near the end, and never before
  ;; 1: the match is the first U+0001 that FTS5's highlight puts before an
  ;; instance in the body's column, so a body with no match (instr's 0)
  ;; starts at 1 too. The text is the body's own; no mark reaches it.
  ;; highlight costs the square of a row's matches and no interrupt stops
  ;; it inside one row (traps.md), so it is in the CASE's last branch,
  ;; which SQLite evaluates only when the two before it fail: never over
  ;; the cap. No snippet. substr and length read the text only up to a
  ;; NUL.
  (define excerpt
    (string-append "(SELECT substr(r.body, CASE WHEN octet_length(r.body) > " (number->string excerpt-body-cap) " THEN 1"
                   " WHEN instr(r.body, char(1)) > 0 THEN 1"
                   " ELSE max(1, min(instr(highlight(nodes_fts, " (number->string fts-body-column) ", char(1), ''), char(1)) - "
                   (number->string excerpt-lead) ", length(r.body) - " (number->string (- excerpt-cap 1)) ")) END, "
                   (number->string excerpt-cap) ")"
                   " FROM revisions r WHERE r.node = n.id"
                   " AND r.revision = (SELECT max(revision) FROM revisions WHERE node = n.id))"))

  ;; search-tag : String
  ;; One of a search's ten places for a tag: it passes when its tag is
  ;; NULL, else when node n carries the tag, by one search of the key.
  (define search-tag
    (string-append " AND CASE WHEN ? IS NULL THEN 1 ELSE EXISTS (SELECT 1 FROM node_tags t"
                   " WHERE t.owner = n.owner AND t.tag = ? AND t.node = n.id) END"))

  ;; snapshot-small : String
  ;; The columns of a Snapshot's row in `revisions` but the body, in the
  ;; order row->snapshot reads them.
  (define snapshot-small
    "r.node, r.revision, r.author, r.title, r.content_type, r.props, r.created")

  ;; feed-select : String
  ;; A feed row's SELECT and FROM, which the page and the lookup share: the
  ;; list's columns of the node (node-small, for row->node), then the
  ;; change's, its request last, then the revision of the node's newest
  ;; snapshot. The node is LEFT JOINed by the change's owner and id, only
  ;; where it is not purged. Never a body.
  (define feed-select
    (string-append "SELECT " node-small ", c.seq, c.op, c.node, c.revision, c.created, c.type, c.target, c.request,"
                   " (SELECT max(r.revision) FROM revisions r WHERE r.node = n.id)"
                   " FROM changes c LEFT JOIN nodes n ON n.owner = c.owner AND n.id = c.node AND n.state <> 'purged'"))

  ;; node-store-statements : (Listof (Pair Symbol String))
  ;; Every statement this library runs, by name. Each procedure takes its
  ;; SQL from here and from nowhere else. Exported so that a test can read
  ;; each one's text and ask SQLite for its plan.
  (define node-store-statements
    (list
     (cons 'node-in-use "SELECT id FROM nodes WHERE id = ?")
     (cons 'node-head
           "SELECT revision, kind, state, parent FROM nodes WHERE owner = ? AND id = ? AND state <> 'purged'")
     (cons 'props-of
           "SELECT props FROM nodes WHERE owner = ? AND id = ? AND state <> 'purged'")
     (cons 'node-of-owner
           (string-append "SELECT " node-small ", r.body FROM nodes n"
                          " JOIN revisions r ON r.node = n.id AND r.revision ="
                          " (SELECT max(revision) FROM revisions WHERE node = n.id)"
                          " WHERE n.owner = ? AND n.id = ? AND n.state <> 'purged'"))
     (cons 'nodes-page
           (string-append "SELECT " node-small " FROM nodes n"
                          " WHERE n.owner = ? AND n.state = ? AND n.state <> 'purged'"
                          " ORDER BY n.id LIMIT ?"))
     (cons 'nodes-page-after
           (string-append "SELECT " node-small " FROM nodes n"
                          " WHERE n.owner = ? AND n.state = ? AND n.state <> 'purged' AND n.id > ?"
                          " ORDER BY n.id LIMIT ?"))
     (cons 'nodes-page-top
           (string-append "SELECT " node-small " FROM nodes n"
                          " WHERE n.owner = ? AND n.state = ? AND n.state <> 'purged'"
                          " AND n.parent IS NULL ORDER BY n.id LIMIT ?"))
     (cons 'nodes-page-top-after
           (string-append "SELECT " node-small " FROM nodes n"
                          " WHERE n.owner = ? AND n.state = ? AND n.state <> 'purged'"
                          " AND n.parent IS NULL AND n.id > ? ORDER BY n.id LIMIT ?"))
     (cons 'nodes-page-of
           (string-append "SELECT " node-small " FROM nodes n"
                          " WHERE n.owner = ? AND n.state = ? AND n.state <> 'purged'"
                          " AND n.parent = ? ORDER BY n.id LIMIT ?"))
     (cons 'nodes-page-of-after
           (string-append "SELECT " node-small " FROM nodes n"
                          " WHERE n.owner = ? AND n.state = ? AND n.state <> 'purged'"
                          " AND n.parent = ? AND n.id > ? ORDER BY n.id LIMIT ?"))
     ;; The walk up. The recursive table comes FIRST, with CROSS JOIN, so
     ;; that SQLite drives from it and searches nodes by id (traps.md). The
     ;; cap is in the statement: depth stops at N, and LIMIT holds it again.
     (cons 'ancestors
           (string-append "WITH RECURSIVE up(id, depth) AS ("
                          " SELECT parent, 1 FROM nodes WHERE owner = ? AND id = ?"
                          " UNION ALL"
                          " SELECT n.parent, up.depth + 1 FROM up CROSS JOIN nodes n"
                          " WHERE n.id = up.id AND n.owner = ? AND up.depth < ?)"
                          " SELECT id FROM up WHERE id IS NOT NULL ORDER BY depth LIMIT ?"))
     (cons 'has-children
           "SELECT 1 FROM nodes WHERE owner = ? AND parent = ? LIMIT 1")
     (cons 'count-children
           "SELECT count(*) FROM nodes WHERE owner = ? AND parent = ?")
     (cons 'children-heads
           (string-append "SELECT id, revision FROM nodes"
                          " WHERE owner = ? AND parent = ? AND state IN ('active','archived')"
                          " ORDER BY id LIMIT ?"))
     (cons 'children-heads-kind
           (string-append "SELECT id, revision FROM nodes"
                          " WHERE owner = ? AND parent = ? AND state IN ('active','archived')"
                          " AND kind = ? ORDER BY id LIMIT ?"))
     (cons 'snapshot-exists
           (string-append "SELECT r.revision FROM revisions r JOIN nodes n ON n.id = r.node"
                          " WHERE n.owner = ? AND r.node = ? AND r.revision = ?"
                          " AND n.state <> 'purged'"))
     (cons 'snapshot-of
           (string-append "SELECT " snapshot-small ", r.body, r.tags"
                          " FROM revisions r JOIN nodes n ON n.id = r.node"
                          " WHERE n.owner = ? AND r.node = ? AND r.revision = ?"
                          " AND n.state <> 'purged'"))
     (cons 'snapshots-page
           (string-append "SELECT " snapshot-small
                          " FROM revisions r JOIN nodes n ON n.id = r.node"
                          " WHERE n.owner = ? AND r.node = ? AND n.state <> 'purged'"
                          " ORDER BY r.revision DESC LIMIT ?"))
     (cons 'snapshots-page-before
           (string-append "SELECT " snapshot-small
                          " FROM revisions r JOIN nodes n ON n.id = r.node"
                          " WHERE n.owner = ? AND r.node = ? AND r.revision < ?"
                          " AND n.state <> 'purged'"
                          " ORDER BY r.revision DESC LIMIT ?"))
     (cons 'rows-changed "SELECT changes()")
     ;; A node's words (slice 7b): a Contact's by migration 8's own
     ;; expression over the props written, '' for any other kind (B5).
     (cons 'insert-node
           (string-append "INSERT INTO nodes(id, owner, author, kind, title,"
                          " content_type, props, revision, created, updated, parent, words)"
                          " VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?,"
                          " CASE WHEN ? = 'contact' THEN " (contact-words-of "?") " ELSE '' END)"))
     ;; A snapshot's tags are read from the node's rows, in order, in this
     ;; same statement, which runs after the rows are written.
     (cons 'insert-snapshot
           (string-append "INSERT INTO revisions(node, revision, author, title,"
                          " content_type, props, created, body, tags)"
                          " VALUES (?, ?, ?, ?, ?, ?, ?, ?,"
                          " (SELECT json_group_array(tag) FROM"
                          " (SELECT tag FROM node_tags WHERE owner = ? AND node = ? ORDER BY tag)))"))
     ;; Type and target are a link's (slice 8), NULL on any other change.
     (cons 'insert-change
           (string-append "INSERT INTO changes(owner, seq, node, revision, op, created, type, target)"
                          " SELECT ?, coalesce(max(seq), 0) + 1, ?, ?, ?, ?, ?, ?"
                          " FROM changes WHERE owner = ?"))
     (cons 'write-node
           (string-append "UPDATE nodes SET title = ?, content_type = ?, props = ?,"
                          " words = CASE WHEN kind = 'contact' THEN " (contact-words-of "?") " ELSE '' END,"
                          " revision = ?, updated = ?"
                          " WHERE owner = ? AND id = ? AND revision = ?"
                          " AND state IN ('active','archived')"))
     (cons 'set-node-state
           (string-append "UPDATE nodes SET state = ?, revision = ?, updated = ?"
                          " WHERE owner = ? AND id = ? AND revision = ?"
                          " AND state <> 'purged'"))
     (cons 'move-node
           (string-append "UPDATE nodes SET parent = ?, revision = ?, updated = ?"
                          " WHERE owner = ? AND id = ? AND revision = ?"
                          " AND state IN ('active','archived')"))
     (cons 'purge-snapshots
           (string-append "DELETE FROM revisions AS r WHERE r.node = ? AND EXISTS"
                          " (SELECT 1 FROM nodes n WHERE n.id = r.node AND n.owner = ?)"))
     (cons 'purge-node
           (string-append "UPDATE nodes SET title = '', props = '{}', words = '',"
                          " content_type = 'application/octet-stream', state = 'purged',"
                          " parent = NULL, revision = ?, updated = ?"
                          " WHERE owner = ? AND id = ? AND revision = ? AND state = 'trashed'"))
     (cons 'link-of
           "SELECT created FROM links WHERE owner = ? AND source = ? AND type = ? AND target = ?")
     ;; A plain INSERT and a plain DELETE (never OR IGNORE): each must change
     ;; exactly one row, and the procedure checks it (traps.md).
     (cons 'insert-link
           "INSERT INTO links(owner, source, type, target, created) VALUES (?, ?, ?, ?, ?)")
     (cons 'delete-link
           "DELETE FROM links WHERE owner = ? AND source = ? AND type = ? AND target = ?")
     ;; The four pages. Each is links l CROSS JOIN nodes n, so SQLite drives
     ;; from links; the node is the other end, small columns only, then the
     ;; link's type and created. An "in" statement names links_target; an
     ;; "out" statement never does. A typed statement compares the id alone.
     (cons 'links-out
           (string-append "SELECT " node-small ", l.type, l.created"
                          " FROM links l CROSS JOIN nodes n"
                          " WHERE l.owner = ? AND l.source = ? AND (l.type, l.target) > (?, ?)"
                          " AND n.id = l.target AND n.owner = l.owner AND n.state <> 'purged'"
                          " ORDER BY l.type, l.target LIMIT ?"))
     (cons 'links-out-typed
           (string-append "SELECT " node-small ", l.type, l.created"
                          " FROM links l CROSS JOIN nodes n"
                          " WHERE l.owner = ? AND l.source = ? AND l.type = ? AND l.target > ?"
                          " AND n.id = l.target AND n.owner = l.owner AND n.state <> 'purged'"
                          " ORDER BY l.target LIMIT ?"))
     (cons 'links-in
           (string-append "SELECT " node-small ", l.type, l.created"
                          " FROM links l INDEXED BY links_target CROSS JOIN nodes n"
                          " WHERE l.owner = ? AND l.target = ? AND (l.type, l.source) > (?, ?)"
                          " AND n.id = l.source AND n.owner = l.owner AND n.state <> 'purged'"
                          " ORDER BY l.type, l.source LIMIT ?"))
     (cons 'links-in-typed
           (string-append "SELECT " node-small ", l.type, l.created"
                          " FROM links l INDEXED BY links_target CROSS JOIN nodes n"
                          " WHERE l.owner = ? AND l.target = ? AND l.type = ? AND l.source > ?"
                          " AND n.id = l.source AND n.owner = l.owner AND n.state <> 'purged'"
                          " ORDER BY l.source LIMIT ?"))
     (cons 'purge-links-source
           "DELETE FROM links WHERE owner = ? AND source = ?")
     (cons 'purge-links-target
           "DELETE FROM links INDEXED BY links_target WHERE owner = ? AND target = ?")
     (cons 'written-node
           (string-append "SELECT " node-small " FROM nodes n WHERE n.owner = ? AND n.id = ?"))
     ;; The feed (slice 8). The newest row by the key read from its end,
     ;; never by an aggregate: min and max in one statement read every row
     ;; of the owner (traps.md). A page is the list's columns of a node, in
     ;; node-small's order for row->node, then the change's, then the
     ;; revision of the node's newest snapshot. The node is LEFT JOINed by
     ;; the change's owner and id, only where it is not purged: a purged
     ;; node's rows, and a row that names another account's node, carry
     ;; none, and no purged row is read. One range of the key, then a row's
     ;; node by nodes_owner and its snapshot's revision by the snapshots'
     ;; key; its tags are tags-of's. Never a body.
     (cons 'changes-newest
           "SELECT seq, created, node, revision, op, type, target, request FROM changes WHERE owner = ? ORDER BY seq DESC LIMIT 1")
     (cons 'change-at
           "SELECT seq, created, node, revision, op, type, target, request FROM changes WHERE owner = ? AND seq = ?")
     (cons 'changes-page
           (string-append feed-select " WHERE c.owner = ? AND c.seq > ? ORDER BY c.seq LIMIT ?"))
     ;; A change's request (slice 10). The lookup is the page's own
     ;; statement, by the owner and the ID: one search of changes_request,
     ;; as `c.request = ?` implies the index's `request IS NOT NULL`. The stamp
     ;; is the one UPDATE on changes, by the key, and only on a row that
     ;; holds no ID: the procedure checks it changed exactly one row.
     (cons 'change-of-request
           (string-append feed-select " WHERE c.owner = ? AND c.request = ?"))
     (cons 'stamp-request
           "UPDATE changes SET request = ? WHERE owner = ? AND seq = ? AND request IS NULL")
     ;; Tags (slice 7a). A read or delete by node searches node_tags_node,
     ;; (owner, node), which in a table WITHOUT ROWID holds the key's tag
     ;; too: a node's tags come in order with no sort.
     (cons 'tags-of "SELECT tag FROM node_tags WHERE owner = ? AND node = ? ORDER BY tag")
     (cons 'insert-tag "INSERT INTO node_tags(owner, tag, node) VALUES (?, ?, ?)")
     (cons 'insert-tags-json
           "INSERT INTO node_tags(owner, tag, node) SELECT ?, value, ? FROM json_each(?)")
     (cons 'delete-tags "DELETE FROM node_tags WHERE owner = ? AND node = ?")
     (cons 'tag-count-capped
           "SELECT count(*) FROM (SELECT 1 FROM node_tags WHERE owner = ? AND tag = ? LIMIT ?)")
     ;; The owner's tags after a cursor, each found by one search of the key
     ;; from the last (never a walk of a tag's rows), and each counted up to
     ;; a cap: a page costs at most its length times the cap. The CTE's own
     ;; cap is the page's length.
     (cons 'tags-page
           (string-append "WITH RECURSIVE page(tag, k) AS ("
                          " SELECT (SELECT tag FROM node_tags WHERE owner = ? AND tag > ? ORDER BY tag LIMIT 1), 1"
                          " UNION ALL"
                          " SELECT (SELECT tag FROM node_tags WHERE owner = ? AND tag > page.tag ORDER BY tag LIMIT 1),"
                          " page.k + 1 FROM page WHERE page.tag IS NOT NULL AND page.k < ?)"
                          " SELECT page.tag, (SELECT count(*) FROM (SELECT 1 FROM node_tags"
                          " WHERE owner = ? AND tag = page.tag LIMIT ?))"
                          " FROM page WHERE page.tag IS NOT NULL ORDER BY page.tag"))
     ;; A step of a rename or removal, in the order it runs (the review's).
     ;; The owner's last change number, read first: the step's own change
     ;; rows are the ones above it.
     (cons 'retag-seq "SELECT coalesce(max(seq), 0) FROM changes WHERE owner = ?")
     ;; The last carrier the step takes, and how many it takes (slice 7b's
     ;; R2): the first CAP carriers by id, each with its newest body's
     ;; length in bytes, summed in id order; the first always, each later
     ;; one while the sum is at most the budget. A sum only grows, so the
     ;; carriers taken are the first K. No row: no carrier. The sort is of
     ;; at most CAP rows.
     (cons 'retag-pick
           (string-append "SELECT node, k FROM (SELECT c.node AS node, row_number() OVER w AS k,"
                          " sum(coalesce(" newest-length ", 0)) OVER w AS bytes"
                          " FROM (SELECT node FROM node_tags WHERE owner = ? AND tag = ? ORDER BY node LIMIT ?) c"
                          " CROSS JOIN nodes n WHERE n.owner = ? AND n.id = c.node"
                          " WINDOW w AS (ORDER BY c.node ROWS UNBOUNDED PRECEDING))"
                          " WHERE CASE WHEN k = 1 THEN 1 ELSE bytes <= ? END ORDER BY node DESC LIMIT 1"))
     ;; The carriers the step took, forgotten by the index as it indexed
     ;; them, before any change (B7).
     (cons 'forget-carriers
           (string-append "INSERT INTO nodes_fts(nodes_fts, rowid, owner, title, body, tags, props)"
                          " SELECT 'delete', v.num, v.owner, v.title, v.body, v.tags, v.props"
                          " FROM node_tags t CROSS JOIN nodes n CROSS JOIN nodes_text v"
                          " WHERE t.owner = ? AND t.tag = ? AND t.node <= ?"
                          " AND n.owner = t.owner AND n.id = t.node AND v.num = n.num"))
     ;; A rename: the new tag on each carrier that lacks it. A plain INSERT
     ;; of the rows not there, never OR IGNORE (traps.md).
     (cons 'retag-add
           (string-append "INSERT INTO node_tags(owner, tag, node) SELECT ?, ?, t.node FROM node_tags t"
                          " WHERE t.owner = ? AND t.tag = ? AND t.node <= ?"
                          " AND NOT EXISTS (SELECT 1 FROM node_tags u"
                          " WHERE u.owner = ? AND u.tag = ? AND u.node = t.node)"))
     (cons 'retag-bump
           (string-append "UPDATE nodes SET revision = revision + 1, updated = ?"
                          " WHERE owner = ? AND state IN (" (quoted-list retag-store-states) ")"
                          " AND id IN (SELECT node FROM node_tags WHERE owner = ? AND tag = ? AND node <= ?)"))
     ;; One change row a carrier, at its new revision, numbered in id order
     ;; from the owner's next seq: max(seq) + 1 as insert-change takes it.
     (cons 'retag-changes
           (string-append "INSERT INTO changes(owner, seq, node, revision, op, created)"
                          " SELECT ?, (SELECT coalesce(max(seq), 0) FROM changes WHERE owner = ?)"
                          " + row_number() OVER (ORDER BY t.node), t.node, n.revision, 'tags', ?"
                          " FROM node_tags t CROSS JOIN nodes n"
                          " WHERE t.owner = ? AND t.tag = ? AND t.node <= ?"
                          " AND n.id = t.node AND n.owner = ?"))
     (cons 'retag-delete "DELETE FROM node_tags WHERE owner = ? AND tag = ? AND node <= ?")
     ;; The step's nodes learned again, found by its own change rows: those
     ;; above the number retag-seq read (B7). No id or num enters the job.
     (cons 'learn-changed
           (string-append "INSERT INTO nodes_fts(rowid, owner, title, body, tags, props)"
                          " SELECT v.num, v.owner, v.title, v.body, v.tags, v.props"
                          " FROM changes c CROSS JOIN nodes n CROSS JOIN nodes_text v"
                          " WHERE c.owner = ? AND c.seq > ? AND n.owner = c.owner AND n.id = c.node AND v.num = n.num"))
     (cons 'retag-left "SELECT count(*) FROM node_tags WHERE owner = ? AND tag = ?")
     ;; The filter: one statement for each number of tags, by parent.
     (cons 'nodes-tagged-1 (tagged-page-sql 1 'any))
     (cons 'nodes-tagged-2 (tagged-page-sql 2 'any))
     (cons 'nodes-tagged-3 (tagged-page-sql 3 'any))
     (cons 'nodes-tagged-4 (tagged-page-sql 4 'any))
     (cons 'nodes-tagged-5 (tagged-page-sql 5 'any))
     (cons 'nodes-tagged-6 (tagged-page-sql 6 'any))
     (cons 'nodes-tagged-7 (tagged-page-sql 7 'any))
     (cons 'nodes-tagged-8 (tagged-page-sql 8 'any))
     (cons 'nodes-tagged-9 (tagged-page-sql 9 'any))
     (cons 'nodes-tagged-10 (tagged-page-sql 10 'any))
     (cons 'nodes-tagged-top-1 (tagged-page-sql 1 'top))
     (cons 'nodes-tagged-top-2 (tagged-page-sql 2 'top))
     (cons 'nodes-tagged-top-3 (tagged-page-sql 3 'top))
     (cons 'nodes-tagged-top-4 (tagged-page-sql 4 'top))
     (cons 'nodes-tagged-top-5 (tagged-page-sql 5 'top))
     (cons 'nodes-tagged-top-6 (tagged-page-sql 6 'top))
     (cons 'nodes-tagged-top-7 (tagged-page-sql 7 'top))
     (cons 'nodes-tagged-top-8 (tagged-page-sql 8 'top))
     (cons 'nodes-tagged-top-9 (tagged-page-sql 9 'top))
     (cons 'nodes-tagged-top-10 (tagged-page-sql 10 'top))
     (cons 'nodes-tagged-of-1 (tagged-page-sql 1 'of))
     (cons 'nodes-tagged-of-2 (tagged-page-sql 2 'of))
     (cons 'nodes-tagged-of-3 (tagged-page-sql 3 'of))
     (cons 'nodes-tagged-of-4 (tagged-page-sql 4 'of))
     (cons 'nodes-tagged-of-5 (tagged-page-sql 5 'of))
     (cons 'nodes-tagged-of-6 (tagged-page-sql 6 'of))
     (cons 'nodes-tagged-of-7 (tagged-page-sql 7 'of))
     (cons 'nodes-tagged-of-8 (tagged-page-sql 8 'of))
     (cons 'nodes-tagged-of-9 (tagged-page-sql 9 'of))
     (cons 'nodes-tagged-of-10 (tagged-page-sql 10 'of))
     ;; The search index (slice 7b). Forget and learn read the node's row
     ;; of the view as it now is: forget before a change, learn after it,
     ;; in the change's own transaction. No trigger (ADR-0005, amended).
     (cons 'forget-node
           (string-append "INSERT INTO nodes_fts(nodes_fts, rowid, owner, title, body, tags, props)"
                          " SELECT 'delete', v.num, v.owner, v.title, v.body, v.tags, v.props"
                          " FROM nodes n CROSS JOIN nodes_text v WHERE n.owner = ? AND n.id = ? AND v.num = n.num"))
     (cons 'learn-node
           (string-append "INSERT INTO nodes_fts(rowid, owner, title, body, tags, props)"
                          " SELECT v.num, v.owner, v.title, v.body, v.tags, v.props"
                          " FROM nodes n CROSS JOIN nodes_text v WHERE n.owner = ? AND n.id = ? AND v.num = n.num"))
     ;; A search: one statement. The index drives, newest made first, its
     ;; own order (CROSS JOIN keeps it first; FTS5 takes the ORDER BY, so
     ;; there is no sort); the node by its num, the owner again on nodes.
     ;; No OR: the kind by coalesce, the parent by a CASE on any, top or
     ;; of, ten places for tags (filter-tag-cap), each a CASE that passes
     ;; on NULL. The cursor is the num of AFTER's row, a purged one too; an
     ;; id that is no node of the owner gives NULL, and so no row (B11).
     ;; The body is read only for the excerpt: 240 of the newest's
     ;; characters around its first match, by one substr (D4).
     (cons 'search-page
           (string-append "SELECT " node-small ", " excerpt
                          " FROM nodes_fts f CROSS JOIN nodes n"
                          " WHERE nodes_fts MATCH ? AND n.num = f.rowid AND n.owner = ? AND n.state = ? AND n.state <> 'purged'"
                          " AND n.kind = coalesce(?, n.kind)"
                          " AND CASE ? WHEN 'any' THEN 1 WHEN 'top' THEN n.parent IS NULL ELSE n.parent = ? END"
                          (apply string-append (vector->list (make-vector 10 search-tag)))
                          " AND f.rowid < CASE WHEN ? IS NULL THEN 9223372036854775807"
                          " ELSE (SELECT a.num FROM nodes a WHERE a.owner = ? AND a.id = ?) END"
                          " ORDER BY f.rowid DESC LIMIT ?"))
     ;; The index's own two, which the `search rebuild` command and the
     ;; tests run and no client reaches, and the count of the view's rows.
     ;; The check is a write: with rank 1 it reads the content too (B2).
     (cons 'rebuild-index "INSERT INTO nodes_fts(nodes_fts) VALUES('rebuild')")
     (cons 'index-rows "SELECT count(*) FROM nodes_text")
     (cons 'index-check "INSERT INTO nodes_fts(nodes_fts, rank) VALUES('integrity-check', 1)")
     ;; The file's restore mark (slice 9a), its one row of `restores`: no
     ;; owner, for the mark is the file's (ADR-0003, amended 2026-11-30).
     (cons 'restore-mark "SELECT mark FROM restores WHERE id = 1")
     (cons 'set-restore-mark "UPDATE restores SET mark = ? WHERE id = 1")
     ;; The count of live nodes, every account's (slice 9a): `techo backup`
     ;; says how many its copy holds. No owner: the count is the file's, and
     ;; no client reaches it (ADR-0003, as the mark).
     (cons 'live-nodes "SELECT count(*) FROM nodes WHERE state <> 'purged'")))

  ;; statement : Symbol -> String
  ;; NAME's text in node-store-statements. An assertion violation, its
  ;; irritant the name, for a name not there.
  (define (statement name)
    (let ((s (assq name node-store-statements)))
      (if s (cdr s) (assertion-violation 'node-store "no such statement" name))))

  ;; changes : Tx -> Natural
  ;; Rows the last statement of this transaction changed.
  (define (changes tx)
    (vector-ref (tx-query-row tx (statement 'rows-changed)) 0))

  ;;; Reads

  ;; node-in-use? : Tx Bytevector -> Boolean
  ;; Whether any account holds this id. Selects the id only, from a covering
  ;; index. The ONE query with no owner: it is how a create tells a used id
  ;; from a free one.
  (define (node-in-use? tx id)
    (and (tx-query-row tx (statement 'node-in-use) id) #t))

  ;; node-head : Tx Bytevector Bytevector
  ;;              -> (U (List Natural String String (U Bytevector #f)) #f)
  ;; owner id -> (revision kind state parent), from `nodes` alone. The
  ;; write's check. A purged row is not found.
  (define (node-head tx owner id)
    (let ((r (tx-query-row tx (statement 'node-head) owner id)))
      (and r (list (vector-ref r 0) (vector-ref r 1) (vector-ref r 2)
                   (col (vector-ref r 3))))))

  ;; props-of : Tx Bytevector Bytevector -> (U String #f)
  ;; owner id -> the node's props as stored, the JSON text, from `nodes`
  ;; alone; #f for another account's node, a purged one or none. What a
  ;; replace, a restore and a transition of a Task compare and keep: the
  ;; head reads no props (slice 6's plan review, blocker 2).
  (define (props-of tx owner id)
    (let ((r (tx-query-row tx (statement 'props-of) owner id)))
      (and r (vector-ref r 0))))

  ;; node-of-owner : Tx Bytevector Bytevector -> (U Node #f)
  ;; owner id -> the node with its body, read from the node's NEWEST
  ;; snapshot (a change of state bumps the revision and writes none). A
  ;; purged row is not found.
  (define (node-of-owner tx owner id)
    (row->node tx (tx-query-row tx (statement 'node-of-owner) owner id) #t))

  ;; nodes-page : Tx Bytevector String (U 'any #f Bytevector) (Listof String)
  ;;               (U Bytevector #f) Natural -> (Listof Node)
  ;; owner state parent tags after n -> up to n nodes in STATE with id >
  ;; after, by id rising, body #f, each with its tags. PARENT is 'any
  ;; (whatever the parent: the flat list), #f (the top level only: parent IS
  ;; NULL) or an id (that node's children). TAGS '() is every node; 1 to 10
  ;; tags, the nodes that carry every one (tagged-page). Never touches
  ;; `revisions`. STATE "purged" finds nothing: no answer shows a purged row.
  (define (nodes-page tx owner state parent tags after n)
    (if (null? tags)
        (untagged-page tx owner state parent after n)
        (tagged-page tx owner state parent tags after n)))

  ;; untagged-page : Tx Bytevector String (U 'any #f Bytevector)
  ;;                 (U Bytevector #f) Natural -> (Listof Node)
  ;; nodes-page with no tag: the statements of slices 4 and 5a, unchanged.
  (define (untagged-page tx owner state parent after n)
    (map (lambda (r) (row->node tx r #f))
         (cond ((eq? parent 'any)
                (if after
                    (tx-query tx (statement 'nodes-page-after) owner state after n)
                    (tx-query tx (statement 'nodes-page) owner state n)))
               ((not parent)
                (if after
                    (tx-query tx (statement 'nodes-page-top-after) owner state after n)
                    (tx-query tx (statement 'nodes-page-top) owner state n)))
               (else
                (if after
                    (tx-query tx (statement 'nodes-page-of-after) owner state parent after n)
                    (tx-query tx (statement 'nodes-page-of) owner state parent n))))))

  ;; filter-tag-cap : Natural     the most tags a filter takes
  (define filter-tag-cap 10)

  ;; tag-count-cap : Natural
  ;; Where a tag's count stops: tags-page answers min(count, this), and
  ;; nodes-page orders a filter's tags by counts capped here (owner, H6).
  (define tag-count-cap 1000)

  ;; rarest-first : (Listof (Pair String Natural)) -> (Listof String)
  ;; Tags, each with its count of nodes capped at tag-count-cap, to the tags
  ;; alone: fewest first, and among equal counts by string<? (by code
  ;; point). Pure. The order tagged-query binds a filter's tags in, so that
  ;; the scan drives from the rarest (the review's blocker 6): which tag
  ;; drives changes no row of a page, only its cost.
  (define (rarest-first counted)
    (map car (list-sort (lambda (a b)
                          (or (< (cdr a) (cdr b))
                              (and (= (cdr a) (cdr b)) (string<? (car a) (car b)))))
                        counted)))

  ;; tag-counts : Tx Bytevector (Listof String) -> (U (Listof (Pair String Natural)) #f)
  ;; owner tags -> each of TAGS with how many of the owner's nodes carry
  ;; it, in any state, counted up to tag-count-cap, in the order given; #f
  ;; as soon as one is on no node, so that no node can carry every one.
  ;; What tagged-page hands tagged-query.
  (define (tag-counts tx owner tags)
    (let loop ((ts tags) (counted '()))
      (if (null? ts)
          (reverse counted)
          (let ((c (tag-count-capped tx owner (car ts) tag-count-cap)))
            (and (> c 0) (loop (cdr ts) (cons (cons (car ts) c) counted)))))))

  ;; tagged-names-any, tagged-names-top, tagged-names-of : (Vectorof Symbol)
  ;; The filter's statements for 1 to 10 tags, by parent: any, the top
  ;; level, a node's children.
  (define tagged-names-any
    '#(nodes-tagged-1 nodes-tagged-2 nodes-tagged-3 nodes-tagged-4 nodes-tagged-5
       nodes-tagged-6 nodes-tagged-7 nodes-tagged-8 nodes-tagged-9 nodes-tagged-10))
  (define tagged-names-top
    '#(nodes-tagged-top-1 nodes-tagged-top-2 nodes-tagged-top-3 nodes-tagged-top-4 nodes-tagged-top-5
       nodes-tagged-top-6 nodes-tagged-top-7 nodes-tagged-top-8 nodes-tagged-top-9 nodes-tagged-top-10))
  (define tagged-names-of
    '#(nodes-tagged-of-1 nodes-tagged-of-2 nodes-tagged-of-3 nodes-tagged-of-4 nodes-tagged-of-5
       nodes-tagged-of-6 nodes-tagged-of-7 nodes-tagged-of-8 nodes-tagged-of-9 nodes-tagged-of-10))

  ;; tagged-query : Bytevector String (U 'any #f Bytevector) (Listof (Pair String Natural))
  ;;                (U Bytevector #f) Natural -> (Pair Symbol (Listof Any))
  ;; owner state parent counted after n -> the filter's statement for as
  ;; many tags as COUNTED holds, under PARENT, by its name in
  ;; node-store-statements, and its arguments in order: the owner, the
  ;; state, AFTER or the zero id, the parent when it is an id, the tags in
  ;; rarest-first's order of their counts, then N. Pure: tagged-page runs
  ;; what it answers. COUNTED is what tag-counts answers, 1 to 10 tags;
  ;; another number is an assertion violation that names it.
  (define (tagged-query owner state parent counted after n)
    (let ((k (length counted)))
      (unless (<= 1 k filter-tag-cap)
        (assertion-violation 'tagged-query "a filter takes 1 to 10 tags" k))
      (cons (vector-ref (cond ((eq? parent 'any) tagged-names-any)
                              ((not parent) tagged-names-top)
                              (else tagged-names-of))
                        (- k 1))
            (append (list owner state (or after zero-id))
                    (if (bytevector? parent) (list parent) '())
                    (rarest-first counted)
                    (list n)))))

  ;; tagged-page : Tx Bytevector String (U 'any #f Bytevector) (Listof String)
  ;;               (U Bytevector #f) Natural -> (Listof Node)
  ;; nodes-page for 1 to 10 tags: the statement and arguments tagged-query
  ;; answers for their counts, tag-counts'; '() with no statement run when
  ;; a tag is on no node. More than 10 is an assertion violation that
  ;; names the count, before any tag is counted.
  (define (tagged-page tx owner state parent tags after n)
    (let ((k (length tags)))
      (unless (<= 1 k filter-tag-cap)
        (assertion-violation 'nodes-page "a filter takes 1 to 10 tags" k))
      (let ((counted (tag-counts tx owner tags)))
        (if counted
            (let ((q (tagged-query owner state parent counted after n)))
              (map (lambda (r) (row->node tx r #f)) (apply tx-query tx (statement (car q)) (cdr q))))
            '()))))


  ;; ancestors : Tx Bytevector Bytevector Natural -> (Listof Bytevector)
  ;; owner id n -> the ids above the node: its parent, its parent's parent,
  ;; and so on, nearest first, at most N. '() for a root and for an id that
  ;; is not a node of that owner. The statement stops after N rows itself,
  ;; even on a loop made by hand in the table.
  (define (ancestors tx owner id n)
    (map (lambda (r) (vector-ref r 0))
         (tx-query tx (statement 'ancestors) owner id owner n n)))

  ;; has-children? : Tx Bytevector Bytevector -> Boolean
  ;; owner id -> whether any row of that owner has the id as its parent. A
  ;; purged row never has a parent, so the index alone answers.
  (define (has-children? tx owner id)
    (and (tx-query-row tx (statement 'has-children) owner id) #t))

  ;; count-children : Tx Bytevector Bytevector -> Natural
  ;; owner id -> how many rows of that owner have the id as their parent.
  (define (count-children tx owner id)
    (vector-ref (tx-query-row tx (statement 'count-children) owner id) 0))

  ;; children-heads : Tx Bytevector Bytevector (U 'any String) Natural
  ;;                  -> (Listof (Pair Bytevector Natural))
  ;; owner parent kind n -> the (id . revision) of up to N children of PARENT
  ;; whose state is active or archived and, when KIND is a String, whose kind
  ;; is that; in id order.
  (define (children-heads tx owner parent kind n)
    (map (lambda (r) (cons (vector-ref r 0) (vector-ref r 1)))
         (if (string? kind)
             (tx-query tx (statement 'children-heads-kind) owner parent kind n)
             (tx-query tx (statement 'children-heads) owner parent n))))

  ;; snapshot-exists? : Tx Bytevector Bytevector Natural -> Boolean
  ;; owner id revision -> whether the node is that owner's, not purged, and
  ;; has the snapshot. An index lookup: it selects the snapshot's key alone, never
  ;; its body.
  (define (snapshot-exists? tx owner id revision)
    (and (tx-query-row tx (statement 'snapshot-exists) owner id revision) #t))

  ;; snapshot-of : Tx Bytevector Bytevector Natural -> (U Snapshot #f)
  ;; owner id revision -> the whole snapshot, body and all, only when the
  ;; node is that owner's.
  (define (snapshot-of tx owner id revision)
    (row->snapshot (tx-query-row tx (statement 'snapshot-of) owner id revision) #t))

  ;; snapshots-page : Tx Bytevector Bytevector (U Natural #f) Natural
  ;;                  -> (Listof Snapshot)
  ;; owner id before n -> up to n snapshots with revision < before, newest
  ;; first, body #f, only when the node is that owner's (else '()). It does
  ;; not select `body`.
  (define (snapshots-page tx owner id before n)
    (map (lambda (r) (row->snapshot r #f))
         (if before
             (tx-query tx (statement 'snapshots-page-before) owner id before n)
             (tx-query tx (statement 'snapshots-page) owner id n))))

  ;; link-of : Tx Bytevector Bytevector String Bytevector -> (U Natural #f)
  ;; owner source type target -> the link's `created`, or #f when there is no
  ;; such link of that owner. By the primary key.
  (define (link-of tx owner source type target)
    (let ((r (tx-query-row tx (statement 'link-of) owner source type target)))
      (and r (vector-ref r 0))))

  ;; zero-id : Bytevector     sixteen zero bytes: below every id
  (define zero-id (make-bytevector 16 0))

  ;; links-page : Tx Bytevector Bytevector (U 'out 'in) (U String #f)
  ;;              (U (Pair String Bytevector) #f) Natural
  ;;              -> (Listof (List String Natural Node))
  ;; owner node direction type cursor n -> up to n links of NODE, 'out (NODE
  ;; is the source) or 'in (NODE is the target), each as (type created Node),
  ;; the Node the OTHER end as it now is, body #f, never a purged one. Ordered
  ;; by type, then the other end's id; with TYPE, the one type, by id. CURSOR
  ;; is (type . id) of the last item seen: the page starts after it. With none
  ;; the page starts from "" and sixteen zero bytes, or from the zero bytes
  ;; alone when typed. A typed page compares the id alone: the cursor's type
  ;; is the caller's to hold equal to TYPE.
  (define (links-page tx owner node direction type cursor n)
    (let* ((cur-type (if cursor (car cursor) ""))
           (cur-id (if cursor (cdr cursor) zero-id))
           (rows
            (case direction
              ((out)
               (if type
                   (tx-query tx (statement 'links-out-typed) owner node type cur-id n)
                   (tx-query tx (statement 'links-out) owner node cur-type cur-id n)))
              ((in)
               (if type
                   (tx-query tx (statement 'links-in-typed) owner node type cur-id n)
                   (tx-query tx (statement 'links-in) owner node cur-type cur-id n)))
              (else (assertion-violation 'links-page "direction is out or in" direction)))))
      (map (lambda (r) (list (vector-ref r 12) (vector-ref r 13) (row->node tx r #f)))
           rows)))

  ;;; The feed (slice 8)

  ;; row->change : (U (Vectorof Any) #f) -> (U ChangeRow #f)
  ;; A row of: seq, created, node, revision, op, type, target, request;
  ;; NULL as #f.
  (define (row->change r)
    (and r (make-change-row (vector-ref r 0) (vector-ref r 1) (vector-ref r 2)
                            (vector-ref r 3) (vector-ref r 4) (col (vector-ref r 5)) (col (vector-ref r 6))
                            (col (vector-ref r 7)))))

  ;; changes-newest : Tx Bytevector -> (U ChangeRow #f)
  ;; owner -> the owner's newest change row, by ORDER BY seq DESC LIMIT 1:
  ;; one search of the key, from its end, and no aggregate. #f for an
  ;; account with no change.
  (define (changes-newest tx owner)
    (row->change (tx-query-row tx (statement 'changes-newest) owner)))

  ;; change-at : Tx Bytevector Natural -> (U ChangeRow #f)
  ;; owner seq -> the owner's change row at SEQ, by the key; #f where it has
  ;; none, at 0 and above its newest. SEQ is below 2^63: the bind raises
  ;; past it.
  (define (change-at tx owner seq)
    (row->change (tx-query-row tx (statement 'change-at) owner seq)))

  ;;; The restore mark (slice 9a)

  ;; two63 : Natural
  (define two63 (expt 2 63))

  ;; restore-mark : Tx -> Natural
  ;; The file's restore mark, its one row's (migration 10): 1 to 2^63 - 1.
  ;; Every cursor the feed answers carries it. No owner: the mark is the
  ;; file's, every account's cursors carry the same one.
  (define (restore-mark tx)
    (vector-ref (tx-query-row tx (statement 'restore-mark)) 0))

  ;; set-restore-mark! : Tx Natural -> Void
  ;; Writes MARK as the file's restore mark, so every cursor answered
  ;; before is expired. MARK is an exact integer, 1 to 2^63 - 1, else an
  ;; assertion violation naming it, before any statement.
  (define (set-restore-mark! tx mark)
    (unless (and (integer? mark) (exact? mark) (<= 1 mark) (< mark two63))
      (assertion-violation 'set-restore-mark! "a restore mark is an exact integer, 1 to 2^63 - 1" mark))
    (tx-execute! tx (statement 'set-restore-mark) mark))

  ;; live-node-count : Tx -> Natural
  ;; The nodes of every account that are not purged: active, archived and
  ;; trashed. `techo backup` runs this statement's text on its copy, on a
  ;; connection of its own.
  (define (live-node-count tx)
    (vector-ref (tx-query-row tx (statement 'live-nodes)) 0))

  ;; changes-page : Tx Bytevector Natural Natural -> (Listof FeedRow)
  ;; owner after n -> up to N of the owner's change rows with seq above
  ;; AFTER, by seq rising, N as given (LIMIT N). Each row's Node is its
  ;; node as it now is, as the list gives it (body #f, its tags), whatever
  ;; the change was; #f once the node is purged, on its purge row and every
  ;; one before it, and on a row that names no node of the owner. Its
  ;; snapshot is the revision of that node's newest snapshot, #f wherever
  ;; the Node is #f. Type and target are a link's, on a link or unlink
  ;; row written since migration 9; #f on every other row. Its request is
  ;; the ID stamped on it, or #f. AFTER and N are below 2^63.
  (define (changes-page tx owner after n)
    (map (lambda (r) (row->feed tx r))
         (tx-query tx (statement 'changes-page) owner after n)))

  ;; row->feed : Tx (U (Vectorof Any) #f) -> (U FeedRow #f)
  ;; A row of feed-select: node-small at 0 to 11 (all NULL where the node
  ;; is purged, or no node of the owner), then seq, op, node, revision,
  ;; created, type, target and request at 12 to 19, the snapshot's
  ;; revision at 20; NULL as #f.
  (define (row->feed tx r)
    (and r
         (let ((c (lambda (i) (col (vector-ref r i)))))
           (make-feed-row (c 12) (c 13) (c 14) (c 15) (c 16) (c 17) (c 18) (c 19) (c 20)
                          (and (c 0) (row->node tx r #f))))))

  ;; change-of-request : Tx Bytevector Bytevector -> (U FeedRow #f)
  ;; owner request -> the owner's change row that holds the ID REQUEST, as
  ;; changes-page has it (its Node as it now is, or #f once purged); #f
  ;; when no row of the owner holds it, another account's row too. One
  ;; search of changes_request: the ID is unique in its account.
  (define (change-of-request tx owner request)
    (row->feed tx (tx-query-row tx (statement 'change-of-request) owner request)))

  ;; stamp-request! : Tx Bytevector Natural Bytevector -> Void
  ;; owner seq request: puts the ID REQUEST on the owner's change row at
  ;; SEQ, only while that row holds none, and checks that exactly one row
  ;; changed: else an assertion violation whose one irritant is SEQ (a row
  ;; already stamped, or no row of the owner at SEQ). An ID another row of
  ;; the owner holds is refused by the unique index, and one that is not
  ;; 16 bytes by the column: each a SQLite constraint. The one UPDATE on
  ;; changes. A job that raises after it keeps nothing (the doorway rolls
  ;; back), and no store procedure catches.
  (define (stamp-request! tx owner seq request)
    (tx-execute! tx (statement 'stamp-request) request owner seq)
    (unless (= (changes tx) 1)
      (assertion-violation 'stamp-request! "the owner has no change row at that seq, or it holds a request already" seq)))

  ;;; Tags

  ;; tags-of : Tx Bytevector Bytevector -> (Listof String)
  ;; owner id -> the node's tags, its rows in node_tags, sorted; '() for a
  ;; node with none and for another account's node.
  (define (tags-of tx owner id)
    (map (lambda (r) (vector-ref r 0)) (tx-query tx (statement 'tags-of) owner id)))

  ;; tag-count-capped : Tx Bytevector String Natural -> Natural
  ;; owner tag cap -> how many of the owner's nodes carry TAG, in any state,
  ;; counted up to CAP: min(count, cap), at a cost of at most CAP rows.
  (define (tag-count-capped tx owner tag cap)
    (vector-ref (tx-query-row tx (statement 'tag-count-capped) owner tag cap) 0))

  ;; tags-page : Tx Bytevector (U String #f) Natural -> (Listof (Pair String Natural))
  ;; owner after n -> up to n of the owner's distinct tags, each above AFTER
  ;; (#f: from the first), in SQLite's BINARY order, which is string<?'s:
  ;; each with min(count, tag-count-cap), the count of its nodes in any
  ;; state.
  (define (tags-page tx owner after n)
    (if (= n 0)
        '()
        (map (lambda (r) (cons (vector-ref r 0) (vector-ref r 1)))
             (tx-query tx (statement 'tags-page) owner (or after "") owner n owner tag-count-cap))))

  ;;; Writes

  ;; insert-snapshot! : Tx Bytevector Bytevector Natural Bytevector String
  ;;                    String String String Natural -> Void
  ;; owner node revision author title body content-type props created. Its
  ;; tags are the node's rows in node_tags as they now are, read by the
  ;; statement itself: so every caller writes the rows first.
  (define (insert-snapshot! tx owner id revision author title body content-type props now)
    (tx-execute! tx (statement 'insert-snapshot)
                 id revision author title content-type props now body owner id))

  ;; insert-tags! : Tx Bytevector Bytevector (Listof String) -> Void
  ;; owner node tags: one plain INSERT a tag, each making its row (a tag
  ;; given twice raises: the key). Run in order with for-each.
  (define (insert-tags! tx owner id tags)
    (for-each (lambda (t) (tx-execute! tx (statement 'insert-tag) owner t id)) tags))

  ;; set-tags! : Tx Bytevector Bytevector (U (Listof String) 'keep String) Symbol -> Void
  ;; owner node tags: 'keep leaves the node's rows; a list replaces them
  ;; (delete, then insert); a String is a snapshot's tags as stored, a JSON
  ;; array, whose elements replace them, read by json_each, never folded
  ;; again. Anything else is an assertion violation naming WHO alone.
  (define (set-tags! tx owner id tags who)
    (cond ((eq? tags 'keep) (if #f #f))
          ((string? tags)
           (tx-execute! tx (statement 'delete-tags) owner id)
           (tx-execute! tx (statement 'insert-tags-json) owner id tags))
          ((list? tags)
           (tx-execute! tx (statement 'delete-tags) owner id)
           (insert-tags! tx owner id tags))
          (else (assertion-violation who "tags are a list of strings, a snapshot's tags, or keep"))))

  ;; insert-change! : (case-> (Tx Bytevector Bytevector Natural String Natural -> Void)
  ;;                          (Tx Bytevector Bytevector Natural String Natural
  ;;                           (U String #f) (U Bytevector #f) -> Void))
  ;; owner node revision op now [type target]: the owner's next change
  ;; number is max(seq) + 1 over the owner's rows, 1 for the first. TYPE
  ;; and TARGET are a link's type and other end, on a link's or an
  ;; unlink's row (slice 8); without them, or #f, both are NULL, as on
  ;; every change of a node itself. A TYPE over 254 bytes of UTF-8 is an
  ;; assertion violation naming its length (slice 9a): the feed's digest
  ;; leads the field by its length in one byte, and 255 is NULL's.
  (define insert-change!
    (case-lambda
      ((tx owner id revision op now) (insert-change! tx owner id revision op now #f #f))
      ((tx owner id revision op now type target)
       (when type
         (let ((n (bytevector-length (string->utf8 type))))
           (when (> n 254)
             (assertion-violation 'insert-change! "a link's type is at most 254 bytes of UTF-8" n))))
       (tx-execute! tx (statement 'insert-change)
                    owner id revision op now (or type sql-null) (or target sql-null) owner))))

  ;; forget! : Tx Bytevector Bytevector -> Void
  ;; learn! : Tx Bytevector Bytevector -> Void
  ;; owner id: the index forgets the node's row of the view as it now is,
  ;; or learns it. A node with no snapshot, or another account's, has no
  ;; row: nothing happens. Forget runs before a change, with the row as it
  ;; was indexed; learn after it.
  (define (forget! tx owner id) (tx-execute! tx (statement 'forget-node) owner id))
  (define (learn! tx owner id) (tx-execute! tx (statement 'learn-node) owner id))

  ;; insert-node! : Tx Bytevector Bytevector String String String String
  ;;                String (U Bytevector #f) (Listof String) Natural -> Node
  ;; id owner kind title body content-type props parent tags now. Revision 1,
  ;; author the owner: the node's row, then its tags' rows, then its snapshot
  ;; (the foreign keys' order; the snapshot reads the rows), then a change
  ;; row with op "create". The row's words are a Contact's, '' for any
  ;; other kind, worked out by SQLite from PROPS. The index learns the node
  ;; once its snapshot is written. The Node is built from the arguments,
  ;; its tags sorted; the body is not read back.
  (define (insert-node! tx id owner kind title body content-type props parent tags now)
    (tx-execute! tx (statement 'insert-node)
                 id owner owner kind title content-type props now now (or parent sql-null) kind props)
    (insert-tags! tx owner id tags)
    (insert-snapshot! tx owner id 1 owner title body content-type props now)
    (learn! tx owner id)
    (insert-change! tx owner id 1 "create" now)
    (make-node id owner owner kind title body content-type props 1 now now "active" parent
               (list-sort string<? tags)))

  ;; stored-node : Tx Bytevector Bytevector (U String #f) -> Node
  ;; The node's row as it now is, with BODY.
  (define (stored-node tx owner id body)
    (node-with-body
     (row->node tx (tx-query-row tx (statement 'written-node) owner id) #f)
     body))

  ;; refuse-write : Symbol Bytevector Natural -> (does not return)
  ;; An assertion violation whose irritants are the id and the expected
  ;; revision, nothing else.
  (define (refuse-write who id expected)
    (assertion-violation who "the node is not at the expected revision, or its state forbids it"
                         id expected))

  ;; write-node! : Tx Bytevector Bytevector Natural String String String
  ;;               String (U (Listof String) 'keep String) String Natural -> Node
  ;; id owner expected title body content-type props tags op now. Moves the
  ;; node from revision EXPECTED to EXPECTED + 1 with updated = now (kind,
  ;; state and created untouched), only WHERE owner, id and revision match
  ;; and the state is active or archived, and checks that exactly one row
  ;; changed: else an assertion violation whose irritants are the id and
  ;; EXPECTED only. Then the tags, by set-tags!: 'keep leaves the rows, a
  ;; list replaces them, a String (a restored snapshot's tags as stored)
  ;; replaces them with its elements. Then the snapshot, whose tags are the
  ;; rows, then a change row with OP. The words are worked out again from
  ;; PROPS for a Contact. The index forgets the node first, as it was, and
  ;; learns it after the snapshot: on every path, a replace, a restore and
  ;; a Task's command alike (B6). A refused write learns the row it left
  ;; unchanged back before it raises, so the index is whole even where a
  ;; raise is caught inside the job (traps.md). The Node is the row as it
  ;; now is, the state the stored one, with the body given and the rows'
  ;; tags.
  (define (write-node! tx id owner expected title body content-type props tags op now)
    (forget! tx owner id)
    (tx-execute! tx (statement 'write-node)
                 title content-type props props (+ expected 1) now owner id expected)
    (unless (= (changes tx) 1)
      (learn! tx owner id)
      (refuse-write 'write-node! id expected))
    (set-tags! tx owner id tags 'write-node!)
    (insert-snapshot! tx owner id (+ expected 1) owner title body content-type props now)
    (learn! tx owner id)
    (insert-change! tx owner id (+ expected 1) op now)
    (stored-node tx owner id body))

  ;; set-node-state! : Tx Bytevector Bytevector Natural String String Natural
  ;;                   -> Node
  ;; id owner expected state op now. Sets the node's state, moves it from
  ;; revision EXPECTED to EXPECTED + 1 with updated = now, only WHERE owner,
  ;; id and revision match and the row is not purged; then a change row with
  ;; OP at the new revision. Writes NO snapshot. Raises as write-node! does
  ;; when no row changed. It does not judge whether the move is allowed: a
  ;; pure table elsewhere does. The Node is the row as it now is, body #f.
  (define (set-node-state! tx id owner expected state op now)
    (tx-execute! tx (statement 'set-node-state)
                 state (+ expected 1) now owner id expected)
    (unless (= (changes tx) 1) (refuse-write 'set-node-state! id expected))
    (insert-change! tx owner id (+ expected 1) op now)
    (stored-node tx owner id #f))

  ;; move-node! : Tx Bytevector Bytevector Natural (U Bytevector #f) Natural
  ;;              -> Node
  ;; id owner expected new-parent now. Sets the node's parent (#f: the top
  ;; level), moves it from revision EXPECTED to EXPECTED + 1 with updated =
  ;; now, only WHERE owner, id and revision match and the state is active or
  ;; archived; then a change row, op "move", at the new revision. Writes NO
  ;; snapshot. Raises as write-node! does when no row changed. It does not
  ;; judge the move: a pure function elsewhere does. The Node is the row as
  ;; it now is, body #f.
  (define (move-node! tx id owner expected new-parent now)
    (tx-execute! tx (statement 'move-node)
                 (or new-parent sql-null) (+ expected 1) now owner id expected)
    (unless (= (changes tx) 1) (refuse-write 'move-node! id expected))
    (insert-change! tx owner id (+ expected 1) "move" now)
    (stored-node tx owner id #f))

  ;; refuse-link : Symbol Bytevector Bytevector -> (does not return)
  ;; An assertion violation (the convention of refuse-write for a case that
  ;; cannot happen) whose irritants are the two ids, nothing else.
  (define (refuse-link who source target)
    (assertion-violation who "the link did not change exactly one row" source target))

  ;; insert-link! : Tx Bytevector Bytevector String Bytevector Natural Natural
  ;;                -> Void
  ;; owner source type target revision now. A plain INSERT of the link, which
  ;; must make exactly one row (a second of the same key raises: SQLite's
  ;; constraint, and else this check); then a change row, op "link", on the
  ;; SOURCE at REVISION, the revision the job read, naming TYPE and TARGET
  ;; (slice 8). No node row is touched.
  (define (insert-link! tx owner source type target revision now)
    (tx-execute! tx (statement 'insert-link) owner source type target now)
    (unless (= (changes tx) 1) (refuse-link 'insert-link! source target))
    (insert-change! tx owner source revision "link" now type target))

  ;; delete-link! : Tx Bytevector Bytevector String Bytevector Natural Natural
  ;;                -> Void
  ;; As insert-link!, a plain DELETE by the whole key which must remove
  ;; exactly one row (an absent link raises and writes no change row), then a
  ;; change row, op "unlink", naming TYPE and TARGET.
  (define (delete-link! tx owner source type target revision now)
    (tx-execute! tx (statement 'delete-link) owner source type target)
    (unless (= (changes tx) 1) (refuse-link 'delete-link! source target))
    (insert-change! tx owner source revision "unlink" now type target))

  ;; purge-node! : Tx Bytevector Bytevector Natural Natural -> Void
  ;; id owner expected now. The index forgets the node first, while its
  ;; snapshots are there to say what it held. Deletes the node's
  ;; snapshots, empties the row (title '', props '{}', words '' (B4),
  ;; content type application/octet-stream, parent
  ;; NULL, state purged, revision + 1, updated = now) only WHERE owner, id and revision
  ;; match and the state is trashed, and raises as write-node! does when no
  ;; row changed: the job then rolls back, and the snapshots return. Then a
  ;; change row, op "purge", at the new revision. Between the check and that
  ;; row it deletes every link of the node, both ways (by source, then by
  ;; target through links_target), and the node's tags, after the check:
  ;; before it, `changes()` would count the deletes and not the UPDATE. No
  ;; change rows for them: the purge's own row is the tombstone.
  (define (purge-node! tx id owner expected now)
    (forget! tx owner id)
    (tx-execute! tx (statement 'purge-snapshots) id owner)
    (tx-execute! tx (statement 'purge-node)
                 (+ expected 1) now owner id expected)
    (unless (= (changes tx) 1) (refuse-write 'purge-node! id expected))
    (tx-execute! tx (statement 'purge-links-source) owner id)
    (tx-execute! tx (statement 'purge-links-target) owner id)
    (tx-execute! tx (statement 'delete-tags) owner id)
    (insert-change! tx owner id (+ expected 1) "purge" now))

  ;; retag! : Symbol Tx Bytevector String (U String #f) Natural Natural Natural
  ;;          -> (Pair Natural Natural)
  ;; who owner from to cap budget now: one step of a rename (TO a tag) or a
  ;; removal (TO #f), the statements in the review's order. The owner's
  ;; last change number is read first. The carriers of FROM taken, by
  ;; retag-pick: by id, the first always, then each while the sum of their
  ;; newest bodies' bytes is at most BUDGET, never more than CAP. The index
  ;; forgets them as they are, before any change (B7). For a rename, TO
  ;; added where it is not; each of them bumped, revision + 1 and updated
  ;; = now, in any live state, and the count bumped checked against the
  ;; count taken (an assertion violation naming WHO and the two counts,
  ;; never a tag); one change row each, op "tags", at its new revision,
  ;; numbered in id order from the owner's next seq; their rows of FROM
  ;; deleted; the index learns them again by those change rows; and the
  ;; count of FROM's rows left. No snapshot. Answers (touched . left). No
  ;; carrier: (0 . 0), and nothing written. A cap that is no positive
  ;; integer, or a budget that is no natural number, raises naming it.
  (define (retag! who tx owner from to cap budget now)
    (unless (and (integer? cap) (exact? cap) (> cap 0))
      (assertion-violation who "a step's cap is a positive integer" cap))
    (unless (and (integer? budget) (exact? budget) (>= budget 0))
      (assertion-violation who "a step's budget is a natural number" budget))
    (let* ((seq (vector-ref (tx-query-row tx (statement 'retag-seq) owner) 0))
           (last (tx-query-row tx (statement 'retag-pick) owner from cap owner budget)))
      (if (not last)
          (cons 0 0)
          (let ((upto (vector-ref last 0)) (picked (vector-ref last 1)))
            (tx-execute! tx (statement 'forget-carriers) owner from upto)
            (when to
              (tx-execute! tx (statement 'retag-add) owner to owner from upto owner to))
            (tx-execute! tx (statement 'retag-bump) now owner owner from upto)
            (let ((bumped (changes tx)))
              (unless (= bumped picked)
                (assertion-violation who "a step bumped another number of nodes than it picked"
                                     picked bumped)))
            (tx-execute! tx (statement 'retag-changes) owner owner now owner from upto owner)
            (tx-execute! tx (statement 'retag-delete) owner from upto)
            (tx-execute! tx (statement 'learn-changed) owner seq)
            (cons picked
                  (vector-ref (tx-query-row tx (statement 'retag-left) owner from) 0))))))

  ;; rename-tag! : Tx Bytevector String String Natural Natural Natural -> (Pair Natural Natural)
  ;; owner from to cap budget now -> (touched . left): one step of renaming
  ;; FROM to TO on the owner's nodes, by retag!: at most CAP nodes, and
  ;; past the first only while their newest bodies come to at most BUDGET
  ;; bytes. A node that has both keeps one TO, and is bumped once. FROM
  ;; equal to TO is an assertion violation that names neither (the routes
  ;; refuse it first).
  (define (rename-tag! tx owner from to cap budget now)
    (when (string=? from to)
      (assertion-violation 'rename-tag! "a rename's two tags are one"))
    (retag! 'rename-tag! tx owner from to cap budget now))

  ;; remove-tag! : Tx Bytevector String Natural Natural Natural -> (Pair Natural Natural)
  ;; owner tag cap budget now -> (touched . left): one step of taking TAG
  ;; off the owner's nodes, by retag!, as rename-tag! bounds it.
  (define (remove-tag! tx owner tag cap budget now)
    (retag! 'remove-tag! tx owner tag #f cap budget now))

  ;;; Search (slice 7b)

  ;; search-page : Tx Bytevector String String (U String #f) (U 'any #f Bytevector)
  ;;               (Listof String) (U Bytevector #f) Natural
  ;;               -> (Listof (Pair Node String))
  ;; owner match state kind parent tags after n -> up to N of the owner's
  ;; nodes that MATCH finds, newest made first (the index's order), each
  ;; with its excerpt. MATCH is the text FTS5 is handed, (techo search)'s
  ;; match-text: it names the owner's hex itself, and the statement names
  ;; the owner again on nodes. STATE as nodes-page's (never "purged");
  ;; KIND one kind, or #f for any; PARENT as nodes-page's; TAGS 0 to 10,
  ;; every one carried, bound rarest first, and '() with no search when one
  ;; is on no node; AFTER the id of the last node of the page before: the
  ;; page starts below its row, a purged one too, and an id that is no node
  ;; of the owner gives '(). Each Node has body #f and its tags; the
  ;; excerpt, a String, is 240 of the newest body's characters from 80
  ;; before its first match, or its opening (excerpt, above; D4). More
  ;; than 10 tags is an assertion violation naming the count alone, before
  ;; any statement runs.
  (define (search-page tx owner match state kind parent tags after n)
    (let ((k (length tags)))
      (unless (<= k filter-tag-cap)
        (assertion-violation 'search-page "a search takes at most 10 tags" k))
      (let ((bound (if (null? tags)
                       '()
                       (let ((counted (tag-counts tx owner tags)))
                         (and counted (rarest-first counted))))))
        (if (not bound)
            '()
            (map (lambda (r) (cons (row->node tx r #f) (vector-ref r 12)))
                 (apply tx-query tx (statement 'search-page)
                        (append (list match owner state (or kind sql-null)
                                      (cond ((eq? parent 'any) "any") ((not parent) "top") (else "of"))
                                      (if (bytevector? parent) parent sql-null))
                                (let pad ((ts bound) (i 0) (acc '()))
                                  (cond ((= i filter-tag-cap) (reverse acc))
                                        ((null? ts) (pad ts (+ i 1) (cons sql-null (cons sql-null acc))))
                                        (else (pad (cdr ts) (+ i 1) (cons (car ts) (cons (car ts) acc))))))
                                (list (or after sql-null) owner (or after sql-null) n))))))))

  ;; rebuild-index! : Tx -> Natural
  ;; Builds the search index again from its view, in the job's one
  ;; transaction, and answers the view's rows: every node with a snapshot.
  ;; What `techo search rebuild` runs, and what a test runs after writing
  ;; rows straight into the tables (B3).
  (define (rebuild-index! tx)
    (tx-execute! tx (statement 'rebuild-index))
    (vector-ref (tx-query-row tx (statement 'index-rows)) 0))

  ;; index-intact? : Tx -> Boolean
  ;; #t when the index is exactly its view, else it raises SQLite's error:
  ;; FTS5's integrity check with rank 1, which reads the content too (B2).
  ;; It is an INSERT, so it runs in a write job.
  (define (index-intact? tx)
    (tx-execute! tx (statement 'index-check))
    #t)
)

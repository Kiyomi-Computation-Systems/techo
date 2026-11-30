#!r6rs
;; Spike 8: the feed's candidate statements' plans on a fresh small file (the
;; shipped migrations, five nodes, a few rows), as a plan test would hold
;; them; and the latest cursor of an empty account.
;;   plans.sps DIR
(import (rnrs) (chez-sqlite3) (techo db) (techo migrations) (techo node-store) (s8))
(define dir (cadr (command-line)))
(define p (string-append dir "/plans.db"))
(for-each (lambda (s) (when (file-exists? (string-append p s)) (delete-file (string-append p s)))) '("" "-wal" "-shm"))
(migrate! p migrations)
(define db (open-techo-db p 'read-write))
(define A (make-id 1 0)) (define E (make-id 9 0))
(execute! db "INSERT INTO accounts VALUES (?, 'a', 'a@x', 'h', 1)" A)
(execute! db "INSERT INTO accounts VALUES (?, 'e', 'e@x', 'h', 1)" E)
(do ((k 1 (+ k 1))) ((> k 5))
  (execute! db "INSERT INTO nodes(id, owner, author, kind, title, content_type, props, revision, created, updated) VALUES (?, ?, ?, 'note', 't', 'text/plain', '{}', 1, 1, 1)" (make-id 1 k) A A)
  (execute! db (cdr (assq 'insert-change node-store-statements)) A (make-id 1 k) 1 "create" 1 A))
(show "SQLite " (vector-ref (query-row db "SELECT sqlite_version()") 0))
(show "latest cursor of an account with no change row: " (query-row db "SELECT coalesce(max(seq), 0) FROM changes WHERE owner = ?" E))
(define (plan label sql . ps)
  (show "  " label ": " (map (lambda (r) (vector-ref r 3)) (apply query db (string-append "EXPLAIN QUERY PLAN " sql) ps))))
(define page "SELECT seq, node, revision, op, created FROM changes WHERE owner = ? AND seq > ? ORDER BY seq LIMIT ?")
(define join-cross (string-append "SELECT c.seq, c.node, c.revision, c.op, n.state, n.parent, n.revision"
  " FROM changes c CROSS JOIN nodes n WHERE c.owner = ? AND c.seq > ? AND n.id = c.node AND n.owner = c.owner ORDER BY c.seq LIMIT ?"))
(define join-free (string-append "SELECT c.seq, c.node, c.revision, c.op, n.state, n.parent, n.revision"
  " FROM changes c JOIN nodes n ON n.id = c.node AND n.owner = c.owner WHERE c.owner = ? AND c.seq > ? ORDER BY c.seq LIMIT ?"))
(define join-left (string-append "SELECT c.seq, c.node, c.revision, c.op, n.state, n.parent, n.revision"
  " FROM changes c LEFT JOIN nodes n ON n.id = c.node AND n.owner = c.owner AND n.state <> 'purged'"
  " WHERE c.owner = ? AND c.seq > ? ORDER BY c.seq LIMIT ?"))
(define coalesced (string-append "SELECT c.seq, c.node, c.revision, c.op FROM changes c WHERE c.owner = ? AND c.seq > ?"
  " AND NOT EXISTS (SELECT 1 FROM changes d WHERE d.owner = c.owner AND d.node = c.node AND d.seq > c.seq) ORDER BY c.seq LIMIT ?"))
(define lowest "SELECT coalesce(min(seq), 0), coalesce(max(seq), 0) FROM changes WHERE owner = ?")
(show "as shipped:")
(plan "latest" "SELECT coalesce(max(seq), 0) FROM changes WHERE owner = ?" A)
(plan "lowest and latest" lowest A)
(plan "page" page A 0 100)
(plan "page + nodes, CROSS JOIN" join-cross A 0 100)
(plan "page + nodes, JOIN" join-free A 0 100)
(plan "page + nodes, LEFT JOIN, purged left out" join-left A 0 100)
(plan "coalesced" coalesced A 0 100)
(execute! db "CREATE INDEX changes_node ON changes(owner, node, seq)")
(show "with an index changes(owner, node, seq):")
(plan "page" page A 0 100)
(plan "coalesced" coalesced A 0 100)
(execute! db "DROP INDEX changes_node")
(close-database! db)

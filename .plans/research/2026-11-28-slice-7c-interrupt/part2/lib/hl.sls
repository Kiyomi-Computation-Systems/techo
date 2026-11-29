#!r6rs
;; Spike 7c item 7: the search statement with a match excerpt by highlight.
(library (hl)
  (export hl-search-sql hl-excerpt-sql store-excerpt-sql run-search seed-note! seed-db!)
  (import (rnrs) (only (chezscheme) format)
          (chez-sqlite3) (techo node-store) (techo doorway) (sp))
  (define newest " FROM revisions r WHERE r.node = n.id AND r.revision = (SELECT max(revision) FROM revisions WHERE node = n.id))")
  (define store-excerpt-sql (string-append "(SELECT substr(r.body, 1, 240)" newest))
  ;; hl-excerpt-sql : Natural -> String
  ;; Up to 240 characters of the newest body from 80 before its first match,
  ;; plain text: the position is the first U+0001 that highlight puts before
  ;; a match in column 2 (body), the text is substr of the body itself, so no
  ;; mark ever reaches the client. No match in the body (instr 0), or a body
  ;; over CAP bytes (highlight not called): the opening 240.
  (define (hl-excerpt-sql cap)
    (string-append
     "CASE WHEN (SELECT octet_length(r.body)" newest " > " (number->string cap)
     " THEN (SELECT substr(r.body, 1, 240)" newest
     " ELSE (SELECT substr(r.body, max(1, instr(highlight(nodes_fts, 2, char(1), ''), char(1)) - 80), 240)" newest
     " END"))
  (define (hl-search-sql cap)
    (let* ((s (cdr (assq 'search-page node-store-statements)))
           (i (let find ((k 0)) (if (string=? (substring s k (+ k (string-length store-excerpt-sql))) store-excerpt-sql) k (find (+ k 1))))))
      (string-append (substring s 0 i) (hl-excerpt-sql cap) (substring s (+ i (string-length store-excerpt-sql)) (string-length s)))))
  ;; run-search : Tx String Bytevector String Natural -> (Listof (Vectorof Any))
  ;; SQL as the store's search-page binds it, no kind, any parent, no tags, no cursor.
  (define (run-search tx sql owner match n)
    (apply tx-query tx sql
           (append (list match owner "active" sql-null "any" sql-null)
                   (vector->list (make-vector 20 sql-null))
                   (list sql-null owner sql-null n))))
  ;; seed-note! : Database Bytevector Natural String String (Listof String) -> Void
  (define (seed-note! db owner k title body tags)
    (let ((i (make-id (bytevector-u8-ref owner 2) k)))
      (execute! db "INSERT INTO nodes(id, owner, author, kind, title, content_type, props, revision, created, updated, state, parent) VALUES (?, ?, ?, 'note', ?, 'text/plain', '{}', 1, 1, 1, 'active', NULL)" i owner owner title)
      (for-each (lambda (t) (execute! db "INSERT INTO node_tags VALUES (?, ?, ?)" owner t i)) tags)
      (execute! db "INSERT INTO revisions(node, revision, author, title, content_type, props, created, body, tags) VALUES (?, 1, ?, ?, 'text/plain', '{}', 1, ?, '[]')" i owner title body)))
  ;; seed-db! : String Bytevector (Database -> Any) -> Void   a fresh file, an account, notes, the index rebuilt
  (define (seed-db! p owner fill!)
    (fresh! p)
    (let ((db (open-database p 'read-write)))
      (execute! db "BEGIN IMMEDIATE")
      (execute! db "INSERT INTO accounts VALUES (?, 'alice', 'a@x', 'h', 1)" owner)
      (fill! db)
      (execute! db "INSERT INTO nodes_fts(nodes_fts) VALUES('rebuild')")
      (execute! db "COMMIT")
      (close-database! db)))
)

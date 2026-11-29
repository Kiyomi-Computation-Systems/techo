#!r6rs
;; Spike 8, item 3: a page whose item carries the node as the list shows it (no body), its tags,
;; and its newest snapshot's revision (what says whether the body may have changed).
(import (rnrs) (only (chezscheme) format) (chez-sqlite3) (techo db) (s8))
(define db (open-techo-db (cadr (command-line)) 'read-only))
(define A (make-id 1 0))
(define head-page (string-append
  "SELECT c.seq, c.node, c.revision, c.op, c.created, n.kind, n.state, n.parent, n.title, n.content_type,"
  " n.props, n.revision, n.created, n.updated, (SELECT max(r.revision) FROM revisions r WHERE r.node = n.id),"
  " (SELECT json_group_array(tag) FROM (SELECT tag FROM node_tags t WHERE t.owner = n.owner AND t.node = n.id ORDER BY tag))"
  " FROM changes c LEFT JOIN nodes n ON n.id = c.node AND n.owner = c.owner AND n.state <> 'purged'"
  " WHERE c.owner = ? AND c.seq > ? ORDER BY c.seq LIMIT ?"))
(show "SQLite " (vector-ref (query-row db "SELECT sqlite_version()") 0))
(show "plan " (map (lambda (r) (vector-ref r 3)) (query db (string-append "EXPLAIN QUERY PLAN " head-page) A 0 100)))
(show "a row: " (car (query db head-page A 2500000 1)))
(for-each (lambda (lim)
            (for-each (lambda (cur)
                        (let ((r (run-n 20 (lambda () (length (query db head-page A cur lim))))))
                          (show (format "  A 5M: head page ~a after ~a: first ~a median ~a max ~a" lim cur (car r) (cadr r) (caddr r)))))
                      (list 0 2500000 (- 5000000 lim))))
          '(100 500))
(close-database! db)

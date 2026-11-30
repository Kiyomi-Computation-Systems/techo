#!r6rs
;; Spike 8, items 3 and 5: what change rows cost on disk, by dbstat (3.53.1).
;;   bytes.sps PATH
(import (rnrs) (only (chezscheme) format) (chez-sqlite3) (s8))
(define p (cadr (command-line)))
(define db (open-database p 'read-only))
(define (q sql . ps) (apply query db sql ps))
(show "file " p ": page_size " (vector-ref (query-row db "PRAGMA page_size") 0)
      " page_count " (vector-ref (query-row db "PRAGMA page_count") 0)
      " freelist " (vector-ref (query-row db "PRAGMA freelist_count") 0))
(define rows (vector-ref (query-row db "SELECT count(*) FROM changes") 0))
(show "change rows " rows)
(for-each (lambda (r) (show (format "  ~22a pages ~8a bytes ~11a payload ~11a unused ~10a per row ~a"
                                    (vector-ref r 0) (vector-ref r 1) (vector-ref r 2) (vector-ref r 3) (vector-ref r 4)
                                    (if (> rows 0) (/ (round (* 10.0 (/ (vector-ref r 2) rows))) 10) 0))))
          (q "SELECT name, count(*), sum(pgsize), sum(payload), sum(unused) FROM dbstat WHERE name LIKE 'changes%' OR name = 'nodes' OR name LIKE 'nodes_%' OR name = 'revisions' GROUP BY name ORDER BY name"))
(show "leaf pages of changes: " (q "SELECT count(*), sum(ncell), avg(unused) FROM dbstat WHERE name = 'changes' AND pagetype = 'leaf'"))
(show "interior pages of changes: " (q "SELECT count(*), sum(ncell) FROM dbstat WHERE name = 'changes' AND pagetype = 'internal'"))
(show "average payload of a row: " (q "SELECT avg(length(owner) + 8 + length(node) + 8 + length(op) + 8) FROM changes LIMIT 1"))
(show "ops: " (q "SELECT op, count(*) FROM changes GROUP BY op ORDER BY 2 DESC"))
(close-database! db)

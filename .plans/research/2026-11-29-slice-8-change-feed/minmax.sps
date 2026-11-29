#!r6rs
;; Spike 8: min and max of an owner's seq, in one statement and in two, at 5M rows.
(import (rnrs) (chez-sqlite3) (techo db) (s8))
(define db (open-techo-db (cadr (command-line)) 'read-only))
(define A (make-id 1 0))
(show "SQLite " (vector-ref (query-row db "SELECT sqlite_version()") 0))
(for-each (lambda (sql) (show "  " (run-n 5 (lambda () (query-row db sql A))) "  " sql))
          '("SELECT coalesce(min(seq), 0), coalesce(max(seq), 0) FROM changes WHERE owner = ?"
            "SELECT coalesce(min(seq), 0) FROM changes WHERE owner = ?"
            "SELECT coalesce(max(seq), 0) FROM changes WHERE owner = ?"
            "SELECT (SELECT min(seq) FROM changes WHERE owner = ?1), (SELECT max(seq) FROM changes WHERE owner = ?1)"))
(close-database! db)

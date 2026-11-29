#!r6rs
;; Spike 7c: what a match excerpt costs by body size, snippet against highlight.
(import (rnrs) (rv) (chez-sqlite3))
(define p (cadr (command-line)))
(clean! p)
(define db (open-database p))
(execute! db "CREATE VIRTUAL TABLE f USING fts5(body)")
(show "sqlite " (vector-ref (query-row db "SELECT sqlite_version()") 0))
(for-each
 (lambda (n)
   (execute! db "DELETE FROM f")
   (execute! db "INSERT INTO f VALUES (?)" (rep "a" n))
   (show (* 2 n) " bytes: snippet "
         (car (ms (query db "SELECT snippet(f, 0, '', '', '…', 24) FROM f WHERE f MATCH 'a'")))
         " ms, highlight "
         (car (ms (query db "SELECT length(highlight(f, 0, '[', ']')) FROM f WHERE f MATCH 'a'")))
         " ms, substr(highlight) "
         (car (ms (query db "SELECT substr(highlight(f, 0, '[', ']'), 1, 240) FROM f WHERE f MATCH 'a'")))
         " ms"))
 '(500 1000 2000 4000 8000 16000 32700))
(close-database! db)

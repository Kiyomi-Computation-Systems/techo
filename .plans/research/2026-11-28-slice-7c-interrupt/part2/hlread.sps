#!r6rs
;; Spike 7c item 7: what highlight reads on an external-content table. The
;; statement trace lists every statement FTS5 runs inside the search, for
;; today's excerpt and for highlight's.
(import (rnrs) (sp) (ext) (hl) (chez-sqlite3) (techo search) (techo doorway))
(define p (cadr (command-line)))
(define A (make-id 1 0))
(define b (open-r-ext p))
(define (page cap)
  (R b (lambda (tx) (length (run-search tx (hl-search-sql cap) A (match-text (hex A) (parse-query "lorem")) 101)))))
(show "sqlite " (sqlite-version))
(page 65536) (page 0)
(show "-- today's excerpt (cap 0: highlight never called), rows " (begin (spike-log 1) (let ((n (page 0))) (spike-log 0) n)))
(show "-- highlight excerpt, rows " (begin (spike-log 1) (let ((n (page 65536))) (spike-log 0) n)))

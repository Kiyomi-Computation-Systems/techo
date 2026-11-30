#!r6rs
;; Spike 8, item 3: the feed's reads at size, on build/spike-8/data/feed.db.
;; Each statement: its plan, then 20 runs on one read-only connection opened
;; with the server's settings (open-techo-db): the first, the median, the max.
;;   measure.sps PATH [coalesced]
(import (rnrs) (only (chezscheme) format) (chez-sqlite3) (techo db) (s8))
(define args (cdr (command-line)))
(define p (car args))
(define extra (and (> (length args) 1) (string->symbol (cadr args))))
(define db (open-techo-db p 'read-only))
(define A (make-id 1 0)) (define B (make-id 2 0)) (define C (make-id 3 0))
(show "sqlite " (vector-ref (query-row db "SELECT sqlite_version()") 0))
(define (count-of o) (vector-ref (query-row db "SELECT coalesce(max(seq), 0) FROM changes WHERE owner = ?" o) 0))
(define owners (list (list "B 10k" B (count-of B)) (list "C 1M" C (count-of C)) (list "A 5M" A (count-of A))))
(define (plan sql . params)
  (map (lambda (r) (vector-ref r 3)) (apply query db (string-append "EXPLAIN QUERY PLAN " sql) params)))
(define (bench label sql . params)
  (let ((r (run-n 20 (lambda () (length (apply query db sql params))))))
    (show (format "  ~38a rows ~5a first ~8a median ~8a max ~8a" label (list-ref r 3) (car r) (cadr r) (caddr r)))))
(define latest "SELECT coalesce(max(seq), 0) FROM changes WHERE owner = ?")
(define page "SELECT seq, node, revision, op, created FROM changes WHERE owner = ? AND seq > ? ORDER BY seq LIMIT ?")
(define page-join (string-append
  "SELECT c.seq, c.node, c.revision, c.op, c.created, n.state, n.parent, n.revision"
  " FROM changes c CROSS JOIN nodes n WHERE c.owner = ? AND c.seq > ? AND n.id = c.node AND n.owner = c.owner"
  " ORDER BY c.seq LIMIT ?"))
(define page-join-free (string-append
  "SELECT c.seq, c.node, c.revision, c.op, c.created, n.state, n.parent, n.revision"
  " FROM changes c JOIN nodes n ON n.id = c.node AND n.owner = c.owner WHERE c.owner = ? AND c.seq > ?"
  " ORDER BY c.seq LIMIT ?"))
(define coalesced (string-append
  "SELECT c.seq, c.node, c.revision, c.op FROM changes c WHERE c.owner = ? AND c.seq > ?"
  " AND NOT EXISTS (SELECT 1 FROM changes d WHERE d.owner = c.owner AND d.node = c.node AND d.seq > c.seq)"
  " ORDER BY c.seq LIMIT ?"))
(show "plans:")
(show "  latest:        " (plan latest A))
(show "  page:          " (plan page A 0 100))
(show "  page+nodes:    " (plan page-join A 0 100))
(show "  page+nodes (JOIN, unforced): " (plan page-join-free A 0 100))
(show "  coalesced:     " (plan coalesced A 0 100))
(for-each
 (lambda (o)
   (let* ((label (car o)) (owner (cadr o)) (n (caddr o)))
     (show label ": " n " rows")
     (bench "latest cursor" latest owner)
     (for-each (lambda (lim)
                 (for-each (lambda (at)
                             (let ((cur (case at ((start) 0) ((middle) (div n 2)) ((end) (- n lim)) ((past) n))))
                               (bench (format "page ~a after ~a (~a)" lim at cur) page owner cur lim)
                               (bench (format "page ~a +nodes after ~a" lim at) page-join owner cur lim)))
                           '(start middle end past)))
               '(100 500))
     (when (eq? extra 'coalesced)
       (for-each (lambda (at)
                   (let ((cur (case at ((start) 0) ((middle) (div n 2)) ((end) (- n 100)))))
                     (bench (format "coalesced 100 after ~a" at) coalesced owner cur 100)))
                 '(start middle end)))))
 owners)
(close-database! db)

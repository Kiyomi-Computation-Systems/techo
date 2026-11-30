#!r6rs
;; Spike 8, item 6: what a migration adding a link's target and type to `changes` costs,
;; on a COPY of feed.db (6M rows), as a migration's statements, with foreign keys off.
(import (rnrs) (chez-sqlite3) (techo db) (techo node-store) (s8))
(define p (cadr (command-line)))
(define db (open-database p 'read-write))
(execute! db "PRAGMA foreign_keys = OFF")
(define (pages) (vector-ref (query-row db "PRAGMA page_count") 0))
(define before (pages))
(execute! db "BEGIN IMMEDIATE")
(show "ADD COLUMN target BLOB with a CHECK: "
      (car (tms (execute! db "ALTER TABLE changes ADD COLUMN target BLOB CHECK (target IS NULL OR length(target) = 16)"))) " ms")
(show "ADD COLUMN type TEXT: " (car (tms (execute! db "ALTER TABLE changes ADD COLUMN type TEXT"))) " ms")
(execute! db "COMMIT")
(show "pages before " before " after " (pages))
(show "a check on old rows still holds: " (query-row db "SELECT count(*) FROM changes WHERE target IS NOT NULL"))
;; new rows: a link row with its target and type, and a plain row with both NULL
(define A (make-id 1 0))
(execute! db "BEGIN IMMEDIATE")
(let ((b (pages)))
  (call-with-statement db "INSERT INTO changes(owner, seq, node, revision, op, created, target, type) SELECT ?, coalesce(max(seq), 0) + 1, ?, 3, 'link', 1, ?, 'mentions' FROM changes WHERE owner = ?"
    (lambda (st) (do ((k 0 (+ k 1))) ((= k 5000)) (bind-all! st A (make-id 1 (+ 1 k)) (make-id 1 (+ 2 k)) A) (step! st) (reset! st))))
  (show "5,000 link rows with target and type: " (- (pages) b) " pages"))
(execute! db "ROLLBACK")
(execute! db "BEGIN IMMEDIATE")
(let ((b (pages)))
  (call-with-statement db (cdr (assq 'insert-change node-store-statements))
    (lambda (st) (do ((k 0 (+ k 1))) ((= k 5000)) (bind-all! st A (make-id 1 (+ 1 k)) 3 "update" 1 A) (step! st) (reset! st))))
  (show "5,000 rows by today's insert-change, the new columns NULL: " (- (pages) b) " pages"))
(execute! db "ROLLBACK")
(close-database! db)

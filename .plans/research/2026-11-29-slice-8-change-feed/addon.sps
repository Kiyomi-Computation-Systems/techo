#!r6rs
;; Spike 8, item 3: what change rows add to a tag rename step of 500 nodes
;; and to a bulk move of 1,000 children, on feed.db's account A (5M rows),
;; each in a write job of the doorway's own shell that raises at its end,
;; so the job rolls back and the file is left as it was.
;;   addon.sps PATH
(import (rnrs) (only (chezscheme) format) (chez-sqlite3)
        (techo db) (techo migrations) (techo doorway) (techo transaction) (techo node-store) (s8))
(define p (cadr (command-line)))
(define b (doorway-set-up p 'read-write migrations))
(define (W job)
  (let-values (((s c) (write-start (latest-version migrations))))
    (run-job! write-step s (make-job-shell b) job)))
;; once : (Tx -> A) -> A   the job's answer, rolled back
(define (once job)
  (guard (e ((and (pair? e) (eq? (car e) 'answer)) (cdr e)))
    (W (lambda (tx) (raise (cons 'answer (job tx)))))))
(define (stmt name) (cdr (assq name node-store-statements)))
(define A (make-id 1 0)) (define Bo (make-id 2 0))
(define folder (make-id 1 999999))
(define now 1795600000000)
(define (median-of n job) (let loop ((i 0) (ts '())) (if (= i n) (list (median ts) (apply min ts) (apply max ts)) (loop (+ i 1) (cons (once job) ts)))))
(show "SQLite " (once (lambda (tx) (vector-ref (tx-query-row tx "SELECT sqlite_version()") 0))))
(show "A's rows " (once (lambda (tx) (vector-ref (tx-query-row tx "SELECT max(seq) FROM changes WHERE owner = ?" A) 0))))
;; 1. a rename step, as the route runs it: tag t7 (4,000 carriers), cap 500, budget 1 MiB
(show "rename step t7 -> t7x (median min max ms, of 5): "
      (median-of 5 (lambda (tx) (let ((r (tms (rename-tag! tx A "t7" "t7x" 500 1048576 now)))) (car r)))))
(show "  nodes it touched: " (once (lambda (tx) (rename-tag! tx A "t7" "t7x" 500 1048576 now))))
;; 2. the step's change rows alone: retag-pick, then retag-changes, timed
(show "  its change rows alone (retag-changes, 500 rows): "
      (median-of 5 (lambda (tx)
                     (let* ((last (tx-query-row tx (stmt 'retag-pick) A "t7" 500 A 1048576)) (upto (vector-ref last 0)))
                       (car (tms (tx-execute! tx (stmt 'retag-changes) A A now A "t7" upto A)))))))
;; 3. a bulk move: 1,000 notes put under the folder first, then the route's loop
(define (thousand tx)
  (map (lambda (r) (vector-ref r 0))
       (tx-query tx "SELECT id FROM nodes WHERE owner = ? AND kind = 'note' AND state = 'active' ORDER BY id LIMIT 1000" A)))
(define (into-folder! tx ids)
  (for-each (lambda (id) (tx-execute! tx "UPDATE nodes SET parent = ? WHERE owner = ? AND id = ?" folder A id)) ids))
(show "bulk move of 1,000 children (children-heads + move-node! each): "
      (median-of 5 (lambda (tx)
                     (into-folder! tx (thousand tx))
                     (car (tms (let ((heads (children-heads tx A folder 'any 1000)))
                                 (for-each (lambda (h) (move-node! tx (car h) A (cdr h) #f now)) heads)
                                 (length heads)))))))
(show "  its 1,000 change rows alone (insert-change!): "
      (median-of 5 (lambda (tx)
                     (let ((ids (thousand tx)))
                       (car (tms (for-each (lambda (id) (tx-execute! tx (stmt 'insert-change) A id 2 "move" now A)) ids)))))))
(show "  the same 1,000 on account B (10k rows): "
      (median-of 5 (lambda (tx)
                     (let ((ids (thousand tx)))
                       (car (tms (for-each (lambda (id) (tx-execute! tx (stmt 'insert-change) Bo id 2 "move" now Bo)) ids)))))))
;; 4. one update, whole, against its change row
(define one (make-id 1 12345))
(show "one replace (write-node!), median of 21: "
      (median-of 21 (lambda (tx) (let ((h (node-head tx A one)))
                                   (car (tms (write-node! tx one A (car h) "t" "a body of a few words" "text/plain" "{}" 'keep "update" now)))))))
(show "  its change row alone (insert-change), median of 21: "
      (median-of 21 (lambda (tx) (car (tms (tx-execute! tx (stmt 'insert-change) A one 9 "update" now A))))))
(doorway-tear-down b)
;; 5. bytes: 500 change rows appended to A's range, by page_count, rolled back (raw connection)
(define db (open-techo-db p 'read-write))
(define (pages) (vector-ref (query-row db "PRAGMA page_count") 0))
(execute! db "BEGIN IMMEDIATE")
(let ((before (pages)))
  (call-with-statement db (stmt 'insert-change)
    (lambda (st) (do ((k 0 (+ k 1))) ((= k 500)) (bind-all! st A (make-id 1 (+ 1 k)) 7 "tags" now A) (step! st) (reset! st))))
  (show "500 change rows on A grew the file by " (- (pages) before) " pages of 4096"))
(execute! db "ROLLBACK")
(close-database! db)

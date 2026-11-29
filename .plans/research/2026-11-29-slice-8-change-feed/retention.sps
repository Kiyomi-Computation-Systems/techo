#!r6rs
;; Spike 8, item 5: what trimming change rows would look like. On a COPY.
;;   retention.sps PATH
(import (rnrs) (only (chezscheme) format) (chez-sqlite3) (techo db) (techo node-store) (s8))
(define p (cadr (command-line)))
(define db (open-techo-db p 'read-write))
(define (stmt name) (cdr (assq name node-store-statements)))
(define A (make-id 1 0)) (define B (make-id 2 0))
(execute! db "DROP INDEX IF EXISTS changes_node")
(define (q1 sql . ps) (vector-ref (apply query-row db sql ps) 0))
(define page "SELECT seq FROM changes WHERE owner = ? AND seq > ? ORDER BY seq LIMIT ?")
(define (first-seq o c) (let ((r (query db page o c 1))) (if (null? r) 'empty (vector-ref (car r) 0))))
;; 1. a trimmed-away cursor, and the three answers the server could give, from min and max alone
(define (verdict o c)
  (let ((lo (q1 "SELECT coalesce(min(seq), 0) FROM changes WHERE owner = ?" o))
        (hi (q1 "SELECT coalesce(max(seq), 0) FROM changes WHERE owner = ?" o)))
    (cond ((> c hi) 'ahead) ((< c (- lo 1)) 'expired) ((= c hi) 'caught-up) (else 'page))))
(show "B before any trim: min " (q1 "SELECT min(seq) FROM changes WHERE owner = ?" B) " max " (q1 "SELECT max(seq) FROM changes WHERE owner = ?" B))
(execute! db "BEGIN IMMEDIATE")
(execute! db "DELETE FROM changes WHERE owner = ? AND seq <= 4000" B)
(show "B with rows 1..4000 trimmed:")
(for-each (lambda (c) (show (format "  cursor ~5a first row after it ~6a verdict ~a" c (first-seq B c) (verdict B c))))
          '(0 3999 4000 7000 10000 12000))
;; 2. every row of an owner trimmed: the next change takes seq 1 again
(execute! db "DELETE FROM changes WHERE owner = ?" B)
(execute! db (stmt 'insert-change) B (make-id 2 1) 9 "update" 1 B)
(show "B with every row trimmed, then one change: its seq is " (q1 "SELECT max(seq) FROM changes WHERE owner = ?" B)
      "; a client at cursor 10000 now reads " (first-seq B 10000) " (verdict " (verdict B 10000) ")")
(execute! db "ROLLBACK")
;; 2b. a restore from an older backup, then new writes past the client's cursor: the bare seq
;; cannot see it; a cursor that also carries its row's `created` can
(execute! db "BEGIN IMMEDIATE")
(let ((seen (q1 "SELECT created FROM changes WHERE owner = ? AND seq = 9000" B)))
  (execute! db "DELETE FROM changes WHERE owner = ? AND seq > 5000" B)          ; the backup's state
  (do ((k 1 (+ k 1))) ((> k 5000))                                                ; new writes after the restore
    (execute! db (stmt 'insert-change) B (make-id 2 (+ 1 (mod k 1000))) 50 "update" (+ 1900000000000 k) B))
  (show "restored to seq 5000, then 5000 new changes; a client that had read to 9000:")
  (show "  bare cursor 9000: first row after it " (first-seq B 9000) ", verdict " (verdict B 9000)
        ": rows 5001..9000 of the new history are never sent")
  (show "  cursor (9000, created " seen "): the row at 9000 now has created "
        (q1 "SELECT created FROM changes WHERE owner = ? AND seq = 9000" B) ": "
        (if (= seen (q1 "SELECT created FROM changes WHERE owner = ? AND seq = 9000" B)) "same, not seen" "differs, so the server can refuse it")))
(execute! db "ROLLBACK")
;; 3. the cost of a trim, in steps of 100,000 rows of A, on the server's settings (secure_delete, WAL)
(define (wal) (fsize (string-append p "-wal")))
(do ((k 1 (+ k 1))) ((> k 5))
  (let ((t (tms (begin (execute! db "BEGIN IMMEDIATE")
                       (execute! db "DELETE FROM changes WHERE owner = ? AND seq <= ?" A (* k 100000))
                       (execute! db "COMMIT")))))
    (show (format "  trim A's rows up to ~a: ~a ms, -wal ~a bytes" (* k 100000) (car t) (wal)))))
(let ((t (tms (begin (execute! db "BEGIN IMMEDIATE")
                     (execute! db "DELETE FROM changes WHERE owner = ? AND seq <= ?" A 1500000)
                     (execute! db "COMMIT")))))
  (show (format "  trim A's next 1,000,000 rows in one transaction: ~a ms, -wal ~a bytes" (car t) (wal))))
(show "freelist pages after: " (q1 "PRAGMA freelist_count") " (the file does not shrink)")
(close-database! db)

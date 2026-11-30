#!r6rs
;; Spike 9a item 7: the cost of reading a one-row counter table in the feed's
;; own read job, against the feed's statements (changes-newest, change-at,
;; changes-page of 100, the store's code). The job runs by the doorway's
;; read table (run-job!, read-step) on a read-only connection doorway-set-up
;; made, as a server's reader does.
;;   feedcost.sps DB RUNS
(import (rnrs) (only (chezscheme) format)
        (chez-sqlite3) (techo migrations) (techo transaction)
        (only (techo doorway) doorway-set-up doorway-tear-down run-job! make-job-shell tx-query-row)
        (only (techo node-store) changes-newest change-at changes-page)
        (s9))
(define p (cadr (command-line)))
(define runs (string->number (caddr (command-line))))
(define (make-id tag k)
  (let ((b (make-bytevector 16 0)))
    (bytevector-u8-set! b 0 #x01) (bytevector-u8-set! b 1 #x9a) (bytevector-u8-set! b 2 tag)
    (bytevector-u8-set! b 6 #x70) (bytevector-u8-set! b 8 #x80)
    (bytevector-u32-set! b 12 k (endianness big)) b))
(define A (make-id 1 0))
(define b (doorway-set-up p 'read-only migrations))
(define (job! work)
  (let-values (((state command) (read-start (latest-version migrations))))
    (run-job! read-step state (make-job-shell b) work)))
;; one job: (counter-us feed-us counter rows)
(define (feed-job with-counter? after)
  (lambda (tx)
    (let* ((t0 (now-us))
           (c (and with-counter? (vector-ref (tx-query-row tx "SELECT n FROM restores WHERE id = 1") 0)))
           (t1 (now-us))
           (newest (changes-newest tx A))
           (at (change-at tx A after))
           (page (changes-page tx A after 100))
           (t2 (now-us)))
      (list (- t1 t0) (- t2 t1) c (length page)))))
(show "sqlite " (let ((db (open-database ":memory:" 'read-write))) (let ((v (vector-ref (query-row db "SELECT sqlite_version()") 0))) (close-database! db) v)))
(for-each
 (lambda (after)
   (let loop ((i 0) (cs '()) (fs '()) (fs0 '()) (last #f))
     (if (< i runs)
         (let ((r (job! (feed-job #t after))) (r0 (job! (feed-job #f after))))
           (loop (+ i 1) (cons (car r) cs) (cons (cadr r) fs) (cons (cadr r0) fs0) r))
         (show (format "after ~a: counter read median ~a us (max ~a); feed statements median ~a us with the counter job, ~a us without; counter ~a, rows ~a"
                       after (median cs) (apply max cs) (median fs) (median fs0) (caddr last) (cadddr last))))))
 '(1 2500000 4999900))
;; the counter alone, 1000 times in one job, for resolution
(let ((r (job! (lambda (tx) (let ((t0 (now-us))) (do ((i 0 (+ i 1))) ((= i 1000)) (tx-query-row tx "SELECT n FROM restores WHERE id = 1")) (- (now-us) t0))))))
  (show "1000 counter reads in one job: " r " us, " (/ r 1000.0) " us each"))
(doorway-tear-down b)

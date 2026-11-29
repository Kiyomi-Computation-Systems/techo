#!r6rs
;; Spike 8, item 2: ordering and visibility of change rows on the doorway's
;; real workers (one writer thread, READERS reader threads, a real file in
;; WAL), each call the handler of one request in the server's test host.
;;   order.sps READERS WRITE-CLIENTS WRITES-EACH READ-CLIENTS PAIRS-EACH SEED
;; (a) every write job answers the seqs it took and a writer-side job index:
;;     seq order must equal job (= commit) order, contiguous; every read
;;     sees max(seq) = count(*) (no gap), and a read submitted after another
;;     returned (or after a write returned) never sees a lower max.
;; (b) a cursor read R1, then, after it returned, a check read R2 of the
;;     same handler: R2 must see every change <= R1's cursor, every node
;;     those rows name at a revision >= the row's, and every created node.
(import (rnrs)
        (only (chezscheme) format get-thread-id random random-seed real-time list-sort
              sleep make-time mkdir file-directory?)
        (chez-sqlite3)
        (circuit)
        (only (circuit http-server) circuit->handler)
        (http-server testing)
        (techo db) (techo migrations) (techo doorway)
        (only (techo store) insert-account!)
        (techo node-store))

(define args (cdr (command-line)))
(define (arg i) (string->number (list-ref args i)))
(define mutant (if (> (length args) 6) (string->symbol (list-ref args 6)) 'none))
(define readers (arg 0)) (define write-clients (arg 1)) (define writes-each (arg 2))
(define read-clients (arg 3)) (define pairs-each (arg 4)) (random-seed (arg 5))

(define dir "build/spike-8/order")
(unless (file-directory? dir) (mkdir dir))
(define p (string-append dir "/o.db"))
(for-each (lambda (s) (when (file-exists? (string-append p s)) (delete-file (string-append p s)))) '("" "-wal" "-shm"))
(migrate! p migrations)

(define A (make-bytevector 16 #xA1))
(define (mk-id k) (let ((b (make-bytevector 16 0)))
                    (bytevector-u8-set! b 0 #x01) (bytevector-u8-set! b 6 #x70) (bytevector-u8-set! b 8 #x80)
                    (bytevector-u32-set! b 12 k (endianness big)) b))
(define seed-n 200)
(let ((db (open-techo-db p 'read-write)))
  (execute! db "BEGIN IMMEDIATE")
  (execute! db "INSERT INTO accounts VALUES (?, 'alice', 'a@x', 'h', 1)" A)
  (execute! db "COMMIT")
  (close-database! db))
;; seed through the store, so every node has its change row
(define d (make-doorway p readers migrations 256 256))
(doorway-open-writer! d)
(doorway-open-readers! d)

(define loop-clock 0)                       ; the loop's own event counter
(define (tick!) (set! loop-clock (+ loop-clock 1)) loop-clock)
(define writer-index 0)                     ; touched on the writer thread only
(define next-id 100000)                     ; writer thread only

(define (max-seq tx) (vector-ref (tx-query-row tx "SELECT coalesce(max(seq), 0) FROM changes WHERE owner = ?" A) 0))

;; a write job of kind K on node index I: answers (index first last thread)
(define (write-job k i)
  (lambda (tx)
    (let ((before (max-seq tx)) (now 1000))
      (case k
        ((seed) (insert-node! tx (mk-id i) A "note" "t" "b" "text/plain" "{}" #f '("a") now))
        ((create) (set! next-id (+ next-id 1))
                  (insert-node! tx (mk-id next-id) A "note" "t" "b" "text/plain" "{}" #f '() now)
                  ;; mutant gap: a row two past the max, so a reader sees a hole
                  (when (eq? mutant 'gap)
                    (tx-execute! tx "INSERT INTO changes VALUES (?, ?, ?, 1, 'x', 1)" A (+ (max-seq tx) 2) (mk-id next-id))))
        ((update) (let ((h (node-head tx A (mk-id i))))
                    (write-node! tx (mk-id i) A (car h) "t2" "b2" "text/plain" "{}" 'keep "update" now)))
        ((state) (let ((h (node-head tx A (mk-id i))))
                   (set-node-state! tx (mk-id i) A (car h) (if (string=? (caddr h) "active") "archived" "active")
                                    (if (string=? (caddr h) "active") "archive" "unarchive") now)))
        ((retag) (if (> (car (rename-tag! tx A "a" "b" 500 100000000 now)) 0)
                     #t
                     (rename-tag! tx A "b" "a" 500 100000000 now))))
      (set! writer-index (+ writer-index 1))
      (list writer-index (+ before 1) (max-seq tx) (get-thread-id)))))

(define cursor-job
  (lambda (tx)
    (let ((r (tx-query-row tx "SELECT coalesce(max(seq), 0), count(*) FROM changes WHERE owner = ?" A)))
      (list (+ (vector-ref r 0) (if (eq? mutant 'stale) 1 0)) (vector-ref r 1) (get-thread-id)))))

(define (check-job m)
  (lambda (tx)
    (list (max-seq tx)
          (vector-ref (tx-query-row tx "SELECT count(*) FROM changes WHERE owner = ? AND seq <= ?" A m) 0)
          (vector-ref (tx-query-row tx (string-append
            "SELECT count(*) FROM changes c CROSS JOIN nodes n WHERE c.owner = ? AND c.seq <= ?"
            " AND n.id = c.node AND n.revision < c.revision") A m) 0)
          (vector-ref (tx-query-row tx (string-append
            "SELECT count(*) FROM changes c WHERE c.owner = ? AND c.seq <= ? AND c.op = 'create'"
            " AND NOT EXISTS (SELECT 1 FROM nodes n WHERE n.owner = c.owner AND n.id = c.node)") A m) 0)
          (get-thread-id))))

;; the host: request K runs thunk K
(define thunks (make-vector (+ write-clients read-clients 1) #f))
(define done (make-vector (+ write-clients read-clients 1) #f))
(define (app req)
  (let ((k (string->number (substring (req-path req) 1 (string-length (req-path req))))))
    (vector-set! done k (guard (e (#t (list 'raised (if (condition? e) (condition-message e) e)))) ((vector-ref thunks k))))
    (make-res 200 '() "ok")))
(define host (make-test-host (circuit->handler app (lambda (n) #f)) (lambda (n) #f)))
(define (start! k thunk)
  (vector-set! thunks k thunk)
  (let ((c (test-host-connect! host)))
    (test-client-send! c (string->utf8 (string-append "GET /" (number->string k) " HTTP/1.1\r\nHost: x\r\n\r\n")))
    c))
(define (settle! ks)
  (let loop ()
    (test-host-advance! host 0)
    (unless (for-all (lambda (k) (vector-ref done k)) ks)
      (sleep (make-time 'time-duration 200000 0))
      (loop))))

;; seed
(start! 0 (lambda () (do ((i 1 (+ i 1))) ((> i seed-n) 'ok) (db-write d (write-job 'seed i)))))
(settle! '(0))
(display (format "seeded: ~a~%" (vector-ref done 0)))

(define writes '())   ; (submit return index first last thread)
(define reads '())    ; (submit return max count thread)
(define pairs '())    ; (m r1-thread max2 count-le-m stale missing r2-thread)
(define raised 0)

(define (pick-kind)
  (let ((r (random 100)))
    (cond ((< r 40) 'update) ((< r 70) 'create) ((< r 90) 'state) (else 'retag))))

(define t0 (real-time))
(do ((w 1 (+ w 1))) ((> w write-clients))
  (start! w (lambda ()
              (do ((j 0 (+ j 1))) ((= j writes-each) 'ok)
                (let* ((k (pick-kind)) (i (+ 1 (random seed-n))) (sub (tick!))
                       (r (guard (e (#t (set! raised (+ raised 1)) #f)) (db-write d (write-job k i)))))
                  (when r (set! writes (cons (cons* sub (tick!) r) writes))))))))
(do ((q 1 (+ q 1))) ((> q read-clients))
  (start! (+ write-clients q)
          (lambda ()
            (do ((j 0 (+ j 1))) ((= j pairs-each) 'ok)
              (let* ((sub (tick!)) (r1 (db-read d cursor-job)) (ret (tick!)))
                (set! reads (cons (cons* sub ret r1) reads))
                (let* ((sub2 (tick!)) (r2 (db-read d (check-job (car r1)))) (ret2 (tick!)))
                  (set! reads (cons (list sub2 ret2 (car r2) #f (list-ref r2 4)) reads))
                  (set! pairs (cons (cons* (car r1) (caddr r1) r2) pairs))))))))
(define ks (let loop ((k (+ write-clients read-clients)) (acc '())) (if (= k 0) acc (loop (- k 1) (cons k acc)))))
(settle! ks)
(define elapsed (- (real-time) t0))
(for-each (lambda (k) (unless (eq? (vector-ref done k) 'ok) (display (format "client ~a: ~a~%" k (vector-ref done k))))) ks)

;; (a) seq order = commit (writer job) order, contiguous
(define by-index (list-sort (lambda (a b) (< (list-ref a 2) (list-ref b 2))) writes))
(define order-faults
  (let loop ((ws by-index) (prev-last #f) (faults 0))
    (if (null? ws) faults
        (let* ((w (car ws)) (first (list-ref w 3)) (last (list-ref w 4)))
          (loop (cdr ws) last
                (if (and prev-last (not (= first (+ prev-last 1)))) (+ faults 1) faults))))))
(define gap-reads (length (filter (lambda (r) (and (list-ref r 3) (not (= (list-ref r 2) (list-ref r 3))))) reads)))
;; monotonic: a read submitted after another read (or a write) returned sees at least its max
(define events
  (list-sort (lambda (a b) (< (car a) (car b)))
             (append (map (lambda (r) (list (cadr r) 'ret (list-ref r 2))) reads)
                     (map (lambda (w) (list (cadr w) 'ret (list-ref w 4))) writes)
                     (map (lambda (r) (list (car r) 'sub (list-ref r 2))) reads))))
(define mono-faults
  (let loop ((es events) (hi 0) (faults 0) (checked 0))
    (if (null? es) (list faults checked)
        (let ((e (car es)))
          (if (eq? (cadr e) 'ret)
              (loop (cdr es) (max hi (caddr e)) faults checked)
              (loop (cdr es) hi (if (< (caddr e) hi) (+ faults 1) faults) (+ checked 1)))))))
;; (b)
(define (pf pred) (length (filter pred pairs)))
(display (format "readers ~a, write clients ~a x ~a, read clients ~a x ~a pairs, ~a ms~%"
                 readers write-clients writes-each read-clients pairs-each elapsed))
(display (format "writes answered ~a (raised ~a); change rows ~a; writer threads seen ~a~%"
                 (length writes) raised (apply max (map (lambda (w) (list-ref w 4)) writes))
                 (length (let loop ((ts (map (lambda (w) (list-ref w 5)) writes)) (acc '()))
                           (if (null? ts) acc (loop (cdr ts) (if (memv (car ts) acc) acc (cons (car ts) acc))))))))
(display (format "(a) write jobs whose first seq is not the last job's last + 1: ~a of ~a~%" order-faults (length writes)))
(display (format "(a) reads that saw max(seq) <> count(*): ~a of ~a~%" gap-reads (length (filter (lambda (r) (list-ref r 3)) reads))))
(display (format "(a) reads that saw a lower max than one already returned: ~a of ~a~%" (car mono-faults) (cadr mono-faults)))
(display (format "(b) pairs ~a; R2 on another reader thread than R1: ~a~%" (length pairs) (pf (lambda (x) (not (= (cadr x) (list-ref x 6)))))))
(display (format "(b) R2 max < cursor: ~a; R2 rows <= cursor <> cursor: ~a; nodes behind a row <= cursor: ~a; created nodes missing: ~a~%"
                 (pf (lambda (x) (< (list-ref x 2) (car x))))
                 (pf (lambda (x) (not (= (list-ref x 3) (car x)))))
                 (pf (lambda (x) (> (list-ref x 4) 0)))
                 (pf (lambda (x) (> (list-ref x 5) 0)))))
(display (format "(b) R2 saw more than the cursor (writes landed between): ~a~%" (pf (lambda (x) (> (list-ref x 2) (car x))))))
(doorway-stop-readers! d)
(doorway-stop-writer! d)

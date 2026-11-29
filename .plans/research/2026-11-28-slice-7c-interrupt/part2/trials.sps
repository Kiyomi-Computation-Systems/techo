#!r6rs
;; Spike 7c item 4 b, c, d: lost interrupts and wrong-job hits.
;;   trials.sps DB VARIANT JOB N THREADS [SEED]
;; VARIANT: the prototype's (sketch fixed watchdog fixed-watchdog bug-keep-db
;; bug-no-mutex). JOB: search-light ("baaa", 101 rows: one statement then 101
;; tag reads), search-scan ("baaa" trashed: one statement over the word's
;; doclist), search-prefix ("ba*", 101 rows), short (500 one-row reads).
;; Each of THREADS readers (its own connection) runs N/THREADS pairs, back to
;; back: a job cancelled at a random offset in [0, 1.25 T] (T its mean
;; length), then a control job nobody cancels. A cancel is exactly what
;; db-read's handler runs (read-cell-cancel!), made from a thread of its own.
;; A control job that sees any interrupt is a wrong-job hit.
(import (rnrs) (only (chezscheme) box unbox set-box! fork-thread thread-join random random-seed format
                     make-mutex with-mutex make-hashtable equal-hash list-sort iota)
        (sp) (chez-sqlite3) (techo doorway) (techo migrations) (techo transaction)
        (techo node-store) (techo search) (only (techo store) key-by-hash account-by-id)
        (only (chez-sodium) blake2b))
(define args (cdr (command-line)))
(define p (list-ref args 0))
(define variant (string->symbol (list-ref args 1)))
(define job-kind (string->symbol (list-ref args 2)))
(define n (string->number (list-ref args 3)))
(define k-threads (string->number (list-ref args 4)))
(define seed (if (> (length args) 5) (string->number (list-ref args 5)) 1))
(random-seed seed)
(proto-set! 'variant variant)
(proto-set! 'bug-delay-ms 2)
(define latest (latest-version migrations))
(define A (make-id 1 0))
(define hash (blake2b (string->utf8 (string-downcase (key-token 1))) 32))
(define one-id (make-id 1 1234))
(define (key-check tx) (key-by-hash tx hash) (account-by-id tx A))
(define job
  (case job-kind
    ((search-light) (lambda (tx) (key-check tx) (length (search-page tx A (match-text (hex A) (list (cons 'word "baaa"))) "active" #f 'any '() #f 101))))
    ((search-scan) (lambda (tx) (key-check tx) (length (search-page tx A (match-text (hex A) (list (cons 'word "baaa"))) "trashed" #f 'any '() #f 101))))
    ((search-prefix) (lambda (tx) (key-check tx) (length (search-page tx A (match-text (hex A) (list (cons 'prefix "ba"))) "active" #f 'any '() #f 101))))
    ((short) (lambda (tx) (key-check tx)
               (let loop ((i 0)) (when (< i 500) (tx-query-row tx "SELECT revision FROM nodes WHERE owner = ? AND id = ?" A one-id) (loop (+ i 1))))
               500))
    (else (assertion-violation 'trials "no such job" job-kind))))
;; the cancel events, by cell id: was the cell running?
(define ev-mutex (make-mutex))
(define cancels (make-hashtable equal-hash equal?))
(define wakes '())
(proto-set! 'observe (lambda (ev id . rest)
                       (with-mutex ev-mutex
                         (case ev
                           ((cancel) (hashtable-set! cancels id (cadr rest)))
                           ((watchdog-done) (set! wakes (cons (car rest) wakes)))))))
;; one job run on this reader: (outcome t-start t-end saw-interrupt? closed?)
(define (run-one b cell)
  (let* ((saw #f)
         (obs (lambda (cmd raw) (when (and (memq (car raw) '(failed raised busy)) (sqlite-interrupt? (cadr raw))) (set! saw #t))))
         (t0 (now-us))
         (out (guard (e ((sqlite-interrupt? e) 'stopped)
                        ((db-cancelled? e) 'refused)
                        ((db-unavailable? e) 'unavailable)
                        (#t (list 'other (condition-message e))))
                (let-values (((s c) (read-start latest)))
                  (run-job! read-step s (make-job-shell b cell) job obs))
                'ran-to-end))
         (t1 (now-us)))
    (list out t0 t1 saw (not (unbox b)))))
;; calibrate T on a connection of the main thread
(define T
  (let ((b (open-r p)))
    (run-one b (make-read-cell))
    (let ((ts (map (lambda (i) (let ((r (run-one b (make-read-cell)))) (- (caddr r) (cadr r)))) (iota 20))))
      (doorway-tear-down b)
      (/ (apply + ts) 20.0))))
(show "sqlite " (sqlite-version) " | variant " variant " | job " job-kind " (T = " (us->ms (exact (round T))) " ms) | "
      n " cancelled trials + " n " controls on " k-threads " readers")
(define (reader i count)
  (lambda ()
    (let ((b (open-r p)) (res '()) (pending #f))
      (do ((j 0 (+ j 1))) ((= j count))
        (let* ((cell (make-read-cell))
               (offset (* T 1.25 (random 1.0)))
               (t-cancel #f)
               (base (now-us))
               (canceller (fork-thread (lambda ()
                                         (let wait () (when (< (now-us) (+ base offset)) (nap 0.02) (wait)))
                                         (set! t-cancel (now-us))
                                         (read-cell-cancel! cell 'deadline))))
               (r (run-one b cell)))
          (when (car (cddddr r)) (set-box! b (unbox (open-r p))))
          ;; the control job, right after: the late cancels land in it
          (let* ((ctl (run-one b (make-read-cell))))
            (when (car (cddddr ctl)) (set-box! b (unbox (open-r p))))
            (thread-join canceller)
            (set! res (cons (list r t-cancel (read-cell-id cell) ctl offset) res)))))
      (doorway-tear-down b)
      res)))
(define per (div n k-threads))
(define all
  (let ((ts (map (lambda (i) (let ((bx (box #f))) (cons bx (fork-thread (lambda () (set-box! bx ((reader i per)))))))) (iota k-threads))))
    (for-each (lambda (t) (thread-join (cdr t))) ts)
    (apply append (map (lambda (t) (unbox (car t))) ts))))
;; tally
(define (count pred l) (fold-left (lambda (a x) (if (pred x) (+ a 1) a)) 0 l))
(define inside (filter (lambda (x) (let ((r (car x)) (tc (cadr x))) (< tc (caddr r)))) all))
(define late (filter (lambda (x) (let ((r (car x)) (tc (cadr x))) (>= tc (caddr r)))) all))
(define (outcome x) (car (car x)))
(define (overrun x) (us->ms (- (caddr (car x)) (cadr x))))
(define (running-at-cancel? x) (with-mutex ev-mutex (hashtable-ref cancels (caddr x) 'unknown)))
(show "deadline inside the read: " (length inside) ", after it ended: " (length late))
(for-each
 (lambda (o)
   (let ((xs (filter (lambda (x) (equal? (outcome x) o)) inside)))
     (unless (null? xs)
       (show "  " o ": " (length xs) " | cell running at the cancel: " (count (lambda (x) (eq? #t (running-at-cancel? x))) xs)
             " | overrun past the deadline ms: " (summarize (map overrun xs))))))
 '(stopped refused ran-to-end unavailable))
(let ((others (filter (lambda (x) (pair? (outcome x))) inside)))
  (unless (null? others) (show "  other raises: " (length others) " e.g. " (outcome (car others)))))
(let ((rte (filter (lambda (x) (eq? (outcome x) 'ran-to-end)) inside)))
  (unless (null? rte)
    (show "  ran to its end although cancelled: by where the cancel fell (cell running at cancel?): "
          (count (lambda (x) (eq? #t (running-at-cancel? x))) rte) " running, "
          (count (lambda (x) (eq? #f (running-at-cancel? x))) rte) " not yet running/done")
    (let ((run (filter (lambda (x) (eq? #t (running-at-cancel? x))) rte))
          (wait (filter (lambda (x) (eq? #f (running-at-cancel? x))) rte)))
      (show "    overrun ms, cell running at the cancel: " (summarize (map overrun run)))
      (show "    overrun ms, cell not yet running: " (summarize (map overrun wait))))))
(show "cancelled jobs whose own run saw an interrupt: " (count (lambda (x) (cadddr (car x))) all))
(show "WRONG-JOB HITS (a control job saw an interrupt): " (count (lambda (x) (cadddr (cadddr x))) all)
      " | control outcomes not ran-to-end: " (count (lambda (x) (not (eq? (car (cadddr x)) 'ran-to-end))) all))
(show "connections closed by the read table (cancelled or control): "
      (+ (count (lambda (x) (car (cddddr (car x)))) all) (count (lambda (x) (car (cddddr (cadddr x)))) all)))
(unless (null? wakes)
  (show "watchdog: threads " (length wakes) " | wake-ups each: " (summarize wakes)))

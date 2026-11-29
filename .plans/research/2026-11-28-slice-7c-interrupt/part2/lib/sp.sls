#!r6rs
;; Spike 7c (v2) probe helpers. Not production code.
(library (sp)
  (export show ms nap now-ms now-us us->ms tms make-id hex rep clean! fresh! open-r open-w R W sqlite-ver fsize
          key-token add-key! percentile summarize)
  (import (rnrs) (only (chezscheme) real-time sleep make-time file-length format list-sort current-time time-second time-nanosecond)
          (chez-sqlite3) (only (chez-sodium) blake2b)
          (techo migrations) (techo db) (techo doorway) (techo transaction))
  (define (show . xs)
    (let ((s (call-with-string-output-port (lambda (o) (for-each (lambda (x) (display x o)) xs) (newline o)))))
      (put-string (current-output-port) s) (flush-output-port (current-output-port))))
  (define-syntax ms
    (syntax-rules () ((_ e) (let* ((t (real-time)) (v e)) (cons (- (real-time) t) v)))))
  (define (now-ms) (real-time))
  ;; now-us : -> Integer   a monotonic clock in microseconds
  (define (now-us) (let ((t (current-time 'time-monotonic))) (+ (* (time-second t) 1000000) (div (time-nanosecond t) 1000))))
  ;; us->ms : Integer -> Real   one decimal
  (define (us->ms us) (/ (round (/ us 100.0)) 10.0))
  ;; tms : like ms, in ms with one decimal, by the microsecond clock
  (define-syntax tms
    (syntax-rules () ((_ e) (let* ((t (now-us)) (v e)) (cons (us->ms (- (now-us) t)) v)))))
  (define (nap ms) (sleep (make-time 'time-duration (* (exact (round (* ms 1000))) 1000) 0)))
  (define (clean! p)
    (for-each (lambda (s) (when (file-exists? (string-append p s)) (delete-file (string-append p s))))
              '("" "-wal" "-shm")))
  (define (fresh! p) (clean! p) (migrate! p migrations) p)
  (define (open-w p) (doorway-set-up p 'read-write migrations))
  (define (open-r p) (doorway-set-up p 'read-only migrations))
  (define (W b job)
    (let-values (((s c) (write-start (latest-version migrations))))
      (run-job! write-step s (make-job-shell b) job)))
  (define (R b job)
    (let-values (((s c) (read-start (latest-version migrations))))
      (run-job! read-step s (make-job-shell b) job)))
  ;; make-id : Natural Natural -> Bytevector   a v7-shaped id, byte 2 = tag, then K
  (define (make-id tag k)
    (let ((b (make-bytevector 16 0)))
      (bytevector-u8-set! b 0 #x01) (bytevector-u8-set! b 1 #x9a) (bytevector-u8-set! b 2 tag)
      (bytevector-u8-set! b 6 #x70) (bytevector-u8-set! b 8 #x80)
      (bytevector-u32-set! b 12 k (endianness big))
      b))
  (define hex-digits "0123456789abcdef")
  (define (hex bv)
    (apply string-append
           (map (lambda (b) (string (string-ref hex-digits (div b 16)) (string-ref hex-digits (mod b 16))))
                (bytevector->u8-list bv))))
  (define (rep w n)
    (call-with-string-output-port
     (lambda (o) (do ((i 0 (+ i 1))) ((= i n)) (put-string o w) (put-char o #\space)))))
  (define (sqlite-ver tx) (vector-ref (tx-query-row tx "SELECT sqlite_version()") 0))
  (define (fsize f) (if (file-exists? f) (call-with-port (open-file-input-port f) (lambda (p) (file-length p))) 0))
  ;; key-token : Natural -> String   a fixed, well-shaped key secret for probe N
  (define (key-token n)
    (string-append "techo_" (let loop ((i 0) (acc "")) (if (= i 8) acc (loop (+ i 1) (string-append acc (format "~8,'0x" (+ n i))))))))
  ;; add-key! : Database Bytevector Natural -> String   inserts a key for ACCOUNT, answers the token
  (define (add-key! db account n)
    (let ((tok (string-downcase (key-token n))))
      (execute! db "INSERT INTO api_keys(id, account, name, key_hash, created, last_used, revoked) VALUES (?, ?, 'spike', ?, 1, NULL, NULL)"
                (make-id 200 n) account (blake2b (string->utf8 tok) 32))
      tok))
  ;; percentile : (Listof Real) Real -> Real
  (define (percentile xs p)
    (let* ((v (list->vector (list-sort < xs))) (n (vector-length v)))
      (if (= n 0) 'none (vector-ref v (min (- n 1) (exact (floor (* p n))))))))
  ;; summarize : (Listof Real) -> String   n min p50 p90 p99 max
  (define (summarize xs)
    (if (null? xs) "n=0"
        (format "n=~a min=~a p50=~a p90=~a p99=~a max=~a" (length xs) (apply min xs)
                (percentile xs 0.5) (percentile xs 0.9) (percentile xs 0.99) (apply max xs))))
)

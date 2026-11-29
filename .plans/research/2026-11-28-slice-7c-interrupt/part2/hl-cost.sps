#!r6rs
;; Spike 7c item 7, part 2: a full page (101 rows) with the highlight excerpt
;; at its worst: every body exactly CAP bytes of "a ", searched for a, and for
;; ten spellings of a (each one word to the tokenizer). Today's excerpt
;; (substr) beside it. Then the interrupt latency during such a page.
;;   hl-cost.sps DIR
(import (rnrs) (only (chezscheme) format fork-thread thread-join random random-seed unbox)
        (sp) (hl) (chez-sqlite3) (techo search) (techo doorway) (techo node-store))
(define dir (cadr (command-line)))
(random-seed 11)
(define A (make-id 1 0))
(define hexA (hex A))
(define ten-a "a A a. .a (a a) a, a; a: -a")
(define (page-job sql q) (let ((m (match-text hexA (parse-query q)))) (lambda (tx) (run-search tx sql A m 101))))
(define (trial r job offset-ms)
  (let* ((done #f) (first #f) (t0 (now-us)) (t-end #f)
         (dog (fork-thread
               (lambda ()
                 (let wait () (when (and (not done) (< (now-us) (+ t0 (* offset-ms 1000)))) (nap 0.05) (wait)))
                 (let loop () (unless done (unless first (set! first (now-us))) (interrupt-database! (unbox r)) (nap 1) (loop))))))
         (out (guard (e ((sqlite-interrupt? e) 'interrupted) (#t (list 'raised (condition-message e))))
                (R r (lambda (tx)
                       (guard (e (#t (set! t-end (now-us)) (set! done #t) (thread-join dog) (raise e)))
                         (let ((v (job tx))) (set! t-end (now-us)) (set! done #t) (thread-join dog) v))))
                'returned)))
    (list out (if first (us->ms (- t-end first)) 'none))))
(for-each
 (lambda (kib)
   (let* ((cap (* kib 1024)) (p (string-append dir "/hl-" (number->string kib) ".db"))
          (body (rep "a" (div cap 2))))
     (seed-db! p A (lambda (db) (do ((k 1 (+ k 1))) ((> k 101)) (seed-note! db A k (format "note ~a" k) body '()))))
     (let ((r (open-r p)) (hsql (hl-search-sql cap)) (ssql (hl-search-sql 0)))
       (when (= kib 16) (show "sqlite " (R r sqlite-ver)))
       (show "cap " kib " KiB, 101 bodies of " (string-length body) " chars")
       (for-each
        (lambda (q)
          (let* ((today (map (lambda (i) (car (tms (R r (page-job ssql q))))) '(1 2)))
                 (hl (map (lambda (i) (tms (R r (page-job hsql q)))) '(1 2)))
                 (t (apply min (map car hl)))
                 (ex (vector-ref (car (cdar hl)) 12)))
            (show "  q=" q " | opening (cap 0) ms " today " | highlight ms " (map car hl)
                  " | per row ms " (/ (round (* 10 (/ t 101))) 10.0) " | excerpt starts " (format "~s" (substring ex 0 12)))
            (let ((lat (map (lambda (i) (trial r (page-job hsql q) (* t (+ 0.05 (random 0.9))))) '(1 2 3 4 5))))
              (show "    interrupt during the page: " lat " | max first->raise ms "
                    (apply max (filter number? (map cadr lat)))))))
        (list "a" ten-a))
       (doorway-tear-down r))))
 '(16 32 64))

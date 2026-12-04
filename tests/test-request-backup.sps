#!r6rs
;;; The restore mark's right runs with a backup taken at any step: slice
;;; 11's layer 1, after its closing review (B1). tests/test-request-mark.sps
;;; restores the run's start; here (backup . any) lets the (backup) step
;;; take the server as it is at any step, once a run, and (restore) put it
;;; back with a mark it never had: a backup that holds the client's own
;;; write, its answer lost, is one of them. The client is (request-client)'s
;;; reference client, with N10. Pure: no file, no SQLite. Split from
;;; tests/test-request-mark.sps for time. It runs:
;;;
;;;   right      the right server and client hold every property a run
;;;              with a restore asks (S1, S2m, S3, S4m, S5, S6, S6k, R1, R2
;;;              and the final check), with no cycle, scenario by scenario;
;;;              the suite prints the worlds
;;;
;;; The wrong clients the backup catches (no-sync-lookup, the sync as N9
;;; had it) and the clauses are tests/test-request-mark.sps's.
;;;
;;; Everything that can raise is computed under `attempt`, and a raise comes
;;; out as a value the expectation never is.
(import (rnrs)
        (srfi :64)
        (techo-testing)
        (request-model)
        (only (chezscheme) real-time))

(define runner (test-runner-simple))
(test-runner-current runner)

;; attempt : (-> A) -> (U A (List 'raised String))
(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

(define (s+ . xs) (apply string-append xs))

(define started (real-time))

;; The worlds the explorations that held explored, for the report.
(define worlds (make-eq-hashtable))
(define (count! n) (hashtable-update! worlds 'total (lambda (k) (+ k n)) 0))

;; split : String String -> (Listof String)
(define (split s sep)
  (let ((n (string-length s)) (k (string-length sep)))
    (let loop ((i 0) (from 0) (acc '()))
      (cond ((> (+ i k) n) (reverse (cons (substring s from n) acc)))
            ((string=? (substring s i (+ i k)) sep)
             (loop (+ i k) (+ i k) (cons (substring s from i) acc)))
            (else (loop (+ i 1) from acc))))))

;; property-of : String -> Symbol     "S2: ..." -> S2
(define (property-of seg)
  (let loop ((i 0))
    (cond ((= i (string-length seg)) (string->symbol seg))
          ((char=? (string-ref seg i) #\:) (string->symbol (substring seg 0 i)))
          (else (loop (+ i 1))))))

(define (properties-of msg) (map property-of (split msg " | ")))

;; verdict : Result -> Any
;; (ok) for a world space that holds, counted; (violated props trace) for
;; a violation, the properties it names; anything else as it is.
(define (verdict r)
  (cond ((and (pair? r) (eq? (car r) 'ok)) (count! (cadr r)) '(ok))
        ((and (pair? r) (eq? (car r) 'violated)) (list 'violated (properties-of (cadr r)) (caddr r)))
        (else r)))

;; explored : Scenario Settings -> Any
(define (explored sc settings)
  (attempt (lambda () (verdict (model-explore (model-config sc settings))))))

(define restore-props '(S1 S2m S3 S4m S5 S6 S6k R1 R2))

(test-begin "request-backup")

;;; The right server and client, one restore of a backup taken at any step.
;;; Bounds as tests/test-request-mark.sps's right runs, with two copies on
;;; replace, create, and link with one peer act. Cut, each held when run
;;; alone (too large here): free to give one request up on replace (one
;;; copy: 3,367,902 worlds, 160 s), link (3,128,765, 132 s) and move
;;; (2,601,194, 125 s).
(for-each
 (lambda (case)
   (test-equal (s+ "backup at any step, right: " (car case) ", one restore, " (cadr case)
                   ": S1, S2m, S3, S4m, S5, S6, S6k, R1, R2 and the final check hold, with no cycle")
     '(ok)
     (explored (scenario-of-name (car case))
               (append (caddr case) (list '(backup . any) '(restores . 1) (cons 'properties restore-props))))))
 '(("replace" "keeping every request, one copy in flight" ((copies . 1)))
   ("replace" "keeping every request, two copies in flight" ())
   ("replace-twice" "keeping every request, one copy in flight" ((copies . 1)))
   ("create" "keeping every request, one copy in flight" ((copies . 1)))
   ("create" "keeping every request, two copies in flight" ())
   ("link" "keeping every request, one copy in flight" ((copies . 1)))
   ("link" "keeping every request, two copies in flight, one peer act" ((peer . 1)))
   ("move" "keeping every request, one copy in flight" ((copies . 1)))
   ("trash-purge" "keeping every request, one copy in flight" ((copies . 1)))
   ("two-nodes" "keeping every request, one copy in flight" ((copies . 1)))
   ("create-purged" "keeping every request, one copy in flight" ((copies . 1)))
   ("create-replace" "keeping every request, one copy in flight" ((copies . 1)))
   ("move3" "keeping every request, one copy in flight" ((copies . 1)))
   ("states" "keeping every request, one copy in flight" ((copies . 1)))
   ("create" "free to give one request up, one copy in flight" ((flags . (give-up)) (copies . 1)))))

(display (s+ "request backup: " (number->string (hashtable-ref worlds 'total 0))
             " distinct worlds explored in the runs that hold, "
             (number->string (- (real-time) started)) " ms in all\n"))

(test-end "request-backup")

(exit (suite-exit-status runner))

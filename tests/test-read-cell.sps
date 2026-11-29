#!r6rs
;;; The read-cell suite: slice 7c's cell of one database read that another
;;; thread may cancel, (techo read-cell). All pure.
;;;
;;;   the table      every row of the plan's table, stepped; every impossible
;;;                  pair raises, asserted by what was raised; machine-problems
;;;   the accessors  phase and cancelled? of each of the six states
;;;   purity         same input, same output; the input is not changed
;;;   properties     random event sequences: cancelled stays cancelled, the
;;;                  phase never goes back, an interrupt is commanded only in
;;;                  phase running, none after done
;;;   the diagram    .plans/machines/read-cell.md is what the table renders
;;;
;;; Everything that can raise is computed under `attempt` or `raised-as`, and
;;; a raise comes out as a value the expectation never is.
(import (rnrs)
        (srfi :64)
        (techo-testing)
        (techo machine)
        (techo read-cell))

(define runner (test-runner-simple))
(test-runner-current runner)

(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

;; raised-as : (-> Any) -> (U (List Symbol String (Listof Any)) 'no-raise (List 'other String))
(define (raised-as thunk)
  (guard (e ((and (assertion-violation? e) (who-condition? e) (message-condition? e))
             (list (condition-who e) (condition-message e)
                   (if (irritants-condition? e) (condition-irritants e) '())))
            (#t (list 'other (describe e))))
    (thunk)
    'no-raise))

(define (read-file path)
  (attempt (lambda () (call-with-input-file path get-string-all))))

(define (string-index-of hay needle)
  (let ((n (string-length needle)) (h (string-length hay)))
    (let loop ((i 0))
      (cond ((> (+ i n) h) #f)
            ((string=? (substring hay i (+ i n)) needle) i)
            (else (loop (+ i 1)))))))

;; stepped : State Event -> (List State Command)
(define (stepped s e)
  (attempt (lambda () (let-values (((n c) (read-cell-step s e))) (list n c)))))

(test-begin "read-cell")

;;; The table: the plan's rows, each as (state event next command).

(define W 'waiting) (define WC 'waiting-cancelled)
(define R 'running) (define RC 'running-cancelled)
(define D 'done) (define DC 'done-cancelled)

(define (row-test name state event next command)
  (test-equal name (list next command) (stepped state event)))

(row-test "start: waiting, not cancelled -> running, run" W 'start R 'run)
(row-test "start: waiting, cancelled -> done, cancelled, refuse" WC 'start DC 'refuse)
(row-test "finish: running -> done, none" R 'finish D 'none)
(row-test "finish: running, cancelled -> done, cancelled kept, none" RC 'finish DC 'none)
(row-test "cancel: waiting -> waiting, cancelled, none" W 'cancel WC 'none)
(row-test "cancel: waiting, cancelled -> unchanged, none" WC 'cancel WC 'none)
(row-test "cancel: running -> running, cancelled, interrupt-and-watch" R 'cancel RC 'interrupt-and-watch)
(row-test "cancel: running, cancelled -> unchanged, none" RC 'cancel RC 'none)
(row-test "cancel: done -> done, cancelled, none" D 'cancel DC 'none)
(row-test "cancel: done, cancelled -> unchanged, none" DC 'cancel DC 'none)
(row-test "tick: running, cancelled -> unchanged, interrupt" RC 'tick RC 'interrupt)
(row-test "tick: done -> unchanged, stop" D 'tick D 'stop)
(row-test "tick: done, cancelled -> unchanged, stop" DC 'tick DC 'stop)
(row-test "call: waiting -> unchanged, allow" W 'call W 'allow)
(row-test "call: running -> unchanged, allow" R 'call R 'allow)
(row-test "call: done -> unchanged, allow" D 'call D 'allow)
(row-test "call: waiting, cancelled -> unchanged, refuse" WC 'call WC 'refuse)
(row-test "call: running, cancelled -> unchanged, refuse" RC 'call RC 'refuse)
(row-test "call: done, cancelled -> unchanged, refuse" DC 'call DC 'refuse)

(test-equal "table: nineteen rows, exactly the ones tested above"
  19 (attempt (lambda () (length read-cell-rows))))

(test-equal "initial: waiting, not cancelled"
  'waiting (attempt (lambda () read-cell-initial)))

;;; Every impossible pair raises an assertion violation of read-cell-step

(define impossible
  (list (list R 'start) (list RC 'start) (list D 'start) (list DC 'start)
        (list W 'finish) (list WC 'finish) (list D 'finish) (list DC 'finish)
        (list W 'tick) (list WC 'tick) (list R 'tick)))

(for-each
 (lambda (p)
   (test-equal (string-append "impossible: " (symbol->string (car p)) " + "
                              (symbol->string (cadr p)) " raises read-cell-step's violation")
     (list 'machine-step "no row for this state and event" (list (car p) (cadr p)))
     (raised-as (lambda () (read-cell-step (car p) (cadr p))))))
 impossible)

(test-equal "impossible: eleven pairs, and every other pair of six states and five events has a row"
  '(11 19)
  (list (length impossible)
        (- (* 6 5) (length impossible))))

(test-equal "a symbol that is no state, and one that is no event, raise"
  (list (list 'machine-step "no row for this state and event" '(bogus start))
        (list 'machine-step "no row for this state and event" '(waiting bogus)))
  (list (raised-as (lambda () (read-cell-step 'bogus 'start)))
        (raised-as (lambda () (read-cell-step 'waiting 'bogus)))))

(test-equal "no-raise is what the harness says for a step that does not raise"
  'no-raise (raised-as (lambda () (read-cell-step W 'start))))

(define cell-rows
  (map (lambda (r) (list (car r) (cadr r) (caddr r) (cadddr r))) read-cell-rows))

(define (written x) (call-with-string-output-port (lambda (p) (write x p))))

(define (sorted ps) (list-sort (lambda (a b) (string<? (written a) (written b))) ps))

;; no-row-pairs : (Listof (List State Event))
(define (no-row-pairs)
  (apply append
         (map (lambda (s)
                (filter (lambda (p)
                          (not (exists (lambda (r) (and (eq? (car r) s) (eq? (cadr r) (cadr p))))
                                       cell-rows)))
                        (map (lambda (e) (list s e)) read-cell-events)))
              read-cell-states)))

(test-equal "table: the pairs without a row are exactly the impossible ones"
  (sorted impossible)
  (attempt (lambda () (sorted (no-row-pairs)))))

(test-equal "table: machine-problems, start waiting, no end, the eleven impossible pairs, answers ()"
  '()
  (attempt (lambda ()
             (machine-problems (make-machine read-cell-rows) '(waiting) #f impossible))))

;;; The accessors

(test-equal "phase and cancelled? of the six states"
  '((waiting #f) (waiting #t) (running #f) (running #t) (done #f) (done #t))
  (attempt (lambda ()
             (map (lambda (s) (list (read-cell-phase s) (read-cell-cancelled? s)))
                  (list W WC R RC D DC)))))

;;; Purity

(test-equal "step: twice on one input gives one answer"
  (stepped R 'cancel) (stepped R 'cancel))

(test-equal "step: the state it was given is not changed"
  (list "running" "running")
  (let* ((s (string->symbol "running"))
         (before (symbol->string s)))
    (attempt (lambda ()
               (read-cell-step s 'cancel)
               (list before (symbol->string s))))))

;;; Properties over random event sequences

;; A small linear congruential generator, so a failure replays.
(define (make-rng seed)
  (lambda (n)
    (set! seed (mod (+ (* seed 1103515245) 12345) 2147483648))
    (mod (div seed 65536) n)))

(define phase-rank '((waiting . 0) (running . 1) (done . 2)))
(define (rank s) (cdr (assq (read-cell-phase s) phase-rank)))

;; run : Integer Integer -> (Listof (List State Event State Command))
;; Steps a random event at each point; an event with no row is skipped.
(define (run seed len)
  (let ((rng (make-rng seed)) (events (list->vector read-cell-events)))
    (let loop ((i 0) (s read-cell-initial) (acc '()))
      (if (= i len)
          (reverse acc)
          (let ((e (vector-ref events (rng (vector-length events)))))
            (guard (x (#t (loop (+ i 1) s acc)))
              (let-values (((n c) (read-cell-step s e)))
                (loop (+ i 1) n (cons (list s e n c) acc)))))))))

(define (count-up n) (let loop ((i (- n 1)) (acc '())) (if (< i 0) acc (loop (- i 1) (cons i acc)))))

(define traces (map (lambda (seed) (run seed 40)) (count-up 300)))
(define steps (apply append traces))

(test-equal "property: 300 sequences made at least 3000 steps, so the checks below look at something"
  #t (> (length steps) 3000))

(test-equal "property: once cancelled, always cancelled"
  '()
  (filter (lambda (t) (and (read-cell-cancelled? (car t)) (not (read-cell-cancelled? (caddr t))))) steps))

(test-equal "property: the phase never moves backwards"
  '()
  (filter (lambda (t) (< (rank (caddr t)) (rank (car t)))) steps))

(test-equal "property: interrupt and interrupt-and-watch are commanded only in phase running"
  '()
  (filter (lambda (t) (and (memq (cadddr t) '(interrupt interrupt-and-watch))
                           (not (eq? (read-cell-phase (car t)) 'running))))
          steps))

(test-equal "property: after done, no command is interrupt or interrupt-and-watch"
  '()
  (filter (lambda (t) (and (eq? (read-cell-phase (car t)) 'done)
                           (memq (cadddr t) '(interrupt interrupt-and-watch))))
          steps))

(test-equal "property: the sequences reach all six states and every command"
  '(#t #t)
  (list (= 6 (length (let loop ((ts steps) (seen '()))
                       (cond ((null? ts) seen)
                             ((memq (caddr (car ts)) seen) (loop (cdr ts) seen))
                             (else (loop (cdr ts) (cons (caddr (car ts)) seen)))))))
        (let ((cmds (map cadddr steps)))
          (for-all (lambda (c) (and (memq c cmds) #t))
                   '(run refuse none interrupt-and-watch interrupt stop allow)))))

(test-equal "property: a call is allowed exactly when the cell is not cancelled"
  '()
  (filter (lambda (t) (and (eq? (cadr t) 'call)
                           (not (eq? (cadddr t) (if (read-cell-cancelled? (car t)) 'refuse 'allow)))))
          steps))

;;; The diagram, held to its file

(test-equal ".plans/machines/read-cell.md is what the table renders"
  (attempt (lambda () (read-cell-document)))
  (read-file ".plans/machines/read-cell.md"))

(test-equal "the read-cell document shows the diagram and every impossible pair"
  '(#t #t #t #t)
  (let ((doc (attempt (lambda () (read-cell-document)))))
    (map (lambda (needle) (and (string? doc) (string-index-of doc needle) #t))
         (list "Generated from the table in `src/techo/read-cell.sls`. Do not edit.\n"
               "stateDiagram-v2\n"
               "    waiting --> running: start\n"
               "| running | no row | -> done, none | -> running-cancelled, interrupt-and-watch | no row | allow |"))))

(test-end "read-cell")

(exit (suite-exit-status runner))

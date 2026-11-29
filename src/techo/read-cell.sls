#!r6rs
;;; (techo read-cell): slice 7c's cell of one database read that another
;;; thread may cancel (ADR-0013, amended 2026-11-29; ADR-0007), as a table and
;;; its pure step function. Nothing here takes a mutex, calls SQLite or
;;; starts a thread: the doorway is the shell, and performs the command.
;;;
;;; A state is a phase, waiting, running or done, and whether the read was
;;; cancelled. The table is over six symbols, one for each pair:
;;;
;;;   waiting  waiting-cancelled  running  running-cancelled  done
;;;   done-cancelled
;;;
;;; The events are start (the reader thread is about to run the job), finish
;;; (the job ended, any way), cancel (a deadline or a client's close), tick
;;; (the watchdog's round) and call (the handle is about to run a statement).
;;; The commands are run, refuse, none, interrupt-and-watch, interrupt, stop
;;; and allow. A cancelled read stays cancelled and the phase never goes
;;; back. An interrupt is commanded only from phase running, and none after
;;; done.
;;;
;;; A pair with no row cannot happen (start when running or done, finish when
;;; waiting or done, tick when waiting or when running and not cancelled):
;;; the step raises an assertion violation of machine-step.
(library (techo read-cell)
  (export read-cell-initial read-cell-states read-cell-events read-cell-rows
          read-cell-step read-cell-phase read-cell-cancelled? read-cell-document)
  (import (rnrs)
          (techo machine))

  ;; read-cell-initial : Symbol
  ;; A read nobody has started or cancelled: waiting.
  (define read-cell-initial 'waiting)

  ;; read-cell-states : (Listof Symbol)
  (define read-cell-states
    '(waiting waiting-cancelled running running-cancelled done done-cancelled))

  ;; read-cell-events : (Listof Symbol)
  (define read-cell-events '(start finish cancel tick call))

  (define (same d e) d)

  ;; read-cell-rows : (Listof Row)
  ;; Row is (state event next command update), as (techo machine) takes it.
  ;; Nineteen rows, by event and then by state.
  (define read-cell-rows
    (list
     (list 'waiting 'start 'running 'run same)
     (list 'waiting-cancelled 'start 'done-cancelled 'refuse same)
     (list 'running 'finish 'done 'none same)
     (list 'running-cancelled 'finish 'done-cancelled 'none same)
     (list 'waiting 'cancel 'waiting-cancelled 'none same)
     (list 'waiting-cancelled 'cancel 'waiting-cancelled 'none same)
     (list 'running 'cancel 'running-cancelled 'interrupt-and-watch same)
     (list 'running-cancelled 'cancel 'running-cancelled 'none same)
     (list 'done 'cancel 'done-cancelled 'none same)
     (list 'done-cancelled 'cancel 'done-cancelled 'none same)
     (list 'running-cancelled 'tick 'running-cancelled 'interrupt same)
     (list 'done 'tick 'done 'stop same)
     (list 'done-cancelled 'tick 'done-cancelled 'stop same)
     (list 'waiting 'call 'waiting 'allow same)
     (list 'running 'call 'running 'allow same)
     (list 'done 'call 'done 'allow same)
     (list 'waiting-cancelled 'call 'waiting-cancelled 'refuse same)
     (list 'running-cancelled 'call 'running-cancelled 'refuse same)
     (list 'done-cancelled 'call 'done-cancelled 'refuse same)))

  (define read-cell-machine (make-machine read-cell-rows))

  ;; read-cell-step : Symbol Symbol -> (values Symbol Symbol)
  ;; The state and the event to the next state and the command. An assertion
  ;; violation, who machine-step, irritants the state and the event, for a
  ;; pair with no row.
  (define (read-cell-step state event)
    (let-values (((next command)
                  (machine-step read-cell-machine (cons state #f) (cons event #f))))
      (values (car next) (car command))))

  ;; read-cell-phase : Symbol -> (U Symbol #f)
  ;; waiting, running or done. #f for what is no state.
  (define (read-cell-phase state)
    (case state
      ((waiting waiting-cancelled) 'waiting)
      ((running running-cancelled) 'running)
      ((done done-cancelled) 'done)
      (else #f)))

  ;; read-cell-cancelled? : Symbol -> Boolean
  (define (read-cell-cancelled? state)
    (and (memq state '(waiting-cancelled running-cancelled done-cancelled)) #t))

  ;;; The document

  ;; read-cell-cell : Symbol Symbol -> String
  (define (read-cell-cell s e)
    (cond ((find (lambda (r) (and (eq? (car r) s) (eq? (cadr r) e))) read-cell-rows)
           => (lambda (r)
                (if (eq? (caddr r) s)
                    (symbol->string (cadddr r))
                    (string-append "-> " (symbol->string (caddr r)) ", "
                                   (symbol->string (cadddr r))))))
          (else "no row")))

  (define (table-line cells)
    (string-append "| " (fold-left (lambda (acc c) (string-append acc " | " c))
                                  (car cells) (cdr cells))
                   " |\n"))

  ;; read-cell-document : -> String
  ;; The text of .plans/machines/read-cell.md, rendered from the table: the
  ;; diagram and each cell's answer.
  (define (read-cell-document)
    (string-append
     "# The read-cell machine\n\n"
     "Generated from the table in `src/techo/read-cell.sls`. Do not edit.\n"
     "Regenerate with `scripts/guix-env make machines`; "
     "a test fails when this file differs.\n\n"
     "One database read that another thread may cancel. Its phase is `waiting`,\n"
     "`running` or `done`, and it is cancelled or not. A cancelled read stays\n"
     "cancelled; the phase never goes back. An interrupt is commanded only while\n"
     "`running`, and none after `done`.\n\n"
     "Events: `start` (the reader is about to run the job), `finish` (the job\n"
     "ended, any way), `cancel` (a deadline or a client's close), `tick` (the\n"
     "watchdog's round) and `call` (the handle is about to run a statement).\n\n"
     "```mermaid\n"
     (machine->mermaid read-cell-machine)
     "```\n\n"
     "## The answer each cell names\n\n"
     "\"no row\" is a pair that cannot happen: the step raises.\n\n"
     (table-line (cons "State" (map symbol->string read-cell-events)))
     (apply string-append (map (lambda (c) "|---") (cons 'state read-cell-events))) "|\n"
     (apply string-append
            (map (lambda (s)
                   (table-line (cons (symbol->string s)
                                     (map (lambda (e) (read-cell-cell s e)) read-cell-events))))
                 read-cell-states))))
)

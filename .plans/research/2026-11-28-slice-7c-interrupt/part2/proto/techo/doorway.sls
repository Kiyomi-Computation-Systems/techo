#!r6rs
;;; (techo doorway): the imperative shell of slice 2b's database doorway.
;;; It carries out the commands of (techo transaction)'s pure step function,
;;; one SQLite call for each, and feeds each outcome back: a job is one
;;; transaction, begun and ended by the table, never by the job. Nothing here
;;; decides what to do next (ADR-0007, ADR-0013). The plan is
;;; .plans/2026-11-23-slice-2b-doorway.md.
;;;
;;; A job gets a handle (Tx), never the connection (D11).
;;;
;;; A thread's connection sits in a BOX that belongs to that thread: a
;;; (Boxof (U Database #f)), made by `doorway-set-up`, emptied by a `(close)`
;;; command and by `doorway-tear-down`. Boxes are Chez's (portable R6RS has
;;; none).
;;;
;;; Every connection is made by `open-techo-db`, where the settings live.
;;;
;;; SPIKE 7c PROTOTYPE (build/spike-7c/proto). Not the product. A read is
;;; stopped at its deadline: db-read gives each read a ReadCell, the job
;;; marks it running with its connection and done after, db-read's handler
;;; interrupts the connection only while the cell says running, under the
;;; cell's mutex, and the handle refuses its next call once the cell is
;;; cancelled. Writes are untouched (no cell). Everything named proto- is a
;;; probe's knob or hook, not part of the design.
(library (techo doorway)
  (export tx-execute! tx-query tx-query-row
          make-doorway doorway-open-writer! doorway-open-readers!
          doorway-stop-readers! doorway-stop-writer!
          make-test-doorway doorway-set-up doorway-tear-down
          db-write db-read
          &db-unavailable db-unavailable? db-unavailable-reason
          db-unavailable-expected db-unavailable-found
          &db-refused db-refused? db-refused-line
          &db-transaction-ended db-transaction-ended?
          db-retry-after wrap-db
          make-job-shell job-perform! run-job!
          ;; the prototype's
          &db-cancelled db-cancelled?
          make-read-cell read-cell? read-cell-cancel! read-cell-state read-cell-cancelled?
          read-cell-interrupts read-cell-id read-worker-job
          proto-set! proto-get)
  (import (rnrs)
          (only (chezscheme) box unbox set-box! make-mutex with-mutex fork-thread
                sleep make-time)
          (only (http-server) deadline-passed? client-closed?)
          (chez-sqlite3)
          (circuit response)
          (circuit worker)
          (techo db)
          (techo migrations)
          (techo transaction))

  ;;; Conditions

  ;; &db-unavailable : reason expected found
  ;; reason is busy, moved or unavailable; for moved, expected is this
  ;; binary's latest version and found the file's. Otherwise both are #f.
  (define-condition-type &db-unavailable &error
    %make-db-unavailable db-unavailable?
    (reason db-unavailable-reason)
    (expected db-unavailable-expected)
    (found db-unavailable-found))

  ;; &db-refused : line
  ;; A thread's set-up refused the file; line is the check's own line.
  (define-condition-type &db-refused &error
    %make-db-refused db-refused?
    (line db-refused-line))

  ;; &db-transaction-ended : no fields
  ;; A job ended its own transaction, or kept going after SQLite ended it.
  (define-condition-type &db-transaction-ended &error
    %make-db-transaction-ended db-transaction-ended?)

  ;; &db-cancelled : no fields
  ;; A read's handle refused a call: its wait was cancelled (the deadline
  ;; passed, or the client left), so nobody waits for its answer.
  (define-condition-type &db-cancelled &error
    %make-db-cancelled db-cancelled?)

  (define (make-db-cancelled)
    (condition (%make-db-cancelled)
               (make-message-condition
                "the read was cancelled: its request's wait has ended")))

  ;;; The prototype's knobs and hooks (probes only)
  ;;   variant        sketch | fixed | watchdog | fixed-watchdog
  ;;                  | bug-keep-db | bug-no-mutex
  ;;   on-close       #t: a client's close cancels too
  ;;   before-step    (-> Any) or #f: in tx-call, after the cancelled check
  ;;   before-start   (-> Any) or #f: in run-job, before the cell is started
  ;;   observe        (Symbol Any ... -> Any) or #f: events
  ;;   commands       (Command RawOutcome -> Any) or #f: run-job!'s observer
  ;;   bug-delay-ms   the delay bug-no-mutex puts between its look and its
  ;;                  interrupt
  (define knobs
    (list (cons 'variant 'sketch) (cons 'on-close #t) (cons 'before-step #f)
          (cons 'before-start #f) (cons 'observe #f) (cons 'commands #f)
          (cons 'bug-delay-ms 0) (cons 'watchdog-ms 1)))
  (define knobs-mutex (make-mutex))
  ;; proto-set! : Symbol Any -> Void ; proto-get : Symbol -> Any
  (define (proto-set! k v)
    (with-mutex knobs-mutex
      (set! knobs (cons (cons k v) (filter (lambda (p) (not (eq? (car p) k))) knobs)))))
  (define (proto-get k) (let ((p (assq k knobs))) (and p (cdr p))))
  (define (hook! k . args) (let ((h (proto-get k))) (when h (apply h args))))
  (define (nap-ms ms) (sleep (make-time 'time-duration (* ms 1000000) 0)))

  ;;; The read cell

  ;; ReadCell : what a read's handler and its job share. STATE is waiting,
  ;; running or done; DB the connection while it runs; CANCELLED whether
  ;; the handler gave up on it; INTERRUPTS how many interrupt-database!
  ;; calls it made (for the probes' detector). All read and written under
  ;; MUTEX.
  (define-record-type (read-cell %make-read-cell read-cell?)
    (fields mutex id (mutable state) (mutable db) (mutable cancelled)
            (mutable interrupts read-cell-interrupts-ref read-cell-interrupts-set!)))

  (define cell-count 0)
  ;; make-read-cell : -> ReadCell
  (define (make-read-cell)
    (let ((id (with-mutex knobs-mutex (set! cell-count (+ cell-count 1)) cell-count)))
      (%make-read-cell (make-mutex) id 'waiting #f #f 0)))

  ;; read-cell-state : ReadCell -> Symbol ; read-cell-cancelled? : ReadCell -> Boolean
  ;; read-cell-interrupts : ReadCell -> Natural
  (define (read-cell-cancelled? c) (with-mutex (read-cell-mutex c) (read-cell-cancelled c)))
  (define (read-cell-interrupts c) (with-mutex (read-cell-mutex c) (read-cell-interrupts-ref c)))

  ;; read-cell-start! : ReadCell Database -> Boolean
  ;; On the reader's thread, before the job: running, with DB. #f, and the
  ;; job is not run, when the cell is already cancelled.
  (define (read-cell-start! c db)
    (with-mutex (read-cell-mutex c)
      (if (read-cell-cancelled c)
          #f
          (begin (read-cell-state-set! c 'running) (read-cell-db-set! c db) #t))))

  ;; read-cell-finish! : ReadCell -> Void
  ;; On the reader's thread, on every way out of the job: done.
  (define (read-cell-finish! c)
    (with-mutex (read-cell-mutex c)
      (read-cell-state-set! c 'done)
      (unless (eq? (proto-get 'variant) 'bug-keep-db)
        (read-cell-db-set! c #f))))

  (define (interrupt! c)
    (read-cell-interrupts-set! c (+ (read-cell-interrupts-ref c) 1))
    (interrupt-database! (read-cell-db c)))

  ;; read-cell-cancel! : ReadCell Symbol -> Void
  ;; On the loop's thread, from db-read's handler, once the wait has ended
  ;; (WHY is deadline or closed). The sketch: only while the cell says
  ;; running, set cancelled and interrupt its connection once. `fixed`
  ;; sets cancelled in every state, so a job not yet started never runs.
  ;; The watchdog variants interrupt again every watchdog-ms until done.
  (define (read-cell-cancel! c why)
    (let ((variant (proto-get 'variant)))
      (case variant
        ((bug-no-mutex)
         ;; BUG on purpose: looks without the mutex, then interrupts later
         (let ((st (read-cell-state c)) (db (read-cell-db c)))
           (when (eq? st 'running)
             (read-cell-cancelled-set! c #t)
             (nap-ms (proto-get 'bug-delay-ms))
             (read-cell-interrupts-set! c (+ (read-cell-interrupts-ref c) 1))
             (interrupt-database! db))))
        (else
         (let ((running?
                (with-mutex (read-cell-mutex c)
                  (let ((running? (eq? (read-cell-state c) 'running)))
                    (when (or running? (memq variant '(fixed fixed-watchdog)))
                      (read-cell-cancelled-set! c #t))
                    (cond (running? (interrupt! c))
                          ;; BUG on purpose: no running check, the db kept after done
                          ((and (eq? variant 'bug-keep-db) (read-cell-db c))
                           (read-cell-cancelled-set! c #t)
                           (interrupt! c)))
                    running?))))
           (hook! 'observe 'cancel (read-cell-id c) why running?)
           (when (and running? (memq variant '(watchdog fixed-watchdog)))
             (fork-thread (lambda () (watchdog c)))))))))

  ;; watchdog : ReadCell -> Void
  ;; Interrupts C's connection every watchdog-ms while the cell says
  ;; running, under its mutex, and stops at done.
  (define (watchdog c)
    (let loop ((wakes 0))
      (nap-ms (proto-get 'watchdog-ms))
      (if (with-mutex (read-cell-mutex c)
            (and (eq? (read-cell-state c) 'running) (begin (interrupt! c) #t)))
          (loop (+ wakes 1))
          (hook! 'observe 'watchdog-done (read-cell-id c) (+ wakes 1)))))

  ;; db-unavailable?, db-refused?, db-transaction-ended? : Any -> Boolean
  ;; db-unavailable-reason : &db-unavailable -> (U 'busy 'moved 'unavailable)
  ;; db-unavailable-expected, db-unavailable-found : &db-unavailable -> (U Natural #f)
  ;; db-refused-line : &db-refused -> String

  (define (make-db-unavailable reason expected found)
    (condition (%make-db-unavailable reason expected found)
               (make-message-condition
                (string-append "the database is unavailable: "
                               (symbol->string reason)))))

  (define (make-db-refused line)
    (condition (%make-db-refused line) (make-message-condition line)))

  (define (make-db-transaction-ended)
    (condition (%make-db-transaction-ended)
               (make-message-condition
                "the job's transaction has ended: a job never ends its own")))

  ;; db-retry-after : Natural
  ;; Seconds, for a 503's Retry-After.
  (define db-retry-after 5)

  ;;; The handle

  ;; Tx : the connection, and a state: live, ended (SQLite ended the
  ;; transaction under a call) or killed (the job is over).
  (define-record-type (tx %make-tx tx?)
    (fields db (mutable state) cell))

  ;; A call's failure, as its raise is held until the handle has looked.
  (define-record-type failure (fields e))

  ;; tx-call : Tx Symbol Any (Database -> Any) -> Any
  ;; Before: a dead handle, and SQL a migration may not use, are refused and
  ;; nothing runs. Then the call, and on EVERY way out of it, a raise too, a
  ;; look at in-transaction?: a transaction that ended kills the handle. A
  ;; call that raised raises its own object again; one that returned raises
  ;; &db-transaction-ended.
  (define (tx-call tx who sql proc)
    (case (tx-state tx)
      ((killed)
       (assertion-violation who "the handle is dead: its job has ended"))
      ((ended) (raise (make-db-transaction-ended))))
    (let ((c (tx-cell tx)))
      (when (and c (read-cell-cancelled? c))
        (raise (make-db-cancelled))))
    (unless (string? sql)
      (assertion-violation who "the SQL is a string" sql))
    (when (forbidden-statement? sql)
      (assertion-violation who
        "a job may not run a statement that begins with BEGIN, COMMIT, END, ROLLBACK, SAVEPOINT, RELEASE, ATTACH, DETACH, VACUUM, PRAGMA or EXPLAIN"
        sql))
    (hook! 'before-step)
    (let* ((db (tx-db tx))
           (r (guard (e (#t (make-failure e)))
                (call-with-values (lambda () (proc db)) list)))
           (open? (guard (e2 (#t #f)) (in-transaction? db))))
      (unless open?
        (when (eq? (tx-state tx) 'live) (tx-state-set! tx 'ended)))
      (cond ((failure? r) (raise (failure-e r)))
            (open? (apply values r))
            (else (raise (make-db-transaction-ended))))))

  ;; tx-execute! : Tx String Any ... -> Void
  (define (tx-execute! tx sql . params)
    (tx-call tx 'tx-execute! sql
             (lambda (db) (apply execute! db sql params) (if #f #f))))

  ;; tx-query : Tx String Any ... -> (Listof (Vectorof Any))
  (define (tx-query tx sql . params)
    (tx-call tx 'tx-query sql (lambda (db) (apply query db sql params))))

  ;; tx-query-row : Tx String Any ... -> (U (Vectorof Any) #f)
  (define (tx-query-row tx sql . params)
    (tx-call tx 'tx-query-row sql (lambda (db) (apply query-row db sql params))))

  ;;; The job shell

  ;; JobShell : the thread's box. Made per job, inside the worker's job.
  (define-record-type (job-shell %make-job-shell job-shell?)
    (fields box cell))

  ;; make-job-shell : (Boxof (U Database #f)) [(U ReadCell #f)] -> JobShell
  (define make-job-shell
    (case-lambda
      ((b) (%make-job-shell b #f))
      ((b c) (%make-job-shell b c))))

  ;; open-after : Database -> Boolean
  ;; in-transaction?, #f when that call itself raises.
  (define (open-after db) (guard (e (#t #f)) (in-transaction? db)))

  ;; A job's result, as the catch packs it.
  (define-record-type raised (fields e))

  ;; caught : (-> Any) -> (U (Listof Any) Raised)
  ;; THUNK's values as a list, or its raise as a Raised: two nested handlers,
  ;; each escaping by the continuation for anything but a warning, which each
  ;; passes on continuably, as circuit's worker does for a job. A warning is
  ;; no answer of the job's.
  (define (caught thunk)
    (call/cc
     (lambda (k)
       (let ((pass (lambda (e)
                     (if (warning? e)
                         (raise-continuable e)
                         (k (make-raised e))))))
         (with-exception-handler
          pass
          (lambda ()
            (with-exception-handler
             pass
             (lambda () (call-with-values thunk list)))))))))

  ;; sql-outcome : Database String -> RawOutcome
  ;; One statement through execute!: (ok #t open?), (busy obj open?) or
  ;; (failed obj open?), obj the object raised.
  (define (sql-outcome db sql)
    (guard (e ((sqlite-busy? e) (list 'busy e (open-after db)))
              (#t (list 'failed e (open-after db))))
      (execute! db sql)
      (list 'ok #t (open-after db))))

  ;; version-outcome : Database -> RawOutcome
  (define (version-outcome db)
    (guard (e ((sqlite-busy? e) (list 'busy e (open-after db)))
              (#t (list 'failed e (open-after db))))
      (let ((v (vector-ref (query-row db "PRAGMA user_version") 0)))
        (list 'ok v (open-after db)))))

  ;; job-perform! : JobShell Command (Tx -> Any) -> RawOutcome
  ;; Exactly one thing for the command, and no decision (see (techo
  ;; transaction) for the shapes). (end . _) is an assertion violation, as is
  ;; a command that needs a connection when the box is empty.
  (define (job-perform! sh command job)
    (let* ((b (job-shell-box sh))
           (db (unbox b)))
      (define (need-db)
        (unless db
          (assertion-violation 'job-perform! "no connection: the box is empty"
                               command))
        db)
      (unless (pair? command)
        (assertion-violation 'job-perform! "not a command" command))
      (case (car command)
        ((look) (list (if db 'present 'absent) #f #f))
        ((begin-immediate) (sql-outcome (need-db) "BEGIN IMMEDIATE"))
        ((begin) (sql-outcome (need-db) "BEGIN"))
        ((read-version) (version-outcome (need-db)))
        ((commit) (sql-outcome (need-db) "COMMIT"))
        ((rollback) (sql-outcome (need-db) "ROLLBACK"))
        ((run-job)
         (let* ((db (need-db))
                (c (job-shell-cell sh))
                (h (%make-tx db 'live c)))
           (hook! 'before-start)
           (if (and c (not (read-cell-start! c db)))
               (list 'raised (make-db-cancelled) (open-after db))
               (let ((r (dynamic-wind
                          (lambda () #f)
                          (lambda () (caught (lambda () (job h))))
                          (lambda ()
                            (tx-state-set! h 'killed)
                            (when c (read-cell-finish! c))))))
                 (if (raised? r)
                     (list 'raised (raised-e r) (open-after db))
                     (list 'returned r (open-after db)))))))
        ((close)
         (set-box! b #f)
         (if db
             (guard (e (#t (list 'failed e #f)))
               (close-database! db)
               (list 'ok #t #f))
             (list 'ok #t #f)))
        ((end) (assertion-violation 'job-perform! "`end` is never performed"
                                    command))
        (else (assertion-violation 'job-perform! "not a command" command)))))

  ;; run-job! : (State Event -> (values State Command)) State JobShell (Tx -> Any)
  ;;            [(Command RawOutcome -> Void)] -> Any
  ;; The loop: perform the command, tell the observer, carry, sort the event,
  ;; step; until (end . Ending). The first command is (look), as every job
  ;; machine's start gives. At the end: (answer) returns what the job
  ;; returned, as its values; (raise-carried) raises the first object carried
  ;; (when none was carried, a condition of this shell's, naming the command
  ;; that said ok and left the transaction wrongly); (raise-ended) raises
  ;; &db-transaction-ended; (refuse . kind) raises &db-unavailable.
  ;; If the step function, the event sorting or the observer raises, or the
  ;; loop is left by a continuation, a (rollback) is performed under a guard
  ;; on the way out, so a bug never leaves the writer idle holding the lock.
  (define run-job!
    (case-lambda
      ((step state sh job) (run-job! step state sh job #f))
      ((step state sh job observer)
       (let ((finished? #f))
         (dynamic-wind
           (lambda () #f)
           (lambda ()
             (let loop ((state state) (command (list 'look))
                        (carry empty-carry) (expected #f) (odd #f))
               (if (eq? (car command) 'end)
                   (begin
                     (check-ending (cdr command) carry)
                     (set! finished? #t)
                     (finish (cdr command) carry expected odd))
                   (let ((raw (job-perform! sh command job)))
                     (when observer (observer command raw))
                     (let* ((carry (job-carry carry command raw))
                            (kind (job-event-kind command raw))
                            (expected (if (eq? (car command) 'read-version)
                                          (cdr command)
                                          expected))
                            (odd (or odd
                                     (and (eq? (car raw) 'ok)
                                          (memq kind '(failed-open failed-closed))
                                          command))))
                       (let-values (((state command)
                                     (step state (cons kind raw))))
                         (loop state command carry expected odd)))))))
           (lambda ()
             (unless finished?
               (guard (e (#t #f))
                 (job-perform! sh (list 'rollback) job)))))))))

  ;; check-ending : Ending Carry -> Void
  ;; A table that ends with `answer` when the job returned nothing is a bug,
  ;; and the loop's net is still to roll back.
  (define (check-ending ending carry)
    (when (and (equal? ending '(answer)) (not (carry-values carry)))
      (assertion-violation 'run-job! "the job's values were not carried")))

  ;; finish : Ending Carry (U Natural #f) (U Command #f) -> Any
  (define (finish ending carry expected odd)
    (case (car ending)
      ((answer)
       (let ((vs (carry-values carry)))
         (unless vs
           (assertion-violation 'run-job! "the job's values were not carried"))
         (apply values vs)))
      ((raise-carried)
       (let ((r (carry-raised carry)))
         (if r
             (raise (car r))
             (raise (condition
                     (make-assertion-violation)
                     (make-who-condition 'run-job!)
                     (make-message-condition
                      "a command said ok and left the transaction in the wrong state")
                     (make-irritants-condition (list odd)))))))
      ((raise-ended) (raise (make-db-transaction-ended)))
      ((refuse)
       (let ((kind (cdr ending)))
         (raise (if (eq? kind 'moved)
                    (make-db-unavailable kind expected (carry-version carry))
                    (make-db-unavailable kind #f #f)))))
      (else (assertion-violation 'run-job! "not an ending" ending))))

  ;;; A thread's set-up and tear-down

  ;; doorway-set-up : String Symbol (Listof Migration) [Natural]
  ;;                  -> (Boxof (U Database #f))
  ;; MODE is 'read-write or 'read-only. Opens the connection, reads the file's
  ;; four facts, and raises &db-refused (after closing the connection) unless
  ;; the file is current and in WAL. Any other raise closes it too.
  (define doorway-set-up
    (case-lambda
      ((path mode ms) (doorway-set-up path mode ms busy-timeout-ms))
      ((path mode ms busy-ms)
       (let* ((db (open-techo-db path mode busy-ms))
              (verdict (guard (e (#t (guard (e2 (#t #f)) (close-database! db))
                                     (raise e)))
                         (set-up-verdict (read-db-facts db) ms))))
         (define (refuse! line)
           (guard (e (#t #f)) (close-database! db))
           (raise (make-db-refused line)))
         (cond ((not (eq? verdict 'serve)) (refuse! (caddr verdict)))
               ((eq? mode 'read-write)
                (let ((problem (write-problem db)))
                  (if problem (refuse! problem) (box db))))
               (else (box db)))))))

  ;; write-problem : Database -> (U String #f)
  ;; Why this connection cannot write, or #f when it can. SQLite's read-write
  ;; open of a file the process may only read falls back to read-only without
  ;; a word (probed), and BEGIN IMMEDIATE succeeds on such a connection. So
  ;; this writes the version the file already has, inside a transaction it
  ;; rolls back. Any other raise is raised, the connection closed first.
  (define (write-problem db)
    (guard (e ((sqlite-read-only? e)
               (guard (e2 (#t #f)) (execute! db "ROLLBACK"))
               "cannot write the database file: check its permissions")
              ((sqlite-busy? e)
               (guard (e2 (#t #f)) (execute! db "ROLLBACK"))
               "the database is busy: another program holds it")
              (#t (guard (e2 (#t #f)) (close-database! db))
                  (raise e)))
      (execute! db "BEGIN IMMEDIATE")
      (let ((v (vector-ref (query-row db "PRAGMA user_version") 0)))
        (execute! db (string-append "PRAGMA user_version = " (number->string v))))
      (execute! db "ROLLBACK")
      #f))

  ;; doorway-tear-down : (Boxof (U Database #f)) -> Void
  ;; Closes the connection if the box holds one; on an empty box, nothing.
  (define (doorway-tear-down b)
    (let ((db (unbox b)))
      (when db
        (set-box! b #f)
        (close-database! db))))

  ;;; The doorway

  (define-record-type (doorway %make-doorway doorway?)
    (fields path readers migrations write-cap read-cap busy-ms
            (mutable writer) (mutable reader)))

  ;; make-doorway : String Natural (Listof Migration) [Natural Natural] -> Doorway
  ;; PATH, the read threads, the migrations, and optionally the write and read
  ;; caps (64 each). No thread yet.
  (define make-doorway
    (case-lambda
      ((path readers ms) (make-doorway path readers ms 64 64))
      ((path readers ms wcap rcap)
       (%make-doorway path readers ms wcap rcap busy-timeout-ms #f #f))))

  ;; doorway-open-writer!, doorway-open-readers! : Doorway -> Void
  ;; Each makes its worker. Raises &db-refused, with the line, when a set-up
  ;; refuses the file.
  (define (doorway-open-writer! d)
    (doorway-writer-set! d
      (make-worker (writer-set-up d) (doorway-write-cap d) 1 doorway-tear-down)))

  (define (doorway-open-readers! d)
    (doorway-reader-set! d
      (make-worker (reader-set-up d) (doorway-read-cap d) (doorway-readers d)
                   doorway-tear-down)))

  ;; writer-set-up, reader-set-up : Doorway -> (-> (Boxof (U Database #f)))
  ;; A thread's set-up thunk. The real workers and the doubles both take
  ;; theirs from here, so a test on the doubles holds the real ones' modes.
  (define (writer-set-up d)
    (lambda ()
      (doorway-set-up (doorway-path d) 'read-write (doorway-migrations d)
                      (doorway-busy-ms d))))

  (define (reader-set-up d)
    (lambda ()
      (doorway-set-up (doorway-path d) 'read-only (doorway-migrations d)
                      (doorway-busy-ms d))))

  ;; doorway-stop-readers!, doorway-stop-writer! : Doorway -> Void
  ;; Stops the worker if it was made; a worker not made is nothing to stop.
  (define (doorway-stop-readers! d)
    (let ((w (doorway-reader d)))
      (when w (doorway-reader-set! d #f) (worker-stop! w))))

  (define (doorway-stop-writer! d)
    (let ((w (doorway-writer d)))
      (when w (doorway-writer-set! d #f) (worker-stop! w))))

  ;; make-test-doorway : String (Listof Migration) [Natural] -> Doorway
  ;; On circuit's doubles: one write thread and one read thread, no queue,
  ;; each call waiting for its answer. The optional argument is the busy
  ;; timeout in ms. The doubles are made now; stop them with the two stops.
  (define make-test-doorway
    (case-lambda
      ((path ms) (make-test-doorway path ms busy-timeout-ms))
      ((path ms busy-ms)
       (let ((d (%make-doorway path 1 ms 0 0 busy-ms #f #f)))
         (doorway-writer-set! d
           (make-test-worker (writer-set-up d) doorway-tear-down))
         (guard (e (#t (doorway-stop-writer! d) (raise e)))
           (doorway-reader-set! d
             (make-test-worker (reader-set-up d) doorway-tear-down)))
         d))))

  ;; db-write, db-read : Doorway (Tx -> Any) -> Any
  ;; In a handler; one write (read) transaction, run by the table. The job's
  ;; values come back, its raise is raised here as it was.
  (define (db-write d job)
    (let ((latest (latest-version (doorway-migrations d))))
      (worker-call (doorway-writer d)
        (lambda (b)
          (let-values (((state command) (write-start latest)))
            (run-job! write-step state (make-job-shell b) job))))))

  ;; The prototype: a cell for the read, and a handler around worker-call.
  ;; worker-call's own handler has already stepped the abandon when this
  ;; one sees the raise; the raise goes on unchanged.
  (define (db-read d job)
    (let ((latest (latest-version (doorway-migrations d)))
          (c (make-read-cell)))
      (with-exception-handler
       (lambda (e)
         (cond ((deadline-passed? e) (read-cell-cancel! c 'deadline))
               ((and (client-closed? e) (proto-get 'on-close)) (read-cell-cancel! c 'closed)))
         (raise-continuable e))
       (lambda ()
         (worker-call (doorway-reader d) (read-worker-job latest c job))))))

  ;; read-worker-job : Natural ReadCell (Tx -> Any) -> ((Boxof (U Database #f)) -> Any)
  ;; What a reader thread runs for one read: the read table, with the cell
  ;; in the job's shell.
  (define (read-worker-job latest c job)
    (lambda (b)
      (let-values (((state command) (read-start latest)))
        (let ((obs (proto-get 'commands)))
          (if obs
              (run-job! read-step state (make-job-shell b c) job obs)
              (run-job! read-step state (make-job-shell b c) job))))))

  ;;; wrap-db

  (define moved-line
    (lambda (found expected)
      (string-append
       "database moved: the file is at version " (number->string found)
       " and this server expects " (number->string expected)
       "; a newer techo migrate ran beside it; database requests get 503 until the newer techo serves")))

  (define unavailable-line
    "database unavailable: a connection was closed after a failed rollback; database requests can get 503 until techo is restarted")

  ;; wrap-db : (String -> Void) -> Middleware
  ;; Answers &db-unavailable with an empty 503 and Retry-After 5. Logs the
  ;; first "moved" and the first "unavailable" it sees, each once for the
  ;; middleware's life, by one call of LOG with the line (no newline). Built as
  ;; circuit's wrap-busy is: call/cc around with-exception-handler, anything
  ;; else passed on by raise-continuable, so a deadline or a closed client
  ;; goes by.
  (define (wrap-db log)
    (unless (procedure? log)
      (assertion-violation 'wrap-db "the log is a procedure of a string" log))
    (let ((headers (list (cons "retry-after" (number->string db-retry-after))))
          (moved-logged? #f)
          (unavailable-logged? #f))
      (define (note! e)
        (case (db-unavailable-reason e)
          ((moved)
           (unless moved-logged?
             (set! moved-logged? #t)
             (log (moved-line (db-unavailable-found e)
                              (db-unavailable-expected e)))))
          ((unavailable)
           (unless unavailable-logged?
             (set! unavailable-logged? #t)
             (log unavailable-line)))))
      (lambda (handler)
        (unless (procedure? handler)
          (assertion-violation 'wrap-db "a handler is a procedure" handler))
        (lambda (req)
          (call/cc
           (lambda (k)
             (with-exception-handler
              (lambda (e)
                (if (db-unavailable? e)
                    (begin (note! e) (k (make-res 503 headers #f)))
                    (raise-continuable e)))
              (lambda () (handler req)))))))))
)

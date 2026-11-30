#!r6rs
;;; The restore-steps suite: slice 9a's table of `techo restore FILE`,
;;; (techo restore-steps). All pure.
;;;
;;;   the table      machine-problems; the rows as data; can't-happen pairs
;;;                  raise
;;;   every answer   every state reachable from the start, by every answer
;;;                  its command can get, steps; each row's command is its
;;;                  next state's; every possible pair is produced
;;;   the contract   restore-start's input; a malformed answer; the commands'
;;;                  paths
;;;   refusals       each one: its status, its lines, and no command that
;;;                  changes a file before it
;;;   going on       a live file that is no database, an empty one, a newer
;;;                  Techo one
;;;   happy paths    a live file; a -shm left; no live file; an older backup,
;;;                  with and without the restores table; a part left by an
;;;                  earlier run, whole or not, always removed and copied
;;;                  again: no path places a part this run did not copy
;;;   failures       after the copy began: the copy removed, and the lines
;;;                  say where the old database is
;;;   kills          the model (tests/restore-model.sls): a kill after every
;;;                  command of every happy path, then a second run with the
;;;                  same FILE or another; the explorer, with kills between
;;;                  and inside commands, a failed command, either FILE
;;;   the diagram    .plans/machines/restore.md is what the table renders
;;;
;;; Everything that can raise is computed under `attempt` or `raised-who`,
;;; and a raise comes out as a value the expectation never is.
(import (rnrs)
        (srfi :64)
        (techo-testing)
        (techo machine)
        (techo restore-steps)
        (restore-model))

(define runner (test-runner-simple))
(test-runner-current runner)

;; attempt : (-> A) -> (U A (List 'raised String))
(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

;; raised-who : (-> Any) -> (U 'no-raise Symbol (List 'other String))
(define (raised-who thunk)
  (guard (e ((who-condition? e) (condition-who e))
            (#t (list 'other (describe e))))
    (thunk)
    'no-raise))

;; raised-info : (-> Any) -> (U 'no-raise (List Symbol (Listof Any)) (List 'other String))
(define (raised-info thunk)
  (guard (e ((and (who-condition? e) (irritants-condition? e))
             (list (condition-who e) (condition-irritants e)))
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

(define (s+ . xs) (apply string-append xs))

;; pairs-diff : (Listof A) (Listof A) -> (Listof A)    the XS not in YS
(define (pairs-diff xs ys) (filter (lambda (p) (not (member p ys))) xs))

;;; The paths, written out here and not computed by the library

(define T #x74656368)                   ; "tech", Techo's application id
(define FILE "/b/backup.db")
(define LIVE "/v/techo.db")
(define LW "/v/techo.db-wal")
(define LS "/v/techo.db-shm")
(define LJ "/v/techo.db-journal")
(define PART "/v/techo.db.part")
(define PJ "/v/techo.db.part-journal")
(define PW "/v/techo.db.part-wal")
(define PS "/v/techo.db.part-shm")
(define PREFIX "/v/techo.db.before-restore-")
(define ASIDE "/v/techo.db.before-restore-t1")
(define ASIDE-SHM "/v/techo.db.before-restore-t1-shm")
(define ASIDE0 "/v/techo.db.before-restore-t0")
(define DIR "/v")

;; input : Natural -> RestoreInput      the binary's latest version
(define (input latest) (list FILE LIVE latest "t1"))
(define IN (input 10))

(define LOOK (list 'look FILE LIVE LW LS LJ PART PJ PW PS PREFIX))
(define INSPECT-BACKUP (list 'inspect-backup FILE))
(define PROBE (list 'probe LIVE LW LS LJ))
(define REMOVE (list 'remove PART PJ PW PS))
(define COPY (list 'copy FILE PART))
(define MARK (list 'mark PART))
(define SET-WAL (list 'set-wal PART))
(define INSPECT-PART (list 'inspect-part PART PJ PW))
(define MOVE-SHM (list 'rename LS ASIDE-SHM))
(define MOVE-ASIDE (list 'rename LIVE ASIDE))
(define PLACE (list 'rename PART LIVE))
(define SYNC (list 'sync-directory DIR))

;; end : Natural (Listof String) (Listof String) -> Command
(define (end status out err) (list 'end status out err))

;;; The answers

;; plist-get : (Listof Any) Symbol Any -> Any
(define (plist-get plist key default)
  (cond ((null? plist) default)
        ((eq? (car plist) key) (cadr plist))
        (else (plist-get (cddr plist) key default))))

;; seen : plist -> Event
;; The look's answer. By default FILE is there ('f), the live file is
;; there ('l) with a Techo header at version 10, and nothing else is.
(define (seen . plist)
  (let ((get (lambda (k d) (plist-get plist k d))))
    (list 'seen
          (list (get 'file 'f) (get 'live 'l) (get 'lw #f) (get 'ls #f) (get 'lj #f)
                (get 'part #f) (get 'pj #f) (get 'pw #f) (get 'ps #f))
          (get 'header (list T 10 5))
          (get 'asides '()))))

;; nothing-live : plist -> Event      the look's answer with no live file
(define (nothing-live . plist)
  (apply seen 'live #f 'header #f plist))

(define (backup-read v) (list 'read T v "ok"))

;; part-read : plist -> Event      inspect-part's answer, whole by default
(define (part-read . plist)
  (let ((get (lambda (k d) (plist-get plist k d))))
    (list 'read (get 'mode 'wal) (get 'id T) (get 'version 10) (get 'check "ok")
          (get 'journal #f) (get 'wal #f))))

(define HELD '(held #f #f #f))
(define DONE '(done))
(define (failed why) (list 'failed why))

;;; The driver

;; run : RestoreInput (Listof Event) -> (U (List (Listof Command) State) (List 'raised String))
;; The commands, the start's included, and the state the last event left.
(define (run in events)
  (attempt
   (lambda ()
     (let ((s0 (restore-start in)))
       (let loop ((s s0) (cmds (list (restore-command s0))) (es events))
         (if (null? es)
             (list (reverse cmds) s)
             (let-values (((s2 c) (restore-step s (car es))))
               (loop s2 (cons c cmds) (cdr es)))))))))

;; commands : RestoreInput (Listof Event) -> (U (Listof Command) (List 'raised String))
(define (commands in events)
  (let ((r (run in events)))
    (if (eq? (car r) 'raised) r (car r))))

(define changing '(remove copy mark set-wal rename sync-directory))

;; refusal-test : String RestoreInput (Listof Event) (Listof String) -> Void
;; The run ends at its last event: status 1, no out line, ERR, and no
;; command before the end changes a file.
(define (refusal-test name in events err)
  (test-equal name
    (list 'ended (list 1 '() err) '())
    (let ((r (run in events)))
      (if (eq? (car r) 'raised)
          r
          (let ((cmds (car r)) (s (cadr r)))
            (list (car s)
                  (attempt (lambda () (restore-result s)))
                  (filter (lambda (c) (memq (car c) changing)) cmds)))))))

;; path-test : String RestoreInput (Listof Event) (Listof Command) -> Void
(define (path-test name in events expected)
  (test-equal name expected (commands in events)))

;; The happy path over a live file, by its prefixes.
(define to-probe (list (seen) (backup-read 10)))
(define to-copy (append to-probe (list HELD DONE)))
(define to-check (append to-copy (list DONE '(written) DONE)))
(define to-probe-again (append to-check (list (part-read))))
(define to-move (append to-probe-again (list HELD)))
(define to-place (append to-move (list DONE)))
(define happy (append to-place (list DONE DONE)))
(define happy-commands
  (list LOOK INSPECT-BACKUP PROBE REMOVE COPY MARK SET-WAL INSPECT-PART PROBE
        MOVE-ASIDE PLACE SYNC))
(define restored-line (s+ "restored " FILE " to " LIVE))
(define aside-line (s+ "the old database is at " ASIDE))

(test-begin "restore-steps")

;;; The table

(test-equal "the table has no problems"
  '()
  (attempt
   (lambda ()
     (machine-problems restore-machine '(looking) '(ended) restore-cant-happen))))

;; looking 6, inspecting-backup 6, probing 6, removing-part 2, copying 2,
;; marking 3, converting 2, checking-copy 3, probing-again 7,
;; moving-shm-aside 2, moving-aside 2, placing 2, syncing 2, cleaning 2.
(test-equal "the table has forty-seven rows"
  47
  (attempt (lambda () (length (machine-rows restore-machine)))))

;; reachable-without : Symbol -> (Listof Symbol)
;; The state kinds reachable from looking by the rows, never entering SKIP.
(define (reachable-without skip)
  (let loop ((seen '(looking)) (frontier '(looking)))
    (if (null? frontier)
        seen
        (let ((new (fold-left
                    (lambda (acc r)
                      (if (and (memq (car r) frontier) (not (eq? (caddr r) skip))
                               (not (memq (caddr r) seen)) (not (memq (caddr r) acc)))
                          (cons (caddr r) acc)
                          acc))
                    '() (machine-rows restore-machine))))
          (loop (append seen new) new)))))

(test-equal "no path reaches placing but through copying: a part is placed only by the run that copied it"
  '(#f #t)
  (attempt (lambda () (list (and (memq 'placing (reachable-without 'copying)) #t)
                            (and (memq 'placing (reachable-without 'no-such-state)) #t)))))

(test-equal "dropping a row is found (the check on the table can fail)"
  '((unlisted-gap probing-again busy))
  (attempt
   (lambda ()
     (filter (lambda (p) (eq? (car p) 'unlisted-gap))
             (machine-problems
              (make-machine (filter (lambda (r) (not (and (eq? (car r) 'probing-again)
                                                          (eq? (cadr r) 'busy))))
                                    (machine-rows restore-machine)))
              '(looking) '(ended) restore-cant-happen)))))

(test-equal "every can't-happen pair carries a reason"
  '()
  (attempt
   (lambda ()
     (filter (lambda (c) (not (and (= (length c) 3) (string? (caddr c))
                                   (> (string-length (caddr c)) 0))))
             restore-cant-happen))))

(test-equal "every can't-happen pair raises in machine-step, naming it"
  '()
  (attempt
   (lambda ()
     (filter (lambda (r) (not (equal? (cadr r)
                                      (list 'machine-step (list (car (car r)) (cadr (car r)))))))
             (map (lambda (c)
                    (list c (raised-info
                             (lambda ()
                               (machine-step restore-machine (cons (car c) '())
                                             (cons (cadr c) '()))))))
                  restore-cant-happen)))))

;; 14 states that take an event, 24 event kinds, 47 rows.
(test-equal "the can't-happen list is every other pair"
  289
  (attempt (lambda () (length restore-cant-happen))))

;;; Every answer, from every reachable state

;; The answers each command can get: every kind, and every branch of the
;; classifier.
(define look-answers
  (list (seen) (seen 'file #f) (seen 'file 'l) (seen 'file 'p 'part 'p)
        (seen 'file 'a 'asides (list (cons ASIDE0 'a)))
        (seen 'asides (list (cons ASIDE0 'a)))
        (seen 'header (list 123 1 5)) (seen 'header (list 0 0 7))
        (seen 'header (list 0 0 1)) (seen 'header #f) (seen 'header (list T 12 5))
        (seen 'lw 'w 'ls 's 'lj 'j) (seen 'part 'p) (seen 'part 'p 'pj 'j)
        (nothing-live) (nothing-live 'lw 'w) (nothing-live 'lj 'j) (nothing-live 'ls 's)
        (nothing-live 'part 'p) (nothing-live 'part 'p 'pj 'j) (nothing-live 'part 'p 'pw 'w)
        (nothing-live 'pj 'j 'ps 's)
        (nothing-live 'part 'p 'asides (list (cons ASIDE0 'a) (cons (s+ ASIDE0 "-shm") 's)))
        (failed "x")))

(define backup-answers
  (list (backup-read 10) (backup-read 9) (backup-read 11) (backup-read 0)
        (list 'read 7 10 "ok") (list 'read T 10 "bad") (failed "x")))

(define (booleans3 kind)
  (let ((bs '(#f #t)))
    (apply append
           (map (lambda (a)
                  (apply append
                         (map (lambda (b) (map (lambda (c) (list kind a b c)) bs)) bs)))
                bs))))

(define probe-answers
  (append (booleans3 'held) (booleans3 'not-a-database)
          (list '(busy "database is locked") '(read-only)
                '(cannot-open "unable to open database file") '(gone))))

(define part-answers
  (list (part-read) (part-read 'version 9) (part-read 'mode 'delete) (part-read 'id 7)
        (part-read 'check "bad") (part-read 'journal #t) (part-read 'wal #t)
        (failed "x")))

(define (answers-for kind)
  (case kind
    ((look) look-answers)
    ((inspect-backup) backup-answers)
    ((probe) probe-answers)
    ((inspect-part) part-answers)
    ((mark) (list '(written) '(no-table) (failed "x")))
    ((remove copy set-wal rename sync-directory) (list DONE (failed "x")))
    (else '())))

;; row-command : StateKind EventKind -> (U CommandKind #f)
(define (row-command s e)
  (let ((r (find (lambda (r) (and (eq? (car r) s) (eq? (cadr r) e)))
                 (machine-rows restore-machine))))
    (and r (cadddr r))))

(define (show x) (call-with-string-output-port (lambda (p) (write x p))))

;; answer-step : State Event -> (U (List EventKind State Command) (List 'raised String))
(define (answer-step s a)
  (attempt
   (lambda ()
     (let ((k (restore-event-kind s a)))
       (let-values (((next c) (restore-step s a)))
         (list k next c))))))

;; explore-answers : -> (List (Listof String) (Listof (Pair StateKind EventKind))
;;                         (Listof StateKind))
;; Every state reached from the start, each by every answer its command can
;; get: the problems found (a raise, a kind not possible for the state, a
;; command that is not the row's), the pairs produced, the kinds reached.
(define (explore-answers)
  (let ((visited (make-hashtable string-hash string=?))
        (problems '()) (pairs '()) (kinds '()))
    (define (possible k) (cond ((assq k restore-possible) => cdr) (else '())))
    ;; successors : State -> (Listof State)
    (define (successors s)
      (if (restore-ended? s)
          '()
          (let loop ((as (answers-for (car (restore-command s)))) (acc '()))
            (if (null? as)
                acc
                (let ((r (answer-step s (car as))))
                  (if (eq? (car r) 'raised)
                      (begin
                        (set! problems (cons (s+ (show (car s)) " " (show (car as)) ": "
                                                 (cadr r))
                                             problems))
                        (loop (cdr as) acc))
                      (let ((p (cons (car s) (car r))) (c (caddr r)))
                        (unless (member p pairs) (set! pairs (cons p pairs)))
                        (cond ((not (memq (car r) (possible (car s))))
                               (set! problems (cons (s+ (show p) ": not a possible kind")
                                                    problems)))
                              ((not (eq? (car c) (row-command (car s) (car r))))
                               (set! problems (cons (s+ (show p) ": not the row's command")
                                                    problems))))
                        (loop (cdr as) (cons (cadr r) acc)))))))))
    (let loop ((stack (list (restore-start IN))))
      (unless (null? stack)
        (let* ((s (car stack)) (key (show s)))
          (if (hashtable-contains? visited key)
              (loop (cdr stack))
              (begin
                (hashtable-set! visited key #t)
                (unless (memq (car s) kinds) (set! kinds (cons (car s) kinds)))
                (loop (append (successors s) (cdr stack))))))))
    (list (reverse problems) pairs kinds)))

(define explored (attempt explore-answers))

(test-equal "every reachable state steps on every answer its command can get"
  '()
  (if (eq? (car explored) 'raised) explored (car explored)))

(test-equal "every possible pair is produced by some answer"
  '()
  (if (eq? (car explored) 'raised)
      explored
      (pairs-diff (apply append (map (lambda (entry) (map (lambda (k) (cons (car entry) k))
                                                          (cdr entry)))
                                     restore-possible))
                  (cadr explored))))

(test-equal "every state kind is reached"
  '(checking-copy cleaning converting copying ended inspecting-backup
    looking marking moving-aside moving-shm-aside placing probing probing-again
    removing-part syncing)
  (if (eq? (car explored) 'raised)
      explored
      (list-sort (lambda (a b) (string<? (symbol->string a) (symbol->string b)))
                 (caddr explored))))

;;; The contract

(test-equal "the start looks, at every name restore needs"
  (list 'looking LOOK)
  (attempt (lambda () (let ((s (restore-start IN))) (list (car s) (restore-command s))))))

(test-equal "a relative FILE is passed on as given"
  (list 'inspect-backup "backup.db")
  (let ((r (commands (list "backup.db" LIVE 10 "t1") (list (seen)))))
    (if (eq? (car r) (quote raised)) r (cadr r))))

(test-equal "the directory synced is the live file's"
  (list 'sync-directory "/")
  (let ((r (run (list FILE "/techo.db" 10 "t1")
                (list (nothing-live) (backup-read 10) DONE DONE '(written) DONE (part-read)
                      DONE))))
    (if (eq? (car r) 'raised) r (list-ref (car r) 8))))

(for-each
 (lambda (bad)
   (test-equal (s+ "restore-start refuses " (show bad))
     'restore-start
     (raised-who (lambda () (restore-start bad)))))
 (list 'nothing (list FILE LIVE 10) (list FILE "techo.db" 10 "t1")
       (list FILE "/v/" 10 "t1") (list "" LIVE 10 "t1") (list FILE LIVE 0 "t1")
       (list FILE LIVE 10.0 "t1") (list FILE LIVE 10 "") (list FILE LIVE 10 "a/b")))

(for-each
 (lambda (x)
   (test-equal (s+ "restore-step refuses " (car x))
     'restore-step
     (raised-who (lambda () (restore-step (cadr x) (caddr x))))))
 (let ((s0 (attempt (lambda () (restore-start IN)))))
   (list (list "an answer that is no answer to the look" s0 DONE)
         (list "a look's answer with eight names" s0
               (list 'seen '(f l #f #f #f #f #f #f) (list T 10 5) '()))
         (list "a look's header that is not three integers" s0
               (list 'seen '(f l #f #f #f #f #f #f #f) '(1 2) '()))
         (list "a look's set-aside file with no name" s0
               (list 'seen '(f l #f #f #f #f #f #f #f) (list T 10 5) '((x . a))))
         (list "a failure with no reason" s0 '(failed))
         (list "an answer that is not a list" s0 'done)
         (list "a backup's read with a version that is not an integer"
               (attempt (lambda () (let-values (((s c) (restore-step s0 (seen)))) s)))
               (list 'read T "10" "ok"))
         (list "an event after the end"
               (attempt (lambda () (cadr (run IN (list '(failed "x")))))) DONE))))

(test-equal "restore-result refuses a run that has not ended"
  'restore-result
  (raised-who (lambda () (restore-result (restore-start IN)))))

(test-equal "restore-ended?: the start no, an end yes"
  '(#f #t)
  (attempt (lambda () (list (restore-ended? (restore-start IN))
                            (restore-ended? (cadr (run IN (list (failed "x")))))))))

(test-equal "a step is pure: the same events give the same run"
  #t
  (let ((a (run IN happy)) (b (run IN happy)))
    (and (not (eq? (car a) 'raised)) (equal? a b))))

;;; Refusals before anything changes

(refusal-test "the look fails" IN (list (failed "permission denied"))
  (list (s+ "cannot look at " LIVE " and " FILE ": permission denied")))
(refusal-test "FILE is missing" IN (list (seen 'file #f))
  (list (s+ FILE ": no such file")))
(refusal-test "FILE is the live file" IN (list (seen 'file 'l))
  (list (s+ FILE " is the database at TECHO_DB_PATH: give restore a backup")))
(refusal-test "FILE is restore's own copy" IN (list (seen 'file 'p 'part 'p))
  (list (s+ FILE " is restore's own unfinished copy: give restore a backup")))
(refusal-test "FILE is a set-aside file" IN
  (list (seen 'file 'a 'asides (list (cons ASIDE0 'a))))
  (list (s+ FILE " was set aside by an earlier restore: copy it to another name, then restore the copy")))
(refusal-test "the live file is another program's database (R1)" IN
  (list (seen 'header (list 123 1 5)))
  (list (s+ LIVE " holds another program's database: move it away first")))
(refusal-test "the live file has no application id and holds tables (R1)" IN
  (list (seen 'header (list 0 0 7)))
  (list (s+ LIVE " holds another program's database: move it away first")))
(refusal-test "no live file, and its -wal left (change 5)" IN (list (nothing-live 'lw 'w))
  (list (s+ LW " is left with no database at " LIVE ": move it away, then run restore again")))
(refusal-test "no live file, and its -journal left (change 5)" IN (list (nothing-live 'lj 'j))
  (list (s+ LJ " is left with no database at " LIVE ": move it away, then run restore again")))
(refusal-test "FILE is not a database" IN (list (seen) (failed "file is not a database"))
  (list (s+ "cannot read " FILE " as a database: file is not a database")))
(refusal-test "FILE is not Techo's" IN (list (seen) (list 'read 7 10 "ok"))
  (list (s+ FILE " is not a Techo database")))
(refusal-test "FILE has Techo's id and version 0" IN (list (seen) (backup-read 0))
  (list (s+ FILE " is not a Techo database")))
(refusal-test "FILE is newer than this binary" IN (list (seen) (backup-read 11))
  (list (s+ FILE " is at version 11, newer than this binary's 10: restore it with a newer techo")))
(refusal-test "FILE fails quick_check" IN (list (seen) (list 'read T 10 "row 3 missing from index"))
  (list (s+ FILE " fails its check: row 3 missing from index")))
(refusal-test "a server holds the live file" IN (append to-probe (list '(busy "database is locked")))
  (list (s+ LIVE ": the database is in use: stop the server first")))
(refusal-test "the live file cannot be written, so the probe proves nothing (change 6)" IN
  (append to-probe (list '(read-only)))
  (list (s+ "cannot write " LIVE ", so cannot tell whether a server holds it: run restore as the server's user")))
(refusal-test "the live file cannot be opened" IN
  (append to-probe (list '(cannot-open "unable to open database file")))
  (list (s+ "cannot open " LIVE ": unable to open database file")))
(refusal-test "the live file went away before the probe" IN (append to-probe (list '(gone)))
  (list (s+ LIVE " went away while restore ran: run restore again")))
(refusal-test "a -wal is still beside the live file after the probe (change 5)" IN
  (append to-probe (list '(held #t #f #f)))
  (list (s+ LW " is left beside " LIVE ": move it away, then run restore again")))
(refusal-test "a -journal is still beside the live file after the probe (change 5)" IN
  (append to-probe (list '(held #f #t #t)))
  (list (s+ LJ " is left beside " LIVE ": move it away, then run restore again")))
(refusal-test "a -journal beside a live file that is no database" IN
  (append to-probe (list '(not-a-database #f #f #t)))
  (list (s+ LJ " is left beside " LIVE ": move it away, then run restore again")))
(refusal-test "with no live file, a refusal names the databases set aside" IN
  (list (nothing-live 'asides (list (cons ASIDE0 'a) (cons (s+ ASIDE0 "-shm") 's)))
        (backup-read 11))
  (list (s+ FILE " is at version 11, newer than this binary's 10: restore it with a newer techo")
        (s+ "an earlier restore set a database aside at " ASIDE0)))

(path-test "a stale part that cannot be removed: ends, nothing else done" IN
  (append to-probe (list HELD (failed "permission denied")))
  (list LOOK INSPECT-BACKUP PROBE REMOVE
        (end 1 '() (list (s+ "cannot remove " PART " left by an earlier restore: permission denied")))))

;;; Going on

(path-test "a live file that is no database is probed, not refused (R1)" IN
  (list (seen 'header #f) (backup-read 10) '(not-a-database #f #f #f))
  (list LOOK INSPECT-BACKUP PROBE REMOVE))
(path-test "an empty live file with no id is probed, not refused" IN
  (list (seen 'header (list 0 0 1)) (backup-read 10))
  (list LOOK INSPECT-BACKUP PROBE))
(path-test "a live file newer than this binary is probed: it is set aside, not lost" IN
  (list (seen 'header (list T 12 5)) (backup-read 10))
  (list LOOK INSPECT-BACKUP PROBE))
(path-test "a live -shm alone, with no live file, is no refusal" IN
  (list (nothing-live 'ls 's) (backup-read 10))
  (list LOOK INSPECT-BACKUP REMOVE))
(path-test "a live -wal beside a live file is left to the probe" IN
  (list (seen 'lw 'w 'ls 's) (backup-read 10) '(held #f #t #f))
  (list LOOK INSPECT-BACKUP PROBE REMOVE))

;;; Happy paths

(path-test "a live file: probe, copy, mark, WAL, check, probe again, set aside, place, sync"
  IN happy
  (append happy-commands (list (end 0 (list restored-line aside-line) '()))))

(path-test "a -shm left after the second probe moves aside first, with its file"
  IN (append to-probe-again (list '(held #f #t #f) DONE DONE DONE DONE))
  (append (list LOOK INSPECT-BACKUP PROBE REMOVE COPY MARK SET-WAL INSPECT-PART PROBE
                MOVE-SHM MOVE-ASIDE PLACE SYNC)
          (list (end 0 (list restored-line aside-line) '()))))

(path-test "no live file: no probe, nothing set aside"
  IN (list (nothing-live) (backup-read 10) DONE DONE '(written) DONE (part-read) DONE DONE)
  (list LOOK INSPECT-BACKUP REMOVE COPY MARK SET-WAL INSPECT-PART PLACE SYNC
        (end 0 (list restored-line) '())))

(path-test "no live file, earlier set-aside files: the ending names the databases"
  IN (list (nothing-live 'asides (list (cons ASIDE0 'a) (cons (s+ ASIDE0 "-shm") 's)))
           (backup-read 10) DONE DONE '(written) DONE (part-read) DONE DONE)
  (list LOOK INSPECT-BACKUP REMOVE COPY MARK SET-WAL INSPECT-PART PLACE SYNC
        (end 0 (list restored-line (s+ "an earlier restore set a database aside at " ASIDE0))
             '())))

(path-test "an older backup with the restores table: the last line says to migrate"
  (input 11)
  (list (seen) (backup-read 10) HELD DONE DONE '(written) DONE (part-read) HELD DONE DONE DONE)
  (append happy-commands
          (list (end 0 (list restored-line aside-line
                             "the backup is at version 10 and this binary at 11: run `techo migrate`")
                     '()))))

(path-test "an older backup with no restores table: no mark, and the migrate line"
  IN
  (list (seen) (backup-read 9) HELD DONE DONE '(no-table) DONE (part-read 'version 9) HELD
        DONE DONE DONE)
  (append happy-commands
          (list (end 0 (list restored-line aside-line
                             "the backup is at version 9 and this binary at 10: run `techo migrate`")
                     '()))))

;; The owner's ruling (2026-11-30): no resume. A part an earlier run left,
;; whole or not, of any version, is removed with its side files and FILE is
;; copied again: the part may be a copy of another FILE.
(for-each
 (lambda (x)
   (path-test (s+ "no live file and a part left: removed unopened, FILE copied again: " (car x))
     IN (append (list (cadr x) (backup-read (caddr x))) (list DONE DONE))
     (list LOOK INSPECT-BACKUP REMOVE COPY MARK)))
 (list (list "a whole part, an earlier set-aside file"
             (nothing-live 'part 'p 'asides (list (cons ASIDE0 'a))) 10)
       (list "a whole part of an older backup" (nothing-live 'part 'p) 9)
       (list "a part with its journal" (nothing-live 'part 'p 'pj 'j) 10)
       (list "a part with its -wal and -shm" (nothing-live 'part 'p 'pw 'w 'ps 's) 10)
       (list "a part's journal alone" (nothing-live 'pj 'j) 10)))

(path-test "no live file and a whole part: the ending names the set-aside file, not the part"
  IN (list (nothing-live 'part 'p 'asides (list (cons ASIDE0 'a))) (backup-read 10)
           DONE DONE '(written) DONE (part-read) DONE DONE)
  (list LOOK INSPECT-BACKUP REMOVE COPY MARK SET-WAL INSPECT-PART PLACE SYNC
        (end 0 (list restored-line (s+ "an earlier restore set a database aside at " ASIDE0))
             '())))

(path-test "a live file and a part: the part is removed after the probe, whole or not"
  IN (list (seen 'part 'p) (backup-read 10) HELD DONE)
  (list LOOK INSPECT-BACKUP PROBE REMOVE COPY))

;;; Failures after the copy began

(path-test "the copy fails: the part is removed, the line says why"
  IN (append to-copy (list (failed "disk full") DONE))
  (list LOOK INSPECT-BACKUP PROBE REMOVE COPY REMOVE
        (end 1 '() (list (s+ "cannot copy " FILE " to " PART ": disk full")))))

(path-test "the mark fails: the part is removed"
  IN (append to-copy (list DONE (failed "x") DONE))
  (list LOOK INSPECT-BACKUP PROBE REMOVE COPY MARK REMOVE
        (end 1 '() (list (s+ "cannot write a new restore mark in " PART ": x")))))

(path-test "WAL cannot be set: the part is removed"
  IN (append to-copy (list DONE '(written) (failed "x") DONE))
  (list LOOK INSPECT-BACKUP PROBE REMOVE COPY MARK SET-WAL REMOVE
        (end 1 '() (list (s+ "cannot set WAL mode on " PART ": x")))))

(for-each
 (lambda (x)
   (path-test (s+ "the copy is not sound, " (car x) ": the part is removed")
     IN (append to-check (list (cadr x) DONE))
     (list LOOK INSPECT-BACKUP PROBE REMOVE COPY MARK SET-WAL INSPECT-PART REMOVE
           (end 1 '() (list (s+ "the copy " PART " is not sound: " (caddr x)))))))
 (list (list "unreadable" (failed "malformed") "cannot read it: malformed")
       (list "not in WAL" (part-read 'mode 'delete) "it is not in WAL mode")
       (list "not Techo's" (part-read 'id 7) "it is not a Techo database")
       (list "another version" (part-read 'version 9) "it is at version 9, not the backup's 10")
       (list "its check" (part-read 'check "bad page") "its check says: bad page")
       (list "a journal" (part-read 'journal #t) "a journal is left beside it")
       (list "a -wal" (part-read 'wal #t) "a -wal is left beside it")))

(for-each
 (lambda (x)
   (path-test (s+ "the second probe (change 7), " (car x) ": the part is removed")
     IN (append to-probe-again (list (cadr x) DONE))
     (list LOOK INSPECT-BACKUP PROBE REMOVE COPY MARK SET-WAL INSPECT-PART PROBE REMOVE
           (end 1 '() (list (caddr x))))))
 (list (list "busy" '(busy "database is locked")
             (s+ LIVE ": the database is in use: stop the server first"))
       (list "read-only" '(read-only)
             (s+ "cannot write " LIVE ", so cannot tell whether a server holds it: run restore as the server's user"))
       (list "cannot open" '(cannot-open "x") (s+ "cannot open " LIVE ": x"))
       (list "gone" '(gone) (s+ LIVE " went away while restore ran: run restore again"))
       (list "a -wal left" '(held #t #f #f)
             (s+ LW " is left beside " LIVE ": move it away, then run restore again"))))

(path-test "the -shm cannot be moved: the part is removed, the live file stays"
  IN (append to-probe-again (list '(held #f #t #f) (failed "x") DONE))
  (list LOOK INSPECT-BACKUP PROBE REMOVE COPY MARK SET-WAL INSPECT-PART PROBE MOVE-SHM REMOVE
        (end 1 '() (list (s+ "cannot move " LS " to " ASIDE-SHM ": x")))))

(path-test "the live file cannot be moved aside: the part is removed"
  IN (append to-move (list (failed "x") DONE))
  (append (list LOOK INSPECT-BACKUP PROBE REMOVE COPY MARK SET-WAL INSPECT-PART PROBE MOVE-ASIDE)
          (list REMOVE (end 1 '() (list (s+ "cannot move " LIVE " to " ASIDE ": x"))))))

(path-test "the cleaning fails too: both lines, status 1"
  IN (append to-copy (list (failed "disk full") (failed "permission denied")))
  (list LOOK INSPECT-BACKUP PROBE REMOVE COPY REMOVE
        (end 1 '() (list (s+ "cannot copy " FILE " to " PART ": disk full")
                         (s+ "cannot remove the unfinished copy " PART ": permission denied")))))

(define placed-commands
  (list LOOK INSPECT-BACKUP PROBE REMOVE COPY MARK SET-WAL INSPECT-PART PROBE MOVE-ASIDE PLACE))
(define put-line (s+ "cannot put " PART " at " LIVE ": x"))
(define nothing-line (s+ "nothing is at " LIVE " now: run restore again"))

(path-test "the rename into place fails after the move aside: the copy is removed, the old file named"
  IN (append to-place (list (failed "x") DONE))
  (append placed-commands
          (list REMOVE (end 1 '() (list put-line aside-line nothing-line)))))

(path-test "the rename into place fails after the move aside: earlier set-aside files named too"
  IN (append (list (seen 'asides (list (cons ASIDE0 'a)))) (cdr to-place) (list (failed "x") DONE))
  (append placed-commands
          (list REMOVE
                (end 1 '() (list put-line aside-line nothing-line
                                 (s+ "an earlier restore set a database aside at " ASIDE0))))))

(path-test "the rename into place fails, and the copy cannot be removed: every line"
  IN (append to-place (list (failed "x") (failed "y")))
  (append placed-commands
          (list REMOVE
                (end 1 '() (list put-line aside-line nothing-line
                                 (s+ "cannot remove the unfinished copy " PART ": y"))))))

(path-test "the rename into place fails with no live file: the copy is removed"
  IN (list (nothing-live 'asides (list (cons ASIDE0 'a))) (backup-read 10) DONE DONE '(written)
           DONE (part-read) (failed "x") DONE)
  (list LOOK INSPECT-BACKUP REMOVE COPY MARK SET-WAL INSPECT-PART PLACE REMOVE
        (end 1 '() (list put-line nothing-line
                         (s+ "an earlier restore set a database aside at " ASIDE0)))))

(path-test "the directory sync fails: the restore is in place, status 1, the line says so"
  IN (append to-place (list DONE (failed "x")))
  (append happy-commands
          (list (end 1 (list restored-line aside-line)
                     (list (s+ "cannot sync the directory " DIR
                               ": x: the restore may not survive a power cut"))))))

;;; The model: kills, then a second run

(define OTHER "/b/other.db")
(define BACKUPS (list (list FILE 'backup '(backup 10 #t)) (list OTHER 'other '(backup 10 #t))))
(define model-start (attempt (lambda () (cadr (car model-starts)))))

;; head : Any Natural -> Any     a string's first N characters, else itself
(define (head m n)
  (if (and (string? m) (>= (string-length m) n)) (substring m 0 n) m))

(test-equal "the model: one run over a live file leaves its own copy at LIVE, the old file aside"
  (list 0 (list (car BACKUPS) (cadr BACKUPS)
                (list LIVE 'copy (list 'copy 'wal 10 #t #t FILE 1))
                (list ASIDE 'old '(old))))
  (attempt
   (lambda ()
     (let* ((entry (car model-starts))
            (r (model-run (cadr entry) (cadr entry)
                          (restore-start (model-input 1 (caddr entry) FILE)) 1)))
       (list (car (restore-result (caddr r))) (cadr r))))))

(test-equal "the model's invariant finds a copy at LIVE that is not in WAL"
  "LIVE holds a partial or wrong database"
  (head (attempt
         (lambda ()
           (model-invariant model-start
                            (apply model-disk (list LIVE 'copy (list 'copy 'rollback 10 #t #t FILE 1))
                                   (list ASIDE 'old '(old)) BACKUPS)
                            (restore-start IN))))
        38))

(test-equal "the model's invariant finds a whole copy at LIVE with the backup's own mark"
  "LIVE holds a partial or wrong database"
  (head (attempt
         (lambda ()
           (model-invariant model-start
                            (apply model-disk (list LIVE 'copy (list 'copy 'wal 10 #t #f FILE 1))
                                   (list ASIDE 'old '(old)) BACKUPS)
                            (restore-start IN))))
        38))

(test-equal "the model's invariant finds the old database lost"
  "the old database is lost, or in two places"
  (attempt (lambda () (model-invariant model-start (apply model-disk BACKUPS) (restore-start IN)))))

(test-equal "the model's final check finds the old database still at LIVE"
  "the run ended with status 1"
  (head (attempt
         (lambda ()
           (model-final-check model-start model-start
                              (cadr (run IN (append to-probe (list '(busy "x"))))) FILE 1)))
        27))

(test-equal "the model's final check finds a copy of the other FILE at LIVE"
  (s+ "LIVE holds a copy of " FILE ", not of " OTHER)
  (attempt
   (lambda ()
     (model-final-check model-start
                        (apply model-disk (list LIVE 'copy (list 'copy 'wal 10 #t #t FILE 1))
                               (list ASIDE 'old '(old)) BACKUPS)
                        (cadr (run IN happy)) OTHER 2))))

(test-equal "the model's final check finds an earlier run's copy at LIVE"
  "LIVE holds run 1's copy, not run 2's"
  (attempt
   (lambda ()
     (model-final-check model-start
                        (apply model-disk (list LIVE 'copy (list 'copy 'wal 10 #t #t FILE 1))
                               (list ASIDE 'old '(old)) BACKUPS)
                        (cadr (run IN happy)) FILE 2))))

;; The refusals the person must clear: every run refuses, changes nothing,
;; and names what to move. A run that went on would place the copy beside
;; a side file that is not its own, or move another program's database.
(for-each
 (lambda (x)
   (test-equal (s+ "the model: a run rightly refuses, nothing changed: " (car x))
     (list 'refused-unchanged (caddr x))
     (let* ((start (cadr x))
            (r (attempt (lambda () (model-run start start
                                              (restore-start (model-input 1 10 FILE)) 1)))))
       (cond ((not (eq? (car r) 'ok)) r)
             ((and (= (car (restore-result (caddr r))) 1) (equal? (cadr r) start))
              (list 'refused-unchanged (caddr (restore-result (caddr r)))))
             (else (list 'not-refused (cadr r) (restore-result (caddr r))))))))
 (let ((backup10 (list FILE 'backup '(backup 10 #t))) (old (list LIVE 'old '(old))))
   (list (list "no live file, a -journal of no file here"
               (model-disk backup10 (list LJ 'side '(journal stray)))
               (list (s+ LJ " is left with no database at " LIVE
                         ": move it away, then run restore again")))
         (list "a live file, a -journal that is not its own"
               (model-disk old backup10 (list LJ 'side '(journal stray)))
               (list (s+ LJ " is left beside " LIVE ": move it away, then run restore again")))
         (list "a live file, a -wal that is not its own"
               (model-disk old backup10 (list LW 'side '(wal stray)))
               (list (s+ LW " is left beside " LIVE ": move it away, then run restore again")))
         (list "another program's database at LIVE"
               (model-disk backup10 (list LIVE 'foreign '(foreign)))
               (list (s+ LIVE " holds another program's database: move it away first"))))))

(for-each
 (lambda (entry)
   (test-equal (s+ "kills: after every command of the happy path, a second run of the same FILE ends well: "
                   (car entry))
     '()
     (attempt (lambda () (model-prefix-kills entry FILE)))))
 model-starts)

;; The bug the owner's ruling closes: a whole part a killed run left was
;; placed by the next run, whatever FILE it named.
(for-each
 (lambda (entry)
   (test-equal (s+ "kills: after every command of the happy path, a second run of ANOTHER FILE puts that FILE at LIVE: "
                   (car entry))
     '()
     (attempt (lambda () (model-prefix-kills entry OTHER)))))
 model-starts)

(for-each
 (lambda (entry)
   (test-equal (s+ "explorer, two kills, one failed command, either FILE: " (car entry))
     'ok
     (let ((r (attempt (lambda () (model-explore entry 2 1)))))
       (if (and (pair? r) (eq? (car r) 'ok)) 'ok r))))
 model-starts)

;;; The diagram, held to its file

(test-equal ".plans/machines/restore.md is what the table renders"
  (attempt (lambda () (restore-document)))
  (read-file ".plans/machines/restore.md"))

(test-equal "the restore document shows the diagram and the rows"
  '(#t #t #t #t)
  (let ((doc (attempt (lambda () (restore-document)))))
    (map (lambda (needle) (and (string? doc) (string-index-of doc needle) #t))
         (list "Generated from the table in `src/techo/restore-steps.sls`. Do not edit.\n"
               "stateDiagram-v2\n"
               "    checking-copy --> probing-again: whole\n"
               "| placing | failed | cleaning | remove |\n"))))

(test-end "restore-steps")

(exit (suite-exit-status runner))

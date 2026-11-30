#!r6rs
;;; The restore-steps suite: slice 9a's table of `techo restore FILE`,
;;; (techo restore-steps), as the fix round left it. All pure.
;;;
;;;   the table      machine-problems; the rows as data; can't-happen pairs
;;;                  raise
;;;   every answer   every state reachable from the start, by every answer
;;;                  its command can get, steps; each row's command is its
;;;                  next state's; every possible pair is produced
;;;   the contract   restore-start's input; a malformed answer; the commands'
;;;                  paths
;;;   refusals       each one: its status, its lines, and no command that
;;;                  changes a file before it; the run lock busy; FILE one of
;;;                  live's side files, a dead part's, a set-aside file's
;;;                  side file, by identity and by name (B); a link to
;;;                  nothing at live; a directory that cannot be written (C)
;;;   going on       a live file that is no database, an empty one, a newer
;;;                  Techo one; the lock unsupported or failed, with its note
;;;   happy paths    a live file; no live file; an older backup, with and
;;;                  without the restores table; dead parts removed with the
;;;                  lock held, left with a note without it; every ending
;;;                  names the set-aside databases the look saw (A); the link
;;;                  note (V1); the owner note (V3)
;;;   failures       after the copy began: the copy removed, the hold let go
;;;                  of first, and the lines say where the old database is
;;;   the model      tests/restore-model.sls: kills after every command,
;;;                  then a second run; the explorer, with kills, failures,
;;;                  a foreign connection, a second run against the lock;
;;;                  two runs interleaved with the lock unsupported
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

;; A failing test shows what it expected and what it saw.
(let ((simple-end (test-runner-on-test-end runner)))
  (test-runner-on-test-end! runner
    (lambda (r)
      (simple-end r)
      (when (memq (test-result-kind r) '(fail xpass))
        (let ((out (current-output-port)))
          (put-string out "  expected: ") (write (test-result-ref r 'expected-value) out) (newline out)
          (put-string out "  actual:   ") (write (test-result-ref r 'actual-value) out) (newline out)
          (flush-output-port out))))))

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
(define PART "/v/techo.db.42.0123456789abcdef.part")
(define PJ "/v/techo.db.42.0123456789abcdef.part-journal")
(define PW "/v/techo.db.42.0123456789abcdef.part-wal")
(define PS "/v/techo.db.42.0123456789abcdef.part-shm")
(define PREFIX "/v/techo.db.")
(define ASIDE "/v/techo.db.before-restore-t1")
(define ASIDE-SHM "/v/techo.db.before-restore-t1-shm")
(define ASIDE-WAL "/v/techo.db.before-restore-t1-wal")
(define ASIDE-JOURNAL "/v/techo.db.before-restore-t1-journal")
(define ASIDE0 "/v/techo.db.before-restore-t0")
(define ASIDE00 "/v/techo.db.before-restore-s0")
(define DEAD "/v/techo.db.7.fedcba9876543210.part")
(define DEAD-J "/v/techo.db.7.fedcba9876543210.part-journal")
(define DIR "/v")
(define LINK "/app/techo.db")
(define OWNER (list #o600 1000 1000))

;; input : Natural -> RestoreInput      the binary's latest version
(define (input latest) (list FILE LIVE latest "t1" PART #f))
(define IN (input 10))

(define LOCK (list 'lock DIR))
(define LOOK (list 'look FILE LIVE LW LS LJ PART PJ PW PS PREFIX))
(define INSPECT-BACKUP (list 'inspect-backup FILE))
(define PROBE (list 'probe LIVE LW LS LJ))
(define REMOVE-NONE (list 'remove))
(define COPY (list 'copy FILE PART))
(define MARK (list 'mark PART))
(define SET-WAL (list 'set-wal PART))
(define INSPECT-PART (list 'inspect-part PART PJ PW))
(define OWN (list 'own PART #o600 1000 1000))
(define HOLD (list 'hold LIVE LW LS LJ))
(define SCAN (list 'scan 'l))
(define MOVE-SIDES (list 'move-sides LS ASIDE-SHM LW ASIDE-WAL LJ ASIDE-JOURNAL))
(define MOVE-ASIDE (list 'rename LIVE ASIDE))
(define RELEASE (list 'release LIVE LW LS LJ))
(define PLACE (list 'rename PART LIVE))
(define SYNC (list 'sync-directory DIR))
(define CLEAN (list 'remove PART PJ PW PS))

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
;; there ('l) with a Techo header at version 10 and OWNER, and nothing
;; else is.
(define (seen . plist)
  (let* ((get (lambda (k d) (plist-get plist k d)))
         (live (get 'live 'l)))
    (list 'seen
          (list (get 'file 'f) live (get 'lw #f) (get 'ls #f) (get 'lj #f)
                (get 'part #f) (get 'pj #f) (get 'pw #f) (get 'ps #f))
          (get 'header (list T 10 5))
          (get 'names '())
          (get 'owner (if (and live (not (and (pair? live) (eq? (car live) 'dangling)))) OWNER #f)))))

;; nothing-live : plist -> Event      the look's answer with no live file
(define (nothing-live . plist)
  (apply seen 'live #f 'header #f plist))

(define (backup-read v) (list 'read T v "ok"))

;; part-read : plist -> Event      inspect-part's answer, whole by default
(define (part-read . plist)
  (let ((get (lambda (k d) (plist-get plist k d))))
    (list 'read (get 'mode 'wal) (get 'id T) (get 'version 10) (get 'check "ok")
          (get 'journal #f) (get 'wal #f))))

(define LOCKED '(held))
(define PROBED '(held #f #f #f))
(define HELD-L '(held l))
(define SCANNED '(clear))
(define CLEAR '(released #f #f #f #f))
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

(define changing '(remove copy mark set-wal own hold move-sides rename release sync-directory))

;; refusal-test : String RestoreInput (Listof Event) (Listof String) [(Listof String)] -> Void
;; The run ends at its last event: status 1, OUT (none by default), ERR,
;; and no command before the end changes a file.
(define refusal-test
  (case-lambda
    ((name in events err) (refusal-test name in events err '()))
    ((name in events err out)
     (test-equal name
       (list 'ended (list 1 out err) '())
       (let ((r (run in events)))
         (if (eq? (car r) 'raised)
             r
             (let ((cmds (car r)) (s (cadr r)))
               (list (car s)
                     (attempt (lambda () (restore-result s)))
                     (filter (lambda (c) (and (memq (car c) changing)
                                              (not (equal? c REMOVE-NONE))))
                             cmds)))))))))

;; path-test : String RestoreInput (Listof Event) (Listof Command) -> Void
(define (path-test name in events expected)
  (test-equal name expected (commands in events)))

;; The happy path over a live file, by its prefixes.
(define to-probe (list LOCKED (seen) (backup-read 10)))
(define to-copy (append to-probe (list PROBED DONE)))
(define to-check (append to-copy (list DONE '(written) DONE)))
(define to-own (append to-check (list (part-read))))
(define to-hold (append to-own (list DONE)))
(define to-scan (append to-hold (list HELD-L)))
(define to-move (append to-scan (list SCANNED)))
(define to-aside (append to-move (list DONE)))
(define to-release (append to-aside (list DONE)))
(define to-place (append to-release (list CLEAR)))
(define happy (append to-place (list DONE DONE)))
(define happy-commands
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART OWN HOLD SCAN
        MOVE-SIDES MOVE-ASIDE RELEASE PLACE SYNC))
(define no-live-commands
  (list LOCK LOOK INSPECT-BACKUP REMOVE-NONE COPY MARK SET-WAL INSPECT-PART PLACE SYNC))
(define no-live-happy
  (list LOCKED (nothing-live) (backup-read 10) DONE DONE '(written) DONE (part-read) DONE DONE))
(define restored-line (s+ "restored " FILE " to " LIVE))
(define aside-line (s+ "the old database is at " ASIDE))
(define (earlier name) (s+ "an earlier restore set a database aside at " name))

;; with-look : (Listof Event) Event -> (Listof Event)     the events, the look's answer replaced
(define (with-look events look) (cons (car events) (cons look (cddr events))))

(test-begin "restore-steps")

;;; The table

(test-equal "the table has no problems"
  '()
  (attempt
   (lambda ()
     (machine-problems restore-machine '(locking) '(ended) restore-cant-happen))))

;; locking 3, looking 7, inspecting-backup 6, probing 6, removing-parts 2,
;; copying 2, marking 3, converting 2, checking-copy 3, owning 3, holding
;; 6, scanning 3, moving-sides 2, moving-aside 2, releasing 4, placing 3,
;; syncing 2, cleaning 2.
(test-equal "the table has sixty-one rows"
  61
  (attempt (lambda () (length (machine-rows restore-machine)))))

;; reachable-without : Symbol -> (Listof Symbol)
;; The state kinds reachable from locking by the rows, never entering SKIP.
(define (reachable-without skip)
  (let loop ((seen '(locking)) (frontier '(locking)))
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

(test-equal "no path from the hold reaches placing but through releasing; only the lock leads to the look"
  '(#f (locking))
  (attempt (lambda ()
             (list (and (memq 'placing
                              (let loop ((seen '(holding)) (frontier '(holding)))
                                (if (null? frontier)
                                    seen
                                    (let ((new (fold-left
                                                (lambda (acc r)
                                                  (if (and (memq (car r) frontier) (not (eq? (caddr r) 'releasing))
                                                           (not (memq (caddr r) seen)) (not (memq (caddr r) acc)))
                                                      (cons (caddr r) acc)
                                                      acc))
                                                '() (machine-rows restore-machine))))
                                      (loop (append seen new) new)))))
                        #t)
                   (fold-left (lambda (acc r) (if (and (eq? (caddr r) 'looking) (not (memq (car r) acc)))
                                                  (cons (car r) acc)
                                                  acc))
                              '() (machine-rows restore-machine))))))

(test-equal "the scan (F1): every path from the hold to the move of the side files passes through it; the hold's only way on is the scan, the release or the cleaning"
  '(#f (cleaning releasing scanning))
  (attempt (lambda ()
             (list (and (memq 'moving-sides
                              (let loop ((seen '(holding)) (frontier '(holding)))
                                (if (null? frontier)
                                    seen
                                    (let ((new (fold-left
                                                (lambda (acc r)
                                                  (if (and (memq (car r) frontier) (not (eq? (caddr r) 'scanning))
                                                           (not (memq (caddr r) seen)) (not (memq (caddr r) acc)))
                                                      (cons (caddr r) acc)
                                                      acc))
                                                '() (machine-rows restore-machine))))
                                      (loop (append seen new) new)))))
                        #t)
                   (list-sort (lambda (a b) (string<? (symbol->string a) (symbol->string b)))
                              (fold-left (lambda (acc r) (if (and (eq? (car r) 'holding) (not (memq (caddr r) acc)))
                                                             (cons (caddr r) acc)
                                                             acc))
                                         '() (machine-rows restore-machine)))))))

(test-equal "dropping a row is found (the check on the table can fail)"
  '((unlisted-gap holding busy))
  (attempt
   (lambda ()
     (filter (lambda (p) (eq? (car p) 'unlisted-gap))
             (machine-problems
              (make-machine (filter (lambda (r) (not (and (eq? (car r) 'holding)
                                                          (eq? (cadr r) 'busy))))
                                    (machine-rows restore-machine)))
              '(locking) '(ended) restore-cant-happen)))))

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

;; 18 states that take an event, 34 event kinds, 61 rows.
(test-equal "the can't-happen list is every other pair"
  551
  (attempt (lambda () (length restore-cant-happen))))

;;; Every answer, from every reachable state

;; The answers each command can get: every kind, and every branch of the
;; classifier.
(define look-answers
  (list (seen) (seen 'file #f) (seen 'file 'l) (seen 'file 'p 'part 'p)
        (seen 'file 'w 'lw 'w) (seen 'file 'j 'lj 'j) (seen 'file 's 'ls 's)
        (seen 'file 'a 'names (list (cons ASIDE0 'a)))
        (seen 'file 'd 'names (list (cons DEAD 'd)))
        (seen 'names (list (cons ASIDE0 'a)))
        (seen 'names (list (cons DEAD 'd) (cons DEAD-J 'dj)))
        (seen 'live (list 'dangling LIVE) 'header #f)
        (seen 'header (list 123 1 5)) (seen 'header (list 0 0 7))
        (seen 'header (list 0 0 1)) (seen 'header #f) (seen 'header (list T 12 5))
        (seen 'lw 'w 'ls 's 'lj 'j) (seen 'part 'p) (seen 'part 'p 'pj 'j)
        (nothing-live) (nothing-live 'lw 'w) (nothing-live 'lj 'j) (nothing-live 'ls 's)
        (nothing-live 'part 'p) (nothing-live 'part 'p 'pj 'j) (nothing-live 'part 'p 'pw 'w)
        (nothing-live 'pj 'j 'ps 's)
        (nothing-live 'names (list (cons ASIDE0 'a) (cons (s+ ASIDE0 "-shm") 's) (cons DEAD 'd)))
        (failed "x")))

(define lock-answers (list '(held) '(busy) '(unsupported) (failed "x")))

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
          (list '(busy "database is locked") '(read-only file) '(read-only directory)
                '(cannot-open "unable to open database file") '(gone))))

(define hold-answers
  (list '(held l) '(held other) '(not-a-database l) '(not-a-database other)
        '(busy "database is locked") '(read-only file) '(read-only directory)
        '(cannot-open "x") '(gone)))

(define release-answers
  (list CLEAR '(released #t #f #f #f) '(released #f #t #f #f) '(released #f #f #t #f)
        '(released #f #f #f #t) (failed "x")))

(define part-answers
  (list (part-read) (part-read 'version 9) (part-read 'mode 'delete) (part-read 'id 7)
        (part-read 'check "bad") (part-read 'journal #t) (part-read 'wal #t)
        (failed "x")))

(define (answers-for kind)
  (case kind
    ((lock) lock-answers)
    ((look) look-answers)
    ((inspect-backup) backup-answers)
    ((probe) probe-answers)
    ((inspect-part) part-answers)
    ((mark) (list '(written) '(no-table) (failed "x")))
    ((own) (list DONE '(not-owner "x") (failed "x")))
    ((hold) hold-answers)
    ((scan) (list SCANNED '(open 7) '(open 7 1234) '(unseen "/proc: No such file or directory")))
    ((release) release-answers)
    ((rename) (list DONE '(taken "x") (failed "x")))
    ((remove copy set-wal move-sides sync-directory) (list DONE (failed "x")))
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
  '(checking-copy cleaning converting copying ended holding inspecting-backup
    locking looking marking moving-aside moving-sides owning placing probing
    releasing removing-parts scanning syncing)
  (if (eq? (car explored) 'raised)
      explored
      (list-sort (lambda (a b) (string<? (symbol->string a) (symbol->string b)))
                 (caddr explored))))

;;; The contract

(test-equal "the start locks the live file's directory, before it looks"
  (list 'locking LOCK)
  (attempt (lambda () (let ((s (restore-start IN))) (list (car s) (restore-command s))))))

(test-equal "then it looks, at every name restore needs, and lists the names beginning with the live file's"
  (list LOCK LOOK)
  (commands IN (list LOCKED)))

(test-equal "a relative FILE is passed on as given"
  (list 'inspect-backup "backup.db")
  (let ((r (commands (list "backup.db" LIVE 10 "t1" PART #f) (list LOCKED (seen)))))
    (if (eq? (car r) (quote raised)) r (caddr r))))

(test-equal "the directory locked and the directory synced are the live file's"
  (list (list 'lock "/") (list 'sync-directory "/"))
  (let ((r (run (list FILE "/techo.db" 10 "t1" "/techo.db.1.0000000000000000.part" #f)
                (list LOCKED (nothing-live) (backup-read 10) DONE DONE '(written) DONE (part-read)
                      DONE))))
    (if (eq? (car r) 'raised) r (list (car (car r)) (list-ref (car r) 9)))))

(for-each
 (lambda (bad)
   (test-equal (s+ "restore-start refuses " (show bad))
     'restore-start
     (raised-who (lambda () (restore-start bad)))))
 (list 'nothing (list FILE LIVE 10 "t1") (list FILE LIVE 10 "t1" PART)
       (list FILE "techo.db" 10 "t1" PART #f)
       (list FILE "/v/" 10 "t1" PART #f) (list "" LIVE 10 "t1" PART #f) (list FILE LIVE 0 "t1" PART #f)
       (list FILE LIVE 10.0 "t1" PART #f) (list FILE LIVE 10 "" PART #f) (list FILE LIVE 10 "a/b" PART #f)
       (list FILE LIVE 10 "t1" "/v/techo.db.part" #f)
       (list FILE LIVE 10 "t1" "/v/other.db.42.0123456789abcdef.part" #f)
       (list FILE LIVE 10 "t1" "/v/techo.db.42.0123456789abcdeF.part" #f)
       (list FILE LIVE 10 "t1" "/v/techo.db.42.0123456789abcde.part" #f)
       (list FILE LIVE 10 "t1" "/v/techo.db..0123456789abcdef.part" #f)
       (list FILE LIVE 10 "t1" PART "") (list FILE LIVE 10 "t1" PART 'link)))

(for-each
 (lambda (x)
   (test-equal (s+ "restore-step refuses " (car x))
     'restore-step
     (raised-who (lambda () (restore-step (cadr x) (caddr x))))))
 (let* ((s0 (attempt (lambda () (restore-start IN))))
        (s1 (attempt (lambda () (let-values (((s c) (restore-step s0 LOCKED))) s))))
        (at (lambda (events) (attempt (lambda () (cadr (run IN events)))))))
   (list (list "an answer that is no answer to the lock" s0 DONE)
         (list "a lock's answer with a reason where it has none" s0 '(busy "x"))
         (list "an answer that is no answer to the look" s1 DONE)
         (list "a look's answer with eight names" s1
               (list 'seen '(f l #f #f #f #f #f #f) (list T 10 5) '() OWNER))
         (list "a look's answer with no owner" s1
               (list 'seen '(f l #f #f #f #f #f #f #f) (list T 10 5) '()))
         (list "a look's header that is not three integers" s1
               (list 'seen '(f l #f #f #f #f #f #f #f) '(1 2) '() OWNER))
         (list "a look's name with no identity" s1
               (list 'seen '(f l #f #f #f #f #f #f #f) (list T 10 5) '((x . #f)) OWNER))
         (list "a look's owner for no live file" s1
               (list 'seen '(f #f #f #f #f #f #f #f #f) #f '() OWNER))
         (list "a look's live file with no owner" s1
               (list 'seen '(f l #f #f #f #f #f #f #f) (list T 10 5) '() #f))
         (list "a look's owner of two numbers" s1
               (list 'seen '(f l #f #f #f #f #f #f #f) (list T 10 5) '() '(1 2)))
         (list "a failure with no reason" s1 '(failed))
         (list "an answer that is not a list" s1 'done)
         (list "a backup's read with a version that is not an integer"
               (at (list LOCKED (seen))) (list 'read T "10" "ok"))
         (list "a probe that failed (a probe answers in its own words)" (at to-probe) (failed "x"))
         (list "a probe's read-only with no word for what" (at to-probe) '(read-only))
         (list "a hold's held with no identity" (at to-hold) '(held))
         (list "a hold's held with the probe's three booleans" (at to-hold) '(held #f #f #f))
         (list "a hold that failed" (at to-hold) (failed "x"))
         (list "an own answered taken" (at to-own) '(taken "x"))
         (list "a release of three booleans" (at to-release) '(released #f #f #f))
         (list "a move of the side files answered taken" (at to-move) '(taken "x"))
         (list "a scan's open with no process" (at to-scan) '(open))
         (list "a scan's open with its processes out of order" (at to-scan) '(open 9 7))
         (list "a scan's open naming a process twice" (at to-scan) '(open 7 7))
         (list "a scan's open with a process that is no natural" (at to-scan) '(open -1))
         (list "a scan's open with a process that is no integer" (at to-scan) '(open 7.5))
         (list "a scan that cannot see, with no reason" (at to-scan) '(unseen))
         (list "a scan's clear with something after it" (at to-scan) '(clear 7))
         (list "a scan that failed (a scan answers in its own words)" (at to-scan) (failed "x"))
         (list "an event after the end"
               (attempt (lambda () (cadr (run IN (list '(busy)))))) DONE))))

(test-equal "restore-result refuses a run that has not ended"
  'restore-result
  (raised-who (lambda () (restore-result (restore-start IN)))))

(test-equal "restore-ended?: the start no, an end yes"
  '(#f #t)
  (attempt (lambda () (list (restore-ended? (restore-start IN))
                            (restore-ended? (cadr (run IN (list '(busy)))))))))

(test-equal "a step is pure: the same events give the same run"
  #t
  (let ((a (run IN happy)) (b (run IN happy)))
    (and (not (eq? (car a) 'raised)) (equal? a b))))

;;; Refusals before anything changes

(define busy-line
  (s+ "another techo command is using a database in " DIR
      " (a server, a backup, a migrate or another restore: restore cannot tell which): stop the server first"))

(refusal-test "the run lock is busy (V2): refused before the look" IN (list '(busy))
  (list busy-line))
(refusal-test "the look fails" IN (list LOCKED (failed "permission denied"))
  (list (s+ "cannot look at " LIVE " and " FILE ": permission denied")))
(refusal-test "FILE is missing" IN (list LOCKED (seen 'file #f))
  (list (s+ FILE ": no such file")))
(refusal-test "FILE is the live file" IN (list LOCKED (seen 'file 'l))
  (list (s+ FILE " is the database at TECHO_DB_PATH: give restore a backup")))
(refusal-test "FILE is this run's part" IN (list LOCKED (seen 'file 'p 'part 'p))
  (list (s+ FILE " is restore's own unfinished copy: give restore a backup")))
(refusal-test "FILE is a dead part (by identity)" IN (list LOCKED (seen 'file 'd 'names (list (cons DEAD 'd))))
  (list (s+ FILE " is restore's own unfinished copy: give restore a backup")))
(refusal-test "FILE is a dead part's journal (by identity)" IN
  (list LOCKED (seen 'file 'dj 'names (list (cons DEAD 'd) (cons DEAD-J 'dj))))
  (list (s+ FILE " is restore's own unfinished copy: give restore a backup")))
(refusal-test "FILE is a set-aside file" IN
  (list LOCKED (seen 'file 'a 'names (list (cons ASIDE0 'a))))
  (list (s+ FILE " was set aside by an earlier restore: copy it to another name, then restore the copy")
        (earlier ASIDE0)))
(refusal-test "FILE is a set-aside file's -shm" IN
  (list LOCKED (seen 'file 'as 'names (list (cons ASIDE0 'a) (cons (s+ ASIDE0 "-shm") 'as))))
  (list (s+ FILE " was set aside by an earlier restore: copy it to another name, then restore the copy")
        (earlier ASIDE0)))
(for-each
 (lambda (x)
   (refusal-test (s+ "FILE is the live file's " (car x) ", by identity (B): refused at the look, before any SQLite open of the live file")
     IN (list LOCKED (apply seen 'file 'side (cadr x) 'side '()))
     (list (s+ FILE " is a side file of the database at TECHO_DB_PATH: give restore a backup"))))
 (list (list "-wal" 'lw) (list "-shm" 'ls) (list "-journal" 'lj)))
(for-each
 (lambda (x)
   (refusal-test (s+ "FILE is the live file's " (car x) ", by name (B)")
     (list (cadr x) LIVE 10 "t1" PART #f) (list LOCKED (apply seen 'file 'other (caddr x) 'side '()))
     (list (s+ (cadr x) " is a side file of the database at TECHO_DB_PATH: give restore a backup"))))
 (list (list "-wal" LW 'lw) (list "-journal" LJ 'lj)))
(refusal-test "FILE is a dead part's journal, by name (B)"
  (list DEAD-J LIVE 10 "t1" PART #f) (list LOCKED (seen 'file 'x 'names (list (cons DEAD-J 'dj))))
  (list (s+ DEAD-J " is restore's own unfinished copy: give restore a backup")))
(refusal-test "the live file is a link to nothing (V1): refused at the look" IN
  (list LOCKED (seen 'live (list 'dangling LIVE) 'header #f))
  (list (s+ "cannot open " LIVE ": it is a link to nothing")))
(refusal-test "the live file is another program's database (R1)" IN
  (list LOCKED (seen 'header (list 123 1 5)))
  (list (s+ LIVE " holds another program's database: move it away first")))
(refusal-test "the live file has no application id and holds tables (R1)" IN
  (list LOCKED (seen 'header (list 0 0 7)))
  (list (s+ LIVE " holds another program's database: move it away first")))
(refusal-test "no live file, and its -wal left (change 5)" IN (list LOCKED (nothing-live 'lw 'w))
  (list (s+ LW " is left with no database at " LIVE ": move it away, then run restore again")))
(refusal-test "no live file, and its -journal left (change 5)" IN (list LOCKED (nothing-live 'lj 'j))
  (list (s+ LJ " is left with no database at " LIVE ": move it away, then run restore again")))
(refusal-test "FILE is not a database" IN (list LOCKED (seen) (failed "file is not a database"))
  (list (s+ "cannot read " FILE " as a database: file is not a database")))
(refusal-test "FILE is not Techo's" IN (list LOCKED (seen) (list 'read 7 10 "ok"))
  (list (s+ FILE " is not a Techo database")))
(refusal-test "FILE has Techo's id and version 0" IN (list LOCKED (seen) (backup-read 0))
  (list (s+ FILE " is not a Techo database")))
(refusal-test "FILE is newer than this binary" IN (list LOCKED (seen) (backup-read 11))
  (list (s+ FILE " is at version 11, newer than this binary's 10: restore it with a newer techo")))
(refusal-test "FILE fails quick_check" IN (list LOCKED (seen) (list 'read T 10 "row 3 missing from index"))
  (list (s+ FILE " fails its check: row 3 missing from index")))
(refusal-test "a server holds the live file" IN (append to-probe (list '(busy "database is locked")))
  (list (s+ LIVE ": the database is in use: stop the server first")))
(refusal-test "the live file cannot be written, so the probe proves nothing (change 6)" IN
  (append to-probe (list '(read-only file)))
  (list (s+ "cannot write " LIVE ", so cannot tell whether a server holds it: run restore as the server's user")))
(refusal-test "the live file can be written, its directory cannot (C): the line says the directory" IN
  (append to-probe (list '(read-only directory)))
  (list (s+ "cannot write the directory " DIR ", where restore makes its copy and sets the old database aside:"
            " run restore as a user who may write it")))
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
  (list LOCKED (nothing-live 'names (list (cons ASIDE0 'a) (cons (s+ ASIDE0 "-shm") 's)))
        (backup-read 11))
  (list (s+ FILE " is at version 11, newer than this binary's 10: restore it with a newer techo")
        (earlier ASIDE0)))
(refusal-test "over a live file too, every refusal after the look names the set-aside databases, oldest first (A)" IN
  (list LOCKED (seen 'names (list (cons ASIDE00 'b) (cons (s+ ASIDE00 "-wal") 'bw) (cons ASIDE0 'a)))
        (backup-read 10) '(busy "database is locked"))
  (list (s+ LIVE ": the database is in use: stop the server first") (earlier ASIDE00) (earlier ASIDE0)))

(path-test "dead parts that cannot be removed: ends, nothing else done" IN
  (append (with-look to-probe (seen 'names (list (cons DEAD 'd)))) (list PROBED (failed "permission denied")))
  (list LOCK LOOK INSPECT-BACKUP PROBE (list 'remove DEAD)
        (end 1 '() (list (s+ "cannot remove the unfinished copies an earlier restore left beside " LIVE
                             ": permission denied")))))

;;; Going on

(path-test "a live file that is no database is probed, not refused (R1)" IN
  (list LOCKED (seen 'header #f) (backup-read 10) '(not-a-database #f #f #f))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE))
(path-test "an empty live file with no id is probed, not refused" IN
  (list LOCKED (seen 'header (list 0 0 1)) (backup-read 10))
  (list LOCK LOOK INSPECT-BACKUP PROBE))
(path-test "a live file newer than this binary is probed: it is set aside, not lost" IN
  (list LOCKED (seen 'header (list T 12 5)) (backup-read 10))
  (list LOCK LOOK INSPECT-BACKUP PROBE))
(path-test "a live -shm alone, with no live file, is no refusal" IN
  (list LOCKED (nothing-live 'ls 's) (backup-read 10))
  (list LOCK LOOK INSPECT-BACKUP REMOVE-NONE))
(path-test "a live -wal beside a live file is left to the probe" IN
  (list LOCKED (seen 'lw 'w 'ls 's) (backup-read 10) '(held #f #t #f))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE))

(define unsupported-note
  (s+ "the directory " DIR " cannot be locked here: restore goes on, and relies on its own checks"
      " that no program holds the database"))

(path-test "the lock unsupported (V2): the run goes on, the note first on every ending; the dead parts are left, named"
  IN (append (list '(unsupported) (seen 'names (list (cons DEAD 'd) (cons DEAD-J 'dj))))
             (cddr happy))
  (append happy-commands
          (list (end 0 (list unsupported-note
                             (s+ "left in place, as another restore may be making them: " DEAD ", " DEAD-J)
                             restored-line aside-line)
                     '()))))

(path-test "the lock failed (the directory cannot be opened): the run goes on, the note names why; a refusal later keeps it"
  IN (list (failed "Permission denied") (seen 'file #f))
  (list LOCK LOOK
        (end 1 (list (s+ "cannot lock the directory " DIR ": Permission denied: restore goes on, and relies on"
                         " its own checks that no program holds the database"))
             (list (s+ FILE ": no such file")))))

;;; Happy paths

(path-test "a live file: lock, look, probe, copy, mark, WAL, check, own, hold, side files aside, the file aside, release, place, sync"
  IN happy
  (append happy-commands (list (end 0 (list restored-line aside-line) '()))))

(path-test "the dead parts the look saw, with the lock held, are removed before the copy, in the look's order"
  IN (with-look happy (seen 'names (list (cons ASIDE0 'a) (cons DEAD 'd) (cons DEAD-J 'dj)
                                         (cons "/v/techo.db.bak" 'u) (cons "/v/techo.db.part" 'q))))
  (append (list LOCK LOOK INSPECT-BACKUP PROBE (list 'remove DEAD DEAD-J))
          (cdr (cddddr happy-commands))
          (list (end 0 (list restored-line aside-line (earlier ASIDE0)) '()))))

(path-test "no live file: no probe, no owner, no hold, nothing set aside"
  IN no-live-happy
  (append no-live-commands (list (end 0 (list restored-line) '()))))

(path-test "no live file, earlier set-aside files: the ending names the databases"
  IN (with-look no-live-happy (nothing-live 'names (list (cons ASIDE0 'a) (cons (s+ ASIDE0 "-shm") 's))))
  (append no-live-commands (list (end 0 (list restored-line (earlier ASIDE0)) '()))))

(path-test "over a live file, earlier set-aside files: the ending names the run's own, then each earlier one, oldest first (A)"
  IN (with-look happy (seen 'names (list (cons ASIDE00 'b) (cons ASIDE0 'a) (cons (s+ ASIDE0 "-wal") 'aw))))
  (append happy-commands (list (end 0 (list restored-line aside-line (earlier ASIDE00) (earlier ASIDE0)) '()))))

(path-test "TECHO_DB_PATH a link (V1): the first line says so; every name is beside its target"
  (list FILE LIVE 10 "t1" PART LINK) happy
  (append happy-commands (list (end 0 (list (s+ LINK " is a link to " LIVE) restored-line aside-line) '()))))

(path-test "a link, refused: the first out-line still says what it is"
  (list FILE LIVE 10 "t1" PART LINK) (list LOCKED (seen 'file #f))
  (list LOCK LOOK (end 1 (list (s+ LINK " is a link to " LIVE)) (list (s+ FILE ": no such file")))))

(path-test "the owner cannot be given (V3): the restore goes on, one line says so"
  IN (append to-own (list '(not-owner "Operation not permitted") HELD-L SCANNED DONE DONE CLEAR DONE DONE))
  (append happy-commands
          (list (end 0 (list restored-line aside-line
                             (s+ "cannot give " LIVE " the old file's owner and group (uid 1000, gid 1000):"
                                 " Operation not permitted"))
                     '()))))

(path-test "an older backup with the restores table: the last line says to migrate"
  (input 11)
  (append (list LOCKED (seen) (backup-read 10)) (cdddr happy))
  (append happy-commands
          (list (end 0 (list restored-line aside-line
                             "the backup is at version 10 and this binary at 11: run `techo migrate`")
                     '()))))

(path-test "an older backup with no restores table: no mark, and the migrate line"
  IN
  (append (list LOCKED (seen) (backup-read 9) PROBED DONE DONE '(no-table) DONE (part-read 'version 9))
          (list DONE HELD-L SCANNED DONE DONE CLEAR DONE DONE))
  (append happy-commands
          (list (end 0 (list restored-line aside-line
                             "the backup is at version 9 and this binary at 10: run `techo migrate`")
                     '()))))

;; The owner's ruling (2026-11-30): no resume. A part an earlier run left,
;; whole or not, of any version, is removed with its side files and FILE is
;; copied again: the part may be a copy of another FILE.
(for-each
 (lambda (x)
   (path-test (s+ "no live file and a dead part left: removed unopened, FILE copied again: " (car x))
     IN (append (list LOCKED (cadr x) (backup-read 10)) (list DONE DONE))
     (list LOCK LOOK INSPECT-BACKUP (cons 'remove (caddr x)) COPY MARK)))
 (list (list "a whole part, an earlier set-aside file"
             (nothing-live 'names (list (cons ASIDE0 'a) (cons DEAD 'd))) (list DEAD))
       (list "a part with its journal" (nothing-live 'names (list (cons DEAD 'd) (cons DEAD-J 'dj)))
             (list DEAD DEAD-J))
       (list "a part's journal alone" (nothing-live 'names (list (cons DEAD-J 'dj))) (list DEAD-J))))

(path-test "a name like a part that is not one (a bare .part, a user's file) is never removed"
  IN (list LOCKED (nothing-live 'names (list (cons "/v/techo.db.part" 'q) (cons "/v/techo.db.x.0123456789abcdef.part" 'r)
                                             (cons "/v/techo.db.1.0123456789abcdef.partial" 'z)))
           (backup-read 10))
  (list LOCK LOOK INSPECT-BACKUP REMOVE-NONE))

;;; Failures after the copy began

(path-test "the copy fails: the part is removed, the line says why"
  IN (append to-copy (list (failed "disk full") DONE))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY CLEAN
        (end 1 '() (list (s+ "cannot copy " FILE " to " PART ": disk full")))))

(path-test "the mark fails: the part is removed"
  IN (append to-copy (list DONE (failed "x") DONE))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK CLEAN
        (end 1 '() (list (s+ "cannot write a new restore mark in " PART ": x")))))

(path-test "WAL cannot be set: the part is removed"
  IN (append to-copy (list DONE '(written) (failed "x") DONE))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL CLEAN
        (end 1 '() (list (s+ "cannot set WAL mode on " PART ": x")))))

(for-each
 (lambda (x)
   (path-test (s+ "the copy is not sound, " (car x) ": the part is removed")
     IN (append to-check (list (cadr x) DONE))
     (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART CLEAN
           (end 1 '() (list (s+ "the copy " PART " is not sound: " (caddr x)))))))
 (list (list "unreadable" (failed "malformed") "cannot read it: malformed")
       (list "not in WAL" (part-read 'mode 'delete) "it is not in WAL mode")
       (list "not Techo's" (part-read 'id 7) "it is not a Techo database")
       (list "another version" (part-read 'version 9) "it is at version 9, not the backup's 10")
       (list "its check" (part-read 'check "bad page") "its check says: bad page")
       (list "a journal" (part-read 'journal #t) "a journal is left beside it")
       (list "a -wal" (part-read 'wal #t) "a -wal is left beside it")))

(path-test "the mode cannot be given (V3): the part is removed, nothing held"
  IN (append to-own (list (failed "Operation not permitted") DONE))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART OWN CLEAN
        (end 1 '() (list (s+ "cannot give " PART " the old file's mode: Operation not permitted")))))

(for-each
 (lambda (x)
   (path-test (s+ "the hold (V2), " (car x) ": nothing is held, the part is removed")
     IN (append to-hold (list (cadr x) DONE))
     (append (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART OWN HOLD CLEAN)
             (list (end 1 '() (list (caddr x)))))))
 (list (list "busy" '(busy "database is locked")
             (s+ LIVE ": the database is in use: stop the server first"))
       (list "read-only" '(read-only file)
             (s+ "cannot write " LIVE ", so cannot tell whether a server holds it: run restore as the server's user"))
       (list "a directory that cannot be written" '(read-only directory)
             (s+ "cannot write the directory " DIR ", where restore makes its copy and sets the old database aside:"
                 " run restore as a user who may write it"))
       (list "cannot open" '(cannot-open "x") (s+ "cannot open " LIVE ": x"))
       (list "gone" '(gone) (s+ LIVE " went away while restore ran: run restore again"))))

(define changed-line
  (s+ LIVE " changed while restore ran (another restore or program put another file there): run restore again"))

;; The scan (F1, the owner's ruling of 2026-11-30): once the hold is on,
;; every other process that has the held file open is looked for.
(define (open-line pids) (s+ LIVE " is open in another program (pid " pids "): stop it, then run restore again"))
(define unseen-note
  (s+ "cannot see which programs have " LIVE " open (/proc: No such file or directory): restore goes on;"
      " make sure none has"))

(path-test "the scan finds the held file open in another program: refused, the hold let go of, the part removed, the old file not moved"
  IN (append to-scan (list '(open 4321) CLEAR DONE))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART OWN HOLD SCAN RELEASE CLEAN
        (end 1 '() (list (open-line "4321")))))

(path-test "the scan finds it open in several: each named, in order; the set-aside databases named after"
  IN (append (with-look to-scan (seen 'names (list (cons ASIDE0 'a)))) (list '(open 17 4321 65536) CLEAR DONE))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART OWN HOLD SCAN RELEASE CLEAN
        (end 1 '() (list (open-line "17, 4321, 65536") (earlier ASIDE0)))))

(path-test "the scan cannot see (no /proc): the run goes on, the note first on standard output"
  IN (append to-scan (list '(unseen "/proc: No such file or directory")) (list-tail happy (length to-move)))
  (append happy-commands (list (end 0 (list unseen-note restored-line aside-line) '()))))

(path-test "the scan cannot see, and a later step fails: the note stays on standard output, the failure on standard error"
  IN (append to-scan (list '(unseen "/proc: No such file or directory") (failed "x") CLEAR DONE))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART OWN HOLD SCAN MOVE-SIDES RELEASE CLEAN
        (end 1 (list unseen-note) (list (s+ "cannot move the side files of " LIVE " aside: x")))))

(path-test "the lock unsupported and the scan blind: both notes, the lock's first"
  IN (append (list '(unsupported)) (cdr to-scan) (list '(unseen "/proc: No such file or directory"))
             (list-tail happy (length to-move)))
  (append happy-commands (list (end 0 (list unsupported-note unseen-note restored-line aside-line) '()))))

(path-test "a live file that is no database: the hold holds nothing, and the scan runs all the same"
  IN (append to-hold (list '(not-a-database l) SCANNED DONE DONE CLEAR DONE DONE))
  (append happy-commands (list (end 0 (list restored-line aside-line) '()))))

(path-test "a live file that is no database, open in another program: refused by the scan"
  IN (append to-hold (list '(not-a-database l) '(open 99) CLEAR DONE))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART OWN HOLD SCAN RELEASE CLEAN
        (end 1 '() (list (open-line "99")))))

(path-test "the hold finds another file at the live name (V2): let go of, the part removed, nothing set aside"
  IN (append to-hold (list '(held other) '(released #t #t #t #f) DONE))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART OWN HOLD RELEASE CLEAN
        (end 1 '() (list changed-line))))

(path-test "the hold finds another file that is no database: the same"
  IN (append to-hold (list '(not-a-database other) CLEAR DONE))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART OWN HOLD RELEASE CLEAN
        (end 1 '() (list changed-line))))

(path-test "the side files cannot be moved: the hold is let go of, the part removed, the live file stays"
  IN (append to-move (list (failed "x") CLEAR DONE))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART OWN HOLD SCAN MOVE-SIDES RELEASE CLEAN
        (end 1 '() (list (s+ "cannot move the side files of " LIVE " aside: x")))))

(for-each
 (lambda (x)
   (path-test (s+ "the live file cannot be moved aside (" (car x) "): the hold let go of, the part removed")
     IN (append to-aside (list (cadr x) '(released #t #f #f #f) DONE))
     (append (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART OWN HOLD SCAN MOVE-SIDES
                   MOVE-ASIDE RELEASE CLEAN)
             (list (end 1 '() (list (s+ "cannot move " LIVE " to " ASIDE ": x")))))))
 (list (list "failed" (failed "x")) (list "the name taken" '(taken "x"))))

(path-test "a failure after the hold whose release fails too: the failure's lines alone, the part removed"
  IN (append to-move (list (failed "x") (failed "y") DONE))
  (append (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART OWN HOLD SCAN MOVE-SIDES RELEASE CLEAN)
          (list (end 1 '() (list (s+ "cannot move the side files of " LIVE " aside: x"))))))

(define placed-commands
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY MARK SET-WAL INSPECT-PART OWN HOLD SCAN MOVE-SIDES MOVE-ASIDE
        RELEASE))

(for-each
 (lambda (x)
   (path-test (s+ "after the old file is aside, the release finds " (car x) ": the copy is not placed, the old file named")
     IN (append to-release (list (cadr x) DONE))
     (append placed-commands
             (list CLEAN (end 1 '() (list (s+ (caddr x) " appeared while restore ran, after it set the old database"
                                               " aside: it did not put its copy in place")
                                          aside-line))))))
 (list (list "something at the live name" '(released #t #f #f #f) LIVE)
       (list "a -wal" '(released #f #t #f #f) LW)
       (list "a -shm" '(released #f #f #t #f) LS)
       (list "a -journal" '(released #f #f #f #t) LJ)))

(path-test "the release fails after the old file is aside: the copy is not placed, the old file named"
  IN (append to-release (list (failed "busy") DONE))
  (append placed-commands
          (list CLEAN (end 1 '() (list "cannot let go of the old database: busy: restore did not put its copy in place"
                                       aside-line)))))

(define put-line (s+ "cannot put " PART " at " LIVE ": x"))
(define nothing-line (s+ "nothing is at " LIVE " now: run restore again"))

(path-test "the rename into place fails after the move aside: the copy is removed, the old file named"
  IN (append to-place (list (failed "x") DONE))
  (append placed-commands
          (list PLACE CLEAN (end 1 '() (list put-line aside-line nothing-line)))))

(path-test "the rename into place finds the name taken: the copy is removed, the line does not say nothing is there"
  IN (append to-place (list '(taken "File exists") DONE))
  (append placed-commands
          (list PLACE CLEAN
                (end 1 '() (list (s+ "cannot put " PART " at " LIVE
                                     ": something else was put there while restore ran: File exists")
                                 aside-line)))))

(path-test "the rename into place fails after the move aside: earlier set-aside files named too"
  IN (append (with-look to-place (seen 'names (list (cons ASIDE0 'a)))) (list (failed "x") DONE))
  (append placed-commands
          (list PLACE CLEAN
                (end 1 '() (list put-line aside-line nothing-line (earlier ASIDE0))))))

(path-test "the rename into place fails, and the copy cannot be removed: every line"
  IN (append to-place (list (failed "x") (failed "y")))
  (append placed-commands
          (list PLACE CLEAN
                (end 1 '() (list put-line aside-line nothing-line
                                 (s+ "cannot remove the unfinished copy " PART ": y"))))))

(path-test "the rename into place fails with no live file: the copy is removed"
  IN (list LOCKED (nothing-live 'names (list (cons ASIDE0 'a))) (backup-read 10) DONE DONE '(written)
           DONE (part-read) (failed "x") DONE)
  (list LOCK LOOK INSPECT-BACKUP REMOVE-NONE COPY MARK SET-WAL INSPECT-PART PLACE CLEAN
        (end 1 '() (list put-line nothing-line (earlier ASIDE0)))))

(path-test "the cleaning fails too: both lines, status 1"
  IN (append to-copy (list (failed "disk full") (failed "permission denied")))
  (list LOCK LOOK INSPECT-BACKUP PROBE REMOVE-NONE COPY CLEAN
        (end 1 '() (list (s+ "cannot copy " FILE " to " PART ": disk full")
                         (s+ "cannot remove the unfinished copy " PART ": permission denied")))))

(path-test "the directory sync fails: the restore is in place, status 1, the line says so"
  IN (append to-place (list DONE (failed "x")))
  (append happy-commands
          (list (end 1 (list restored-line aside-line)
                     (list (s+ "cannot sync the directory " DIR
                               ": x: the restore may not survive a power cut"))))))

;;; The model: kills, then a second run

(define OTHER model-other)
(define BACKUPS (list (list model-file 'backup '(backup 10 #t)) (list model-other 'other '(backup 10 #t))))
(define model-start (attempt (lambda () (cadr (car model-starts)))))
(define M-ASIDE (attempt (lambda () (model-aside 1))))

;; head : Any Natural -> Any     a string's first N characters, else itself
(define (head m n)
  (if (and (string? m) (>= (string-length m) n)) (substring m 0 n) m))

(test-equal "the model: one run over a live file leaves its own copy at LIVE, the old file aside with its side files, the lock and the hold let go of"
  (list 0 '(old wal shm) #t '() '(#f #f #f))
  (attempt
   (lambda ()
     (let* ((entry (car model-starts))
            (r (model-run (cadr entry) (model-env (cadr entry))
                          (restore-start (model-input 1 (caddr entry) model-file)) 1)))
       (let ((disk (car (cadr r))))
         (list (car (restore-result (caddr r)))
               (map (lambda (suffix)
                      (let ((e (assoc (s+ M-ASIDE suffix) disk))) (and e (car (caddr e)))))
                    '("" "-wal" "-shm"))
               (equal? (model-copy-at disk) (list model-file 1))
               (filter (lambda (e) (memq (car (caddr e)) '(wal shm journal)))
                       (filter (lambda (e) (string=? (car e) (s+ model-live "-wal"))) disk))
               (cdr (cadr r))))))))

(test-equal "the model's invariant finds a copy at LIVE that is not in WAL"
  "LIVE holds a partial or wrong database"
  (head (attempt
         (lambda ()
           (model-invariant model-start
                            (model-env (apply model-disk (list model-live 'copy1 (model-copy 'rollback model-file 1 #t))
                                                   (list M-ASIDE 'old '(old)) BACKUPS))
                            (list (restore-start IN)))))
        38))

(test-equal "the model's invariant finds a whole copy at LIVE with the backup's own mark"
  "LIVE holds a partial or wrong database"
  (head (attempt
         (lambda ()
           (model-invariant model-start
                            (model-env (apply model-disk (list model-live 'copy1 (model-copy 'wal model-file 1 #f))
                                                   (list M-ASIDE 'old '(old)) BACKUPS))
                            (list (restore-start IN)))))
        38))

(test-equal "the model's invariant finds the old database lost"
  "the old database is lost, or in two places"
  (attempt (lambda () (model-invariant model-start (model-env (apply model-disk BACKUPS)) (list (restore-start IN))))))

(test-equal "the model's invariant finds the old database's frames parted from it"
  "the old database's frames are parted from it"
  (attempt (lambda ()
             (model-invariant model-start
                              (model-env (apply model-disk (list M-ASIDE 'old '(old))
                                                     (list (s+ model-live "-wal") 'side '(wal old #t)) BACKUPS))
                              (list (restore-start IN))))))

(test-equal "the model's invariant finds a side file not its own beside the restored file"
  "a side file not its own is beside the restored file"
  (attempt (lambda ()
             (model-invariant model-start
                              (model-env (apply model-disk (list model-live 'copy1 (model-copy 'wal model-file 1 #t))
                                                     (list (s+ model-live "-shm") 'side '(shm old))
                                                     (list M-ASIDE 'old '(old)) BACKUPS))
                              (list (restore-start IN))))))

(test-equal "the model's invariant finds a live file a foreign connection could open inside a run's hold"
  "a connection could open LIVE inside a run's hold"
  (attempt (lambda ()
             (let ((s (cadr (run IN (append to-move))))) ; moving-sides: the hold answered held
               (model-invariant model-start (model-env model-start) (list s))))))

(test-equal "the model's invariant finds a run placing its copy with its hold still on"
  "a run places its copy with its hold still on"
  (attempt (lambda ()
             (model-invariant model-start
                              (model-env-of (apply model-disk (list M-ASIDE 'old '(old)) BACKUPS) #f (cons 1 'old) #f)
                              (list (cadr (run IN to-place)))))))

(test-equal "the model's invariant finds a file holding another file's frames"
  "a file holds another file's frames: SQLite folded them in"
  (attempt (lambda ()
             (model-invariant model-start
                              (model-env (apply model-disk (list M-ASIDE 'old '(damaged (old) other)) BACKUPS))
                              (list (restore-start IN))))))

(test-equal "the model's probe folds a -wal beside the live file, whoever's it is (F5): the -wal gone, the file holding its frames"
  (list '(held #f #f #f) '(damaged (old) stray) #f)
  (attempt (lambda ()
             (let-values (((env e) (model-perform (model-env (apply model-disk (list model-live 'old '(old))
                                                                    (list (s+ model-live "-wal") 'side '(wal stray #t))
                                                                    BACKUPS))
                                                  (list 'probe model-live (s+ model-live "-wal") (s+ model-live "-shm")
                                                        (s+ model-live "-journal"))
                                                  1)))
               (let ((disk (car env)))
                 (list e (caddr (assoc model-live disk)) (and (assoc (s+ model-live "-wal") disk) #t)))))))

(test-equal "the model's scan sees a program that opened the held file without a lock, and only one on that file"
  (list '(open 4242) '(clear) '(clear))
  (attempt (lambda ()
             (let ((disk (apply model-disk (list model-live 'old '(old)) BACKUPS)))
               (map (lambda (foreign)
                      (let-values (((env e) (model-perform (model-env-of disk #f #f foreign) (list 'scan 'old) 1)))
                        e))
                    (list (cons 'lazy 'old) (cons 'lazy 'copy1) #f))))))

(test-equal "the model: a program that opened the live file without a lock before the scan is seen; the run refused, the old file where it was, the copy removed"
  (list 1 (list (s+ model-live " is open in another program (pid 4242): stop it, then run restore again"))
        '(old) '())
  (attempt (lambda ()
             (let* ((entry (car model-starts))
                    (r (model-run (cadr entry) (model-env-of (cadr entry) #f #f (cons 'lazy 'old))
                                  (restore-start (model-input 1 (caddr entry) model-file)) 1)))
               (if (not (eq? (car r) 'ok))
                   r
                   (let ((disk (car (cadr r))) (res (restore-result (caddr r))))
                     (list (car res) (caddr res) (caddr (assoc model-live disk))
                           (filter (lambda (e) (string=? (substring (car e) 0 (min (string-length (car e)) (string-length (model-part 1))))
                                                         (model-part 1)))
                                   disk))))))))

(test-equal "the model's final check finds the old database still at LIVE"
  "the run ended with status 1"
  (head (attempt
         (lambda ()
           (model-final-check model-start (model-env model-start)
                              (cadr (run IN (append to-probe (list '(busy "x"))))) model-file 1)))
        27))

(test-equal "the model's final check finds a copy of the other FILE at LIVE"
  (s+ "LIVE holds a copy of " model-file ", not of " OTHER)
  (attempt
   (lambda ()
     (model-final-check model-start
                        (model-env (apply model-disk (list model-live 'copy1 (model-copy 'wal model-file 1 #t))
                                               (list M-ASIDE 'old '(old)) BACKUPS))
                        (cadr (run IN happy)) OTHER 1))))

(test-equal "the model's final check finds an earlier run's copy at LIVE"
  "LIVE holds run 1's copy, not run 2's"
  (attempt
   (lambda ()
     (model-final-check model-start
                        (model-env (apply model-disk (list model-live 'copy1 (model-copy 'wal model-file 1 #t))
                                               (list M-ASIDE 'old '(old)) BACKUPS))
                        (cadr (run IN happy)) model-file 2))))

(test-equal "the model's final check finds a copy over a live file without the old file's mode"
  "LIVE's copy does not have the old file's mode and owner"
  (attempt
   (lambda ()
     (model-final-check model-start
                        (model-env (apply model-disk (list model-live 'copy1 (model-copy-unowned 'wal model-file 1 #t))
                                               (list M-ASIDE 'old '(old)) BACKUPS))
                        (cadr (run IN happy)) model-file 1))))

;; The refusals the person must clear: every run refuses, changes nothing,
;; and names what to move. A run that went on would place the copy beside
;; a side file that is not its own, or move another program's database.
(for-each
 (lambda (x)
   (test-equal (s+ "the model: a run rightly refuses, nothing changed: " (car x))
     (list 'refused-unchanged (caddr x))
     (let* ((start (cadr x))
            (r (attempt (lambda () (model-run start (model-env start)
                                              (restore-start (model-input 1 10 model-file)) 1)))))
       (cond ((not (eq? (car r) 'ok)) r)
             ((and (= (car (restore-result (caddr r))) 1) (equal? (car (cadr r)) start))
              (list 'refused-unchanged (caddr (restore-result (caddr r)))))
             (else (list 'not-refused (cadr r) (restore-result (caddr r))))))))
 (let ((backups (list (list model-file 'backup '(backup 10 #t)) (list model-other 'other '(backup 10 #t))))
       (old (list model-live 'old '(old)))
       (lw (s+ model-live "-wal")) (lj (s+ model-live "-journal")))
   (list (list "no live file, a -journal of no file here"
               (apply model-disk (list lj 'side '(journal stray)) backups)
               (list (s+ lj " is left with no database at " model-live
                         ": move it away, then run restore again")))
         (list "another program's database at LIVE"
               (apply model-disk (list model-live 'foreign '(foreign)) backups)
               (list (s+ model-live " holds another program's database: move it away first"))))))

(for-each
 (lambda (entry)
   (test-equal (s+ "kills: after every command of the happy path, a second run of the same FILE ends well: "
                   (car entry))
     '()
     (attempt (lambda () (model-prefix-kills entry model-file)))))
 model-starts)

;; F5: SQLite cannot tell whose a -wal or a hot journal is. Beside a live
;; file, the probe's lock folds it in, as any SQLite open would.
(for-each
 (lambda (x)
   (test-equal (s+ "a stated limit, not a goal: " (car x) " beside the live file is folded into it by the probe,"
                   " as any SQLite open would (the model finds a file holding another file's frames)")
     "a file holds another file's frames: SQLite folded them in"
     (let* ((start (cadr x))
            (r (attempt (lambda () (model-run start (model-env start) (restore-start (model-input 1 10 model-file)) 1)))))
       (if (and (pair? r) (eq? (car r) 'violated)) (cadr r) r))))
 (let ((old (list model-live 'old '(old))))
   (list (list "another file's -wal" (apply model-disk old (list (s+ model-live "-wal") 'side '(wal stray #t)) BACKUPS))
         (list "another file's hot journal" (apply model-disk old (list (s+ model-live "-journal") 'side '(journal stray))
                                                   BACKUPS)))))

;; The bug the owner's ruling closes: a whole part a killed run left was
;; placed by the next run, whatever FILE it named.
(for-each
 (lambda (entry)
   (test-equal (s+ "kills: after every command of the happy path, a second run of ANOTHER FILE puts that FILE at LIVE: "
                   (car entry))
     '()
     (attempt (lambda () (model-prefix-kills entry OTHER)))))
 model-starts)

;; model-counts : the explorer's distinct worlds, by test, for the report
(define model-counts (make-eq-hashtable))

(define (explore-test name thunk)
  (test-equal name
    'ok
    (let ((r (attempt thunk)))
      (if (and (pair? r) (eq? (car r) 'ok))
          (begin (hashtable-update! model-counts 'worlds (lambda (n) (+ n (cadr r))) 0) 'ok)
          r))))

(for-each
 (lambda (entry)
   (explore-test (s+ "explorer, two kills, one failed command, either FILE: " (car entry))
     (lambda () (model-explore entry 2 1 0))))
 model-starts)

(for-each
 (lambda (entry)
   (explore-test (s+ "explorer, a connection at every point (one that locks, or a program that opened the file without a lock, before the scan), one kill: "
                     (car entry))
     (lambda () (model-explore entry 1 0 1))))
 model-starts)

(test-equal "a stated limit, not a goal (F1): a program that opens the live file without a lock after the scan and before the move aside is not seen; it writes the old file's frames by name beside the restored copy (the explorer finds them parted)"
  '(violated "the old database's frames are parted from it")
  (let ((r (attempt (lambda () (model-explore (car model-starts) 1 0 1 #t)))))
    (if (and (pair? r) (eq? (car r) 'violated)) (list (car r) (cadr r)) r)))

(define no-database-start
  (find (lambda (e) (string=? (car e) "a live file that is no database")) model-starts))

(for-each
 (lambda (entry)
   (explore-test (s+ "two runs interleaved, the lock unsupported, each naming its own FILE, at every interleaving: "
                     (car entry))
     (lambda () (model-explore-two entry))))
 (filter (lambda (e) (not (eq? e no-database-start))) model-starts))

(test-equal "a stated limit, not a goal (F4): with the lock unsupported, two runs over a live file that is no database: nothing is held on it, so one run may place its copy between the other's hold and its move aside (the explorer finds the hold's window open)"
  '(violated "a connection could open LIVE inside a run's hold")
  (let ((r (attempt (lambda () (model-explore-two no-database-start)))))
    (if (and (pair? r) (eq? (car r) 'violated)) (list (car r) (cadr r)) r)))

(test-equal "the two-run explorer can fail: with the hold's identity check gone, a run sets aside the other's copy and calls it the old database"
  'violated
  (let ((r (attempt (lambda () (model-explore-two (car model-starts) #t)))))
    (if (pair? r) (car r) r)))

(display (string-append "restore model: "
                        (number->string (hashtable-ref model-counts 'worlds 0))
                        " distinct worlds explored\n"))

;;; The diagram, held to its file

(test-equal ".plans/machines/restore.md is what the table renders"
  (attempt (lambda () (restore-document)))
  (read-file ".plans/machines/restore.md"))

(test-equal "the restore document shows the diagram and the rows"
  '(#t #t #t #t #t #t)
  (let ((doc (attempt (lambda () (restore-document)))))
    (map (lambda (needle) (and (string? doc) (string-index-of doc needle) #t))
         (list "Generated from the table in `src/techo/restore-steps.sls`. Do not edit.\n"
               "stateDiagram-v2\n"
               "    holding --> scanning: held\n"
               "    scanning --> moving-sides: clear, unseen\n"
               "| releasing | clear | placing | rename |\n"
               "| placing | failed | cleaning | remove |\n"))))

(test-end "restore-steps")

(exit (suite-exit-status runner))

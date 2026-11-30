#!r6rs
;;; (restore-model): a pure model of the files `techo restore` touches, an
;;; interpreter that performs the restore table's commands on it, and the
;;; properties every world must keep. tests/test-restore-steps.sps runs it
;;; two ways: a kill after every command of each start's happy path, then a
;;; second run with the same FILE or another; and the explorer
;;; (tests/explore.sls), with kills between and inside commands, a failed
;;; command, and each new run free to name either FILE.
;;;
;;; Test-only: it lives in tests/. Pure: no clock, no file, no SQLite.
;;;
;;; The disk
;;; --------
;;; A Disk is a list of entries (path tag content), sorted by path, so two
;;; disks holding the same files are equal?. The tag is the file's identity
;;; (old, backup, other, copy, foreign or side); a rename keeps it.
;;;   (old)                          the database at LIVE before the restore
;;;   (backup v table?)              a backup: version v, with the restores
;;;                                  table? Two are on every start's disk,
;;;                                  /b/backup.db and /b/other.db, alike but
;;;                                  for their identity
;;;   (copy stage v table? marked? from run)
;;;                                  a copy of the backup at FROM, made by
;;;                                  run RUN. stage: partial (a copy killed
;;;                                  or failed part way), rollback (whole,
;;;                                  not in WAL) or wal. marked?: its mark is
;;;                                  a new one
;;;   (foreign)                      another program's database
;;;   (wal owner) (journal owner)    a side file of the database tagged owner
;;;                                  (stray: of no file here)
;;;   (shm)                          a -shm
;;;
;;; How the model answers each command (the shell's job, as SQLite does it)
;;; ------------------------------------------------------------------------
;;;   look          each name's tag or #f; LIVE's header (Techo's at version
;;;                 10, or the copy's version; another program's; #f for
;;;                 anything else); the names under the set-aside prefix
;;;   inspect-backup  the backup's version, check "ok"
;;;   probe         gone with nothing at LIVE; held on a database, after
;;;                 folding a -wal and rolling back a -journal of its own;
;;;                 the -shm stays (a probe in exclusive locking mode leaves
;;;                 it); not-a-database on anything else
;;;   inspect-part  a copy in rollback or WAL: its mode and version; a partial
;;;                 copy cannot be read
;;;   copy          VACUUM INTO: fails when anything is at the part
;;;   mark          written when the copy has the table, else no-table
;;;   set-wal       the copy to WAL
;;;   rename        fails when the source is missing or the target is there
;;;   remove, sync-directory  as asked
;;; A failed command (the explorer's budget) changes nothing, but a copy
;;; that fails leaves a partial part and its journal (a full disk). A kill
;;; inside copy leaves the same; inside mark or set-wal, a journal beside
;;; the part; inside remove, the first name removed and the rest left.
(library (restore-model)
  (export model-live model-file model-other model-input model-starts model-disk
          model-perform model-fail model-kill-during
          model-invariant model-final-check
          model-run model-prefix-kills model-explore)
  (import (rnrs)
          (techo restore-steps)
          (explore))

  (define T #x74656368)

  (define (s+ . xs) (apply string-append xs))

  ;; model-live, model-file, model-other : String
  (define model-live "/v/techo.db")
  (define model-file "/b/backup.db")
  (define model-other "/b/other.db")
  (define backups (list model-file model-other))
  (define live-wal (s+ model-live "-wal"))
  (define live-shm (s+ model-live "-shm"))
  (define live-journal (s+ model-live "-journal"))
  (define part (s+ model-live ".part"))
  (define part-files (list part (s+ part "-journal") (s+ part "-wal") (s+ part "-shm")))
  (define aside-prefix (s+ model-live ".before-restore-"))

  ;; model-input : Natural Natural String -> RestoreInput
  ;; Run N's input: FILE, its own stamp tN.
  (define (model-input n latest file)
    (list file model-live latest (s+ "t" (number->string n))))

  ;;; Disks

  (define (entry-path e) (car e))
  (define (entry-tag e) (cadr e))
  (define (entry-content e) (caddr e))

  (define (disk-ref disk path) (find (lambda (e) (string=? (car e) path)) disk))
  (define (disk-remove disk path) (filter (lambda (e) (not (string=? (car e) path))) disk))
  (define (disk-set disk path tag content)
    (list-sort (lambda (a b) (string<? (car a) (car b)))
               (cons (list path tag content) (disk-remove disk path))))
  (define (present? disk path) (and (disk-ref disk path) #t))
  (define (content-at disk path)
    (let ((e (disk-ref disk path))) (and e (entry-content e))))

  (define (prefix? pre s)
    (and (<= (string-length pre) (string-length s))
         (string=? pre (substring s 0 (string-length pre)))))
  (define (suffix? suf s)
    (and (<= (string-length suf) (string-length s))
         (string=? suf (substring s (- (string-length s) (string-length suf))
                                  (string-length s)))))
  (define (contains? hay needle)
    (let ((n (string-length needle)) (h (string-length hay)))
      (let loop ((i 0))
        (cond ((> (+ i n) h) #f)
              ((string=? (substring hay i (+ i n)) needle) #t)
              (else (loop (+ i 1)))))))

  ;; model-disk : Entry ... -> Disk
  (define (model-disk . entries)
    (fold-left (lambda (d e) (disk-set d (car e) (cadr e) (caddr e))) '() entries))

  ;; model-starts : (Listof (List String Disk Natural))
  ;; Each start: its name, the disk, the binary's latest version. Both
  ;; backups are on every disk, alike.
  (define model-starts
    (let* ((both (lambda (v t)
                   (list (list model-file 'backup (list 'backup v t))
                         (list model-other 'other (list 'backup v t)))))
           (old (list model-live 'old '(old)))
           (aside0 (s+ aside-prefix "t0"))
           (start (lambda (name latest v t . entries)
                    (list name (apply model-disk (append (both v t) entries)) latest))))
      (list
       (start "a live file" 10 10 #t old)
       (start "a live file with its -wal and -shm" 10 10 #t
              old (list live-wal 'side '(wal old)) (list live-shm 'side '(shm)))
       (start "a live file with a hot journal" 10 10 #t
              old (list live-journal 'side '(journal old)))
       (start "no live file" 10 10 #t)
       (start "an older backup, no restores table" 10 9 #f old)
       (start "an older backup with the restores table" 11 10 #t old)
       (start "a stale part beside the live file" 10 10 #t
              old (list part 'copy (list 'copy 'partial 10 #t #f model-file 0))
              (list (s+ part "-journal") 'side '(journal copy)))
       (start "a stopped run: the old file aside, its whole copy left" 10 10 #t
              (list aside0 'old '(old))
              (list part 'copy (list 'copy 'wal 10 #t #t model-file 0)))
       (start "a stopped run: the old file aside, a partial copy left" 10 10 #t
              (list aside0 'old '(old))
              (list part 'copy (list 'copy 'partial 10 #t #f model-file 0))
              (list (s+ part "-journal") 'side '(journal copy))))))

  ;;; The interpreter

  (define (take xs n) (if (= n 0) '() (cons (car xs) (take (cdr xs) (- n 1)))))

  ;; header : (U Content #f) -> (U #f (List Integer Integer Integer))
  (define (header c)
    (cond ((not c) #f)
          ((eq? (car c) 'old) (list T 10 5))
          ((eq? (car c) 'foreign) (list 123 1 5))
          ((and (eq? (car c) 'copy) (memq (cadr c) '(rollback wal))) (list T (caddr c) 5))
          (else #f)))

  (define (database? c)
    (or (memq (car c) '(old foreign))
        (and (eq? (car c) 'copy) (memq (cadr c) '(rollback wal)) #t)))

  ;; owned? : Disk String Symbol -> Boolean     a -wal or -journal of TAG's
  (define (owned? disk path tag)
    (let ((c (content-at disk path)))
      (and c (memq (car c) '(wal journal)) (eq? (cadr c) tag) #t)))

  ;; copy-of : Content String Symbol Natural -> Content
  ;; A copy at STAGE of the backup content B, which is at FROM, by run RUN.
  (define (copy-of b from stage run)
    (list 'copy stage (cadr b) (caddr b) #f from run))

  ;; with-copy : Content Symbol Boolean -> Content     the copy's stage, marked?
  (define (with-copy c stage marked?)
    (list 'copy stage (list-ref c 2) (list-ref c 3) marked? (list-ref c 5) (list-ref c 6)))

  ;; model-perform : Disk Command Natural -> (values Disk Event)
  ;; The command as asked, by run RUN.
  (define (model-perform disk cmd run)
    (let ((args (cdr cmd)))
      (case (car cmd)
        ((look)
         (values disk
                 (list 'seen
                       (map (lambda (p) (let ((e (disk-ref disk p))) (and e (entry-tag e))))
                            (take args 9))
                       (header (content-at disk (cadr args)))
                       (map (lambda (e) (cons (entry-path e) (entry-tag e)))
                            (filter (lambda (e) (prefix? (list-ref args 9) (entry-path e)))
                                    disk)))))
        ((inspect-backup)
         (let ((c (content-at disk (car args))))
           (values disk (if (and c (eq? (car c) 'backup))
                            (list 'read T (cadr c) "ok")
                            '(failed "file is not a database")))))
        ((probe)
         (let ((live (car args)) (lw (cadr args)) (ls (caddr args)) (lj (cadddr args)))
           (let ((e (disk-ref disk live)))
             (cond ((not e) (values disk '(gone)))
                   ((database? (entry-content e))
                    (let* ((d (if (owned? disk lw (entry-tag e)) (disk-remove disk lw) disk))
                           (d (if (owned? d lj (entry-tag e)) (disk-remove d lj) d)))
                      (values d (list 'held (present? d lw) (present? d ls) (present? d lj)))))
                   (else
                    (values disk (list 'not-a-database (present? disk lw) (present? disk ls)
                                       (present? disk lj))))))))
        ((inspect-part)
         (let ((c (content-at disk (car args)))
               (j (present? disk (cadr args))) (w (present? disk (caddr args))))
           (values disk
                   (cond ((not c) '(failed "unable to open database file"))
                         ((and (eq? (car c) 'copy) (memq (cadr c) '(rollback wal)))
                          (list 'read (if (eq? (cadr c) 'wal) 'wal 'delete) T (caddr c) "ok" j w))
                         (else '(failed "database disk image is malformed"))))))
        ((remove) (values (fold-left disk-remove disk args) '(done)))
        ((copy)
         (let ((from (content-at disk (car args))) (to (cadr args)))
           (cond ((present? disk to) (values disk '(failed "output file already exists")))
                 ((and from (eq? (car from) 'backup))
                  (values (disk-set disk to 'copy (copy-of from (car args) 'rollback run))
                          '(done)))
                 (else (values disk '(failed "unable to open database file"))))))
        ((mark)
         (let ((c (content-at disk (car args))))
           (cond ((not (and c (eq? (car c) 'copy) (memq (cadr c) '(rollback wal))))
                  (values disk '(failed "not a database")))
                 ((list-ref c 3)
                  (values (disk-set disk (car args) 'copy (with-copy c (cadr c) #t))
                          '(written)))
                 (else (values disk '(no-table))))))
        ((set-wal)
         (let ((c (content-at disk (car args))))
           (if (and c (eq? (car c) 'copy) (memq (cadr c) '(rollback wal)))
               (values (disk-set disk (car args) 'copy (with-copy c 'wal (list-ref c 4)))
                       '(done))
               (values disk '(failed "not a database")))))
        ((rename)
         (let ((from (disk-ref disk (car args))) (to (cadr args)))
           (cond ((not from) (values disk '(failed "no such file")))
                 ((present? disk to) (values disk '(failed "file exists")))
                 (else (values (disk-set (disk-remove disk (car args)) to
                                         (entry-tag from) (entry-content from))
                               '(done))))))
        ((sync-directory) (values disk '(done)))
        (else (assertion-violation 'model-perform "no such command" cmd)))))

  ;; partial-copy : Disk (List String String) Natural -> Disk
  ;; A copy from FROM to TO stopped part way: a partial file and its journal.
  (define (partial-copy disk args run)
    (let ((from (content-at disk (car args))) (to (cadr args)))
      (if (or (present? disk to) (not from) (not (eq? (car from) 'backup)))
          disk
          (disk-set (disk-set disk to 'copy (copy-of from (car args) 'partial run))
                    (s+ to "-journal") 'side '(journal copy)))))

  ;; model-fail : Disk Command Natural -> (U #f (Pair Disk Event))
  ;; The command failing. A probe's failure is a server that holds the file.
  (define (model-fail disk cmd run)
    (case (car cmd)
      ((look inspect-backup inspect-part remove mark set-wal rename sync-directory)
       (cons disk '(failed "injected")))
      ((probe) (cons disk '(busy "database is locked")))
      ((copy) (cons (partial-copy disk (cdr cmd) run) '(failed "disk full")))
      (else #f)))

  ;; model-kill-during : Disk Command Natural -> (U #f Disk)
  ;; What a kill inside the command leaves, when that differs from a kill
  ;; before it.
  (define (model-kill-during disk cmd run)
    (case (car cmd)
      ((copy) (let ((d (partial-copy disk (cdr cmd) run))) (and (not (equal? d disk)) d)))
      ((mark set-wal)
       (let ((p (cadr cmd)))
         (and (present? disk p) (disk-set disk (s+ p "-journal") 'side '(journal copy)))))
      ((remove)
       (let ((first (find (lambda (p) (present? disk p)) (cdr cmd))))
         (and first (disk-remove disk first))))
      (else #f)))

  ;;; The properties

  ;; whole-right? : (U Content #f) -> Boolean
  ;; A copy in WAL whose mark is new when it has the restores table.
  (define (whole-right? c)
    (and c (eq? (car c) 'copy) (eq? (cadr c) 'wal) (eq? (list-ref c 3) (list-ref c 4))))

  (define (aside-name? path)
    (and (prefix? aside-prefix path) (not (suffix? "-shm" path))))

  (define (show x) (call-with-string-output-port (lambda (p) (write x p))))

  ;; model-invariant : Disk Disk State -> (U #f String)
  ;; START is the disk the first run began on. In every world: both backups
  ;; are as they were; LIVE holds nothing, what it held at the start, or a
  ;; whole copy with a new mark (when the backup has the table); no -wal or
  ;; -journal is beside a copy at LIVE; the old database is in one place,
  ;; LIVE or a set-aside name, and its -wal only beside it at LIVE; a run
  ;; that ended with nothing at LIVE named where the old database is.
  (define (model-invariant start disk state)
    (let ((live (content-at disk model-live))
          (olds (filter (lambda (e) (eq? (entry-tag e) 'old)) disk))
          (had-old? (exists (lambda (e) (eq? (entry-tag e) 'old)) start)))
      (cond
       ((exists (lambda (p) (not (equal? (disk-ref disk p) (disk-ref start p)))) backups)
        "a backup changed")
       ((and live (not (or (equal? live (content-at start model-live)) (whole-right? live))))
        (s+ "LIVE holds a partial or wrong database: " (show live)))
       ((and live (eq? (car live) 'copy)
             (or (present? disk live-wal) (present? disk live-journal)))
        "a -wal or -journal is beside the restored file")
       ((and had-old? (not (= (length olds) 1)))
        "the old database is lost, or in two places")
       ((and had-old?
             (not (or (string=? (entry-path (car olds)) model-live)
                      (aside-name? (entry-path (car olds))))))
        (s+ "the old database is neither at LIVE nor set aside: " (entry-path (car olds))))
       ((exists (lambda (e) (and (equal? (entry-content e) '(wal old))
                                 (not (and (string=? (entry-path e) live-wal)
                                           (equal? live '(old))))))
                disk)
        "the old database's -wal is parted from it")
       ;; A run whose look failed saw nothing and changed nothing: it cannot
       ;; name what it never saw, and is exempt (the explorer found it).
       ((and (restore-ended? state) (not live) (pair? olds)
             (let ((r (restore-result state)))
               (not (or (exists (lambda (line) (prefix? "cannot look at " line)) (caddr r))
                        (exists (lambda (line) (contains? line (entry-path (car olds))))
                                (append (cadr r) (caddr r)))))))
        "a run ended with nothing at LIVE and did not say where the old database is")
       (else #f))))

  ;; model-final-check : Disk Disk State String Natural -> (U #f String)
  ;; The run ended 0; LIVE holds a whole copy, with a new mark when it has
  ;; the table, of exactly FILE, the file the last run named, made by that
  ;; run, RUN; no part file is left.
  (define (model-final-check start disk state file run)
    (let ((r (and (restore-ended? state) (restore-result state)))
          (backup (content-at start file))
          (live (content-at disk model-live)))
      (cond ((not r) "the run did not end")
            ((not (= (car r) 0))
             (s+ "the run ended with status " (number->string (car r)) ": " (show (caddr r))))
            ((not (whole-right? live)) (s+ "LIVE does not hold a whole copy: " (show live)))
            ((not (equal? (list-ref live 5) file))
             (s+ "LIVE holds a copy of " (list-ref live 5) ", not of " file))
            ((not (= (list-ref live 6) run))
             (s+ "LIVE holds run " (number->string (list-ref live 6)) "'s copy, not run "
                 (number->string run) "'s"))
            ((not (= (caddr live) (cadr backup))) "LIVE's copy is not at the backup's version")
            ((exists (lambda (p) (present? disk p)) part-files) "a part file is left")
            (else #f))))

  ;;; Runs

  ;; model-run : Disk Disk State Natural
  ;;             -> (U (List 'ok Disk State (Listof Command))
  ;;                   (List 'violated String (Listof Command)))
  ;; Run RUN from STATE on DISK until it ends, every command performed as
  ;; asked, the invariant checked in every world.
  (define (model-run start disk state run)
    (let loop ((disk disk) (state state) (n 0) (trace '()))
      (cond ((model-invariant start disk state)
             => (lambda (m) (list 'violated m (reverse trace))))
            ((restore-ended? state) (list 'ok disk state (reverse trace)))
            ((> n 60) (list 'violated "the run did not end in 60 steps" (reverse trace)))
            (else
             (let ((cmd (restore-command state)))
               (let-values (((d2 ev) (model-perform disk cmd run)))
                 (let-values (((s2 c) (restore-step state ev)))
                   (loop d2 s2 (+ n 1) (cons cmd trace)))))))))

  ;; model-prefix-kills : (List String Disk Natural) String
  ;;                      -> (Listof (List String Any String))
  ;; The first run, of model-file; then for each i from 0 to its number of
  ;; commands: the first run killed after i commands, and a second run, of
  ;; FILE2, from that disk. Each problem found: the start's name, i (or
  ;; first-run), the problem.
  (define (model-prefix-kills entry file2)
    (let* ((name (car entry)) (start (cadr entry)) (latest (caddr entry))
           (s0 (restore-start (model-input 1 latest model-file)))
           (first (model-run start start s0 1)))
      (cond
       ((eq? (car first) 'violated) (list (list name 'first-run (cadr first))))
       ((model-final-check start (cadr first) (caddr first) model-file 1)
        => (lambda (m) (list (list name 'first-run m))))
       (else
        (let ((k (length (cadddr first))))
          (let loop ((i 0) (disk start) (state s0) (acc '()))
            (let* ((second (model-run start disk (restore-start (model-input 2 latest file2)) 2))
                   (bad (if (eq? (car second) 'violated)
                            (cadr second)
                            (model-final-check start (cadr second) (caddr second) file2 2)))
                   (acc (if bad (cons (list name i bad) acc) acc)))
              (if (= i k)
                  (reverse acc)
                  (let-values (((d2 ev) (model-perform disk (restore-command state) 1)))
                    (let-values (((s2 c) (restore-step state ev)))
                      (loop (+ i 1) d2 s2 acc)))))))))))

  ;; model-explore : (List String Disk Natural) Natural Natural
  ;;                 -> (U (List 'ok Natural) (List 'violated String (Listof Label))
  ;;                       (List 'cycle (Listof Label)))
  ;; The explorer over worlds (disk state run kills fails file): each
  ;; command performed, failed (while FAILS last), or the run killed before
  ;; it or inside it (while KILLS last), a kill starting the next run at
  ;; once. The first run names model-file; each later one either backup. A
  ;; run that ends 1 is followed by another, up to 2 + KILLS + FAILS runs,
  ;; so a refusal that never clears ends at the final check.
  (define (model-explore entry kills fails)
    (let* ((start (cadr entry)) (latest (caddr entry))
           (max-runs (+ 2 kills fails))
           (begin-run (lambda (disk n k f file)
                        (list disk (restore-start (model-input n latest file)) n k f file)))
           (next-runs (lambda (label disk n k f)
                        (map (lambda (file)
                               (cons (list label file) (begin-run disk (+ n 1) k f file)))
                             backups)))
           (stepped (lambda (disk state ev n k f file)
                      (let-values (((s2 c) (restore-step state ev)))
                        (list disk s2 n k f file)))))
      (explore
       (begin-run start 1 kills fails model-file)
       (lambda (w)
         (let ((disk (car w)) (state (cadr w)) (n (caddr w)) (k (cadddr w))
               (f (list-ref w 4)) (file (list-ref w 5)))
           (if (restore-ended? state)
               (if (or (= (car (restore-result state)) 0) (>= n max-runs))
                   '()
                   (next-runs 'rerun disk n k f))
               (let ((cmd (restore-command state)))
                 (append
                  (let-values (((d2 ev) (model-perform disk cmd n)))
                    (list (cons (list 'ok (car cmd)) (stepped d2 state ev n k f file))))
                  (let ((r (and (> f 0) (model-fail disk cmd n))))
                    (if r
                        (list (cons (list 'fail (car cmd))
                                    (stepped (car r) state (cdr r) n k (- f 1) file)))
                        '()))
                  (if (> k 0)
                      (next-runs (list 'kill-before (car cmd)) disk n (- k 1) f)
                      '())
                  (let ((d2 (and (> k 0) (model-kill-during disk cmd n))))
                    (if d2
                        (next-runs (list 'kill-inside (car cmd)) d2 n (- k 1) f)
                        '())))))))
       (lambda (w) (model-invariant start (car w) (cadr w)))
       (lambda (w) (model-final-check start (car w) (cadr w) (list-ref w 5) (caddr w)))
       (lambda (w) (string-hash (show w))))))
)

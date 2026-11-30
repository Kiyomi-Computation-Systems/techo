#!r6rs
;;; (restore-model): a pure model of the files `techo restore` touches and
;;; of the locks on them, an interpreter that performs the restore table's
;;; commands there, and the properties every world must keep (slice 9a and
;;; its fix round). tests/test-restore-steps.sps runs it four ways:
;;;   - a kill after every command of each start's happy path, then a
;;;     second run with the same FILE or another;
;;;   - the explorer (tests/explore.sls), with kills between and inside
;;;     commands, a failed command, and each new run free to name either
;;;     FILE;
;;;   - the same with a foreign program at every point between commands:
;;;     one that opens the live file and writes (a server, the sqlite3
;;;     shell: it holds a lock) and closes or is killed; or one that opens
;;;     it without reading (sqlite3_open takes no lock), and later writes
;;;     or closes;
;;;   - two runs interleaved at every point, the run lock unsupported, each
;;;     naming its own FILE, on every start.
;;;
;;; The stated limits, each shown by a named test as found, not as a goal:
;;;   - a program that opens the live file without a lock after the run's
;;;     scan and before its move aside is not seen: it writes the old
;;;     file's frames by name beside the restored copy (F1). Nor is a
;;;     process the scan cannot see (another user's, when not root; one in
;;;     another pid namespace, the host's or another container's): not
;;;     modelled, the scan here sees every program;
;;;   - with the run lock unsupported, two runs over a live file that is no
;;;     database: nothing is held on it (F4);
;;;   - another file's -wal or hot journal beside the live file is folded
;;;     into it by the probe, as by any SQLite open (F5).
;;;
;;; Test-only: it lives in tests/. Pure: no clock, no file, no SQLite.
;;;
;;; The disk
;;; --------
;;; A Disk is a list of entries (path tag content), sorted by path, so two
;;; disks holding the same files are equal?. The tag is the file's identity
;;; (old, backup, other, copy<run>, foreign, side): a rename keeps it.
;;;   (old)                          the database at LIVE before the restore
;;;   (junk)                         a file at LIVE that is no database (tag
;;;                                  old: it is what restore sets aside)
;;;   (backup v table?)              a backup: version v, with the restores
;;;                                  table? Two are on every start's disk,
;;;                                  /b/backup.db and /b/other.db, alike but
;;;                                  for their identity
;;;   (copy stage v table? marked? from run owned?)
;;;                                  a copy of the backup at FROM, made by
;;;                                  run RUN, tagged copy<RUN>. stage:
;;;                                  partial (a copy killed or failed part
;;;                                  way), rollback (whole, not in WAL) or
;;;                                  wal. marked?: its mark is a new one.
;;;                                  owned?: it has the old file's mode and
;;;                                  owner (own)
;;;   (foreign)                      another program's database
;;;   (damaged content from)         a file SQLite folded another file's
;;;                                  frames into: CONTENT as it was, and the
;;;                                  tag FROM whose frames they were
;;;   (wal owner frames?)            a -wal of the database tagged owner
;;;                                  (stray: of no file here); frames?: it
;;;                                  holds committed writes its main file
;;;                                  does not
;;;   (journal owner)                a hot journal of owner (or stray)
;;;   (shm owner)                    a -shm
;;;
;;; The environment: (disk lock held foreign)
;;;   lock     the directory's lock: #f free, a run number holding it
;;;            exclusive, or unsupported (every lock answers so)
;;;   held     #f, or (run . tag): that run's hold on the file of that tag
;;;   foreign  #f; the tag of the file a foreign program has open, holding
;;;            a lock; or (lazy . tag): open on that file without having
;;;            read, so holding no lock
;;;
;;; How the model answers each command (the shell's job, as SQLite does it,
;;; as measured on 3.45.1 and 3.53.1)
;;; ------------------------------------------------------------------------
;;;   lock          held when free, busy when a run holds it, unsupported
;;;   look          each name's tag or #f; LIVE's header (Techo's at version
;;;                 10, or the copy's version; another program's; #f for
;;;                 anything else); the names beginning <live>.; LIVE's
;;;                 owner when something is there
;;;   inspect-backup  the backup's version, check "ok"
;;;   probe         gone with nothing at LIVE; busy when a hold or a foreign
;;;                 program's lock is on the file (a lazy open is none); held
;;;                 on a database, after folding the -wal and rolling back a
;;;                 hot -journal there, whoever's each is (SQLite cannot
;;;                 tell: another file's damage it), and deleting the -shm
;;;                 (the last connection's close); not-a-database on
;;;                 anything else
;;;   inspect-part  a copy in rollback or WAL: its mode and version; a partial
;;;                 copy cannot be read
;;;   copy          VACUUM INTO: fails when anything is at the part
;;;   mark          written when the copy has the table, else no-table
;;;   set-wal       the copy to WAL
;;;   own           the copy gets the old file's mode and owner
;;;   hold          as probe, but the lock is kept: held is set; the -wal
;;;                 there folded, whoever's, and left empty as the file's
;;;                 own (or an empty one made), and a -shm made when there is
;;;                 none (the measured side files)
;;;   scan          open (pid 4242) when a foreign program has the file of
;;;                 that identity open, holding a lock or not; else clear
;;;   move-sides    each side name that is there renamed; the first one
;;;                 whose new name is taken fails
;;;   rename        fails when the source is missing; taken when the target
;;;                 is there
;;;   release       held let go of; then what is at the four names
;;;   remove, sync-directory  as asked
;;; A failed command (the explorer's budget) changes nothing, but a copy
;;; that fails leaves a partial part and its journal (a full disk), and a
;;; scan that fails cannot see (unseen: the run goes on). A kill
;;; ends the run's lock and hold, as the process's death does. A kill
;;; inside copy leaves a partial part; inside mark or set-wal, a journal
;;; beside the part; inside remove or move-sides, the first name done and
;;; the rest left; inside hold, its side files made and nothing held.
(library (restore-model)
  (export model-live model-file model-other model-input model-aside model-part model-starts
          model-disk model-env model-env-of model-copy model-copy-unowned model-copy-at
          model-perform model-fail model-kill-during
          model-invariant model-final-check
          model-run model-prefix-kills model-explore model-explore-two)
  (import (rnrs)
          (techo restore-steps)
          (explore))

  (define T #x74656368)

  (define (s+ . xs) (apply string-append xs))
  (define (n->s n) (number->string n))

  ;; model-live, model-file, model-other : String
  (define model-live "/v/techo.db")
  (define model-file "/b/backup.db")
  (define model-other "/b/other.db")
  (define backups (list model-file model-other))
  (define live-wal (s+ model-live "-wal"))
  (define live-shm (s+ model-live "-shm"))
  (define live-journal (s+ model-live "-journal"))
  (define aside-prefix (s+ model-live ".before-restore-"))
  (define side-suffixes '("-wal" "-shm" "-journal"))

  ;; model-part : Natural -> String     run N's own part: <live>.N.<16 hex digits>.part
  (define (model-part n)
    (let ((h (n->s n)))
      (s+ model-live "." h "." (make-string (- 16 (string-length h)) #\0) h ".part")))
  (define (part-files n) (map (lambda (suf) (s+ (model-part n) suf)) '("" "-journal" "-wal" "-shm")))

  ;; model-aside : Natural -> String     where run N sets the old file aside
  (define (model-aside n) (s+ aside-prefix "t" (n->s n)))

  ;; model-input : Natural Natural String -> RestoreInput
  ;; Run N's input: FILE, its own stamp tN and its own part.
  (define (model-input n latest file)
    (list file model-live latest (s+ "t" (n->s n)) (model-part n) #f))

  (define (copy-tag run) (string->symbol (s+ "copy" (n->s run))))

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
  (define (tag-at disk path)
    (let ((e (disk-ref disk path))) (and e (entry-tag e))))
  (define (disk-rename disk from to)
    (let ((e (disk-ref disk from)))
      (disk-set (disk-remove disk from) to (entry-tag e) (entry-content e))))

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
  (define (side-name? path) (exists (lambda (suf) (suffix? suf path)) side-suffixes))

  ;; model-disk : Entry ... -> Disk
  (define (model-disk . entries)
    (fold-left (lambda (d e) (disk-set d (car e) (cadr e) (caddr e))) '() entries))

  ;; model-copy : Symbol String Natural Boolean -> Content
  ;; A copy at STAGE of a version-10 backup with the table, from FROM, by
  ;; RUN, its mark new when MARKED?, owned.
  (define (model-copy stage from run marked?) (list 'copy stage 10 #t marked? from run #t))
  (define (model-copy-unowned stage from run marked?) (list 'copy stage 10 #t marked? from run #f))

  ;; model-copy-at : Disk -> (U #f (List String Natural))     FROM and RUN of a copy at LIVE
  (define (model-copy-at disk)
    (let ((c (content-at disk model-live)))
      (and c (eq? (car c) 'copy) (list (list-ref c 5) (list-ref c 6)))))

  ;;; The environment

  ;; model-env : Disk -> Env     nothing locked, nothing held, no foreign connection
  (define (model-env disk) (list disk #f #f #f))
  ;; model-env-of : Disk (U #f Natural 'unsupported) (U #f (Pair Natural Symbol))
  ;;                (U #f Symbol (Pair 'lazy Symbol)) -> Env
  (define (model-env-of disk lock held foreign) (list disk lock held foreign))
  (define (env-disk env) (car env))
  (define (env-lock env) (cadr env))
  (define (env-held env) (caddr env))
  (define (env-foreign env) (cadddr env))
  (define (env-with-disk env d) (list d (cadr env) (caddr env) (cadddr env)))
  (define (env-with-lock env l) (list (car env) l (caddr env) (cadddr env)))
  (define (env-with-held env h) (list (car env) (cadr env) h (cadddr env)))
  (define (env-with-foreign env f) (list (car env) (cadr env) (caddr env) f))

  ;; let-go : Env Natural -> Env     what the run's end or death lets go of
  (define (let-go env run)
    (let* ((env (if (eqv? (env-lock env) run) (env-with-lock env #f) env))
           (h (env-held env)))
      (if (and h (= (car h) run)) (env-with-held env #f) env)))

  ;; locked-by-other? : Env String -> Boolean
  ;; The file at PATH is held, or a foreign connection has it open.
  (define (locked-by-other? env path)
    (let ((tag (tag-at (env-disk env) path)) (h (env-held env)))
      (or (and h (eq? (cdr h) tag))
          (and (env-foreign env) (eq? (env-foreign env) tag)))))

  ;; model-starts : (Listof (List String Disk Natural))
  ;; Each start: its name, the disk, the binary's latest version. Both
  ;; backups are on every disk, alike.
  (define model-starts
    (let* ((both (lambda (v t)
                   (list (list model-file 'backup (list 'backup v t))
                         (list model-other 'other (list 'backup v t)))))
           (old (list model-live 'old '(old)))
           (aside0 (model-aside 0))
           (part0 (model-part 0))
           (start (lambda (name latest v t . entries)
                    (list name (apply model-disk (append (both v t) entries)) latest))))
      (list
       (start "a live file" 10 10 #t old)
       (start "a live file with its -wal and -shm (a killed server's)" 10 10 #t
              old (list live-wal 'side '(wal old #t)) (list live-shm 'side '(shm old)))
       (start "a live file with a hot journal" 10 10 #t
              old (list live-journal 'side '(journal old)))
       (start "no live file" 10 10 #t)
       (start "an older backup, no restores table" 10 9 #f old)
       (start "an older backup with the restores table" 11 10 #t old)
       (start "a dead part beside the live file" 10 10 #t
              old (list part0 'copy0 (list 'copy 'partial 10 #t #f model-file 0 #f))
              (list (s+ part0 "-journal") 'side '(journal copy0)))
       (start "a stopped run: the old file aside, its whole copy left" 10 10 #t
              (list aside0 'old '(old))
              (list part0 'copy0 (list 'copy 'wal 10 #t #t model-file 0 #t)))
       (start "a stopped run: the old file aside, a partial copy left" 10 10 #t
              (list aside0 'old '(old))
              (list part0 'copy0 (list 'copy 'partial 10 #t #f model-file 0 #f))
              (list (s+ part0 "-journal") 'side '(journal copy0)))
       (start "a stopped run: its copy placed, the old file aside" 10 10 #t
              (list aside0 'old '(old))
              (list model-live 'copy0 (list 'copy 'wal 10 #t #t model-file 0 #t)))
       (start "a live file that is no database" 10 10 #t (list model-live 'old '(junk))))))

  ;;; The interpreter

  (define (take xs n) (if (= n 0) '() (cons (car xs) (take (cdr xs) (- n 1)))))

  ;; base : Content -> Content     a damaged file's content as it was
  (define (base c) (if (eq? (car c) 'damaged) (cadr c) c))

  ;; header : (U Content #f) -> (U #f (List Integer Integer Integer))
  (define (header c)
    (cond ((not c) #f)
          ((eq? (car c) 'damaged) (header (cadr c)))
          ((eq? (car c) 'old) (list T 10 5))
          ((eq? (car c) 'foreign) (list 123 1 5))
          ((and (eq? (car c) 'copy) (memq (cadr c) '(rollback wal))) (list T (caddr c) 5))
          (else #f)))

  (define (database? c)
    (let ((c (base c)))
      (or (and (memq (car c) '(old foreign)) #t)
          (and (eq? (car c) 'copy) (memq (cadr c) '(rollback wal)) #t))))

  ;; owned? : Disk String Symbol -> Boolean     a side file of TAG's
  (define (owned? disk path tag)
    (let ((c (content-at disk path)))
      (and c (memq (car c) '(wal journal shm)) (eq? (cadr c) tag) #t)))

  ;; copy-of : Content String Natural -> Content
  ;; A copy at STAGE of the backup content B, which is at FROM, by run RUN.
  (define (copy-of b from stage run)
    (list 'copy stage (cadr b) (caddr b) #f from run #f))

  ;; with-copy : Content Natural Any -> Content     field I of a copy replaced
  (define (with-copy c i v)
    (let loop ((xs c) (k 0))
      (if (null? xs) '() (cons (if (= k i) v (car xs)) (loop (cdr xs) (+ k 1))))))

  (define (copy-readable? c) (and c (eq? (car c) 'copy) (memq (cadr c) '(rollback wal)) #t))

  ;; fold-in : Disk String Symbol -> Disk
  ;; SQLite applies the -wal's committed frames, or the hot journal, at
  ;; NAME to the file TAG at LIVE, whoever's they are: it cannot tell (F5,
  ;; measured on 3.53.1). Another file's damage it: the file's content is
  ;; then (damaged content from).
  (define (fold-in disk name tag)
    (let ((c (content-at disk name)) (e (disk-ref disk model-live)))
      (if (and c e (not (eq? (cadr c) tag))
               (or (and (eq? (car c) 'wal) (caddr c)) (eq? (car c) 'journal)))
          (disk-set disk model-live (entry-tag e) (list 'damaged (entry-content e) (cadr c)))
          disk)))

  ;; fold-sides : Disk String Symbol -> Disk
  ;; What closing the last connection to the file TAG at LIVE does: the
  ;; -wal there folded and deleted, a hot -journal there rolled back and
  ;; deleted, whoever's each is; the -shm deleted by name.
  (define (fold-sides disk tag)
    (let* ((d (fold-in (fold-in disk live-wal tag) live-journal tag))
           (d (disk-remove d live-wal))
           (d (disk-remove d live-journal)))
      (disk-remove d live-shm)))

  ;; hold-sides : Disk Symbol -> Disk
  ;; What the hold leaves while it is on: the -wal there folded, whoever's,
  ;; and left empty as its own, or an empty one made; a hot -journal rolled
  ;; back; a -shm made where there was none.
  (define (hold-sides disk tag)
    (let* ((d (fold-in (fold-in disk live-wal tag) live-journal tag))
           (d (disk-set d live-wal 'side (list 'wal tag #f)))
           (d (disk-remove d live-journal)))
      (if (present? d live-shm) d (disk-set d live-shm 'side (list 'shm tag)))))

  ;; foreign-tag : Env -> (U #f Symbol)     the file a foreign program has open, lazily or not
  (define (foreign-tag env)
    (let ((f (env-foreign env))) (if (pair? f) (cdr f) f)))

  ;; model-perform : Env Command Natural -> (values Env Event)
  ;; The command as asked, by run RUN.
  (define (model-perform env cmd run)
    (let ((disk (env-disk env)) (args (cdr cmd)))
      (define (on-disk d e) (values (env-with-disk env d) e))
      (case (car cmd)
        ((lock)
         (let ((lock (env-lock env)))
           (cond ((eq? lock 'unsupported) (values env '(unsupported)))
                 ((not lock) (values (env-with-lock env run) '(held)))
                 (else (values env '(busy))))))
        ((look)
         (values env
                 (list 'seen
                       (map (lambda (p) (tag-at disk p)) (take args 9))
                       (header (content-at disk (cadr args)))
                       (map (lambda (e) (cons (entry-path e) (entry-tag e)))
                            (filter (lambda (e) (prefix? (list-ref args 9) (entry-path e))) disk))
                       (and (present? disk (cadr args)) (list #o600 1000 1000)))))
        ((inspect-backup)
         (let ((c (content-at disk (car args))))
           (values env (if (and c (eq? (car c) 'backup))
                           (list 'read T (cadr c) "ok")
                           '(failed "file is not a database")))))
        ((probe)
         (let ((live (car args)) (e (disk-ref disk (car args))))
           (cond ((not e) (values env '(gone)))
                 ((locked-by-other? env live) (values env '(busy "database is locked")))
                 ((database? (entry-content e))
                  (let ((d (fold-sides disk (entry-tag e))))
                    (on-disk d (list 'held (present? d live-wal) (present? d live-shm)
                                     (present? d live-journal)))))
                 (else
                  (values env (list 'not-a-database (present? disk live-wal) (present? disk live-shm)
                                    (present? disk live-journal)))))))
        ((inspect-part)
         (let ((c (content-at disk (car args)))
               (j (present? disk (cadr args))) (w (present? disk (caddr args))))
           (values env
                   (cond ((not c) '(failed "unable to open database file"))
                         ((copy-readable? c)
                          (list 'read (if (eq? (cadr c) 'wal) 'wal 'delete) T (caddr c) "ok" j w))
                         (else '(failed "database disk image is malformed"))))))
        ((remove) (on-disk (fold-left disk-remove disk args) '(done)))
        ((copy)
         (let ((from (content-at disk (car args))) (to (cadr args)))
           (cond ((present? disk to) (values env '(failed "output file already exists")))
                 ((and from (eq? (car from) 'backup))
                  (on-disk (disk-set disk to (copy-tag run) (copy-of from (car args) 'rollback run))
                           '(done)))
                 (else (values env '(failed "unable to open database file"))))))
        ((mark)
         (let ((c (content-at disk (car args))))
           (cond ((not (copy-readable? c)) (values env '(failed "not a database")))
                 ((list-ref c 3)
                  (on-disk (disk-set disk (car args) (tag-at disk (car args)) (with-copy c 4 #t))
                           '(written)))
                 (else (values env '(no-table))))))
        ((set-wal)
         (let ((c (content-at disk (car args))))
           (if (copy-readable? c)
               (on-disk (disk-set disk (car args) (tag-at disk (car args)) (with-copy c 1 'wal))
                        '(done))
               (values env '(failed "not a database")))))
        ((own)
         (let ((c (content-at disk (car args))))
           (if (and c (eq? (car c) 'copy))
               (on-disk (disk-set disk (car args) (tag-at disk (car args)) (with-copy c 7 #t))
                        '(done))
               (values env '(failed "No such file or directory")))))
        ((hold)
         (let ((live (car args)) (e (disk-ref disk (car args))))
           (cond ((not e) (values env '(gone)))
                 ((locked-by-other? env live) (values env '(busy "database is locked")))
                 ((database? (entry-content e))
                  (values (env-with-held (env-with-disk env (hold-sides disk (entry-tag e)))
                                         (cons run (entry-tag e)))
                          (list 'held (entry-tag e))))
                 (else (values env (list 'not-a-database (entry-tag e)))))))
        ((scan)
         (values env (if (and (foreign-tag env) (eq? (foreign-tag env) (car args))) '(open 4242) '(clear))))
        ((move-sides)
         (let loop ((d disk) (pairs args))
           (cond ((null? pairs) (on-disk d '(done)))
                 ((not (present? d (car pairs))) (loop d (cddr pairs)))
                 ((present? d (cadr pairs)) (on-disk d '(failed "File exists")))
                 (else (loop (disk-rename d (car pairs) (cadr pairs)) (cddr pairs))))))
        ((rename)
         (let ((from (car args)) (to (cadr args)))
           (cond ((not (present? disk from)) (values env '(failed "No such file or directory")))
                 ((present? disk to) (values env '(taken "File exists")))
                 (else (on-disk (disk-rename disk from to) '(done))))))
        ((release)
         (let ((env (let-go-hold env run)))
           (values env (cons 'released (map (lambda (p) (present? disk p)) args)))))
        ((sync-directory) (values env '(done)))
        (else (assertion-violation 'model-perform "no such command" cmd)))))

  ;; let-go-hold : Env Natural -> Env     the run's hold closed, its lock kept
  (define (let-go-hold env run)
    (let ((h (env-held env)))
      (if (and h (= (car h) run)) (env-with-held env #f) env)))

  ;; partial-copy : Disk (List String String) Natural -> Disk
  ;; A copy from FROM to TO stopped part way: a partial file and its journal.
  (define (partial-copy disk args run)
    (let ((from (content-at disk (car args))) (to (cadr args)))
      (if (or (present? disk to) (not from) (not (eq? (car from) 'backup)))
          disk
          (disk-set (disk-set disk to (copy-tag run) (copy-of from (car args) 'partial run))
                    (s+ to "-journal") 'side (list 'journal (copy-tag run))))))

  ;; model-fail : Env Command Natural -> (U #f (Pair Env Event))
  ;; The command failing. A probe's or a hold's failure is a server that
  ;; holds the file; a lock's, a directory that cannot be opened.
  (define (model-fail env cmd run)
    (case (car cmd)
      ((lock look inspect-backup inspect-part remove mark set-wal own move-sides rename release
        sync-directory)
       (cons env '(failed "injected")))
      ((probe hold) (cons env '(busy "database is locked")))
      ((scan) (cons env '(unseen "injected")))
      ((copy) (cons (env-with-disk env (partial-copy (env-disk env) (cdr cmd) run)) '(failed "disk full")))
      (else #f)))

  ;; model-kill-during : Env Command Natural -> (U #f Env)
  ;; What a kill inside the command leaves, when that differs from a kill
  ;; before it; the run's lock and hold are gone either way.
  (define (model-kill-during env cmd run)
    (let* ((disk (env-disk env))
           (d (case (car cmd)
                ((copy) (let ((d (partial-copy disk (cdr cmd) run))) (and (not (equal? d disk)) d)))
                ((mark set-wal)
                 (let ((p (cadr cmd)))
                   (and (present? disk p) (disk-set disk (s+ p "-journal") 'side (list 'journal (tag-at disk p))))))
                ((remove)
                 (let ((first (find (lambda (p) (present? disk p)) (cdr cmd))))
                   (and first (disk-remove disk first))))
                ((move-sides)
                 (let loop ((pairs (cdr cmd)))
                   (cond ((null? pairs) #f)
                         ((and (present? disk (car pairs)) (not (present? disk (cadr pairs))))
                          (disk-rename disk (car pairs) (cadr pairs)))
                         (else (loop (cddr pairs))))))
                ((hold)
                 (let ((e (disk-ref disk (cadr cmd))))
                   (and e (database? (entry-content e)) (not (locked-by-other? env (cadr cmd)))
                        (let ((d (hold-sides disk (entry-tag e)))) (and (not (equal? d disk)) d)))))
                (else #f))))
      (and d (let-go (env-with-disk env d) run))))

  ;;; The properties

  ;; whole-right? : (U Content #f) -> Boolean
  ;; A copy in WAL whose mark is new when it has the restores table.
  (define (whole-right? c)
    (and c (eq? (car c) 'copy) (eq? (cadr c) 'wal) (eq? (list-ref c 3) (list-ref c 4))))

  (define (aside-name? path)
    (and (prefix? aside-prefix path) (not (side-name? path))))

  (define (show x) (call-with-string-output-port (lambda (p) (write x p))))

  ;; second-run-refused : Env -> (U #f String)
  ;; While a run holds the lock: another run, started now, is refused at
  ;; its first command, changes nothing, and says why.
  (define (second-run-refused env)
    (let ((s0 (restore-start (model-input 99 10 model-file))))
      (let-values (((env2 ev) (model-perform env (restore-command s0) 99)))
        (let-values (((s1 c) (restore-step s0 ev)))
          (cond ((not (equal? env2 env)) "a second run's lock changed something")
                ((not (restore-ended? s1)) "a second run went on while the lock is held")
                (else
                 (let ((r (restore-result s1)))
                   (and (not (and (= (car r) 1) (null? (cadr r)) (= (length (caddr r)) 1)
                                  (prefix? "another techo command is using a database in " (car (caddr r)))))
                        (s+ "a second run ended otherwise: " (show r))))))))))

  ;; hold-state : (Listof State) (Pair Natural Symbol) -> (U State #f)
  ;; The state of the run whose hold H is: the one run alive, or, of two,
  ;; run N's at place N.
  (define (hold-state states h)
    (cond ((= (length states) 1) (car states))
          ((<= 1 (car h) (length states)) (list-ref states (- (car h) 1)))
          (else #f)))

  ;; model-invariant : Disk Env (Listof State) -> (U #f String)
  ;; START is the disk the first run began on; STATES the runs alive, in
  ;; run order (one run alive: the run whose hold it is). In every world:
  ;; both backups are as they were; no file holds another file's frames;
  ;; LIVE holds nothing, what it held at the start, or a whole copy with a
  ;; new mark (when the backup has the table); no side file of another is
  ;; beside a copy at LIVE; the old database is in one place, LIVE or a
  ;; set-aside name, and its frames only beside it; while a run is between
  ;; its hold and the old file's move, the file at LIVE is the one it holds
  ;; (no connection can lock it); no run places its copy, or syncs, with
  ;; its hold still on; a second run is refused while one holds the lock;
  ;; a run that ended with nothing at LIVE named where the old database is
  ;; (one run at a time: of two at once, the one that moved it names it
  ;; when it ends).
  (define (model-invariant start env states)
    (let* ((disk (env-disk env))
           (live (content-at disk model-live))
           (live-tag (tag-at disk model-live))
           (olds (filter (lambda (e) (eq? (entry-tag e) 'old)) disk))
           (had-old? (exists (lambda (e) (eq? (entry-tag e) 'old)) start)))
      (cond
       ((exists (lambda (p) (not (equal? (disk-ref disk p) (disk-ref start p)))) backups)
        "a backup changed")
       ((exists (lambda (e) (eq? (car (entry-content e)) 'damaged)) disk)
        "a file holds another file's frames: SQLite folded them in")
       ((and live (not (or (equal? live (content-at start model-live)) (whole-right? live))))
        (s+ "LIVE holds a partial or wrong database: " (show live)))
       ((and live (eq? (car live) 'copy)
             (exists (lambda (p) (and (present? disk p) (not (owned? disk p live-tag))))
                     (list live-wal live-shm live-journal)))
        "a side file not its own is beside the restored file")
       ((and had-old? (not (= (length olds) 1)))
        "the old database is lost, or in two places")
       ((and had-old?
             (not (or (string=? (entry-path (car olds)) model-live)
                      (aside-name? (entry-path (car olds))))))
        (s+ "the old database is neither at LIVE nor set aside: " (entry-path (car olds))))
       ((exists (lambda (e) (and (equal? (entry-content e) '(wal old #t))
                                 (not (and (pair? olds)
                                           (string=? (entry-path e) (s+ (entry-path (car olds)) "-wal"))))))
                disk)
        "the old database's frames are parted from it")
       ((exists (lambda (s) (and (memq (car s) '(moving-sides moving-aside))
                                 live (database? live)
                                 (not (and (env-held env) (eq? (cdr (env-held env)) live-tag)))))
                states)
        "a connection could open LIVE inside a run's hold")
       ((let ((h (env-held env)))
          (and h (let ((s (hold-state states h))) (and s (memq (car s) '(placing syncing)) #t))))
        "a run places its copy with its hold still on")
       ((and (number? (env-lock env)) (second-run-refused env)) => (lambda (m) m))
       ;; A run whose look failed saw nothing and changed nothing: it cannot
       ;; name what it never saw, and is exempt (the explorer found it).
       ((exists (lambda (state)
                  (and (restore-ended? state) (= (length states) 1) (not live) (pair? olds)
                       (let ((r (restore-result state)))
                         (not (or (exists (lambda (line) (prefix? "cannot look at " line)) (caddr r))
                                  (exists (lambda (line) (contains? line (entry-path (car olds))))
                                          (append (cadr r) (caddr r))))))))
                states)
        "a run ended with nothing at LIVE and did not say where the old database is")
       (else #f))))

  ;; after-prefix : String String -> (U String #f)     what follows PRE in LINE
  (define (after-prefix pre line)
    (and (prefix? pre line) (substring line (string-length pre) (string-length line))))

  ;; lines-true : Env State Natural String (U Symbol #f) -> (U #f String)
  ;; An ended run's lines, as true as the moment it ended: "restored" means
  ;; LIVE holds its copy of FILE, or (two runs, no lock) a set-aside name
  ;; does, where the other run moved it after it was placed and named it as
  ;; the old database it saw; "the old database is at X" that X holds
  ;; what LIVE held at the run's look (SEEN-TAG); "an earlier restore set a
  ;; database aside at X" that X is a set-aside database there; "nothing is
  ;; at LIVE now" that nothing is.
  (define (lines-true env state run file seen-tag)
    (let* ((disk (env-disk env)) (r (restore-result state)) (lines (append (cadr r) (caddr r))))
      (define (bad line why) (s+ "run " (n->s run) "'s line is not true (" why "): " line))
      (let loop ((ls lines))
        (if (null? ls)
            #f
            (let ((line (car ls)))
              (cond
               ((and (= (car r) 0) (string=? line (s+ "restored " file " to " model-live))
                     (not (equal? (model-copy-at disk) (list file run)))
                     (not (exists (lambda (e) (and (aside-name? (entry-path e))
                                                   (eq? (entry-tag e) (copy-tag run))))
                                  disk)))
                (bad line "its copy is neither at LIVE nor set aside"))
               ((after-prefix "the old database is at " line)
                => (lambda (x) (if (and seen-tag (eq? (tag-at disk x) seen-tag))
                                   (loop (cdr ls))
                                   (bad line "it does not hold what the run's look saw at LIVE"))))
               ((after-prefix "an earlier restore set a database aside at " line)
                => (lambda (x) (let ((c (content-at disk x)))
                                 (if (and (aside-name? x) c (or (database? c) (eq? (car c) 'junk)))
                                     (loop (cdr ls))
                                     (bad line "no set-aside database is there")))))
               ((and (string=? line (s+ "nothing is at " model-live " now: run restore again"))
                     (present? disk model-live))
                (bad line "something is at LIVE"))
               (else (loop (cdr ls)))))))))

  ;; part-path? : String -> Boolean     a run's part, or one of its side files
  (define (part-path? p)
    (let ((m (fold-left (lambda (acc suf)
                          (if (suffix? suf acc) (substring acc 0 (- (string-length acc) (string-length suf))) acc))
                        p side-suffixes)))
      (and (prefix? (s+ model-live ".") m) (suffix? ".part" m) (not (aside-name? m)))))

  (define left-prefix "left in place, as another restore may be making them: ")

  ;; model-final-check : Disk Env State String Natural -> (U #f String)
  ;; The run ended 0; LIVE holds a whole copy, with a new mark when it has
  ;; the table, of exactly FILE, the file the last run named, made by that
  ;; run, RUN, with the old file's mode when it set one aside; no part file
  ;; of any run is left, but those its lines name as left in place (the
  ;; lock unsupported or failed); the lock and the hold are let go of.
  (define (model-final-check start env state file run)
    (let* ((disk (env-disk env))
           (r (and (restore-ended? state) (restore-result state)))
           (backup (content-at start file))
           (live (content-at disk model-live)))
      (cond ((not r) "the run did not end")
            ((not (= (car r) 0))
             (s+ "the run ended with status " (n->s (car r)) ": " (show (caddr r))))
            ((not (whole-right? live)) (s+ "LIVE does not hold a whole copy: " (show live)))
            ((not (equal? (list-ref live 5) file))
             (s+ "LIVE holds a copy of " (list-ref live 5) ", not of " file))
            ((not (= (list-ref live 6) run))
             (s+ "LIVE holds run " (n->s (list-ref live 6)) "'s copy, not run "
                 (n->s run) "'s"))
            ((not (= (caddr live) (cadr backup))) "LIVE's copy is not at the backup's version")
            ((and (exists (lambda (l) (prefix? "the old database is at " l)) (cadr r))
                  (not (list-ref live 7)))
             "LIVE's copy does not have the old file's mode and owner")
            ((exists (lambda (e) (let ((p (entry-path e)))
                                   (and (part-path? p)
                                        (not (exists (lambda (l) (and (prefix? left-prefix l) (contains? l p)))
                                                     (cadr r))))))
                     disk)
             "a part file is left that the run did not name as left in place")
            ((or (env-lock env) (env-held env)) "the lock or the hold is still on")
            (else #f))))

  ;;; Runs

  ;; step-run : Env State Natural -> (values Env State Command)
  ;; One command of run RUN performed as asked; a run that ends lets go of
  ;; what it holds, as the shell's loop does on its way out.
  (define (step-run env state run)
    (let ((cmd (restore-command state)))
      (let-values (((env2 ev) (model-perform env cmd run)))
        (let-values (((s2 c) (restore-step state ev)))
          (values (if (restore-ended? s2) (let-go env2 run) env2) s2 cmd)))))

  ;; look-tag : Command Env -> (U Symbol #f 'none)     what is at LIVE when the look runs
  (define (look-tag cmd env) (and (eq? (car cmd) 'look) (or (tag-at (env-disk env) model-live) 'none)))

  ;; model-run : Disk Env State Natural
  ;;             -> (U (List 'ok Env State (Listof Command))
  ;;                   (List 'violated String (Listof Command)))
  ;; Run RUN from STATE in ENV until it ends, every command performed as
  ;; asked, the invariant checked in every world and its lines when it
  ;; ends. Its FILE is the look's first name.
  (define (model-run start env state run)
    (let loop ((env env) (state state) (n 0) (trace '()) (seen #f) (file #f))
      (cond ((model-invariant start env (list state))
             => (lambda (m) (list 'violated m (reverse trace))))
            ((restore-ended? state)
             (cond ((and file (lines-true env state run file (if (eq? seen 'none) #f seen)))
                    => (lambda (m) (list 'violated m (reverse trace))))
                   (else (list 'ok env state (reverse trace)))))
            ((> n 60) (list 'violated "the run did not end in 60 steps" (reverse trace)))
            (else
             (let* ((cmd (restore-command state))
                    (seen (or (look-tag cmd env) seen))
                    (file (or file (and (eq? (car cmd) 'look) (cadr cmd)))))
               (let-values (((env2 s2 c) (step-run env state run)))
                 (loop env2 s2 (+ n 1) (cons cmd trace) seen file)))))))

  ;; model-prefix-kills : (List String Disk Natural) String
  ;;                      -> (Listof (List String Any String))
  ;; The first run, of model-file; then for each i from 0 to its number of
  ;; commands: the first run killed after i commands, and a second run, of
  ;; FILE2, from that environment. The second run must end well, its lines
  ;; true: after a kill late in the first run they name where the original
  ;; really is. Each problem found: the start's name, i (or first-run),
  ;; the problem.
  (define (model-prefix-kills entry file2)
    (let* ((name (car entry)) (start (cadr entry)) (latest (caddr entry))
           (s0 (restore-start (model-input 1 latest model-file)))
           (first (model-run start (model-env start) s0 1)))
      (cond
       ((eq? (car first) 'violated) (list (list name 'first-run (cadr first))))
       ((model-final-check start (cadr first) (caddr first) model-file 1)
        => (lambda (m) (list (list name 'first-run m))))
       (else
        (let ((k (length (cadddr first))))
          (let loop ((i 0) (env (model-env start)) (state s0) (acc '()))
            (let* ((env-after-kill (let-go env 1))
                   (second (model-run start env-after-kill
                                      (restore-start (model-input 2 latest file2)) 2))
                   (bad (if (eq? (car second) 'violated)
                            (cadr second)
                            (model-final-check start (cadr second) (caddr second) file2 2)))
                   (acc (if bad (cons (list name i bad) acc) acc)))
              (if (= i k)
                  (reverse acc)
                  (let-values (((env2 s2 cmd) (step-run env state 1)))
                    (loop (+ i 1) env2 s2 acc))))))))))

  ;; foreign-open-steps : Env State Boolean -> (Listof (Pair Label Env))
  ;; What a foreign program may do now, the run at STATE: open the file at
  ;; LIVE, when it is a database, either
  ;;   - and write at once (a server, the sqlite3 shell): it holds a lock,
  ;;     and its frames are in LIVE's -wal, a -shm beside them; only when
  ;;     no hold is on the file; or
  ;;   - without reading (sqlite3_open takes no lock): (lazy . tag), on the
  ;;     file of that tag wherever it goes; no hold keeps it out. Not in the
  ;;     run's window between its scan and its move aside (moving-sides,
  ;;     moving-aside) unless WINDOW?: there it is the stated limit (F1).
  (define (foreign-open-steps env state window?)
    (let* ((disk (env-disk env)) (e (disk-ref disk model-live)))
      (if (and e (database? (entry-content e)) (not (env-foreign env)))
          (append
           (if (not (locked-by-other? env model-live))
               (let* ((tag (entry-tag e))
                      (d (disk-set disk live-wal 'side (list 'wal tag #t)))
                      (d (if (present? d live-shm) d (disk-set d live-shm 'side (list 'shm tag)))))
                 (list (cons '(foreign open) (env-with-foreign (env-with-disk env d) tag))))
               '())
           (if (or window? (not (memq (car state) '(moving-sides moving-aside))))
               (list (cons '(foreign open-lazy) (env-with-foreign env (cons 'lazy (entry-tag e)))))
               '()))
          '())))

  ;; foreign-end-steps : Env -> (Listof (Pair Label Env))
  ;; A program open without a lock: its first write, once no hold is on
  ;; its file, puts its frames in LIVE's -wal BY NAME, whatever is at LIVE
  ;; now (it then holds a lock); or it closes, having written nothing. One
  ;; that holds a lock: it closes (its frames folded and its side files
  ;; deleted by name, but only when its file is still at LIVE: SQLite sees a
  ;; file that moved and does neither, measured) or is killed (its frames
  ;; left).
  (define (foreign-end-steps env)
    (let ((f (env-foreign env)) (disk (env-disk env)))
      (cond ((pair? f)
             (let ((tag (cdr f)) (h (env-held env)))
               (cons (cons '(foreign close-lazy) (env-with-foreign env #f))
                     (if (and h (eq? (cdr h) tag))
                         '()
                         (let* ((d (disk-set disk live-wal 'side (list 'wal tag #t)))
                                (d (if (present? d live-shm) d (disk-set d live-shm 'side (list 'shm tag)))))
                           (list (cons '(foreign write) (env-with-foreign (env-with-disk env d) tag))))))))
            (f (list (cons '(foreign close)
                           (env-with-foreign (env-with-disk env (if (eq? (tag-at disk model-live) f)
                                                                    (fold-sides disk f)
                                                                    disk))
                                             #f))
                     (cons '(foreign killed) (env-with-foreign env #f))))
            (else '()))))

  ;; model-explore : (case-> ((List String Disk Natural) Natural Natural Natural
  ;;                          -> (U (List 'ok Natural) (List 'violated String (Listof Label))
  ;;                                (List 'cycle (Listof Label))))
  ;;                         ((List String Disk Natural) Natural Natural Natural Boolean -> ...))
  ;; The explorer over worlds (env state run kills fails foreigns file
  ;; seen): each command performed, failed (while FAILS last), or the run
  ;; killed before it or inside it (while KILLS last), a kill starting the
  ;; next run at once; and, while FOREIGNS last, a foreign program opens
  ;; the live file between two commands, holding a lock and writing, or
  ;; without reading (foreign-open-steps), and later writes, closes or is
  ;; killed. With WINDOW?, the program without a lock may open it between
  ;; a run's scan and its move aside too: the stated limit (F1). The
  ;; first run names model-file; each later one either backup. A run that
  ;; ends 1 is followed by another, up to 2 + KILLS + FAILS + FOREIGNS runs, so a
  ;; refusal that never clears ends at the final check. A run's lines are
  ;; checked when it ends.
  (define model-explore
    (case-lambda
      ((entry kills fails foreigns) (model-explore entry kills fails foreigns #f))
      ((entry kills fails foreigns window?) (explore-one entry kills fails foreigns window?))))

  (define (explore-one entry kills fails foreigns window?)
    (let* ((start (cadr entry)) (latest (caddr entry))
           (max-runs (+ 2 kills fails foreigns))
           (begin-run (lambda (env n k f g file)
                        (list env (restore-start (model-input n latest file)) n k f g file #f)))
           (next-runs (lambda (label env n k f g)
                        (map (lambda (file)
                               (cons (list label file) (begin-run (let-go env n) (+ n 1) k f g file)))
                             backups))))
      (explore
       (begin-run (model-env start) 1 kills fails foreigns model-file)
       (lambda (w)
         (let ((env (list-ref w 0)) (state (list-ref w 1)) (n (list-ref w 2)) (k (list-ref w 3))
               (f (list-ref w 4)) (g (list-ref w 5)) (file (list-ref w 6)) (seen (list-ref w 7)))
           (define (world env state k f g seen) (list env state n k f g file seen))
           (append
            (if (> g 0)
                (map (lambda (x) (cons (car x) (world (cdr x) state k f (- g 1) seen)))
                     (foreign-open-steps env state window?))
                '())
            (map (lambda (x) (cons (car x) (world (cdr x) state k f g seen)))
                 (foreign-end-steps env))
            (if (restore-ended? state)
                (if (or (= (car (restore-result state)) 0) (>= n max-runs))
                    '()
                    (next-runs 'rerun env n k f g))
                (let* ((cmd (restore-command state))
                       (seen2 (or (look-tag cmd env) seen)))
                  (append
                   (let-values (((env2 s2 c) (step-run env state n)))
                     (list (cons (list 'ok (car cmd)) (world env2 s2 k f g seen2))))
                   (let ((r (and (> f 0) (model-fail env cmd n))))
                     (if r
                         (let-values (((s2 c) (restore-step state (cdr r))))
                           (list (cons (list 'fail (car cmd))
                                       (world (if (restore-ended? s2) (let-go (car r) n) (car r))
                                              s2 k (- f 1) g seen2))))
                         '()))
                   (if (> k 0)
                       (next-runs (list 'kill-before (car cmd)) env n (- k 1) f g)
                       '())
                   (let ((env2 (and (> k 0) (model-kill-during env cmd n))))
                     (if env2
                         (next-runs (list 'kill-inside (car cmd)) env2 n (- k 1) f g)
                         '()))))))))
       (lambda (w)
         (let ((state (list-ref w 1)))
           (or (model-invariant start (list-ref w 0) (list state))
               (and (restore-ended? state)
                    (let ((seen (list-ref w 7)))
                      (lines-true (list-ref w 0) state (list-ref w 2) (list-ref w 6)
                                  (if (eq? seen 'none) #f seen)))))))
       (lambda (w)
         (let* ((env (list-ref w 0)) (state (list-ref w 1)) (n (list-ref w 2)) (r (restore-result state)))
           (if (or (env-foreign env)
                   (and (= (car r) 1) (pair? (caddr r))
                        (or (suffix? in-use-suffix (car (caddr r))) (contains? (car (caddr r)) open-infix))))
               ;; A refusal because a connection had the file open is right;
               ;; once it is closed, one more run must end well.
               (let* ((f (env-foreign env))
                      (env (cond ((pair? f) (env-with-foreign env #f))
                                 ((and f (eq? (tag-at (env-disk env) model-live) f))
                                  (env-with-foreign (env-with-disk env (fold-sides (env-disk env) f)) #f))
                                 (f (env-with-foreign env #f))
                                 (else env)))
                      (again (model-run start env (restore-start (model-input (+ n 1) latest model-file)) (+ n 1))))
                 (if (eq? (car again) 'violated)
                     (s+ "the run after the connection closed: " (cadr again))
                     (model-final-check start (cadr again) (caddr again) model-file (+ n 1))))
               (model-final-check start env state (list-ref w 6) n))))
       (lambda (w) (string-hash (show w))))))

  (define in-use-suffix ": the database is in use: stop the server first")
  (define open-infix " is open in another program (pid ")

  ;; model-explore-two : (List String Disk Natural) [Boolean]
  ;;                     -> (U (List 'ok Natural) (List 'violated String (Listof Label)) ...)
  ;; Two runs at once with the directory's lock unsupported, run 1 naming
  ;; model-file and run 2 model-other, interleaved at every point; no kill,
  ;; no failure. Worlds are (env state1 state2 seen1 seen2 bad). Each run's
  ;; lines are checked the moment it ends (later, the other run may set its
  ;; copy aside, and say so). With LIE?, the shell's hold answers the
  ;; identity the run's look saw, whatever it holds: the check the hold's
  ;; identity makes, gone; the explorer must then find a violation.
  ;;
  ;; What the unsupported lock still guarantees, held here in every world:
  ;; LIVE holds nothing, the old database, or a whole marked copy of one
  ;; of the FILEs made by the run that names it; the old database is in
  ;; one place, its frames beside it; no side file of another is beside a
  ;; copy at LIVE; from a run's hold until its move, no connection can open
  ;; the file at LIVE; each run's lines are true when it ends ("restored":
  ;; its copy is at LIVE, or set aside by the other run); and at the end,
  ;; at least one run ended 0, LIVE holds the copy of a run that ended 0,
  ;; of the FILE it named, and no part is left. Not guaranteed: which FILE
  ;; ends at LIVE; that a run that ends 0 still has its copy at LIVE when it
  ;; ends, or after (between its placing and its end the other run may set
  ;; the copy aside, and names it then as the old database it saw); that
  ;; a run refused meanwhile ("went away", "changed") names where the old
  ;; database is (the run that moved it does); and, over a live file that
  ;; is no database, any of the above that the hold gives: nothing can be
  ;; held on a file SQLite will not lock, so the other run may place its
  ;; copy between this run's hold and its move aside, and this run then
  ;; sets that copy aside as the old database (F4, a stated limit: the
  ;; suite's test shows the explorer finding it).
  (define model-explore-two
    (case-lambda
      ((entry) (model-explore-two entry #f))
      ((entry lie?)
       (let* ((start (cadr entry)) (latest (caddr entry))
              (files (vector #f model-file model-other)))
         (explore
          (list (env-with-lock (model-env start) 'unsupported)
                (restore-start (model-input 1 latest model-file))
                (restore-start (model-input 2 latest model-other))
                #f #f #f)
          (lambda (w)
            (if (list-ref w 5)
                '()
                (apply append
                       (map (lambda (run)
                              (let ((env (car w)) (state (list-ref w run)) (seen (list-ref w (+ run 2))))
                                (if (restore-ended? state)
                                    '()
                                    (let* ((cmd (restore-command state))
                                           (seen2 (or (look-tag cmd env) seen)))
                                      (let-values (((env2 ev) (model-perform env cmd run)))
                                        (let* ((ev (if (and lie? (eq? (car cmd) 'hold) (eq? (car ev) 'held))
                                                       (list 'held seen2)
                                                       ev)))
                                          (let-values (((s2 c) (restore-step state ev)))
                                            (let* ((env3 (if (restore-ended? s2) (let-go env2 run) env2))
                                                   (bad (and (restore-ended? s2)
                                                             (lines-true env3 s2 run (vector-ref files run)
                                                                         (if (eq? seen2 'none) #f seen2))))
                                                   (w2 (list env3
                                                             (if (= run 1) s2 (list-ref w 1))
                                                             (if (= run 2) s2 (list-ref w 2))
                                                             (if (= run 1) seen2 (list-ref w 3))
                                                             (if (= run 2) seen2 (list-ref w 4))
                                                             bad)))
                                              (list (cons (list run (car cmd)) w2))))))))))
                            '(1 2)))))
          (lambda (w)
            (or (list-ref w 5)
                (model-invariant start (car w) (list (list-ref w 1) (list-ref w 2)))))
          (lambda (w)
            (let* ((env (car w)) (disk (env-disk env))
                   (r1 (restore-result (list-ref w 1))) (r2 (restore-result (list-ref w 2)))
                   (at (model-copy-at disk)))
              (cond ((not (or (= (car r1) 0) (= (car r2) 0)))
                     (s+ "neither run ended 0: " (show (list r1 r2))))
                    ((not at) (s+ "LIVE holds no copy: " (show (content-at disk model-live))))
                    ((not (= 0 (car (if (= (cadr at) 1) r1 r2))))
                     "LIVE holds the copy of a run that did not end 0")
                    ((not (equal? (car at) (vector-ref files (cadr at))))
                     "LIVE holds a copy of the other run's FILE")
                    ((exists (lambda (e) (or (member (entry-path e) (part-files 1))
                                             (member (entry-path e) (part-files 2))))
                             disk)
                     "a part file is left")
                    ((env-held env) "a hold is still on")
                    (else #f))))
          (lambda (w) (string-hash (show w))))))))
)

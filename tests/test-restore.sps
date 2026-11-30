#!r6rs
;;; The restore suite: (techo restore), the shell of `techo restore FILE`
;;; (slice 9a; ADR-0009, amended 2026-11-30), which performs the commands
;;; of (techo restore-steps)'s table on real files under
;;; build/test-restore/<unique>/, with real `techo serve` processes where
;;; it says so.
;;;
;;;   the stamp     UTC to the millisecond
;;;   placing       no live file; over one; over one a killed server left
;;;                 a -wal beside; twice; an older backup, then migrate;
;;;                 serve's check takes each restored file; the directory
;;;                 synced, and a failed sync said; a backup a stopped
;;;                 server's look left side files beside
;;;   refusals      beside a running server, an idle one, one whose file
;;;                 cannot be written; another program's database; a -wal
;;;                 or -journal with no live file; FILE the live file, the
;;;                 part, a set-aside file, by name and by link; FILE
;;;                 missing, newer, not Techo's, damaged, with a -wal:
;;;                 each with nothing changed
;;;   FILE          never written: a WAL-mode FILE's bytes and directory as
;;;                 they were
;;;   the part      one left by a killed run, whole or not, removed and
;;;                 FILE copied again
;;;   kills         a child killed after each command of the happy path,
;;;                 then a second run with the same FILE and with another
;;;   the command   its lines printed; `techo restore` through techo.sps
;;;   the source    no SQL of the node store's written in it
;;;
;;; Everything that can raise is computed under `attempt`, and a raise
;;; comes out as a value the expectation never is.
(import (rnrs)
        (only (chezscheme) mkdir directory-list delete-directory file-directory? chmod
                           current-directory current-time time-second time-nanosecond system
                           getenv library-directories sleep make-time real-time parameterize)
        (rename (only (chezscheme) current-output-port current-error-port file-exists?)
                (current-output-port output-param) (current-error-port error-param)
                (file-exists? chez-file-exists?))
        (srfi :64)
        (chez-sqlite3)
        (techo-testing)
        (techo migrations)
        (techo db)
        (only (techo doorway) doorway-set-up doorway-tear-down run-job! make-job-shell)
        (only (techo transaction) write-start write-step)
        (only (techo store) insert-account! insert-key!)
        (only (techo node-store) insert-node!)
        (only (techo keys) key-secret)
        (only (techo auth) key-hash)
        (only (chez-sodium) random-bytes)
        (http-client)
        (techo files)
        (techo backup)
        (techo restore))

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

(define (answers thunk) (call-with-values thunk list))
(define (s+ . xs) (apply string-append xs))

;;; Files

(define (rm-tree! p)
  (cond ((file-directory? p)
         (for-each (lambda (n) (rm-tree! (string-append p "/" n)))
                   (directory-list p))
         (delete-directory p))
        ((chez-file-exists? p #f) (delete-file p))))

(define (make-dir! p) (unless (file-directory? p) (mkdir p #o755)))

(define test-dir
  (let ((t (current-time)))
    (guard (e (#t #f))
      (make-dir! "build")
      (rm-tree! "build/test-restore")
      (make-dir! "build/test-restore")
      (let ((d (string-append "build/test-restore/"
                              (number->string (time-second t)) "-"
                              (number->string (time-nanosecond t)))))
        (make-dir! d)
        (string-append (current-directory) "/" d)))))

(define (path name) (s+ (or test-dir "/no-test-dir") "/" name))
(define (there? p) (chez-file-exists? p #f))
(define (remove! p) (when (there? p) (delete-file p)))
(define (fresh-dir name) (let ((d (path name))) (rm-tree! d) (make-dir! d) d))
(define (listing d) (list-sort string<? (directory-list d)))

(define (ends? s suf)
  (let ((n (string-length s)) (k (string-length suf)))
    (and (>= n k) (string=? (substring s (- n k) n) suf))))
(define (starts? s pre)
  (and (>= (string-length s) (string-length pre))
       (string=? (substring s 0 (string-length pre)) pre)))

(define (read-bytes p)
  (let ((bv (call-with-port (open-file-input-port p) get-bytevector-all)))
    (if (eof-object? bv) (make-bytevector 0) bv)))
(define (write-bytes! p bv)
  (remove! p)
  (call-with-port (open-file-output-port p) (lambda (o) (put-bytevector o bv))))
(define (copy! from to) (write-bytes! to (read-bytes from)))

(define (quote-word s)
  (s+ "'" (apply string-append (map (lambda (c) (if (char=? c #\') "'\\''" (string c))) (string->list s))) "'"))
(define (symlink! target name) (remove! name) (system (s+ "ln -s " (quote-word target) " " (quote-word name))))
(define (hardlink! from name) (remove! name) (system (s+ "ln " (quote-word from) " " (quote-word name))))

;; snapshot : String -> (Listof (Pair String (U Bytevector 'link)))
;; Every name in D with its bytes (a link's name only): what "nothing
;; changed" compares. A -shm is left out: a reader's lock marks are in it.
(define (snapshot d)
  (map (lambda (n)
         (let ((p (s+ d "/" n)))
           (cons n (cond ((ends? n "-shm") 'shm)
                         ((not (chez-file-exists? p #t)) 'link)
                         (else (read-bytes p))))))
       (filter (lambda (n) (not (exists (lambda (s) (ends? n s)) '(".out" ".err" ".pid" ".status" ".status.tmp"))))
               (listing d))))

;;; SQLite, as the test reads it

(define (with-db db proc)
  (dynamic-wind (lambda () #f) (lambda () (proc db))
                (lambda () (guard (e (#t #f)) (close-database! db)))))
(define (plain p) (open-database p '((busy-timeout . 0))))

;; peek : String (Database -> A) -> A     immutable: nothing made beside P, the main file alone read
(define (peek p proc)
  (with-db (open-database (s+ "file://" p "?immutable=1") 'read-only 'uri '((busy-timeout . 0))) proc))
(define (value db sql . args) (vector-ref (apply query-row db sql args) 0))

(define (mark-of p) (peek p (lambda (db) (value db "SELECT mark FROM restores WHERE id = 1"))))
(define (titles p) (peek p (lambda (db) (map (lambda (r) (vector-ref r 0)) (query db "SELECT title FROM nodes ORDER BY title")))))
(define (integrity p) (peek p (lambda (db) (value db "PRAGMA integrity_check"))))
(define (mode-of p) (if (= 2 (bytevector-u8-ref (read-bytes p) 18)) 'wal 'rollback))

;;; Seeding

(define latest (latest-version migrations))
(define (first-n ms n) (if (= n 0) '() (cons (car ms) (first-n (cdr ms) (- n 1)))))

(define (job-on p ms job)
  (let ((b (doorway-set-up p 'read-write ms)))
    (dynamic-wind
      (lambda () #f)
      (lambda () (let-values (((s c) (write-start (latest-version ms)))) (run-job! write-step s (make-job-shell b) job)))
      (lambda () (doorway-tear-down b)))))

(define acct-a (make-bytevector 16 #xA1))
(define secret (key-secret (make-bytevector 32 7)))
(define (nid n) (let ((v (make-bytevector 16 0))) (bytevector-u8-set! v 6 #x70) (bytevector-u8-set! v 8 #x80)
                  (bytevector-u8-set! v 15 n) v))

(define (clean! p) (for-each (lambda (s) (remove! (s+ p s))) '("" "-wal" "-shm" "-journal")))

;; seeded : String (Listof Migration) String -> String
;; P migrated to MS's version, an account with its key, and one node
;; titled TITLE: what tells one database from another here. In WAL,
;; closed cleanly: nothing beside it.
(define (seeded p ms title)
  (clean! p)
  (migrate! p ms)
  (job-on p ms (lambda (tx)
                 (insert-account! tx acct-a "alice" "alice@example.com" "hash" 1000)
                 (insert-key! tx (make-bytevector 16 1) acct-a "device" (key-hash secret) 1100)
                 (insert-node! tx (nid 1) acct-a "note" title "b" "text/plain" "{}" #f '() 10)))
  p)

;; backed : String String -> String     DST, a backup of SRC made by (techo backup)
(define (backed src dst)
  (clean! dst)
  (let-values (((st out err) (backup! src dst #f migrations random-bytes 1 sync-directory!)))
    (unless (= st 0) (error 'backed "the backup failed" err))
    dst))

;; The templates, made once and copied for each test.
(define templates
  (attempt (lambda ()
             (let* ((orig (seeded (path "t-original.db") migrations "original"))
                    (f1 (backed (seeded (path "t-src1.db") migrations "from-file") (path "t-file.db")))
                    (f2 (backed (seeded (path "t-src2.db") migrations "from-other") (path "t-other.db")))
                    (old (backed (seeded (path "t-src9.db") (first-n migrations 9) "from-old") (path "t-old.db"))))
               (list orig f1 f2 old)))))
(define (template k) (if (and (list? templates) (= (length templates) 4)) (list-ref templates k) "/no-template"))

;; setup : String -> (List Dir Live File Other)
;; A directory of its own: live.db (the original, WAL, nothing beside it),
;; file.db and other.db (backups of two other databases, rollback mode).
(define (setup name)
  (let ((d (fresh-dir name)))
    (copy! (template 0) (s+ d "/live.db"))
    (copy! (template 1) (s+ d "/file.db"))
    (copy! (template 2) (s+ d "/other.db"))
    (list d (s+ d "/live.db") (s+ d "/file.db") (s+ d "/other.db"))))

;;; Running restore! in this process

;; The clock: each call a second later, so each run's stamp is its own.
(define clock (vector 1795515226123))
(define (now-ms) (let ((t (vector-ref clock 0))) (vector-set! clock 0 (+ t 1000)) t))
(define (next-stamp) (restore-stamp (vector-ref clock 0)))

(define syncs (vector '()))
(define (sync-counted! dir) (vector-set! syncs 0 (cons dir (vector-ref syncs 0))) (sync-directory! dir))

;; restore : String String [Observer] -> (List Status (Listof String) (Listof String))
(define restore
  (case-lambda
    ((file live) (answers (lambda () (restore! file live migrations now-ms random-bytes sync-counted!))))
    ((file live observer)
     (answers (lambda () (restore! file live migrations now-ms random-bytes sync-counted! observer))))))

;; asides : String -> (Listof String)     LIVE's set-aside databases, sorted, no -shm
(define (asides live)
  (let* ((d (let loop ((i (- (string-length live) 1))) (if (char=? (string-ref live i) #\/) (substring live 0 i) (loop (- i 1)))))
         (base (substring live (+ 1 (string-length d)) (string-length live))))
    (map (lambda (n) (s+ d "/" n))
         (filter (lambda (n) (and (starts? n (s+ base ".before-restore-")) (not (ends? n "-shm"))))
                 (listing d)))))

;; side-files : String -> (Listof String)     the suffixes of what is beside P
(define (side-files p) (filter (lambda (s) (there? (s+ p s))) '("-wal" "-shm" "-journal")))
(define (part-files live) (filter (lambda (s) (there? (s+ live ".part" s))) '("" "-wal" "-shm" "-journal")))

(define (restored-line file live) (s+ "restored " file " to " live))
(define (old-line live stamp) (s+ "the old database is at " live ".before-restore-" stamp))

;;; Children

(define (chez) (let ((c (getenv "CHEZ"))) (if (and c (> (string-length c) 0)) c "scheme")))
(define (libdirs)
  (let ((ds (map car (library-directories))))
    (fold-left (lambda (acc d) (s+ acc ":" d)) (car ds) (cdr ds))))
(define (file-text p)
  (guard (e (#t ""))
    (call-with-input-file p (lambda (i) (let ((s (get-string-all i))) (if (eof-object? s) "" s))))))
(define (first-line s)
  (let loop ((i 0))
    (cond ((= i (string-length s)) s) ((char=? (string-ref s i) #\newline) (substring s 0 i)) (else (loop (+ i 1))))))
(define (lines s)
  (let loop ((cs (string->list s)) (cur '()) (acc '()))
    (cond ((null? cs) (reverse (if (null? cur) acc (cons (list->string (reverse cur)) acc))))
          ((char=? (car cs) #\newline) (loop (cdr cs) '() (cons (list->string (reverse cur)) acc)))
          (else (loop (cdr cs) (cons (car cs) cur) acc)))))
(define (words s)
  (let loop ((cs (string->list s)) (cur '()) (acc '()))
    (define (flush) (if (null? cur) acc (cons (list->string (reverse cur)) acc)))
    (cond ((null? cs) (reverse (flush)))
          ((char=? (car cs) #\space) (loop (cdr cs) '() (flush)))
          (else (loop (cdr cs) (cons (car cs) cur) acc)))))
(define (poll ms step thunk)
  (let ((stop (+ (real-time) ms)))
    (let loop ()
      (or (thunk)
          (and (< (real-time) stop)
               (begin (sleep (make-time 'time-duration (* step 1000000) 0)) (loop)))))))

(define-record-type child (fields dir name))
(define (child-file c ext) (s+ (child-dir c) "/" (child-name c) "." ext))

;; spawn : String String String (Listof String) (Listof String) -> Child
;; The program PROG with ARGS in the background, ENV added.
(define (spawn d name prog env args)
  (let* ((c (make-child d name))
         (cmd (fold-left (lambda (acc w) (s+ acc " " (quote-word w)))
                         "exec env"
                         (append (cons "CHEZ_HTTP_HOST=127.0.0.1" env)
                                 (list (chez) "--libdirs" (libdirs) "--program" prog)
                                 args))))
    (system (s+ "( ( " cmd " ) >" (quote-word (child-file c "out")) " 2>" (quote-word (child-file c "err"))
                " </dev/null & echo $! >" (quote-word (child-file c "pid")) "; wait $!; echo $? >"
                (quote-word (child-file c "status.tmp")) "; mv " (quote-word (child-file c "status.tmp")) " "
                (quote-word (child-file c "status")) " ) >/dev/null 2>&1 &"))
    c))
(define (child-pid c) (string->number (first-line (file-text (child-file c "pid")))))
(define (child-status c) (string->number (first-line (file-text (child-file c "status")))))
(define (await c ms) (or (poll ms 20 (lambda () (child-status c))) 'no-exit))
(define (signal! c sig)
  (let ((pid (poll 5000 5 (lambda () (child-pid c)))))
    (when (and pid (not (child-status c)))
      (system (s+ "kill -" sig " " (number->string pid) " >/dev/null 2>&1")))))
(define (child-out c) (file-text (child-file c "out")))
(define (child-err c) (file-text (child-file c "err")))
(define (run-program d name prog env args)
  (let* ((c (spawn d name prog env args)) (st (await c 60000)))
    (unless (integer? st) (signal! c "KILL"))
    (list st (child-out c) (child-err c))))

(define (listening-port c)
  (poll 30000 20
        (lambda ()
          (exists (lambda (l) (let ((ws (words l)))
                                (and (= (length ws) 3) (string=? (car ws) "listening") (string->number (caddr ws)))))
                  (lines (child-out c))))))

;; serve : String String -> Child     `techo serve` on LIVE
(define (serve d live)
  (spawn d "serve" "techo.sps" (list (s+ "TECHO_DB_PATH=" live) "CHEZ_HTTP_PORT=0") '("serve")))

(define hex-digits "0123456789abcdef")
(define (fresh-uuid)
  (let ((bv (random-bytes 16)))
    (bytevector-u8-set! bv 6 (bitwise-ior #x70 (bitwise-and (bytevector-u8-ref bv 6) #x0F)))
    (bytevector-u8-set! bv 8 (bitwise-ior #x80 (bitwise-and (bytevector-u8-ref bv 8) #x3F)))
    (let ((h (apply string-append
                    (map (lambda (b) (string (string-ref hex-digits (div b 16)) (string-ref hex-digits (mod b 16))))
                         (bytevector->u8-list bv)))))
      (s+ (substring h 0 8) "-" (substring h 8 12) "-" (substring h 12 16) "-" (substring h 16 20) "-"
          (substring h 20 32)))))

;; put-node : Natural String -> Natural     one create titled TITLE, its status
(define (put-node port title)
  (call-with-http-session 'timeout-ms 20000
    (lambda (session)
      (http-response-status
       (http-request session 'put (s+ "http://127.0.0.1:" (number->string port) "/v1/nodes/" (fresh-uuid))
                     'headers (list (cons "Authorization" (s+ "Bearer " secret))
                                    (cons "Content-Type" "application/json")
                                    (cons "If-None-Match" "*"))
                     'body (string->utf8 (s+ "{\"kind\":\"note\",\"title\":\"" title
                                             "\",\"body\":\"b\",\"content_type\":\"text/plain\"}")))))))

(define (in-use-line live) (s+ live ": the database is in use: stop the server first"))

(test-begin "restore")

;;; The stamp

(test-equal "the stamp: UTC to the millisecond, no slash and no colon"
  '("19700101T000000.000Z" "20261124T101346.123Z" "20261124T101347.000Z")
  (attempt (lambda () (map restore-stamp '(0 1795515226123 1795515227000)))))

;;; Placing

(test-equal "no live file: restored, the one line; the file in WAL, current, Techo's, sound, nothing beside it; its mark new; serve's check takes it; the directory synced once; no part left; FILE's bytes as they were"
  (list (list 0 (list (restored-line (path "none/file.db") (path "none/live.db"))) '())
        'wal "ok" '() #t 'serve (list (path "none")) '() #t '("from-file"))
  (attempt (lambda ()
             (let* ((s (setup "none")) (live (cadr s)) (file (caddr s)))
               (remove! live)
               (vector-set! syncs 0 '())
               (let* ((before (read-bytes file))
                      (r (restore file live)))
                 (list r (mode-of live) (integrity live) (side-files live)
                       (not (= (mark-of live) (mark-of file)))
                       (check-db live migrations) (vector-ref syncs 0) (part-files live)
                       (bytevector=? before (read-bytes file)) (titles live)))))))

(test-equal "over a live file: restored, the old one set aside under the run's stamp, its bytes as they were; the new file is FILE's, with a mark of its own; serve's check takes it"
  (list 'lines #t '("from-file") #t #t 'serve '())
  (attempt (lambda ()
             (let* ((s (setup "over")) (live (cadr s)) (file (caddr s))
                    (before (read-bytes live)) (stamp (next-stamp))
                    (r (restore file live)))
               (list (if (equal? r (list 0 (list (restored-line file live) (old-line live stamp)) '())) 'lines r)
                     (and (there? (s+ live ".before-restore-" stamp))
                          (bytevector=? before (read-bytes (s+ live ".before-restore-" stamp))))
                     (titles live)
                     (not (= (mark-of live) (mark-of file)))
                     (not (= (mark-of live) (mark-of (s+ live ".before-restore-" stamp))))
                     (check-db live migrations)
                     (part-files live))))))

(test-equal "the same backup twice: two set-aside files, each under its run's stamp; three marks, the backup's and two new ones, all different"
  (list 0 0 2 #t)
  (attempt (lambda ()
             (let* ((s (setup "twice")) (live (cadr s)) (file (caddr s))
                    (r1 (restore file live)) (m1 (mark-of live))
                    (r2 (restore file live)) (m2 (mark-of live)) (m0 (mark-of file)))
               (list (car r1) (car r2) (length (asides live))
                     (and (not (= m1 m2)) (not (= m1 m0)) (not (= m2 m0))))))))

(test-equal "an older backup (version 9): restored at 9, the last line says to run techo migrate; migrate takes it to this binary's version with a mark of migration 10's; then serve's check takes it"
  (list (list 0 (list 'restored 'aside (s+ "the backup is at version 9 and this binary at " (number->string latest)
                                           ": run `techo migrate`")) '())
        9 'wal 'applied latest 'serve)
  (attempt (lambda ()
             (let* ((s (setup "older")) (live (cadr s)) (file (s+ (car s) "/old.db")))
               (copy! (template 3) file)
               (let* ((r (restore file live))
                      (r (if (and (= (length (cadr r)) 3)
                                  (equal? (car (cadr r)) (restored-line file live))
                                  (starts? (cadr (cadr r)) "the old database is at "))
                             (list (car r) (list 'restored 'aside (caddr (cadr r))) (caddr r))
                             r))
                      (v (peek live (lambda (db) (value db "PRAGMA user_version"))))
                      (m (mode-of live))
                      (mig (migrate! live migrations)))
                 (list r v m (car mig) (peek live (lambda (db) (value db "PRAGMA user_version")))
                       (check-db live migrations)))))))

(test-equal "a WAL-mode FILE: restored; FILE's bytes as they were and nothing left beside it"
  (list 0 #t '() '("from-file"))
  (attempt (lambda ()
             (let* ((s (setup "walfile")) (live (cadr s)) (file (s+ (car s) "/walfile.db")))
               (seeded file migrations "from-file")
               (let* ((before (read-bytes file)) (r (restore file live)))
                 (list (car r) (bytevector=? before (read-bytes file)) (side-files file) (titles live)))))))

(test-equal "a live file that is no database (R1): set aside as it is, and the backup restored"
  (list 0 #t '("from-file"))
  (attempt (lambda ()
             (let* ((s (setup "junk")) (live (cadr s)) (file (caddr s)) (junk (make-bytevector 5000 120)))
               (write-bytes! live junk)
               (let* ((stamp (next-stamp)) (r (restore file live)))
                 (list (car r) (bytevector=? junk (read-bytes (s+ live ".before-restore-" stamp))) (titles live)))))))

(test-equal "a -shm alone with no live file is no refusal: restored"
  (list 0 '("from-file"))
  (attempt (lambda ()
             (let* ((s (setup "shm-alone")) (live (cadr s)) (file (caddr s)))
               (remove! live)
               (write-bytes! (s+ live "-shm") (make-bytevector 32768 0))
               (let ((r (restore file live)))
                 (list (car r) (titles live)))))))

(test-equal "a part a killed run left, whole (a WAL copy of another backup): removed, and FILE copied again: the live file is FILE's"
  (list 0 '("from-file") '())
  (attempt (lambda ()
             (let* ((s (setup "part-whole")) (live (cadr s)) (file (caddr s)) (other (cadddr s)))
               (copy! other (s+ live ".part"))
               (with-db (open-techo-db (s+ live ".part") 'migrate) (lambda (db) (query-row db "PRAGMA journal_mode = wal")))
               (let ((r (restore file live)))
                 (list (car r) (titles live) (part-files live)))))))

(test-equal "a part a killed copy left with its hot journal: removed with it, FILE copied: the live file is FILE's, no part file left"
  (list 0 '("from-file") '())
  (attempt (lambda ()
             (let* ((s (setup "part-partial")) (live (cadr s)) (file (caddr s)) (part (s+ live ".part")))
               (write-bytes! part (make-bytevector 8192 7))
               (write-bytes! (s+ part "-journal")
                             (let ((j (make-bytevector 512 0)))
                               (for-each (lambda (i b) (bytevector-u8-set! j i b)) '(0 1 2 3 4 5 6 7)
                                         '(#xd9 #xd5 #x05 #xf9 #x20 #xa1 #x63 #xd7))
                               j))
               (let ((r (restore file live)))
                 (list (car r) (titles live) (part-files live)))))))

(test-equal "a failed sync: status 1, the done lines and the sync's line; the file is in place"
  (list 1 #t (list (s+ "cannot sync the directory " (path "sync-fail") ": Input/output error: the restore may not survive a power cut"))
        '("from-file"))
  (attempt (lambda ()
             (let* ((s (setup "sync-fail")) (live (cadr s)) (file (caddr s)))
               (let ((r (answers (lambda () (restore! file live migrations now-ms random-bytes
                                                      (lambda (dir) '(failed "Input/output error")))))))
                 (list (car r) (and (pair? (cadr r)) (equal? (car (cadr r)) (restored-line file live)))
                       (caddr r) (titles live)))))))

(test-equal "after a backup taken with the server stopped (its read-only look leaves an empty -wal and -shm beside the live file): restored"
  (list 0 '("from-file") '())
  (attempt (lambda ()
             (let* ((s (setup "after-backup")) (live (cadr s)) (file (caddr s)))
               (backed live (s+ (car s) "/fresh-backup.db"))
               (let ((r (restore file live)))
                 (list (car r) (titles live) (side-files live)))))))

;;; Refusals: nothing changed

;; refused-run : (List Dir Live File Other) String -> (List Result Boolean)
;; restore FILE to LIVE, and whether every name and byte in the directory
;; is as it was.
(define (refused-run s file)
  (let* ((d (car s)) (live (cadr s)) (before (snapshot d)) (r (restore file live)))
    (list r (equal? before (snapshot d)))))

(test-equal "FILE missing: refused, nothing changed"
  (list (list 1 '() (list (s+ (path "r-missing/none.db") ": no such file"))) #t)
  (attempt (lambda () (let ((s (setup "r-missing"))) (refused-run s (s+ (car s) "/none.db"))))))

(test-equal "FILE another program's database, and a file that is no database: refused, nothing changed"
  (list (list (list 1 '() (list (s+ (path "r-foreign/foreign.db") " is not a Techo database"))) #t)
        (list (list 1 '() (list (s+ "cannot read " (path "r-foreign/junk.db") " as a database: file is not a database"))) #t))
  (attempt (lambda ()
             (let* ((s (setup "r-foreign")) (f (s+ (car s) "/foreign.db")) (j (s+ (car s) "/junk.db")))
               (with-db (plain f) (lambda (db) (execute! db "CREATE TABLE t (x)")))
               (write-bytes! j (make-bytevector 5000 120))
               (list (refused-run s f) (refused-run s j))))))

(test-equal "FILE newer than this binary: refused, nothing changed"
  (list (list 1 '() (list (s+ (path "r-newer/file.db") " is at version " (number->string (+ latest 1))
                              ", newer than this binary's " (number->string latest) ": restore it with a newer techo")))
        #t)
  (attempt (lambda ()
             (let ((s (setup "r-newer")))
               (with-db (plain (caddr s)) (lambda (db) (execute! db (s+ "PRAGMA user_version = " (number->string (+ latest 1))))))
               (refused-run s (caddr s))))))

(test-equal "FILE damaged (its pages after the first overwritten): refused, nothing changed"
  '(1 #t #t)
  (attempt (lambda ()
             (let* ((s (setup "r-damaged")) (file (caddr s)) (bv (read-bytes file)))
               (let loop ((i 4096)) (when (< i (bytevector-length bv)) (bytevector-u8-set! bv i 255) (loop (+ i 1))))
               (write-bytes! file bv)
               (let ((r (refused-run s file)))
                 (list (car (car r)) (cadr r)
                       (let ((l (car (caddr (car r)))))
                         (or (starts? l (s+ file " fails its check: "))
                             (starts? l (s+ "cannot read " file " as a database: "))))))))))

(test-equal "FILE with a -wal beside it (a live database, or a copy that took its -wal): refused, nothing changed"
  (list (list 1 '() (list (s+ "cannot read " (path "r-filewal/file.db") " as a database: " (path "r-filewal/file.db")
                              "-wal is beside it: restore a file techo backup made")))
        #t)
  (attempt (lambda ()
             (let ((s (setup "r-filewal")))
               (write-bytes! (s+ (caddr s) "-wal") (make-bytevector 0))
               (refused-run s (caddr s))))))

(test-equal "FILE the live file itself, by its name, a hard link and a symbolic link: refused, nothing changed"
  (let ((line (lambda (f) (list 1 '() (list (s+ f " is the database at TECHO_DB_PATH: give restore a backup"))))))
    (list (list (line (path "r-same/live.db")) #t) (list (line (path "r-same/hard.db")) #t)
          (list (line (path "r-same/soft.db")) #t)))
  (attempt (lambda ()
             (let ((s (setup "r-same")))
               (hardlink! (cadr s) (s+ (car s) "/hard.db"))
               (symlink! "live.db" (s+ (car s) "/soft.db"))
               (list (refused-run s (cadr s)) (refused-run s (s+ (car s) "/hard.db"))
                     (refused-run s (s+ (car s) "/soft.db")))))))

(test-equal "FILE restore's own part: refused, nothing changed"
  (list (list 1 '() (list (s+ (path "r-part/live.db.part") " is restore's own unfinished copy: give restore a backup"))) #t)
  (attempt (lambda ()
             (let ((s (setup "r-part")))
               (copy! (caddr s) (s+ (cadr s) ".part"))
               (refused-run s (s+ (cadr s) ".part"))))))

(test-equal "FILE a set-aside file, by its name, a hard link and a symbolic link: refused, nothing changed"
  (let ((line (lambda (f) (list 1 '() (list (s+ f " was set aside by an earlier restore: copy it to another name, then restore the copy"))))))
    (list (list (line (path "r-aside/live.db.before-restore-x")) #t)
          (list (line (path "r-aside/hard.db")) #t) (list (line (path "r-aside/soft.db")) #t)))
  (attempt (lambda ()
             (let* ((s (setup "r-aside")) (aside (s+ (cadr s) ".before-restore-x")))
               (copy! (caddr s) aside)
               (hardlink! aside (s+ (car s) "/hard.db"))
               (symlink! "live.db.before-restore-x" (s+ (car s) "/soft.db"))
               (list (refused-run s aside) (refused-run s (s+ (car s) "/hard.db"))
                     (refused-run s (s+ (car s) "/soft.db")))))))

(test-equal "another program's database at the live path (R1): refused, nothing changed"
  (list (list 1 '() (list (s+ (path "r-livefor/live.db") " holds another program's database: move it away first"))) #t)
  (attempt (lambda ()
             (let ((s (setup "r-livefor")))
               (remove! (cadr s))
               (with-db (plain (cadr s)) (lambda (db) (execute! db "CREATE TABLE t (x)")))
               (refused-run s (caddr s))))))

(test-equal "a -wal, and a -journal, left with no live file: refused, nothing changed"
  (list (list (list 1 '() (list (s+ (path "r-sides/live.db") "-wal is left with no database at " (path "r-sides/live.db")
                                    ": move it away, then run restore again"))) #t)
        (list (list 1 '() (list (s+ (path "r-sides/live.db") "-journal is left with no database at " (path "r-sides/live.db")
                                    ": move it away, then run restore again"))) #t))
  (attempt (lambda ()
             (let* ((s (setup "r-sides")) (live (cadr s)))
               (remove! live)
               (write-bytes! (s+ live "-wal") (make-bytevector 100 1))
               (let ((one (refused-run s (caddr s))))
                 (remove! (s+ live "-wal"))
                 (write-bytes! (s+ live "-journal") (make-bytevector 100 1))
                 (list one (refused-run s (caddr s))))))))

(test-equal "the live file not writable (mode 444), no server: refused before SQLite opens it, so no -wal or -shm is made; nothing changed"
  (list (list 1 '() (list (s+ "cannot write " (path "r-444/live.db")
                              ", so cannot tell whether a server holds it: run restore as the server's user")))
        #t '())
  (attempt (lambda ()
             (let ((s (setup "r-444")))
               (chmod (cadr s) #o444)
               (let ((r (refused-run s (caddr s))))
                 (chmod (cadr s) #o644)
                 (append r (list (side-files (cadr s)))))))))

(test-equal "a dangling link at the live path: refused, it cannot be opened; nothing changed"
  (list (list 1 '() (list (s+ "cannot open " (path "r-dangling/live.db") ": it is a link to nothing"))) #t)
  (attempt (lambda ()
             (let ((s (setup "r-dangling")))
               (symlink! "nowhere-at-all" (cadr s))
               (refused-run s (caddr s))))))

;; killed-copy! : String -> (U Integer #f)
;; P is a VACUUM INTO of a 6 MB file by tests/journal-child.sps, killed by
;; the kernel past 1 MiB (SIGXFSZ): a file and its hot journal, whose
;; header says 0 pages. Answers the child's status.
(define (killed-copy! p)
  (let ((src (s+ p ".src")))
    (clean! src) (clean! p)
    (with-db (plain src)
      (lambda (db)
        (execute! db "CREATE TABLE junk (x)")
        (execute! db "BEGIN")
        (do ((i 0 (+ i 1))) ((= i 1500)) (execute! db "INSERT INTO junk VALUES (randomblob(4000))"))
        (execute! db "COMMIT")))
    (let ((st (s+ p ".status")))
      (system (s+ "( ulimit -f 2048; exec " (quote-word (chez)) " --libdirs " (quote-word (libdirs))
                  " --program tests/journal-child.sps vacuum " (quote-word src) " " (quote-word p)
                  " ) >/dev/null 2>&1; echo $? > " (quote-word st)))
      (string->number (first-line (file-text st))))))

(test-equal "FILE a copy killed part way (its journal's header says 0 pages): refused with the line that says so, nothing changed, the copy and its journal as they were"
  (list 153 (list (list 1 '() (list (s+ "cannot read " (path "r-unfinished/unfinished.db") " as a database: the file is a copy"
                                        " or a backup that did not finish and holds nothing: make the backup again")))
                  #t))
  (attempt (lambda ()
             (let* ((s (setup "r-unfinished")) (f (s+ (car s) "/unfinished.db")) (st (killed-copy! f)))
               (remove! (s+ f ".src")) (remove! (s+ f ".status"))
               (list st (refused-run s f))))))

;;; Beside a server

;; with-server : String (Child Natural Live File -> A) -> A
;; A directory of its own with `techo serve` on live.db, stopped after.
(define (with-server name body)
  (let* ((s (setup name)) (live (cadr s)) (c (serve (car s) live)))
    (dynamic-wind
      (lambda () #f)
      (lambda () (let ((port (listening-port c))) (if port (body c port s) (list 'no-port (child-err c)))))
      (lambda () (signal! c "TERM") (await c 30000) (signal! c "KILL")))))

(test-equal "beside an idle server: refused as in use; every name and byte as it was (the -shm aside); the server still serves after"
  (list (list 1 '() (list (in-use-line (path "idle/live.db")))) #t 201)
  (attempt (lambda ()
             (with-server "idle"
               (lambda (c port s)
                 (put-node port "before")
                 (let ((r (refused-run s (caddr s))))
                   (list (car r) (cadr r) (put-node port "after"))))))))

(test-equal "beside a server a client is writing to (`techo restore` as a process): refused as in use, status 1; every write answered 201, and every one is in the live file after the server stops"
  (list 1 (s+ "techo: " (in-use-line (path "busy/live.db")) "\n") #t #t)
  (attempt (lambda ()
             (let ((r (with-server "busy"
                        (lambda (c port s)
                          (let* ((live (cadr s))
                                 (k (spawn (car s) "restore" "techo.sps" (list (s+ "TECHO_DB_PATH=" live))
                                           (list "restore" (caddr s)))))
                            (let loop ((n 0) (statuses '()))
                              (if (and (not (child-status k)) (< n 2000))
                                  (loop (+ n 1) (cons (put-node port (s+ "w" (number->string n))) statuses))
                                  (list (await k 60000) (child-err k) statuses live))))))))
               (list (car r) (cadr r) (for-all (lambda (x) (= x 201)) (caddr r))
                     (= (+ 1 (length (caddr r))) (length (titles (cadddr r)))))))))

(test-equal "beside a running server, the live file not writable to the one who restores (mode 444; SQLite would open it read-only in silence, every lock free): refused, nothing changed"
  (list (list 1 '() (list (s+ "cannot write " (path "readonly/live.db")
                              ", so cannot tell whether a server holds it: run restore as the server's user")))
        #t)
  (attempt (lambda ()
             (with-server "readonly"
               (lambda (c port s)
                 (put-node port "before")
                 (chmod (cadr s) #o444)
                 (let ((r (refused-run s (caddr s))))
                   (chmod (cadr s) #o644)
                   r))))))

(test-equal "over a live file a killed server left with a -wal: restored; every write the server acknowledged is in the set-aside file's main file, nothing beside it; the new live file opens right"
  (list #t 0 #t '() "ok" 'serve '("from-file"))
  (attempt (lambda ()
             (let* ((s (setup "stale-wal")) (live (cadr s)) (c (serve (car s) live)) (port (listening-port c)))
               (let* ((statuses (map (lambda (k) (put-node port (s+ "w" (number->string k)))) '(1 2 3 4 5 6 7 8)))
                      (k (begin (signal! c "KILL") (await c 30000)))
                      (wal-left (and (there? (s+ live "-wal")) (> (file-size (s+ live "-wal")) 0)))
                      (stamp (next-stamp))
                      (r (restore (caddr s) live))
                      (aside (s+ live ".before-restore-" stamp)))
                 (list wal-left (car r)
                       (and (for-all (lambda (x) (= x 201)) statuses)
                            (= 9 (length (titles aside))))
                       (side-files aside) (integrity live) (check-db live migrations) (titles live)))))))

;;; Kills: after each command of the happy path, then a second run

;; happy-commands : (Listof Symbol)     the command kinds of a restore over a live file
(define happy-commands
  (attempt (lambda ()
             (let* ((s (setup "happy")) (seen (vector '())))
               (restore (caddr s) (cadr s) (lambda (cmd e) (vector-set! seen 0 (cons (car cmd) (vector-ref seen 0)))))
               (reverse (vector-ref seen 0))))))

;; kill-then-run : Natural Boolean -> (List ...)
;; A child restores FILE over the original and is killed after its K-th
;; command; then a run in this process with FILE (or OTHER when OTHER?).
;; Answers the child's status, the second run's status, the live file's
;; titles, whether a set-aside file holds the original, and the part's
;; files and the live file's side files left.
(define (kill-then-run k other?)
  (let* ((s (setup (s+ "kill-" (number->string k) (if other? "-other" "-same"))))
         (d (car s)) (live (cadr s)) (file (caddr s)) (second (if other? (cadddr s) file))
         (child (run-program d "kid" "tests/restore-child.sps" '() (list file live (number->string k))))
         (r (restore second live)))
    (list (car child) (car r) (titles live)
          (and (exists (lambda (a) (guard (e (#t #f)) (equal? (titles a) '("original")))) (asides live)) #t)
          (part-files live) (filter (lambda (x) (not (string=? x "-shm"))) (side-files live)))))

(test-equal "the happy path over a live file is twelve commands, and ends in a sync"
  '(look inspect-backup probe remove copy mark set-wal inspect-part probe rename rename sync-directory)
  happy-commands)

(define kill-runs
  (attempt (lambda ()
             (map (lambda (k) (list k (kill-then-run k #f) (kill-then-run k #t)))
                  (let loop ((k (length happy-commands)) (acc '())) (if (= k 0) acc (loop (- k 1) (cons k acc))))))))

(test-equal "a kill after each command, then a run with the same FILE: each second run ends 0, the live file is FILE's, the original is at a set-aside name, no part and no -wal or -journal left"
  (map (lambda (k) (list k 137 0 '("from-file") #t '() '())) '(1 2 3 4 5 6 7 8 9 10 11 12))
  (attempt (lambda () (map (lambda (x) (cons (car x) (cadr x))) kill-runs))))

(test-equal "a kill after each command, then a run with ANOTHER FILE: each ends 0, the live file is the other's, the original at a set-aside name, nothing left"
  (map (lambda (k) (list k 137 0 '("from-other") #t '() '())) '(1 2 3 4 5 6 7 8 9 10 11 12))
  (attempt (lambda () (map (lambda (x) (cons (car x) (caddr x))) kill-runs))))

;;; The command

(define (with-output thunk)
  (let-values (((out out-text) (open-string-output-port))
               ((err err-text) (open-string-output-port)))
    (let ((v (parameterize ((output-param out) (error-param err)) (thunk))))
      (list v (out-text) (err-text)))))

(test-equal "restore-command!: its lines on standard output, status 0; a refusal on standard error after \"techo: \", status 1"
  (list (list 0 (s+ (restored-line (path "cmd/file.db") (path "cmd/live.db")) "\n" "<aside>") "")
        (list 1 "" (s+ "techo: " (path "cmd/none.db") ": no such file\n")))
  (attempt (lambda ()
             (let* ((s (setup "cmd"))
                    (r1 (with-output (lambda () (restore-command! (caddr s) (cadr s) migrations now-ms random-bytes sync-directory!))))
                    (r1 (if (and (string? (cadr r1)) (starts? (cadr r1) (s+ (restored-line (caddr s) (cadr s)) "\nthe old database is at ")))
                            (list (car r1) (s+ (restored-line (caddr s) (cadr s)) "\n" "<aside>") (caddr r1))
                            r1)))
               (list r1 (with-output (lambda () (restore-command! (s+ (car s) "/none.db") (cadr s) migrations now-ms
                                                                  random-bytes sync-directory!))))))))

(test-equal "techo restore FILE, through techo.sps: 0 and the lines, a relative FILE too; a missing FILE 1; no FILE, two, an option: 2"
  (list 0 #t 0 #t (list 1 "" (s+ "techo: " (path "sps/none.db") ": no such file\n")) '(2 2 2))
  (attempt (lambda ()
             (let* ((s (setup "sps")) (env (list (s+ "TECHO_DB_PATH=" (cadr s))))
                    (r1 (run-program (car s) "ok" "techo.sps" env (list "restore" (caddr s))))
                    (rel (substring (cadddr s) (+ 1 (string-length (current-directory))) (string-length (cadddr s))))
                    (r2 (run-program (car s) "rel" "techo.sps" env (list "restore" rel)))
                    (r3 (run-program (car s) "none" "techo.sps" env (list "restore" (s+ (car s) "/none.db"))))
                    (u (map (lambda (args) (car (run-program (car s) "u" "techo.sps" env args)))
                            '(("restore") ("restore" "a.db" "b.db") ("restore" "--force")))))
               (list (car r1) (starts? (cadr r1) (s+ (restored-line (caddr s) (cadr s)) "\n"))
                     (car r2) (starts? (cadr r2) (s+ (restored-line rel (cadr s)) "\n"))
                     r3 u)))))

;;; The source of (techo restore)

(define source
  (guard (e (#t #f)) (call-with-input-file "src/techo/restore.sls" get-string-all)))

(define (contains? s word)
  (let ((n (string-length s)) (k (string-length word)))
    (let loop ((i 0))
      (cond ((> (+ i k) n) #f)
            ((string=? (substring s i (+ i k)) word) #t)
            (else (loop (+ i 1)))))))

(test-equal "the source: no statement of the node store's written in it; SQLite's backup API unused; Chez's rename-file and file-exists? never called; the table's own loop"
  '(#t #f #f #f #f #f #f #t #t)
  (attempt (lambda ()
             (list (string? source)
                   (contains? source "FROM nodes")
                   (contains? source "restores SET")
                   (contains? source "FROM restores")
                   (contains? source "sqlite3_backup")
                   (contains? source "(rename-file")
                   (contains? source "(file-exists?")
                   (contains? source "restore-step")
                   (contains? source "restore-result")))))

(test-end "restore")

(exit (suite-exit-status runner))

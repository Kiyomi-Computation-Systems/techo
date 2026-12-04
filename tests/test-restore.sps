#!r6rs
;;; The restore suite: (techo restore), the shell of `techo restore FILE`
;;; (slice 9a and its fix round; ADR-0009, amended 2026-11-30), which
;;; performs the commands of (techo restore-steps)'s table on real files
;;; under build/test-restore/<unique>/, with real `techo` processes where
;;; it says so.
;;;
;;;   the stamp     UTC to the millisecond, from the milliseconds alone: the
;;;                 same under TZ=JST-9 (D)
;;;   placing       no live file; over one, its side files moved with it;
;;;                 over one a killed server left a -wal beside; twice; an
;;;                 older backup, then migrate; serve's check takes each
;;;                 restored file; the directory synced, and a failed sync
;;;                 said; a backup a stopped server's look left side files
;;;                 beside
;;;   the link      TECHO_DB_PATH a link, relative, absolute, a chain of
;;;                 two: the restore is beside the target, the link stays
;;;                 (V1)
;;;   the mode      the old file's mode kept, 600 and 640; its owner by an
;;;                 injected chown, as root never runs here (V3)
;;;   refusals      beside a running server, an idle one, one whose file
;;;                 cannot be written, by the run lock, and by the probes
;;;                 with the lock forced unsupported; another program's
;;;                 database; a -wal or -journal with no live file; a
;;;                 -journal the probe leaves (E); FILE the live file, a
;;;                 part, a set-aside file, a side file of the live file
;;;                 (B), by name and by link; FILE missing, newer, not
;;;                 Techo's, damaged, with a -wal; a directory that cannot
;;;                 be written (C): each with nothing changed
;;;   the lock      a restore beside serve, migrate, search rebuild and
;;;                 backup, each stopped while it holds the lock: refused,
;;;                 nothing changed; two `techo restore` processes at many
;;;                 offsets; `techo serve`, and a second `techo restore`,
;;;                 started at every point of a restore (paused after each
;;;                 command): refused; a connection opened just after the
;;;                 hold cannot read; a raise while the hold is on lets go
;;;                 of it and of the lock (V2)
;;;   FILE          never written: a WAL-mode FILE's bytes and directory as
;;;                 they were
;;;   the parts     a dead part, whole or not, removed and FILE copied
;;;                 again; a name that only looks like one, left alone
;;;   kills         a child killed after each command of the happy path,
;;;                 then a second run with the same FILE and with another:
;;;                 the files, and the lines, which name where the original
;;;                 really is (A)
;;;   the command   its lines printed; `techo restore` through techo.sps
;;;   the mark      slice 11: the true commands, `techo serve`, `techo
;;;                 backup` and `techo restore`, between two writes: the
;;;                 held If-Match with the old Techo-Mark is 412 restored,
;;;                 and with none it lands (the limit)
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
        (only (jsonparse easy) string->json)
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
  (cond ((and (file-directory? p) (chez-file-exists? p #f) (not (symbolic-link? p)))
         (chmod p #o755)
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
(define (contains? s word)
  (let ((n (string-length s)) (k (string-length word)))
    (let loop ((i 0))
      (cond ((> (+ i k) n) #f)
            ((string=? (substring s i (+ i k)) word) #t)
            (else (loop (+ i 1)))))))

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

;; dir-of, base-of : String -> String
(define (dir-of p) (let loop ((i (- (string-length p) 1))) (if (char=? (string-ref p i) #\/) (substring p 0 i) (loop (- i 1)))))
(define (base-of p) (substring p (+ 1 (string-length (dir-of p))) (string-length p)))

;; snapshot : String -> (Listof (Pair String (U Bytevector 'link 'shm)))
;; Every name in D with its bytes (a link's name only): what "nothing
;; changed" compares. A -shm is left out: a reader's lock marks are in it.
(define (snapshot d)
  (map (lambda (n)
         (let ((p (s+ d "/" n)))
           (cons n (cond ((ends? n "-shm") 'shm)
                         ((not (chez-file-exists? p #t)) 'link)
                         ((file-directory? p) 'directory)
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

;; ballast! : String Natural -> Void     N rows of 4000 random bytes in a table of their own
(define (ballast! p n)
  (with-db (plain p)
    (lambda (db)
      (execute! db "CREATE TABLE ballast (x BLOB)")
      (execute! db "BEGIN")
      (do ((i 0 (+ i 1))) ((= i n)) (execute! db "INSERT INTO ballast VALUES (randomblob(4000))"))
      (execute! db "COMMIT"))))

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
                    (old (backed (seeded (path "t-src9.db") (first-n migrations 9) "from-old") (path "t-old.db")))
                    (big (let ((p (seeded (path "t-srcbig.db") migrations "from-big")))
                           (ballast! p 12000)
                           (backed p (path "t-big.db"))))
                    (big2 (let ((p (seeded (path "t-srcbig2.db") migrations "from-big-two")))
                            (ballast! p 12000)
                            (backed p (path "t-big2.db")))))
               (for-each (lambda (p) (clean! p)) (list (path "t-srcbig.db") (path "t-srcbig2.db")))
               (list orig f1 f2 old big big2)))))
(define (template k) (if (and (list? templates) (= (length templates) 6)) (list-ref templates k) "/no-template"))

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

;; restore : String String . Hooks -> (List Status (Listof String) (Listof String))
;; restore! with process id 42 and the hooks given.
(define (restore file live . hooks)
  (answers (lambda () (restore! file live migrations now-ms random-bytes sync-counted!
                                (append hooks (list (cons 'pid 42)))))))

;; observe : (Command Event -> Any) -> Hook
(define (observe proc) (cons 'observer proc))

(define (aside-of live stamp) (s+ live ".before-restore-" stamp))

;; asides : String -> (Listof String)     LIVE's set-aside databases, sorted, no side file
(define (asides live)
  (let ((d (dir-of live)) (base (base-of live)))
    (map (lambda (n) (s+ d "/" n))
         (filter (lambda (n) (and (starts? n (s+ base ".before-restore-"))
                                  (not (exists (lambda (suf) (ends? n suf)) '("-shm" "-wal" "-journal")))))
                 (listing d)))))

;; side-files : String -> (Listof String)     the suffixes of what is beside P
(define (side-files p) (filter (lambda (s) (there? (s+ p s))) '("-wal" "-shm" "-journal")))

;; part-files : String -> (Listof String)     the names in LIVE's directory a restore's copy has
(define (part-files live)
  (let ((base (base-of live)))
    (filter (lambda (n) (and (starts? n (s+ base "."))
                             (exists (lambda (suf) (ends? n suf)) '(".part" ".part-journal" ".part-wal" ".part-shm"))))
            (listing (dir-of live)))))

(define (restored-line file live) (s+ "restored " file " to " live))
(define (old-line live stamp) (s+ "the old database is at " live ".before-restore-" stamp))
(define (lock-busy-line d)
  (s+ "another techo command is using a database in " d
      " (a server, a backup, a migrate or another restore: restore cannot tell which): stop the server first"))
(define (in-use-line live) (s+ live ": the database is in use: stop the server first"))
(define (unsupported-note d)
  (s+ "the directory " d " cannot be locked here: restore goes on, and relies on its own checks"
      " that no program holds the database"))
(define unsupported (cons 'lock (lambda (dir mode) 'unsupported)))

;; The scan's answer for a file nothing has open, here: '(clear) where /proc
;; lists the processes (Linux); (unseen REASON) where it cannot (a Mac).
;; Under a guard: a raise would kill the suite, and answers (raised).
(define scan-here
  (guard (e (#t (list 'raised)))
    (scan-processes (list 0 0))))

;; unseen-reason : (U (List String) #f)     the one-element list of why, when the scan cannot see
(define unseen-reason
  (and (pair? scan-here) (eq? (car scan-here) 'unseen) (list (cadr scan-here))))

;; no-proc? : Boolean     /proc cannot be used here: the tests that read it are skipped
(define no-proc? (and unseen-reason #t))

;; unseen-note : String -> (Listof String)
;; The line restore prints, after any other note, when its scan cannot see
;; the processes (restore-steps.sls, `notes`), for LIVE; none where it can.
(define (unseen-note live)
  (if unseen-reason
      (list (s+ "cannot see which programs have " live " open (" (car unseen-reason)
                "): restore goes on; make sure none has"))
      '()))

;; unseen-text : String -> String     those lines as standard output has them
(define (unseen-text live)
  (apply s+ (map (lambda (l) (s+ l "\n")) (unseen-note live))))

;; after-note : String (Listof String) -> (Listof String)
;; LINES without its first lines, when they are exactly LIVE's unseen note;
;; else LINES whole, so that a wrong or missing note still fails the test.
(define (after-note live lines)
  (let ((note (unseen-note live)))
    (if (and (list? lines) (>= (length lines) (length note))
             (equal? note (first-n lines (length note))))
        (list-tail lines (length note))
        lines)))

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
(define (pause ms) (sleep (make-time 'time-duration (* 1000000 (mod ms 1000)) (div ms 1000))))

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
    (for-each (lambda (ext) (remove! (child-file c ext))) '("out" "err" "pid" "status" "status.tmp"))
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
(define run-program
  (case-lambda
    ((d name prog env args) (run-program d name prog env args 60000))
    ((d name prog env args ms)
     (let* ((c (spawn d name prog env args)) (st (await c ms)))
       (unless (integer? st) (signal! c "KILL") (await c 10000))
       (list st (child-out c) (child-err c))))))

(define (listening-port c)
  (poll 30000 20
        (lambda ()
          (exists (lambda (l) (let ((ws (words l)))
                                (and (= (length ws) 3) (string=? (car ws) "listening") (string->number (caddr ws)))))
                  (lines (child-out c))))))

;; serve : String String -> Child     `techo serve` on LIVE
(define (serve d live)
  (spawn d "serve" "techo.sps" (list (s+ "TECHO_DB_PATH=" live) "CHEZ_HTTP_PORT=0") '("serve")))

;; flock-holders : String -> (Listof (List Natural String))
;; The processes that hold flock(2) on directory D, from /proc/locks:
;; each pid and READ or WRITE.
(define (flock-holders d)
  (let ((id (file-identity d)))
    (if (not (and (pair? id) (number? (cadr id))))
        '()
        (let ((ino (number->string (cadr id))))
          (filter (lambda (x) x)
                  (map (lambda (l)
                         (let ((ws (words l)))
                           (and (>= (length ws) 6) (string=? (cadr ws) "FLOCK")
                                (let* ((dev (list-ref ws 5)) (k (let loop ((i (- (string-length dev) 1)))
                                                                    (if (char=? (string-ref dev i) #\:) i (loop (- i 1))))))
                                  (and (string=? (substring dev (+ k 1) (string-length dev)) ino)
                                       (list (string->number (list-ref ws 4)) (list-ref ws 3)))))))
                       (lines (file-text "/proc/locks"))))))))

;; holds? : String Child String -> Boolean     the child holds D's lock, READ or WRITE
(define (holds? d c kind)
  (let ((pid (child-pid c)))
    (and pid (member (list pid kind) (flock-holders d)) #t)))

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

;; nodes-text : Natural -> String     the server's answer to a list of the account's nodes
(define (nodes-text port)
  (call-with-http-session 'timeout-ms 20000
    (lambda (session)
      (http-response-text
       (http-request session 'get (s+ "http://127.0.0.1:" (number->string port) "/v1/nodes")
                     'headers (list (cons "Authorization" (s+ "Bearer " secret))))))))

(test-begin "restore")

;;; The stamp (D)

(define stamp-instants '(0 1795515226123 1795515227000 951868799999 1709164800000 4107542400000 946684799999
                         1798761599500 2147483648000))
(define stamp-texts '("19700101T000000.000Z" "20261124T101346.123Z" "20261124T101347.000Z"
                      "20000229T235959.999Z" "20240229T000000.000Z" "21000301T000000.000Z"
                      "19991231T235959.999Z" "20261231T235959.500Z" "20380119T031408.000Z"))

(test-equal "the stamp: UTC to the millisecond, no slash and no colon, across leap days, years and centuries"
  stamp-texts
  (attempt (lambda () (map restore-stamp stamp-instants))))

(test-equal "the stamp is UTC under any zone: a child with TZ=JST-9 prints the same stamps"
  (list 0 (apply string-append (map (lambda (t) (s+ t "\n")) stamp-texts)))
  (attempt (lambda ()
             (let ((r (run-program (or test-dir "/no-test-dir") "stamp" "tests/stamp-child.sps" '("TZ=JST-9")
                                   (map number->string stamp-instants))))
               (list (car r) (cadr r))))))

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

(test-equal "over a live file: restored, the old one set aside under the run's stamp, its bytes as they were, the -wal (empty) and -shm the hold made beside it; nothing beside the new file; its mark its own; serve's check takes it"
  (list 'lines #t '("-wal" "-shm") 0 '() '("from-file") #t #t 'serve '())
  (attempt (lambda ()
             (let* ((s (setup "over")) (live (cadr s)) (file (caddr s))
                    (before (read-bytes live)) (stamp (next-stamp))
                    (r (restore file live)) (aside (aside-of live stamp)))
               (list (if (equal? r (list 0 (append (unseen-note live) (list (restored-line file live) (old-line live stamp))) '())) 'lines r)
                     (and (there? aside) (bytevector=? before (read-bytes aside)))
                     (side-files aside) (file-size (s+ aside "-wal"))
                     (side-files live)
                     (titles live)
                     (not (= (mark-of live) (mark-of file)))
                     (not (= (mark-of live) (mark-of aside)))
                     (check-db live migrations)
                     (part-files live))))))

(test-equal "the same backup twice: two set-aside files, each under its run's stamp; three marks, the backup's and two new ones, all different; the second names the first's"
  (list 0 0 2 #t #t)
  (attempt (lambda ()
             (let* ((s (setup "twice")) (live (cadr s)) (file (caddr s))
                    (r1 (restore file live)) (m1 (mark-of live))
                    (r2 (restore file live)) (m2 (mark-of live)) (m0 (mark-of file)))
               (list (car r1) (car r2) (length (asides live))
                     (and (not (= m1 m2)) (not (= m1 m0)) (not (= m2 m0)))
                     (equal? (caddr (after-note live (cadr r2))) (s+ "an earlier restore set a database aside at " (car (asides live)))))))))

(test-equal "an older backup (version 9): restored at 9, the last line says to run techo migrate; migrate takes it to this binary's version with a mark of migration 10's; then serve's check takes it"
  (list (list 0 (list 'restored 'aside (s+ "the backup is at version 9 and this binary at " (number->string latest)
                                           ": run `techo migrate`")) '())
        9 'wal 'applied latest 'serve)
  (attempt (lambda ()
             (let* ((s (setup "older")) (live (cadr s)) (file (s+ (car s) "/old.db")))
               (copy! (template 3) file)
               (let* ((r (restore file live))
                      (r (let ((ls (after-note live (cadr r))))
                        (if (and (= (length ls) 3)
                                 (equal? (car ls) (restored-line file live))
                                  (starts? (cadr ls) "the old database is at "))
                             (list (car r) (list 'restored 'aside (caddr ls)) (caddr r))
                             r)))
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
                 (list (car r) (bytevector=? junk (read-bytes (aside-of live stamp))) (titles live)))))))

(test-equal "a -shm alone with no live file is no refusal: restored"
  (list 0 '("from-file"))
  (attempt (lambda ()
             (let* ((s (setup "shm-alone")) (live (cadr s)) (file (caddr s)))
               (remove! live)
               (write-bytes! (s+ live "-shm") (make-bytevector 32768 0))
               (let ((r (restore file live)))
                 (list (car r) (titles live)))))))

(define dead-part "live.db.7.fedcba9876543210.part")

(test-equal "a dead part a killed run left, whole (a WAL copy of another backup), with its -wal: removed, and FILE copied again: the live file is FILE's, no part left"
  (list 0 '("from-file") '())
  (attempt (lambda ()
             (let* ((s (setup "part-whole")) (live (cadr s)) (file (caddr s)) (other (cadddr s))
                    (part (s+ (car s) "/" dead-part)))
               (copy! other part)
               (with-db (open-techo-db part 'migrate) (lambda (db) (query-row db "PRAGMA journal_mode = wal")))
               (write-bytes! (s+ part "-wal") (make-bytevector 0))
               (let ((r (restore file live)))
                 (list (car r) (titles live) (part-files live)))))))

(test-equal "a dead part a killed copy left with its hot journal: removed with it, FILE copied: the live file is FILE's, no part file left"
  (list 0 '("from-file") '())
  (attempt (lambda ()
             (let* ((s (setup "part-partial")) (live (cadr s)) (file (caddr s)) (part (s+ (car s) "/" dead-part)))
               (write-bytes! part (make-bytevector 8192 7))
               (write-bytes! (s+ part "-journal")
                             (let ((j (make-bytevector 512 0)))
                               (for-each (lambda (i b) (bytevector-u8-set! j i b)) '(0 1 2 3 4 5 6 7)
                                         '(#xd9 #xd5 #x05 #xf9 #x20 #xa1 #x63 #xd7))
                               j))
               (let ((r (restore file live)))
                 (list (car r) (titles live) (part-files live)))))))

(test-equal "a name that only looks like a part (live.db.part, live.db.x.part): left alone, its bytes as they were"
  (list 0 '("live.db.part" "live.db.x.part") #t)
  (attempt (lambda ()
             (let* ((s (setup "part-like")) (live (cadr s)) (file (caddr s)) (bv (make-bytevector 100 3)))
               (write-bytes! (s+ (car s) "/live.db.part") bv)
               (write-bytes! (s+ (car s) "/live.db.x.part") bv)
               (let ((r (restore file live)))
                 (list (car r) (part-files live)
                       (and (bytevector=? bv (read-bytes (s+ (car s) "/live.db.part")))
                            (bytevector=? bv (read-bytes (s+ (car s) "/live.db.x.part"))))))))))

(test-equal "the lock forced unsupported: a dead part is left in place and named; the restore goes on and its note says so"
  (list 0 (list (unsupported-note (path "part-unsup")) (s+ "left in place, as another restore may be making them: "
                                                           (path "part-unsup/") dead-part))
        (list dead-part) '("from-file"))
  (attempt (lambda ()
             (let* ((s (setup "part-unsup")) (live (cadr s)) (file (caddr s)))
               (write-bytes! (s+ (car s) "/" dead-part) (make-bytevector 8192 7))
               (let ((r (restore file live unsupported)))
                 (list (car r) (list (car (cadr r)) (cadr (cadr r))) (part-files live) (titles live)))))))

(test-equal "a failed sync: status 1, the done lines and the sync's line; the file is in place"
  (list 1 #t (list (s+ "cannot sync the directory " (path "sync-fail") ": Input/output error: the restore may not survive a power cut"))
        '("from-file"))
  (attempt (lambda ()
             (let* ((s (setup "sync-fail")) (live (cadr s)) (file (caddr s)))
               (let ((r (answers (lambda () (restore! file live migrations now-ms random-bytes
                                                      (lambda (dir) '(failed "Input/output error")) '())))))
                 (list (car r) (and (pair? (cadr r)) (equal? (car (after-note live (cadr r))) (restored-line file live)))
                       (caddr r) (titles live)))))))

(test-equal "after a backup taken with the server stopped (its read-only look leaves an empty -wal and -shm beside the live file): restored"
  (list 0 '("from-file") '())
  (attempt (lambda ()
             (let* ((s (setup "after-backup")) (live (cadr s)) (file (caddr s)))
               (backed live (s+ (car s) "/fresh-backup.db"))
               (let ((r (restore file live)))
                 (list (car r) (titles live) (side-files live)))))))

;;; TECHO_DB_PATH a link (V1)

;; link-run : String (String String -> String) -> (List ...)
;; app/live.db is a link MADE by LINK! (given the target's real path and
;; the link's own name) to data/real.db. Restore FILE to the link: the
;; result, whether the link is still a link to the target, the target's
;; titles, the set-aside files beside the target, what is in app/,
;; serve's check through the link.
(define (link-run name link!)
  (let* ((d (fresh-dir name)) (app (s+ d "/app")) (data (s+ d "/data")))
    (make-dir! app) (make-dir! data)
    (copy! (template 0) (s+ data "/real.db"))
    (copy! (template 1) (s+ d "/file.db"))
    (link! (s+ data "/real.db") (s+ app "/live.db"))
    (let* ((stamp (next-stamp)) (r (restore (s+ d "/file.db") (s+ app "/live.db"))))
      (list r (symbolic-link? (s+ app "/live.db")) (link-target (s+ app "/live.db"))
            (titles (s+ data "/real.db")) (map base-of (asides (s+ data "/real.db")))
            (titles (aside-of (s+ data "/real.db") stamp)) (listing app)
            (check-db (s+ app "/live.db") migrations)))))

(define (link-expect name)
  (let* ((d (path name)) (real (s+ d "/data/real.db")))
    (list (list 0 (append (list (s+ d "/app/live.db is a link to " real)) (unseen-note real)
                        (list (restored-line (s+ d "/file.db") real) 'old-line))
                '())
          #t real '("from-file") (list 'aside) '("original") '("live.db") 'serve)))

;; shape : (List ...) -> (List ...)     the link run's result with its stamp-dependent parts named
(define (shape r)
  (if (and (pair? r) (pair? (car r)) (= (length (cadr (car r))) (+ 3 (length (unseen-note "")))) (= (length (list-ref r 4)) 1))
      (list (list (car (car r)) (let ((ls (cadr (car r))) (k (+ 2 (length (unseen-note "")))))
                                  (append (first-n ls k)
                                          (list (if (starts? (list-ref ls k) "the old database is at ") 'old-line
                                                    (list-ref ls k)))))
                  (caddr (car r)))
            (list-ref r 1) (list-ref r 2) (list-ref r 3) (list 'aside) (list-ref r 5) (list-ref r 6) (list-ref r 7))
      r))

(test-equal "a relative link at TECHO_DB_PATH: the restore is beside the target, which holds FILE now; the link stays a link to it; the old database aside beside the target; serve's check takes the link"
  (link-expect "link-rel")
  (attempt (lambda () (shape (link-run "link-rel" (lambda (target name) (symlink! "../data/real.db" name)))))))

(test-equal "an absolute link: the same"
  (link-expect "link-abs")
  (attempt (lambda () (shape (link-run "link-abs" (lambda (target name) (symlink! target name)))))))

(test-equal "a chain of two links: the same, beside the last target"
  (link-expect "link-chain")
  (attempt (lambda ()
             (shape (link-run "link-chain"
                              (lambda (target name)
                                (symlink! target (s+ (dir-of (dir-of name)) "/mid.db"))
                                (symlink! "../mid.db" name)))))))

;;; The old file's mode and owner (V3)

(define (perm p) (let ((st (file-status p))) (and (pair? st) (number? (car st)) (car st))))

(test-equal "the old file's mode is the restored file's: 600, and 640"
  (list (list 0 #o600) (list 0 #o640))
  (attempt (lambda ()
             (map (lambda (m)
                    (let* ((s (setup (s+ "mode-" (number->string m 8)))) (live (cadr s)))
                      (chmod live m)
                      (let ((r (restore (caddr s) live)))
                        (list (car r) (perm live)))))
                  (list #o600 #o640)))))

(define (shell-umask)
  (let ((out (path "umask.out")))
    (system (s+ "umask > " (quote-word out)))
    (string->number (first-line (file-text out)) 8)))

(test-equal "with no old file, SQLite's mode stands: 644 less the umask"
  (list 0 #t)
  (attempt (lambda ()
             (let* ((s (setup "mode-none")) (live (cadr s)))
               (remove! live)
               (let ((r (restore (caddr s) live)))
                 (list (car r) (= (perm live) (bitwise-and #o644 (bitwise-not (shell-umask))))))))))

;; The chown cannot run for real here (no root in the container): an
;; injected change-owner and effective user stand in, and say what was
;; asked and when.
(test-equal "as root (injected): the copy is given the old file's owner and group before it is placed, never after; the mode too"
  (list 0 (list (list 'chown 'part 1000 1000) 'own 'hold) #o600)
  (attempt (lambda ()
             (let* ((s (setup "owner-root")) (live (cadr s)) (seen (vector '())))
               (chmod live #o600)
               (let* ((st (file-status live))
                      (r (restore (caddr s) live
                                  (cons 'effective-user (lambda () 0))
                                  (cons 'change-owner (lambda (p uid gid)
                                                        (vector-set! seen 0 (cons (list 'chown (if (ends? p ".part") 'part p)
                                                                                        uid gid)
                                                                                  (vector-ref seen 0)))
                                                        'done))
                                  (observe (lambda (cmd e) (vector-set! seen 0 (cons (car cmd) (vector-ref seen 0))))))))
                 (let* ((order (reverse (vector-ref seen 0)))
                        (from (let loop ((o order)) (if (and (pair? o) (pair? (car o))) o (if (null? o) '() (loop (cdr o)))))))
                   (list (car r)
                         (if (>= (length from) 3)
                             (list (list (car (car from)) (cadr (car from)) (if (= (caddr (car from)) (cadr st)) 1000 'other-uid)
                                         (if (= (cadddr (car from)) (caddr st)) 1000 'other-gid))
                                   (cadr from) (caddr from))
                             order)
                         (perm live))))))))

(test-equal "the owner cannot be given (an injected chown fails): restored, one line says so, the mode still the old file's"
  (list 0 #t #o640)
  (attempt (lambda ()
             (let* ((s (setup "owner-fail")) (live (cadr s)))
               (chmod live #o640)
               (let* ((st (file-status live))
                      (r (restore (caddr s) live (cons 'effective-user (lambda () 0))
                                  (cons 'change-owner (lambda (p u g) '(failed "Operation not permitted"))))))
                 (list (car r)
                       (and (member (s+ "cannot give " live " the old file's owner and group (uid "
                                        (number->string (cadr st)) ", gid " (number->string (caddr st))
                                        "): Operation not permitted")
                                    (cadr r))
                            #t)
                       (perm live)))))))

(test-equal "not root, the copy's owner already the old file's: no chown is asked for"
  (list 0 '())
  (attempt (lambda ()
             (let* ((s (setup "owner-same")) (calls (vector '())))
               (let ((r (restore (caddr s) (cadr s)
                                 (cons 'change-owner (lambda (p u g) (vector-set! calls 0 (cons p (vector-ref calls 0))) 'done)))))
                 (list (car r) (vector-ref calls 0)))))))

;;; Refusals: nothing changed

;; refused-run : (List Dir Live File Other) String . Hooks -> (List Result Boolean)
;; restore FILE to LIVE, and whether every name and byte in the directory
;; is as it was.
(define (refused-run s file . hooks)
  (let* ((d (car s)) (live (cadr s)) (before (snapshot d)) (r (apply restore file live hooks)))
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

(test-equal "FILE a dead part, and its journal: refused, nothing changed"
  (list (list (list 1 '() (list (s+ (path "r-part/") dead-part " is restore's own unfinished copy: give restore a backup"))) #t)
        (list (list 1 '() (list (s+ (path "r-part/") dead-part "-journal is restore's own unfinished copy: give restore a backup"))) #t))
  (attempt (lambda ()
             (let ((s (setup "r-part")))
               (copy! (caddr s) (s+ (car s) "/" dead-part))
               (write-bytes! (s+ (car s) "/" dead-part "-journal") (make-bytevector 512 0))
               (list (refused-run s (s+ (car s) "/" dead-part))
                     (refused-run s (s+ (car s) "/" dead-part "-journal")))))))

(test-equal "FILE a set-aside file, by its name, a hard link and a symbolic link: refused, nothing changed"
  (let ((line (lambda (f) (list 1 '() (list (s+ f " was set aside by an earlier restore: copy it to another name, then restore the copy")
                                            (s+ "an earlier restore set a database aside at " (path "r-aside/live.db.before-restore-x")))))))
    (list (list (line (path "r-aside/live.db.before-restore-x")) #t)
          (list (line (path "r-aside/hard.db")) #t) (list (line (path "r-aside/soft.db")) #t)))
  (attempt (lambda ()
             (let* ((s (setup "r-aside")) (aside (s+ (cadr s) ".before-restore-x")))
               (copy! (caddr s) aside)
               (hardlink! aside (s+ (car s) "/hard.db"))
               (symlink! "live.db.before-restore-x" (s+ (car s) "/soft.db"))
               (list (refused-run s aside) (refused-run s (s+ (car s) "/hard.db"))
                     (refused-run s (s+ (car s) "/soft.db")))))))

;; B: the probe would roll back or delete a side file it is given as FILE.
(test-equal "FILE the live file's -journal (by name) and -wal (by a link to it): refused at the look, before SQLite opens the live file; FILE's bytes as they were, nothing changed"
  (list (list (list 1 '() (list (s+ (path "r-side/live.db-journal") " is a side file of the database at TECHO_DB_PATH: give restore a backup")))
              #t #t)
        (list (list 1 '() (list (s+ (path "r-side/wal-link.db") " is a side file of the database at TECHO_DB_PATH: give restore a backup")))
              #t #t))
  (attempt (lambda ()
             (let* ((s (setup "r-side")) (live (cadr s)) (j (s+ live "-journal")) (w (s+ live "-wal")))
               (copy! (caddr s) j)
               (let* ((jb (read-bytes j)) (r1 (refused-run s j)) (one (list (car r1) (cadr r1) (bytevector=? jb (read-bytes j)))))
                 (remove! j)
                 (copy! (caddr s) w)
                 (symlink! "live.db-wal" (s+ (car s) "/wal-link.db"))
                 (let* ((wb (read-bytes w)) (r2 (refused-run s (s+ (car s) "/wal-link.db"))))
                   (list one (list (car r2) (cadr r2) (bytevector=? wb (read-bytes w))))))))))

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

;; E: a journal whose first byte is 0 is no hot journal: SQLite leaves it,
;; and the probe finds it after (both versions, measured).
(test-equal "a -journal beside the live file that the probe leaves (its header zeroed): refused by the probe's look at the side names, nothing changed"
  (list (list 1 '() (list (s+ (path "r-journal/live.db") "-journal is left beside " (path "r-journal/live.db")
                              ": move it away, then run restore again")))
        #t)
  (attempt (lambda ()
             (let ((s (setup "r-journal")))
               (write-bytes! (s+ (cadr s) "-journal") (make-bytevector 512 0))
               (refused-run s (caddr s))))))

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

;; C: the reviewer's case, a live file that may be written in a directory
;; that may not, was told to run as the server's user.
(test-equal "the live file writable, its directory not (mode 555): refused with the directory's line; nothing changed"
  (list (list 1 '() (list (s+ "cannot write the directory " (path "r-dir555") ", where restore makes its copy and sets"
                              " the old database aside: run restore as a user who may write it")))
        #t)
  (attempt (lambda ()
             (let* ((s (setup "r-dir555")) (file (s+ (path "r-dir555-file.db"))))
               (copy! (caddr s) file)
               (dynamic-wind
                 (lambda () (chmod (car s) #o555))
                 (lambda () (refused-run s file))
                 (lambda () (chmod (car s) #o755)))))))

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

(test-equal "beside an idle server: refused by the run lock, which the server holds shared; every name and byte as it was (the -shm aside); the server still serves after"
  (list (list 1 '() (list (lock-busy-line (path "idle")))) #t 201)
  (attempt (lambda ()
             (with-server "idle"
               (lambda (c port s)
                 (put-node port "before")
                 (let ((r (refused-run s (caddr s))))
                   (list (car r) (cadr r) (put-node port "after"))))))))

(test-equal "beside an idle server, the lock forced unsupported: the probe still refuses, the note first; nothing changed"
  (list (list 1 (list (unsupported-note (path "idle-unsup"))) (list (in-use-line (path "idle-unsup/live.db")))) #t)
  (attempt (lambda ()
             (with-server "idle-unsup"
               (lambda (c port s)
                 (put-node port "before")
                 (refused-run s (caddr s) unsupported))))))

(test-equal "beside a server a client is writing to (`techo restore` as a process): refused by the lock, status 1; every write answered 201, and every one is in the live file after the server stops"
  (list 1 (s+ "techo: " (lock-busy-line (path "busy")) "\n") #t #t)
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
                     (= (+ 1 (length (caddr r)))
                        (peek (cadddr r) (lambda (db) (value db "SELECT count(*) FROM nodes")))))))))

(test-equal "beside a running server, the live file not writable to the one who restores (mode 444): refused by the lock; with the lock forced unsupported, by the probe's write check (SQLite would open it read-only in silence, every lock free); nothing changed either way"
  (list (list (list 1 '() (list (lock-busy-line (path "readonly")))) #t)
        (list (list 1 (list (unsupported-note (path "readonly")))
                    (list (s+ "cannot write " (path "readonly/live.db")
                              ", so cannot tell whether a server holds it: run restore as the server's user")))
              #t))
  (attempt (lambda ()
             (with-server "readonly"
               (lambda (c port s)
                 (put-node port "before")
                 (chmod (cadr s) #o444)
                 (let* ((r1 (refused-run s (caddr s))) (r2 (refused-run s (caddr s) unsupported)))
                   (chmod (cadr s) #o644)
                   (list r1 r2)))))))

(test-equal "over a live file a killed server left with a -wal: restored; every write the server acknowledged is in the set-aside file's main file; the new live file opens right"
  (list #t 0 #t "ok" 'serve '("from-file"))
  (attempt (lambda ()
             (let* ((s (setup "stale-wal")) (live (cadr s)) (c (serve (car s) live)) (port (listening-port c)))
               (let* ((statuses (map (lambda (k) (put-node port (s+ "w" (number->string k)))) '(1 2 3 4 5 6 7 8)))
                      (k (begin (signal! c "KILL") (await c 30000)))
                      (wal-left (and (there? (s+ live "-wal")) (> (file-size (s+ live "-wal")) 0)))
                      (stamp (next-stamp))
                      (r (restore (caddr s) live))
                      (aside (aside-of live stamp)))
                 (list wal-left (car r)
                       (and (for-all (lambda (x) (= x 201)) statuses)
                            (= 9 (peek aside (lambda (db) (value db "SELECT count(*) FROM nodes")))))
                       (integrity live) (check-db live migrations) (titles live)))))))

;;; The run lock (V2)

;; frozen-holding : String String (Listof String) (Listof String) (-> A) -> (U (List 'ran A Natural) (List 'missed ...))
;; `techo ARGS` in D, with ENV, stopped (SIGSTOP) the moment /proc/locks
;; shows it holding D's lock shared; THUNK runs while it is stopped; then
;; it goes on (SIGCONT) to its end. Tried up to 20 times, setting up again
;; with SETUP! each time, as a short command can end between the look at
;; /proc/locks and the stop. Answers THUNK's value and the command's status.
(define (frozen-holding d name env args setup! thunk)
  (let try ((n 0))
    (setup!)
    (let* ((c (spawn d name "techo.sps" env args))
           (pid (poll 10000 1 (lambda () (child-pid c))))
           (got (poll 20000 0 (lambda () (or (holds? d c "READ") (child-status c))))))
      (if (and pid (eq? got #t)
               (begin (system (s+ "kill -STOP " (number->string pid))) (holds? d c "READ")))
          (let ((v (thunk)))
            (system (s+ "kill -CONT " (number->string pid)))
            (list 'ran v (await c 60000)))
          (begin
            (system (s+ "kill -CONT " (number->string pid) " 2>/dev/null"))
            (await c 60000)
            (if (< n 20) (try (+ n 1)) (list 'missed got (child-status c) (child-err c))))))))

;; /proc/locks is Linux's; elsewhere (a Mac, for development: ADR-0001) the test is
;; skipped by name and a line says so, so the skip is never silent.
(unless (there? "/proc/locks")
  (display "restore: no /proc/locks here, so the test 'a restore while migrate, search rebuild and backup each hold the lock' is skipped\n")
  (test-skip 1))
(test-equal "a restore while migrate, search rebuild and backup each hold the lock (each stopped there): refused by the lock, every name and byte as it was; each command then ends 0"
  (let ((r (lambda (name) (list 'ran (list (list 1 '() (list (lock-busy-line (path name)))) #t) 0))))
    (list (r "beside-migrate") (r "beside-rebuild") (r "beside-backup")))
  (attempt (lambda ()
             (map (lambda (x)
                    (let* ((name (car x)) (s (setup name)) (live (cadr s)) (env (list (s+ "TECHO_DB_PATH=" live))))
                      (frozen-holding (car s) "cmd" env (cadr x)
                                      (lambda () ((caddr x) s))
                                      (lambda () (refused-run s (caddr s))))))
                  (list (list "beside-migrate" '("migrate")
                              (lambda (s) (clean! (cadr s)) (copy! (template 3) (cadr s))))
                        (list "beside-rebuild" '("search" "rebuild") (lambda (s) #f))
                        (list "beside-backup" (list "backup" (path "beside-backup/b.db"))
                              (lambda (s) (clean! (path "beside-backup/b.db")))))))))

;; A connection opened just after the hold (the reviewer's window.sps):
;; before the fix it wrote frames that ended beside the restored file.
(test-equal "a connection opened just after the hold cannot read or write the live file: busy (at its open, or its first read); the restore ends 0, the restored file sound, nothing beside it"
  (list 'busy 0 "ok" '() '("from-file"))
  (attempt (lambda ()
             (let* ((s (setup "window")) (live (cadr s)) (tried (vector #f)))
               (let ((r (restore (caddr s) live
                                 (observe (lambda (cmd e)
                                            (when (and (eq? (car cmd) 'hold) (eq? (car e) 'held))
                                              (vector-set! tried 0
                                                (guard (x ((sqlite-busy? x) 'busy) (#t (describe x)))
                                                  (let ((db (open-techo-db live 'read-write 0)))
                                                    (dynamic-wind
                                                      (lambda () #f)
                                                      (lambda ()
                                                        (query-row db "PRAGMA journal_mode = WAL")
                                                        (execute! db "UPDATE accounts SET username = 'server'")
                                                        'opened-and-wrote)
                                                      (lambda () (close-database! db))))))))))))
                 (list (vector-ref tried 0) (car r) (integrity live) (side-files live) (titles live)))))))

(test-equal "writes another program left in the -wal after the first probe (it was killed): the hold folds them into the old file before it moves, so the set-aside file's main file holds them, its -wal empty"
  (list 137 0 5 0)
  (attempt (lambda ()
             (let* ((s (setup "frames")) (live (cadr s)) (kid (vector #f)) (stamp (next-stamp)))
               (let ((r (restore (caddr s) live
                                 (observe (lambda (cmd e)
                                            (when (eq? (car cmd) 'own)
                                              (vector-set! kid 0
                                                (car (run-program (car s) "frames" "tests/frames-child.sps" '()
                                                                  (list live "5"))))))))))
                 (let ((aside (aside-of live stamp)))
                   (list (vector-ref kid 0) (car r)
                         (peek aside (lambda (db) (value db "SELECT count(*) FROM frames_probe")))
                         (file-size (s+ aside "-wal")))))))))

(test-equal "a raise while the hold is on (the observer raises just after it): the restore raises, and lets go of the hold and the lock on its way out: the live file opens and the directory locks after"
  (list 'raised "ok" #t)
  (attempt (lambda ()
             (let* ((s (setup "raise-held")) (live (cadr s)))
               (let ((r (guard (x (#t 'raised))
                          (restore (caddr s) live
                                   (observe (lambda (cmd e) (when (eq? (car cmd) 'hold) (raise 'boom))))))))
                 (list r
                       (with-db (open-techo-db live 'read-write 0) (lambda (db) (value db "PRAGMA quick_check")))
                       (let ((l (lock-directory! (car s) 'exclusive)))
                         (and (directory-lock? l) (begin (unlock-directory! l) #t)))))))))

;;; Programs that opened the live file without a lock (F1, F2; the scan,
;;; the owner's ruling of 2026-11-30)

;; lazy : String String (Listof String) -> (List Child (U Natural #f))
;; tests/lazy-child.sps on DB, its statements SQLS, its files in D; and
;; its process id, once DB is open.
(define (lazy d db sqls)
  (let ((c (spawn d "lazy" "tests/lazy-child.sps" '() (cons db (cons d sqls)))))
    (list c (poll 60000 20 (lambda () (let ((p (s+ d "/lazy.opened")))
                                         (and (there? p) (string->number (file-text p)))))))))
;; lazy-try : String Natural -> String     the child told to run its I-th statement; its answer
(define (lazy-try d i)
  (let ((p (s+ d "/lazy.result-" (number->string i))))
    (write-bytes! (s+ d "/lazy.go-" (number->string i)) (make-bytevector 0))
    (or (poll 20000 10 (lambda () (and (there? p) (file-text p)))) 'no-answer)))

;; exclusive-lock : String -> (U 'locked 'busy String)
;; A connection in this process takes P's exclusive lock at once, and lets go.
(define (exclusive-lock p)
  (guard (x ((sqlite-busy? x) 'busy) (#t (describe x)))
    (with-db (plain p)
      (lambda (db)
        (query-row db "PRAGMA locking_mode = EXCLUSIVE")
        (execute! db "BEGIN EXCLUSIVE")
        (query-row db "SELECT count(*) FROM sqlite_schema")
        (execute! db "ROLLBACK")
        'locked))))

;; live-state : String -> (List ...)     the live file's identity and bytes, the set-aside and part names
(define (live-state live) (list (file-identity live) (read-bytes live) (asides live) (part-files live)))

(define (open-line live pid)
  (s+ live " is open in another program (pid " (number->string pid) "): stop it, then run restore again"))

;; The scan lists /proc, which only Linux has; where it answers unseen the test is
;; skipped by name and a line says so.
(when no-proc?
  (display "restore: the scan cannot see the processes here (no /proc), so the test 'a program that opened the live file without a lock ... is found by the scan' is skipped\n")
  (test-skip 1))
(test-equal "a program that opened the live file without a lock before the restore (as an idle sqlite3 shell) is found by the scan: refused, its pid named; the live file and the names beside it as they were, the copy removed; its later write lands in the live file"
  (list 1 '() #t #t "ok" 0 '("from-lazy"))
  (attempt (lambda ()
             (let* ((s (setup "lazy-found")) (d (car s)) (live (cadr s))
                    (child (lazy d live (list "UPDATE nodes SET title = 'from-lazy'")))
                    (before (live-state live))
                    (r (restore (caddr s) live))
                    (after (live-state live))
                    (wrote (lazy-try d 1)))
               (list (car r) (cadr r) (equal? (caddr r) (list (open-line live (cadr child))))
                     (equal? before after) wrote (await (car child) 20000) (titles live))))))

(test-equal "the same program with ANOTHER file open is not named: the restore ends 0"
  (list 0 #f '("from-file"))
  (attempt (lambda ()
             (let* ((s (setup "lazy-other")) (d (car s)) (live (cadr s))
                    (child (lazy d (cadddr s) (list "SELECT 1")))
                    (r (restore (caddr s) live)))
               (lazy-try d 1)
               (await (car child) 20000)
               (list (car r) (exists (lambda (l) (contains? l "is open in another program")) (append (cadr r) (caddr r)))
                     (titles live))))))

(test-equal "a program that opened the live file without a lock, told to write just after the hold, the scan, the move of the side files and the move aside: busy each time (F2: the hold is on throughout, and the scan opened nothing); the real scan found it, and was let past by injection"
  (list '("busy" "busy" "busy" "busy") #t 0 "ok" '("from-file"))
  (attempt (lambda ()
             (let* ((s (setup "lazy-busy")) (d (car s)) (live (cadr s))
                    (child (lazy d live (list "UPDATE nodes SET title = 'lazy'" "UPDATE nodes SET title = 'lazy'"
                                              "UPDATE nodes SET title = 'lazy'" "UPDATE nodes SET title = 'lazy'")))
                    (tries (vector '())) (saw (vector #f)) (k (vector 0))
                    (r (restore (caddr s) live
                                (cons 'scan (lambda (id) (vector-set! saw 0 (scan-processes id)) '(clear)))
                                (observe (lambda (cmd e)
                                           (when (or (and (eq? (car cmd) 'hold) (eq? (car e) 'held))
                                                     (eq? (car cmd) 'scan)
                                                     (eq? (car cmd) 'move-sides)
                                                     (and (eq? (car cmd) 'rename) (string=? (cadr cmd) live)))
                                             (vector-set! k 0 (+ 1 (vector-ref k 0)))
                                             (vector-set! tries 0 (cons (lazy-try d (vector-ref k 0))
                                                                        (vector-ref tries 0)))))))))
               (await (car child) 20000)
               (list (reverse (vector-ref tries 0)) (equal? (vector-ref saw 0) (if unseen-reason (list 'unseen (car unseen-reason)) (list 'open (cadr child))))
                     (car r) (integrity live) (titles live))))))

(test-equal "the release lets go (F2): just after it answers, a connection in this process takes the exclusive lock on the set-aside file at once"
  (list 'locked 0)
  (attempt (lambda ()
             (let* ((s (setup "released")) (live (cadr s)) (stamp (next-stamp)) (got (vector #f))
                    (r (restore (caddr s) live
                                (observe (lambda (cmd e)
                                           (when (eq? (car cmd) 'release)
                                             (vector-set! got 0 (exclusive-lock (aside-of live stamp)))))))))
               (list (vector-ref got 0) (car r))))))

(test-equal "the hold finds nothing at the live name once it holds it (F6, injected), over a database and over a file that is no database: gone, the connection closed at once (the live file locks in this process just after the hold), the copy removed, nothing moved"
  (list (list '(gone) 'locked 1 #t '() #t) (list '(gone) 1 #t '() #t))
  (attempt (lambda ()
             (let* ((s (setup "hold-gone")) (live (cadr s)) (before (live-state live)) (seen (vector #f #f))
                    (r (restore (caddr s) live (cons 'hold-identity (lambda (p) #f))
                                (observe (lambda (cmd e)
                                           (when (eq? (car cmd) 'hold)
                                             (vector-set! seen 0 e)
                                             (vector-set! seen 1 (exclusive-lock live)))))))
                    (gone (list (s+ live " went away while restore ran: run restore again")))
                    (s2 (setup "hold-gone-junk")) (live2 (cadr s2)) (seen2 (vector #f)))
               (write-bytes! live2 (string->utf8 "these are notes, not a database\n"))
               (let* ((before2 (live-state live2))
                      (r2 (restore (caddr s2) live2 (cons 'hold-identity (lambda (p) #f))
                                   (observe (lambda (cmd e) (when (eq? (car cmd) 'hold) (vector-set! seen2 0 e)))))))
                 (list (list (vector-ref seen 0) (vector-ref seen 1) (car r)
                             (equal? (caddr r) gone) (part-files live) (equal? before (live-state live)))
                       (list (vector-ref seen2 0) (car r2)
                             (equal? (caddr r2) (list (s+ live2 " went away while restore ran: run restore again")))
                             (part-files live2) (equal? before2 (live-state live2)))))))))

;; The big restore: a backup of about 50 MB, whose run takes a second or more.
(define (big-setup name)
  (let ((s (setup name)))
    (hardlink! (template 4) (s+ (car s) "/big.db"))
    (hardlink! (template 5) (s+ (car s) "/big2.db"))
    s))

(define offsets '(0 10 30 60 100 200 400 700))

;; lines-true? : String (List Status String String) -> Boolean
;; A run's standard output, as true as the disk now: "restored F to L"
;; with L holding F's node or set aside by a later run; every "the old
;; database is at X" and "an earlier restore set a database aside at X"
;; names a database that is there.
(define (named-there? out)
  (for-all (lambda (l)
             (let ((x (cond ((starts? l "the old database is at ") (substring l 23 (string-length l)))
                            ((starts? l "an earlier restore set a database aside at ")
                             (substring l 43 (string-length l)))
                            (else #f))))
               (or (not x) (and (there? x) (equal? (integrity x) "ok")))))
           (lines out)))

;; two-restores : Natural -> (List ...)
;; Two `techo restore` processes on one database, the second OFFSET ms
;; after the first, with different FILEs. Either they overlap, and one
;; ends 0 and the other is refused by the lock with its line, or the
;; first has ended before the second locks, and both end 0 in turn. Then:
;; the live file is the FILE of the run that ended 0 last, sound; every
;; database the runs name is there; the original is in a set-aside file;
;; no part is left.
(define (two-restores offset)
  (let* ((s (big-setup (s+ "two-" (number->string offset)))) (d (car s)) (live (cadr s))
         (env (list (s+ "TECHO_DB_PATH=" live)))
         (a (spawn d "a" "techo.sps" env (list "restore" (s+ d "/big.db"))))
         (b (begin (pause offset) (spawn d "b" "techo.sps" env (list "restore" (s+ d "/big2.db")))))
         (sa (await a 120000)) (sb (await b 120000))
         (title (cond ((equal? (titles live) '("from-big")) 'a) ((equal? (titles live) '("from-big-two")) 'b) (else (titles live))))
         (refused (lambda (c) (equal? (child-err c) (s+ "techo: " (lock-busy-line d) "\n"))))
         (outcome (cond ((and (eqv? sa 0) (eqv? sb 1) (refused b) (eq? title 'a)) 'one-refused)
                        ((and (eqv? sb 0) (eqv? sa 1) (refused a) (eq? title 'b)) 'one-refused)
                        ((and (eqv? sa 0) (eqv? sb 0) (memq title '(a b))) 'in-turn)
                        (else (list sa sb title (child-err a) (child-err b))))))
    (let ((r (list outcome (integrity live)
                   (and (named-there? (child-out a)) (named-there? (child-out b)))
                   (exists (lambda (x) (equal? (titles x) '("original"))) (asides live))
                   (part-files live))))
      (rm-tree! d)
      r)))

(define two-runs (attempt (lambda () (map (lambda (o) (list o (two-restores o))) offsets))))

(test-equal "two `techo restore` processes on one database, the second at many offsets, different FILEs: one refused by the lock, or both in turn; the live file the last winner's FILE, sound; every database named is there; the original set aside; no part left"
  (map (lambda (o) (list o #t)) offsets)
  (if (eq? (car two-runs) 'raised)
      two-runs
      (map (lambda (x) (let ((r (cadr x)))
                         (list (car x) (or (and (memq (car r) '(one-refused in-turn)) (equal? (cdr r) '("ok" #t #t ())))
                                           r))))
           two-runs)))

(test-equal "the offsets met both ends: at some, one run was refused by the lock"
  #t
  (if (eq? (car two-runs) 'raised) two-runs (exists (lambda (x) (eq? (car (cadr x)) 'one-refused)) two-runs)))

;; at-every-point : String (Natural Dir Live -> A) -> (List Result (Listof (Pair Symbol A)))
;; A restore of the big backup in this process, which, after each of its
;; commands, calls PROBE with the command's place, the directory and the
;; live file, while the run stands there holding what it holds.
(define (at-every-point name probe)
  (let* ((s (big-setup name)) (d (car s)) (live (cadr s)) (seen (vector '())))
    (let ((r (restore (s+ d "/big.db") live
                      (observe (lambda (cmd e)
                                 (vector-set! seen 0 (cons (cons (car cmd) (probe d live)) (vector-ref seen 0))))))))
      (list r (reverse (vector-ref seen 0)) s))))

;; started-now : String String (Listof String) -> (List Status String)
;; techo ARGS in D, to its end: its status and standard error.
(define (started-now d name env args)
  (let ((r (run-program d name "techo.sps" env args 20000)))
    (list (car r) (caddr r))))

;; once-wrong : (-> A) (A -> Boolean) -> (-> (U A 'skipped))
;; THUNK each time until RIGHT? first says no; after that, skipped: a
;; broken build does not wait out every point.
(define (once-wrong thunk right?)
  (let ((broken (vector #f)))
    (lambda ()
      (if (vector-ref broken 0)
          'skipped
          (let ((r (thunk)))
            (unless (right? r) (vector-set! broken 0 #t))
            r)))))

(define serve-points
  (attempt
   (lambda ()
     (let ((live-cell (vector #f)) (dir-cell (vector #f)))
       (let ((try (once-wrong (lambda () (started-now (vector-ref dir-cell 0) "serve"
                                                      (list (s+ "TECHO_DB_PATH=" (vector-ref live-cell 0)) "CHEZ_HTTP_PORT=0")
                                                      '("serve")))
                              (lambda (r) (eqv? (car r) 1)))))
         (at-every-point "srv-points"
           (lambda (d live) (vector-set! dir-cell 0 d) (vector-set! live-cell 0 live) (try))))))))

(test-equal "techo serve started at every point of a restore (paused after each command): refused by the lock each time, 1 and its line; the restore ends 0, the live file sound"
  (list 0 (list (list 1 "techo: a techo restore is running on this database: wait for it to finish\n")) 17 "ok")
  (if (eq? (car serve-points) 'raised)
      serve-points
      (let ((r (car serve-points)) (pts (cadr serve-points)))
        (list (car r) (let loop ((xs (map cdr pts)) (acc '())) (if (null? xs) (reverse acc) (loop (cdr xs) (if (member (car xs) acc) acc (cons (car xs) acc)))))
              (length pts) (integrity (cadr (caddr serve-points)))))))

(test-equal "techo serve started once that restore has ended: it serves the restored file, never the old one"
  'restored-file
  (if (eq? (car serve-points) 'raised)
      serve-points
      (let* ((s (caddr serve-points)) (c (serve (car s) (cadr s))) (port (listening-port c)))
        (let ((text (and port (nodes-text port))))
          (signal! c "TERM") (await c 30000)
          (cond ((not text) (list 'no-port (child-err c)))
                ((and (contains? text "from-big") (not (contains? text "original"))) 'restored-file)
                (else (list 'stale text)))))))

(test-equal "a second techo restore started at every point of a first (paused after each command): refused by the lock each time, every name and byte as it was; the first ends 0"
  (list 0 (list (list (list 1 (s+ "techo: " (lock-busy-line (path "two-points")) "\n")) #t)) 17)
  (attempt (lambda ()
             (let ((x (at-every-point "two-points"
                        (lambda (d live)
                          (let* ((before (snapshot d))
                                 (r (started-now d "second" (list (s+ "TECHO_DB_PATH=" live))
                                                 (list "restore" (s+ d "/big2.db")))))
                            (list r (equal? before (snapshot d))))))))
               (let ((pts (map cdr (cadr x))))
                 (list (car (car x))
                       (let loop ((xs pts) (acc '())) (if (null? xs) (reverse acc) (loop (cdr xs) (if (member (car xs) acc) acc (cons (car xs) acc)))))
                       (length pts)))))))

;;; Kills: after each command of the happy path, then a second run

;; happy-commands : (Listof Symbol)     the command kinds of a restore over a live file
(define happy-commands
  (attempt (lambda ()
             (let* ((s (setup "happy")) (seen (vector '())))
               (restore (caddr s) (cadr s) (observe (lambda (cmd e) (vector-set! seen 0 (cons (car cmd) (vector-ref seen 0))))))
               (reverse (vector-ref seen 0))))))

;; kill-then-run : Natural Boolean -> (List ...)
;; A child restores FILE over the original and is killed after its K-th
;; command; then a run in this process with FILE (or OTHER when OTHER?).
;; Answers the child's status, the second run's status, the live file's
;; titles, and what its lines say: every database they name is there, the
;; one they call the old database holds what the live file held before
;; the second run, and the original is named by one of them; then the
;; part's files and the live file's side files left.
(define (kill-then-run k other?)
  (let* ((s (setup (s+ "kill-" (number->string k) (if other? "-other" "-same"))))
         (d (car s)) (live (cadr s)) (file (caddr s)) (second (if other? (cadddr s) file))
         (child (run-program d "kid" "tests/restore-child.sps" '() (list file live (number->string k))))
         (before (and (there? live) (guard (e (#t 'unreadable)) (titles live))))
         (r (restore second live))
         (named (lambda (pre) (filter (lambda (x) x)
                                      (map (lambda (l) (and (starts? l pre) (substring l (string-length pre) (string-length l))))
                                           (append (cadr r) (caddr r))))))
         (old (named "the old database is at "))
         (earlier (named "an earlier restore set a database aside at "))
         (title (lambda (p) (guard (e (#t 'unreadable)) (titles p)))))
    (list (car child) (car r) (titles live)
          (and (for-all there? (append old earlier))
               (or before (null? old))
               (for-all (lambda (p) (equal? (title p) before)) old)
               (exists (lambda (p) (equal? (title p) '("original"))) (append old earlier))
               #t)
          (part-files live) (filter (lambda (x) (not (string=? x "-shm"))) (side-files live)))))

(test-equal "the happy path over a live file is seventeen commands, and ends in a sync"
  '(lock look inspect-backup probe remove copy mark set-wal inspect-part own hold scan move-sides rename release rename
         sync-directory)
  happy-commands)

(define kill-runs
  (attempt (lambda ()
             (map (lambda (k) (list k (kill-then-run k #f) (kill-then-run k #t)))
                  (let loop ((k (length happy-commands)) (acc '())) (if (= k 0) acc (loop (- k 1) (cons k acc))))))))

(test-equal "a kill after each command, then a run with the same FILE: each second run ends 0, the live file is FILE's; its lines name the original where it really is; no part and no -wal or -journal left"
  (map (lambda (k) (list k 137 0 '("from-file") #t '() '())) '(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17))
  (attempt (lambda () (map (lambda (x) (cons (car x) (cadr x))) kill-runs))))

(test-equal "a kill after each command, then a run with ANOTHER FILE: each ends 0, the live file is the other's; its lines name the original where it really is; nothing left"
  (map (lambda (k) (list k 137 0 '("from-other") #t '() '())) '(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17))
  (attempt (lambda () (map (lambda (x) (cons (car x) (caddr x))) kill-runs))))

;;; The command

(define (with-output thunk)
  (let-values (((out out-text) (open-string-output-port))
               ((err err-text) (open-string-output-port)))
    (let ((v (parameterize ((output-param out) (error-param err)) (thunk))))
      (list v (out-text) (err-text)))))

(test-equal "restore-command!: its lines on standard output, status 0; a refusal on standard error after \"techo: \", status 1, the set-aside database the look saw named after it"
  (list (list 0 (s+ (unseen-text (path "cmd/live.db")) (restored-line (path "cmd/file.db") (path "cmd/live.db")) "\n" "<aside>") "")
        (list 1 "" (s+ "techo: " (path "cmd/none.db") ": no such file\n")))
  (attempt (lambda ()
             (let* ((s (setup "cmd"))
                    (r1 (with-output (lambda () (restore-command! (caddr s) (cadr s) migrations now-ms random-bytes 7 sync-directory!))))
                    (r1 (if (and (string? (cadr r1)) (starts? (cadr r1) (s+ (unseen-text (cadr s)) (restored-line (caddr s) (cadr s)) "\nthe old database is at ")))
                            (list (car r1) (s+ (unseen-text (cadr s)) (restored-line (caddr s) (cadr s)) "\n" "<aside>") (caddr r1))
                            r1)))
               (list r1 (let ((r2 (with-output (lambda () (restore-command! (s+ (car s) "/none.db") (cadr s) migrations now-ms
                                                                            random-bytes 7 sync-directory!)))))
                          (if (equal? (caddr r2) (s+ "techo: " (path "cmd/none.db") ": no such file\n"
                                                     "techo: an earlier restore set a database aside at "
                                                     (car (asides (cadr s))) "\n"))
                              (list (car r2) (cadr r2) (s+ "techo: " (path "cmd/none.db") ": no such file\n"))
                              r2)))))))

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
               (list (car r1) (starts? (cadr r1) (s+ (unseen-text (cadr s)) (restored-line (caddr s) (cadr s)) "\n"))
                     (car r2) (starts? (cadr r2) (s+ (unseen-text (cadr s)) (restored-line rel (cadr s)) "\n"))
                     (if (equal? (caddr r3) (apply string-append (s+ "techo: " (path "sps/none.db") ": no such file\n")
                                                   (map (lambda (a) (s+ "techo: an earlier restore set a database aside at " a "\n"))
                                                        (asides (cadr s)))))
                         (list (car r3) (cadr r3) (s+ "techo: " (path "sps/none.db") ": no such file\n"))
                         r3)
                     u)))))

;;; The restore mark across the true commands (slice 11)

;; mark-call : Natural String Symbol String (Listof Header) (U String #f)
;;             -> (List Natural (U String #f) Any)
;; One request to the server on PORT by the account's key, with HEADERS
;; and BODY (JSON): its status, its Techo-Mark (#f for none) and its JSON.
(define (mark-call port method path headers body)
  (call-with-http-session 'timeout-ms 20000
    (lambda (session)
      (let ((r (apply http-request session method (s+ "http://127.0.0.1:" (number->string port) path)
                      'headers (append (list (cons "Authorization" (s+ "Bearer " secret))) headers
                                       (if body (list (cons "Content-Type" "application/json")) '()))
                      (if body (list 'body (string->utf8 body)) '()))))
        (list (http-response-status r) (http-response-header r "techo-mark")
              (guard (e (#t 'unparsed)) (string->json (http-response-text r))))))))

;; member-of : Json String -> Any     the member, or 'missing
(define (member-of j k) (let ((p (and (list? j) (assoc k j)))) (if p (cdr p) 'missing)))

;; note-json : (U String #f) String -> String     a PUT's body: a Note's when KIND, else a replace's, its body TEXT
(define (note-json kind text)
  (s+ "{" (if kind (s+ "\"kind\":\"" kind "\",") "") "\"title\":\"t\",\"body\":\"" text "\",\"content_type\":\"text/plain\"}"))

(test-equal "the restore mark across the true commands (slice 11): a write, `techo backup` beside the server, another write, the server stopped, `techo restore`, the server started, another device's write at revision 1 (2 again): the client's held If-Match \"2\" sent with the old Techo-Mark is 412 restored, with the file's new mark, nothing written; sent with none it lands over the other device's text (the limit)"
  (list '(201 200) '(0 0) '(#t #t #f) '(200 2) '(412 "restored" #t) '(2 "other") '(200 3))
  (attempt
   (lambda ()
     (let* ((s (setup "mark-commands")) (d (car s)) (live (cadr s)) (env (list (s+ "TECHO_DB_PATH=" live)))
            (backup (s+ d "/mark-backup.db"))
            (node (s+ "/v1/nodes/" (fresh-uuid)))
            (c1 (serve d live))
            (port1 (or (listening-port c1) (raise (list 'no-port (child-err c1)))))
            (r1 (mark-call port1 'put node '(("If-None-Match" . "*")) (note-json "note" "first")))
            (b (run-program d "backup" "techo.sps" env (list "backup" backup)))
            (r2 (mark-call port1 'put node '(("If-Match" . "\"1\"")) (note-json #f "client"))))
       (signal! c1 "TERM") (await c1 30000)
       (let* ((rr (run-program d "restore" "techo.sps" env (list "restore" backup)))
              (c2 (serve d live)))
         (dynamic-wind
           (lambda () #f)
           (lambda ()
             (let* ((port2 (or (listening-port c2) (raise (list 'no-port (child-err c2)))))
                    (r3 (mark-call port2 'put node '(("If-Match" . "\"1\"")) (note-json #f "other")))
                    (held (lambda (more) (mark-call port2 'put node (cons '("If-Match" . "\"2\"") more)
                                                    (note-json #f "client again"))))
                    (r4 (held (list (cons "Techo-Mark" (cadr r2)))))
                    (r5 (mark-call port2 'get node '() #f))
                    (r6 (held '())))
               (list (list (car r1) (car r2))
                     (list (car b) (car rr))
                     (list (and (string? (cadr r1)) (equal? (cadr r1) (cadr r2)))
                           (equal? (cadr r4) (cadr r3))
                           (equal? (cadr r3) (cadr r2)))
                     (list (car r3) (member-of (caddr r3) "revision"))
                     (list (car r4) (member-of (caddr r4) "code") (equal? (cadr r4) (cadr r5)))
                     (list (member-of (caddr r5) "revision") (member-of (caddr r5) "body"))
                     (list (car r6) (member-of (caddr r6) "revision")))))
           (lambda () (signal! c2 "TERM") (await c2 30000) (signal! c2 "KILL"))))))))

;;; The source of (techo restore)

(define source
  (guard (e (#t #f)) (call-with-input-file "src/techo/restore.sls" get-string-all)))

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

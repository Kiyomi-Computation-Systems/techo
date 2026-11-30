#!r6rs
;;; The backup suite: (techo backup), the shell of `techo backup PATH
;;; [--scrub]` (slice 9a; ADR-0009, amended 2026-11-30), on real files
;;; under build/test-backup/<unique>/, with a real `techo serve` and real
;;; `techo backup` processes where it says so.
;;;
;;;   the source   missing, empty, another program's, unreadable: refused,
;;;                no file made; behind this binary, not in WAL, newer:
;;;                backed up; --scrub refused below version 8 and above
;;;                this binary, before any file
;;;   PATH         a file, a dangling link, no directory: refused; a file
;;;                or another backup appearing during the copy; two
;;;                commands at once: one wins, PATH whole; a quote and a
;;;                space; a relative PATH
;;;   the copy     its line and counts; in rollback mode, nothing beside
;;;                it; a mark of its own, the source's unchanged; no
;;;                version 10, no mark; --scrub: no purged word in its
;;;                bytes, the live control kept; the directory synced, and
;;;                a failed sync leaves no PATH
;;;   a server     beside a running `techo serve` and a client writing:
;;;                every write answered 201; the copy whole, its index too,
;;;                no half transaction, one moment inside the writes
;;;   a kill       `techo backup` killed as its copy's journal appears, and
;;;                killed by the kernel mid-copy: no PATH, the live file
;;;                unchanged; the next backup leaves the killed run's files
;;;   the command  its lines printed; `techo backup` through techo.sps
;;;   the source   no SQL of the node store's written in it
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
        (only (techo node-store) insert-node! set-node-state! purge-node!)
        (only (techo keys) key-secret)
        (only (techo auth) key-hash)
        (only (chez-sodium) random-bytes)
        (http-client)
        (techo files)
        (techo backup))

(define runner (test-runner-simple))
(test-runner-current runner)

;; A failing test shows what it expected and what it saw: these tests
;; watch files and processes, and a name alone does not say what happened.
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

;; answers : (-> Any ...) -> (Listof Any)      a command's three values
(define (answers thunk) (call-with-values thunk list))

;;; The directory, absolute: a child's TECHO_DB_PATH must be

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
      (rm-tree! "build/test-backup")
      (make-dir! "build/test-backup")
      (let ((d (string-append "build/test-backup/"
                              (number->string (time-second t)) "-"
                              (number->string (time-nanosecond t)))))
        (make-dir! d)
        (string-append (current-directory) "/" d)))))

(define (path name) (string-append (or test-dir "/no-test-dir") "/" name))

;; there? : String -> Boolean     anything at the name, a dangling link too
(define (there? p) (chez-file-exists? p #f))

(define (remove! p) (when (there? p) (delete-file p)))

(define (clean! p)
  (for-each (lambda (s) (remove! (string-append p s))) '("" "-wal" "-shm" "-journal")))

;; fresh-dir : String -> String     an empty directory of its own under the test's
(define (fresh-dir name)
  (let ((d (path name))) (rm-tree! d) (make-dir! d) d))

;; listing : String -> (Listof String)     a directory's names, sorted
(define (listing d) (list-sort string<? (directory-list d)))

;; made : String -> (Listof String)
;; The names in D but a child's files (.out .err .pid .status) and the -wal
;; and -shm a read-only look at a WAL file leaves (traps.md: a read-only
;; connection that closes last leaves the -wal).
(define (made d)
  (filter (lambda (n) (not (exists (lambda (s) (ends? n s)) '("-wal" "-shm" ".out" ".err" ".pid" ".status" ".status.tmp"))))
          (listing d)))

;; parts : String -> (Listof String)     the names in D that a copy in progress has
(define (parts d)
  (filter (lambda (n) (or (ends? n ".part") (ends? n ".part-journal") (ends? n ".part-wal")))
          (listing d)))

(define (ends? s suf)
  (let ((n (string-length s)) (k (string-length suf)))
    (and (>= n k) (string=? (substring s (- n k) n) suf))))

(define (starts? s pre)
  (and (>= (string-length s) (string-length pre))
       (string=? (substring s 0 (string-length pre)) pre)))

;; read-bytes : String -> Bytevector     an empty file is an empty bytevector
(define (read-bytes p)
  (let ((bv (call-with-port (open-file-input-port p) get-bytevector-all)))
    (if (eof-object? bv) (make-bytevector 0) bv)))

(define (write-bytes! p bv)
  (remove! p)
  (call-with-port (open-file-output-port p) (lambda (o) (put-bytevector o bv))))

(define (copy-file! from to) (write-bytes! to (read-bytes from)))

;; holds? : String String -> Boolean     whether TEXT's bytes are in the file P
(define (holds? p text)
  (let* ((needle (string->utf8 text)) (hay (read-bytes p))
         (n (bytevector-length needle)) (h (bytevector-length hay)))
    (let loop ((i 0))
      (cond ((> (+ i n) h) #f)
            ((let same ((j 0))
               (or (= j n)
                   (and (= (bytevector-u8-ref hay (+ i j)) (bytevector-u8-ref needle j))
                        (same (+ j 1)))))
             #t)
            (else (loop (+ i 1)))))))

;;; SQLite, as the test reads it

(define (with-db db proc)
  (dynamic-wind (lambda () #f) (lambda () (proc db))
                (lambda () (guard (e (#t #f)) (close-database! db)))))

;; plain : String -> Database     chez-sqlite3 alone: creates, never waits
(define (plain p) (open-database p '((busy-timeout . 0))))

;; peek : String (Database -> A) -> A
;; A look at P that writes nothing beside it, whatever its mode: the file
;; is opened immutable (no -wal or -shm made, no lock).
(define (peek p proc)
  (with-db (open-database (string-append "file://" p "?immutable=1") 'read-only 'uri '((busy-timeout . 0)))
           proc))

(define (value db sql . args) (vector-ref (apply query-row db sql args) 0))

;; facts : String -> (List Integer Integer String)     application id, version, journal mode by the header
(define (facts p)
  (let ((h (read-bytes p)))
    (list (bytevector-u32-ref h 68 (endianness big)) (bytevector-u32-ref h 60 (endianness big))
          (if (= (bytevector-u8-ref h 18) 2) "wal" "rollback"))))

(define (mark-of p) (peek p (lambda (db) (value db "SELECT mark FROM restores WHERE id = 1"))))
(define (has-restores? p)
  (peek p (lambda (db) (= 1 (value db "SELECT count(*) FROM sqlite_schema WHERE name = 'restores'")))))
(define (integrity p) (peek p (lambda (db) (value db "PRAGMA integrity_check"))))

;; index-check : String -> (U 'ok (List 'raised String))
;; FTS5's check with rank 1, which reads the content too: a write, so on a
;; plain read-write connection of P's (a copy, in rollback mode).
(define (index-check p)
  (attempt (lambda ()
             (with-db (plain p)
               (lambda (db)
                 (execute! db "INSERT INTO nodes_fts(nodes_fts, rank) VALUES('integrity-check', 1)")
                 'ok)))))

;;; Seeding a file through the store, as the server writes

(define latest (latest-version migrations))

;; first-n : (Listof Migration) Natural -> (Listof Migration)
(define (first-n ms n) (if (= n 0) '() (cons (car ms) (first-n (cdr ms) (- n 1)))))

;; job-on : String (Listof Migration) (Tx -> A) -> A     one write job, on a connection of its own
(define (job-on p ms job)
  (let ((b (doorway-set-up p 'read-write ms)))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (let-values (((s c) (write-start (latest-version ms))))
          (run-job! write-step s (make-job-shell b) job)))
      (lambda () (doorway-tear-down b)))))

(define acct-a (make-bytevector 16 #xA1))
(define secret (key-secret (make-bytevector 32 7)))
(define (nid n) (let ((v (make-bytevector 16 0))) (bytevector-u8-set! v 6 #x70) (bytevector-u8-set! v 8 #x80)
                  (bytevector-u8-set! v 15 n) v))

;; seeded : String (Listof Migration) -> String
;; A file of the shipped migrations up to MS, with one account and its key.
(define (seeded name ms)
  (let ((p (path name)))
    (clean! p)
    (migrate! p ms)
    (job-on p ms (lambda (tx)
                   (insert-account! tx acct-a "alice" "alice@example.com" "hash" 1000)
                   (insert-key! tx (make-bytevector 16 1) acct-a "device" (key-hash secret) 1100)))
    p))

;; purged-words, live-word : the words the scrub tests look for, each 8
;; letters that share no first letter, looked for by their last 6 letters:
;; FTS5 keeps a word as a tail after the prefix it shares with the word
;; before it.
(define purged-words '("fbqzjkwu" "gcrxlmvy" "hdsypnwt" "jemuqzrx"))
(define live-word "kvoxjtbn")
(define (tail w) (substring w 2 8))

;; four! : String -> Void
;; Six nodes: one with the live word, one archived, one trashed, and
;; three that are purged, each holding one of the purged words.
(define (four! p ms)
  (job-on p ms
    (lambda (tx)
      (insert-node! tx (nid 1) acct-a "note" "t" live-word "text/plain" "{}" #f '() 10)
      (insert-node! tx (nid 2) acct-a "note" "t" "b" "text/plain" "{}" #f '() 10)
      (insert-node! tx (nid 3) acct-a "note" "t" "b" "text/plain" "{}" #f '() 10)
      (set-node-state! tx (nid 2) acct-a 1 "archived" "archive" 20)
      (set-node-state! tx (nid 3) acct-a 1 "trashed" "trash" 20)
      (let loop ((ws purged-words) (k 4))
        (unless (null? ws)
          (insert-node! tx (nid k) acct-a "note" (car ws) (string-append "body " (car ws)) "text/plain" "{}" #f '() 10)
          (loop (cdr ws) (+ k 1))))))
  (job-on p ms
    (lambda (tx)
      (let loop ((k 4))
        (when (< k (+ 4 (length purged-words)))
          (set-node-state! tx (nid k) acct-a 1 "trashed" "trash" 30)
          (purge-node! tx (nid k) acct-a 2 40)
          (loop (+ k 1)))))))

;;; Running backup! in this process

;; syncs : the directories the counting sync was asked for, newest first
(define syncs (vector '()))
(define (sync-counted! dir)
  (vector-set! syncs 0 (cons dir (vector-ref syncs 0)))
  (sync-directory! dir))

;; backup : String String Boolean [Hook] -> (List Status (Listof String) (Listof String))
(define backup
  (case-lambda
    ((src dst scrub?) (answers (lambda () (backup! src dst scrub? migrations random-bytes 4242 sync-counted!))))
    ((src dst scrub? hook)
     (answers (lambda () (backup! src dst scrub? migrations random-bytes 4242 sync-counted! hook))))))

;; backed-line : String Natural (U Natural Symbol #f) -> String
;; The line, M a size or a stand-in for one; never raises, so an expected
;; value may hold it.
(define (backed-line p n m)
  (string-append "backed up to " p ": " (number->string n) (if (eqv? n 1) " node, " " nodes, ")
                 (cond ((number? m) (number->string m)) ((symbol? m) (symbol->string m)) (else "?"))
                 " bytes"))

(define (refused line) (list 1 '() (list line)))

;;; Children: `techo backup` and `techo serve` as processes

(define (chez) (let ((c (getenv "CHEZ"))) (if (and c (> (string-length c) 0)) c "scheme")))
(define (libdirs)
  (let ((ds (map car (library-directories))))
    (fold-left (lambda (acc d) (string-append acc ":" d)) (car ds) (cdr ds))))

(define (quote-word s)
  (string-append "'" (apply string-append
                            (map (lambda (c) (if (char=? c #\') "'\\''" (string c)))
                                 (string->list s)))
                 "'"))

(define (file-text p)
  (guard (e (#t ""))
    (call-with-input-file p (lambda (i) (let ((s (get-string-all i))) (if (eof-object? s) "" s))))))

(define (first-line s)
  (let loop ((i 0))
    (cond ((= i (string-length s)) s)
          ((char=? (string-ref s i) #\newline) (substring s 0 i))
          (else (loop (+ i 1))))))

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

;; poll : Natural Natural (-> A) -> (U A #f)     THUNK's first true answer, every STEP ms, #f after MS
(define (poll ms step thunk)
  (let ((stop (+ (real-time) ms)))
    (let loop ()
      (or (thunk)
          (and (< (real-time) stop)
               (begin (sleep (make-time 'time-duration (* step 1000000) 0))
                      (loop)))))))

;; A child: its files are D/NAME.out, .err, .pid, .status
(define-record-type child (fields dir name))
(define (child-file c ext) (string-append (child-dir c) "/" (child-name c) "." ext))

;; spawn : String String (Listof String) (Listof String) [String] -> Child
;; techo.sps ARGS in the background, with ENV (NAME=value) added, under
;; the shell words PREFIX (a ulimit, say).
(define spawn
  (case-lambda
    ((d name env args) (spawn d name env args ""))
    ((d name env args prefix)
     (let* ((c (make-child d name))
            (cmd (fold-left (lambda (acc w) (string-append acc " " (quote-word w)))
                            (string-append prefix " exec env")
                            (append (cons "CHEZ_HTTP_HOST=127.0.0.1" env)
                                    (list (chez) "--libdirs" (libdirs) "--program" "techo.sps")
                                    args))))
       (system (string-append "( ( " cmd " ) >" (quote-word (child-file c "out"))
                              " 2>" (quote-word (child-file c "err")) " </dev/null & echo $! >"
                              (quote-word (child-file c "pid")) "; wait $!; echo $? >"
                              (quote-word (child-file c "status.tmp")) "; mv "
                              (quote-word (child-file c "status.tmp")) " "
                              (quote-word (child-file c "status")) " ) >/dev/null 2>&1 &"))
       c))))

(define (child-pid c) (string->number (first-line (file-text (child-file c "pid")))))
(define (child-status c) (string->number (first-line (file-text (child-file c "status")))))
(define (await c ms) (or (poll ms 20 (lambda () (child-status c))) 'no-exit))
(define (signal! c sig)
  (let ((pid (poll 5000 5 (lambda () (child-pid c)))))
    (when (and pid (not (child-status c)))
      (system (string-append "kill -" sig " " (number->string pid) " >/dev/null 2>&1")))))
(define (child-out c) (file-text (child-file c "out")))
(define (child-err c) (file-text (child-file c "err")))

;; run-techo : String String (Listof String) (Listof String) -> (List Status String String)
(define (run-techo d name env args)
  (let* ((c (spawn d name env args)) (st (await c 60000)))
    (unless (integer? st) (signal! c "KILL"))
    (list st (child-out c) (child-err c))))

;; listening-port : Child -> (U Natural #f)
(define (listening-port c)
  (poll 30000 20
        (lambda ()
          (exists (lambda (l) (let ((ws (words l)))
                                (and (= (length ws) 3) (string=? (car ws) "listening") (string->number (caddr ws)))))
                  (lines (child-out c))))))

;;; The client: one PUT of a new node, its status

(define hex-digits "0123456789abcdef")
(define (hex-of bv)
  (apply string-append
         (map (lambda (b) (string (string-ref hex-digits (div b 16)) (string-ref hex-digits (mod b 16))))
              (bytevector->u8-list bv))))
(define (uuid-text bv)
  (let ((h (hex-of bv)))
    (string-append (substring h 0 8) "-" (substring h 8 12) "-" (substring h 12 16) "-" (substring h 16 20) "-"
                   (substring h 20 32))))
(define (fresh-uuid)
  (let ((bv (random-bytes 16)))
    (bytevector-u8-set! bv 6 (bitwise-ior #x70 (bitwise-and (bytevector-u8-ref bv 6) #x0F)))
    (bytevector-u8-set! bv 8 (bitwise-ior #x80 (bitwise-and (bytevector-u8-ref bv 8) #x3F)))
    (uuid-text bv)))

;; put-node : Natural Natural -> Natural     one create, its status
(define (put-node port k)
  (call-with-http-session 'timeout-ms 20000
    (lambda (session)
      (http-response-status
       (http-request session 'put (string-append "http://127.0.0.1:" (number->string port) "/v1/nodes/" (fresh-uuid))
                     'headers (list (cons "Authorization" (string-append "Bearer " secret))
                                    (cons "Content-Type" "application/json")
                                    (cons "If-None-Match" "*"))
                     'body (string->utf8 (string-append "{\"kind\":\"note\",\"title\":\"w" (number->string k)
                                                        "\",\"body\":\"written " (number->string k)
                                                        "\",\"content_type\":\"text/plain\"}")))))))

;;; Ballast: a Techo file made large enough that its copy takes a while

;; ballast! : String Natural -> Void     N rows of 4000 random bytes in a table of their own
(define (ballast! p n)
  (with-db (plain p)
    (lambda (db)
      (execute! db "CREATE TABLE ballast (x BLOB)")
      (execute! db "BEGIN")
      (do ((i 0 (+ i 1))) ((= i n)) (execute! db "INSERT INTO ballast VALUES (randomblob(4000))"))
      (execute! db "COMMIT"))))

(test-begin "backup")

;;; The source

(test-equal "a missing source: refused, status 1; nothing made in PATH's directory"
  (list (refused "the database file is missing: nothing to back up") '())
  (attempt (lambda ()
             (let ((d (fresh-dir "src-missing")))
               (list (backup (path "src-missing/none.db") (string-append d "/b.db") #f) (listing d))))))

(test-equal "a dangling link as the source is missing too"
  (list (refused "the database file is missing: nothing to back up") '("live.db"))
  (attempt (lambda ()
             (let ((d (fresh-dir "src-dangling")))
               (system (string-append "ln -s nowhere " (quote-word (string-append d "/live.db"))))
               (list (backup (string-append d "/live.db") (string-append d "/b.db") #f) (listing d))))))

(test-equal "an empty source: refused, nothing made"
  (list (refused "the database file is empty: nothing to back up") '("live.db"))
  (attempt (lambda ()
             (let ((d (fresh-dir "src-empty")))
               (write-bytes! (string-append d "/live.db") (make-bytevector 0))
               (list (backup (string-append d "/live.db") (string-append d "/b.db") #f) (listing d))))))

(test-equal "another program's database: refused, nothing made, its bytes as they were"
  (list (refused "not Techo's database: nothing to back up") '("live.db") #t)
  (attempt (lambda ()
             (let* ((d (fresh-dir "src-foreign")) (p (string-append d "/live.db")))
               (with-db (plain p) (lambda (db) (execute! db "CREATE TABLE t (x)")))
               (let* ((before (read-bytes p))
                      (r (backup p (string-append d "/b.db") #f)))
                 (list r (listing d) (bytevector=? before (read-bytes p))))))))

(test-equal "an unreadable source (mode 000) and a file that is no database: refused with SQLite's reason, nothing made"
  (list (refused "cannot read the database: unable to open database file") '("live.db")
        (refused "cannot read the database: file is not a database") '("junk.db"))
  (attempt (lambda ()
             (let* ((d1 (fresh-dir "src-unreadable")) (p1 (string-append d1 "/live.db"))
                    (d2 (fresh-dir "src-junk")) (p2 (string-append d2 "/junk.db")))
               (migrate! p1 migrations)
               (chmod p1 #o000)
               (let ((r1 (backup p1 (string-append d1 "/b.db") #f)))
                 (chmod p1 #o644)
                 (write-bytes! p2 (make-bytevector 5000 120))
                 (let ((r2 (backup p2 (string-append d2 "/b.db") #f)))
                   (list r1 (listing d1) r2 (listing d2))))))))

(test-equal "a source behind this binary (version 9, no restores table): backed up as it is, at version 9, with no mark; the source unchanged"
  (list 0 (list techo-application-id 9 "rollback") #f "ok" #t)
  (attempt (lambda ()
             (let* ((ms9 (first-n migrations 9))
                    (p (seeded "behind.db" ms9))
                    (q (path "behind-copy.db")))
               (job-on p ms9 (lambda (tx) (insert-node! tx (nid 1) acct-a "note" "t" "b" "text/plain" "{}" #f '() 10)))
               (let* ((before (read-bytes p))
                      (r (backup p q #f)))
                 (list (car r) (facts q) (has-restores? q) (integrity q) (bytevector=? before (read-bytes p))))))))

(test-equal "a source not in WAL (a backup itself): backed up; the copy's mark is new again"
  (list 0 "rollback" 0 "rollback" #t)
  (attempt (lambda ()
             (let* ((p (seeded "nonwal-src.db" migrations))
                    (b1 (path "nonwal-1.db")) (b2 (path "nonwal-2.db")))
               (clean! b1) (clean! b2)
               (let* ((r1 (backup p b1 #f))
                      (r2 (backup b1 b2 #f)))
                 (list (car r1) (caddr (facts b1)) (car r2) (caddr (facts b2))
                       (not (= (mark-of b1) (mark-of b2)))))))))

;; newer! : String -> Void     the file's version set one above this binary's
(define (newer! p)
  (with-db (plain p) (lambda (db) (execute! db (string-append "PRAGMA user_version = " (number->string (+ latest 1)))))))

(test-equal "a source newer than this binary: backed up, with a line that says so first; with --scrub refused before any file"
  (list (list 0 (list (string-append "the database is at version " (number->string (+ latest 1))
                                     ", newer than this binary's " (number->string latest) ": it is copied as it is")
                      'backed) '())
        (refused (string-append "the database is at version " (number->string (+ latest 1))
                                ", newer than this binary's " (number->string latest)
                                ": --scrub needs a techo that knows it"))
        '("newer.db"))
  (attempt (lambda ()
             (let* ((d (fresh-dir "newer")) (p (string-append d "/newer.db")) (q (string-append d "/copy.db")))
               (migrate! p migrations)
               (newer! p)
               (let* ((r1 (backup p q #f))
                      (r1 (list (car r1) (list (car (cadr r1)) (if (starts? (cadr (cadr r1)) "backed up to ") 'backed (cadr (cadr r1))))
                                (caddr r1)))
                      (q2 (string-append d "/copy2.db")))
                 (remove! q)
                 (let ((r2 (backup p q2 #t)))
                   (list r1 r2 (made d))))))))

(test-equal "--scrub on a source below version 8: refused before any file; at 8 it scrubs"
  (list (refused "the database is at version 7: --scrub needs version 8 or later") '("v7.db")
        0)
  (attempt (lambda ()
             (let* ((d (fresh-dir "v7")) (p (string-append d "/v7.db")))
               (migrate! p (first-n migrations 7))
               (let* ((r (backup p (string-append d "/b.db") #t))
                      (l (made d))
                      (p8 (seeded "v8.db" (first-n migrations 8))))
                 (list r l (car (backup p8 (path "v8-copy.db") #t))))))))

;;; PATH

(define src (attempt (lambda () (let ((p (seeded "src.db" migrations))) (four! p migrations) p))))

(test-equal "something at PATH: refused, its bytes as they were, no part left"
  (list (refused (string-append (path "path-file/b.db") " is already there: backup never replaces a file"))
        "keep" '("b.db"))
  (attempt (lambda ()
             (let* ((d (fresh-dir "path-file")) (q (string-append d "/b.db")))
               (call-with-output-file q (lambda (o) (put-string o "keep")))
               (let ((r (backup src q #f)))
                 (list r (file-text q) (listing d)))))))

(test-equal "a dangling link at PATH: refused, the link left, nothing else made"
  (list (refused (string-append (path "path-link/b.db") " is already there: backup never replaces a file"))
        '("b.db"))
  (attempt (lambda ()
             (let ((d (fresh-dir "path-link")))
               (system (string-append "ln -s nowhere " (quote-word (string-append d "/b.db"))))
               (list (backup src (string-append d "/b.db") #f) (listing d))))))

(test-equal "PATH's directory missing: refused"
  (refused (string-append "the directory " (path "path-nodir") " does not exist"))
  (attempt (lambda () (backup src (path "path-nodir/b.db") #f))))

;; B: a backup at the database's -wal or -journal name is taken by SQLite
;; as the live file's own: a hot journal would be rolled back into it.
(test-equal "PATH the database's -wal, -journal or -shm, by name (absolute, relative, through a link to the directory): refused before anything is made"
  (let ((line (lambda (p suf) (refused (string-append p " is the database's own " suf
                                                      " file: back up to another PATH")))))
    (list (line (path "side/live.db-wal") "-wal") (line "live.db-journal" "-journal")
          (line (path "side-link/live.db-shm") "-shm") '("live.db")))
  (attempt (lambda ()
             (let* ((d (fresh-dir "side")) (p (string-append d "/live.db")))
               (copy-file! src p)
               (system (string-append "ln -sfn side " (quote-word (path "side-link"))))
               (list (backup p (string-append d "/live.db-wal") #f)
                     (parameterize ((current-directory d)) (backup p "live.db-journal" #f))
                     (backup p (path "side-link/live.db-shm") #f)
                     (made d))))))

(test-equal "PATH the -wal of a database reached by a link (TECHO_DB_PATH a link): refused, beside the link's target"
  (refused (string-append (path "side-tgt/real.db-wal") " is the database's own -wal file: back up to another PATH"))
  (attempt (lambda ()
             (let* ((d (fresh-dir "side-tgt")) (a (fresh-dir "side-app")))
               (copy-file! src (string-append d "/real.db"))
               (system (string-append "ln -s ../side-tgt/real.db " (quote-word (string-append a "/live.db"))))
               (backup (string-append a "/live.db") (string-append d "/real.db-wal") #f)))))

(test-equal "PATH an existing name that is the database's -wal by identity (a link to it): refused as its side file"
  (refused (string-append (path "side-id/w.db") " is the database's own -wal file: back up to another PATH"))
  (attempt (lambda ()
             (let* ((d (fresh-dir "side-id")) (p (string-append d "/live.db")))
               (copy-file! src p)
               (write-bytes! (string-append p "-wal") (make-bytevector 0))
               (system (string-append "ln -s live.db-wal " (quote-word (string-append d "/w.db"))))
               (backup p (string-append d "/w.db") #f)))))

(test-equal "a file appearing at PATH during the copy: refused, that file as it was, the part and its journal removed"
  (list (refused (string-append "cannot give the copy the name " (path "path-race/b.db") ": File exists"))
        "theirs" '("b.db"))
  (attempt (lambda ()
             (let* ((d (fresh-dir "path-race")) (q (string-append d "/b.db")))
               (let ((r (backup src q #f
                                (lambda (stage temp)
                                  (when (eq? stage 'copied)
                                    (call-with-output-file q (lambda (o) (put-string o "theirs"))))))))
                 (list r (file-text q) (listing d)))))))

(test-equal "another backup to PATH during the copy: it wins, this one is refused; PATH is whole, the other's copy, and no part is left"
  (list 0 1 "ok" #t '("b.db"))
  (attempt (lambda ()
             (let* ((d (fresh-dir "path-two")) (q (string-append d "/b.db")) (inner (vector #f)))
               (let ((r (backup src q #f
                                (lambda (stage temp)
                                  (when (eq? stage 'copied)
                                    (vector-set! inner 0 (backup src q #f)))))))
                 (list (car (vector-ref inner 0)) (car r) (integrity q)
                       (equal? (cadr (vector-ref inner 0)) (list (backed-line q 3 (file-size q))))
                       (listing d)))))))

(test-equal "a PATH with a quote and a space: backed up there"
  (list 0 "ok" (list "it's a b.db"))
  (attempt (lambda ()
             (let* ((d (fresh-dir "path-quote")) (q (string-append d "/it's a b.db")))
               (let ((r (backup src q #f)))
                 (list (car r) (integrity q) (listing d)))))))

(test-equal "a relative PATH, and a bare name: each in its own directory, the line naming it as given; the directory synced is its own"
  (list (list 0 (list (backed-line "rel/b.db" 3 'size)) '()) '("b.db")
        (list 0 (list (backed-line "bare.db" 3 'size)) '()) '("bare.db" "rel")
        (list "rel" "."))
  (attempt (lambda ()
             (let ((d (fresh-dir "path-rel")))
               (make-dir! (string-append d "/rel"))
               (vector-set! syncs 0 '())
               (parameterize ((current-directory d))
                 (let* ((r1 (backup src "rel/b.db" #f))
                        (r2 (backup src "bare.db" #f))
                        (sized (lambda (r p) (list (car r) (list (backed-line p 3 'size)) (caddr r))))
                        (same (lambda (r p) (if (equal? (cadr r) (list (backed-line p 3 (file-size p)))) (sized r p) r))))
                   (list (same r1 "rel/b.db") (listing "rel") (same r2 "bare.db") (listing ".")
                         (reverse (vector-ref syncs 0)))))))))

;;; The copy

(define main-copy (path "main-copy.db"))
(define main-run
  (attempt (lambda ()
             (vector-set! syncs 0 '())
             (clean! main-copy)
             (let* ((before (read-bytes src))
                    (mark (mark-of src))
                    (r (backup src main-copy #f)))
               (list r before mark (reverse (vector-ref syncs 0)))))))

(test-equal "the line: backed up to PATH, its live nodes (an archived and a trashed one counted, purged ones not) and its bytes; status 0, nothing on standard error"
  (list 0 (list (backed-line main-copy 3 (or (file-size main-copy) -1))) '())
  (attempt (lambda () (car main-run))))

(test-equal "the copy: Techo's, at this binary's version, in rollback mode, sound; nothing beside it; no part left in the directory"
  (list (list techo-application-id latest "rollback") "ok" '() '())
  (attempt (lambda ()
             (list (facts main-copy) (integrity main-copy)
                   (filter (lambda (s) (there? (string-append main-copy s))) '("-wal" "-shm" "-journal"))
                   (parts test-dir)))))

(test-equal "the mark: the copy's is new and in 1 to 2^63 - 1; the source's as it was; a second backup's another"
  '(#t #t #t #t)
  (attempt (lambda ()
             (let* ((m (mark-of main-copy)) (q (path "second-copy.db")))
               (clean! q)
               (backup src q #f)
               (list (not (= m (caddr main-run))) (and (<= 1 m) (< m (expt 2 63)))
                     (= (mark-of src) (caddr main-run)) (not (= (mark-of q) m)))))))

(test-equal "the source's main file is byte for byte as it was"
  #t
  (attempt (lambda () (bytevector=? (cadr main-run) (read-bytes src)))))

(test-equal "the directory is synced once, PATH's"
  (list test-dir)
  (attempt (lambda () (cadddr main-run))))

(test-equal "a failed sync: status 1, the line, and no PATH: the copy is removed, no part left"
  (list (refused (string-append "cannot sync the directory " (path "sync-fail") ": Input/output error: "
                                (path "sync-fail/b.db") " was removed"))
        '())
  (attempt (lambda ()
             (let ((d (fresh-dir "sync-fail")))
               (list (answers (lambda () (backup! src (string-append d "/b.db") #f migrations random-bytes 1
                                                  (lambda (dir) '(failed "Input/output error")))))
                     (listing d))))))

(test-equal "without --scrub the copy holds the purged nodes' words, as the source does, in the index's pages; the live word too"
  (list '(#t #t #t #t) '(#t #t #t #t) #t)
  (attempt (lambda ()
             (list (map (lambda (w) (holds? src (tail w))) purged-words)
                   (map (lambda (w) (holds? main-copy (tail w))) purged-words)
                   (holds? main-copy (tail live-word))))))

(define scrub-copy (path "scrub-copy.db"))
(define scrub-run
  (attempt (lambda ()
             (clean! scrub-copy)
             (let* ((before (read-bytes src)) (r (backup src scrub-copy #t)))
               (list r before)))))

(test-equal "--scrub: the line; no purged word anywhere in the copy's bytes, the live word there; the copy sound, its index whole; the live file byte for byte as it was"
  (list (list 0 (list (backed-line scrub-copy 3 (or (file-size scrub-copy) -1))) '())
        '(#f #f #f #f) #t "ok" 'ok #t)
  (attempt (lambda ()
             (let ((no-words (map (lambda (w) (holds? scrub-copy (tail w))) purged-words))
                   (live (holds? scrub-copy (tail live-word))))
               (list (car scrub-run) no-words live (integrity scrub-copy) (index-check scrub-copy)
                     (bytevector=? (cadr scrub-run) (read-bytes src)))))))

(test-equal "the copy's index is whole without --scrub too, and its words are found"
  (list 'ok 1)
  (attempt (lambda ()
             (list (index-check main-copy)
                   (peek main-copy (lambda (db) (value db "SELECT count(*) FROM nodes_fts WHERE nodes_fts MATCH ?" live-word)))))))

;;; Beside a running server, a client writing

(define server-run
  (attempt
   (lambda ()
     (let* ((d (fresh-dir "server"))
            (p (string-append d "/live.db"))
            (q (string-append d "/backup.db")))
       (migrate! p migrations)
       (job-on p migrations (lambda (tx)
                              (insert-account! tx acct-a "alice" "alice@example.com" "hash" 1000)
                              (insert-key! tx (make-bytevector 16 1) acct-a "device" (key-hash secret) 1100)))
       (let ((server (spawn d "serve" (list (string-append "TECHO_DB_PATH=" p) "CHEZ_HTTP_PORT=0") '("serve"))))
         (dynamic-wind
           (lambda () #f)
           (lambda ()
             (let ((port (listening-port server)))
               (if (not port)
                   (list 'no-port (child-err server))
                   (let* ((before (let loop ((k 0) (acc '())) (if (= k 20) acc (loop (+ k 1) (cons (put-node port k) acc)))))
                          (b (spawn d "backup" (list (string-append "TECHO_DB_PATH=" p)) (list "backup" q))))
                     (let loop ((k 20) (statuses before))
                       (if (and (not (child-status b)) (< k 3000))
                           (loop (+ k 1) (cons (put-node port k) statuses))
                           (let ((after (let more ((j 0) (acc statuses)) (if (= j 20) acc (more (+ j 1) (cons (put-node port (+ k j)) acc))))))
                             (signal! server "TERM")
                             (list (await b 60000) (child-out b) (child-err b) after (await server 30000) q p))))))))
           (lambda () (signal! server "KILL"))))))))

(test-equal "beside a running server: the backup ends 0 with its line; every write of the client, before, during and after, answered 201; the server stopped cleanly"
  (list 0 #t "" #t 0)
  (attempt (lambda ()
             (let ((r server-run))
               (list (list-ref r 0) (starts? (list-ref r 1) "backed up to ") (list-ref r 2)
                     (for-all (lambda (s) (= s 201)) (list-ref r 3)) (list-ref r 4))))))

(test-equal "beside a running server: the copy is sound, its index whole, no foreign key broken"
  (list "ok" 'ok '())
  (attempt (lambda ()
             (let ((q (list-ref server-run 5)))
               (list (integrity q) (index-check q)
                     (peek q (lambda (db) (map vector->list (query db "PRAGMA foreign_key_check")))))))))

(test-equal "beside a running server: no half transaction in the copy (each node has its snapshot and its create row, seq runs 1 to its count, no change row without its node), and it is one moment inside the writes: more nodes than before the backup began, fewer than at the end"
  '(#t #t #t #t #t)
  (attempt (lambda ()
             (let* ((q (list-ref server-run 5)) (p (list-ref server-run 6)) (writes (length (list-ref server-run 3))))
               (peek q
                 (lambda (db)
                   (let ((nodes (value db "SELECT count(*) FROM nodes")))
                     (list (= nodes (value db "SELECT count(*) FROM revisions"))
                           (= nodes (value db "SELECT count(*) FROM changes WHERE op = 'create'"))
                           (= (value db "SELECT count(*) FROM changes") (value db "SELECT coalesce(max(seq), 0) FROM changes"))
                           (= 0 (value db "SELECT count(*) FROM changes c WHERE NOT EXISTS (SELECT 1 FROM nodes n WHERE n.id = c.node)"))
                           (and (> nodes 20) (< nodes writes))))))))))

(display (string-append "backup beside a server: "
                        (guard (e (#t "no run"))
                          (string-append (number->string (length (list-ref server-run 3))) " writes, "
                                         (number->string (peek (list-ref server-run 5)
                                                               (lambda (db) (value db "SELECT count(*) FROM nodes"))))
                                         " nodes in the copy"))
                        "\n"))

;;; A kill

;; kill-run : String String Symbol -> (List ...)
;; A file with 40 MB of ballast, and `techo backup` of it killed: by
;; `kill -9` the moment its copy's journal is there (HOW 'journal), or by
;; the kernel when the copy passes 1 MiB (HOW 'size: a file size limit,
;; SIGXFSZ). Then a second backup to the same PATH. Answers the child's
;; status, the names in the directory after the kill, whether the live
;; file's bytes are as they were, the second run's status and the names
;; after it.
(define (kill-run name how)
  (let* ((d (fresh-dir name)) (p (string-append d "/live.db")) (q (string-append d "/backup.db")))
    (migrate! p migrations)
    (ballast! p (if (eq? how 'journal) 10000 1500))
    (let* ((before (read-bytes p))
           (c (if (eq? how 'journal)
                  (spawn d "kid" (list (string-append "TECHO_DB_PATH=" p)) (list "backup" q))
                  (spawn d "kid" (list (string-append "TECHO_DB_PATH=" p)) (list "backup" q) "ulimit -f 2048;"))))
      (when (eq? how 'journal)
        (when (poll 60000 1 (lambda () (exists (lambda (n) (ends? n ".part-journal")) (listing d))))
          (signal! c "KILL")))
      (let* ((st (await c 60000))
             (names (made d))
             (same (bytevector=? before (read-bytes p)))
             (again (backup p q #f)))
        (list st names same (car again)
              (made d))))))

(define (stale-part? names) (and (exists (lambda (n) (ends? n ".part")) names) #t))

(test-equal "`techo backup` killed with -9 as its copy's journal appears: no file at PATH, the live file's bytes as they were; the killed run's part is left, and the next backup makes PATH and leaves it"
  '(137 #f #t #t 0 #t #t)
  (attempt (lambda ()
             (let ((r (kill-run "kill-journal" 'journal)))
               (list (list-ref r 0) (and (member "backup.db" (list-ref r 1)) #t) (list-ref r 2)
                     (stale-part? (list-ref r 1)) (list-ref r 3)
                     (and (member "backup.db" (list-ref r 4)) #t) (stale-part? (list-ref r 4)))))))

(test-equal "`techo backup` killed by the kernel mid-copy (SIGXFSZ past 1 MiB, 153): no file at PATH, the live file as it was; the next backup makes PATH"
  '(153 #f #t #t 0 #t)
  (attempt (lambda ()
             (let ((r (kill-run "kill-size" 'size)))
               (list (list-ref r 0) (and (member "backup.db" (list-ref r 1)) #t) (list-ref r 2)
                     (stale-part? (list-ref r 1)) (list-ref r 3)
                     (and (member "backup.db" (list-ref r 4)) #t))))))

(test-equal "two `techo backup` processes to one PATH at once: one ends 0, the other 1 with a line naming PATH; PATH is whole; no part is left"
  (list '(0 1) #t "ok" '())
  (attempt (lambda ()
             (let* ((d (fresh-dir "two")) (q (string-append d "/backup.db"))
                    (env (list (string-append "TECHO_DB_PATH=" src)))
                    (a (spawn d "a" env (list "backup" q)))
                    (b (spawn d "b" env (list "backup" q)))
                    (sa (await a 60000)) (sb (await b 60000))
                    (loser (if (= sa 0) b a)))
               (list (list-sort < (list sa sb))
                     (let ((l (child-err loser)))
                       (and (starts? l "techo: ") (> (length (lines l)) 0)
                            (exists (lambda (w) (or (string=? w q) (string=? w (string-append q ":")))) (words l))
                            #t))
                     (integrity q) (parts d))))))

;;; Beside a restore (slice 9a's fix round, V2)

;; flock-holders : String -> (Listof (List Natural String))
;; The processes that hold flock(2) on directory D, from /proc/locks.
(define (flock-holders d)
  (let ((id (file-identity d)))
    (if (not (and (pair? id) (number? (cadr id))))
        '()
        (let ((ino (number->string (cadr id))))
          (filter (lambda (x) x)
                  (map (lambda (l)
                         (let ((ws (words l)))
                           (and (>= (length ws) 6) (string=? (cadr ws) "FLOCK")
                                (let* ((dev (list-ref ws 5))
                                       (k (let loop ((i (- (string-length dev) 1)))
                                            (if (char=? (string-ref dev i) #\:) i (loop (- i 1))))))
                                  (and (string=? (substring dev (+ k 1) (string-length dev)) ino)
                                       (list (string->number (list-ref ws 4)) (list-ref ws 3)))))))
                       (lines (file-text "/proc/locks"))))))))

;; /proc/locks is Linux's; elsewhere (a Mac, for development: ADR-0001) the test is
;; skipped by name and a line says so, so the skip is never silent.
(unless (there? "/proc/locks")
  (display "backup: no /proc/locks here, so the test 'techo backup while a techo restore holds the database's directory' is skipped\n")
  (test-skip 1))
(test-equal "techo backup while a techo restore holds the database's directory (the restore stopped there): the backup is refused, 1 and its line, no PATH made; the restore then ends 0"
  (list (list 1 "" "techo: a techo restore is running on this database: wait for it to finish\n") #f 0)
  (attempt (lambda ()
             (let* ((d (fresh-dir "beside-restore")) (p (string-append d "/live.db")) (f (path "beside-restore-file.db"))
                    (q (path "beside-restore-copy.db")))
               (copy-file! src p)
               (clean! f) (clean! q)
               (backup src f #f)
               (let* ((r (spawn d "restore" (list (string-append "TECHO_DB_PATH=" p)) (list "restore" f)))
                      (pid (poll 10000 1 (lambda () (child-pid r))))
                      (held (poll 20000 0 (lambda () (or (and (member (list pid "WRITE") (flock-holders d)) #t)
                                                         (child-status r))))))
                 (if (not (eq? held #t))
                     (list 'restore-not-caught held (child-err r))
                     (begin
                       (system (string-append "kill -STOP " (number->string pid)))
                       (let ((b (run-techo d "backup" (list (string-append "TECHO_DB_PATH=" p)) (list "backup" q))))
                         (system (string-append "kill -CONT " (number->string pid)))
                         (list b (there? q) (await r 60000))))))))))

;;; The command

;; with-output : (-> A) -> (List A String String)
(define (with-output thunk)
  (let-values (((out out-text) (open-string-output-port))
               ((err err-text) (open-string-output-port)))
    (let ((v (parameterize ((output-param out) (error-param err)) (thunk))))
      (list v (out-text) (err-text)))))

(test-equal "backup-command!: the line on standard output, status 0; a refusal on standard error after \"techo: \", status 1"
  (list (list 0 (string-append (backed-line (path "cmd.db") 3 'size) "\n") "")
        (list 1 "" "techo: the database file is missing: nothing to back up\n"))
  (attempt (lambda ()
             (clean! (path "cmd.db"))
             (let* ((r1 (with-output (lambda () (backup-command! src (path "cmd.db") #f migrations random-bytes 1 sync-directory!))))
                    (r1 (if (equal? (cadr r1) (string-append (backed-line (path "cmd.db") 3 (file-size (path "cmd.db"))) "\n"))
                            (list (car r1) (string-append (backed-line (path "cmd.db") 3 'size) "\n") (caddr r1))
                            r1)))
               (list r1 (with-output (lambda () (backup-command! (path "cmd-none.db") (path "cmd2.db") #f migrations
                                                                 random-bytes 1 sync-directory!))))))))

(test-equal "techo backup PATH, through techo.sps: 0 and the line; --scrub too; a missing source 1 and its line; no PATH, an unknown flag, two PATHs: 2 and the usage"
  (list (list 0 #t "") (list 0 #t "") (list 1 "" "techo: the database file is missing: nothing to back up\n")
        '(2 2 2))
  (attempt (lambda ()
             (let* ((d (fresh-dir "techo-sps"))
                    (env (list (string-append "TECHO_DB_PATH=" src)))
                    (r1 (run-techo d "ok" env (list "backup" (string-append d "/b1.db"))))
                    (r2 (run-techo d "scrub" env (list "backup" "--scrub" (string-append d "/b2.db"))))
                    (r3 (run-techo d "missing" (list (string-append "TECHO_DB_PATH=" d "/none.db"))
                                   (list "backup" (string-append d "/b3.db"))))
                    (u1 (run-techo d "u1" env '("backup")))
                    (u2 (run-techo d "u2" env (list "backup" "--force" (string-append d "/b4.db"))))
                    (u3 (run-techo d "u3" env (list "backup" (string-append d "/b5.db") (string-append d "/b6.db")))))
               (list (list (car r1) (starts? (cadr r1) (string-append "backed up to " d "/b1.db: ")) (caddr r1))
                     (list (car r2) (starts? (cadr r2) (string-append "backed up to " d "/b2.db: ")) (caddr r2))
                     r3 (map car (list u1 u2 u3)))))))

;;; The source of (techo backup)

(define source
  (guard (e (#t #f)) (call-with-input-file "src/techo/backup.sls" get-string-all)))

(define (contains? s word)
  (let ((n (string-length s)) (k (string-length word)))
    (let loop ((i 0))
      (cond ((> (+ i k) n) #f)
            ((string=? (substring s i (+ i k)) word) #t)
            (else (loop (+ i 1)))))))

(test-equal "the source: no statement of the node store's written in it (they come from node-store-statements); SQLite's backup API unused; Chez's rename-file and file-exists? never called"
  '(#t #f #f #f #f #f #f #t)
  (attempt (lambda ()
             (list (string? source)
                   (contains? source "FROM nodes")
                   (contains? source "nodes_fts")
                   (contains? source "UPDATE restores")
                   (contains? source "sqlite3_backup")
                   (contains? source "(rename-file")
                   (contains? source "(file-exists?")
                   (contains? source "node-store-statements")))))

(test-end "backup")

(exit (suite-exit-status runner))

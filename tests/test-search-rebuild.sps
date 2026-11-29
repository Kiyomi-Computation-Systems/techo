#!r6rs
;;; The search rebuild suite: (techo search-rebuild), the shell of `techo
;;; search rebuild` (slice 7b's Q3, H5, R3).
;;;
;;;   the file       check-db's refusals, each file left as it was
;;;   the rebuild    the line and its count; the index whole after it, a
;;;                  broken one mended; a purged node's words gone from the
;;;                  file once it has run with every connection closed (S5)
;;;   beside another the write lock held elsewhere; the file migrated under
;;;                  the command once it is open; a file it may not write
;;;   the command    its two lines printed, standard error's with "techo: "
;;;   the source     no SQL of its own, never the two doorway procedures
;;;
;;; Each command runs on a real SQLite file the shipped migrations made.
;;; Every file is under build/test-search-rebuild/<unique>/. Everything
;;; that can raise is computed under `attempt`, and a raise comes out as a
;;; value the expectation never is.
(import (rnrs)
        (only (chezscheme) mkdir directory-list delete-directory file-directory? chmod
                           current-time time-second time-nanosecond parameterize
                           fork-thread sleep make-time)
        (rename (only (chezscheme) current-output-port current-error-port)
                (current-output-port output-param) (current-error-port error-param))
        (srfi :64)
        (chez-sqlite3)
        (techo-testing)
        (techo migrations)
        (techo db)
        (only (techo doorway) doorway-set-up doorway-tear-down run-job! make-job-shell)
        (only (techo transaction) write-start write-step read-start read-step)
        (techo store)
        (only (techo node-store) insert-node! set-node-state! purge-node! index-intact?
              search-page node-id)
        (techo search-rebuild))

(define runner (test-runner-simple))
(test-runner-current runner)

;; attempt : (-> A) -> (U A (List 'raised String))
(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

;; answers : (-> Any ...) -> (Listof Any)      a command's three values
(define (answers thunk) (call-with-values thunk list))

;;; The directory

(define (rm-tree! p)
  (cond ((file-directory? p)
         (for-each (lambda (n) (rm-tree! (string-append p "/" n)))
                   (directory-list p))
         (delete-directory p))
        ((file-exists? p) (delete-file p))))

(define (make-dir! p) (unless (file-directory? p) (mkdir p #o755)))

(define test-dir
  (let ((t (current-time)))
    (guard (e (#t #f))
      (make-dir! "build")
      (rm-tree! "build/test-search-rebuild")
      (make-dir! "build/test-search-rebuild")
      (let ((d (string-append "build/test-search-rebuild/"
                              (number->string (time-second t)) "-"
                              (number->string (time-nanosecond t)))))
        (make-dir! d)
        d))))

(define (path name) (string-append test-dir "/" name))

(define (clean! p)
  (for-each (lambda (s) (when (file-exists? (string-append p s))
                          (delete-file (string-append p s))))
            '("" "-wal" "-shm" "-journal")))

;; fresh : String -> String
;; A file the shipped migrations made, in WAL, closed cleanly, with the two
;; accounts the nodes below belong to.
(define (fresh name)
  (let ((p (path name)))
    (clean! p)
    (migrate! p migrations)
    (job-on p 'read-write
      (lambda (tx)
        (insert-account! tx acct-a "alice" "alice@example.com" "h" 1)
        (insert-account! tx acct-b "bob" "bob@example.com" "h" 1)))
    p))

;; missing : String -> String     a path with nothing there
(define (missing name)
  (let ((p (path name))) (clean! p) p))

(define (beside? p suffix) (file-exists? (string-append p suffix)))

;; files-of : String -> (List Boolean Boolean Boolean)   the file, -wal, -shm
(define (files-of p) (list (file-exists? p) (beside? p "-wal") (beside? p "-shm")))

;; read-bytes : String -> Bytevector     an empty file is an empty bytevector
(define (read-bytes p)
  (let ((bv (call-with-port (open-file-input-port p) get-bytevector-all)))
    (if (eof-object? bv) (make-bytevector 0) bv)))

(define (write-bytes! p bv)
  (when (file-exists? p) (delete-file p))
  (call-with-port (open-file-output-port p) (lambda (o) (put-bytevector o bv))))

;; plain : String -> Database     chez-sqlite3 alone: creates, never waits
(define (plain p) (open-database p '((busy-timeout . 0))))

(define (with-db db proc)
  (dynamic-wind (lambda () #f) (lambda () (proc db))
                (lambda () (guard (e (#t #f)) (close-database! db)))))

;; behind-with-leftover : String -> String
;; A file at version 1 of the shipped migrations whose writer never
;; checkpointed: the version is only in a leftover -wal (as test-users.sps
;; makes it).
(define (behind-with-leftover name)
  (let ((src (path (string-append "src-" name))) (dst (path name)))
    (clean! src) (clean! dst)
    (with-db (plain src)
      (lambda (db)
        (query-row db "PRAGMA journal_mode = wal")
        (execute! db "PRAGMA wal_autocheckpoint = 0")
        (for-each (lambda (s) (execute! db s)) (caddr (assv 1 migrations)))
        (execute! db "PRAGMA user_version = 1")
        (write-bytes! dst (read-bytes src))
        (write-bytes! (string-append dst "-wal") (read-bytes (string-append src "-wal")))))
    dst))

;; job-on : String Symbol (Tx -> A) -> A
;; MODE 'read-write runs a write job, 'read-only a read job, on a
;; connection of their own, closed after.
(define (job-on p mode job)
  (let ((b (doorway-set-up p mode migrations))
        (latest (latest-version migrations)))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (if (eq? mode 'read-write)
            (let-values (((s c) (write-start latest)))
              (run-job! write-step s (make-job-shell b) job))
            (let-values (((s c) (read-start latest)))
              (run-job! read-step s (make-job-shell b) job))))
      (lambda () (doorway-tear-down b)))))

;;; The nodes

(define acct-a (make-bytevector 16 #xA1))
(define acct-b (make-bytevector 16 #xB2))
(define (nid n) (let ((v (make-bytevector 16 0))) (bytevector-u8-set! v 15 n) v))

;; hex-of : Bytevector -> String     lower case, as the index holds an owner
(define (hex-of bv)
  (apply string-append
         (map (lambda (b) (string-append (if (< b 16) "0" "") (string-downcase (number->string b 16))))
              (bytevector->u8-list bv))))

;; found : String Bytevector String -> (Listof Natural)
;; The last byte of each id of OWNER's active nodes the one word WORD
;; finds, newest made first, read in a read job of its own.
(define (found p owner word)
  (job-on p 'read-only
    (lambda (tx)
      (map (lambda (row) (bytevector-u8-ref (node-id (car row)) 15))
           (search-page tx owner
                        (string-append "owner : \"" (hex-of owner) "\" AND {title body tags props} : (\""
                                       word "\")")
                        "active" #f 'any '() #f 51)))))

;; three! : String -> Void     A's nodes 1 and 2, B's 3, each with a word of its own
(define (three! p)
  (job-on p 'read-write
    (lambda (tx)
      (insert-node! tx (nid 1) acct-a "note" "t" "zqone" "text/plain" "{}" #f '() 10)
      (insert-node! tx (nid 2) acct-a "note" "t" "zqtwo" "text/plain" "{}" #f '("zqtag") 10)
      (insert-node! tx (nid 3) acct-b "note" "t" "zqthree" "text/plain" "{}" #f '() 10))))

;; intact? : String -> (U #t (List 'raised String))     the index's check, in a write job
(define (intact? p) (attempt (lambda () (job-on p 'read-write index-intact?))))

;; file-holds? : String String -> Boolean
;; Whether the bytes of TEXT are in P or its -wal.
(define (file-holds? p text)
  (let ((needle (string->utf8 text)))
    (exists (lambda (f)
              (and (file-exists? f)
                   (let* ((hay (read-bytes f))
                          (n (bytevector-length needle))
                          (h (bytevector-length hay)))
                     (let loop ((i 0))
                       (cond ((> (+ i n) h) #f)
                             ((let same ((j 0))
                                (or (= j n)
                                    (and (= (bytevector-u8-ref hay (+ i j)) (bytevector-u8-ref needle j))
                                         (same (+ j 1)))))
                              #t)
                             (else (loop (+ i 1))))))))
            (list p (string-append p "-wal")))))

(define (count-nodes p)
  (with-db (plain p)
    (lambda (db) (vector-ref (query-row db "SELECT count(*) FROM nodes") 0))))

(test-begin "search-rebuild")

;;; The file: check-db's own line, nothing opened read-write

(test-equal "a missing file: check-db's line, status 1; no file made"
  (list (list 1 '() '("the database file is missing: run `techo migrate`")) '(#f #f #f))
  (attempt
   (lambda ()
     (let ((q (missing "gone.db")))
       (list (answers (lambda () (search-rebuild! q migrations))) (files-of q))))))

(test-equal "a file that needs techo migrate: check-db's line, status 1; the main file byte for byte the same"
  (list (list 1 '() '("the database is behind this binary: run `techo migrate`")) #t)
  (attempt
   (lambda ()
     (let* ((p (behind-with-leftover "behind.db"))
            (before (read-bytes p)))
       (list (answers (lambda () (search-rebuild! p migrations)))
             (bytevector=? before (read-bytes p)))))))

(test-equal "an empty file and another program's file: check-db's lines, status 1; neither changed"
  (list (list 1 '() '("the database is empty: run `techo migrate`")) #t
        (list 1 '() '("not Techo's database")) #t)
  (attempt
   (lambda ()
     (let ((e (path "empty.db")) (f (path "foreign.db")))
       (clean! e) (clean! f)
       (write-bytes! e (make-bytevector 0))
       (with-db (plain f) (lambda (db) (execute! db "CREATE TABLE t (x)")))
       (let ((e-before (read-bytes e)) (f-before (read-bytes f)))
         (let* ((a (answers (lambda () (search-rebuild! e migrations))))
                (a-same (bytevector=? e-before (read-bytes e)))
                (b (answers (lambda () (search-rebuild! f migrations))))
                (b-same (bytevector=? f-before (read-bytes f))))
           (list a a-same b b-same)))))))

;;; The rebuild

(test-equal "a rebuild: status 0 and one line with the count of nodes it indexed, every account's; each node still found by its own words; the index whole"
  (list (list 0 '("the search index is rebuilt: 3 nodes") '()) '(1) '(2) '(2) '(3) '() #t)
  (attempt
   (lambda ()
     (let ((p (fresh "three.db")))
       (three! p)
       (let ((r (answers (lambda () (search-rebuild! p migrations)))))
         (list r (found p acct-a "zqone") (found p acct-a "zqtwo") (found p acct-a "zqtag")
               (found p acct-b "zqthree") (found p acct-b "zqone") (intact? p)))))))

(test-equal "a rebuild counts as it reads: no node is \"0 nodes\", one is \"1 node\"; a purged node is none"
  (list (list 0 '("the search index is rebuilt: 0 nodes") '())
        (list 0 '("the search index is rebuilt: 1 node") '()))
  (attempt
   (lambda ()
     (let ((p (fresh "count.db")))
       (let ((none (answers (lambda () (search-rebuild! p migrations)))))
         (job-on p 'read-write
           (lambda (tx)
             (insert-node! tx (nid 1) acct-a "note" "t" "zqone" "text/plain" "{}" #f '() 10)
             (insert-node! tx (nid 2) acct-a "note" "t" "zqtwo" "text/plain" "{}" #f '() 10)
             (set-node-state! tx (nid 2) acct-a 1 "trashed" "trash" 20)
             (purge-node! tx (nid 2) acct-a 2 30)))
         (list none (answers (lambda () (search-rebuild! p migrations)))))))))

(test-equal "a rebuild mends an index a row written straight in has broken: the check fails before, passes after, and the new tag is found (B3)"
  (list #t (list 0 '("the search index is rebuilt: 3 nodes") '()) #t '(1))
  (attempt
   (lambda ()
     (let ((p (fresh "mend.db")))
       (three! p)
       (with-db (open-techo-db p 'read-write)
         (lambda (db)
           (execute! db "INSERT INTO node_tags(owner, tag, node) VALUES (?, 'zqstraight', ?)" acct-a (nid 1))))
       (let* ((broken (pair? (intact? p)))
              (r (answers (lambda () (search-rebuild! p migrations)))))
         (list broken r (intact? p) (found p acct-a "zqstraight")))))))

;; A purged node's words leave the file at a rebuild with every connection
;; closed (S5, R3, H5), through the command's own connection. The store's
;; suite holds the same through a test doorway. Terms are stored by
;; prefix, so the word is looked for without its first letter.
(test-equal "a purged node's word: in the file after the purge, every connection closed; gone from it after the command's rebuild, every connection closed again (S5)"
  (list '() #t (list 0 '("the search index is rebuilt: 1 node") '()) #f)
  (attempt
   (lambda ()
     (let ((p (fresh "s5.db")))
       (job-on p 'read-write
         (lambda (tx)
           (insert-node! tx (nid 1) acct-a "note" "t" "vexpurgedword" "text/plain" "{}" #f '() 10)
           (insert-node! tx (nid 2) acct-a "note" "t" "kept" "text/plain" "{}" #f '() 10)
           (set-node-state! tx (nid 1) acct-a 1 "trashed" "trash" 20)))
       (job-on p 'read-write (lambda (tx) (purge-node! tx (nid 1) acct-a 2 30)))
       (let* ((searched (found p acct-a "vexpurgedword"))
              (before (file-holds? p "expurgedword"))
              (r (answers (lambda () (search-rebuild! p migrations)))))
         (list searched before r (file-holds? p "expurgedword")))))))

;;; Beside another connection (H5)

(test-equal "a rebuild while another connection holds the write lock: the busy line after the busy timeout, status 1; nothing changes"
  (list (list 1 '() '("the database is busy: another program holds it")) 3)
  (attempt
   (lambda ()
     (let ((p (fresh "busy.db")))
       (three! p)
       (let ((r (with-db (open-techo-db p 'read-write 0)
                  (lambda (other)
                    (execute! other "BEGIN IMMEDIATE")
                    (let ((r (answers (lambda () (search-rebuild! p migrations)))))
                      (execute! other "ROLLBACK")
                      r)))))
         (list r (count-nodes p)))))))

;; holding-then-moving! : String Natural -> (-> Boolean)
;; On a thread of its own: P's write lock taken, the version set to
;; VERSION inside that transaction, held a while, then committed. Answers
;; once the lock is held; the thunk it answers says whether the thread
;; has finished.
(define (holding-then-moving! p version)
  (let ((held (vector #f)) (done (vector #f)))
    (fork-thread
     (lambda ()
       (guard (e (#t (vector-set! held 0 #t) (vector-set! done 0 #t)))
         (with-db (plain p)
           (lambda (db)
             (execute! db "BEGIN IMMEDIATE")
             (execute! db (string-append "PRAGMA user_version = " (number->string version)))
             (vector-set! held 0 #t)
             (sleep (make-time 'time-duration 0 1))
             (execute! db "COMMIT")))
         (vector-set! done 0 #t))))
    (let wait ((n 0))
      (unless (or (vector-ref held 0) (> n 500))
        (sleep (make-time 'time-duration 10000000 0))
        (wait (+ n 1))))
    (lambda () (vector-ref done 0))))

(test-equal "a file migrated under the command once it is open (another connection holds the lock and moves the version, and the command waits for it): the moved line, status 1"
  (list (list 1 '() (list (string-append
                           "the database changed under this command: it is at version "
                           (number->string (+ 1 (latest-version migrations)))
                           " and this binary expects "
                           (number->string (latest-version migrations)))))
        #t)
  (attempt
   (lambda ()
     (let ((p (fresh "moved.db")))
       (three! p)
       (let* ((done? (holding-then-moving! p (+ 1 (latest-version migrations))))
              (r (answers (lambda () (search-rebuild! p migrations)))))
         (let wait ((n 0))
           (unless (or (done?) (> n 500))
             (sleep (make-time 'time-duration 10000000 0))
             (wait (+ n 1))))
         (list r (done?)))))))

(test-equal "a file the command may not write: the permissions line, status 1"
  (list 1 '() '("cannot write the database file: check its permissions"))
  (attempt
   (lambda ()
     (let ((p (fresh "readonly.db")))
       (chmod p #o444)
       (dynamic-wind
         (lambda () #f)
         (lambda () (answers (lambda () (search-rebuild! p migrations))))
         (lambda () (chmod p #o644)))))))

;;; The command: the lines printed

;; with-output : (-> A) -> (List A String String)
;; THUNK with standard output and error written to strings: its value and
;; what it wrote on each.
(define (with-output thunk)
  (let-values (((out out-text) (open-string-output-port))
               ((err err-text) (open-string-output-port)))
    (let ((v (parameterize ((output-param out) (error-param err)) (thunk))))
      (list v (out-text) (err-text)))))

(test-equal "the command prints its line on standard output and answers 0; a refusal's on standard error, after \"techo: \", and answers 1"
  (list (list 0 "the search index is rebuilt: 3 nodes\n" "")
        (list 1 "" "techo: the database file is missing: run `techo migrate`\n"))
  (attempt
   (lambda ()
     (let ((p (fresh "cmd.db")))
       (three! p)
       (list (with-output (lambda () (search-rebuild-command! p migrations)))
             (with-output (lambda () (search-rebuild-command! (missing "cmd-gone.db") migrations))))))))

;;; The source

(define source
  (guard (e (#t #f)) (call-with-input-file "src/techo/search-rebuild.sls" get-string-all)))

;; contains? : String String -> Boolean
(define (contains? s word)
  (let ((n (string-length s)) (k (string-length word)))
    (let loop ((i 0))
      (cond ((> (+ i k) n) #f)
            ((string=? (substring s i (+ i k)) word) #t)
            (else (loop (+ i 1)))))))

(test-equal "the source: read; it sets up the doorway, never names either doorway procedure, and holds no SQL: the store's statements are the command's (the constraints)"
  '(#t #t #f #f #f #f #f #f)
  (attempt (lambda ()
             (list (string? source)
                   (contains? source "doorway-set-up")
                   (contains? source (string-append "db-" "read"))
                   (contains? source (string-append "db-" "write"))
                   (contains? source "INSERT")
                   (contains? source "SELECT")
                   (contains? source "nodes_fts")
                   (contains? source "execute!")))))

(test-equal "the source: (techo doorway) is imported with only"
  '(only)
  (attempt
   (lambda ()
     (let* ((lib (call-with-input-file "src/techo/search-rebuild.sls" read))
            (imports (cdr (assq 'import (cddr lib)))))
       (fold-right (lambda (spec acc)
                     (cond ((equal? spec '(techo doorway)) (cons 'plain acc))
                           ((and (pair? spec) (pair? (cdr spec))
                                 (equal? (cadr spec) '(techo doorway)))
                            (cons (car spec) acc))
                           (else acc)))
                   '() imports)))))

(test-equal "the source: of the store it takes rebuild-index! alone"
  '((only (techo node-store) rebuild-index!))
  (attempt
   (lambda ()
     (let* ((lib (call-with-input-file "src/techo/search-rebuild.sls" read))
            (imports (cdr (assq 'import (cddr lib)))))
       (filter (lambda (spec) (and (pair? spec) (member '(techo node-store) spec))) imports)))))

(test-end "search-rebuild")

(exit (suite-exit-status runner))

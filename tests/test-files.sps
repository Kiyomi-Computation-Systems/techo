#!r6rs
;;; The files suite: (techo files), the shell's calls into libc (slice 9a;
;;; ADR-0009, amended 2026-11-30), on real files under
;;; build/test-files/<unique>/.
;;;
;;;   rename      the rename that never replaces: done; refused onto a
;;;               file, a link and a dangling link, both names left as they
;;;               were; a missing source; the fallback by link, forced
;;;   identity    a file, a hard link and a symbolic link to it are one; two
;;;               files are two; nothing; a dangling link, distinct
;;;   sync        a directory answers done; a missing one failed, as data
;;;   the rest    remove, the head of a file, a directory's names by
;;;               prefix, the process id, whether a file may be written,
;;;               a file's size
;;;   links       whether a name is a link; a link's target's real path
;;;               (the fix round's V1)
;;;   mode, owner a file's mode, owner and group; chmod and chown; the
;;;               effective user (V3)
;;;   the lock    flock(2) on a directory, shared and exclusive, in this
;;;               process and against a child's (tests/lock-child.sps);
;;;               the lock dies with the process (V2)
;;;   text        a condition's message formatted with its irritants (C)
;;;
;;; Nothing here raises on a missing file: each error is data, with
;;; errno's text. Everything is computed under `attempt`, and a raise
;;; comes out as a value the expectation never is.
(import (rnrs)
        (only (chezscheme) mkdir directory-list delete-directory file-directory? chmod
                           current-time time-second time-nanosecond system getenv
                           library-directories sleep make-time)
        (rename (only (chezscheme) file-exists?) (file-exists? chez-file-exists?))
        (srfi :64)
        (techo-testing)
        (techo files))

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

;;; The directory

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
      (rm-tree! "build/test-files")
      (make-dir! "build/test-files")
      (let ((d (string-append "build/test-files/"
                              (number->string (time-second t)) "-"
                              (number->string (time-nanosecond t)))))
        (make-dir! d)
        d))))

(define (path name) (string-append (or test-dir "no-test-dir") "/" name))

;; quote-word : String -> String     one shell word
(define (quote-word s)
  (string-append "'" (apply string-append
                            (map (lambda (c) (if (char=? c #\') "'\\''" (string c)))
                                 (string->list s)))
                 "'"))

;; write-text! : String String -> Void     a fresh file holding TEXT
(define (write-text! p text)
  (when (chez-file-exists? p #f) (delete-file p))
  (call-with-output-file p (lambda (o) (put-string o text))))

;; text-of : String -> (U String #f)     a file's text; #f when it is not there
(define (text-of p)
  (and (chez-file-exists? p #f)
       (guard (e (#t 'unreadable))
         (call-with-input-file p (lambda (i) (let ((s (get-string-all i))) (if (eof-object? s) "" s)))))))

;; symlink! : String String -> Void     NAME, a symbolic link holding TARGET
(define (symlink! target name)
  (when (chez-file-exists? name #f) (delete-file name))
  (system (string-append "ln -s " (quote-word target) " " (quote-word name))))

;; hardlink! : String String -> Void
(define (hardlink! from name)
  (when (chez-file-exists? name #f) (delete-file name))
  (system (string-append "ln " (quote-word from) " " (quote-word name))))

;; there? : String -> Boolean     something at the name, a dangling link too
(define (there? p) (chez-file-exists? p #f))

(define enoent "No such file or directory")
(define eexist "File exists")

(test-begin "files")

;;; rename-no-replace!

(test-equal "rename: onto nothing: done; the source's name is gone and the target holds its text"
  (list 'done #f "a")
  (attempt (lambda ()
             (let ((a (path "r1-a")) (b (path "r1-b")))
               (write-text! a "a")
               (when (there? b) (delete-file b))
               (let ((r (rename-no-replace! a b)))
                 (list r (there? a) (text-of b)))))))

(test-equal "rename: onto a file: refused with errno's text, both files as they were"
  (list (list 'failed eexist) "a" "b")
  (attempt (lambda ()
             (let ((a (path "r2-a")) (b (path "r2-b")))
               (write-text! a "a") (write-text! b "b")
               (let ((r (rename-no-replace! a b)))
                 (list r (text-of a) (text-of b)))))))

(test-equal "rename: onto a dangling link: refused, the link still there, the source as it was"
  (list (list 'failed eexist) #t "a")
  (attempt (lambda ()
             (let ((a (path "r3-a")) (b (path "r3-b")))
               (write-text! a "a")
               (symlink! "nowhere-at-all" b)
               (let ((r (rename-no-replace! a b)))
                 (list r (there? b) (text-of a)))))))

(test-equal "rename: onto a link to another file: refused, the other file as it was"
  (list (list 'failed eexist) "a" "o")
  (attempt (lambda ()
             (let ((a (path "r4-a")) (o (path "r4-o")) (b (path "r4-b")))
               (write-text! a "a") (write-text! o "o")
               (symlink! "r4-o" b)
               (let ((r (rename-no-replace! a b)))
                 (list r (text-of a) (text-of o)))))))

(test-equal "rename: a missing source: failed with errno's text, nothing made"
  (list (list 'failed enoent) #f)
  (attempt (lambda ()
             (let ((a (path "r5-a")) (b (path "r5-b")))
               (let ((r (rename-no-replace! a b)))
                 (list r (there? b)))))))

(test-equal "rename by link (the fallback, forced): onto nothing done; onto a file refused, both as they were; a missing source failed"
  (list (list 'done #f "a")
        (list (list 'failed eexist) "a" "b")
        (list (list 'failed enoent) #f))
  (attempt (lambda ()
             (let ((a (path "l1-a")) (b (path "l1-b")) (c (path "l1-c")) (d (path "l1-d")))
               (write-text! a "a")
               (let* ((r1 (rename-by-link! a b))
                      (one (list r1 (there? a) (text-of b))))
                 (write-text! c "a") (write-text! d "b")
                 (let* ((r2 (rename-by-link! c d))
                        (two (list r2 (text-of c) (text-of d)))
                        (r3 (rename-by-link! (path "l1-none") (path "l1-none2"))))
                   (list one two (list r3 (there? (path "l1-none2"))))))))))

(test-equal "rename by link: onto a dangling link refused, the link left"
  (list (list 'failed eexist) #t "a")
  (attempt (lambda ()
             (let ((a (path "l2-a")) (b (path "l2-b")))
               (write-text! a "a")
               (symlink! "nowhere-at-all" b)
               (let ((r (rename-by-link! a b)))
                 (list r (there? b) (text-of a)))))))

(test-equal "rename: a name holding a NUL is refused as data, before any call"
  '(failed failed)
  (attempt (lambda ()
             (list (car (rename-no-replace! (string-append (path "n") "\x0;x") (path "n2")))
                   (car (rename-by-link! (path "n") (string-append (path "n2") "\x0;x")))))))

;;; file-identity

(define (identity? x)
  (and (list? x) (= (length x) 2) (for-all (lambda (n) (and (integer? n) (exact? n) (>= n 0))) x)))

(test-equal "identity: a file is (device inode); a hard link and a symbolic link to it are the same; another file is another"
  '(#t #t #t #f)
  (attempt (lambda ()
             (let ((a (path "i-a")) (h (path "i-h")) (s (path "i-s")) (o (path "i-o")))
               (write-text! a "a") (write-text! o "a")
               (hardlink! a h) (symlink! "i-a" s)
               (let ((ia (file-identity a)))
                 (list (identity? ia) (equal? ia (file-identity h)) (equal? ia (file-identity s))
                       (equal? ia (file-identity o))))))))

(test-equal "identity: the inode is the shell's own (ls -i)"
  #t
  (attempt (lambda ()
             (let ((a (path "i-ino")) (out (path "i-ino.out")))
               (write-text! a "a")
               (system (string-append "ls -i " (quote-word a) " > " (quote-word out)))
               ;; ls -i prints "INODE NAME": the first word is the inode (both GNU and BSD)
               (let* ((text (text-of out))
                      (n (string-length text))
                      (from (let loop ((i 0)) (if (and (< i n) (char=? (string-ref text i) #\space)) (loop (+ i 1)) i)))
                      (to (let loop ((i from)) (if (and (< i n) (char-numeric? (string-ref text i))) (loop (+ i 1)) i))))
                 (equal? (string->number (substring text from to))
                         (cadr (file-identity a))))))))

(test-equal "identity: nothing there is #f; a dangling link is (dangling name), not #f"
  (list #f (list 'dangling (path "i-dangle")))
  (attempt (lambda ()
             (symlink! "nowhere-at-all" (path "i-dangle"))
             (list (file-identity (path "i-none")) (file-identity (path "i-dangle"))))))

(test-equal "identity: a directory has one; a name under a file is nothing; the empty name is nothing"
  '(#t #f #f)
  (attempt (lambda ()
             (write-text! (path "i-file") "x")
             (list (identity? (file-identity test-dir))
                   (file-identity (string-append (path "i-file") "/under"))
                   (file-identity "")))))

;;; sync-directory!

(test-equal "sync: a directory answers done, a relative and an absolute one"
  '(done done)
  (attempt (lambda () (list (sync-directory! test-dir) (sync-directory! ".")))))

(test-equal "sync: a missing directory fails with errno's text, as data"
  (list 'failed enoent)
  (attempt (lambda () (sync-directory! (path "no-such-dir")))))

;;; remove-if-present!

(test-equal "remove: a file is removed; nothing there is done; a dangling link is removed, not followed"
  (list 'done #f 'done 'done #f)
  (attempt (lambda ()
             (let ((a (path "x-a")) (d (path "x-d")))
               (write-text! a "a")
               (symlink! "nowhere-at-all" d)
               (let* ((r1 (remove-if-present! a))
                      (g1 (there? a))
                      (r2 (remove-if-present! a))
                      (r3 (remove-if-present! d)))
                 (list r1 g1 r2 r3 (there? d)))))))

(test-equal "remove: a directory is failed, as data, and stays"
  '(failed #t)
  (attempt (lambda ()
             (let ((d (path "x-dir")))
               (make-dir! d)
               (let ((r (remove-if-present! d)))
                 (list (car r) (file-directory? d)))))))

;;; read-head

(test-equal "head: the first N bytes; all of a shorter file; #f for nothing there"
  (list (string->utf8 "abc") (string->utf8 "abcdef") (make-bytevector 0) #f)
  (attempt (lambda ()
             (write-text! (path "h-a") "abcdef")
             (write-text! (path "h-e") "")
             (list (read-head (path "h-a") 3) (read-head (path "h-a") 100) (read-head (path "h-e") 10)
                   (read-head (path "h-none") 10)))))

;;; names-with-prefix

(test-equal "names: a directory's names that begin with the prefix, sorted; a missing directory failed"
  (list '("p.db.before-restore-1" "p.db.before-restore-2" "p.db.before-restore-2-shm") 'failed)
  (attempt (lambda ()
             (let ((d (path "nd")))
               (make-dir! d)
               (for-each (lambda (n) (write-text! (string-append d "/" n) "x"))
                         '("p.db" "p.db.before-restore-2" "p.db.before-restore-1" "p.db.before-restore-2-shm"
                           "q.db.before-restore-1"))
               (list (names-with-prefix d "p.db.before-restore-")
                     (car (names-with-prefix (path "nd-none") "p")))))))

;;; process-id, may-write?, file-size

(test-equal "process id: a positive integer"
  #t
  (attempt (lambda () (let ((p (process-id))) (and (integer? p) (exact? p) (> p 0))))))

(test-equal "may-write?: a file of mode 644 yes; 444 no; nothing there no"
  '(#t #f #f)
  (attempt (lambda ()
             (let ((w (path "w-w")) (r (path "w-r")))
               (write-text! w "w") (write-text! r "r")
               (chmod r #o444)
               (let ((ans (list (may-write? w) (may-write? r) (may-write? (path "w-none")))))
                 (chmod r #o644)
                 ans)))))

(test-equal "size: a file's bytes; #f for nothing there"
  '(6 0 #f)
  (attempt (lambda ()
             (write-text! (path "s-a") "abcdef")
             (write-text! (path "s-e") "")
             (list (file-size (path "s-a")) (file-size (path "s-e")) (file-size (path "s-none"))))))

;;; Links (slice 9a's fix round, V1)

;; shell-line : String -> String     the first line a shell command prints
(define (shell-line cmd)
  (let ((out (path "shell-line.out")))
    (system (string-append "( " cmd " ) > " (quote-word out) " 2>&1"))
    (let ((text (or (text-of out) "")))
      (let loop ((i 0))
        (cond ((= i (string-length text)) text)
              ((char=? (string-ref text i) #\newline) (substring text 0 i))
              (else (loop (+ i 1))))))))

;; absolute : String -> String     P from the root, as the shell's pwd -P says
(define (absolute p) (shell-line (string-append "cd " (quote-word p) " && pwd -P")))

(test-equal "symbolic-link?: a link yes, a dangling link yes; a file, a directory, nothing no"
  '(#t #t #f #f #f)
  (attempt (lambda ()
             (write-text! (path "k-file") "x")
             (symlink! "k-file" (path "k-link"))
             (symlink! "nowhere-at-all" (path "k-dangle"))
             (map symbolic-link? (list (path "k-link") (path "k-dangle") (path "k-file") test-dir
                                       (path "k-none"))))))

(test-equal "link-target: a relative link, an absolute one and a chain of two give the target's real path; a file, a dangling link, nothing give #f"
  (let ((real (string-append (absolute test-dir) "/t-real.db")))
    (list real real real #f #f #f))
  (attempt (lambda ()
             (let ((sub (path "t-sub")))
               (unless (file-directory? sub) (mkdir sub #o755))
               (write-text! (path "t-real.db") "x")
               (symlink! "../t-real.db" (string-append sub "/rel.db"))
               (symlink! (string-append (absolute test-dir) "/t-real.db") (path "t-abs.db"))
               (symlink! "t-sub/rel.db" (path "t-chain.db"))
               (symlink! "nowhere-at-all" (path "t-dangle.db"))
               (map link-target (list (string-append sub "/rel.db") (path "t-abs.db") (path "t-chain.db")
                                      (path "t-real.db") (path "t-dangle.db") (path "t-none.db")))))))

(test-equal "real-path: a directory through a link, with . and .. in it, from the root; a relative name too; nothing there #f"
  (let ((real (absolute test-dir)))
    (list (string-append real "/rp-dir") (string-append real "/rp-dir") (string-append real "/rp-dir/f") #f))
  (attempt (lambda ()
             (let ((d (path "rp-dir")))
               (make-dir! d)
               (write-text! (string-append d "/f") "x")
               (symlink! "rp-dir" (path "rp-link"))
               (list (real-path (path "rp-link"))
                     (real-path (string-append (path "rp-link") "/./../rp-dir"))
                     (real-path (string-append test-dir "/rp-link/f"))
                     (real-path (path "rp-none")))))))

;;; Mode and owner (V3)

(test-equal "file-status: mode, owner and group, as the shell's stat says; a link's are its target's; nothing and a dangling link #f"
  (list #t #t #f #f)
  (attempt (lambda ()
             (let ((f (path "m-file")))
               (write-text! f "x")
               (chmod f #o640)
               (symlink! "m-file" (path "m-link"))
               (symlink! "nowhere-at-all" (path "m-dangle"))
               (let ((st (file-status f))
                     (shell (shell-line (string-append "stat -c '%a %u %g' " (quote-word f)
                                                                      " 2>/dev/null || stat -f '%Lp %u %g' " (quote-word f)))))
                 (list (equal? (list (number->string (car st) 8) (number->string (cadr st))
                                     (number->string (caddr st)))
                               (let loop ((cs (string->list shell)) (cur '()) (acc '()))
                                 (cond ((null? cs) (reverse (cons (list->string (reverse cur)) acc)))
                                       ((char=? (car cs) #\space) (loop (cdr cs) '() (cons (list->string (reverse cur)) acc)))
                                       (else (loop (cdr cs) (cons (car cs) cur) acc)))))
                       (equal? st (file-status (path "m-link")))
                       (file-status (path "m-none")) (file-status (path "m-dangle"))))))))

(test-equal "change-mode!: 600, then 640, as file-status reads them; nothing there failed with errno's text"
  (list 'done #o600 'done #o640 (list 'failed enoent))
  (attempt (lambda ()
             (let ((f (path "c-file")))
               (write-text! f "x")
               (chmod f #o644)
               (let* ((r1 (change-mode! f #o600)) (m1 (car (file-status f)))
                      (r2 (change-mode! f #o640)) (m2 (car (file-status f))))
                 (list r1 m1 r2 m2 (change-mode! (path "c-none") #o600)))))))

(test-equal "change-owner!: to its own owner and group done; nothing there failed; to an owner this user cannot give, failed (unless root)"
  (list 'done (list 'failed enoent) #t)
  (attempt (lambda ()
             (let ((f (path "o-file")))
               (write-text! f "x")
               (let ((st (file-status f)))
                 (list (change-owner! f (cadr st) (caddr st))
                       (change-owner! (path "o-none") (cadr st) (caddr st))
                       (or (= 0 (effective-user-id))
                           (eq? 'failed (car (change-owner! f (+ 1 (cadr st)) (caddr st)))))))))))

(test-equal "effective-user-id: the shell's id -u"
  #t
  (attempt (lambda () (equal? (number->string (effective-user-id)) (shell-line "id -u")))))

;;; The directory lock (V2)

(define (lock-kind x) (cond ((directory-lock? x) 'lock) ((symbol? x) x) ((pair? x) (car x)) (else x)))

(test-equal "lock: exclusive held; a second exclusive and a shared are busy; unlocked, it can be taken again"
  '(lock busy busy lock)
  (attempt (lambda ()
             (let ((d (path "lk1")))
               (make-dir! d)
               (let* ((a (lock-directory! d 'exclusive))
                      (b (lock-directory! d 'exclusive))
                      (c (lock-directory! d 'shared)))
                 (unlock-directory! a)
                 (let ((e (lock-directory! d 'exclusive)))
                   (let ((r (map lock-kind (list a b c e))))
                     (when (directory-lock? e) (unlock-directory! e))
                     r)))))))

(test-equal "lock: two shared held at once; an exclusive beside them is busy; once both are gone it is held"
  '(lock lock busy busy lock)
  (attempt (lambda ()
             (let ((d (path "lk2")))
               (make-dir! d)
               (let* ((a (lock-directory! d 'shared))
                      (b (lock-directory! d 'shared))
                      (c (lock-directory! d 'exclusive)))
                 (unlock-directory! a)
                 (let ((c2 (lock-directory! d 'exclusive)))
                   (unlock-directory! b)
                   (let ((e (lock-directory! d 'exclusive)))
                     (let ((r (map lock-kind (list a b c c2 e))))
                       (when (directory-lock? e) (unlock-directory! e))
                       r))))))))

(test-equal "lock: a missing directory failed with errno's text, as data; unlocking twice does nothing more"
  (list (list 'failed enoent) #t)
  (attempt (lambda ()
             (let ((d (path "lk3")))
               (make-dir! d)
               (let ((a (lock-directory! d 'exclusive)))
                 (unlock-directory! a)
                 (unlock-directory! a)
                 (list (lock-directory! (path "lk-none") 'shared)
                       (let ((b (lock-directory! d 'exclusive)))
                         (and (directory-lock? b) (begin (unlock-directory! b) #t)))))))))

;; A child process: tests/lock-child.sps DIR MODE, which locks DIR, prints
;; `locked` or what it got, and sleeps until killed.
(define (chez) (let ((c (getenv "CHEZ"))) (if (and c (> (string-length c) 0)) c "scheme")))
(define (libdirs)
  (let ((ds (map car (library-directories))))
    (fold-left (lambda (acc d) (string-append acc ":" d)) (car ds) (cdr ds))))

;; with-locking-child : String Symbol (-> A) -> (List String A)
;; The child's first line once it has locked, and THUNK's value while it
;; holds the lock; the child is killed with -9 after.
(define (with-locking-child d mode thunk)
  (let ((out (string-append d ".child.out")) (pid (string-append d ".child.pid")))
    (when (there? out) (delete-file out))
    (system (string-append "( exec " (quote-word (chez)) " --libdirs " (quote-word (libdirs))
                           " --program tests/lock-child.sps " (quote-word d) " " (symbol->string mode)
                           " ) > " (quote-word out) " 2>&1 & echo $! > " (quote-word pid)))
    (let wait ((n 0))
      (when (and (< n 500) (not (let ((t (text-of out))) (and t (> (string-length t) 0)))))
        (sleep (make-time 'time-duration 20000000 0))
        (wait (+ n 1))))
    (let ((line (text-of out)) (v (thunk)))
      (system (string-append "kill -9 $(cat " (quote-word pid) ") >/dev/null 2>&1; sleep 0.2"))
      (list line v))))

(test-equal "lock: another process's exclusive lock: shared and exclusive busy here; the child killed with -9, its lock is gone"
  (list (list "locked\n" '(busy busy)) 'lock)
  (attempt (lambda ()
             (let ((d (path "lk4")))
               (make-dir! d)
               (let ((r (with-locking-child d 'exclusive
                          (lambda () (map lock-kind (list (lock-directory! d 'shared) (lock-directory! d 'exclusive)))))))
                 (let ((after (lock-directory! d 'exclusive)))
                   (let ((k (lock-kind after)))
                     (when (directory-lock? after) (unlock-directory! after))
                     (list r k))))))))

(test-equal "lock: another process's shared lock: shared held here too, exclusive busy"
  (list "locked\n" '(lock busy))
  (attempt (lambda ()
             (let ((d (path "lk5")))
               (make-dir! d)
               (with-locking-child d 'shared
                 (lambda ()
                   (let* ((a (lock-directory! d 'shared)) (b (lock-directory! d 'exclusive)))
                     (let ((r (map lock-kind (list a b))))
                       (when (directory-lock? a) (unlock-directory! a))
                       r))))))))

;;; Condition text (the fix round's C)

(test-equal "condition-text: a message is formatted with its irritants; a message with no irritants as it is; anything else displayed"
  '("failed for /x: no such file" "plain words" #t)
  (attempt (lambda ()
             (list (condition-text (condition (make-message-condition "failed for ~a: ~(~a~)")
                                              (make-irritants-condition '("/x" "No Such File"))))
                   (condition-text (make-message-condition "plain words"))
                   (string? (condition-text 'not-a-condition))))))

(test-equal "names: a missing directory's failure is one line in words, no format directive left"
  (list 'failed (string-append "cannot list " (path "nd-gone") ": failed for " (path "nd-gone")
                               ": no such file or directory"))
  (attempt (lambda () (names-with-prefix (path "nd-gone") "p"))))

(test-end "files")

(exit (suite-exit-status runner))

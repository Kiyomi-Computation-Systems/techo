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
;;;
;;; Nothing here raises on a missing file: each error is data, with
;;; errno's text. Everything is computed under `attempt`, and a raise
;;; comes out as a value the expectation never is.
(import (rnrs)
        (only (chezscheme) mkdir directory-list delete-directory file-directory? chmod
                           current-time time-second time-nanosecond system)
        (rename (only (chezscheme) file-exists?) (file-exists? chez-file-exists?))
        (srfi :64)
        (techo-testing)
        (techo files))

(define runner (test-runner-simple))
(test-runner-current runner)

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

(test-equal "identity: the inode is the shell's own (stat -c %i)"
  #t
  (attempt (lambda ()
             (let ((a (path "i-ino")) (out (path "i-ino.out")))
               (write-text! a "a")
               (system (string-append "stat -c %i " (quote-word a) " > " (quote-word out)))
               (let ((text (text-of out)))
                 (equal? (string->number (substring text 0 (- (string-length text) 1)))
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

(test-end "files")

(exit (suite-exit-status runner))

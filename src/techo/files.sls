#!r6rs
;;; (techo files): the imperative shell's calls on files that Chez does not
;;; make: a rename that never replaces, a directory's sync, a file's
;;; identity (device and inode) and the few small reads and removals the
;;; backup and restore commands need (slice 9a; ADR-0009, amended
;;; 2026-11-30, R6). Techo's only foreign procedures of its own, all into
;;; libc, which is Chez's own: no new dependency.
;;;
;;; libc is loaded by name when this library is invoked: libc.so.6 on
;;; Linux, libc.dylib on macOS, chosen by (machine-type). Each entry is
;;; looked up by foreign-entry?, never assumed: a libc without one (macOS
;;; has no renameat2) takes the other way, or answers `failed`. Linux is
;;; what CI runs and the suite tests; macOS's ways are chosen by the same
;;; runtime check and are tested by hand (ADR-0001, amended 2026-11-24).
;;;
;;; Nothing here raises for what a file system answers: every answer is
;;; data, `done` or (failed TEXT) with errno's text (strerror). A name that
;;; holds a NUL is refused before any call: C would read a shorter name.
;;; Names are passed to C as UTF-8.
;;;
;;; Chez's own `rename-file` REPLACES a file at the new name, and
;;; `file-exists?` follows a link (a dangling link is "nothing"): neither
;;; decides anything that ends in a file's final name.
(library (techo files)
  (export rename-no-replace! rename-by-link! sync-directory! file-identity
          remove-if-present! read-head names-with-prefix process-id may-write?
          file-size)
  (import (rnrs)
          (only (chezscheme) machine-type load-shared-object foreign-entry?
                foreign-procedure foreign-alloc foreign-free foreign-ref
                directory-list file-length))

  ;;; The platform and libc

  (define (suffix? s suf)
    (let ((n (string-length s)) (k (string-length suf)))
      (and (>= n k) (string=? (substring s (- n k) n) suf))))

  ;; platform : (U 'linux 'macos #f)     from (machine-type): ta6le, tarm64le, ...osx
  (define platform
    (let ((name (symbol->string (machine-type))))
      (cond ((suffix? name "le") 'linux)
            ((suffix? name "osx") 'macos)
            (else #f))))

  ;; libc-problem : (U #f String)     why libc could not be loaded, or #f
  (define libc-problem
    (case platform
      ((linux macos)
       (guard (e (#t (if (message-condition? e) (condition-message e) "libc could not be loaded")))
         (load-shared-object (if (eq? platform 'linux) "libc.so.6" "libc.dylib"))
         #f))
      (else "no libc is known for this machine type")))

  ;; entry? : String -> Boolean     NAME is in a loaded object, libc loaded
  (define (entry? name)
    (and (not libc-problem) (foreign-entry? name)))

  ;; The calls. Each is #f when its entry is missing; `foreign-procedure`
  ;; is evaluated only for an entry that is there.
  (define c-renameat2
    (and (entry? "renameat2")
         (foreign-procedure "renameat2" (int utf-8 int utf-8 unsigned-int) int)))
  (define c-link (and (entry? "link") (foreign-procedure "link" (utf-8 utf-8) int)))
  (define c-unlink (and (entry? "unlink") (foreign-procedure "unlink" (utf-8) int)))
  (define c-open (and (entry? "open") (foreign-procedure "open" (utf-8 int) int)))
  (define c-fsync (and (entry? "fsync") (foreign-procedure "fsync" (int) int)))
  (define c-close (and (entry? "close") (foreign-procedure "close" (int) int)))
  (define c-access (and (entry? "access") (foreign-procedure "access" (utf-8 int) int)))
  (define c-getpid (and (entry? "getpid") (foreign-procedure "getpid" () int)))
  (define c-strerror (and (entry? "strerror") (foreign-procedure "strerror" (int) utf-8)))
  ;; macOS on x86_64 names the stat of 64-bit inodes with a suffix.
  (define c-stat
    (cond ((entry? "stat$INODE64") (foreign-procedure "stat$INODE64" (utf-8 uptr) int))
          ((entry? "stat") (foreign-procedure "stat" (utf-8 uptr) int))
          (else #f)))
  (define c-lstat
    (cond ((entry? "lstat$INODE64") (foreign-procedure "lstat$INODE64" (utf-8 uptr) int))
          ((entry? "lstat") (foreign-procedure "lstat" (utf-8 uptr) int))
          (else #f)))
  (define c-errno-location
    (cond ((entry? "__errno_location") (foreign-procedure "__errno_location" () uptr))
          ((entry? "__error") (foreign-procedure "__error" () uptr))
          (else #f)))

  ;; errno : -> Integer     read at once after the call that failed
  (define (errno)
    (if c-errno-location (foreign-ref 'int (c-errno-location) 0) -1))

  ;; error-text : Integer -> String
  (define (error-text n)
    (if (and c-strerror (>= n 0)) (c-strerror n) (string-append "error " (number->string n))))

  ;; The errno values that decide something. ENOENT, ENOTDIR, EEXIST and
  ;; EINVAL are the same on both; ENOSYS and ELOOP are not.
  (define ENOENT 2)
  (define ENOTDIR 20)
  (define EINVAL 22)
  (define ENOSYS (if (eq? platform 'macos) 78 38))
  (define ELOOP (if (eq? platform 'macos) 62 40))
  (define AT_FDCWD (if (eq? platform 'macos) -2 -100))
  (define RENAME_NOREPLACE 1)
  (define O_RDONLY 0)
  (define W_OK 2)

  ;; failed : Integer -> (List 'failed String)
  (define (failed n) (list 'failed (error-text n)))

  ;; missing-call : String -> (List 'failed String)
  (define (missing-call name)
    (list 'failed (or libc-problem (string-append "this libc has no " name))))

  ;; nul? : String -> Boolean     a name C would read shorter
  (define (nul? s)
    (exists (lambda (c) (char=? c #\x0)) (string->list s)))

  (define nul-answer '(failed "a name holds a NUL character"))

  ;;; Renames

  ;; rename-no-replace! : String String -> (U 'done (List 'failed String))
  ;; FROM gets the name TO, only when nothing is at TO: a file, a directory,
  ;; a link, a dangling link all refuse it, EEXIST's text, both names left
  ;; as they were. renameat2 with RENAME_NOREPLACE; where this libc has no
  ;; renameat2, or the file system answers EINVAL or ENOSYS to the flag,
  ;; rename-by-link!.
  (define (rename-no-replace! from to)
    (cond ((or (nul? from) (nul? to)) nul-answer)
          ((not c-renameat2) (rename-by-link! from to))
          (else
           (let ((rc (c-renameat2 AT_FDCWD from AT_FDCWD to RENAME_NOREPLACE)))
             (if (= rc 0)
                 'done
                 (let ((n (errno)))
                   (if (or (= n EINVAL) (= n ENOSYS))
                       (rename-by-link! from to)
                       (failed n))))))))

  ;; rename-by-link! : String String -> (U 'done (List 'failed String))
  ;; The same by link(2), which never replaces, then unlink(2) of FROM.
  ;; When FROM cannot be unlinked, TO is unlinked again and the unlink's
  ;; error answered: both names as they were. Not one step: a crash
  ;; between the two leaves both names on one file.
  (define (rename-by-link! from to)
    (cond ((or (nul? from) (nul? to)) nul-answer)
          ((not (and c-link c-unlink)) (missing-call "link"))
          ((not (= 0 (c-link from to))) (failed (errno)))
          ((= 0 (c-unlink from)) 'done)
          (else
           (let ((n (errno)))
             (c-unlink to)
             (failed n)))))

  ;;; Sync

  ;; sync-directory! : String -> (U 'done (List 'failed String))
  ;; Open DIR, fsync it, close it: a name made or moved in it survives a
  ;; power cut once this answers done.
  (define (sync-directory! dir)
    (cond ((nul? dir) nul-answer)
          ((not (and c-open c-fsync c-close)) (missing-call "fsync"))
          (else
           (let ((fd (c-open dir O_RDONLY)))
             (if (< fd 0)
                 (failed (errno))
                 (let ((rc (c-fsync fd)))
                   (let ((n (if (= rc 0) 0 (errno))))
                     (c-close fd)
                     (if (= rc 0) 'done (failed n)))))))))

  ;;; Identity

  ;; stat-buffer-size : Natural     more than struct stat on any platform here
  (define stat-buffer-size 512)

  ;; read-identity : Uptr -> (List Natural Natural)
  ;; st_dev and st_ino of a struct stat: st_ino is at 8 on Linux (x86_64,
  ;; aarch64) and macOS; st_dev is at 0, 64 bits on Linux, 32 on macOS.
  (define (read-identity buf)
    (list (if (eq? platform 'macos)
              (bitwise-and (foreign-ref 'integer-32 buf 0) #xFFFFFFFF)
              (foreign-ref 'unsigned-64 buf 0))
          (foreign-ref 'unsigned-64 buf 8)))

  ;; file-identity : String -> (U #f (List Natural Natural) (List 'dangling String)
  ;;                              (List 'failed String))
  ;; #f when lstat finds nothing at P (ENOENT, ENOTDIR); else (device
  ;; inode) by stat, which follows links, so a file and every link to it
  ;; are equal?; (dangling P) for a link to nothing (stat answers ENOENT,
  ;; ENOTDIR or ELOOP); (failed TEXT) for any other error.
  (define (file-identity p)
    (cond ((nul? p) nul-answer)
          ((not (and c-lstat c-stat)) (missing-call "stat"))
          (else
           (let ((buf (foreign-alloc stat-buffer-size)))
             (dynamic-wind
               (lambda () #f)
               (lambda ()
                 (if (not (= 0 (c-lstat p buf)))
                     (let ((n (errno)))
                       (if (or (= n ENOENT) (= n ENOTDIR)) #f (failed n)))
                     (if (= 0 (c-stat p buf))
                         (read-identity buf)
                         (let ((n (errno)))
                           (if (or (= n ENOENT) (= n ENOTDIR) (= n ELOOP))
                               (list 'dangling p)
                               (failed n))))))
               (lambda () (foreign-free buf)))))))

  ;;; Removing, reading, listing

  ;; remove-if-present! : String -> (U 'done (List 'failed String))
  ;; unlink(2): a file or a link (never what it points to) is removed;
  ;; nothing there is done; a directory is failed.
  (define (remove-if-present! p)
    (cond ((nul? p) nul-answer)
          ((not c-unlink) (missing-call "unlink"))
          ((= 0 (c-unlink p)) 'done)
          (else (let ((n (errno))) (if (= n ENOENT) 'done (failed n))))))

  ;; read-head : String Natural -> (U Bytevector #f)
  ;; The first N bytes of P, fewer when it is shorter; #f when it cannot be
  ;; read. Follows a link.
  (define (read-head p n)
    (guard (e (#t #f))
      (call-with-port (open-file-input-port p)
        (lambda (port)
          (let ((bv (get-bytevector-n port n)))
            (if (eof-object? bv) (make-bytevector 0) bv))))))

  ;; names-with-prefix : String String -> (U (Listof String) (List 'failed String))
  ;; The names in DIR that begin with PREFIX, sorted; (failed TEXT) when DIR
  ;; cannot be listed.
  (define (names-with-prefix dir prefix)
    (guard (e (#t (list 'failed (string-append "cannot list " dir
                                               (if (message-condition? e)
                                                   (string-append ": " (condition-message e))
                                                   "")))))
      (list-sort string<?
                 (filter (lambda (name)
                           (and (>= (string-length name) (string-length prefix))
                                (string=? (substring name 0 (string-length prefix)) prefix)))
                         (directory-list dir)))))

  ;; process-id : -> Natural
  (define (process-id) (if c-getpid (c-getpid) 0))

  ;; may-write? : String -> Boolean
  ;; access(2) with W_OK: this process may write P. #f for nothing there.
  (define (may-write? p)
    (and (not (nul? p)) c-access (= 0 (c-access p W_OK))))

  ;; file-size : String -> (U Natural #f)     P's bytes; #f when it cannot be read
  (define (file-size p)
    (guard (e (#t #f))
      (call-with-port (open-file-input-port p) file-length)))
)

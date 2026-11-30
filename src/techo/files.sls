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
;;;
;;; The fix round of slice 9a's build review added (each decided by the
;;; owner, 2026-11-30):
;;;   V1  symbolic-link?, real-path and link-target (realpath(3)): `techo
;;;       restore` works beside a link's target, every command locks the
;;;       target's directory, and `techo backup` compares PATH with the
;;;       database's side files' names (B) by their real directories.
;;;   V2  lock-directory!: flock(2) on a directory, opened read-only. No
;;;       file is made, so there is nothing to clean up, and the lock dies
;;;       with the process (or with unlock-directory!). flock's locks
;;;       belong to the open file description: closing another descriptor
;;;       of the same directory, as directory-list or sync-directory! do,
;;;       leaves it held. (POSIX record locks, which SQLite takes on the
;;;       database, are the other way: closing ANY descriptor of a file
;;;       drops every one this process holds on it. Nothing here may open
;;;       the live file while restore holds it: traps.md.) The descriptor
;;;       is close-on-exec, so a child that `system` starts does not keep
;;;       the lock after the parent is gone.
;;;   V3  file-status (mode, owner, group by stat), change-mode! (chmod),
;;;       change-owner! (chown), effective-user-id (geteuid).
;;;   C   condition-text: a condition's message formatted with its
;;;       irritants, where names-with-prefix and the libc load printed the
;;;       message's ~a raw.
;;;
;;; struct stat's layout differs by machine. st_dev and st_ino are at 0 and
;;; 8 everywhere here (read-identity); st_mode, st_uid and st_gid are at 24,
;;; 28 and 32 on x86_64 Linux (ta6le), 16, 24 and 28 on aarch64 Linux
;;; (tarm64le), 4 (16 bits), 16 and 20 on macOS (64-bit inodes). On any
;;; other machine type file-status answers `failed`, never a guess; the
;;; suite compares its answer with the shell's `stat` on the machine it runs.
(library (techo files)
  (export rename-no-replace! rename-by-link! sync-directory! file-identity
          remove-if-present! read-head names-with-prefix process-id may-write?
          file-size symbolic-link? real-path link-target file-status change-mode! change-owner!
          effective-user-id lock-directory! unlock-directory! directory-lock?
          condition-text)
  (import (rnrs)
          (only (chezscheme) machine-type load-shared-object foreign-entry?
                foreign-procedure foreign-alloc foreign-free foreign-ref
                directory-list file-length display-condition format))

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

  ;; condition-text : Any -> String
  ;; A condition's message formatted with its irritants, as Chez's own
  ;; conditions mean it ("failed for ~a: ~(~a~)" and the path and the
  ;; error); a message with no irritants as it is; anything else as Chez
  ;; displays it. Never raises.
  (define (condition-text e)
    (guard (e2 (#t "an error that could not be put in words"))
      (cond ((and (message-condition? e) (irritants-condition? e)
                  (guard (e3 (#t #f))
                    (apply format #f (condition-message e) (condition-irritants e)))))
            ((message-condition? e) (condition-message e))
            (else (call-with-string-output-port
                   (lambda (p) (if (condition? e) (display-condition e p) (write e p))))))))

  ;; libc-problem : (U #f String)     why libc could not be loaded, or #f
  (define libc-problem
    (case platform
      ((linux macos)
       (guard (e (#t (condition-text e)))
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
  (define c-realpath (and (entry? "realpath") (foreign-procedure "realpath" (utf-8 uptr) uptr)))
  (define c-free (and (entry? "free") (foreign-procedure "free" (uptr) void)))
  (define c-flock (and (entry? "flock") (foreign-procedure "flock" (int int) int)))
  (define c-chmod (and (entry? "chmod") (foreign-procedure "chmod" (utf-8 unsigned-int) int)))
  (define c-chown (and (entry? "chown") (foreign-procedure "chown" (utf-8 unsigned-int unsigned-int) int)))
  (define c-geteuid (and (entry? "geteuid") (foreign-procedure "geteuid" () unsigned-int)))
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
  (define O_CLOEXEC (if (eq? platform 'macos) #x1000000 #x80000))
  (define W_OK 2)
  ;; flock(2): the same numbers on both. EWOULDBLOCK is EAGAIN on Linux.
  (define LOCK_SH 1)
  (define LOCK_EX 2)
  (define LOCK_NB 4)
  (define EWOULDBLOCK (if (eq? platform 'macos) 35 11))
  ;; The errors that say this file system cannot lock: ENOLCK, and
  ;; ENOTSUP/EOPNOTSUPP (one number on Linux, two on macOS); EINVAL is
  ;; above.
  (define ENOLCK (if (eq? platform 'macos) 77 37))
  (define NOT-SUPPORTED (if (eq? platform 'macos) '(45 102) '(95)))
  (define S_IFMT #o170000)
  (define S_IFLNK #o120000)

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

  ;; with-stat : (Uptr String -> Integer) String (Uptr -> A) (Integer -> B) -> (U A B)
  ;; CALL (stat or lstat) on P into a buffer of its own: ON-STAT with the
  ;; buffer when it answers 0, else ON-ERROR with errno. The buffer is freed.
  (define (with-stat call p on-stat on-error)
    (let ((buf (foreign-alloc stat-buffer-size)))
      (dynamic-wind
        (lambda () #f)
        (lambda () (if (= 0 (call p buf)) (on-stat buf) (on-error (errno))))
        (lambda () (foreign-free buf)))))

  ;; stat-layout : (U #f (List Symbol Natural Natural Natural))
  ;; The type and offset of st_mode, and the offsets of st_uid and st_gid,
  ;; on this machine; #f where they are not known.
  (define stat-layout
    (let ((name (symbol->string (machine-type))))
      (cond ((eq? platform 'macos) '(unsigned-16 4 16 20))
            ((member name '("ta6le" "a6le")) '(unsigned-32 24 28 32))
            ((member name '("tarm64le" "arm64le")) '(unsigned-32 16 24 28))
            (else #f))))

  (define (read-mode buf) (foreign-ref (car stat-layout) buf (cadr stat-layout)))

  ;; symbolic-link? : String -> Boolean
  ;; lstat says P is a symbolic link, a dangling one too. #f for anything
  ;; else, nothing there, and where this machine's struct stat is not known.
  (define (symbolic-link? p)
    (and (not (nul? p)) c-lstat stat-layout
         (with-stat c-lstat p
                    (lambda (buf) (= S_IFLNK (bitwise-and (read-mode buf) S_IFMT)))
                    (lambda (n) #f))))

  ;; c-string : Uptr -> String     the NUL-ended UTF-8 bytes at ADDR
  (define (c-string addr)
    (let loop ((i 0) (acc '()))
      (let ((b (foreign-ref 'unsigned-8 addr i)))
        (if (= b 0)
            (utf8->string (u8-list->bytevector (reverse acc)))
            (loop (+ i 1) (cons b acc))))))

  ;; real-path : String -> (U String #f)
  ;; realpath(3): P from the root, every link on the way followed, no "."
  ;; or ".." left; #f when it cannot be resolved (nothing there, a link to
  ;; nothing, a part that is not a directory).
  (define (real-path p)
    (and (not (nul? p)) c-realpath c-free
         (let ((addr (c-realpath p 0)))
           (and (not (= addr 0))
                (let ((s (c-string addr)))
                  (c-free addr)
                  s)))))

  ;; link-target : String -> (U String #f)
  ;; When P is a symbolic link to something, the real path of what it
  ;; leads to, every link on the way followed (realpath(3)); else #f: P is
  ;; no link, is a link to nothing, or the path cannot be resolved.
  (define (link-target p)
    (and (symbolic-link? p) (real-path p)))

  ;; file-status : String -> (U #f (List Natural Natural Natural) (List 'failed String))
  ;; P's permission bits (st_mode masked with #o7777: no type bits), owner
  ;; and group, by stat, which follows links: (mode uid gid). #f when
  ;; nothing is there, a dangling link too (ENOENT, ENOTDIR, ELOOP);
  ;; (failed TEXT) for any other error, or where this machine's struct
  ;; stat is not known.
  (define (file-status p)
    (cond ((nul? p) nul-answer)
          ((not c-stat) (missing-call "stat"))
          ((not stat-layout) (list 'failed "this machine's struct stat is not known"))
          (else
           (with-stat c-stat p
                      (lambda (buf)
                        (list (bitwise-and (read-mode buf) #o7777)
                              (foreign-ref 'unsigned-32 buf (caddr stat-layout))
                              (foreign-ref 'unsigned-32 buf (cadddr stat-layout))))
                      (lambda (n) (if (or (= n ENOENT) (= n ENOTDIR) (= n ELOOP)) #f (failed n)))))))

  ;; change-mode! : String Natural -> (U 'done (List 'failed String))
  ;; chmod(2): P's mode becomes MODE's permission bits (MODE masked with
  ;; #o7777). Follows a link.
  (define (change-mode! p mode)
    (cond ((nul? p) nul-answer)
          ((not c-chmod) (missing-call "chmod"))
          ((= 0 (c-chmod p (bitwise-and mode #o7777))) 'done)
          (else (failed (errno)))))

  ;; change-owner! : String Natural Natural -> (U 'done (List 'failed String))
  ;; chown(2): P's owner and group become UID and GID. Follows a link. Only
  ;; root may give a file another owner.
  (define (change-owner! p uid gid)
    (cond ((nul? p) nul-answer)
          ((not c-chown) (missing-call "chown"))
          ((= 0 (c-chown p uid gid)) 'done)
          (else (failed (errno)))))

  ;; effective-user-id : -> Natural     geteuid(2)
  (define (effective-user-id) (if c-geteuid (c-geteuid) 0))

  ;;; The directory lock

  ;; Lock : a descriptor of the directory, open until unlock-directory!
  (define-record-type (directory-lock make-directory-lock directory-lock?)
    (fields fd (mutable open?)))

  ;; lock-directory! : String (U 'shared 'exclusive) -> (U Lock 'busy 'unsupported (List 'failed String))
  ;; flock(2) on DIR, opened read-only and close-on-exec, without waiting
  ;; (LOCK_NB). Shared locks are held together; an exclusive one is held
  ;; alone. 'busy when another holds it the other way (EWOULDBLOCK);
  ;; 'unsupported when the file system answers ENOLCK, ENOTSUP/EOPNOTSUPP or
  ;; EINVAL; (failed TEXT) when DIR cannot be opened, or any other error.
  ;; Only 'busy and the Lock leave anything held: every other answer has
  ;; closed what it opened. The lock lasts until unlock-directory!, or the
  ;; process's end.
  (define (lock-directory! dir mode)
    (cond ((nul? dir) nul-answer)
          ((not (and c-open c-close c-flock)) (missing-call "flock"))
          (else
           (let ((fd (c-open dir (bitwise-ior O_RDONLY O_CLOEXEC))))
             (if (< fd 0)
                 (failed (errno))
                 (let ((rc (c-flock fd (bitwise-ior (if (eq? mode 'exclusive) LOCK_EX LOCK_SH) LOCK_NB))))
                   (if (= rc 0)
                       (make-directory-lock fd #t)
                       (let ((n (errno)))
                         (c-close fd)
                         (cond ((= n EWOULDBLOCK) 'busy)
                               ((or (= n ENOLCK) (= n EINVAL) (memv n NOT-SUPPORTED)) 'unsupported)
                               (else (failed n)))))))))))

  ;; unlock-directory! : Lock -> Void
  ;; Closes the lock's descriptor, which ends the lock. A second call does
  ;; nothing.
  (define (unlock-directory! lock)
    (when (directory-lock-open? lock)
      (directory-lock-open?-set! lock #f)
      (when c-close (c-close (directory-lock-fd lock)))))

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
    (guard (e (#t (list 'failed (string-append "cannot list " dir ": " (condition-text e)))))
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

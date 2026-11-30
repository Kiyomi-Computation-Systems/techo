#!r6rs
;;; (techo restore-steps): `techo restore FILE` as a table and its pure step
;;; (slice 9a; ADR-0007, ADR-0009 and ADR-0012, amended 2026-11-30; the
;;; fix round after the build review: V1 to V3 as the owner decided them,
;;; and A to E). Nothing here opens a file, calls SQLite or reads a clock:
;;; the shell performs each command and answers with what happened, and
;;; every line the person reads is made here.
;;;
;;; The shell's loop
;;; ----------------
;;;   (let loop ((s (restore-start input)))
;;;     (if (restore-ended? s)
;;;         (restore-result s)            ; (status out err): print, exit
;;;         (let-values (((next cmd) (restore-step s (perform (restore-command s)))))
;;;           (loop next))))
;;; restore-step answers the next state's command too; restore-command gives
;;; it again from the state. Whatever the loop holds when it leaves (the
;;; directory's lock, the held connection), it lets go of, the connection
;;; first: on a raise too. A run's end, or its process's death, ends both.
;;;
;;; RestoreInput: (List file live latest stamp part link)
;;;   file    String, FILE as given; a relative one is the shell's to open
;;;   live    String, absolute, no trailing slash: the database. When
;;;           TECHO_DB_PATH is a symbolic link to a file, the shell gives the
;;;           real path of what it leads to (realpath, V1): SQLite keeps the
;;;           side files beside the target, so the whole run works there
;;;           (the copy, the set-aside file, the side files, the lock, the
;;;           sync) and the link itself is never touched. Otherwise
;;;           TECHO_DB_PATH as it is, a link to nothing too, which the look
;;;           refuses.
;;;   latest  Positive-Integer, this binary's latest schema version
;;;   stamp   String, non-empty, no "/": the UTC time of this run. The old
;;;           file is set aside as <live>.before-restore-<stamp>. The shell
;;;           makes it new each run (milliseconds); a name already taken
;;;           fails the rename that never replaces, and nothing is lost.
;;;   part    String: this run's own copy, <live>.<pid>.<16 hex digits>.part
;;;           (digits 0 to 9, hex digits 0 to 9 and a to f), from the
;;;           shell's process id and 8 random bytes. Two runs never share
;;;           it, so no run places another's copy, nor removes one a live
;;;           run is making (V2).
;;;   link    #f, or TECHO_DB_PATH as given when it was a link to live
;;;
;;; The names (written <live>... below):
;;;   <live>-wal <live>-shm <live>-journal        the live file's side files
;;;   <part>, and its -journal, -wal, -shm        this run's copy
;;;   <live>.before-restore-<stamp>, and its -shm, -wal, -journal
;;;                                               where the old file goes,
;;;                                               with the side files it has
;;;                                               while the hold is on
;;;   a set-aside name: one in live's directory that begins
;;;       <live>.before-restore-; a set-aside DATABASE is one of them that
;;;       does not end -wal, -shm or -journal
;;;   a dead part: a name in live's directory that is <live>.<digits>.<16
;;;       hex digits>.part, or that with -journal, -wal or -shm after it,
;;;       and is not this run's part or one of its side files: an earlier
;;;       run's copy. With the lock held no other run is alive, so each is
;;;       a dead run's and is removed.
;;;   the live file's directory                   what is locked and synced
;;;
;;; Result: (List Status (Listof String) (Listof String)): the exit status, 0
;;; or 1; the lines for standard output; for standard error (the shell puts
;;; "techo: " before each, as search-rebuild does).
;;;
;;; The commands (kind . data), all data plain strings or naturals
;;; ---------------------------------------------------------------
;;;   (lock dir)
;;;       flock(2) on live's directory, exclusive, without waiting; held
;;;       until the run ends. Every other techo command that opens the
;;;       database (serve, migrate, user add, user password, search
;;;       rebuild, backup) takes it shared for its whole run (techo.sps),
;;;       so a lock held means none of them, and no other restore, is
;;;       running on a database in this directory.
;;;   (look file live live-wal live-shm live-journal part part-journal
;;;         part-wal part-shm prefix)
;;;       Changes nothing and opens nothing with SQLite. For each of the
;;;       nine names, in that order: #f when lstat finds nothing there,
;;;       else its Identity: (device inode) from stat, following links, or
;;;       (dangling <name>) for a link to nothing. Equal identities are one
;;;       file. LIVE's header: its first 100 bytes, when they begin
;;;       "SQLite format 3\0", read as unsigned big-endian 32-bit integers:
;;;       (application-id user-version page-count), from offsets 68, 60 and
;;;       28; else #f (no file, shorter, not SQLite, unreadable). Every name
;;;       in live's directory that begins with prefix (<live>.), as
;;;       (name . Identity), name joined to the directory as prefix is,
;;;       sorted by name. LIVE's owner: (mode uid gid) by stat, the
;;;       permission bits, owner and group; #f exactly when live's id is #f
;;;       or dangling.
;;;   (inspect-backup file)
;;;       Open FILE read-only; application_id, user_version, and the first
;;;       row of PRAGMA quick_check; close. Writes nothing beside FILE.
;;;   (probe live live-wal live-shm live-journal)
;;;       The first lock probe, before the copy. Open live read-write with
;;;       no busy wait, never creating it; check it can be written (the
;;;       doorway's write-problem: SQLite opens read-only in silence, and
;;;       then every lock is free), and that its directory can (restore
;;;       makes its copy and sets the old file aside there); take the
;;;       exclusive lock (refused beside an idle server too), which folds a
;;;       leftover -wal and rolls back a hot -journal, whoever's each is:
;;;       SQLite cannot tell, and another file's frames go into the live
;;;       file as at any open (measured, F5); close. Then look whether
;;;       something is at each side name.
;;;   (remove name ...)
;;;       Remove each name that is there, in this order. None there, and no
;;;       name at all, is done. removing-parts names the dead parts the
;;;       look saw, none when the lock was not held (they may be a live
;;;       run's); cleaning names the part and its three side files.
;;;   (copy file part)
;;;       VACUUM INTO part, on a read-only connection to FILE. It refuses a
;;;       part that is there.
;;;   (mark part)
;;;       Open part read-write. When it has the `restores` table, set its
;;;       mark to a new random integer, 1 to 2^63 - 1, drawn by the shell
;;;       (chez-sodium); close.
;;;   (set-wal part)
;;;       Open part read-write, PRAGMA journal_mode = WAL, close. The table
;;;       marks before it sets WAL, so the copy's last write is the switch:
;;;       a part in WAL is one whose copy and mark both finished, and the
;;;       check of the copy reads WAL as "whole".
;;;   (inspect-part part part-journal part-wal)
;;;       Open the part read-only: journal_mode, application_id,
;;;       user_version, quick_check's first row; close so that no -wal is
;;;       left by the inspection itself. Then look at the two side names.
;;;   (own part mode uid gid)
;;;       V3: the part gets the old file's owner and group, the look's of
;;;       live, by chown, when the effective user is root or the part's
;;;       differ from them (a user who is not root may give a file only its
;;;       own owner and a group of its own); then its permission bits, by
;;;       chmod. Before the hold, so a failure needs no release.
;;;   (hold live live-wal live-shm live-journal)
;;;       The second probe, which keeps what it takes (V2). As probe, but
;;;       exclusive locking mode is set before the first read; then the
;;;       write check; BEGIN EXCLUSIVE, a read, ROLLBACK: the exclusive lock
;;;       is held and never let go; then PRAGMA wal_checkpoint(TRUNCATE),
;;;       which folds every frame of a -wal into the main file and leaves
;;;       the -wal empty. The connection stays OPEN until release: every
;;;       connection that takes a lock on the file, or has one, in this
;;;       process or another, is refused (busy) each time it tries. A
;;;       program that opened the file without reading it (sqlite3_open
;;;       takes no lock: an idle sqlite3 shell, a script waiting on its busy
;;;       timeout) holds no lock and is NOT kept out: once the hold is let
;;;       go it reaches the old file, aside by then, and writes its frames
;;;       by name to <live>-wal, beside the restored copy, which the next
;;;       opener folds in (measured, F1). The scan looks for such programs.
;;;       Then live's identity, by stat; (gone) when nothing is there now,
;;;       the connection closed. The shell opens live by no other way while
;;;       it holds it: closing any descriptor of the file drops every POSIX
;;;       lock this process holds on it (traps.md).
;;;       Measured on 3.45.1 and 3.53.1: while the hold is on, <live>-wal
;;;       (empty after the checkpoint) and <live>-shm are there for a file
;;;       in WAL; a <live>-journal, its header zeroed so not hot, for one in
;;;       rollback mode.
;;;   (scan identity)
;;;       F1, the owner's ruling of 2026-11-30. Every other process that has
;;;       the file of IDENTITY (the held file's, as the hold answered it)
;;;       open: for each name in /proc that is all digits and not this
;;;       process's id, each name in /proc/PID/fd, by stat (which follows
;;;       the link to the file; nothing is opened or read). A process whose
;;;       fd directory cannot be listed, or an fd that cannot be stat'ed, is
;;;       skipped in silence (another user's, or one that ended): when not
;;;       root, another user's process is not seen; nor is a process in
;;;       another pid namespace (the host, another container: measured),
;;;       nor a program that opens the file after the scan and before the
;;;       move aside.
;;;   (move-sides from to from to from to)
;;;       <live>-shm, <live>-wal and <live>-journal to the set-aside name's
;;;       -shm, -wal and -journal: each that is there, in this order, by the
;;;       rename that never replaces; the first failure is answered. SQLite
;;;       does not remove them when the held connection closes once the
;;;       file has moved (measured, both versions: it sees the file is no
;;;       longer at its name and neither checkpoints nor deletes), so they
;;;       go with it, before it. The -wal is empty (the hold's checkpoint),
;;;       so a kill between two of these renames parts no frame from its
;;;       file.
;;;   (rename from to)
;;;       Rename without replacing (renameat2 RENAME_NOREPLACE, or link then
;;;       unlink). live to its set-aside name, and the part to live.
;;;   (release live live-wal live-shm live-journal)
;;;       Close the held connection, if one is held; then look whether
;;;       something is at each of the four names. Never after the copy has
;;;       the name live: the table releases before it places.
;;;   (sync-directory dir)
;;;       fsync the directory.
;;;   (end status out err)
;;;       The Result: print, and exit with status. No event follows.
;;;
;;; The events (kind . data): the shell's raw answer to the command
;;; ----------------------------------------------------------------
;;;   lock            (held) (busy) (unsupported) (failed reason)
;;;                     unsupported: the file system answered ENOLCK,
;;;                     ENOTSUP/EOPNOTSUPP or EINVAL; failed: any other
;;;                     error, the directory not opened
;;;   look            (seen ids header names owner)
;;;                     ids    a list of nine: #f or an Identity, in the
;;;                            command's order
;;;                     header #f or (List Integer Integer Integer)
;;;                     names  (Listof (Pair String Identity))
;;;                     owner  #f or (List Natural Natural Natural); #f
;;;                            exactly when live's id is #f or dangling
;;;                   (failed reason)        a stat or a listing failed
;;;   inspect-backup  (read application-id user-version check)
;;;                     integers, and quick_check's first row ("ok": sound)
;;;                   (failed reason)        cannot open or read it
;;;   probe           (held wal? shm? journal?)
;;;                     the lock was got; then, the file closed, is
;;;                     something at <live>-wal, -shm, -journal (booleans)
;;;                   (not-a-database wal? shm? journal?)
;;;                     SQLite says it is not a database; the same three
;;;                   (busy reason)          the lock was refused
;;;                   (read-only what)       what cannot be written: file,
;;;                                          or directory (the file can)
;;;                   (cannot-open reason)   any other failure to open
;;;                   (gone)                 nothing is at live
;;;   inspect-part    (read mode application-id user-version check
;;;                         journal? wal?)
;;;                     mode, a symbol: journal_mode in lower case (wal,
;;;                     delete, ...); then as inspect-backup; then is
;;;                     something at the part's -journal, -wal (booleans)
;;;                   (failed reason)
;;;   mark            (written) (no-table) (failed reason)
;;;   own             (done)
;;;                   (not-owner reason)     the mode is set, the owner and
;;;                                          group could not be given
;;;                   (failed reason)        the mode could not be set
;;;   hold            (held identity)        the hold is on, on the file of
;;;                                          that identity
;;;                   (not-a-database identity)
;;;                     SQLite says the file of that identity is no
;;;                     database: nothing is held
;;;                   (busy reason) (read-only what) (cannot-open reason)
;;;                   (gone)                 as probe's: nothing is held
;;;   scan            (clear)                no other process has it open
;;;                   (open pid ...)         these have it open: naturals,
;;;                                          ascending, each once
;;;                   (unseen reason)        /proc cannot be listed, or does
;;;                                          not list this process (not
;;;                                          Linux, no /proc)
;;;   rename          (done)
;;;                   (taken reason)         failed, and something is at
;;;                                          the new name
;;;                   (failed reason)
;;;   release         (released live? wal? shm? journal?)
;;;                     the connection closed; then is something at each
;;;                     name (booleans)
;;;                   (failed reason)        the close failed
;;;   remove, copy, set-wal, move-sides, sync-directory
;;;                   (done) (failed reason)
;;; A reason is a string. Any other answer is refused by restore-step, an
;;; assertion violation, who restore-step.
;;;
;;; The table sorts each answer into an event kind (restore-event-kind) and
;;; steps on it. In order:
;;;   locking          held; unlocked (unsupported or failed: the run goes
;;;                    on without the lock, relying on its probes, and says
;;;                    so; the dead parts are left); busy
;;;   looking          failed; file-missing (FILE's id #f); same-file
;;;                    (FILE, by identity or by name, is live, one of live's
;;;                    three side files, this run's part or a dead part or
;;;                    one of their side files, or a set-aside name: restore
;;;                    never writes the backup it reads, and the probe would
;;;                    roll back or delete a side file it is given, the
;;;                    removal of dead parts a part); live-dangling (live is
;;;                    a link to nothing); live-foreign (R1: live's header
;;;                    is SQLite's, its id neither Techo's nor 0 with
;;;                    version 0 and at most one page; no header goes on,
;;;                    and so does any version of Techo's); sides-left (no
;;;                    live file, and something at its -wal or -journal:
;;;                    change 5; a -shm alone is none: with no -wal, SQLite
;;;                    resets a -shm at the first open); seen
;;;   inspecting-backup unreadable; foreign (id not Techo's, or version
;;;                    below 1); newer (above latest); damaged (check not
;;;                    "ok"); then by the look: over-live (a live file);
;;;                    no-live
;;;   checking-copy    whole (a live file to set aside), whole-no-live,
;;;                    unsound. Whole: read, mode wal, Techo's id, the
;;;                    backup's version, check "ok", no -journal, no -wal.
;;;   probing          held or not-a-database: sides-left when a -wal or
;;;                    -journal is left, else free; busy; read-only (file or
;;;                    directory); cannot-open; gone
;;;   holding          held or not-a-database: held when the identity is
;;;                    live's at the look, else changed (another file is at
;;;                    live now: restore never sets aside a file its look
;;;                    did not see); busy; read-only; cannot-open; gone
;;;   scanning         clear; open (refused: the hold let go of, the copy
;;;                    removed, the old file not moved); unseen (the run goes
;;;                    on, and says so)
;;;   moving-aside     done; failed (taken too)
;;;   releasing        let-go after a failure, whatever the answer; failed
;;;                    (the close failed); left when something is at one of
;;;                    the four names; clear
;;;   the rest         the answer's own kind
;;;
;;; The run
;;; -------
;;; Lock live's directory; refuse when it is busy. Look; refuse on what the
;;; look shows. Inspect FILE; refuse it unless it is Techo's, not newer,
;;; sound. A live file: probe (refuse busy, read-only, cannot-open, gone, a
;;; side file left), remove the dead parts, copy, mark, set WAL, check the
;;; copy, own it, hold live, scan for other programs that have it open
;;; (refuse when one has), move live's side files and then live aside,
;;; release, place the copy, sync. Over a live file that is no database the
;;; hold holds nothing, and the scan runs all the same. No live file: the
;;; same with no probe, no owning, no hold, no scan and nothing to set
;;; aside; the copy keeps SQLite's mode.
;;; There is no resume (the owner, 2026-11-30, replacing change 4): a part
;;; an earlier run left, whole or not, may be a copy of another FILE, so it
;;; is never placed, and FILE is always copied again. Only a part this run
;;; copied is ever placed: no path reaches placing but through copying, and
;;; the part's name is the run's own.
;;; Before the copy, a refusal changes nothing but the dead parts, and
;;; what the probe's lock does as SQLite's own recovery. After the copy
;;; began, every failure removes the part's files (cleaning); one while the
;;; hold is on lets go of it first (releasing). From the hold until the
;;; release, every connection that takes a lock on the old file, or has
;;; one, is refused; the scan refuses the run when another program has the
;;; file open without a lock. The release comes once the old file is aside,
;;; while nothing is at live, and the copy is placed only once the release
;;; has found nothing at live's four names.
;;;
;;; What restore needs, and cannot see
;;; ----------------------------------
;;; Restore's precondition is that no other program has the database open.
;;; techo's own commands are kept out by the run lock, when the directory
;;; can be locked. Any other program is looked for by the scan. Not seen,
;;; and so not kept out: a program that opens the file after the scan and
;;; before the move aside, and a process the scan cannot look into
;;; (another user's, when restore does not run as root; one in another pid
;;; namespace, the host's or another container's; any, when /proc cannot be
;;; listed, which the unseen note says). Such a program reaches
;;; the old file once the hold is let go, and writes its frames by name
;;; beside the restored copy: the restored file then holds the old file's
;;; pages, or is damaged (measured, F1).
;;; With the run lock not held (unsupported or failed), not guaranteed
;;; besides: which of two runs wins; and over a live file that is no
;;; database, where the hold holds nothing, another run may place its copy
;;; between this run's hold and its move aside, and this run then sets that
;;; copy aside as "the old database" (F4).
;;;
;;; The lines
;;; ---------
;;; Every ending's standard output begins with its notes: "LINK is a link
;;; to LIVE" when TECHO_DB_PATH was a link; a line when the run lock was not
;;; held; one naming the dead parts left in place then; a line when the
;;; scan could not see the processes. Every ending after
;;; the look names each set-aside database the look saw, oldest first (the
;;; stamp's order), after the run's own lines: a rerun after a kill late in
;;; a run sets aside the first run's copy as "the old database", and the
;;; original is one of these (A).
(library (techo restore-steps)
  (export restore-machine restore-start restore-step restore-ended?
          restore-result restore-command restore-event-kind restore-possible
          restore-cant-happen restore-document)
  (import (rnrs)
          (techo machine)
          (only (techo migrations) techo-application-id))

  (define (s+ . xs) (apply string-append xs))
  (define (exact-int? x) (and (integer? x) (exact? x)))
  (define (natural? x) (and (exact-int? x) (>= x 0)))

  (define (starts-with? s pre)
    (and (>= (string-length s) (string-length pre))
         (string=? pre (substring s 0 (string-length pre)))))
  (define (ends-with? s suf)
    (let ((n (string-length s)) (k (string-length suf)))
      (and (>= n k) (string=? suf (substring s (- n k) n)))))

  ;; join-with : (Listof String) String -> String
  (define (join-with xs sep)
    (if (null? xs) "" (fold-left (lambda (acc x) (s+ acc sep x)) (car xs) (cdr xs))))

  ;;; The input and the names

  (define (in-file in) (list-ref in 0))
  (define (in-live in) (list-ref in 1))
  (define (in-latest in) (list-ref in 2))
  (define (in-stamp in) (list-ref in 3))
  (define (in-part in) (list-ref in 4))
  (define (in-link in) (list-ref in 5))

  (define (has-char? s c)
    (exists (lambda (x) (char=? x c)) (string->list s)))

  (define (digit? c) (and (char<=? #\0 c) (char<=? c #\9)))
  (define (hex-digit? c) (or (digit? c) (and (char<=? #\a c) (char<=? c #\f))))

  ;; part-name? : String String -> Boolean
  ;; NAME is <live>.<digits>.<16 hex digits>.part: a restore's copy of live.
  (define (part-name? live name)
    (let ((pre (s+ live ".")) (n (string-length name)))
      (and (starts-with? name pre) (ends-with? name ".part")
           (>= n (+ (string-length pre) 5))
           (let* ((mid (substring name (string-length pre) (- n 5))) (k (string-length mid)))
             (and (>= k 18)
                  (char=? (string-ref mid (- k 17)) #\.)
                  (for-all digit? (string->list (substring mid 0 (- k 17))))
                  (for-all hex-digit? (string->list (substring mid (- k 16) k))))))))

  ;; input? : Any -> Boolean
  (define (input? in)
    (and (list? in) (= (length in) 6)
         (string? (in-file in)) (> (string-length (in-file in)) 0)
         (string? (in-live in)) (> (string-length (in-live in)) 1)
         (char=? (string-ref (in-live in) 0) #\/)
         (not (char=? (string-ref (in-live in) (- (string-length (in-live in)) 1)) #\/))
         (exact-int? (in-latest in)) (> (in-latest in) 0)
         (string? (in-stamp in)) (> (string-length (in-stamp in)) 0)
         (not (has-char? (in-stamp in) #\/))
         (string? (in-part in)) (part-name? (in-live in) (in-part in))
         (or (not (in-link in)) (and (string? (in-link in)) (> (string-length (in-link in)) 0)))))

  ;; directory-of : String -> String     an absolute path's directory
  (define (directory-of path)
    (let loop ((i (- (string-length path) 1)))
      (cond ((< i 0) ".")
            ((char=? (string-ref path i) #\/) (if (= i 0) "/" (substring path 0 i)))
            (else (loop (- i 1))))))

  ;;; State data
  ;;
  ;; Every state but ended carries (input lock seen version moved? pending
  ;; note unseen):
  ;;   input     the RestoreInput
  ;;   lock      #f before the lock's answer; then held, unsupported, or
  ;;             the reason the lock failed (a string)
  ;;   seen      the look's answer's data (ids header names owner), #f
  ;;             before it
  ;;   version   FILE's version, #f before it is read
  ;;   moved?    #t once this run moved the live file aside
  ;;   pending   the failure's error lines while it lets go and cleans, #f
  ;;             elsewhere
  ;;   note      the line own's not-owner answer makes, else #f
  ;;   unseen    why the scan could not see the processes, else #f
  ;; ended carries the Result.

  (define (mk input lock seen version moved? pending note unseen)
    (list input lock seen version moved? pending note unseen))
  (define (d-input d) (list-ref d 0))
  (define (d-lock d) (list-ref d 1))
  (define (d-seen d) (list-ref d 2))
  (define (d-version d) (list-ref d 3))
  (define (d-moved? d) (list-ref d 4))
  (define (d-pending d) (list-ref d 5))
  (define (d-note d) (list-ref d 6))
  (define (d-unseen d) (list-ref d 7))

  ;; with : Data Natural Any -> Data     the field at I replaced
  (define (with d i v)
    (let loop ((xs d) (k 0))
      (if (null? xs) '() (cons (if (= k i) v (car xs)) (loop (cdr xs) (+ k 1))))))
  (define (with-lock d v) (with d 1 v))
  (define (with-seen d e) (with d 2 (cdr e)))
  (define (with-version d v) (with d 3 v))
  (define (with-moved d) (with d 4 #t))
  (define (with-pending d lines) (with d 5 lines))
  (define (with-note d line) (with d 6 line))
  (define (with-unseen d why) (with d 7 why))

  ;; The names of a state's data
  (define (file d) (in-file (d-input d)))
  (define (live d) (in-live (d-input d)))
  (define (latest d) (in-latest (d-input d)))
  (define (link d) (in-link (d-input d)))
  (define (dir d) (directory-of (live d)))
  (define (live-wal d) (s+ (live d) "-wal"))
  (define (live-shm d) (s+ (live d) "-shm"))
  (define (live-journal d) (s+ (live d) "-journal"))
  (define (part d) (in-part (d-input d)))
  (define (part-journal d) (s+ (part d) "-journal"))
  (define (part-wal d) (s+ (part d) "-wal"))
  (define (part-shm d) (s+ (part d) "-shm"))
  (define (aside-prefix d) (s+ (live d) ".before-restore-"))
  (define (aside d) (s+ (aside-prefix d) (in-stamp (d-input d))))
  (define (aside-wal d) (s+ (aside d) "-wal"))
  (define (aside-shm d) (s+ (aside d) "-shm"))
  (define (aside-journal d) (s+ (aside d) "-journal"))

  ;; The look's facts: ids in the command's order
  (define (seen-id d i) (list-ref (car (d-seen d)) i))
  (define (seen-header d) (cadr (d-seen d)))
  (define (seen-names d) (caddr (d-seen d)))
  (define (seen-owner d) (cadddr (d-seen d)))
  (define (file-id d) (seen-id d 0))
  (define (live-id d) (seen-id d 1))
  (define (dangling? id) (and (pair? id) (eq? (car id) 'dangling)))
  ;; live-there? : Data -> Boolean     a live file the look can set aside
  (define (live-there? d) (and (live-id d) (not (dangling? (live-id d))) #t))

  (define side-suffixes '("-journal" "-wal" "-shm"))

  ;; side-file? : String -> Boolean     a name that is a side file, not a database
  (define (side-file? name) (exists (lambda (suf) (ends-with? name suf)) side-suffixes))

  ;; main-name : String -> String     NAME without a side file's suffix
  (define (main-name name)
    (let ((suf (find (lambda (suf) (ends-with? name suf)) side-suffixes)))
      (if suf (substring name 0 (- (string-length name) (string-length suf))) name)))

  ;; aside-entries : Data -> (Listof (Pair String Identity))     set-aside names
  (define (aside-entries d)
    (filter (lambda (a) (starts-with? (car a) (aside-prefix d))) (seen-names d)))

  ;; dead-part-entries : Data -> (Listof (Pair String Identity))
  ;; The look's names that are an earlier run's part or its side files.
  (define (dead-part-entries d)
    (filter (lambda (a)
              (let ((m (main-name (car a))))
                (and (part-name? (live d) m) (not (string=? m (part d))))))
            (seen-names d)))

  ;; dead-part-names : Data -> (Listof String)     what removing-parts removes
  (define (dead-part-names d)
    (if (eq? (d-lock d) 'held) (map car (dead-part-entries d)) '()))

  ;;; The commands

  ;; restore-command : State -> Command
  ;; The command the state asks the shell to perform; at ended, (end . Result).
  (define (restore-command s)
    (let ((d (cdr s)))
      (case (car s)
        ((locking) (list 'lock (dir d)))
        ((looking)
         (list 'look (file d) (live d) (live-wal d) (live-shm d) (live-journal d)
               (part d) (part-journal d) (part-wal d) (part-shm d) (s+ (live d) ".")))
        ((inspecting-backup) (list 'inspect-backup (file d)))
        ((probing) (list 'probe (live d) (live-wal d) (live-shm d) (live-journal d)))
        ((removing-parts) (cons 'remove (dead-part-names d)))
        ((copying) (list 'copy (file d) (part d)))
        ((marking) (list 'mark (part d)))
        ((converting) (list 'set-wal (part d)))
        ((checking-copy) (list 'inspect-part (part d) (part-journal d) (part-wal d)))
        ((owning) (cons 'own (cons (part d) (seen-owner d))))
        ((holding) (list 'hold (live d) (live-wal d) (live-shm d) (live-journal d)))
        ((scanning) (list 'scan (live-id d)))
        ((moving-sides)
         (list 'move-sides (live-shm d) (aside-shm d) (live-wal d) (aside-wal d)
               (live-journal d) (aside-journal d)))
        ((moving-aside) (list 'rename (live d) (aside d)))
        ((releasing) (list 'release (live d) (live-wal d) (live-shm d) (live-journal d)))
        ((placing) (list 'rename (part d) (live d)))
        ((syncing) (list 'sync-directory (dir d)))
        ((cleaning) (list 'remove (part d) (part-journal d) (part-wal d) (part-shm d)))
        ((ended) (cons 'end d))
        (else (assertion-violation 'restore-command "not a state" s)))))

  ;;; The lines

  (define (reason e) (cadr e))

  (define relying ": restore goes on, and relies on its own checks that no program holds the database")

  ;; notes : Data -> (Listof String)     what every ending prints first
  (define (notes d)
    (append (if (link d) (list (s+ (link d) " is a link to " (live d))) '())
            (let ((lock (d-lock d)))
              (cond ((eq? lock 'unsupported)
                     (list (s+ "the directory " (dir d) " cannot be locked here" relying)))
                    ((string? lock) (list (s+ "cannot lock the directory " (dir d) ": " lock relying)))
                    (else '())))
            (if (and (d-lock d) (not (eq? (d-lock d) 'held)) (d-seen d)
                     (pair? (dead-part-entries d)))
                (list (s+ "left in place, as another restore may be making them: "
                          (join-with (map car (dead-part-entries d)) ", ")))
                '())
            (if (d-unseen d)
                (list (s+ "cannot see which programs have " (live d) " open (" (d-unseen d)
                          "): restore goes on; make sure none has"))
                '())))

  ;; earlier-aside-lines : Data -> (Listof String)
  ;; The databases the look saw set aside beside live, oldest first.
  (define (earlier-aside-lines d)
    (if (d-seen d)
        (map (lambda (name) (s+ "an earlier restore set a database aside at " name))
             (list-sort string<? (filter (lambda (n) (not (side-file? n)))
                                         (map car (aside-entries d)))))
        '()))

  (define (migrate-lines d)
    (if (< (d-version d) (latest d))
        (list (s+ "the backup is at version " (number->string (d-version d))
                  " and this binary at " (number->string (latest d))
                  ": run `techo migrate`"))
        '()))

  (define (old-aside-line d) (s+ "the old database is at " (aside d)))
  (define (if-moved d) (if (d-moved? d) (list (old-aside-line d)) '()))

  ;; done-lines : Data -> (Listof String)     what a placed restore says
  (define (done-lines d)
    (append (list (s+ "restored " (file d) " to " (live d)))
            (if-moved d)
            (earlier-aside-lines d)
            (if (d-note d) (list (d-note d)) '())
            (migrate-lines d)))

  ;; failure : Data (Listof String) -> Result
  ;; A failing ending: the notes on standard output; the lines, then every
  ;; set-aside database the look saw, on standard error.
  (define (failure d lines)
    (list 1 (notes d) (append lines (earlier-aside-lines d))))

  ;; placing-failed-lines : Data Event -> (Listof String)
  ;; The rename into place failed, nothing at the new name: nothing is at live.
  (define (placing-failed-lines d e)
    (append (list (s+ "cannot put " (part d) " at " (live d) ": " (reason e)))
            (if-moved d)
            (list (s+ "nothing is at " (live d) " now: run restore again"))))

  ;; taken-lines : Data Event -> (Listof String)
  ;; The rename into place failed: something else is at live.
  (define (taken-lines d e)
    (append (list (s+ "cannot put " (part d) " at " (live d)
                      ": something else was put there while restore ran: " (reason e)))
            (if-moved d)))

  ;; left-lines : Data Event -> (Listof String)     e is (released l w s j)
  (define (left-lines d e)
    (let ((there (find (lambda (x) (car x))
                       (map cons (cdr e)
                            (list (live d) (live-wal d) (live-shm d) (live-journal d))))))
      (append (list (s+ (cdr there) " appeared while restore ran, after it set the old database"
                        " aside: it did not put its copy in place"))
              (if-moved d))))

  (define (release-failed-lines d e)
    (append (list (s+ "cannot let go of the old database: " (reason e)
                      ": restore did not put its copy in place"))
            (if-moved d)))

  (define (lock-busy-line d)
    (s+ "another techo command is using a database in " (dir d)
        " (a server, a backup, a migrate or another restore: restore cannot tell which):"
        " stop the server first"))
  (define (in-use-line d)
    (s+ (live d) ": the database is in use: stop the server first"))
  (define (read-only-line d e)
    (if (eq? (reason e) 'directory)
        (s+ "cannot write the directory " (dir d) ", where restore makes its copy and sets"
            " the old database aside: run restore as a user who may write it")
        (s+ "cannot write " (live d)
            ", so cannot tell whether a server holds it: run restore as the server's user")))
  (define (cannot-open-line d e) (s+ "cannot open " (live d) ": " (reason e)))
  (define (gone-line d) (s+ (live d) " went away while restore ran: run restore again"))
  ;; open-line : Data Event -> String     e is (open pid ...)
  (define (open-line d e)
    (s+ (live d) " is open in another program (pid " (join-with (map number->string (cdr e)) ", ")
        "): stop it, then run restore again"))
  (define (changed-line d)
    (s+ (live d) " changed while restore ran (another restore or program put another file"
        " there): run restore again"))
  ;; probe-sides-line : Data Event -> String     e is (held|not-a-database w s j)
  (define (probe-sides-line d e)
    (s+ (if (cadr e) (live-wal d) (live-journal d)) " is left beside " (live d)
        ": move it away, then run restore again"))

  ;; same-file-kind : Data -> (U #f 'live 'side 'part 'aside)
  ;; What FILE is, by identity or by name, among the names restore touches.
  (define (same-file-kind d)
    (let* ((fid (file-id d))
           (hit? (lambda (name id) (or (string=? (file d) name) (and fid id (equal? fid id)))))
           (hit-at? (lambda (is names) (exists (lambda (i n) (hit? n (seen-id d i))) is names)))
           (hit-entry? (lambda (entries) (exists (lambda (a) (hit? (car a) (cdr a))) entries))))
      (cond ((hit? (live d) (live-id d)) 'live)
            ((hit-at? '(2 3 4) (list (live-wal d) (live-shm d) (live-journal d))) 'side)
            ((or (hit-at? '(5 6 7 8) (list (part d) (part-journal d) (part-wal d) (part-shm d)))
                 (hit-entry? (dead-part-entries d)))
             'part)
            ((hit-entry? (aside-entries d)) 'aside)
            (else #f))))

  (define (same-file-line d)
    (case (same-file-kind d)
      ((live) (s+ (file d) " is the database at TECHO_DB_PATH: give restore a backup"))
      ((side) (s+ (file d) " is a side file of the database at TECHO_DB_PATH: give restore a backup"))
      ((part) (s+ (file d) " is restore's own unfinished copy: give restore a backup"))
      (else (s+ (file d) " was set aside by an earlier restore:"
                " copy it to another name, then restore the copy"))))

  ;; unsound-why : Data Event -> String
  (define (unsound-why d e)
    (if (eq? (car e) 'failed)
        (s+ "cannot read it: " (reason e))
        (let ((mode (list-ref e 1)) (id (list-ref e 2)) (v (list-ref e 3))
              (check (list-ref e 4)) (j (list-ref e 5)) (w (list-ref e 6)))
          (cond ((not (eq? mode 'wal)) "it is not in WAL mode")
                ((not (= id techo-application-id)) "it is not a Techo database")
                ((not (= v (d-version d)))
                 (s+ "it is at version " (number->string v) ", not the backup's "
                     (number->string (d-version d))))
                ((not (string=? check "ok")) (s+ "its check says: " check))
                (j "a journal is left beside it")
                (w "a -wal is left beside it")
                (else "it is whole")))))

  (define (not-owner-line d e)
    (let ((o (seen-owner d)))
      (s+ "cannot give " (live d) " the old file's owner and group (uid "
          (number->string (cadr o)) ", gid " (number->string (caddr o)) "): " (reason e))))

  ;;; The rows' updates: (Data Event -> Data), Event the shell's raw answer

  (define (same d e) d)
  (define (version-of d e) (with-version d (caddr e)))

  ;; refuse : (Data Event -> String) -> Update     to ended, nothing changed
  (define (refuse line)
    (lambda (d e) (failure d (list (line d e)))))
  ;; refuse-seen : (Data Event -> String) -> Update     the same, at the look
  (define (refuse-seen line)
    (lambda (d e) (let ((d (with-seen d e))) (failure d (list (line d e))))))
  ;; clean : (Data Event -> String) -> Update     to cleaning, the line kept
  (define (clean line)
    (lambda (d e) (with-pending d (list (line d e)))))
  ;; clean-lines : (Data Event -> (Listof String)) -> Update
  (define (clean-lines lines)
    (lambda (d e) (with-pending d (lines d e))))

  ;; restore-rows : (Listof Row)
  ;; Row is (state event next command update), as (techo machine) takes it;
  ;; the command is the next state's.
  (define restore-rows
    (list
     ;; The run lock, before anything else (V2).
     (list 'locking 'held 'looking 'look (lambda (d e) (with-lock d 'held)))
     (list 'locking 'unlocked 'looking 'look
           (lambda (d e) (with-lock d (if (eq? (car e) 'unsupported) 'unsupported (reason e)))))
     (list 'locking 'busy 'ended 'end (refuse (lambda (d e) (lock-busy-line d))))
     ;; Looking at the disk: nothing is opened, nothing changes.
     (list 'looking 'seen 'inspecting-backup 'inspect-backup with-seen)
     (list 'looking 'failed 'ended 'end
           (refuse (lambda (d e) (s+ "cannot look at " (live d) " and " (file d) ": "
                                     (reason e)))))
     (list 'looking 'file-missing 'ended 'end
           (refuse-seen (lambda (d e) (s+ (file d) ": no such file"))))
     (list 'looking 'same-file 'ended 'end
           (refuse-seen (lambda (d e) (same-file-line d))))
     (list 'looking 'live-dangling 'ended 'end
           (refuse-seen (lambda (d e) (s+ "cannot open " (live d) ": it is a link to nothing"))))
     (list 'looking 'live-foreign 'ended 'end
           (refuse-seen (lambda (d e) (s+ (live d) " holds another program's database:"
                                          " move it away first"))))
     (list 'looking 'sides-left 'ended 'end
           (refuse-seen (lambda (d e)
                          (s+ (if (seen-id d 2) (live-wal d) (live-journal d))
                              " is left with no database at " (live d)
                              ": move it away, then run restore again"))))
     ;; FILE, read-only.
     (list 'inspecting-backup 'over-live 'probing 'probe version-of)
     (list 'inspecting-backup 'no-live 'removing-parts 'remove version-of)
     (list 'inspecting-backup 'unreadable 'ended 'end
           (refuse (lambda (d e) (s+ "cannot read " (file d) " as a database: " (reason e)))))
     (list 'inspecting-backup 'foreign 'ended 'end
           (refuse (lambda (d e) (s+ (file d) " is not a Techo database"))))
     (list 'inspecting-backup 'newer 'ended 'end
           (refuse (lambda (d e) (s+ (file d) " is at version " (number->string (caddr e))
                                     ", newer than this binary's "
                                     (number->string (latest d))
                                     ": restore it with a newer techo"))))
     (list 'inspecting-backup 'damaged 'ended 'end
           (refuse (lambda (d e) (s+ (file d) " fails its check: " (cadddr e)))))
     ;; The first probe: nothing has changed yet.
     (list 'probing 'free 'removing-parts 'remove same)
     (list 'probing 'busy 'ended 'end (refuse (lambda (d e) (in-use-line d))))
     (list 'probing 'read-only 'ended 'end (refuse read-only-line))
     (list 'probing 'cannot-open 'ended 'end (refuse cannot-open-line))
     (list 'probing 'gone 'ended 'end (refuse (lambda (d e) (gone-line d))))
     (list 'probing 'sides-left 'ended 'end (refuse probe-sides-line))
     ;; The dead parts: with the lock held, no other run is alive.
     (list 'removing-parts 'done 'copying 'copy same)
     (list 'removing-parts 'failed 'ended 'end
           (refuse (lambda (d e) (s+ "cannot remove the unfinished copies an earlier restore left beside "
                                     (live d) ": " (reason e)))))
     ;; The copy.
     (list 'copying 'done 'marking 'mark same)
     (list 'copying 'failed 'cleaning 'remove
           (clean (lambda (d e) (s+ "cannot copy " (file d) " to " (part d) ": " (reason e)))))
     (list 'marking 'written 'converting 'set-wal same)
     (list 'marking 'no-table 'converting 'set-wal same)
     (list 'marking 'failed 'cleaning 'remove
           (clean (lambda (d e) (s+ "cannot write a new restore mark in " (part d) ": "
                                    (reason e)))))
     (list 'converting 'done 'checking-copy 'inspect-part same)
     (list 'converting 'failed 'cleaning 'remove
           (clean (lambda (d e) (s+ "cannot set WAL mode on " (part d) ": " (reason e)))))
     (list 'checking-copy 'whole 'owning 'own same)
     (list 'checking-copy 'whole-no-live 'placing 'rename same)
     (list 'checking-copy 'unsound 'cleaning 'remove
           (clean (lambda (d e) (s+ "the copy " (part d) " is not sound: " (unsound-why d e)))))
     ;; The old file's mode and owner (V3), before anything holds live.
     (list 'owning 'done 'holding 'hold same)
     (list 'owning 'not-owner 'holding 'hold (lambda (d e) (with-note d (not-owner-line d e))))
     (list 'owning 'failed 'cleaning 'remove
           (clean (lambda (d e) (s+ "cannot give " (part d) " the old file's mode: " (reason e)))))
     ;; The hold (V2): the probe again, the copy can take minutes (change
     ;; 7), and this time its lock is kept until the old file is aside.
     (list 'holding 'held 'scanning 'scan same)
     (list 'holding 'changed 'releasing 'release (clean (lambda (d e) (changed-line d))))
     (list 'holding 'busy 'cleaning 'remove (clean (lambda (d e) (in-use-line d))))
     (list 'holding 'read-only 'cleaning 'remove (clean read-only-line))
     (list 'holding 'cannot-open 'cleaning 'remove (clean cannot-open-line))
     (list 'holding 'gone 'cleaning 'remove (clean (lambda (d e) (gone-line d))))
     ;; The scan (F1, the owner's ruling of 2026-11-30): a program that has
     ;; the held file open holds no lock until it reads, and the hold does
     ;; not keep it out. One that has it open now refuses the run.
     (list 'scanning 'clear 'moving-sides 'move-sides same)
     (list 'scanning 'open 'releasing 'release (clean open-line))
     (list 'scanning 'unseen 'moving-sides 'move-sides (lambda (d e) (with-unseen d (reason e))))
     (list 'moving-sides 'done 'moving-aside 'rename same)
     (list 'moving-sides 'failed 'releasing 'release
           (clean (lambda (d e) (s+ "cannot move the side files of " (live d) " aside: " (reason e)))))
     (list 'moving-aside 'done 'releasing 'release (lambda (d e) (with-moved d)))
     (list 'moving-aside 'failed 'releasing 'release
           (clean (lambda (d e) (s+ "cannot move " (live d) " to " (aside d) ": " (reason e)))))
     ;; The release, while nothing is at live: its close cannot touch what
     ;; the rename into place will put there.
     (list 'releasing 'clear 'placing 'rename same)
     (list 'releasing 'left 'cleaning 'remove (clean-lines left-lines))
     (list 'releasing 'failed 'cleaning 'remove (clean-lines release-failed-lines))
     (list 'releasing 'let-go 'cleaning 'remove same)
     ;; Placing. A failure removes the copy like any other: no later run
     ;; places a part it did not copy.
     (list 'placing 'done 'syncing 'sync-directory same)
     (list 'placing 'taken 'cleaning 'remove (clean-lines taken-lines))
     (list 'placing 'failed 'cleaning 'remove (clean-lines placing-failed-lines))
     (list 'syncing 'done 'ended 'end (lambda (d e) (list 0 (append (notes d) (done-lines d)) '())))
     (list 'syncing 'failed 'ended 'end
           (lambda (d e)
             (list 1 (append (notes d) (done-lines d))
                   (list (s+ "cannot sync the directory " (dir d) ": "
                             (reason e) ": the restore may not survive a power cut")))))
     ;; Cleaning after a failure: the failure's lines stand.
     (list 'cleaning 'done 'ended 'end (lambda (d e) (failure d (d-pending d))))
     (list 'cleaning 'failed 'ended 'end
           (lambda (d e)
             (failure d (append (d-pending d)
                                (list (s+ "cannot remove the unfinished copy " (part d) ": "
                                          (reason e)))))))))

  ;; restore-machine : Machine
  (define restore-machine (make-machine restore-rows))

  ;;; Event kinds

  ;; restore-possible : (Listof (Pair StateKind (Listof EventKind)))
  ;; The event kinds restore-event-kind can answer in each state. Not read
  ;; off the rows: a kind here with no row is a gap, a row for a kind not
  ;; here is a listed-but-has-row problem.
  (define restore-possible
    '((locking held unlocked busy)
      (looking seen failed file-missing same-file live-dangling live-foreign sides-left)
      (inspecting-backup over-live no-live unreadable foreign newer damaged)
      (probing free busy read-only cannot-open gone sides-left)
      (removing-parts done failed)
      (copying done failed)
      (marking written no-table failed)
      (converting done failed)
      (checking-copy whole whole-no-live unsound)
      (owning done not-owner failed)
      (holding held changed busy read-only cannot-open gone)
      (scanning clear open unseen)
      (moving-sides done failed)
      (moving-aside done failed)
      (releasing clear left failed let-go)
      (placing done taken failed)
      (syncing done failed)
      (cleaning done failed)))

  ;; restore-cant-happen : (Listof (List StateKind EventKind String))
  (define restore-cant-happen
    (let ((universe (fold-left (lambda (acc entry)
                                 (fold-left (lambda (acc k) (if (memq k acc) acc (append acc (list k))))
                                            acc (cdr entry)))
                               '() restore-possible)))
      (apply append
             (map (lambda (entry)
                    (map (lambda (k)
                           (list (car entry) k
                                 (s+ "restore-event-kind never answers " (symbol->string k)
                                     " in " (symbol->string (car entry)))))
                         (filter (lambda (k) (not (memq k (cdr entry)))) universe)))
                  restore-possible))))

  ;; shape? : (Listof Any) (Listof (Any -> Boolean)) -> Boolean
  (define (shape? xs preds)
    (and (list? xs) (= (length xs) (length preds))
         (for-all (lambda (x p) (p x)) xs preds)))

  (define (header? h) (or (not h) (shape? h (list exact-int? exact-int? exact-int?))))
  (define (identity? x) (and x #t))
  (define (names? as)
    (and (list? as)
         (for-all (lambda (a) (and (pair? a) (string? (car a)) (cdr a) #t)) as)))
  (define (ids? ids) (and (list? ids) (= (length ids) 9)))
  (define (owner? o) (or (not o) (shape? o (list natural? natural? natural?))))
  (define (what? w) (and (memq w '(file directory)) #t))
  ;; pids? : Any -> Boolean     one natural or more, ascending, each once
  (define (pids? xs)
    (and (pair? xs) (for-all natural? xs)
         (let loop ((xs xs)) (or (null? (cdr xs)) (and (< (car xs) (cadr xs)) (loop (cdr xs)))))))

  ;; owner-agrees? : (List Ids Header Names Owner) -> Boolean
  ;; The owner is #f exactly when live's id is #f or dangling.
  (define (owner-agrees? xs)
    (let ((lid (list-ref (car xs) 1)) (owner (cadddr xs)))
      (eq? (not owner) (or (not lid) (dangling? lid)))))

  ;; answer? : CommandKind Any -> Boolean     a well-formed answer to the command
  (define (answer? cmd e)
    (and (pair? e) (symbol? (car e)) (list? (cdr e))
         (let ((k (car e)) (xs (cdr e)))
           (or (and (eq? k 'failed) (not (memq cmd '(probe hold scan))) (shape? xs (list string?)))
               (case cmd
                 ((lock) (and (memq k '(held busy unsupported)) (null? xs) #t))
                 ((look) (and (eq? k 'seen) (shape? xs (list ids? header? names? owner?))
                              (owner-agrees? xs)))
                 ((inspect-backup)
                  (and (eq? k 'read) (shape? xs (list exact-int? exact-int? string?))))
                 ((inspect-part)
                  (and (eq? k 'read)
                       (shape? xs (list symbol? exact-int? exact-int? string? boolean? boolean?))))
                 ((probe hold)
                  (case k
                    ((held not-a-database)
                     (if (eq? cmd 'probe)
                         (shape? xs (list boolean? boolean? boolean?))
                         (shape? xs (list identity?))))
                    ((busy cannot-open) (shape? xs (list string?)))
                    ((read-only) (shape? xs (list what?)))
                    ((gone) (null? xs))
                    (else #f)))
                 ((scan) (case k
                           ((clear) (null? xs))
                           ((open) (pids? xs))
                           ((unseen) (shape? xs (list string?)))
                           (else #f)))
                 ((mark) (and (memq k '(written no-table)) (null? xs) #t))
                 ((own) (or (and (eq? k 'done) (null? xs))
                            (and (eq? k 'not-owner) (shape? xs (list string?)))))
                 ((rename) (or (and (eq? k 'done) (null? xs))
                               (and (eq? k 'taken) (shape? xs (list string?)))))
                 ((release) (and (eq? k 'released) (shape? xs (list boolean? boolean? boolean? boolean?))))
                 ((remove copy set-wal move-sides sync-directory) (and (eq? k 'done) (null? xs)))
                 (else #f))))))

  ;; foreign-header? : (U #f (List Integer Integer Integer)) -> Boolean
  ;; R1: SQLite's header, and neither Techo's id nor an empty file's.
  (define (foreign-header? h)
    (and h
         (not (= (car h) techo-application-id))
         (not (and (= (car h) 0) (= (cadr h) 0) (<= (caddr h) 1)))))

  ;; part-whole? : Data Event -> Boolean
  (define (part-whole? d e)
    (and (eq? (car e) 'read)
         (eq? (list-ref e 1) 'wal)
         (= (list-ref e 2) techo-application-id)
         (= (list-ref e 3) (d-version d))
         (string=? (list-ref e 4) "ok")
         (not (list-ref e 5))
         (not (list-ref e 6))))

  ;; probe-kind : Event -> EventKind
  (define (probe-kind e)
    (case (car e)
      ((held not-a-database) (if (or (cadr e) (cadddr e)) 'sides-left 'free))
      (else (car e))))

  ;; restore-event-kind : State Event -> EventKind
  ;; The kind the table steps on, from the shell's answer and the state's
  ;; data. Raises, who restore-step, on an answer that is not one to the
  ;; state's command, and on ended.
  (define (restore-event-kind s e)
    (let ((cmd (car (restore-command s))) (d (cdr s)))
      (when (eq? cmd 'end)
        (assertion-violation 'restore-step "an ended run takes no event" s e))
      (unless (answer? cmd e)
        (assertion-violation 'restore-step "not an answer to the state's command"
                             (car s) e))
      (case (car s)
        ((locking) (case (car e) ((held) 'held) ((busy) 'busy) (else 'unlocked)))
        ((looking)
         (if (eq? (car e) 'failed)
             'failed
             (let ((d (with-seen d e)))
               (cond ((not (file-id d)) 'file-missing)
                     ((same-file-kind d) 'same-file)
                     ((dangling? (live-id d)) 'live-dangling)
                     ((and (live-there? d) (foreign-header? (seen-header d))) 'live-foreign)
                     ((and (not (live-there? d)) (or (seen-id d 2) (seen-id d 4))) 'sides-left)
                     (else 'seen)))))
        ((inspecting-backup)
         (if (eq? (car e) 'failed)
             'unreadable
             (let ((id (cadr e)) (v (caddr e)) (check (cadddr e)))
               (cond ((or (not (= id techo-application-id)) (< v 1)) 'foreign)
                     ((> v (latest d)) 'newer)
                     ((not (string=? check "ok")) 'damaged)
                     ((live-there? d) 'over-live)
                     (else 'no-live)))))
        ((checking-copy)
         (cond ((not (part-whole? d e)) 'unsound)
               ((live-there? d) 'whole)
               (else 'whole-no-live)))
        ((probing) (probe-kind e))
        ((holding)
         (case (car e)
           ((held not-a-database) (if (equal? (cadr e) (live-id d)) 'held 'changed))
           (else (car e))))
        ((moving-aside) (if (eq? (car e) 'taken) 'failed (car e)))
        ((releasing)
         (cond ((d-pending d) 'let-go)
               ((eq? (car e) 'failed) 'failed)
               ((exists (lambda (x) x) (cdr e)) 'left)
               (else 'clear)))
        (else (car e)))))

  ;;; The steps

  ;; restore-start : RestoreInput -> State
  ;; Raises an assertion violation, who restore-start, on anything else.
  (define (restore-start in)
    (unless (input? in)
      (assertion-violation 'restore-start "not a RestoreInput" in))
    (cons 'locking (mk in #f #f #f #f #f #f #f)))

  ;; restore-step : State Event -> (values State Command)
  ;; The next state, and its command. An assertion violation, who
  ;; restore-step, for an answer that is not one to the state's command or a
  ;; state that has ended.
  (define (restore-step s e)
    (let ((kind (restore-event-kind s e)))
      (let-values (((next ignored) (machine-step restore-machine s (cons kind e))))
        (values next (restore-command next)))))

  ;; restore-ended? : State -> Boolean
  (define (restore-ended? s) (and (pair? s) (eq? (car s) 'ended)))

  ;; restore-result : State -> Result
  ;; Raises, who restore-result, on a state that has not ended.
  (define (restore-result s)
    (unless (restore-ended? s)
      (assertion-violation 'restore-result "the run has not ended" s))
    (cdr s))

  ;;; The document

  (define (table-line cells)
    (string-append "| " (fold-left (lambda (acc c) (string-append acc " | " c))
                                  (car cells) (cdr cells))
                   " |\n"))

  ;; restore-document : -> String
  ;; The text of .plans/machines/restore.md, rendered from the table.
  (define (restore-document)
    (string-append
     "# The restore machine\n\n"
     "Generated from the table in `src/techo/restore-steps.sls`. Do not edit.\n"
     "Regenerate with `scripts/guix-env make machines`; "
     "a test fails when this file differs.\n\n"
     "`techo restore FILE`, with every other program that uses the database\n"
     "stopped. Each state waits for one command's answer; the library's header\n"
     "is the shell's contract. The run first locks the database's directory,\n"
     "which every other techo command that opens the database holds shared\n"
     "while it runs; where the directory cannot be locked, the run goes on and\n"
     "says so. Before the copy, nothing changes but the dead parts of earlier\n"
     "runs, removed only while the lock is held, and what the probe's lock does\n"
     "as SQLite's own recovery: a `-wal` beside the live file is folded into\n"
     "it, whoever's it is, and a hot journal rolled back. Until the copy is in\n"
     "place, every failure after the copy began removes it (`cleaning`),\n"
     "letting go of the hold first (`releasing`); a failed sync leaves the\n"
     "placed copy and ends 1. From the hold until the release, every\n"
     "connection that takes a lock on the old file, or has one, is refused;\n"
     "the scan (`scanning`) refuses the run when another program has the file\n"
     "open without a lock. Not seen, and so not kept out: a program that opens\n"
     "the file after the scan and before the move aside, and a process the\n"
     "scan cannot look into (another user's, when not root; one on the host\n"
     "or in another container). Such a program writes the old file's frames\n"
     "by name beside the restored copy. Over a file that is no database the\n"
     "hold holds nothing; the scan runs all the same. The release comes while\n"
     "nothing is at the live name, and the copy is placed after it. A part an\n"
     "earlier run left is never placed: no path reaches `placing` but through\n"
     "`copying`, and the part's name is the run's own.\n\n"
     "```mermaid\n"
     (machine->mermaid restore-machine)
     "```\n\n"
     "## The rows\n\n"
     "Any other pair cannot happen: the step raises.\n\n"
     (table-line '("State" "Event" "Next" "Command"))
     "|---|---|---|---|\n"
     (apply string-append
            (map (lambda (r)
                   (table-line (map symbol->string
                                    (list (car r) (cadr r) (caddr r) (cadddr r)))))
                 restore-rows))))
)

#!r6rs
;;; (techo restore-steps): `techo restore FILE` as a table and its pure step
;;; (slice 9a; ADR-0007, ADR-0009 and ADR-0012, amended 2026-11-30). Nothing
;;; here opens a file, calls SQLite or reads a clock: the shell performs each
;;; command and answers with what happened, and every line the person reads
;;; is made here.
;;;
;;; The shell's loop
;;; ----------------
;;;   (let loop ((s (restore-start input)))
;;;     (if (restore-ended? s)
;;;         (restore-result s)            ; (status out err): print, exit
;;;         (let-values (((next cmd) (restore-step s (perform (restore-command s)))))
;;;           (loop next))))
;;; restore-step answers the next state's command too; restore-command gives
;;; it again from the state.
;;;
;;; RestoreInput: (List file live latest stamp)
;;;   file    String, FILE as given; a relative one is the shell's to open
;;;   live    String, TECHO_DB_PATH: absolute, no trailing slash
;;;   latest  Positive-Integer, this binary's latest schema version
;;;   stamp   String, non-empty, no "/": the UTC time of this run. The old
;;;           file is set aside as <live>.before-restore-<stamp>. The shell
;;;           makes it new each run (milliseconds); a name already taken
;;;           fails the rename that never replaces, and nothing is lost.
;;;
;;; The names, from live (written <live>... below):
;;;   <live>-wal <live>-shm <live>-journal          the live file's side files
;;;   <live>.part, and its -journal, -wal, -shm     the copy and its side files
;;;   <live>.before-restore-<stamp>, and its -shm   where the old file goes
;;;   the live file's directory                     what is synced
;;;
;;; Result: (List Status (Listof String) (Listof String)): the exit status, 0
;;; or 1; the lines for standard output; for standard error (the shell puts
;;; "techo: " before each, as search-rebuild does).
;;;
;;; The commands (kind . data), all data plain strings
;;; ---------------------------------------------------
;;;   (look file live live-wal live-shm live-journal part part-journal
;;;         part-wal part-shm aside-prefix)
;;;       Changes nothing and opens nothing with SQLite. For each of the
;;;       nine names, in that order: #f when lstat finds nothing there, else
;;;       its Identity: (device inode) from stat, following links, or
;;;       (dangling <name>) for a link to nothing. Equal identities are one
;;;       file. LIVE's header: its first 100 bytes, when they begin
;;;       "SQLite format 3\0", read as unsigned big-endian 32-bit integers:
;;;       (application-id user-version page-count), from offsets 68, 60 and
;;;       28; else #f (no file, shorter, not SQLite, unreadable). Every name
;;;       in live's directory that begins with aside-prefix, as
;;;       (name . Identity), name joined to the directory as aside-prefix is.
;;;   (inspect-backup file)
;;;       Open FILE read-only; application_id, user_version, and the first
;;;       row of PRAGMA quick_check; close. Writes nothing beside FILE.
;;;   (probe live live-wal live-shm live-journal)
;;;       The lock probe. Open live read-write with no busy wait, never
;;;       creating it; check it can be written (the doorway's write-problem:
;;;       SQLite opens read-only in silence, and then every lock is free);
;;;       take the exclusive lock (refused beside an idle server too), which
;;;       folds a leftover -wal and rolls back a hot -journal; close. Then
;;;       look whether something is at each side name.
;;;   (inspect-part part part-journal part-wal)
;;;       Open the part read-only: journal_mode, application_id,
;;;       user_version, quick_check's first row; close so that no -wal is
;;;       left by the inspection itself. Then look at the two side names.
;;;   (remove part part-journal part-wal part-shm)
;;;       Remove each name that is there, in this order. None there is done.
;;;   (copy file part)
;;;       VACUUM INTO part, on a read-only connection to FILE. It refuses a
;;;       part that is there: the table removes it first.
;;;   (mark part)
;;;       Open part read-write. When it has the `restores` table, set its
;;;       mark to a new random integer, 1 to 2^63 - 1, drawn by the shell
;;;       (chez-sodium); close.
;;;   (set-wal part)
;;;       Open part read-write, PRAGMA journal_mode = WAL, close. The table
;;;       marks before it sets WAL, so the copy's last write is the switch:
;;;       a part in WAL is one whose copy and mark both finished, and the
;;;       check of the copy reads WAL as "whole".
;;;   (rename from to)
;;;       Rename without replacing (renameat2 RENAME_NOREPLACE, or link then
;;;       unlink). Used for <live>-shm and live to their set-aside names, and
;;;       the part to live.
;;;   (sync-directory dir)
;;;       fsync the directory.
;;;   (end status out err)
;;;       The Result: print, and exit with status. No event follows.
;;;
;;; The events (kind . data): the shell's raw answer to the command
;;; ----------------------------------------------------------------
;;;   look            (seen ids header asides)
;;;                     ids    a list of nine: #f or an Identity, in the
;;;                            command's order
;;;                     header #f or (List Integer Integer Integer)
;;;                     asides (Listof (Pair String Identity))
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
;;;                   (read-only)            the file cannot be written
;;;                   (cannot-open reason)   any other failure to open
;;;                   (gone)                 nothing is at live
;;;   inspect-part    (read mode application-id user-version check
;;;                         journal? wal?)
;;;                     mode, a symbol: journal_mode in lower case (wal,
;;;                     delete, ...); then as inspect-backup; then is
;;;                     something at the part's -journal, -wal (booleans)
;;;                   (failed reason)
;;;   mark            (written) (no-table) (failed reason)
;;;   remove, copy, set-wal, rename, sync-directory
;;;                   (done) (failed reason)
;;; A reason is a string. Any other answer is refused by restore-step, an
;;; assertion violation, who restore-step.
;;;
;;; The table sorts each answer into an event kind (restore-event-kind) and
;;; steps on it. In order:
;;;   looking          failed; file-missing (FILE's id #f); same-file
;;;                    (FILE's identity is live's, the part's or a set-aside
;;;                    file's); live-foreign (R1: live's header is SQLite's,
;;;                    its id neither Techo's nor 0 with version 0 and at
;;;                    most one page; no header goes on, and so does any
;;;                    version of Techo's); sides-left (no live file, and
;;;                    something at its -wal or -journal: change 5; a -shm
;;;                    alone is none: with no -wal, SQLite resets a -shm at
;;;                    the first open); seen
;;;   inspecting-backup unreadable; foreign (id not Techo's, or version
;;;                    below 1); newer (above latest); damaged (check not
;;;                    "ok"); then by the look: over-live (a live file);
;;;                    no-live
;;;   checking-copy    whole (a live file to set aside), whole-no-live,
;;;                    unsound. Whole: read, mode wal, Techo's id, the
;;;                    backup's version, check "ok", no -journal, no -wal.
;;;   probing          held or not-a-database: sides-left when a -wal or
;;;                    -journal is left, else free; busy; read-only;
;;;                    cannot-open; gone
;;;   probing-again    as probing, but free-shm when a -shm is left
;;;   the rest         the answer's own kind
;;;
;;; The run
;;; -------
;;; Look; refuse on what the look shows. Inspect FILE; refuse it unless it
;;; is Techo's, not newer, sound. A live file: probe (refuse busy,
;;; read-only, cannot-open, gone, a side file left), remove any part,
;;; copy, mark, set WAL, check the copy, probe again (change 7), move a
;;; -shm aside, move the live file aside, rename the copy in, sync. No live
;;; file: the same with no probe and nothing to set aside.
;;; There is no resume (the owner, 2026-11-30, replacing change 4): a part
;;; an earlier run left, whole or not, may be a copy of another FILE, so it
;;; is always removed with its side files, and FILE copied again. Only a
;;; part this run copied is ever placed: no path reaches placing but
;;; through copying.
;;; Before the copy, a refusal changes nothing. After the copy began, every
;;; failure removes the part's files (cleaning), the rename into place
;;; included; there nothing is at live, and the lines say so and to run
;;; restore again.
;;; An ending that leaves nothing at live names every database set aside
;;; beside it that the look saw, and this run's own: every ending, when
;;; the look found no live file; a failed rename into place, always (a
;;; stopped run may have set the first one aside).
(library (techo restore-steps)
  (export restore-machine restore-start restore-step restore-ended?
          restore-result restore-command restore-event-kind restore-possible
          restore-cant-happen restore-document)
  (import (rnrs)
          (techo machine)
          (only (techo migrations) techo-application-id))

  (define (s+ . xs) (apply string-append xs))
  (define (exact-int? x) (and (integer? x) (exact? x)))

  ;;; The input and the names

  (define (in-file in) (list-ref in 0))
  (define (in-live in) (list-ref in 1))
  (define (in-latest in) (list-ref in 2))
  (define (in-stamp in) (list-ref in 3))

  (define (has-char? s c)
    (exists (lambda (x) (char=? x c)) (string->list s)))

  ;; input? : Any -> Boolean
  (define (input? in)
    (and (list? in) (= (length in) 4)
         (string? (in-file in)) (> (string-length (in-file in)) 0)
         (string? (in-live in)) (> (string-length (in-live in)) 1)
         (char=? (string-ref (in-live in) 0) #\/)
         (not (char=? (string-ref (in-live in) (- (string-length (in-live in)) 1)) #\/))
         (exact-int? (in-latest in)) (> (in-latest in) 0)
         (string? (in-stamp in)) (> (string-length (in-stamp in)) 0)
         (not (has-char? (in-stamp in) #\/))))

  ;; directory-of : String -> String     an absolute path's directory
  (define (directory-of path)
    (let loop ((i (- (string-length path) 1)))
      (cond ((< i 0) ".")
            ((char=? (string-ref path i) #\/) (if (= i 0) "/" (substring path 0 i)))
            (else (loop (- i 1))))))

  ;;; State data
  ;;
  ;; Every state but ended carries (input seen version moved? pending):
  ;;   input     the RestoreInput
  ;;   seen      the look's answer's data (ids header asides), #f before it
  ;;   version   FILE's version, #f before it is read
  ;;   moved?    #t once this run moved the live file aside
  ;;   pending   cleaning's error lines, #f elsewhere
  ;; ended carries the Result.

  (define (mk input seen version moved? pending)
    (list input seen version moved? pending))
  (define (d-input d) (list-ref d 0))
  (define (d-seen d) (list-ref d 1))
  (define (d-version d) (list-ref d 2))
  (define (d-moved? d) (list-ref d 3))
  (define (d-pending d) (list-ref d 4))

  (define (with-seen d e) (mk (d-input d) (cdr e) (d-version d) (d-moved? d) (d-pending d)))
  (define (with-version d v) (mk (d-input d) (d-seen d) v (d-moved? d) (d-pending d)))
  (define (with-moved d) (mk (d-input d) (d-seen d) (d-version d) #t (d-pending d)))
  (define (with-pending d lines) (mk (d-input d) (d-seen d) (d-version d) (d-moved? d) lines))

  ;; The names of a state's data
  (define (file d) (in-file (d-input d)))
  (define (live d) (in-live (d-input d)))
  (define (latest d) (in-latest (d-input d)))
  (define (live-wal d) (s+ (live d) "-wal"))
  (define (live-shm d) (s+ (live d) "-shm"))
  (define (live-journal d) (s+ (live d) "-journal"))
  (define (part d) (s+ (live d) ".part"))
  (define (part-journal d) (s+ (part d) "-journal"))
  (define (part-wal d) (s+ (part d) "-wal"))
  (define (part-shm d) (s+ (part d) "-shm"))
  (define (aside-prefix d) (s+ (live d) ".before-restore-"))
  (define (aside d) (s+ (aside-prefix d) (in-stamp (d-input d))))
  (define (aside-shm d) (s+ (aside d) "-shm"))

  ;; The look's facts: ids in the command's order
  (define (seen-id d i) (list-ref (car (d-seen d)) i))
  (define (seen-header d) (cadr (d-seen d)))
  (define (seen-asides d) (caddr (d-seen d)))
  (define (file-id d) (seen-id d 0))
  (define (live-id d) (seen-id d 1))
  (define (part-id d) (seen-id d 5))
  (define (live-there? d) (and (live-id d) #t))

  ;;; The commands

  ;; restore-command : State -> Command
  ;; The command the state asks the shell to perform; at ended, (end . Result).
  (define (restore-command s)
    (let ((d (cdr s)))
      (case (car s)
        ((looking)
         (list 'look (file d) (live d) (live-wal d) (live-shm d) (live-journal d)
               (part d) (part-journal d) (part-wal d) (part-shm d) (aside-prefix d)))
        ((inspecting-backup) (list 'inspect-backup (file d)))
        ((checking-copy)
         (list 'inspect-part (part d) (part-journal d) (part-wal d)))
        ((probing probing-again)
         (list 'probe (live d) (live-wal d) (live-shm d) (live-journal d)))
        ((removing-part cleaning)
         (list 'remove (part d) (part-journal d) (part-wal d) (part-shm d)))
        ((copying) (list 'copy (file d) (part d)))
        ((marking) (list 'mark (part d)))
        ((converting) (list 'set-wal (part d)))
        ((moving-shm-aside) (list 'rename (live-shm d) (aside-shm d)))
        ((moving-aside) (list 'rename (live d) (aside d)))
        ((placing) (list 'rename (part d) (live d)))
        ((syncing) (list 'sync-directory (directory-of (live d))))
        ((ended) (cons 'end d))
        (else (assertion-violation 'restore-command "not a state" s)))))

  ;;; The lines

  (define (reason e) (cadr e))

  ;; side-file? : String -> Boolean     a name that is a side file, not a database
  (define (side-file? name)
    (exists (lambda (suf)
              (let ((n (string-length name)) (k (string-length suf)))
                (and (>= n k) (string=? suf (substring name (- n k) n)))))
            '("-shm" "-wal" "-journal")))

  ;; earlier-aside-lines : Data -> (Listof String)
  ;; The databases the look saw set aside beside live.
  (define (earlier-aside-lines d)
    (if (d-seen d)
        (map (lambda (a) (s+ "an earlier restore set a database aside at " (car a)))
             (filter (lambda (a) (not (side-file? (car a)))) (seen-asides d)))
        '()))

  ;; aside-lines : Data -> (Listof String)
  ;; With no live file at the look, the databases set aside beside it.
  (define (aside-lines d)
    (if (and (d-seen d) (not (live-there? d))) (earlier-aside-lines d) '()))

  (define (migrate-lines d)
    (if (< (d-version d) (latest d))
        (list (s+ "the backup is at version " (number->string (d-version d))
                  " and this binary at " (number->string (latest d))
                  ": run `techo migrate`"))
        '()))

  (define (old-aside-line d) (s+ "the old database is at " (aside d)))

  ;; done-lines : Data -> (Listof String)     what a placed restore says
  (define (done-lines d)
    (append (list (s+ "restored " (file d) " to " (live d)))
            (if (d-moved? d) (list (old-aside-line d)) '())
            (aside-lines d)
            (migrate-lines d)))

  ;; failure : Data (Listof String) -> Result
  ;; A failing ending. When it leaves nothing at live (none at the look, or
  ;; this run moved it aside), the databases set aside follow the lines.
  (define (failure d lines)
    (list 1 '()
          (append lines
                  (if (and (d-seen d) (or (not (live-there? d)) (d-moved? d)))
                      (earlier-aside-lines d)
                      '()))))

  ;; placing-failed-lines : Data Event -> (Listof String)
  ;; The rename into place failed: nothing is at live.
  (define (placing-failed-lines d e)
    (append (list (s+ "cannot put " (part d) " at " (live d) ": " (reason e)))
            (if (d-moved? d) (list (old-aside-line d)) '())
            (list (s+ "nothing is at " (live d) " now: run restore again"))))

  (define (in-use-line d)
    (s+ (live d) ": the database is in use: stop the server first"))
  (define (read-only-line d)
    (s+ "cannot write " (live d)
        ", so cannot tell whether a server holds it: run restore as the server's user"))
  (define (cannot-open-line d e) (s+ "cannot open " (live d) ": " (reason e)))
  (define (gone-line d) (s+ (live d) " went away while restore ran: run restore again"))
  ;; probe-sides-line : Data Event -> String     e is (held|not-a-database w s j)
  (define (probe-sides-line d e)
    (s+ (if (cadr e) (live-wal d) (live-journal d)) " is left beside " (live d)
        ": move it away, then run restore again"))

  (define (same-file-line d)
    (let ((id (file-id d)))
      (cond ((equal? id (live-id d))
             (s+ (file d) " is the database at TECHO_DB_PATH: give restore a backup"))
            ((equal? id (part-id d))
             (s+ (file d) " is restore's own unfinished copy: give restore a backup"))
            (else
             (s+ (file d) " was set aside by an earlier restore:"
                 " copy it to another name, then restore the copy")))))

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

  ;; restore-rows : (Listof Row)
  ;; Row is (state event next command update), as (techo machine) takes it;
  ;; the command is the next state's.
  (define restore-rows
    (list
     ;; Looking at the disk: nothing is opened, nothing changes.
     (list 'looking 'seen 'inspecting-backup 'inspect-backup with-seen)
     (list 'looking 'failed 'ended 'end
           (refuse (lambda (d e) (s+ "cannot look at " (live d) " and " (file d) ": "
                                     (reason e)))))
     (list 'looking 'file-missing 'ended 'end
           (refuse-seen (lambda (d e) (s+ (file d) ": no such file"))))
     (list 'looking 'same-file 'ended 'end
           (refuse-seen (lambda (d e) (same-file-line d))))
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
     (list 'inspecting-backup 'no-live 'removing-part 'remove version-of)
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
     (list 'probing 'free 'removing-part 'remove same)
     (list 'probing 'busy 'ended 'end (refuse (lambda (d e) (in-use-line d))))
     (list 'probing 'read-only 'ended 'end (refuse (lambda (d e) (read-only-line d))))
     (list 'probing 'cannot-open 'ended 'end (refuse cannot-open-line))
     (list 'probing 'gone 'ended 'end (refuse (lambda (d e) (gone-line d))))
     (list 'probing 'sides-left 'ended 'end (refuse probe-sides-line))
     ;; The copy.
     (list 'removing-part 'done 'copying 'copy same)
     (list 'removing-part 'failed 'ended 'end
           (refuse (lambda (d e) (s+ "cannot remove " (part d) " left by an earlier restore: "
                                     (reason e)))))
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
     (list 'checking-copy 'whole 'probing-again 'probe same)
     (list 'checking-copy 'whole-no-live 'placing 'rename same)
     (list 'checking-copy 'unsound 'cleaning 'remove
           (clean (lambda (d e) (s+ "the copy " (part d) " is not sound: " (unsound-why d e)))))
     ;; Placing: the probe again, the copy can take minutes (change 7).
     (list 'probing-again 'free 'moving-aside 'rename same)
     (list 'probing-again 'free-shm 'moving-shm-aside 'rename same)
     (list 'probing-again 'busy 'cleaning 'remove (clean (lambda (d e) (in-use-line d))))
     (list 'probing-again 'read-only 'cleaning 'remove (clean (lambda (d e) (read-only-line d))))
     (list 'probing-again 'cannot-open 'cleaning 'remove (clean cannot-open-line))
     (list 'probing-again 'gone 'cleaning 'remove (clean (lambda (d e) (gone-line d))))
     (list 'probing-again 'sides-left 'cleaning 'remove (clean probe-sides-line))
     (list 'moving-shm-aside 'done 'moving-aside 'rename same)
     (list 'moving-shm-aside 'failed 'cleaning 'remove
           (clean (lambda (d e) (s+ "cannot move " (live-shm d) " to " (aside-shm d) ": "
                                    (reason e)))))
     (list 'moving-aside 'done 'placing 'rename (lambda (d e) (with-moved d)))
     (list 'moving-aside 'failed 'cleaning 'remove
           (clean (lambda (d e) (s+ "cannot move " (live d) " to " (aside d) ": " (reason e)))))
     ;; Nothing is at live now. A failure removes the copy like any other:
     ;; no later run places a part it did not copy.
     (list 'placing 'done 'syncing 'sync-directory same)
     (list 'placing 'failed 'cleaning 'remove
           (lambda (d e) (with-pending d (placing-failed-lines d e))))
     (list 'syncing 'done 'ended 'end (lambda (d e) (list 0 (done-lines d) '())))
     (list 'syncing 'failed 'ended 'end
           (lambda (d e)
             (list 1 (done-lines d)
                   (list (s+ "cannot sync the directory " (directory-of (live d)) ": "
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
    '((looking seen failed file-missing same-file live-foreign sides-left)
      (inspecting-backup over-live no-live unreadable foreign newer damaged)
      (probing free busy read-only cannot-open gone sides-left)
      (removing-part done failed)
      (copying done failed)
      (marking written no-table failed)
      (converting done failed)
      (checking-copy whole whole-no-live unsound)
      (probing-again free free-shm busy read-only cannot-open gone sides-left)
      (moving-shm-aside done failed)
      (moving-aside done failed)
      (placing done failed)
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
  (define (asides? as)
    (and (list? as)
         (for-all (lambda (a) (and (pair? a) (string? (car a)) (cdr a) #t)) as)))
  (define (ids? ids) (and (list? ids) (= (length ids) 9)))

  ;; answer? : CommandKind Any -> Boolean     a well-formed answer to the command
  (define (answer? cmd e)
    (and (pair? e) (symbol? (car e)) (list? (cdr e))
         (let ((k (car e)) (xs (cdr e)))
           (or (and (eq? k 'failed) (not (eq? cmd 'probe)) (shape? xs (list string?)))
               (case cmd
                 ((look) (and (eq? k 'seen) (shape? xs (list ids? header? asides?))))
                 ((inspect-backup)
                  (and (eq? k 'read) (shape? xs (list exact-int? exact-int? string?))))
                 ((inspect-part)
                  (and (eq? k 'read)
                       (shape? xs (list symbol? exact-int? exact-int? string? boolean? boolean?))))
                 ((probe)
                  (case k
                    ((held not-a-database) (shape? xs (list boolean? boolean? boolean?)))
                    ((busy cannot-open) (shape? xs (list string?)))
                    ((read-only gone) (null? xs))
                    (else #f)))
                 ((mark) (and (memq k '(written no-table)) (null? xs) #t))
                 ((remove copy set-wal rename sync-directory) (and (eq? k 'done) (null? xs)))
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

  ;; probe-kind : Event Boolean -> EventKind
  (define (probe-kind e again?)
    (case (car e)
      ((held not-a-database)
       (cond ((or (cadr e) (cadddr e)) 'sides-left)
             ((and again? (caddr e)) 'free-shm)
             (else 'free)))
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
        ((looking)
         (if (eq? (car e) 'failed)
             'failed
             (let* ((d (with-seen d e)) (fid (file-id d)))
               (cond ((not fid) 'file-missing)
                     ((or (equal? fid (live-id d)) (equal? fid (part-id d))
                          (exists (lambda (a) (equal? fid (cdr a))) (seen-asides d)))
                      'same-file)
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
        ((probing) (probe-kind e #f))
        ((probing-again) (probe-kind e #t))
        (else (car e)))))

  ;;; The steps

  ;; restore-start : RestoreInput -> State
  ;; Raises an assertion violation, who restore-start, on anything else.
  (define (restore-start in)
    (unless (input? in)
      (assertion-violation 'restore-start "not a RestoreInput" in))
    (cons 'looking (mk in #f #f #f #f)))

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
     "`techo restore FILE`, with the server stopped. Each state waits for one\n"
     "command's answer; the library's header is the shell's contract. Before\n"
     "the copy, nothing changes. After it began, every failure removes the\n"
     "copy (`cleaning`). A part an earlier run left is removed, never placed:\n"
     "no path reaches `placing` but through `copying`.\n\n"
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

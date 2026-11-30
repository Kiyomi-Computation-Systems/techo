# Slice 9a: backup and restore

Date: 2026-11-29
Status: planned and reviewed 2026-11-29 (the last section: where it and the
text above disagree, the review wins); not built. The owner decided B1 to
B11 on 2026-11-29 and R1 to R8 on 2026-11-30, each as recommended. It follows
[slice 8](2026-11-29-slice-8-change-feed.md), merged as #26.
[Slice 9b](#not-in-this-slice) is the image.
Records: ADR-0009 (backup is a CLI command), ADR-0004 (the feed's cursor),
ADR-0012 (what `serve` and `migrate` check), ADR-0007 (a table for what has
states). Each is amended by this slice.
Spike: [the report](research/2026-11-29-slice-9-backup-and-image.md).

## What this slice does

A person can back up a running Techo with one command and put a backup back
with another. A client that syncs by the feed is told, every time, that a
restore happened.

## Decided (the owner, 2026-11-29)

| | Decision |
|---|---|
| B1 | Slice 9 is two: 9a backup and restore, 9b the image. |
| B2 | `techo backup PATH` runs `VACUUM INTO`, to a temporary name, renamed when whole. |
| B3 | `techo restore FILE` is a command: it converts to WAL, moves the old files aside, and refuses when a server holds the database. |
| B4 | A restore mark in a one-row table, carried in every cursor: random, not a count. The digest covers the whole change row. |
| B5 | A backup does not rebuild the search index unless asked, by a flag. The guide says what that means. |
| B6 | Techo's hot-journal line is fixed. |
| B7 to B10 | The image's (one compiled program, `guix pack`, built on the owner's machine and sent to ghcr when wanted, `techo health`, `--init`): slice 9b. |
| B11 | ADR-0001 and ADR-0009 get their lost text back. Done, `37888ec`. |

## The design

### `techo backup PATH [--scrub]`

A process of its own, beside a running server or without one.

1. `check-db` on `TECHO_DB_PATH`, as `search rebuild` does: a file `serve`
   would refuse is not backed up.
2. Refuse when anything is at `PATH`. Never overwrite.
3. Remove `PATH.part` and `PATH.part-journal` when a killed run left them.
4. `VACUUM INTO 'PATH.part'`, on a read-only connection.
5. With `--scrub`: open `PATH.part` read-write and run the store's
   `rebuild-index!` in it, so the copy holds no word of a purged node. The
   live file is not touched and no write waits.
6. Rename `PATH.part` to `PATH`. Sync the directory.
7. Print `backed up to PATH: N nodes, M bytes`.

- The backup is one file, in rollback mode, with no `-wal`. `serve` refuses
  it by its mode, which is right: it is a backup, not the live file.
- Exit 0 done; 1 refused or failed, with a line, and no `PATH`; 2 the
  command line.
- A failure after step 4 removes `PATH.part`.

### `techo restore FILE`

With the server stopped. `TECHO_DB_PATH` is where it goes.

1. Look at `FILE`, read-only: Techo's (application id), not newer than this
   binary, passes `quick_check`. Else refuse. An older one is accepted: the
   last line says to run `techo migrate`.
2. When the live file exists: open it read-write with no wait and take an
   exclusive lock. Refused means a server or another program holds it:
   `the database is in use: stop the server first`, exit 1. Held, it also
   folds a leftover `-wal` into the old file. Close.
3. Remove `LIVE.part` and its journal when a killed run left them.
4. `VACUUM INTO 'LIVE.part'` from `FILE`. `FILE` is never written, so it can
   be restored again.
5. In `LIVE.part`: set WAL; when it has the `restores` table, write a new
   random mark. Close.
6. Move the live file, and a `-wal` and `-shm` if any are left, to
   `LIVE.before-restore` and its two. Refuse at step 1 when
   `LIVE.before-restore` is already there: the person removes it first.
7. Rename `LIVE.part` to `LIVE`. Sync the directory.
8. Print what was restored and where the old file is.

**It is a table** (ADR-0007): states for each step done, events for each
step's outcome, a pure step function, and the shell performs the commands,
as `migrate` is built. A kill between any two steps leaves one of: nothing
changed; a `.part` (removed by the next run); the old file moved aside and
no live file (the next run finds no live file and carries on; `serve` says
the file is missing). No state leaves a file that opens and is wrong.

The lock at step 2 sees one moment. A server started during a restore is
the operator's error; the guide says so.

### The restore mark, and the cursor

- **Migration 10:**
  `CREATE TABLE restores (id INTEGER PRIMARY KEY CHECK (id = 1), mark INTEGER NOT NULL) STRICT`,
  and one row, mark 0.
- `techo restore` writes a random mark, 1 to 2^63 - 1, from chez-sodium's
  random bytes. Restoring one backup twice gives two marks.
- **The cursor is 64 hex digits:** the resume seq, the page's newest seq,
  the digest, the mark. The feed's read job reads the mark in its own
  transaction (5 µs).
- **The verdict:** a cursor whose mark is not the file's is expired. The
  zero cursor is 64 zeros and never expires, whatever the mark.
- **A cursor of 48 hex digits,** slice 8's, is a `410`, not a `400`: a
  client that holds one syncs again once.
- **The digest covers the whole row:** seq, created, node, revision, then
  the op, the type and the target, each led by its length in one byte, 0
  for NULL. Without the lengths, an op and a type could run together.
- A restore by the command expires every cursor: the three windows of
  slice 8's E5 close. A file swapped by hand keeps its mark; the digest
  still catches what it caught. The guide says to use the command.

### The hot-journal line (B6)

Today: "an interrupted write is still in the database: open it once with
`sqlite3`, then run `techo migrate` again". On a backup killed part way that
gives an empty database with every table. With B2 no partial file ever has
the name the person chose, so the case is now a live file in rollback mode
that a kill interrupted. The line becomes: "an interrupted write is still in
the database: if this file is a copy or a backup that did not finish, do not
use it; else open it once with `sqlite3`, then run `techo migrate` again".
And `migrate` refuses to fill a file of 0 bytes that has a journal beside
it.

### Syncing a directory

Chez has no `fsync`. One foreign procedure on libc's, in the shell, in a new
`(techo files)` with rename, exists and remove. Not a new dependency: libc
is Chez's own. Without it a power cut just after `backup` says "done" can
lose the name.

## What a person may rely on

- A backup is whole or absent. No file named `PATH` is ever partial.
- A backup taken beside a running server is one moment of it.
- A restore leaves the old database beside the new one.
- After `techo restore`, every client's cursor gets a `410`.
- `techo restore` never writes the backup file.

## Tasks

0. **Records** (the foreman): ADR-0009 amended (the two commands, the
   temporary name, `--scrub`); ADR-0004 amended (the cursor's fourth part,
   the digest's fields, slice 8's cursor is a `410`); ADR-0012 amended (the
   0-byte file with a journal); schema.md (migration 10); constraints.
1. **The feed's pure library** (Sonnet): `row-digest` with type and target;
   the 64-digit cursor; `parse-cursor` answers a form for the old 48;
   `cursor-verdict` takes the file's mark. Known answers computed apart.
2. **Migration 10 and the store** (Opus): the table; `restore-mark`,
   `set-restore-mark!`; `changes-newest` and `change-at` select type and
   target; the routes read the mark in the page's job and in latest's.
3. **The restore table** (Sonnet): `(techo restore-steps)`, pure, with its
   suite, its diagram, and a model-based test of kills between steps.
4. **The two commands** (Opus): `(techo files)`, `(techo backup)`,
   `(techo restore)`, the CLI's rows, `techo.sps`; the hot-journal line and
   `migrate`'s refusal. A suite on real files:
   - backup beside a running server with a writer: the copy passes the
     integrity and index checks and holds no half transaction;
   - each edge of the spike's table; a kill mid-way, by a child process;
   - `--scrub`: no purged marker in the copy's bytes, and the live control
     still there;
   - restore: over a live file with a stale `-wal`; refused beside a
     running server, nothing changed; a kill after each step, then a second
     run; an older backup; a newer one refused; the same backup twice, two
     marks;
   - both SQLite versions.
5. **The sync suite** (with task 4's agent): its restore case uses
   `techo restore`, and holds a `410` in each of E5's three windows (the
   build review's crashed-page case is one). A restore by a raw copy stays,
   held by the digest alone.
6. **The guide and changelog** (the foreman): `docs/running.md` "Back up and
   restore", replacing the by-hand advice; "A restore and syncing clients"
   rewritten; `docs/api.md`'s restore windows; the 48-digit cursor.

Then a read-only review of the build, on Opus.

## Not in this slice

- **Slice 9b, the image:** one compiled program; `guix pack -f docker` with
  a thin layer for the user, volume, port and command; `techo health`;
  `--init`; the memory floor of 128 MiB in the guide; built on the owner's
  machine, sent to ghcr when wanted.
- A schedule for backups, their rotation, or sending them anywhere.
- SQLite's backup API: chez-sqlite3 does not bind it.

## Not checked by anyone

- A truly full disk; a network filesystem; a cold cache.
- The exclusive lock as a probe on 3.45.1.
- Whether `VACUUM INTO` from an older backup keeps what an older schema
  had, beyond what migrations' own tests hold.
- The restore model of slice 8 has not been run with the mark.

## The review (2026-11-29)

A read-only review on Opus, before any build. The foreman ran again: Chez's
`rename-file` overwrites; the lock check answers "free" beside a running
server when the file is read-only to the one who asks. The plan could not
be built as written.

### What changes in the plan

1. **`backup` backs up a database that is behind.** Its first check refuses
   only a file that is missing, empty, not Techo's or unreadable. A backup
   before an upgrade's `migrate`, by the new binary, is the main use, and
   `check-db` refuses exactly that. A file not in WAL is accepted too.
2. **Every database gets a mark of its own.** Migration 10 seeds a random
   mark, not 0: `(random() & 9223372036854775807) | 1`. Else a backup from
   before migration 10, restored and then migrated, has the mark of a file
   never restored, and no cursor expires.
3. **The set-aside file has a new name each run:**
   `LIVE.before-restore-<UTC time>`. A fixed name that refuses told the
   person to delete the only copy of the old database after a kill.
4. **A run after a kill starts over from FILE** (the owner, 2026-11-30,
   replacing "resumes"). A `LIVE.part` left behind, whole or not, is
   removed and FILE copied again: the part may be a copy of another backup.
   A failed rename into place removes the copy too, and says where the old
   database is.
5. **Side files are checked.** With the lock held, and when no live file is
   there: a `LIVE-wal` or `LIVE-journal` left is a refusal. A journal of a
   killed copy beside a restored file led, by Techo's own advice, to an
   empty database. `-shm` moves with the main file.
6. **The lock check must be able to write.** SQLite opens read-only in
   silence when it may not write, and then every lock is free. The probe
   uses the doorway's `write-problem` check and says "run restore as the
   server's user".
7. **The lock is checked twice:** before the copy and again before the
   move. The copy can take minutes.
8. **`--scrub` is one statement on a plain connection,** not the doorway's
   path, which refuses a file that is not in WAL: `open-techo-db`
   read-write, `secure_delete`, the store's rebuild statement in one
   transaction. Measured: 40 of 40 purged words before, 0 after, the journal
   gone; with `secure_delete` off, 6 stay. Refused on a copy below version 8.
9. **A unique temporary name and a rename that never replaces**
   (`renameat2` with `RENAME_NOREPLACE`, or `link` then `unlink`), in
   `(techo files)`. Two backups to one path could otherwise publish each
   other's half file.
10. **The hot-journal line reads the journal.** Bytes 16 to 19 of a journal
    are the file's size before the write: 0 for a copy killed part way.
    Then the line says the file is an unfinished copy and holds nothing.
    Else today's advice. The plan's "0 bytes with a journal" rule never
    fired on the trap: the file is 87 MB until `sqlite3` empties it.
11. **The zero cursor carries the mark** and expires as any other. An
    absent `after` never does. A device that took `latest` on an empty
    account, wrote, and met a restore would else keep a note the server
    lost.
12. **The digest's lengths:** NULL is one byte 255, a string its length (at
    most 254) then its bytes. Migration 10 adds no CHECK; the store refuses
    a longer type, which the three types never are.
13. **The old cursor's `410` is raised in the job,** so a bad key is still a
    `401` first. "Old" is what slice 8's parser accepted, not any 48
    characters.
14. **Restore looks before it opens to write.** The live file's facts are
    read read-only first (ADR-0012's rule).
15. **Small:** a failed backup removes the `.part` and its journal; the
    rename waits until the copy has no `-wal`; `FILE` is compared with the
    live file, the copy and the set-aside files by inode; a relative path's
    directory is `.`; `file-exists?` must not follow a dangling link; libc
    is loaded by name.

### The restore table, whole

- **Look at the disk:** the live file, its three side files, a set-aside
  file, a `.part`.
- **FILE:** its path against the others; then missing, not Techo's, newer,
  failed check, older, current.
- **The live file:** its facts, read-only; the lock (held, busy, read-only,
  not a database, cannot open, gone meanwhile); side files left.
- **The copy:** remove an old `.part`; copy (done, failed); WAL; the mark
  (written, no table, failed); closed with no `-wal`.
- **Placing:** the lock again; the old file aside; the copy in; the
  directory synced (done, failed); the lines; cleaning up after a failure.

Backup, with a unique name, is a straight line and needs no table.

### Tests added

- A backup of a behind file; a file appearing at `PATH` during the copy.
- Restore: no live file; a live file that is not a database; a `-journal`
  left; `FILE` being the live file, the copy or a set-aside file; a
  WAL-mode `FILE`; refused beside an **idle** server (a plain
  `BEGIN EXCLUSIVE` says free there); refused when the file cannot be
  written; an older backup, then `migrate`, then a `410`.
- The zero cursor after a restore; `401` before the old cursor's `410`; the
  journal-header line; the directory sync is called.
- `tests/nodes-model.sls` and `tests/test-integration.sps` build 48-digit
  cursors: both move to 64, and the old cursor's `410` has a test of its
  own. Else they pass with the verdict broken.
- A kill test waits for the `.part`'s journal, or uses an observer as
  `migrate`'s child tests do: a 246 MB copy ended in 0.25 s.

### Records and the guide, added

- ADR-0003's exception list and the store's owner-exempt test: the mark's
  read names no owner.
- ADR-0012's "migrate is run after a restore".
- `docs/running.md`: the `sqlite3` paragraph; "run migrate after restoring
  a backup"; Upgrading's "Back up the database file"; Disk (set-aside
  files, room for twice the size, backups and `--scrub`); the search
  index; the commands and exit tables; `techo help`.
- `docs/api.md`: the example cursors; "what a 410 means" (every slice 8
  cursor gets one, once); step 1 on an empty account.

### For the owner (decided 2026-11-30: each as recommended)

| | Question | Options | Recommended |
|---|---|---|---|
| R1 | The live file is another program's | refuse; move it aside anyway | Refuse when its header says not Techo's; go on when it cannot be read |
| R2 | Should `techo backup` write a new mark into the copy | yes; no | Yes: a backup put back by hand then expires every cursor too |
| R3 | Moving to a new machine by backup and restore makes every client sync again | accept and say so; avoid | Accept |
| R4 | `migrate` on a file of 0 bytes | as today; refuse always | As today, with change 10's line |
| R5 | A slice 8 cursor (48 digits) | `410`; `400` | `410` |
| R6 | One foreign call to libc for the directory sync and the no-replace rename, Techo's first | yes; no sync, and a check-then-rename | Yes |
| R7 | Changes 2, 3 and 11 alter B3 and B4 as decided: a random seed, a dated set-aside name, a zero cursor that can expire | accept; other | Accept |
| R8 | `--scrub` on a copy below version 8 (no index yet) | refuse; do nothing | Refuse |

### Decided in the build (the owner, 2026-11-30)

- No resume: change 4 above.
- A set-aside file given as FILE stays refused. To undo a restore, copy
  `LIVE.before-restore-<time>` to another name and restore the copy.
- The mark is written before the switch to WAL (the table's builder): the
  other order leaves, after a kill, a copy that looks whole with the
  backup's own mark.

### The build review (2026-11-30), and what the owner decided

A read-only review on Opus of the build at `f95ca10`. No blocker. The
foreman ran again: a link at `TECHO_DB_PATH` replaced by a regular file;
a database of mode 600 restored as 644.

| | Finding | Decided (the owner, 2026-11-30) |
|---|---|---|
| V1 | `TECHO_DB_PATH` is a link: restore replaced the link, and the target kept the old database | Resolve the link once and restore beside its target. The link stays. |
| V2 | Two restores at once place each other's copy; a server opening the file in the gap before the move corrupts the restored file | One lock for the whole run, taken shared by every other command that opens the database and exclusive by restore; a copy name of the run's own; the database's exclusive lock held from the last check until the old file is aside. |
| V3 | The restored file lost the old file's mode, and its owner under root | The copy takes the old file's mode, and its owner when run as root. With no old file, SQLite's default; the guide says so. |
| V4 | A directory that cannot be synced | As built: the backup is removed, exit 1. |
| V5 | The libc calls need glibc 2.33 | Stated in the guide and the constraints. |

Fixed without a ruling: a rerun after a late kill named a copy of the
backup as the old database (every set-aside file the look saw is now
named); a PATH or FILE that is the database's `-journal`, `-wal` or `-shm`
is refused; two lines; the stamp's test; ADR-0004's words on a backup put
back by hand.

### The V2 review (2026-11-30)

The owner asked for a second read-only review, on Opus, of the V2 table,
model and diagram alone. The table matched its contract row by row and the
graph matched the rows. What it found, each run for real:

| | Finding | Decided |
|---|---|---|
| F1 | A program that opened the database before the hold without reading it (an idle `sqlite3` shell) is not kept out. Its later write goes, by name, beside the restored file, which then reads as malformed. Restore ended 0. The model had no such program. The foreman ran it again. | The owner, 2026-11-30: scan and refuse. While it holds the file, restore looks through `/proc` for another process with it open and refuses, naming the pid. The window between the scan and the move, and another user's processes when not root, stay as stated limits, in the model too. |
| F2 | No test guarded "the shell never opens the held file" | A test in another process. |
| F3 | A link to nothing at `TECHO_DB_PATH` locked the link's directory, not its target's | Every command that takes the lock refuses a link to nothing. |
| F4 | A file SQLite calls no database cannot be held: with the lock unsupported, two restores can print a false line | A stated limit. |
| F5 | The probe folds a stray `-wal` into a live file: the model said it was refused | The model and ADR-0009 corrected. |
| F6 | The hold could answer what the table refuses when the file vanished | Answers `gone`. |
| F7 | Four sentences of the diagram's prose were untrue | Corrected. |
| F8 | A late kill can leave an orphan `-shm` beside a set-aside name | Harmless; the guide says so. |

The foreman's own mutants: 11 of 12 killed. The survivor, a release that
does not close the held connection, got a test.

The Mac (2026-11-30): at `ee2d2f7` three suites failed, their tests
reading `/proc/locks` and calling GNU `stat`; at `36963b9`, 51 of 51, five
tests skipped by name for want of `/proc`. Both commands ran there.

### Not checked by anyone (added)

`renameat2` on overlayfs or NFS; `quick_check`'s time at 1.3 GB; the real
commands' kill timing; the sync model with the mark.

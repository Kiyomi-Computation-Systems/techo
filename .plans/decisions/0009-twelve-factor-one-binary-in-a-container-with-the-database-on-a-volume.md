# 0009: Twelve-factor, one binary, in a container, with the database on a volume

Date: 2026-11-22
Status: accepted (owner, 2026-11-22, in the planning discussion)
Plan: [the outline](../outline.md) §10

## Context

- The owner deploys Docker containers, with SQLite files kept outside the container.
- `AGENTS.md` asks for the 12 Factor Apps philosophy.

## Decision

1. **All configuration comes from the environment.** There is no configuration file.
2. **One binary is the server and the admin CLI:** `techo serve`, `techo user add`,
   and the rest.
3. **SQLite runs in WAL mode.** The database's directory is the mounted volume, so its
   `-wal` and `-shm` files sit beside it.
4. **Backup is a CLI command** that runs `VACUUM INTO`, safe while the server runs.
5. **Migrations run from the CLI.**
6. **The server logs to standard output.**

## Consequences

- The server's host and port are chez-http-server's own variables, `CHEZ_HTTP_HOST`
  and `CHEZ_HTTP_PORT`. Techo does not rename them.
- The Docker image is slice 9.

## Amendment, 2026-11-24: the request log

Status: accepted (owner, 2026-11-24, as slice 3's D10, offered and not objected to)

- **One line a request,** on standard output, when its answer ends: the method, the
  path, the status, how the answer ended, the time taken, the time the database took,
  the account, and the peer's address.
- **Never in it:** a query string, a header or a body. So never a key.
- It is one write, from the loop's thread (ADR-0013).

## Amendment, 2026-11-25: the proxy count, and one server a file

Status: accepted (owner, 2026-11-24, as slice 3's D13 and D14: "make it a count of
proxies, well documented")

- **`TECHO_BEHIND_PROXY=N` says how many proxies stand in front.** The client's
  address for the login limit is then the Nth from the end of `X-Forwarded-For`.
  Unset or `0`, it is the peer's. Anything but 0 to 8 refuses to start, exit 2.
- An entry may carry a port or brackets. One that is still no address, or a list
  shorter than N, gives the peer's address.
- Too low a number puts every client on the proxy's count. Too high, or a port that
  can be reached past the proxy, lets a client write its own address.
- **Run one `techo serve` for each database file.** The database is safe with two,
  but each keeps its own login counts. Nothing enforces it.
- **The request log's `address` is that same address** (owner, 2026-11-25: "show the
  client's address when possible"): the client's when the count finds one, else the
  peer's.

## Amendment, 2026-11-30: backup and restore are two commands

Status: accepted (owner, 2026-11-29 as slice 9a's B1 to B6, 2026-11-30 as R1 to R8)
Plan: [slice 9a](../2026-11-29-slice-9a-backup-and-restore.md)

1. **`techo backup PATH`** runs `VACUUM INTO` on a read-only connection,
   beside a running server or without one. It copies to a temporary name of
   its own and gives the copy the name `PATH` only when it is whole, by a
   rename that never replaces. A file named `PATH` is whole or absent.
2. **It backs up a database that is behind this binary,** or not in WAL: a
   backup before an upgrade is its main use. It refuses a file that is
   missing, empty, not Techo's or unreadable.
3. **The copy gets a restore mark of its own** (ADR-0004, amended
   2026-11-30), so a backup put back by hand expires every cursor too.
4. **`--scrub` rebuilds the copy's search index,** so the copy holds no word
   of a purged node. Without it the copy may. The live file is not touched.
   Refused on a database from before the index (version 8).
5. **`techo restore FILE`** puts a backup at `TECHO_DB_PATH`, with the server
   stopped. It copies `FILE`, which it never writes; converts the copy to
   WAL; gives it a new mark; moves the old database aside as
   `<path>.before-restore-<UTC time>`; and renames the copy into place.
6. **Restore refuses** when a server holds the database, when it cannot
   write the file (it could not tell whether one does), when a `-wal` or
   `-journal` is left with no database at the path, and when the file
   there is another program's database. Beside a live file, the probe's
   lock folds a `-wal` into it and rolls back a hot journal, whoever's
   each is: SQLite cannot tell, as at any open. It goes ahead over a file that is no database at all.
   It refuses a `FILE` with a `-wal` beside it (a hand copy of a live
   database, whose main file alone may be old), and a `FILE` that is the
   live file, its own unfinished copy, or a database an earlier restore set
   aside.
7. **Restore is a table** (ADR-0007). A run killed between any two steps
   leaves no file that opens and is wrong. A second run starts over from
   `FILE`: a copy left behind may be another backup's (owner, 2026-11-30).
8. **Both commands sync the directory** after the rename, and rename without
   replacing, by foreign calls into libc: Techo's first of its own. libc is
   Chez's, so this is no new dependency. They need Linux with glibc 2.33
   or later (owner, 2026-11-30).
9. **The run lock.** Every command that opens the database takes `flock`
   on its directory first, shared, and holds it to its end. Restore takes
   it exclusive for its whole run. So no server, backup, migrate or second
   restore runs on a database beside a restore. The lock is the
   directory's: one database a directory. Where the file system cannot
   lock, commands go on, and restore relies on the database's own lock
   and says so (owner, 2026-11-30; the reach to every command is the
   foreman's, told to the owner).
10. **A link at `TECHO_DB_PATH` is followed once.** Restore works beside
    the target and leaves the link. A link to nothing is refused by every
    command that takes the lock: SQLite would make the file in a directory
    the lock never saw.
11. **The copy has a name of the run's own,** `<path>.<pid>.<16 hex>.part`.
    Parts of dead runs are removed only with the lock held.
12. **The old file is held from the last check until it is aside.** A
    connection in exclusive locking mode stays open; it folds the `-wal`;
    the `-shm`, `-wal` and `-journal` are renamed with the file, since
    SQLite removes none of them once the file has moved; the connection
    closes; only then is the copy placed. While it holds the file, restore
    opens it no other way (traps.md).
13. **Restore needs every other program to have closed the file.** An open
    takes no lock, and a program that opened the file earlier writes its
    frames, by name, beside whatever has the name later. While it holds
    the file, restore looks through `/proc` for another process with it
    open, and refuses, naming the pid (owner, 2026-11-30). It cannot see
    another user's process when not root (nor as root in a container
    without `CAP_SYS_PTRACE`: slice 9b), a process in another pid
    namespace, or one that opens the file between the scan and the move.
    The model states these as limits.
14. **The copy takes the old file's mode,** and its owner and group when
    restore runs as root.
15. **With the lock unsupported and two restores at once,** which backup
    wins is not promised, and a file SQLite calls no database cannot be
    held, so a line may name the wrong file as the old database. With the
    lock, neither happens.

**Consequences**

- A restore needs room for twice the database, and leaves the old one
  behind for the person to remove.
- Moving a database to a new machine by backup and restore makes every
  client sync again.
- SQLite's backup API is not used: chez-sqlite3 does not bind it.
- The image is slice 9b: one compiled program, `guix pack -f docker` with a
  thin layer, built on the owner's machine and sent to ghcr when wanted
  (owner, 2026-11-29, B7 to B10).

## Amendment, 2026-11-30: the image

Status: accepted (owner, 2026-11-29 as B7 to B10; 2026-11-30 as slice 9b's
I1 to I5)
Plan: [slice 9b](../2026-11-30-slice-9b-image.md)

1. **Techo is compiled to one file** for the image, by
   `scripts/compile-program.ss`. Two builds of one tree are byte-equal;
   `make check-program` holds it, in CI too.
2. **The image is `guix pack -f docker`,** from `guix/techo.scm` and the
   pinned channels, with one thin layer, `image/Dockerfile`. `make image`
   builds it on the owner's machine. CI builds no image.
3. **It runs as uid 10001,** writes only to `/data` and `/backups` (SQLite
   may put a large sort in `/tmp`), listens
   on 8080, and holds no shell at `/bin/sh` and no `curl`.
4. **`tini` is its entry point** (owner, I1, in place of B10's `--init`):
   a stop in Chez's first 50 ms would otherwise be lost, and the container
   killed after the grace period.
5. **`techo health`** is a client of `/health`, and the image's
   `HEALTHCHECK` runs it (owner, I2). It says the loop answers, no more.
   It exits 2 on a refused address setting, as every command does; Docker counts
   that as unhealthy.
6. **A container needs 256 MiB.** Every command run by `docker exec`
   counts against the server's limit. Measured: killed at 192 MiB, passes
   at 224.
7. **An image is built from a commit.** `make image` refuses a changed
   tree, or tags it `-dirty`; the image carries its commit as a label.
   `make image-push` sends it to ghcr and is the owner's to run.
8. **The run lock holds between containers on one volume;** restore's scan
   does not reach across them. `make check-image` shows both.

**Consequences**

- An image is as new as the owner's last build. No release is cut by this
  slice.
- The image carries Guix's SQLite (3.53.1), not CI's (3.45.1). No suite
  runs inside it: `make check-image`'s fifteen cases are what holds it.
- amd64 only.

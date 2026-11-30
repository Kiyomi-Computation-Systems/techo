# Slice 9 spike: backup, restore and the image

Date 2026-11-29. Measured by two Opus agents, one for each half. The
foreman ran again: what `VACUUM INTO` makes and what `serve` and `migrate`
say to it; the search of a copy's bytes for purged words; a rebuild inside
the copy; both images' `version`; the memory floor; the lost early SIGTERM.
They agree. Everything else is the agents' report. Tree of `eec26de`. Chez
Scheme 10.4.1 in the Guix container; SQLite 3.53.1, and 3.45.1 where said.
The probes kept are in
[2026-11-29-slice-9-backup-and-image/](2026-11-29-slice-9-backup-and-image/);
their data and outputs were scratch under `build/spike-9/`.

## In short

- `VACUUM INTO` is a true, cheap backup beside a running server: 1.5 s for
  1.3 GB (4.8 s on 3.45.1), no write blocked, no `503`.
- The copy is in rollback mode. `serve` refuses it; `migrate` converts it.
- The copy carries purged nodes' words, in the search index's pages. A
  rebuild inside the copy removes them.
- Every restore done by hand had a silent failure: a stale `-wal`, a server
  still running, a partial file.
- A one-row table survives `VACUUM INTO` and costs 5 µs a feed request.
- Techo compiles to one 1.65 MB program that starts in 0.07 s (1.4 s from
  source).
- `guix pack -f docker` works, with a five-line Dockerfile above it. So does
  an ordinary Dockerfile.

## 1. What `VACUUM INTO` makes

A small file made through the real routes (406 nodes, 5 purged, 120 links)
and a 1.3 GB one (301,002 nodes, 6 million changes). `vin.sps`, `snap.sps`.

| | Source | Copy |
|---|---|---|
| journal mode | wal | delete |
| application_id, user_version | Techo's, 9 | the same |
| free pages | 83 | 0 |
| schema_version | 24 | 25 |

- It runs on a read-only connection, the path a bound parameter. It cannot
  run inside a transaction, so it is no doorway job: a process of its own,
  as `techo search rebuild` is (`intx.sps`).
- SQLite syncs the output itself: the journal, the directory, the file
  (strace).
- `serve` on the copy: `the database is not in WAL mode: run techo migrate`,
  exit 1. `migrate`: `converted the database to WAL`, then `serve` listens
  (`cli-copy.sh`, run again by the foreman).
- **True on both versions:** integrity check, foreign keys, the index's own
  check, every table's count, 56 searches, quiet and beside a writer. A
  copy taken while a writer committed holds no change row without its
  snapshot, and no gap in `seq`.

## 2. Purged words

A purged node's title and body are wiped. Its words stay in
`nodes_fts_data`, whole or as a tail (FTS5 compresses prefixes), and cannot
be searched. **The copy holds them:** 41 of 41 markers by their tails, in
source and copy (the foreman's own search of the bytes). After
`techo search rebuild` on the copy, 1 of 41: the live control. The backup
API carries them too.

## 3. Cost at 1.3 GB

| SQLite | Quiet | Output | Writes meanwhile, worst | `-wal` |
|---|---|---|---|---|
| 3.53.1 | 1.45 to 1.50 s | 1.295 GB | 71 ms | 4.1 to 6.0 MB |
| 3.45.1 | 4.84 s | 1.379 GB, above the source | 36 ms | 4.1 to 23 MB |

- Extra disk: the output's size, and no temporary file.
- Beside a real `techo serve` with two clients writing and one paging the
  feed: every answer 201 or 200, the worst 66 ms; the busy timeout never
  reached (`srv.sh`).
- 3.45.1 leaves WITHOUT ROWID tables 87 to 90% full, hence the size.

**Edges** (`edge.sh`, `edge2.sh`):

| Target | Result |
|---|---|
| a valid database | `output file already exists`, untouched |
| not a database | `file is not a database`, untouched |
| empty file | written |
| read-only or missing directory | `unable to open database`, nothing left |
| disk full | an error, and a partial file with a 1 KiB journal left |
| killed mid-way | a partial file and a hot journal left |

## 4. Restore by hand goes wrong

`restore.sh` to `restore4.sh`, on 3.53.1.

- **A backup copied over the live file, an old `-wal` beside it.** A 4 MB
  `-wal`: every open says `malformed`. An 8-frame one: queries answer,
  `serve` starts, and the integrity check fails.
- **`mv` over the live file, the server running.** The server answered 201
  to 491 more writes, into the unlinked file. All lost.
- **`cp` over the live file, the server running.** Every later request 401;
  after the stop the file reads `malformed` with the `-wal` left.
- **A sequence that worked** (`place.sps`): `VACUUM INTO` a temporary file
  beside the live one; set WAL on it; rename the live file and its `-wal`
  and `-shm` aside; rename the temporary file in; sync the directory.

**Telling a server is there** (`lockprobe.sps`):

| | `fcntl` on the file | exclusive open, timeout 0 |
|---|---|---|
| no server | free | got it |
| server, idle or busy | held, its pid | `database is locked` |

A probe sees one moment. A client writing meanwhile saw no error.

## 5. Traps

- **Techo's hot-journal line leads to an empty database.** A killed backup
  leaves a partial file and a hot journal. `serve` says to open it once
  with `sqlite3`, then `migrate`. That rolls it back to 0 bytes, and
  `migrate` then makes nine migrations' empty tables, exit 0.
- **`VACUUM INTO` onto a killed partial file with its journal succeeds,**
  rolling the journal back first.
- **A copy of the main file alone is silently old:** 779 rows for 829, and
  `quick_check` says ok (`plaincp.sps`).
- **A stale small `-wal` is silent** (section 4).
- A probe that writes rows past the index breaks the index's check, as
  traps.md already says; on 3.53.1 the word is `malformed`.

## 6. A restore mark

- No free place in the header: `user_version` and `application_id` are
  taken, and `schema_version` moves at every `VACUUM INTO`.
- A one-row table survives `VACUUM INTO`, and `migrate` accepts it
  (`epoch.sh`).
- Read in the feed's own read job: 4 to 6 µs, against 2.7 to 3.3 ms for the
  feed's three statements at 5 million changes (`feedcost.sps`).
- A number raised by one from the backup's own value is the same each time
  that backup is restored. So the mark is random, not a count. (Reasoned.)

## 7. The alternatives

- **The online backup API:** chez-sqlite3 does not bind it. In a probe's own
  binding: 0.85 s in one step; in steps under a writer it never ended (2,263
  restarts in 30 s). It keeps free pages (`bkapi.sps`).
- **A plain copy:** wrong without the `-wal`.

## 8. The image

**One program.** `compile-whole-program` folds 176 libraries into 1.65 MB in
6.2 s. Start: 1.41 s from source, 0.07 s compiled. At run time it maps
libuv, chez-libuv's shim, SQLite and libsodium. **No libcurl:** tests only.

| | `guix pack` and a `FROM` layer | Dockerfile, trixie-slim |
|---|---|---|
| Works: migrate, user add, login, serve, stop | yes | yes |
| Size, gzipped | 38.7 MB | 34.6 MB |
| After a source change | 23 to 26 s | 8 s |
| Cold | Chez, about 2 min; Guix's own setup not measured | 205 to 216 s |
| Libraries | the dev container's | Debian's: SQLite 3.46.1 |
| Reproducible | Techo's part; Guix's Chez boot files are not | no |
| Inside | no shell, a store-path entry point | bash |

- `guix pack` sets no user, volume, port or command: the layer above does.
- Chez's compiler names things by a random session key, so two builds
  differ. Fixed by setting `$session-key`, an internal.
- Guix's `sqlite` variable is 3.39.3; `(specification->package "sqlite")`
  is the manifest's.
- Compressed output hides store paths from Guix's reference scan.

**What an operator meets** (the foreman ran the first two again):

- **A SIGTERM in the first 50 ms is lost.** `docker stop` straight after
  `docker run`: 10.1 s, exit 137. With `--init`: 0.17 s (the agent's).
- **Start needs about 104 MiB.** The hasher runs one hash at start. Under
  96 MiB with no swap it is killed without a line; 128 MiB starts.
- **No tool for a health check** in either image, and `techo` has no client
  command.
- Through a published port every client's address is the bridge's.
- A read-only root with only `/data` writable works.
- A key of the right shape that no account holds, on `GET /v1/account`,
  runs one read job and answers 401: a check that reaches the database.

## Not measured

A cold page cache; a truly full disk; lock probes across containers or
network filesystems; sections 4 and 7 on 3.45.1; files far above 1.4 GB; a
backup older than the binary; why one clean stop left a `-wal`; a cold Guix
on a fresh machine; any CI build of an image; arm64; a long write during a
container's stop.

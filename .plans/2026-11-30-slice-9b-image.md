# Slice 9b: the image

Date: 2026-11-30
Status: planned and reviewed 2026-11-30 (the last section: where it and the
text above disagree, the review wins); built and reviewed 2026-11-30 (the
last section). The owner decided B7 to
B10 on 2026-11-29 ([slice 9a](2026-11-29-slice-9a-backup-and-restore.md)).
The owner decided I1, I2, I3 and I5 on 2026-11-30, each as recommended.
Records: ADR-0009 (one binary, in a container, the database on a volume),
amended by this slice.
Spike: [the report](research/2026-11-29-slice-9-backup-and-image.md), §8.
Its probes' compile scripts were scratch and are gone; its Guix package and
Dockerfile are kept beside it.

## What this slice does

A person can run Techo from a Docker image: one `docker run` with a volume,
and `docker exec` for the admin commands. The image is built on the owner's
machine by one `make` target.

## Decided (the owner, 2026-11-29)

| | Decision |
|---|---|
| B7 | Techo is compiled to one program for the image. |
| B8 | The image is `guix pack -f docker` with a thin Dockerfile layer above it. Built on the owner's machine, sent to ghcr when wanted. No CI build of it. |
| B9 | `techo health`: a client command, for a health check with no tool in the image. |
| B10 | The lost early SIGTERM is answered with `--init`. |

## The design

### One compiled program: `make program`

- `scripts/compile-program.ss` compiles `techo.sps` and every library it
  imports with `compile-whole-program`, into `build/program/techo.so`.
- `make program` runs it, inside the container or on CI. `make run-program
  ARGS=...` runs the result.
- The build is the same twice: the compiler's session key is set to a fixed
  string. That is a Chez internal (`$session-key`); the reason sits in a
  comment, and a check builds twice and compares.
- `make check-program` holds it: two builds are byte-equal; the program
  answers `version`; `migrate`, `serve`, `health` and a SIGTERM work on a
  scratch database; no source tree is on its library path when it runs.
- chez-libuv's `config.sls` names the shim by an absolute path, compiled
  in. `make program` uses the path `make deps` built. The Guix package
  builds the shim into its own output, so the image's path is its own.

### `techo health`

A client of the server's own `/health`, so the image needs no `curl`.

- It reads `CHEZ_HTTP_PORT` (and `CHEZ_HTTP_HOST`; `0.0.0.0` or unset means
  `127.0.0.1`), connects over chez-libuv's TCP, sends `GET /health`, and
  reads the status line.
- Exit 0 and `ok` on a 200. Exit 1 and one line on anything else: refused,
  no answer in 3 seconds, another status. Exit 2 on a bad setting.
- It opens no database and takes no run lock. `/health` is free of the
  database, so it says "the loop answers", no more. The guide says so.
- It is a table (ADR-0007): `connecting`, `sending`, `reading`, `ended`;
  events for connected, sent, bytes, end of stream, an error, the timer. A
  pure step function; the shell runs libuv. The reading of a status line
  from bytes arriving in pieces is pure and tested by every split.
- No new dependency: libuv is already loaded.

### The image

- **`guix/techo.scm`:** Techo as a Guix package, from the spike's: the
  dev manifest's Chez 10.4.1, libuv, SQLite and libsodium by the
  manifest's own names, so the image and the dev container share store
  items. It builds the shim and the program, and installs `bin/techo`, a
  wrapper that names SQLite and libsodium by store path.
- **`scripts/image-context.sh`:** copies only what the program is compiled
  from into `build/image/ctx`, and fails on a stray object file.
- **`image/Dockerfile`:** the thin layer. `/data` owned by uid 10001;
  `TECHO_DB_PATH=/data/techo.db`, `CHEZ_HTTP_HOST=0.0.0.0`,
  `CHEZ_HTTP_PORT=8080`; `VOLUME /data`; `EXPOSE 8080`; `USER 10001:10001`;
  `CMD ["serve"]`. No `RUN`: the pack has no shell at `/bin/sh`.
- **`make image`** (host: it needs Guix's daemon, git and Docker): context,
  `guix time-machine -C channels.scm -- pack -f docker`, `docker load`,
  `docker build`. The result is `techo:VERSION`, and it prints the image's
  size. It refuses a dirty tree unless `IMAGE_DIRTY=1`, which tags
  `VERSION-dirty`.
- **`make check-image`** (host, Docker), against the image just built:

  | | Check |
  |---|---|
  | 1 | `version` prints this tree's version. |
  | 2 | `migrate`, `user add` (password on standard input), `serve`, a login over the published port, `health` by `docker exec`. |
  | 3 | `docker stop` ends in under 5 seconds with exit 0 and `stopped` in the log. |
  | 4 | A stop sent at once after `run`, with `--init`, ends in under 3 seconds. |
  | 5 | A read-only root with only the volume writable serves. |
  | 6 | 128 MiB with no swap starts. |
  | 7 | It runs as uid 10001; the database files are that user's. |
  | 8 | `backup` beside the running server writes to the volume. |
  | 9 | **The run lock holds between containers:** `restore` in a second container on the same volume, while the first serves, is refused with the in-use line. |
  | 10 | `restore` by `docker exec` in the server's own container is refused the same. |
  | 11 | With the server stopped, `docker run --rm` with the volume restores; the next start serves the restored data, and an old cursor is expired. |
  | 12 | What restore's scan says inside a container: no "cannot see" note when `/proc` is the container's own. |
  | 13 | The image holds no `curl`, no `/bin/sh`, and no source file of Techo's. |

  Each check is watched failing once, by a planted fault, before it counts.
- **`make image-push`** (host) tags and pushes to
  `ghcr.io/kiyomi-computation-systems/techo`. Only the owner runs it.

### The guide

`docs/running.md` gets "Run it in Docker", short:

- the `docker run` line and a compose file: the volume, the port,
  `init: true`, `stop_grace_period: 30s`, 128 MiB at least;
- first run: `migrate`, then `user add`, each a `docker run --rm` on the
  volume;
- admin commands by `docker exec`;
- back up by `docker exec`; restore with the container stopped, by
  `docker run --rm`; and the deal, in container words: restore cannot see a
  program on the host or in another container, so stop everything that has
  the volume;
- a bind-mounted directory must belong to uid 10001;
- one container a volume;
- behind a published port every client's address is the bridge's: put a
  proxy in front and set `TECHO_BEHIND_PROXY`, or the login limit counts
  everyone as one;
- the health check, and what it does not check.

## For the owner

| | Question | Recommended |
|---|---|---|
| I1 | B10 says `--init`. A person who forgets it gets a 10 second stop and exit 137 when a stop lands in the first 50 ms. Bake `tini` into the image as the entry point instead? | Yes: one more Guix package in the pack, `ENTRYPOINT ["/bin/tini","--","/bin/techo"]`, and the guide needs no `--init`. It removes the footgun. Recorded in ADR-0009. |
| I2 | A `HEALTHCHECK` in the image, running `techo health`? | Yes: every 30 s, 3 s timeout, 10 s start period. Each run starts one small process. |
| I3 | CI runs `make check-program` (the compiled program, not the image)? | Yes: about 10 seconds, and it is what the image is made of. |
| I4 | Cut a release in this slice? | No. `make image` tags `techo:0.0.0`; a first release, its number and the first push to ghcr are yours, after the merge. |

## What a person may rely on

- The image runs as uid 10001, writes only under `/data`, and logs to
  standard output.
- `docker stop` is a clean stop within the grace period.
- Two containers on one volume cannot run a restore beside a server.
- The image is built from the commit its tag names, by pinned Guix.

## Tasks

1. **The program** (one agent): `scripts/compile-program.ss`, `make
   program`, `run-program`, `check-program`, `help`. Files: `Makefile`,
   `scripts/`.
2. **`techo health`** (one agent, beside task 1): `(techo health-steps)`,
   `(techo health)`, `(techo cli)`, `techo.sps`, their suites,
   `make machines`. Files: `src/`, `tests/`, `techo.sps`.
3. **The image** (one agent, after 1 and 2): `guix/techo.scm`,
   `scripts/image-context.sh`, `image/Dockerfile`, `make image`,
   `check-image`, `image-push`. Files: `guix/`, `image/`, `scripts/`,
   `Makefile`.
4. **Records and the guide** (the foreman): `docs/running.md`,
   `CHANGELOG.md`, ADR-0009's amendment, `global-constraints.md`,
   `traps.md`, the ledger. CI's step when I3 is yes.
5. **The review:** read-only, adversarial, on Opus.

## Not in this slice

- A CI build of the image, a registry push by CI, arm64.
- A release.
- TLS: a proxy's job.
- Backups on a schedule.

## Not checked by anyone

- Docker Desktop, rootless Docker, Podman, Kubernetes.
- A volume on a network filesystem, or a bind mount from macOS: `flock`
  and the rename that never replaces may not work there.
- A cold Guix on a fresh machine.
- The image's SQLite is Guix's (3.53.1), CI's is 3.45.1: no suite runs
  inside the image.

## The review (2026-11-30)

One Opus agent, read-only, with probes under `build/plan-review-9b/`. It did
not run `guix pack`. The foreman ran again: the three `/health` requests
(P2), and a process's memory. They agree.

### What changes in the plan

| | Finding | Change |
|---|---|---|
| P1 | **Every `techo` process costs tens of MiB, and `docker exec` and a health check share the server's memory limit.** At 128 MiB a `user add` by exec, or a check during a login, can get the server killed with no line. | The floor is measured on the real image, with the health check each second, logins in a loop and a `user add` by exec; the guide's number is that, rounded up (expected about 256 MiB). Check 6 runs at the guide's number and is watched failing at 128 MiB. |
| P2 | **`techo health` as written gets a 400, then a timeout.** The server wants `Host`, and keeps the connection open. | It sends `GET /health HTTP/1.1`, `Host: H:P`, `Connection: close`. It ends at a whole status line, not at end of stream, and closes its timer and handle. The address comes from chez-http-server's own `address-from-environment`, so defaults and refusals are the server's; then `0.0.0.0` is `127.0.0.1` and `::` is `::1`; port 0 is exit 2. `ok` goes to standard output, any other line to standard error. Each point has a test. |
| P3 | The tasks shared files: `make machines` and `scripts/render-machines.sps`, and `check-program` needs `health`. | Task 2 owns `render-machines.sps`, `.plans/machines/health.md` and the Makefile's machines line, and runs before task 1. `compile-program.ss` takes `LIBDIRS OUT`, sets the key itself, and is one process; the Guix build calls it. |
| P4 | `local-file` is relative to the `.scm`; `docker load` would make a raw `techo:latest`; an empty `data` directory cannot be in git. | The context path is absolute. The pack is tagged `techo-pack` (`--image-tag`). `make image` makes the layer's context, `build/image/layer/`, with its empty directories. |
| P5 | "Built from the commit its tag names" was false: every build is `0.0.0`, and the fetched trees are not tracked. | `make image` runs `make check-pins` first, refuses changed tracked files and submodules, and untracked files under the copied paths. The image carries `org.opencontainers.image.revision` and `.source` labels. The version has one source, `(techo version)`. |
| P6 | Checks that pass either way, and behaviour with no check. | Check 1 reads the revision label. Checks 9 and 10 assert the run lock's own line, not the database's. Check 12 becomes: a helper container holds the file open as uid 10001; `restore` with `--pid container:helper` refuses and names the pid; without it, restore goes on, which is the stated limit, shown. Byte-equal builds use two fresh directories. Added: the health state turns `healthy`, and `unhealthy` when the loop is stopped; `user add` with `-t` refuses; a backup to a second mount; check 5 also runs an admin command. Each check has a named planted fault. |
| P6 | The owner's host runs other containers. | `check-image` names everything with one prefix, removes only that, never prunes, and publishes only on `127.0.0.1` with a port Docker picks. |
| P7 | The guide's "every client's address is the bridge's" was wrong: only a connection through the host's loopback is. | The guide: clients keep their address; a proxy on the host shows as the gateway, so set `TECHO_BEHIND_PROXY` and publish on `127.0.0.1:8080:8080`. |
| P8 | The image has no `stty`: `user add` with `-it` refuses, and without `-i` gets no password. Nothing is echoed. | The guide shows `docker exec -i` with the password piped in. |
| P9 | A backup volume mounted where the image has no directory is root's. | The layer makes `/backups`, owned by 10001. |
| P10, P11 | The guide's list. | "One server a volume". Mount a directory, never the file. Upgrading in container words. `--stop-timeout 30`. Log rotation. amd64 only. `--user` for a bind mount. |
| P12 | `(techo health)` imports chez-libuv directly; the fixed stack does not name it. | For the owner, I5. |
| P13 | The compile script, probed: 179 libraries, 1.77 MB, 6.5 s; byte-equal with the key set; runs with no library path. | It needs `compile-imported-libraries` and `generate-wpo-files`, objects in a directory of their own. `check-program` unsets `CHEZSCHEMELIBDIRS` and `CHEZSCHEMELIBEXTS`. Nothing compiled apart with the same key may be loaded beside the program: a comment says so. |
| P14 | A baked `tini` under `--init` warns at every start. | `tini -s`. |
| P15 | Docker's timeout must pass `health`'s own. | 5 s. The guide: one log line a check; `--no-healthcheck` on one-off runs. |
| P16 | The pack holds two shells (none at `/bin/sh`), SQLite's CLI, and no licence file. | Check 13 lists the image's files. The context copies `LICENSE` and each folded library's. |
| P18 | Docker's default grace equals the drain's 10 s. | The guide's `--stop-timeout 30`. |
| P19 | CI's program links CI's libraries, not the image's. | I3's reason is the compile script and the fold, no more. |

### For the owner, after the review (decided 2026-11-30: I1, I2, I3 and I5 as recommended; I4 the foreman's default, no release)

| | Question | Recommended |
|---|---|---|
| I1 | Bake `tini` in? | Yes, as `ENTRYPOINT ["/bin/tini","-s","--","/bin/techo"]`. Guix's pin has tini 0.19.0. A stop in the first 50 ms then ends at once, exit 143. |
| I2 | A `HEALTHCHECK` in the image? | Yes, with the measured floor in the guide (about 256 MiB, which admin commands by exec need anyway), 30 s, 5 s timeout. |
| I3 | CI runs `make check-program`? | Yes, about 20 s. |
| I4 | A release? | No. |
| I5 | `techo health` uses chez-libuv directly: amend ADR-0001 to name it in the stack? | Yes. It is already loaded by every command. |

### Not checked by anyone (added)

- The real image: the review reasoned from Guix's source and stock images.
- A server's memory during a login hash, measured; an out-of-memory kill
  between `health` and the server, live.

## The build and its review (2026-11-30)

Built by two Opus agents (`techo health`; the image) and the foreman (the
compile script, `check-program`, the records). The foreman's own mutants
and one image fault were caught. A read-only Opus review then planted 18
mutants and 9 image faults, ran every command of the guide, and reproduced
the six traps.

| | Finding | Fixed |
|---|---|---|
| R1 | `check-image` left an unnamed volume each run. | Containers go with their volumes; case 13 names its volume. |
| R2 | The guide's Compose file made volumes of its own, not the first run's: a restart loop. | The volumes are named. |
| R3 | No test held that the timer covers the connect, or that an event after the end is dropped. | A test with a connect that never completes. |
| R4 | A changed `ENV`, `VOLUME`, `EXPOSE` or `HEALTHCHECK` passed every case. | Case 1 holds the image's settings whole. |
| R5 | `image-push` could push an older commit's image. | It refuses unless the image's revision is HEAD. |
| R6 to R8, R13 | Guide sentences: `migrate` beside a server; which settings `health` judges; `/tmp` under a read-only root; a `sqlite3` that is not on the path. | Reworded. |
| R9 | Weak tests: a bare CR, a 4 second timer. | An answer with a bare CR; the window is 2.9 to 3.6 s. |
| R11 | The image id depended on Docker's cache. | The thin layer is built with `--no-cache`. |
| R12 | `check-program` could wait for ever on a server that ignores SIGTERM. | 30 seconds. |

Left as they are:

- **R10:** `make image` cannot see a change `git status` cannot: a file
  marked assume-unchanged, or one ignored by the person's own git settings
  under `src/`.
- **R9:** a read error taken for end of stream, and a send error taken for
  sent, pass the suite: the "closed at once" test allows three lines,
  since which one comes is the kernel's.
- **R12:** a `techo serve` that `test-health` starts has no limit of its
  own when the suite is killed.
- **R14:** case 6 at 256 MiB peaks at 225 to 236 MB.

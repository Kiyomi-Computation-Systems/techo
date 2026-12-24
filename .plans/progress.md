# Progress ledger

Where Techo stands. Read it with [global-constraints.md](global-constraints.md) before
starting slice work. When a slice merges, update **Now** and **Next**, and add a
close-out under **Close-outs**, newest first.

## Now

- **The outline is merged**, squashed from
  [PR #1](https://github.com/Kiyomi-Computation-Systems/techo/pull/1) on 2026-11-22
  (4b06708). It is [outline.md](outline.md).
- **Sixteen decisions are recorded**, ADR-0001 to ADR-0016, in [decisions/](decisions/),
  with the rules they make in [global-constraints.md](global-constraints.md).
- **Slice 1 is merged**, squashed from
  [PR #2](https://github.com/Kiyomi-Computation-Systems/techo/pull/2) on 2026-11-22
  (980b424): the build, the pins, `techo serve` with `/health`, five suites, CI and
  [the loop-stall report](research/2026-11-22-loop-stall.md).
- **`await-outside` is on the path** (2026-11-23): circuit is pinned at 442dd85, and
  chez-http-server 0.12.0 comes from a submodule until the index has it (ADR-0011,
  amended 2026-11-23).
- **Slice 2 is merged**, squashed from
  [PR #6](https://github.com/Kiyomi-Computation-Systems/techo/pull/6) on 2026-11-23:
  `techo migrate`, `serve`'s database check, and the migrate state machine verified in six layers
  ([the plan](2026-11-23-slice-2-migrations.md), ADR-0012). No table yet:
  [schema.md](schema.md) sketches them.
- **Slice 2b, the doorway, is merged**, squashed from
  [PR #7](https://github.com/Kiyomi-Computation-Systems/techo/pull/7) on 2026-11-24:
  one write thread and `TECHO_DB_READERS` read threads on circuit's worker, each job
  one transaction run by a table, through a handle
  ([the plan](2026-11-23-slice-2b-doorway.md), ADR-0013). No route uses it yet.
- **The pins moved** in
  [PR #8](https://github.com/Kiyomi-Computation-Systems/techo/pull/8) on 2026-11-24,
  rebased so each is its own commit: circuit to a39346c, its worker's docs; and
  chez-sodium (3a14085) and unique-id (e0ed128) joined, with libsodium.
- **Slice 3a is merged**, squashed from
  [PR #9](https://github.com/Kiyomi-Computation-Systems/techo/pull/9) on 2026-11-24: the `accounts`
  and `api_keys` tables, the key check, four routes under `/v1`, RFC 9457 errors and
  the request log ([the plan](2026-11-24-slice-3-accounts.md); ADR-0002 and ADR-0006,
  amended). No account can be made until 3b, so a real server answers 401.
- **chez-sodium (v0.1.0, 981ba2e, since 2026-11-25) and unique-id (v0.1.0) are pinned submodules,** and
  circuit's pin is at a39346c (ADR-0011, amended 2026-11-24). The move to M3 was
  [PR #11](https://github.com/Kiyomi-Computation-Systems/techo/pull/11), rebased on
  2026-11-25.
- **Slice 3b is merged**, squashed from
  [PR #12](https://github.com/Kiyomi-Computation-Systems/techo/pull/12) on 2026-11-25:
  `techo user add`, `techo user password`, `POST /v1/login`, the login limit,
  `TECHO_BEHIND_PROXY` and the hashing worker
  ([the plan](2026-11-24-slice-3b-login.md); ADR-0006, ADR-0009 and ADR-0013,
  amended 2026-11-25). A real server can now be used: make an account, log in, use
  the key.
- **Slice 4 is merged** (#15, `f195ea2`): migration 3, seven routes
  under `/v1/nodes`, the versioned write as a table, and the key checked before a
  write's body is read ([the plan](2026-11-25-slice-4-nodes.md); ADR-0002,
  ADR-0003, ADR-0004 and ADR-0006, amended 2026-11-25). A person can now store
  notes and read their history.
- **Slice 4b is merged** (#18, `77398a8`): migration 4, the
  lifecycle as a table, five routes to archive, trash and purge a node
  ([the plan](2026-11-25-slice-4b-node-lifecycle.md); ADR-0002, ADR-0004,
  ADR-0007 and ADR-0008, amended 2026-11-25 and 26). A person can now put a note
  away, and delete it for good.
- **Slice 5a is merged** (#19, `93bb42a`): migration 5, folders,
  a move and a bulk move of children, the list by parent
  ([the plan](2026-11-26-slice-5a-tree.md); ADR-0002, ADR-0003, ADR-0004 and
  ADR-0007, amended 2026-11-26). A person can now keep notes in Projects and
  Journals.
- **ADR-0006's amendment is accepted** (owner, 2026-11-23): a key is looked up by its
  BLAKE2b hash.
- **T5 is restated** (owner, 2026-11-23; ADR-0008's second amendment), since circuit's
  worker refuses queued jobs at a stop.

## Next

**The first image is on ghcr** (2026-12-24, the owner):
`ghcr.io/kiyomi-computation-systems/techo:0.0.0`, private, not yet a
release. And **thirteen words-only changes to the guide are merged**
(2026-12-14 to 24, #48 to #60), from the clients' reports of gaps. Both
have a close-out below. Next is the owner's: make the package public, a
first release (a tag, the changelog's first heading, an image built from
`main`), or new work.

**Slice 13 is merged** (2026-12-08, #39): `docs/openapi.yaml`, an
OpenAPI 3.1 description of every route, made from data and held to the
server by `tests/test-openapi.sps`
([the plan](2026-12-06-slice-13-openapi.md), ADR-0016). circuit's pin is
at 45697ce, for `routes-table`. Of six places where the guide and the
build disagreed, three are fixed and the owner left three as they are (the
plan lists them). Next is the owner's: a first release and a first push to
ghcr, or new work.

**Slice 12 is merged** (2026-12-04, #37): `POST /v1/tags/normalise`, a
read with a body in `(techo auth)`, the fold pinned by two digests
([the plan](2026-12-04-slice-12-tags-normalise.md); ADR-0002 and ADR-0006,
amended). It answers
[issue 33](https://github.com/Kiyomi-Computation-Systems/techo/issues/33).
Next is the owner's: a first release and a first push to ghcr, or new
work.

**Slice 11 is merged** (2026-12-03, #36): `Techo-Mark` on answers
and on writes, `412` `restored`, the request machine's new rows, the
protocol model with one restore
([the plan](2026-12-02-slice-11-restore-mark-on-writes.md), ADR-0015). It
closes a silent lost write after a restore, found by the techo.el client.
Next after it, the owner's word of 2026-12-02: slice 12, the tags'
normalise route (issue 33), not planned yet.

**Slice 10 is merged** (2026-12-01, #29): a request ID on writes,
replayed not repeated; `GET /v1/requests/{id}`; migration 11
([the plan](2026-11-30-slice-10-request-id.md), ADR-0014). It is the first
slice past the outline, asked for by the techo.el client. Next is the
owner's: a first release and a first push to ghcr, or new work.

**Slice 9b is merged** (2026-11-30, #28): `techo health`, the compiled
program, the image by `make image`, `make check-image`
([the plan](2026-11-30-slice-9b-image.md)). It was the outline's last
slice. Next is the owner's: a first release and a first push to ghcr
(`make image-push`), or new work.

**Slice 9a is merged** (2026-11-30, #27): `techo backup`, `techo restore`,
the restore mark, the run lock
([the plan](2026-11-29-slice-9a-backup-and-restore.md)). Next: slice 9b,
the image. For it: restore cannot see a program on the host, or in another
container, that has the database open (ADR-0009, amended 2026-11-30, item
13).

**Slice 8 is merged**
([#26](https://github.com/Kiyomi-Computation-Systems/techo/pull/26),
2026-11-29): `GET /v1/changes`, `GET /v1/changes/latest`, the cursor, migration 9
([the plan](2026-11-29-slice-8-change-feed.md), its
[spike](research/2026-11-29-slice-8-change-feed.md); ADR-0004 and ADR-0002,
amended). It answers
[issue #21](https://github.com/Kiyomi-Computation-Systems/techo/issues/21).
Its close-out is below. Next after it: slice 9, the Docker image and backup,
not planned.

**Slice 7c is merged** (#25, 2026-11-29): a read is stopped at its request's
deadline or its client's close, and a search excerpt shows the match
([the plan](2026-11-28-slice-7c-interrupt.md), its
[spike](research/2026-11-28-slice-7c-interrupt.md); ADR-0013 and ADR-0002,
amended). Its close-out is below.

**Slice 7b is merged** (#24, `c0add41`, 2026-11-28): `GET /v1/search`, the search index
kept by the store, migration 8, `techo search rebuild`
([the plan](2026-11-27-slice-7b-search.md); ADR-0002 to ADR-0005, ADR-0012
and ADR-0013, amended 2026-11-28). A person can now find a note by its words.

**Slice 7a is merged** (#23, `4228626`, 2026-11-28): tags, their stored form,
the filter, the list, rename and removal in steps, migration 7
([the plan](2026-11-27-slice-7a-tags.md)).

**Slice 6 is merged** (#22, `f6021e1`): props by kind, the When, three task
commands, four codes, no migration
([the plan](2026-11-27-slice-6-kinds-and-props.md); ADR-0001 to ADR-0004 and
ADR-0007, amended 2026-11-27). A person can now keep tasks with deadlines and
contacts with their details.

**Slice 5b is merged** (#20, `25ad3b2`): migration 6, three
link routes ([the plan](2026-11-26-slice-5b-links.md); ADR-0002, ADR-0003,
ADR-0004 and ADR-0007, amended 2026-11-26). A person can now link one note to
another and read a note's backlinks.

**For slice 8, the change feed:** read
[issue #21](https://github.com/Kiyomi-Computation-Systems/techo/issues/21)
before planning it. The Emacs client asks for a cursor contract: read the
latest cursor (an empty account too), paged replay after a saved cursor, a
feed row for every kind of change with purges and links, and a distinct
error for an expired cursor. Its acceptance cases are in the issue.

**For slice 9, from slice 8 (owner, 2026-11-29): the cursor's digest must
cover the whole change row.** Today `(techo feed)`'s `row-digest` hashes
seq, created, node, revision and op, and leaves out a link row's `type` and
`target`. After a restore, a re-link at the same seq, millisecond, source
and revision to another target passes the check (it needs a clock that
stepped back). The fix: hash `type` and `target` too, NULL as empty bytes;
`changes-newest` and `change-at` select both; the known answers in
`tests/test-feed.sps` and ADR-0004's amendment change. Every cursor then
changes, so do it with the backup stamp (E5), which changes the check
anyway, and before a release. Slice 9's plan must carry it as a task.

**Kept ready, from slice 5b (2026-11-27):**

- **A cap on a node's links,** or a purge in steps. Nothing caps them (K7): a
  purge of 3 million holds every account's writes 6 s, and past 10 s answers
  504 though it lands.

**Kept ready, from slice 5a (owner, 2026-11-26):**

- **"Inherit on read":** a node counts as trashed when any folder above it is.
  Today trash touches one node (T6), and a client hides what is inside a
  trashed folder itself. If clients struggle, this is the way out: no
  migration, under 1 ms a page at depth 5. It needs its own cap on the walk,
  and past that cap it would be wrong, since a tree's depth has no bound.
- **A bulk purge of a folder and what is in it** (T7): its own slice, with
  measured limits, if emptying a folder by hand hurts.

**chez-sodium is pinned at its v0.1.0** (981ba2e, moved 2026-11-25): no export
changed since d53e83c. Its docs say to bound a password before verify: Techo's
bound, 1024 bytes, is under its 64 KiB cap, so nothing changes.

**CI stays on SQLite 3.45.1** (owner, 2026-11-28), older than the container's
3.53 and the Mac's 3.54: it found slice 7a's sorted filter, which the newer
two hid. Run the store suite on a 3.45.1 before a slice's first push
(`build/ci-sqlite/`, traps.md).

**Watch for:** the Akku index gaining chez-http-server 0.12.0 and a chez-websocket
that admits it. That ends the server's submodule (ADR-0011, amended 2026-11-23).
Nothing fails when it happens.

**Run on the owner's Mac, 2026-11-29, for slice 8,** by the helper session:
Homebrew SQLite 3.54.1. `make test` ran 46 and passed 46 at `41f5c2a` (the
pure library, migration 9 and the store's reads), and ran 47 and passed 47
at `5c6cff3` (the routes, the model, the sync suite and the guide) and again
at `3fe07d4` (the build review's fixes and the ledger), the last commit but
for this line.

**Run on the owner's Mac, 2026-11-29, before slice 7c's merge,** by the
helper session: macOS 26.7.1, Homebrew SQLite 3.54.1. `make test` ran 45 and
passed 45 at `beefa0c` and at `01c3f60`, and the doorway suite, with the
watchdog's threads, passed 136 of 136 ten more times at `01c3f60`. The last
commit, `a837185` (tests, records and a comment), was not run there. The
worst excerpt page at the 16 KiB cap took 1,113 ms on the Mac, against 0.35
to 0.49 s on the Guix host.

**Run on the owner's Mac, 2026-11-28, before slice 7b's merge,** by the
helper session, at `2f0075a` and again at `5d9ede9`: macOS 26.7.1, Homebrew
SQLite 3.54.1. `make test` ran 44 and passed 44 both times, and
`make check-suites` passed. At `2f0075a`, `techo search rebuild` printed
"the search index is rebuilt: 0 nodes" and its exits were 0, 2 and 1 as
pinned.

**Run on the owner's Mac, 2026-11-28, before slice 7a's merge,** at `8db1085`,
by the Mac helper session (SQLite 3.54.1, libsodium 1.0.22, both Homebrew's):
`make test` passed 42 of 42 suites, and twenty-four steps against the server
matched the container's answers line for line: three creates whose tags came
back folded (`Work Space` and `WORK  space` as one `work-space`, an en dash
as `a-b`, `日本` and `c++` kept); five refused tags, each 400 (a tab, a heart
with U+FE0F, a lone accent, a private-use character, an unassigned one); a
replace with no `tags` that kept them, `[]` that cleared them; the filter by
one tag and by two; the tags' list, its page of one, and `after=c%2B%2B`; a
rename of two nodes (`{"renamed":2,"left":0}`, the note at revision 5); a
removal with `If-Match` refused (400), then 2 removed, then 0; a restore of
revision 1 that brought `work-space` and `日本` back. **The Mac needs two
exports before `make test`,** as README.org says: `CHEZ_SQLITE3_LIBRARY` and
`CHEZ_SODIUM_LIBRARY`, each Homebrew's library. Without them 18 suites fail:
12 find no libsodium, 6 fail on Apple's SQLite.

**Run on the owner's Mac, by hand, 2026-11-27, before slice 5b's merge:**
`make test` passed 36 of 36 suites, and twenty steps by hand against the
server matched: a link made (201) and made again (200, the first time kept);
a node's links and its backlinks, one a page with `next`; no revision changed
by a link; a self link and an `If-Match` refused (400); no new link to a
trashed node (409) while the old one is kept (200) and listed as trashed; a
link removed (204, then 404); and a purge taking the node's links with it.

**Still GNU-only, found by the macOS audit and left:** `make test` needs `timeout` or
`gtimeout`; `make help`'s awk pattern `.*?` is untested on BSD awk; `check-pins` and
`fetch` use `diff --no-dereference`. On macOS chez-sodium needs
`CHEZ_SODIUM_LIBRARY`, and chez-sqlite3 needs `CHEZ_SQLITE3_LIBRARY` set to
Homebrew's SQLite: Apple's own fails six suites.

**Run on the owner's Mac, by hand, 2026-11-25, at slice 3b's merge:** `make test`
passed 31 of 31 suites (two `/proc` tests skipped), and `techo user add` at a real
terminal hid the password, refused a short one, and made the account. The `mv -h`
branch of `scripts/mv-no-follow-flag` ran there on 2026-11-24. The same day's run
met a submodule left behind by a pull, which is why `make deps` now checks each
pin.

**And at slice 4's merge, 2026-11-25:** `make test` passed 35 of 35 suites. Against
a real server: a login, then a node made (201, `ETag: "1"`), replaced (200,
`"2"`), a stale replace refused (412), revision 1 restored (200, `"3"`), and the
node, the list and the revisions read back as the docs say.

**And for slice 4b, 2026-11-26, on its branch before the merge:** `make test`
passed 35 of 35 suites. Against a real server: a node archived (200, `"2"`, no
body), absent from the default list and present under `?state=archived`,
trashed, refused a replace (409 `wrong_state`) and a stale untrash (412),
untrashed, refused a `DELETE` while active (409), trashed again, purged (204, no
body, no `ETag`), and then a 404.

**And for slice 5a, 2026-11-26, on its branch before the merge:** `make test`
passed 35 of 35 suites. Against a real server: a Note made inside a Project,
the top level and the folder listed, a Task moved in (200, revision 2), refused
by a Journal (409 `invalid_parent`), a Project refused under its own child (409
`would_loop`), the Project trashed with the Task inside still active, its
`DELETE` refused (409 `has_children`), its children moved out in one call
(`{"moved":2,"left":0}`), and then deleted (204).

**And for slice 6, 2026-11-27, on its branch before the merge:** `make test`
passed 40 of 40 suites. Against a real server, twenty steps matched: a Note
with `at`, a Task with a deadline (read as `TODO`), a Contact stored in
Techo's own order; a false date, an unknown member, an email past ASCII and a
blank label each refused (400); a Task marked done, refused a second `done`
(409 `wrong_status`), moved to `WONTDO` with `closed` kept, refused a replace
that changed its status (409 `status_fixed`), kept its props through a replace
with none, reopened with `closed` gone; `done` refused on a Note (409
`not_a_task`); and a restore that brought back the old deadline and left the
Task `DONE`.

## Slices

| # | Slice | State | Waits on |
|---|---|---|---|
| 1 | Skeleton, health endpoint, loop-stall spike | merged (PR #2) | |
| 2 | Migrations, the CLI's `migrate`, `serve`'s check | merged (PR #6) | |
| 2b | The database doorway: write and read workers | merged (PR #7) | |
| 3a | The tables, the key check, the key routes, the error format, the request log | merged (PR #9) | |
| 3b | `techo user add`, login, the rate limit, the hashing worker | merged (PR #12) | |
| 4 | Node create, read, update; revisions; `If-Match` | merged, #15 | |
| 4b | The node lifecycle: archive, trash, purge | merged, #18 | |
| 5a | The tree and move | merged, #19 | |
| 5b | Links | merged, #20 | |
| 6 | Kinds and props; task transitions | merged, #22 | |
| 7a | Tags | merged, #23 | |
| 7b | Search | merged, #24 | |
| 7c | Stopping a read at its deadline or its client's close | merged, #25 | |
| 8 | The change feed | merged, #26 | |
| 9a | Backup and restore | merged, #27 | |
| 9b | The image: one compiled program, `guix pack`, `techo health` | merged, #28 | 9a |
| 10 | A request ID on writes, replayed not repeated | merged, #29 | |
| 11 | The restore mark on writes: a wrong one is refused | merged, #36 | |
| 12 | A route that normalises tags and stores nothing ([issue 33](https://github.com/Kiyomi-Computation-Systems/techo/issues/33)) | merged, #37 | |
| 13 | An OpenAPI description of the API, for tools | merged, #39 | |

## Sibling projects

Each has its own repository, beside this one on the owner's machine, and its own
ledger. The briefs in [briefs/](briefs/) are the snapshots handed over; **the sibling's
own `.plans/` is the truth from then on.**

| Project | Where | State on 2026-11-22 |
|---|---|---|
| chez-sodium | `../chez-sodium` | v0.1.0 (981ba2e, pinned here). Asked on 2026-11-24 whether `password-verify` can tell "could not check" from "wrong" ([brief](briefs/chez-sodium-verify-out-of-memory.md)): no, settled in its M3 plan |
| unique-id | `../unique-id` | v0.1.0 released (2026-11-23, e0ed128), pinned here since slice 3a |
| chez-http-server: `await-outside` | `../chez-http-server` | Released in v0.12.0 (bba2ba6); not on the Akku index yet |
| circuit: the worker | `../circuit` | Issue 53 done: W2, the shell (b7e6f95); W3, the docs (a39346c, 2026-11-24) |
| circuit: `routes-table` | `../circuit` | Issue 60 done the day it was filed (2026-12-06, 45697ce, pinned here) ([brief](briefs/circuit-route-table.md)) |

## Open questions

From [outline.md](outline.md) §14, each for the slice named:

| Question | Slice |
|---|---|
| What the feed says of a link: a `link` row names no target, two rows of a node can carry one revision, and a purge's row means every link of the node is gone | 8 |
| Whether a move into a Journal checks a Note's timestamp, and what of Notes moved in before | 6 |
| A kind that holds some kinds but not all, in the bulk move's filter | 6 |
| Whether a search shows what is inside a trashed folder | 7 |
| Whether the feed gives a moved node's parent: a `move` row names none | 8 |
| Whether `state` behind a large `props` costs the list and the write's check | 6 |
| How the search index forgets a purged node's words | 7 |
| What the feed says of a revision that has no snapshot, or whose node is purged | 8 |
| Search over a join of each node and its newest snapshot, measured at size | 7 |
| Whether `VACUUM INTO` keeps a search index true (it did in a small probe) | 9 |
| The cursor's digest leaves out a link row's `type` and `target`: cover the whole row (decided, owner 2026-11-29; see "Next") | 9 |
| Whether a backup writes a stamp that expires every cursor, closing the restore windows (slice 8's E5) | 9 |
| A Contact's first fields, exactly | 6 |
| The container's stop grace (30 s) and a check that asks more than `/health` | 9 |

## Close-outs

### The first image on ghcr (2026-12-24, the owner)

- **What:** the owner ran `make image`, `make check-image` (15 cases, all
  ok) and `make image-push`. The image is
  `ghcr.io/kiyomi-computation-systems/techo:0.0.0`, digest
  `sha256:c2015c599169d367dfa364f863c0c0eb9c04604c4b2c884ee7d0543dc10370d8`,
  the digest `make image` printed.
- **It was built from `d6bd7de`, #60's branch, not from `main`.** Its
  sources are `main`'s at `f2a8cb8`: the two differ only in
  `docs/api.md`, which is no source of the image. Once #60 is squashed
  its `revision` label names a commit on no branch. An image built from
  `main` and pushed again replaces the tag.
- **The token:** a classic personal access token with `write:packages`
  alone, kept in Docker's login, not in `gh`. The push right was proved
  first with a probe package, `techo-probe-push`.
- **The package is private** (an anonymous pull was a `403` on
  2026-12-24). **The `source` label did not link it to the repository:**
  the owner connected the two by hand. Seen once, so it is no trap yet.
- **It is not a release:** no tag, no heading in the changelog, version
  `0.0.0`.

### The clients' gap reports (2026-12-14 to 24, #48 to #60)

- **What:** thirteen changes to `docs/api.md`, words only, from reports
  by the techo.el and TUI client sessions and from
  [issue 41](https://github.com/Kiyomi-Computation-Systems/techo/issues/41).
  Each sentence was checked against the source and its tests before it
  went in, and the owner ruled on the wording. No server bug, no change
  to the server. #51 also changed `tests/openapi.sls`: #46 had changed a
  sentence in the guide and not its twin there.
- **A report from a trace was always right; a reasoned one was sometimes
  false.** Not adopted: "a `503` is the server's state, not one
  route's"; "`/health` answers `200` only when the database answers";
  "only an ID answered `200` or `404` can turn up in a later feed item".
- **New promises that bind later releases:** what a limit counts (#54);
  a `400` before a `413`, and the echo on a `413` (#55); what a move
  changes (#56); a `400` is final, and a read sent after a feed's answer
  sees every change up to its `latest.seq` (#58); stored props differ
  from sent ones in three named ways only, so a new default must join
  that list (#59). No test holds "a `400` is final" or the read rule as
  a rule.
- **The guide says for clients what Techo does not check:** org's id
  link in a body (#49), and how to write and read a content type (#57).
- **The 48-character cursor's paragraph is cut** (the owner, #50),
  against the close-out below. The server still answers that cursor a
  `410`, and a test holds it.
- **Left:** the description's text on the mark lacks "no mark on the
  answer: send no write"; a label in `tests/test-request-model.sps`
  quotes a sentence the guide no longer has.
- **Next time:** a sentence changed in the guide may have a twin in
  `tests/openapi.sls`: search for it. Trace a sentence in the source
  before it merges, not after (#59's Task sentence was put right by
  #60). Wait on the CI run, not on the pull request's checks, just after
  a push: the checks can read "none" and exit clean.

### The guide's comparison pass (2026-12-13, #44 to #47)

- **What:** the guide read rule by rule against the reference client
  (`tests/request-client.sls`) and against `docs/openapi.yaml`, by two
  read-only reviews. 25 differences, no server bug.
- **The guide was behind the build** in eleven places (a create's
  required members, a list's `404` for a parent that is gone, which
  answers have an `ETag`, a Contact's limits). The description shared one
  example across the state changes and one across the Task commands; a
  test now holds each to where its route leads.
- **Nine client rules had lost a qualifier** the reference client has.
- **The owner's rulings:** a link's `200` and an unlink's `404` settle a
  request as rule 3 lists; a client that keeps marks reads once before
  its first write; an unsent edit is held back after a restore like a
  sent one. An uncovered request after a restore was left.
- **The cut (the owner, 2026-12-13):** nothing is released, so no Techo
  without request IDs, the mark or `normalise` was ever in anyone's
  hands. The guide and the description no longer describe one: request
  IDs' rule 7 (the saved flag, the probe, "uncovered") is gone, and the
  guide says the first release is the oldest Techo it describes. The
  reference client keeps its flag. The 48-character cursor's one `410`
  stays: a client may still hold one.
- **Next time:** when a rule is written into the guide from a model,
  read the two side by side before the merge.

### Slice 13: the OpenAPI description (merged 2026-12-08, #39)

- **Built:** `docs/openapi.yaml`, 33 operations, generated by
  `make openapi` from `tests/openapi.sls`; `make check-openapi` in CI;
  `tests/test-openapi.sps`, which makes every listed status happen on the
  real app; `app-routes` in `(techo app)`; circuit at 45697ce.
- **Found by the closing review:** the changes cursor described narrower
  than the server and the guide (a client that checks its parameters
  would not have sent an older Techo's cursor). Fixed, with `format:
  email`, a header-value check and an exact route check.
- **Found by the outside linter:** the node schema's branches did not
  each require `kind`. Fixed.
- **Closed before the PR, on the owner's word:** the suite reads
  patterns (SRFI 115 from chez-srfi, no new dependency) and the formats
  `uuid` and `uri`, holds every request a case sends to its operation's
  parameters, and has rows at every pattern's edges. Three of the six
  guide faults are fixed: the Request IDs example, the Errors table and
  the unmarked `400` for a bad query. The owner left the other three as
  they are (the plan lists them).
- **Found by the client's read** (the techo.el session, 2026-12-07):
  eight notes, all on prose no test holds. A `412` is now told apart by
  its code, the description says what an older Techo answers, and the
  guide's `unavailable` row has `Retry-After`. Request schemas stay
  exact and the mark's pattern stays, on the owner's word.
- **Next time:** plan the pattern, parameter and format checks from the
  start, and run every suite locally before the push, not only CI.

### Slice 12: the tags' normalise route (merged 2026-12-04, #37)

- **Built:** `POST /v1/tags/normalise`: each sent word's stored form, or
  `null`, in the order sent; nothing written; `parse-normalise-body`;
  `db-read-with-body-as`, a fourth way into the database, the key checked
  before a byte of the body; the guide's "Ask what a tag would be stored
  as". One new suite: 62.
- **Pinned:** the fold of every code point, alone and after a letter, by
  two digests (Chez 10.4.1, Unicode 17.0). A change is the owner's to
  rule on.
- **Measured:** about 9 ms of CPU for the worst 16 KiB, 13 ms through the
  stack; the most CPU for each byte of any route, and no rate limit.
- **Known and left:** the new entry point is for an answer made from the
  body alone, stated and not enforced; `HEAD` and `OPTIONS` on the path
  not probed; refused words compared with a real write only at the pure
  level.
- **What the reviews caught:**
  - the client session's: four sentences the contract had to say (the
    answer is a write's and a rename's; a long word is `null`; each word
    alone; it counts against nothing);
  - the closing review: the plan's cost comparison was false (a write
    stops at its first refused word); the digest pinned a code point
    alone, not in a word; four tests that could not fail.
- **Found on the way:** the JSON reader refuses half a surrogate pair;
  `run-read` inside a handler under test answers a `500` (both in
  traps.md).

### Slice 11: the restore mark on writes (merged 2026-12-03, #36)

- **Built:** `Techo-Mark` on every answer a node-routes job leads to,
  read in the job that read its data; an optional mark on the sixteen
  write routes; `412` `restored`, nothing written, no ID kept; the order
  key, request ID, mark, node; the request machine's three events and one
  command; a plan may answer its own job's refusals; no migration; the
  guide's "The restore mark". Three new suites: 61.
- **Verified in the four layers,** each with one restore: the model, to
  the start or to a backup taken at any step (four wrong servers, eight
  wrong clients, the no-mark limit); its traces and 500 seeded runs on
  the real routes with a real backup and restore; one test with the true
  commands; 155 route tests. The export has 27 files, the 21 older ones
  as they were.
- **Known and left:** a client that sends no mark; a file put back by
  hand (a backup copy put back twice shows one mark); layer 3 does not
  catch three of the wrong clients, layer 1 does. Not modelled or run:
  more than one backup or restore in a run; the lookup as two steps;
  pipelining or the upgrade with a restore. One trap named, not
  reproduced: a backup and restore pair on a large shared test file.
- **What the reviews caught:**
  - the client session's: a rule that forbade a correct re-send; the
    mark on every answer, the lookup's and the `4xx` too; the request ID
    and `restored`;
  - the model: an old file's late answer settling a request the sync had
    sent again (N9), and two properties no older one covered (S6, S6k);
  - my own faults that got past a suite: a link's kept answer not scoped;
    the sync's comparison without the node's state (a write merged onto a
    trashed node lands on it archived);
  - the closing review: **every layer restored only to a run's start,**
    so none saw a backup that holds the client's own write (N10); the
    guide compared less of the node than the reference client; a
    `restored` refusal that committed its job passed two suites.
- **Found on the way:** a file's first mark is random and may have no
  letter (a flaky test); a program dies at expansion on a name no import
  provides; a helper defined lower is undefined above; `grep -c` exits 1
  on none (all in traps.md).

### Slice 10: a request ID on writes (merged 2026-12-01, #29)

- **Built:** `Techo-Request-Id` on thirteen write routes: applied or
  replayed, never both; `409` `request_id_reused`; the echo;
  `GET /v1/requests/{id}`; migration 11; `(techo request-id)`, a table
  and a pure step; the guide's "Request IDs". Five new suites: 58.
- **Verified in four layers:** an explored model with a reference client
  (227 tests, 3.6M worlds); its traces replayed on the real routes; 500
  seeded random-client runs; two copies at once through the doorway.
- **Moved on:** a body past its cap is answered by the route (`413`, with
  the echo); `TEST_TIMEOUT` is 600 s. Known and left: a link's ID is kept
  only on a change (S1's stated limit); the random-client layer never
  purges; seven traps named in the plan are not reproduced, so not
  recorded; the two long suites are not split. Not checked: login
  ignoring the header.
- **What the reviews caught:**
  - the client session's: the upgrade between copies (a client's covered
    rule), the order of checks as a promise, `no-store` on the lookup;
  - the model: two flaws in the rules (L1, L2) before any server code;
  - layer 3: the reference client merged an edit in twice (finding F),
    hidden behind a bound of three IDs;
  - the closing review: the guide's rule 9 had lost its condition; a
    node's `404` was unsound for a write sent before its create is
    answered; a purge's ID bug passed layers 1 to 3; two tests that could
    not fail; the echo's exceptions worded four ways.
- **Found on the way:** a suite killed at 300 s under load reads as a
  flake; a planted mutant reaches every program started meanwhile; the
  server trims a header before any handler; `hex(NULL)` is `''` (all in
  traps.md).

### Slice 9b: the image (merged 2026-11-30, #28)

- **Built:** `techo health`, a table of 15 rows and a libuv shell;
  `scripts/compile-program.ss`, `make program` and `check-program`, in CI
  too; `guix/techo.scm`, `image/Dockerfile`, `make image`, `check-image`
  (15 cases) and `image-push`; the guide's "Run it in Docker". Two new
  suites: 53.
- **Answered:** 9a's two questions for the image. The run lock holds
  between containers on one volume. Restore's scan sees only its own pid
  namespace, and as root in a container not even another user's programs
  without `CAP_SYS_PTRACE`: 9a's guide and record said otherwise, and are
  corrected. And I1 to I5, in the plan.
- **Moved on:** nothing. Known and left: `make image` cannot see a change
  `git status` cannot; two error paths of `health` no test tells apart;
  256 MiB leaves about 25 MiB spare. Not checked: Docker Desktop, rootless
  Docker, Podman, a network volume, a cold Guix, arm64.
- **What the reviews caught:**
  - the plan's review: `health` as planned got a 400 (no `Host`), then
    waited out its timer (no `Connection: close`); every `techo` process
    run by `docker exec` is charged to the server's memory limit, so 128
    MiB was wrong; check 12 passed either way; the guide's claim about
    clients' addresses was a measuring mistake;
  - the build's review: `check-image` left an unnamed volume each run;
    the guide's Compose file made volumes of its own, a restart loop; a
    changed `ENV` or `HEALTHCHECK` passed every case; `image-push` could
    push an older commit's image; no test held the timer over the
    connect.
- **Found on the way:** a connect to `0.0.0.0` reaches this machine, so a
  test must read the `Host` received; a server that closes hides a client
  that waits for the end; two builds of one Chez program differ without
  a fixed session key (all in traps.md). The image has no `stty`:
  `user add` at a terminal refuses, in one line now.

### Slice 9a: backup and restore (merged 2026-11-30, #27)

- **Built:** `techo backup PATH [--scrub]` and `techo restore FILE`;
  the restore mark, in every file (migration 10) and every cursor (64 hex
  digits); restore as a table of 61 rows with a model that explores
  376,536 worlds; `(techo files)`, the first foreign calls of Techo's own;
  the run lock, `flock` on the database's directory, taken by every
  command that opens the database; the scan of `/proc` for another
  program with the file open. Four new suites: 51.
- **Answered:** slice 8's E5, the restore windows: a restore by the
  command expires every cursor. And B1 to B11, R1 to R8, V1 to V5 and the
  scan, in the plan.
- **Moved on:** the image, to slice 9b. For it: restore cannot see a
  program on the host or in another container. Known and left: the few
  milliseconds between the scan and the move; another user's processes
  when not root; two restores at once where the file system cannot lock;
  a file SQLite calls no database cannot be held. Not checked: NFS and
  overlayfs, chown as root, a Linux with no `/proc`.
- **What the spike and the reviews caught:**
  - the spike: `VACUUM INTO` syncs its output and takes 1.7 s for 204 MB;
    an immutable open misreads a WAL file's mode (traps.md);
  - the plan's review: R1 to R8, among them a resume that could place
    another backup's copy, so restore always starts over;
  - the build's review: a link at `TECHO_DB_PATH` replaced by a file; two
    restores placing each other's copy; a connection opened in the gap
    before the move; the mode lost; a rerun naming a copy as the old
    database;
  - the second review, of the lock, the hold and the model alone, asked
    for by the owner: the model had no program that opens without a lock.
    An idle `sqlite3` shell, opened before the restore, wrote afterwards
    and left the restored file malformed, with restore ending 0. Hence
    the scan. It also found the model wrong about a stray `-wal` (SQLite
    folds any), and a link to nothing escaping the lock;
  - the foreman's mutants: a release that never closed the held
    connection passed the shell's suite; it has a test now.
- **Found on the way:** closing any descriptor of a file drops the
  process's locks on it; SQLite leaves the `-wal` behind when the file
  was renamed under it; an open takes no lock and binds the side files
  to the name (all in traps.md). The first Mac run failed three suites:
  the tests read `/proc/locks` and called GNU `stat`. They are portable
  now, with five tests skipped by name there.
- **Agents:** two spikes, the plan's review, three builders, two reviews
  and two fix rounds on Opus; the feed library and the Mac port of the
  tests on Sonnet.

### Slice 8: the change feed (merged 2026-11-29, #26)

- **Built:** a pure library, `(techo feed)`: the cursor, its digest and its
  verdict; migration 9, a link's `type` and `target` on `changes`; the
  store's three reads; `GET /v1/changes` and `GET /v1/changes/latest`, one
  read job each; the code `cursor_expired` (410); the model follows both
  accounts' feeds; a sync suite, a client that follows the guide's rules
  against a real file. Two new suites: 47.
- **Answered:** the three open questions kept for this slice.
  - *What the feed says of a link:* its item carries `link`, the type and
    the target; two items of a node can carry one revision, so a client
    never skips a link item by revision; a purge's item has `node: null`,
    which means every link of the node is gone, and the other ends get no
    item.
  - *A moved node's parent:* every item carries the node as it is now, its
    `parent` with it.
  - *A revision with no snapshot, or a purged node:* `node.snapshot` is the
    newest snapshot's revision, so a body is fetched only when it is above
    the one held; a purged node's items stay, each with `node: null`.
  - And F1 to F8, E1 to E5 in the plan: an opaque cursor, 50 a page and 100
    at most, every row kept, every change shown whatever the node's state.
- **Moved on:** an account-wide list of links, to a later slice. A backup
  stamp that would close the restore windows, weighed in slice 9 (E5).
  Known and left: the digest does not cover a link row's type and target (a
  re-link after a restore at the same seq, millisecond, source and revision
  to another target would pass): the owner moved the fix to slice 9, see
  "Next"; HEAD on the two routes and a 7c stop
  during a feed page are not tested; the sync suite's restore pages from a
  caught-up cursor, a mid-replay one is held by the routes suite alone.
- **What the spike and the reviews caught:**
  - the spike: seq order is commit order with no gaps; a page costs the same
    at 5 million rows; a coalesced feed costs 6.3 s a page; min and max in
    one statement scan (traps.md);
  - the plan's review: a check on the resume row barely beat a bare number,
    so the cursor binds to the page's newest row; `string->number` accepts
    signs and fractions in radix 16; a page's `latest` must not be a cursor;
  - the foreman's rerun of the review's model at another seed: 2 silent
    restores in 4,000, one a time collision, so the check became a digest of
    the row, and one a window no cursor sees (E5);
  - the build's review: no bug in the server. The guide did not say to do a
    page's reads before saving its cursor (12 and 24 of 30 crash runs
    diverged when a client did not); it named only some restore windows; no
    test held "no 410 without a restore" but the model; migration 9's time
    was half the measured one.
- **Found on the way:** issue #21's rule for a 410, "drop what the scan does
  not list", loses links to archived targets when a client also drops their
  links. The guide says: start again and replace the copy.
- **Run on the owner's Mac:** see "Run on the owner's Mac" above.
- **Agents:** six, about 1.9M tokens: the spike (Opus, 378k, 33 min), the
  plan's review and its follow-up (Opus, 347k, 32 min), the pure library
  (Sonnet, 65k, 2 min), migration 9 and the store (Opus, 332k, 33 min), the
  routes, model and sync suite (Opus, 514k, 64 min), the build's review
  (Opus, 292k, 30 min). The foreman wrote the guide and changelog.
- **Learned:** rerun a reviewer's model at a seed of your own before quoting
  its "0 in 4,000". And a guide's rules are a program: a client that
  follows them to the letter, run against the server, found two the prose
  had wrong.

### Slice 7c: stopping a read (merged 2026-11-29, #25)

- **Built:** a transition table, `(techo read-cell)`, with its suite, diagram
  and a model-based test; in the doorway, a cell for each read, a cancel at a
  deadline or a client's close, and a watchdog thread that repeats the
  interrupt; the search excerpt around the first match. One new suite: 45.
- **Answered:** writes are never stopped; one 10 s deadline; a close stops a
  read too; the watchdog; the excerpt's 16 KiB cap; the one-prefix limit and
  the 16-word cap stay (O1, O2, D1 to D6, E1 to E4).
- **Moved on:** nothing. Known and left, in the plan's "The build": no test
  holds the watchdog's 1 ms pause; one test rests on a 20 ms nap; three tests
  the plan listed were not built.
- **What the measurement and the reviews caught:**
  - the measurement: a cancel before the job starts was ignored; done must
    come before the ROLLBACK, or an interrupt there closes the reader for
    good; the lost-interrupt window is 155 µs, not a few; a prefix's cost
    follows the whole server's notes;
  - the plan's review: a failed thread start gave a 500; the "forgot the
    mutex" detector could not fail; ADR-0007 wants all three layers;
  - the build's review: the non-stop canceller test failed every time on one
    CPU; two tests that could not fail; a constraint and a trap's rule the
    code had passed. Sound: no interleaving lands an interrupt after a job
    ends, and no input breaks the excerpt's rule.
- **Found on the way:** Chez's collector starts threads of its own, which an
  existing thread count saw once the doorway changed (traps.md).
- **Run on the owner's Mac before the merge:** see "Run on the owner's Mac"
  above.
- **Agents:** six, about 1.9M tokens: the measurement (Opus, 489k, 92 min),
  the plan's review (Opus, 339k, 32 min), the read-cell table (Sonnet, 74k,
  2 min), the excerpt (Opus, 278k, 52 min), the doorway (Opus, 407k, 83
  min), the build's review (Opus, 332k, 28 min). The foreman wrote the guide
  and changelog.
- **Learned:** measure before deciding: four parts of the first sketch were
  wrong, and only running them showed it. And a test that needs two threads
  to meet should be run on one CPU before it is trusted.

### Slice 7b: search (merged 2026-11-28, #24)

- **Built:** a pure library, `(techo search)`, the query's parser; migration
  8, `nodes.words`, the view `nodes_text` and the FTS5 index `nodes_fts`; the
  store keeps the index around each change, with no trigger; `GET /v1/search`;
  `techo search rebuild` in `(techo search-rebuild)`. Two new suites: 44.
- **Answered:** words, phrases and one prefix a query, newest first, no rank;
  the owner inside the match; at most 10 terms and 16 words; an excerpt that
  is the body's opening 240 characters (Q1 to Q7, R1 to R8, H1 to H6, E1, E2).
- **Moved on:** interrupting a read, an excerpt of the match, more than one
  prefix: slice 7c. Noted, not built: nothing checks for SQLite 3.44 or FTS5
  as the server starts; `words` relies on `json_tree`'s order.
- **What the reviews caught that the builders could not:**
  - the plan's: ten prefixes cost ten single ones; Contact words needed four
    members left out; a rebuild beside a server;
  - the build's: FTS5's `snippet` costs the square of a row's matches, so one
    64 KiB note held a search 5 s (the plan's own flaw); a long phrase was one
    term; a letter and a stripped mark passed as a 2-letter prefix; two
    overclaims in the guide. Sound: account isolation, the index over 2,400
    random jobs, the purge promise, migration 8 over old data.
- **Run on the owner's Mac before the merge:** see "Run on the owner's Mac"
  above.
- **Agents:** seven, about 2.4M tokens: the plan's review (Opus, 441k, 36
  min), the parser (Sonnet, 75k, 3 min), the store (Opus, 425k, 54 min), the
  route (Opus, 404k, 53 min), the model (Opus, 499k, 62 min), the build's
  review (Opus, 325k, 26 min), E1 and E2 (Opus, 248k, 46 min).
- **Learned:** a cap has to bound every function the statement calls, not
  only its rows. And the foreman's own edits need the checks an agent's get:
  two decision records were overwritten by their amendments in one push, and
  only a later read found it.

### Slice 7a: tags (merged 2026-11-28, #23)

- **Built:** two pure libraries, `(techo chars)` and `(techo tags)`; migration
  7, `node_tags` and `revisions.tags`; four routes (`?tag=` on the list,
  `GET /v1/tags`, `POST /v1/tags/rename` and `/remove`); `retag` in the
  lifecycle table. Two new suites: 42. The model sends tags from a corpus
  written by hand and runs about 38,800 requests in 50 s.
- **Answered:** tags are node content, replaced whole, in every snapshot; one
  stored form, folded by the server; 50 a node; no inheritance; a rename or
  removal in steps of 500 with no snapshot (S1, G1 to G8, H2 to H6, F1 to F6).
- **Moved on:** search, to slice 7b. Kept ready: tags as records with ids, if
  renaming by steps proves too slow; ten statements more for a rare tag under
  a huge parent.
- **What the reviews caught that the builders could not:**
  - the plan's: the fold needed a second NFKC; a sent tag needed a bound
    before folding (a 2 MiB tag held the loop 2.5 to 7.5 s); the index did
    not begin with the owner; the filter was 100 times slow in its bad cases;
    a create with `tags` would have been refused;
  - the build's: no bug, in 370 raced pairs and 106 mutants. Six kinds of tag
    accepted that would have been frozen: unassigned code points, 22
    invisible or blank ones, a leading combining mark, typographic dashes
    kept apart from `-`, private use. All ruled on by the owner and built.
    Two mutants no test caught, since only cost changed; five false sentences
    in the guide.
- **Run on the owner's Mac before the merge:** see "Run on the owner's Mac"
  above.
- **Learned:** a rule that must hold for stored data forever has to be checked
  against the future of the tables it reads, not only today's. And a test of
  "it is fast" needs the choice made pure, so the choice can be tested.

### Slice 6: kinds and props; task transitions (merged 2026-11-27, #22)

- **Built:** four pure libraries, `(techo when)`, `(techo contact)`,
  `(techo tasks)` and `(techo props)`; `props-of` in the store; three routes,
  `done`, `wontdo`, `reopen`; four codes. No migration. Four new suites: 40.
  The model sends props from a corpus of 115 and runs about 37,000 requests
  in 38 s.
- **Answered:** fixed members per kind, add-only for good; a 4 KiB cap; a
  When in three forms that the server never compares; a Task's status moved
  only by a command, each a revision; a Contact as a strict subset of
  JSContact; old Tasks read as `TODO` (P1 to P14).
- **Moved on:** nothing. Kept ready: a rebuild of `nodes` with props last, if
  the cap is ever raised past about 8 KiB (a page of 51 costs 6.7 ms at 4 KiB
  and grows in line with it).
- **What the reviews caught that the builders could not:**
  - the plan's: props were judged inside the job, on the writer; "the store
    needs nothing new" was false; a transition through `node-command` would
    have raised; the canonical form was not pinned; `wrong_status` meant two
    things;
  - the build's: no bug, in 270 raced pairs and 121 mutants. Three rules too
    loose, which P3 would have frozen: any character past ASCII in an email
    address, U+2028 and U+2029 in every string, and a string of only spaces.
    All three tightened on the owner's word. Ten false or thin sentences in
    the guide.
- **Run on the owner's Mac, by hand, before the merge:** see "Run on the owner's
  Mac" above.
- **Learned:** with an add-only rule, the review that matters most is of what
  is accepted, not of what is refused. A loose rule cannot be fixed later.

### Slice 5b: links (merged 2026-11-27, #20)

- **Built:** migration 6 (`links`, `links_target`); a new pure `(techo links)`
  with `link-command`; two events more in the lifecycle's table; nine
  statements and four procedures in the store, and the purge's two deletes;
  three routes. One new suite: 36. The model runs about 34,800 requests in
  33 s (it was 24,400 in 22 s).
- **Answered:** three fixed types; directed, one per source, type and target;
  no bump, no `If-Match`, a change row on the source; no new link at a trashed
  end, a kept one still 200; a purge takes the node's links and is not blocked
  by them (K1 to K8).
- **Moved on:** what the feed says of a link, to slice 8. A cap on a node's
  links, kept ready.
- **What the reviews caught that the builders could not:**
  - the plan's: my store split was an import cycle; a change row with no bump
    broke seven of the model's laws; `INSERT OR IGNORE` read a null as "already
    there"; a typed page with the cursor's row value left its index (39 ms a
    page); the two events would have made `node-command` raise; a page figure
    of mine was of 6 rows, not 51;
  - the build's: no bug, in 100 rounds of races and 42 mutants. Two test gaps
    (a 204's headers, the time read once), three false or thin sentences in
    the guide, and K7's price at size: seconds for every account, and a 504
    that lands.
- **CI's first run failed one test:** a plan line that reads differently in
  CI's SQLite 3.45.1 than in the container's 3.53.1. The test now drops the
  one word that differs.
- **Run on the owner's Mac, by hand, before the merge:** see "Run on the owner's
  Mac" above.

### Slice 5a: the tree and move (merged 2026-11-26, #19)

- **Built:** migration 5 (`nodes.parent`, `nodes_parent`); `may-hold?`,
  `parent-verdict` and two more events in `(techo nodes)`; `ancestors`,
  `children-heads`, `move-node!`; two routes, `move` and `move-children`; the
  list's `?parent=`; three codes. No new suite: 35, with the pure suite at
  4,383 tests, the route suite at about 570, and the model at about 24,400
  requests a run in 22 s.
- **Answered:** only a Project or a Journal has children; a parent is set at
  the make or by a move; a move writes no snapshot; a loop is refused and a
  parent may have 63 ancestors; trash touches one node; a purge waits for the
  node to be empty; a bulk move, and no bulk purge yet (T1 to T10).
- **Moved on:** links, to 5b.
- **What the reviews caught that the builders could not:**
  - the plan's: the walk up was fast in my probe by luck, and 375 ms written
    the plain way; a bulk move could answer "moved 0" with movable children
    left; it had no place in the tables; migration 5 broke four test files no
    task owned; the model's laws were false for a bulk move;
  - the build's: the bulk move's rule was said twice with nothing holding the
    copies equal; the guide's folder section was wrong in six places. No bug,
    and none of its 29 mutants survived.
- **Two holes in the decisions, documented and left:** a folder inside a
  trashed one still takes new nodes; a tree's depth has no bound, and a folder
  64 levels down holds nothing.
- **What I got wrong:** the walk's probe; "the depth cap bounds it" of inherit
  on read; a brief that said every 400 logs no account.
- **The agents:** the plan's review (Opus, 285k tokens, 19 min); task 1, the
  store (Sonnet, 163k, 30 min); 2, the pure rules (Opus, 245k, 16 min); 3, the
  routes (Opus, 355k, 43 min); 4a, the model (Opus, 534k, 71 min); 4b,
  integration (Sonnet, 148k, 55 min); the build's review (Opus, 299k, 24 min);
  its fixes (Sonnet, 104k, 10 min).
- **Run on the owner's Mac, by hand, before the merge:** see "Run on the owner's
  Mac" above.

### Slice 4b: the node lifecycle (merged 2026-11-26, #18)

- **Built:** migration 4 (`nodes.state`); the lifecycle's table and
  `node-command` in `(techo nodes)`; `set-node-state!` and `purge-node!`; five
  routes; `wrong_state`; `journal_size_limit` and `secure_delete` set by
  `open-techo-db`. No new suite: 35, with the route suite at 378 tests and the
  model at about 16,400 requests a run.
- **Answered:** the states are active, archived and trashed; archive and trash
  can be undone and a purge cannot; a state change bumps the revision and writes
  no snapshot, so a node's body is its newest snapshot's; a purge empties the
  row and keeps it, so the id is never used again (L1 to L11).
- **Moved on:** children of a trashed node, to slice 5.
- **What the reviews caught that the builders could not:**
  - the plan's: my purge figure came from `:memory:` (1 ms; the file's is 390 ms
    and a 211 MB `-wal`); the records forbade the slice until amended; no
    interface gave a state change its 404 or 412; `node-head` would have found a
    purged row; three of slice 4's invariants were false under L4;
  - the build's: nothing set `secure_delete`, on which "gone for good" rested;
    the docs still said every write is kept. No bug, and none of its 30 mutants
    survived.
- **What I got wrong:** the `:memory:` measurement, the second of its kind after
  slice 4's body cap. It is a trap now.
- **Changed from slice 4:** the model no longer asks `(techo nodes)` what to
  expect. It states the rules itself.
- **Left as they are:** a purge past the deadline answers 504 and finishes;
  purged text can stay in the `-wal` until the next write; a list of a rare
  state reads the account's rows.
- **The agents:** the plan's review (Opus, 249k tokens, 16 min); task 1, the
  store (Sonnet, 151k, 11 min); 2, the table (Opus, 192k, 14 min); 3, the routes
  (Opus, 278k, 31 min); 4a, the model (Opus, 349k, 48 min); 4b, integration
  (Sonnet, 99k, 23 min); the build's review (Opus, 324k, 43 min).
- **Run on the owner's Mac, by hand, before the merge:** see "Run on the owner's
  Mac" above.

### Slice 4: nodes, revisions and `If-Match` (merged 2026-11-25, #15)

- **Built:** `(techo nodes)`, `(techo node-store)`, `(techo node-routes)`,
  `(techo requests)`; `db-write-with-body-as` in `(techo auth)`; migration 3;
  seven routes; the write machine; four new suites, 35 in all, one a model test of
  300 random sequences by two accounts.
- **Answered:** an id must be version 7; a node is made by `PUT` with
  `If-None-Match: *`; the ETag is the revision; a body is kept once, in its
  snapshot; a node has an integer key beside its id; the key is checked before a
  body is read (D1 to D12).
- **Moved on:** the lifecycle, to 4b.
- **What the reviews caught that the builders could not:**
  - the plan's: a column behind a large body costs a walk of its pages; login's
    member check, copied, would have held the loop a minute a request;
  - the build's: my figure for the loop's cost was 13 times too low, because I
    measured a request shaped like a note and not a hostile one; a list that read
    every body passed every test, since no answer showed it.
- **What to keep:**
  - Measure a cost with the worst input, not the usual one, before putting it to
    the owner.
  - A probe that stores 0 hides what a real value costs.
  - What an answer cannot show needs a check on the statement itself.
  - A brief that says "at least one row" or "101 is a 400" from memory is wrong
    as often as right: three builders corrected mine against the records.
- **Agents:** the plan's review (Opus, 289k tokens, 20 min); tasks 1 (Sonnet,
  121k, 13 min), 2 (Opus, 238k, 26 min), 3 (Opus, 286k, 30 min), 4 (Sonnet, 92k,
  12 min), 5a (Opus, 330k, 34 min), 5b (Sonnet, 130k, 19 min); the build's review
  (Opus, 362k, 28 min); task 9, its fixes (Opus, 262k, 31 min); task 10, the key
  before the body (Opus, 360k, 43 min).
- **Run on the owner's Mac, by hand, after the merge:** see "Run on the owner's
  Mac" above.

### The clause 11 flake (2026-11-25)

- **What it was:** three integration tests failed once in a while, and once in CI.
  The helper that writes rows until it is killed opened its report with
  `(file-options no-fail append)`, which empties the file at every open. A kill
  between the open and the write left no number.
- **The fix:** `no-truncate`. A new test holds that the report has a line for every
  batch, and failed every time before the fix.
- **How it was found:** the integration suite now prints what a failing test
  expected and saw, and six copies pinned to two cores showed it.
- **What to keep:** a flake was recorded twice as "not this slice's" and left. It
  then failed a CI run. A flake gets its own task when it is first seen.

### Slice 3b: users and login (merged 2026-11-25, PR #12)

- **Built:** `(techo login)`, `(techo limiter)`, `(techo address)`,
  `(techo passwords)`, `(techo hasher)`, `(techo users)`, `(techo wiring)`;
  `POST /v1/login`; `techo user add` and `techo user password`;
  `TECHO_BEHIND_PROXY`; machine 3 with the hasher; eight new suites, 31 in all, one a
  model test of 300 random sequences. No migration.
- **Answered:** hashing has its own worker; the limit's numbers; the proxy setting is
  a count; one `serve` a file; NFC; what a timed-out request logs (ADR-0006,
  ADR-0009, ADR-0013, amended).
- **Two reviews.** The plan's found the 100-key cap missing and login's body errors
  wrong. The build's found no hole, and that the program's wiring was still untested.
- **What went well:** the owner said "go on its notice", and the notice carried the
  verbs' behaviour; probes checked it and corrected one claim; each hand-back met
  mutants of the parent's own (about thirty); the model test caught every one of its
  24 mutants.
- **What did not:**
  - **the wiring gap came back.** 3a's close-out named it, and 3b's plan still left
    `techo.sps` to the parent with no test. Eighteen mutants survived there. A
    slice's plan must give the program's own wiring a task and a suite;
  - one full run on the pin's branch failed and its output was not kept;
  - a probe's line numbers were wrong throughout, though its facts held;
  - two builders were briefed to plant mutants in `src/` while sharing the checkout.
    They were told in time to use a copy. Nothing went wrong.
- **Recorded, not fixed:** see the plan's closing review.
- **Answered after the build** (owner, 2026-11-25): the request log's `address` is
  the client's behind proxies, by the same count as the login limit.

### Slice 3a: keys (merged 2026-11-24, PR #9)

- **Built:** migration 2; `(techo errors)`, `(techo keys)`, `(techo accounts)`,
  `(techo store)`, `(techo auth)`, `(techo routes)`, `(techo log)`; `GET /v1/account`,
  `GET /v1/keys`, and revoke and regenerate; `docs/api.md`; eight new suites, 23 in
  all. With it, the carry-overs: `make submodules`, the Makefile on macOS, `make
  clean` on a read-only directory, `make check-makefile`.
- **Answered:** an id is a UUID; a request is one job, so a 503 is a "no" for all of
  it; the error format, paging and times (ADR-0002, amended).
- **Three reviews, two of the plan and one of the build.** Each found what the last
  could not: the key table could not pass its own library's checks; a 409 that could
  never be reached; and, in the build, that nothing tested the program's random bytes.
- **What went well:** probes first; mutants planted on every hand-back (about twenty,
  and five more by the closing review); the reviewer shipping migration 2 in a
  scratch copy to find the suites it would break before any builder met them.
- **What did not:**
  - an agent's test of `make clean` deleted the real `build/` under two running
    probes (`traps.md`: a variable does nothing to a path the recipe spells out);
  - two builders wrote code before its tests (the store, and the integration tests
    of behaviour already built), and showed teeth by mutants afterwards;
  - the plan's checks never reached `techo.sps`'s own wiring, so three program-level
    mutants survived until the closing review.
- **Recorded, not fixed:** see the plan's third review. The fixture's migrations now
  follow the shipped list, and the replay is pinned to the first migration, so the
  next shipped migration should break neither.

### Slice 2b: the doorway (PR #7, 2026-11-24)

- **Built:** `(techo transaction)`, `(techo doorway)` and `(techo serve)`;
  `TECHO_DB_READERS`; `serve` opening and stopping the workers by a table; six new
  suites, fifteen in all; ADR-0013; the "Upgrading" section of `docs/running.md`.
- **Decided on the way:** D1 to D11 of the plan, all as recommended. A job gets a
  handle, never the connection. Every job checks the file's version first. A
  connection is never reopened. The writer's tear-down only closes.
- **Verified:** every `make` check on the final tree. Nine model configurations, up
  to 325,355 worlds each, with T1, T2, T4 to T6 and T8 to T10 holding. 921 traces and
  17,876 steps replayed on real SQLite, 94% of them real. Real threads and a real
  server: 1,000 writes each read back, a read during a held write, a full queue,
  `SIGTERM` idle and mid-write, `kill -9` mid-write, a `migrate` beside the server.
- **Not verified:** CI, until the pull request runs it. A signal in the 70 ms
  between the workers opening and the server listening. Nine table rows on real
  SQLite: they are reached only by injection, since SQLite cannot be made to fail a
  plain `BEGIN`, a version read, a `ROLLBACK` or a close. That SQLite is busy nowhere
  but at `BEGIN IMMEDIATE`.
- **Left for later:**
  - What the third review recorded and did not fix (the plan's last section).
  - Two places where the model is wrong off the real tables' paths, pinned as
    expected failures in the replay suite. The model is the one to change.
  - Keeping `migrate` out by a lock, and exiting on "moved" (ADR-0013).
  - A count of unfinished statements from chez-sqlite3, as a second guard.
  - Slice 2's "nothing stops `migrate` beside a running server" is now detected, not
    prevented.
- **Found on the way** (each in [traps.md](traps.md)):
  - A statement a job leaves open outlives its transaction.
  - SQLite can end a transaction and raise in the same call.
  - A `PRAGMA` run inside a transaction can outlive it, and `EXPLAIN` does not stop
    one.
  - A read-only connection that closes last leaves the `-wal`.
  - `exit` does not wait for threads.
  - Lines written from two threads run together.
- **What each review caught:** the first, that a dropped statement survives the
  rollback, which made the handle. The second, that the handle's check missed a call
  that raises after SQLite ended the transaction. The third, `EXPLAIN PRAGMA`, and a
  write thread on a file it may not write. Each was in a part the review before it
  had caused to be written.

### Slice 2: migrations (PR #6, 2026-11-23)

- **Merged:** `techo migrate`; `serve`'s database check; `(techo machine)`,
  `(techo migrations)` and `(techo db)`; the explorer and the file's model; ten suites;
  `make machines`; ADR-0012 and [schema.md](schema.md).
- **Decided on the way:** the doorway is slice 2b; tables arrive with their slices; ids
  are blobs; migrations are Scheme data, forward only; the version is `user_version`;
  a file that will be refused is opened only read-only; a hot rollback journal is
  named, not recovered.
- **Verified:** every `make` check on the final tree, and CI green on its first run.
  2.96 million model worlds with M1 to M12 and ML1 to ML3 holding; 818 traces replayed
  on real SQLite; `kill -9` mid-migration and mid-write in WAL.
- **Not verified:** Ctrl-C on a real terminal; a kill during the WAL conversion; a disk
  filling at `COMMIT`; 8 of the 14 list shapes in the suite (all 14 passed once by
  hand).
- **Left for later:**
  - Nothing stops `migrate` beside a running server. Slice 2b can close it.
  - Ctrl-C during a migration exits 255 and prints nothing.
  - A `COMMIT` inside a migration is stopped by the check on the shipped list, not at
    run time.
  - The binary's output on a run that made progress and then failed has no test.
  - Layer 3 has no property tying a result's kind to the file. Layers 2 and 4 hold it.
  - unique-id v0.1.0 is released and not pinned: slice 4 takes it.
- **Found on the way** (each in [traps.md](traps.md)):
  - Chez's `equal-hash` reads only the start of a value.
  - `pkill -f` kills the shell that runs it.
- **What the verification caught that the reviews did not:** the exploration found
  R26b's hole, which two plan reviews had read past. The closing review then found
  the trailing-slash bug, which no layer could: the model assumed Chez and SQLite
  agree on what a missing file is, and no clause said so.

### Slice 1: the skeleton (PR #2, 2026-11-22)

- **Merged:** the Makefile and Guix container, the pins (Akku.lock and three
  submodules), `techo serve` with `GET /health`, `techo version` and `help`, five
  suites with 75 tests, Linux CI, the loop-stall spike and its report.
- **Decided on the way:** slice 2 waits for `await-outside`; writes and reads on
  separate threads; the worker modelled and verified; `techo user add` in slice 3; a
  pin is a full commit SHA (ADR-0011, amended).
- **Filed:** circuit 51 (merged there as 5cf5946) and 53; chez-http-server 262.
- **Verified:** every `make` check on the final tree, and CI green on its first run,
  which is also the fresh clone.
- **Not verified:** a commit's worst time on a quiet disk. The spike's disk numbers
  were taken on a busy host.
- **Left for later:**
  - `check-pins` compares version ranges, not resolved versions.
  - `techo help x` exits 0 while `techo version x` exits 2.
  - Copied comments name test scripts Techo does not have.
  - The 25 ms worst write in memory is unexplained (the report says how to find out).
- **Found on the way** (each in [traps.md](traps.md)):
  - A step that clears shared build output breaks a second run beside it, and `$$` is
    the same in every container.
  - A shallow checkout has no tags.
  - A benchmark that syncs measures whatever else is writing to the disk.
- **What the review caught that the builders and the lead did not:** the CI blocker,
  and that the lead's own fix for the race was broken. Both came from the read-only
  review at the end, on code that every local check passed.

### The outline (PR #1, 2026-11-22)

- **Merged:** [outline.md](outline.md) and three briefs, for chez-sodium, a UUID
  library (now unique-id), and chez-http-server's `await-outside`.
- **Decided in discussion:** what ADR-0001 to ADR-0010 now record.
- **Filed:** chez-http-server issue 260.
- **Not verified:** nothing was run. The proposal was read against chez-http-server's
  source; libsodium's signatures in the chez-sodium brief were from memory.
- **Found on the way:**
  - Akku's `uuid` package has versions 1 to 5 only, and its name is taken.
  - A worker thread's blocking C call still stalls the loop unless the call is
    `__collect_safe`. chez-sqlite3's are.

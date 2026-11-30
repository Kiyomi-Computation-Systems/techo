# Slice 8: the change feed

Date: 2026-11-29
Status: planned and reviewed 2026-11-29 (the last section: where it and the
text above disagree, the review wins); built and merged 2026-11-29, #26 ("The build", at the end). The owner decided E1 to E5 on 2026-11-29. The owner decided F1 to F8 and the
links list on 2026-11-29. It follows
[7c](2026-11-28-slice-7c-interrupt.md), merged as #25.
Records: ADR-0004 (the sequence, the tombstone, a link's row), ADR-0002
(paging, errors). Asked for by
[issue #21](https://github.com/Kiyomi-Computation-Systems/techo/issues/21).
Measurements: [the spike](research/2026-11-29-slice-8-change-feed.md).

## What this slice does

Every change already writes a row in `changes`, in its own transaction.
Nothing lets a client read them. This slice adds the read side: a client asks
"what changed after my cursor?" and gets pages of changes, each with the node
as it is now. A client that was offline, or is syncing for the first time
while other devices write, ends with the right notes.

## Decided (the owner, 2026-11-29)

| | Question | Ruling |
|---|---|---|
| F1 | Endpoints | `GET /v1/changes?after=&limit=` and `GET /v1/changes/latest`. Every page carries `latest` too. |
| F2 | The cursor | An opaque string. Each item and `latest` also carry `seq`, a number, for the client to compare. The string holds a check, so a cursor from before a restore is refused. |
| F3 | An item | The change (seq, op, revision, time, node id) and the node as the list shows it, without its body. `node` is `null` once the node is purged. |
| F4 | A link's item | Migration 9 adds `target` and `type` to `changes`. Rows written before it keep them empty. |
| F5 | Page size | The list's: 50 by default, 100 at most. |
| F6 | Retention | Every row is kept. The error exists now: `410`, code `cursor_expired`. |
| F7 | Archived and trashed nodes | Every change is shown, whatever the node's state. |
| F8 | A purged node's earlier rows | Kept, and the guide says so. |
| | An account-wide links list | A later slice. |

The owner also said: push back on the client's issue where the client could
do better. See "For the client".

## The design

1. **A pure library, `(techo feed)`.** It holds what needs no database:
   - the cursor's text: 32 lower-case hex digits, 16 of the row's `seq` then
     16 of the row's `created`. The cursor before any change is 32 zeros;
   - `cursor-verdict`: given a cursor's two numbers, the owner's newest
     `seq`, and the `created` of the row at the cursor's `seq` (or none), it
     answers `page` or `expired`. Expired is: ahead of the newest; no row
     there; a row with another time. A cursor of `seq` 0 is a page when its
     time is 0, else expired;
   - an item's JSON from a row.
2. **Three statements in the store,** each scoped to the owner:
   - `changes-latest`: the newest row's `seq` and `created`, one primary-key
     seek;
   - `change-at`: the `created` of the row at one `seq`;
   - `changes-page`: the rows after a `seq`, in order, `LIMIT ?`, each
     `LEFT JOIN`ed to its node's row where the node is not purged, with the
     node's tags and its newest snapshot's revision.
   No statement asks for the lowest and the highest `seq` together (the
   spike's trap: 292 ms at 5 million rows).
3. **One read job a request.** A page reads `changes-latest`, checks the
   cursor, then reads the page: one snapshot, so `latest` and the items
   agree. It goes through `db-read`, so slice 7c stops it like any read.
4. **Migration 9:** `ALTER TABLE changes ADD COLUMN target BLOB` and
   `ADD COLUMN type TEXT`. `insert-link!` and `delete-link!` write both.
   Measured: 0.5 s a column on 6 million rows, no row rewritten.
5. **The answers.**

   `GET /v1/changes/latest`:
   ```json
   {"cursor": "00000000000000200000019a1c2b3d4e", "seq": 32}
   ```
   An account with no change answers the zero cursor and `seq` 0.

   `GET /v1/changes?after=CURSOR&limit=N`:
   ```json
   {"items": [{"seq": 17, "op": "link", "id": "<node id>", "revision": 11,
               "created": 1795515226017,
               "link": {"type": "mentions", "target": "<node id>"},
               "node": {"...": "the list's item", "snapshot": 9}}],
    "cursor": "<where to resume>",
    "latest": {"cursor": "...", "seq": 32}}
   ```
   - No `after` means from the first change.
   - `cursor` is always a string: the last item's, or `after` back when the
     page is empty. It is not named `next`, because it is never `null`: a
     loop that pages until `null` would never end.
   - `link` is there on `link` and `unlink` items only. It is `null` on a
     row written before migration 9.
   - `node` is the node now, not as it was at the change. `snapshot` is the
     revision of its newest snapshot: the body changed after revision R only
     if `snapshot` is above R.
   - `node` is `null` for a purged node, on its purge item and on every
     earlier item of it.
6. **Refusals.** `400` `invalid_request` for an `after` that is not 32 hex
   digits, given twice, or a `limit` the list refuses. `410` `cursor_expired`
   for a cursor the verdict expires. `401` as everywhere.

## What a client may rely on

- Items come in `seq` order, with no number missing and none added later
  below one already seen (measured: 0 faults in 8,400 pairs).
- After `latest` answered, every later request sees at least the changes up
  to it.
- An empty page means caught up at that moment.
- The replay has covered a target when an item's `seq`, or the page's
  `latest.seq` on an empty page, reaches the target's `seq`.
- An item with an `op` the client does not know means "this node changed".

## For the client (issue #21)

The issue's protocol works: start cursor, scan, target, replay, poll. In the
spike's model it converged in 1,000 of 1,000 runs with this item shape, with
crashes too. Where the client could do better, to be posted on the issue:

1. **Do not skip an item because its revision is already held.** A link
   changes no revision, so several items share one. A client that skipped
   them had a wrong graph in every run.
2. **Fetch a body only when `snapshot` is above the revision the body was
   fetched at.** A move, a state change and a tag step change no body. This
   cut the replay's fetches by 37%.
3. **Treat an item as "this node changed, here it is now", never as history.**
   Applying a page twice is then harmless, which is what makes a crash before
   a checkpoint safe.
4. **`node: null` means drop the node and every link to and from it.** A
   purge writes no row on the other ends of its links.
5. **A target cursor is not needed to finish the first sync.** Replay until a
   page's last `seq` reaches `latest.seq` as that page reports it. The target
   only helps a progress bar.
6. **On `410`, scan again.** It follows a restore from backup on the server.
7. **The graph's first scan costs one links request a node,** until a later
   slice adds an account-wide links list. A client can fill links as nodes
   are opened instead.

## Tasks

0. **Records** (the foreman): ADR-0004 and ADR-0002 amended; the constraints;
   `schema.md`; the min/max trap; the ledger's three open questions answered.
1. **`(techo feed)`**, pure, with its suite: the cursor's text both ways, the
   verdict's every case, an item's JSON.
2. **The store:** migration 9, the link rows' two columns, the three
   statements with their plans held by tests, the page at a purged node.
   `src/techo/migrations.sls`, `src/techo/node-store.sls`, their suites.
3. **The routes and the model:** the two routes in `node-routes.sls`; the
   feed in `tests/nodes-model.sls` (after every random job, the whole feed
   equals the model's log); the issue's four acceptance cases in
   `tests/test-integration.sps`; a new suite, `tests/test-feed-sync.sps`: a
   client following the issue's protocol against the real routes, with random
   writes between its requests and crashes, ends with the server's active
   nodes and links.
4. **The guide and changelog** (the foreman): `docs/api.md` "Changes",
   `docs/running.md` (migration 9; a restore expires cursors), `CHANGELOG.md`.

Then a read-only review of the build.

## Not in this slice

An account-wide links list. Trimming old rows. A push channel (the client
polls). A batch fetch of bodies.

## Not checked by anyone

A cold cache; a real restore from a backup file (slice 9 makes backups); two
changes of one account in the same millisecond at the same `seq` across a
restore, which the cursor's check cannot tell apart.

## The review (2026-11-29)

A read-only review on Opus, with its own model of the plan's item shape
(`build/review-8-plan/model.sps`: two clients, restores, crashes). The
foreman ran its hex probe again; the model's figures are from its saved
output.

### What changes in the plan

1. **The cursor's check moves to the page's newest row** (if E1 is taken).
   As planned, a cursor at or below a backup's newest `seq` passes after a
   restore, though its page showed nodes as they were later. Silently wrong
   in 43 of 1,000 runs for the issue's client and 319 for a replay from
   zero; a bare number did 57 and 328. Bound to `latest`: 0 in 4,000 restore
   runs, and no false `410` in 10,000 runs without a restore.
2. **The cursor is parsed a character at a time,** `0-9a-f` only, each part
   below 2^63, before any job. `string->number` in radix 16 takes `-…f`,
   `#e…`, `a/b` and `a@b`, and a `seq` of 2^63 raises in the bind: a 500.
3. **An item's JSON takes the node's JSON as an argument.** The list's item
   is built inside `node-routes.sls`; `(techo feed)` does not copy it.
4. **`changes-page` answers, a row:** seq, op, node id, revision, created,
   type, target, snapshot, and the Node or `#f`.
5. **Files given to a task:** `src/techo/errors.sls` and
   `tests/test-errors.sps` (the code `cursor_expired`) to task 1;
   `tests/shipped-migrations.scm` and `tests/test-migrations.sps` to task 2;
   `tests/test-node-routes.sps` to task 3.
6. **Migration 9's text,** frozen once shipped:
   `ALTER TABLE changes ADD COLUMN target BLOB CHECK (target IS NULL OR length(target) = 16)`
   and `ALTER TABLE changes ADD COLUMN type TEXT` (E4).
7. **The client's rules are written first** (below), and the sync suite's
   client follows them to the letter.
8. **The newest row is read by `ORDER BY seq DESC LIMIT 1`:** no row on an
   empty account.

### Tests added

- **The sync suite** compares each active node whole (body, tags, props,
  parent) and the links against the database, not the routes. It has a
  restore case (copy the file with the doorway closed, write more, put the
  copy back, page from mid-replay) and old link rows with no target.
- **The model** checks each item's `node` and `snapshot` against its world,
  on both accounts, incrementally after each job and whole at each
  sequence's end.
- **One read job a request,** counted: the only test that catches `latest`
  and the items read in two snapshots.
- **Paging edges:** limit 1; exactly `limit` rows, then an empty page whose
  cursor is `after`; `after` at the newest; limit 0 and `after` twice are
  400; 101 counts as 100; an empty account; a page across a purge.
- **Text:** the page statement holds `n.state <> 'purged'` and no `body`; no
  statement on `changes` holds both `min(` and `max(`.
- **The verdict:** every input case. No transition table is owed (ADR-0007):
  it has no state.

### The client's rules, corrected

1. Apply a page's items in order. An item's `node` is the node now, so
   applying it again is harmless. A `link` or `unlink` item is one edge made
   or removed: apply it in order too.
2. Never skip a `link` or `unlink` item by revision. Other items may be
   skipped when the node is held at `node.revision` or above.
3. Fetch a body when none is held, or when `node.snapshot` is above the
   `revision` of the answer the body came from.
4. `node: null`: drop the node and every link to and from it, and do not
   apply that item's `link`.
5. A node first met by an item other than its `create`: read its out-links
   once. (An archived node's links are older than any scan of active nodes.
   Without this rule the graph was wrong in 11 to 54 of 1,000 runs.)
6. The first sync is done when a page is empty or its last `seq` reaches
   that page's `latest.seq`. Never judge by "fewer items than `limit`".
7. On `410`, rebuild: scan again, drop what the scan does not list, and set
   unsent edits aside to send again.
8. An item's top-level `revision` is the change's. It is no `If-Match` and no
   reason to skip.

### Records the plan amends (task 0 and task 4)

`docs/api.md`: Paging (the feed's `cursor` is never `null`), Errors
(`cursor_expired`), the purge (every earlier change of a purged node stays
in the feed, and its id as a link's target), Links (the other end gets no
change row). ADR-0004's links amendment, point 3; ADR-0002's paging;
`schema.md`.

### For the owner

| | Question | Options | Recommended |
|---|---|---|---|
| E1 | How strong is the restore check? | (a) as planned, the claim reworded; (b) the cursor also holds the page's newest `seq` and its time, 48 hex digits; (c) b, plus a stamp written by a backup, in slice 9 | (b) |
| E2 | A first sync by replay alone, with no `after` and no scan | Document it beside the scan, or not. In the model it converged 1,000 of 1,000 with 24% fewer requests and no links requests. It moves more bytes on a large account, and a later trim of old rows would end it | Document both; the client picks by `latest.seq` |
| E3 | A page's `latest` | `seq` and a cursor, or `seq` only. A cursor there invites "resume from latest", which skips rows | `seq` only |
| E4 | Migration 9's text | As point 6 above | Yes |

**Decided (the owner, 2026-11-29):** E1 (b), E2 both documented, E3 `seq`
only, E4 yes.

### The check, run again (2026-11-29)

The foreman ran the review's model at another seed (4242), and the check
bound to `latest` was not clean: 2 silent runs in 4,000 with a restore. The
reviewer traced both, and the foreman ran its fix at seed 9001.

- **One was the check's own flaw.** A new row at the same `seq` in the same
  millisecond as the lost one passes a check of the time alone. So **the
  cursor's check is a digest of the row at `latest`,** not its time: 64 bits,
  FNV-1a, over its seq, created, node, revision and op. With it, no such
  collision at four seeds.
- **The other is a window no cursor can see.** A backup taken after a page's
  `latest`, and before the body fetches that follow the page or the rest of
  a crashed page, is not in the cursor. With the digest: 3 silent runs in
  4,000 restores at seed 9001, each one such a window.
- **No false `410`:** 0 in 4,000 runs without a restore at seed 9001.

So the cursor is 48 hex digits: the resume `seq`, the page's newest `seq`,
and the digest of that newest row. `(techo feed)` has the digest; the store's
`change-at` answers the whole row. The guide names the windows.

| | Question | Options | Recommended |
|---|---|---|---|
| E5 | Close those windows too? | (a) no: name them in the guide; (b) a "seen" token on every answer that carries a node, which the client sends back (0 silent in 4,000 at seed 9001, and it touches every node route's answer); (c) a stamp a backup writes, in slice 9 | (a) now, (c) weighed in slice 9 |

**Decided (the owner, 2026-11-29):** E5 (a). The guide names the windows.

### Not checked by anyone (added)

A restore that lands between a page and the body fetches after it, or
during a scan. An item's size in bytes (the review's 0.5 KB is a guess). How
long the model's suite takes with the feed checks.

## The build (2026-11-29)

Built as planned, in four tasks, then reviewed read-only.

- **The routes' item** puts `snapshot` after the list's members of `node`.
  A bare `after=` is a `400`.
- **The model** reads both accounts' feeds on from a saved cursor after each
  request that made a write job, and whole at each sequence's end.
- **The sync suite** chose where the rules were silent, and the guide now
  says each: a `link: null` item means read the source's links; a `404` on
  a node's read drops it as `node: null` does; a page's body and links
  reads come before its cursor is saved; on a `410` the copy is replaced by
  what a new first sync reads (rule 7 as first written lost links to
  archived targets).
- **The build's review** found no bug in the server. Fixed: the guide's
  missing rule on when to save a cursor, the restore windows named whole,
  the two first syncs' different copies, migration 9's time; tests that no
  `410` comes without a restore (routes and sync); the changes statements
  hold no two aggregates of any name.
- **Known and left:** the digest does not cover a link row's type and
  target; HEAD on the two routes and a 7c stop during a feed page are not
  tested; the sync suite's restore case pages from a caught-up cursor.

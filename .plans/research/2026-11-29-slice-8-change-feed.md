# Slice 8 spike: the change feed

Date 2026-11-29. Measured by an Opus agent; the foreman ran the inventory, the
ordering probe (seed 77, and its `stale` mutant) and the min/max timing again,
and they agree. The decisions in section 6 are the agent's proposals, not yet the owner's. Branch `slice-8-change-feed`, tree of `19ba3fc`. Chez Scheme 10.4.1 in the Guix container; SQLite 3.53.1 (the container's) and 3.45.1 (`build/ci-sqlite/`). Each claim says where it comes from: **[read]** the code, **[run]** a probe here, **[model]** the item 4 model.

## In short

- Every node change writes its row in its own transaction. A link writes one row, on its source, and it does not name the target. A purge writes one row, and nothing on the nodes at the other ends of its links. Refusals write none. [run, read]
- Seq order is commit order, with no gaps. A read started after a cursor read returned saw every commit up to that cursor in 8,400 of 8,400 pairs, on both SQLite versions. [run]
- A page costs the same at 10k and 5M rows: 0.3 ms for 100 rows, 0.5 ms with each node's state, parent and revision. A change row is 60.5 bytes on disk, 57.7 MiB a million. [run]
- A coalesced feed is slow (6.3 s a page at 5M, even with an index). It also breaks the issue's "covered the target" test. The raw log with each node's current state converges in every run. [run, model]
- Found beyond the issue: putting min and max in one statement scans the whole range (292 ms at 5M). If every row of an owner is trimmed, seq starts again at 1. A restore from backup rewinds seq, and a bare-number cursor cannot see it. A client's graph needs one links request per node at scan time. [run]

## 1. Inventory: what each mutation writes

Run through the real routes (`node-routes` inside `wrap-server`, the test doorway, a real file): `inventory.sps`, output in `inventory.out`. [run] The store's `insert-change!` is called by `insert-node!`, `write-node!`, `set-node-state!`, `move-node!`, `insert-link!`, `delete-link!` and `purge-node!`. Only `retag-changes` writes rows in bulk. Nothing deletes from `changes`. [read: node-store.sls, grep of src/]

| Request | Rows | op | On | Revision | Snapshot there | What a client holding only the row must fetch |
|---|---|---|---|---|---|---|
| `PUT` create, 201 | 1 | `create` | the node | 1 | yes | the node (the row has no parent, kind or content) |
| `PUT` replace, 200 (archived too) | 1 | `update` | the node | +1 | yes | the node |
| `POST .../restore` | 1 | `restore` | the node | +1 | yes, a copy (which one is not named) | the node |
| `POST archive`, `trash` | 1 | `archive`, `trash` | the node | +1 | no | nothing, if it keeps only active nodes |
| `POST unarchive`, `untrash` | 1 | `unarchive`, `untrash` | the node | +1 | no | the node (it may never have held it) |
| `POST done`, `wontdo`, `reopen` | 1 | the same | the node | +1 | yes (body copied) | the node (props changed) |
| `POST move`, even to the same parent | 1 | `move` | the node | +1 | no | the node (the row has no parent) |
| `POST move-children` | 1 per child moved, ≤ 1,000 | `move` | each child | child's +1 | no | each child; **the folder gets no row** |
| `PUT` link, 201 | 1 | `link` | the source | source's present revision | not always | the source's out-links (no target or type); **the target gets no row** |
| `PUT` link, 200 (already there) | 0 | | | | | |
| `DELETE` link, 204 | 1 | `unlink` | the source | present revision | | as `link` |
| `DELETE` link, 404 | 0 | | | | | |
| `DELETE` node (purge), 204 | 1 | `purge` | the node | +1 | none left | nothing (404); **every link to and from it is gone, and the other ends get no row** |
| `POST tags/rename`, `remove` | 1 per node, ≤ 500 a step | `tags` | each node | +1 | no | each node (the row has no tag names) |
| a tag step with no carrier | 0 | | | | | |
| any refusal (412, 409, 404) | 0 | | | | | |

**Rows that cannot tell the client what happened:**

- **Several rows share one revision.** N1's rows 15 (`move`), 17 and 18 (`link`) and 19 (`unlink`) all carry revision 11. A client that skips rows by revision loses link changes.
- **Many rows point at a revision with no snapshot.** These are every state change, move, `tags` and link row. Do not take a row's revision as a snapshot to fetch.
- **A purge leaves the node's earlier rows.** After the purge, N1 still had all 18 of its earlier rows. Its `nodes` row stays too: state `purged`, title `''`, and both times kept. `GET` answers 404, and the links both ways were gone (0 left).
- **Some rows never say what changed.** A bulk move's children, a tag step and a move say that something changed, not what. `restore` does not name the source revision. A link row names no target.

## 2. Ordering and atomicity

`order.sps` runs the doorway's real workers on a real file in WAL: `make-doorway`, one writer thread and N reader threads, each call the handler of one request in the server's test host. [run]

- **Writes.** 40% updates, 30% creates, 20% archive or unarchive, and 10% tag-rename steps of 200 nodes in one transaction. Each write job returns the seqs it took and a job index counted on the writer thread.
- **Reads.** A cursor read R1 runs `max(seq)` and `count(*)`. After R1 returns, the same handler runs a check read R2.
- **What R2 checks.** R2 counts four things up to R1's cursor: the rows; the nodes at a revision behind their row; the created nodes that are missing; and R2's own max.

| SQLite | Readers | Write jobs (rows) | (a) seq not last + 1 | (a) reads with max ≠ count | (a) reads below a returned max | (b) pairs | R2 on another thread | (b) faults |
|---|---|---|---|---|---|---|---|---|
| 3.53.1 | 2 | 1,200 (26,275) | 0 | 0 of 1,200 | 0 of 2,400 | 1,200 | 672 | 0 |
| 3.53.1 | 4 | 2,000 (38,816) | 0 | 0 of 2,000 | 0 of 4,000 | 2,000 | 1,490 | 0 |
| 3.53.1 | 8 | 2,000 (38,418) | 0 | 0 of 3,200 | 0 of 6,400 | 3,200 | 2,814 | 0 |
| 3.45.1 | 4 | 2,000 (42,000) | 0 | 0 of 2,000 | 0 of 4,000 | 2,000 | 1,541 | 0 |

- **Every read saw a gap-free prefix of seqs** (max = count), so commits became visible in seq order. "Below a returned max" checks every read against every earlier read or write that had returned to the loop. [run]
- **The checks were watched failing.** In mutant `gap`, a create also writes a row 2 beyond max: 29 of 40 reads saw max ≠ count. In mutant `stale`, the cursor reports max + 1: 33 of 80 reads fell below a returned max, and in 33 of 40 pairs R2 saw less than the cursor. The job-order check (first column) holds by construction, since there is one writer thread. The reader checks are the independent evidence. [run]
- **Why it holds.**
  - `insert-change` takes `coalesce(max(seq), 0) + 1` inside the job's `BEGIN IMMEDIATE`. One thread writes (`make-worker ... 1`), and SQLite's write lock would order any other connection as well. Nothing deletes rows, and a rolled-back job uses no number.
  - A read job begins with `BEGIN` and its `user_version` read, which takes a fresh WAL snapshot.
  - The handle finishes every statement, so no old snapshot carries over to the next job (traps.md, "A statement a job leaves open").
  [read: node-store.sls, doorway.sls]
- **No failing interleaving was found.** The two ways found to break the cursor are outside the doorway: trimming every row of an owner, and a restore (§5).

## 3. Cost at size

`build-feed.sps` copies `build/spike-7c/data/p200.db` to `data/feed.db` and adds 6,008,755 rows. Writes are interleaved across accounts at random, each node's first row is its `create`, and links do not bump a revision. [run]

| Account | Rows | Nodes with rows |
|---|---|---|
| A | 5,000,000 | 200,001 notes |
| C | 998,755 | 99,862 bare rows |
| B | 10,000 | 1,001 notes |

Times are in ms: the median of 20 runs on one read-only `open-techo-db` connection, with the first run in brackets. The OS cache was warm; a cold cache could not be made without root. Each time covers preparing and stepping the statement and turning its rows into vectors, not JSON.

**Plans.** These are the same on 3.53.1 and 3.45.1, on this file and on a fresh file of five nodes (`plans.out`):

- page: `SEARCH changes USING PRIMARY KEY (owner=? AND seq>?)`
- latest: `SEARCH changes USING PRIMARY KEY (owner=?)`
- page + nodes: `... SEARCH n USING INDEX nodes_owner (owner=? AND id=?)`, with the `CROSS JOIN`, the plain `JOIN` and the `LEFT JOIN` excluding purged rows alike.

**The latest cursor** costs 0.01 ms at every size, on both versions. An account with no row answers 0 on both.

| Page (cursor at) | B 10k, 3.53 | B, 3.45 | C 1M, 3.53 | C, 3.45 | A 5M, 3.53 | A, 3.45 |
|---|---|---|---|---|---|---|
| 100, start | 0.30 | 0.28 | 0.29 | 0.28 | 0.30 | 0.28 |
| 100, middle | 0.29 | 0.28 | 0.30 | 0.28 | 0.30 | 0.28 |
| 100, end | 0.29 | 0.28 | 0.30 | 0.28 | 0.30 | 0.28 |
| 100 + nodes, start | 0.46 | 0.42 | 0.46 | 0.42 | 0.46 | 0.42 |
| 100 + nodes, middle | 0.46 | 0.44 | 0.49 (0.93) | 0.45 (0.90) | 0.50 (0.78) | 0.46 (0.76) |
| 100 + nodes, end | 0.48 | 0.45 | 0.50 (0.91) | 0.47 (0.88) | 0.50 (0.75) | 0.46 (0.72) |
| 500, start / middle / end | 1.42 / 1.42 / 1.44 | 1.39 / 1.40 / 1.38 | 1.42 / 1.42 / 1.43 | 1.39 / 1.40 / 1.39 | 1.43 / 1.52 / 1.42 | 1.40 / 1.38 / 1.40 |
| 500 + nodes, start / middle / end | 2.33 / 2.27 / 2.29 | 2.13 / 2.20 / 2.21 | 2.23 / 2.97 / 2.94 | 2.15 / 2.73 / 2.85 | 2.23 / 3.15 / 3.13 | 2.16 / 3.02 / 3.07 |
| past the end (empty) | 0.01 | 0.01 | 0.01 | 0.01 | 0.01 | 0.01 |

**A page whose item carries the node's head.** That is the node as the list shows it (kind, state, parent, title, content type, props, revision, times, tags as a JSON array) and its newest snapshot's revision, on account A (`head.out`):

| Page | 3.53.1 | 3.45.1 |
|---|---|---|
| 100, start / middle / end | 1.24 / 1.33 / 1.62 | 1.09 / 1.19 / 1.50 |
| 500, start / middle / end | 5.96 / 8.01 / 8.14 | 5.48 / 7.52 / 7.60 |

Its plan is the same on both versions. Besides the `nodes_owner` search, it uses one search of `sqlite_autoindex_revisions_1` and one of `node_tags_node` per row.

**A coalesced page** holds each node once, at its newest row after the cursor (§4, shape C). Pages are of 100, on 3.53.1 (`coalesce-*.out`):

| Account | No new index: start / middle / end | Index `changes(owner, node, seq)`: start / middle / end | Rows read to fill it from the start |
|---|---|---|---|
| B 10k | 172 / 101 / 0.62 ms | 3.78 / 1.64 / 0.34 ms | 7,998 |
| C 1M | > 20 s (stopped) / > 20 s / 0.7 ms | 481 / 21.5 / 0.35 ms | 436,314 |
| A 5M | > 20 s (stopped) / > 20 s / 0.7 ms | 6,323 / 1,793 / 0.40 ms | 3,441,818 |

- **The index is 254 MB** (42.3 bytes a row) and took 4.3 s to build.
- **A `nodes.last_seq` column with an index `(owner, last_seq)`** pages in 0.30 to 0.35 ms everywhere. Its index is 8.8 MB, and adding, filling and indexing the column took 0.93 s. But every change, a link included, would then have to write the node's row, which ADR-0004 (amended for links, K4) rules out.
- **3.45.1:** both plans were checked on the small file and are the same. The coalesced timings were not run there.

**Bytes.** By dbstat on 3.53.1 (`bytes.out`), `changes` is 363,798,528 bytes for 6,008,755 rows:

- **60.5 bytes a row, 57.7 MiB a million.** The payload is 54.6 bytes a row and the pages are 95% full.
- **It is 27% of this 1.25 GiB file.** For comparison, `revisions` is 409 MB and `nodes_fts_data` 285 MB.
- **Appending 500 rows to A** grew the file by 7 pages (28 KiB).

**What change rows add to a write**, timed in jobs of the doorway's own shell that roll back, so the commit is not included (`addon.out`):

| | 3.53.1 | 3.45.1 |
|---|---|---|
| tag rename step on A (500 nodes; 3,500 left) | 71.5 ms | 68.2 ms |
| of which its 500 change rows (`retag-changes`) | 1.44 ms (2%) | 1.37 ms |
| bulk move of 1,000 children on A | 61.9 ms | 60.8 ms |
| of which 1,000 `insert-change` | 11.2 ms (18%) | 11.5 ms |
| the same 1,000 `insert-change` on B (10k rows) | 11.5 ms | 10.5 ms |
| one replace (`write-node!`) / its change row | 0.28 / 0.01 ms | 0.25 / 0.01 ms |

**A trap, reproduced** (`minmax.out`). `SELECT coalesce(min(seq),0), coalesce(max(seq),0) FROM changes WHERE owner = ?` takes 292 ms at 5M on 3.53.1 and 286 ms on 3.45.1, because it scans the owner's range. `min` alone takes 0.01 ms, and so does `max` alone, or the two written as two scalar subqueries. The one-statement form's plan reads `SEARCH changes USING PRIMARY KEY (owner=?)`, the same text as `max` alone, so a plan test cannot catch it.

## 4. The client protocol, simulated

`model/feed-model.sps` is in memory with no I/O, seeded, and uses none of Techo's code. [model] Its output is in `model/feed-model.out`: 1,000 runs per shape per setting.

- **The server** has nodes (state, revision, parent, content and body versions), links and a change log. Its writes, as Techo does them, are:
  - creates with random ids, so they land on both sides of the scan;
  - updates, restores and task commands;
  - moves, and bulk moves of up to 8 children;
  - tag steps over up to 10 nodes in any live state;
  - the five state changes, and a purge that drops links both ways with one row;
  - link (on the source, no bump) and unlink.
- **The client** follows the issue:
  1. It saves a start cursor.
  2. It scans active nodes by id, in pages of 20, with a `GET` of each listed node and its out-links.
  3. It takes a target cursor.
  4. It replays from the start cursor in pages of 10, saving its cursor after each page. It is "covered" when a page's `next` reaches the target.
  5. It polls until the writes stop and a page comes back empty.
- **Churn** is 0 to *k* other-device writes between every two client requests. In the crash setting, a crash applies part of a page and loses the checkpoint.

**The shapes:**

- **A**, the raw log: each item is (seq, node, revision, op).
  - The client skips a row at or below the revision it holds.
  - On `archive` or `trash` it drops the node. On other ops it sends a `GET`.
  - On `link` or `unlink` it reads the source's out-links again, never skipping by revision.
  - On `purge` it drops the node and every edge touching it.
- **A-target**: A, but a link row names its target and type, and the client applies it directly.
- **A-naive**: A, but link rows are also skipped by revision.
- **A-purge-out**: A, but a purge drops only the node's own out-links.
- **B**: A, plus each item carries the node's state, parent and revision at read time.
  - The client drops a node that is not active without a `GET`.
  - It applies a move without a `GET` when it holds the revision just before it and nothing came after.
- **B-head**: each item carries the node's head as the list shows it, and its newest snapshot's revision. The client sends a `GET` only when that snapshot revision has changed.
- **C**, coalesced: each node once, at its newest row after the cursor.
  - The client drops a node on `archive` or `trash`, and otherwise sends a `GET`.
  - It reads a held node's links again, since a link change can hide behind a later row.
- **C-plain**: C without that links re-read.
- **C-now**: C plus the current state.
- **D**: B, but rows of nodes that are not active now are left out (purges kept).

**Results at churn 0 to 3**, no crash. GETs are per run, in the replay only. The scan costs about 38 GETs and 37 links GETs in every shape.

| Shape | Covered at target | Converged | Graph right | GETs | GETs of a node not active | Links GETs |
|---|---|---|---|---|---|---|
| A | 1000 | 1000 | 1000 | 80.3 | 6.3 | 58.4 |
| A-target | 1000 | 1000 | 1000 | 80.1 | 6.2 | 30.1 |
| A-naive | 1000 | 1000 | **0** | 79.7 | 6.1 | 30.1 |
| A-purge-out | 1000 | 1000 | **684** | 79.3 | 6.2 | 58.2 |
| B | 1000 | 1000 | 1000 | 67.3 | 0 | 56.8 |
| B-head | 1000 | 1000 | 1000 | 50.3 | 0 | 57.4 |
| C | **705** | 1000 | 1000 | 79.9 | 4.7 | 95.9 |
| C-plain | **703** | 1000 | **515** | 80.2 | 4.6 | 50.0 |
| C-now | **702** | 1000 | 1000 | 75.2 | 0 | 124.8 |
| D | **175** | **39** | **300** | 68.2 | 0 | 51.1 |

**At churn 0 to 8** these numbers fall apart: C is covered at the target in 49 runs, C-now in 32, and D converges in 31. Replay GETs are 169.8 for A, 153.9 for B and 114.5 for B-head. **With crashes** (churn 3, crashes in at least 998 of 1,000 runs), A, A-target, B, B-head, C and C-now converge 1000 of 1000.

**The issue's acceptance cases** are fixed cases, and every shape passes all four:

- **The empty account** gets cursor 0 and then sees its first create.
- **Behind the scan**, a create (id 5), an untrash (10) and an unarchive (15) all happen behind a page already read, and all three are held after the replay.
- **Listed, then purged before its `GET`**, the node answers 404. The feed has its purge (`trash`, `purge` in A and B; `purge` in C and D), and the client ends without the node or its links.
- **A crash before a checkpoint** recovers by replaying from the prior cursor (the crash runs above).

At churn 1 and above, the random runs exercised case 1 in 945 to 1,000 runs per shape, and at churn 3 case 2 in 94 to 139 runs per shape.

**What breaks:**

- **Coalescing breaks "covered".** The smallest case, in pages of 2 from start cursor 1:
  1. seq 2 changes X;
  2. seq 3 makes Y;
  3. seq 4 makes Z, and the target is 4;
  4. seq 5 changes X again.

  The coalesced page is [Y@3, Z@4], and its `next`, 4, reaches the target. X's change at 2 is not applied, because it waits at seq 5. The raw log pages [X@2, Y@3], [Z@4, X@5] are covered. Coalescing also saves no GETs: a client that `GET`s the current node already skips the older rows by revision.
- **Filtering rows by the node's current state (D)** never tells the client that a node left the active set.
- **Deduplicating by (node, revision)** loses link changes (A-naive).
- **A purge handled one way** leaves stale incoming edges (A-purge-out).

**Links.** A client can keep a correct local graph from rows that name no target: 1,000 of 1,000 runs for A and B, if it does three things.

1. It reads the source's out-links again on every `link` or `unlink` row.
2. It never deduplicates those rows by revision.
3. It drops every edge touching a purged node, both ways.

Rows that name their target halve the links GETs (58.4 to 30.1). Either way, the scan needs one links request for each node: Techo has no account-wide links list. [read: node-routes.sls]

## 5. Retention

- **Keeping everything costs 60.5 bytes a row, 57.7 MiB a million changes** (§3). Here that is 27% of the file at about 25 changes per node. [run]
- **What a purge leaves in `changes` today:** every earlier row of the node, plus its own `purge` row. That is each op and its time, kept forever (18 rows for N1). The docs say only that "its times, and the fact that it existed" stay. [run, read: docs/api.md]
- **A trimmed cursor can be told apart from the others** by `min(seq)` and `max(seq)` alone, each in its own statement (`retention.out`, a copy of feed.db, B's rows 1 to 4,000 trimmed) [run]:

  | Cursor | First row after it | Verdict |
  |---|---|---|
  | 0, 3999 | 4001 | expired (cursor < min − 1) |
  | 4000, 7000 | 4001, 7001 | page |
  | 10000 | none | caught up (cursor = max) |
  | 12000 | none | ahead (cursor > max) |

- **Trimming every row of an owner starts seq again at 1.** The next change took seq 1, and a client at cursor 10000 then gets empty pages for good. A trim must keep the owner's newest row, or a high-water mark elsewhere. [run]
- **A restore from an older backup rewinds seq.** The probe restored to seq 5000, then wrote 5,000 new changes. A client at bare cursor 9000 gets a normal page from 9001, so it never receives new rows 5001 to 9000 and keeps notes that no longer exist. The row at seq 9000 now has another `created` (1795552154990 against 1900000004000). So a cursor that also carries its row's `created` lets the server refuse it. [run]
- **Trim cost**, on the server's settings (`secure_delete` on): [run]
  - 100,000 rows of A per transaction took 66 to 100 ms.
  - 1,000,000 rows in one transaction took 644 ms, and the `-wal` grew to 59.8 MB before the commit.
  - 1.5 M rows trimmed freed 21,928 pages, and the file does not shrink.

## 6. Decisions for the owner

**D1. The endpoint, and where the latest cursor is read.**

- (a) `GET /v1/changes?after=&limit=`, answering `{"items": [...], "next": ..., "latest": ...}`, with `GET /v1/changes/latest` answering `{"cursor": ...}`.
- (b) The latest cursor as a member of `GET /v1/account`.
- (c) A header on every answer.

Facts: any read job gives the issue's guarantee (§2). `latest` in a page costs one PK seek (0.01 ms). With no `after`, the page would read from 0, as other lists do.

**Recommendation:** (a), with `latest` in every page too.

**D2. The cursor's encoding.**

- (a) **The bare seq, as a JSON number.** The client compares `next` with the target itself. It matches the revisions list, whose `after` and `next` are numbers. It cannot detect a restore (§5).
- (b) **An opaque string of seq and a check, such as the row's `created`.** It detects a trim, a cursor ahead of `latest` and a restore (§5). The client cannot compare such cursors, so covering the target needs either a documented rule ("cursors order by their leading number") or an `until=` parameter that ends the replay at the target.
- (c) **The number, plus a separate `check` member** that the client saves and sends back.

**Recommendation:** decide now, since the format is a wire contract. I recommend (b) with the leading-number rule: one string to save, and a restore is caught.

**D3. The item's shape, and what a link item carries.**

- (A) **The raw row.** It converges, but costs a GET even to learn that a node was archived (6.3 wasted GETs a run).
- (B) **The row plus the node's current state, parent and revision.** It converges, wastes no GETs, makes 16% fewer GETs, and costs 0.5 ms a page of 100.
- (B-head) **The row plus the node as the list shows it**, without its body, plus its newest snapshot's revision. It makes 37% fewer GETs than A, costs 1.2 to 1.6 ms a page of 100, and matches the links list's `{"type", "created", "node"}` items. The snapshot revision is needed: a current head without it would let the client skip a later body change.
- (C) **Coalesced.** Ruled out: it fails "covered" in 30% of runs at churn 3, and needs an index of 254 MB plus 6 s pages, or a `nodes` column that a link must write.

For links:

- (i) **Leave the rows as they are.** The client reads the source's out-links again.
- (ii) **A migration adding `target` and `type` to `changes`.** The two `ADD COLUMN`s took 0.49 s and 0.51 s on 6 M rows, and no page was rewritten. A link row becomes 79 bytes, other rows are unchanged. Old link rows keep NULL, since the history cannot be rebuilt: `links` holds only present links. No client can reach those old rows by the issue's protocol, since every start cursor is read after the migration. Answer them as "target unknown, read the source's links".

**Recommendation:** B-head, and (ii).

- A `purge` item means every link to and from the node is gone.
- The docs say never to deduplicate by (node, revision).
- A `move` item's parent is the node's current parent, which is enough to converge.
- No item promises a snapshot at its revision.

**D4. The page cap.**

- (a) ADR-0002's 50 by default, at most 100.
- (b) At most 500 for the feed, which amends ADR-0002.

Facts: 100 rows cost 0.3 to 1.6 ms by shape, and 500 rows 1.4 to 8.1 ms. The issue's protocol replays only the changes made during a scan. A rename of 185,000 nodes is 1,850 pages of 100.

**Recommendation:** (a).

**D5. Retention, and the expired-cursor error.**

- (a) **Keep everything in v1**, as ADR-0004 point 5 says. Expiry then happens only after a restore, or with a cursor ahead of `latest`.
- (b) **Trim by age or count**, keeping each owner's newest row or a high-water mark.
- (c) **Compact old rows.**

Facts are in §5. In every case, define the error now: one code such as `cursor_expired` (410), meaning "scan again", used for below the floor, ahead of `latest`, and a check that does not match. `min` and `max` must be read in separate statements (the trap in §3).

**Recommendation:** (a), with the code defined now. Record the min/max trap in traps.md.

**D6. Whether the feed shows changes to archived and trashed nodes.**

- (a) **Every row**, whatever the node's state.
- (b) **Only rows of nodes that are active now**, plus purges (shape D).

Facts: D converged in 39 of 1,000 runs. With B or B-head, the client drops nodes that are not active without a GET.

**Recommendation:** (a).

**D7. A purged node in the item.** "No query that answers a client reads a purged row." A `LEFT JOIN nodes ... AND n.state <> 'purged'` gives `node: null` for such a node, which fits the `state <> 'purged'` filter other statements already use. The plan is the same on both versions.

**Recommendation:** use that join. The rule then needs no amendment, and the docs say that `null` means gone.

**Found beyond the issue:**

- **The scan needs links.** A client keeping a graph must list every node's out-links at scan time, one request each, since there is no account-wide links list. An option is `GET /v1/links`, paged in primary-key order (not measured).
- **Change rows cost the writer little.** They are 2% of a rename step and 18% of a bulk move's job, and 0.01 ms of a 0.28 ms replace. No work is needed.
- **A move to the same parent writes a row and bumps the revision**, as the docs say. It is noise in the feed.
- **A purged node keeps every row of its history in `changes`**, which reveals more about it than the docs say (§5).

## Files

Everything is under `research/2026-11-29-slice-8-change-feed/`, but for the database, which `build-feed.sps` makes again:

- **Item 1:** `inventory.sps` → `inventory.out`.
- **Item 2:** `order.sps` → `order.out`, `order-345.out`. The mutants are its 7th argument, `gap` or `stale`.
- **Item 3:**
  - `build-feed.sps` → `data/feed.db`;
  - `measure.sps` → `measure-353.out`, `measure-345.out`;
  - `head.sps`, `coalesce.sps`, `bytes.sps`, `addon.sps`, `minmax.sps`, `plans.sps`, each with its `.out`.
- **Item 4:** `model/feed-model.sps` → `model/feed-model.out`.
- **Items 5 and 6:** `retention.sps`, `alter.sps`.
- **Helpers:** `lib/s8.sls`.

`coalesce.sps`, `retention.sps` and `alter.sps` write to the file they are given. They ran on copies of `data/feed.db`, which have been deleted; to run one again, copy `feed.db` first. Run each with:

```
scripts/guix-env sh -c 'scheme --libdirs ".plans/research/2026-11-29-slice-8-change-feed/lib:$(make -s libdirs)" --program .plans/research/2026-11-29-slice-8-change-feed/<probe>.sps ...'
```

For 3.45.1, add `CHEZ_SQLITE3_LIBRARY=$PWD/build/ci-sqlite/libsqlite3.so` inside the `sh -c`.
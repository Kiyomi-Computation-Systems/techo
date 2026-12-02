# Slice 10: a request ID on writes, replayed not repeated

Date: 2026-11-30
Status: planned 2026-11-30, and reviewed by the client session (techo.el)
the same day (the last section: its findings are folded into the text
above). The owner decided J1 to J7 on 2026-11-30, each as the plan's
default. Reviewed from the server's side on 2026-11-30 ("The server's
review", at the end: where it and the text above disagree, the review
wins). The owner decided K1 to K6 on 2026-11-30, each as the default
shown, and K7 (the echo, in the client's second look). The last section,
"The protocol, modelled and verified", is the owner's ask of 2026-11-30
and adds tasks. Layer 1 is built and green (the last section), and found
two flaws in the rules, L1 and L2, since ruled. The server and layers 2
to 4 are built and reviewed (the last sections), uncommitted. It follows
[9b](2026-11-30-slice-9b-image.md), merged as #28, and is the first slice
past the outline.
Records it would make or amend: a new ADR-0014; ADR-0002 (a header, an
answer, an error code); ADR-0004 (the change row, the feed's item and
digest).
Asked for by the client: `techo.el/.plans/server-ask-request-id.md`.

## What this slice does

A client sends a write and the answer never arrives. Today it cannot learn
whether the write landed: it guesses from content, and the guess loses data
(the client's write-up lists five ways).

After this slice a write may carry an ID the client chose. The server keeps
the ID with the change it made. **The same ID sent again changes nothing:
the server answers with the change the first one made.** So the client's
recovery is one rule: send it again, with the same ID.

## Why it is cheap here

- **One writer.** Every write is one job, one transaction, on one write
  thread (ADR-0008, ADR-0013). "Is this ID used? Else apply and keep it" is
  one job, so two copies in flight cannot both apply: the second is the
  replay.
- **Each write that takes the ID makes at most one change row,** in its
  own transaction (`insert-change!`, `src/techo/node-store.sls`), on the
  node its path names. The ID lives there.
- **No change row is ever deleted** (ADR-0004), a purge's included. So the
  ID is kept for ever, and outlives its node, with nothing new to design.

## The contract

### The header

`Techo-Request-Id: <UUID>`: 36 characters, `8-4-4-4-12`, lower-case hex,
any version. Optional. A write without one behaves exactly as today.

- A bad shape, or the header twice, is a `400` before any job.
- **These writes take it:** `PUT /v1/nodes/{id}` (create and replace),
  `DELETE /v1/nodes/{id}`, `archive`, `unarchive`, `trash`, `untrash`,
  `done`, `wontdo`, `reopen`, `move`, `revisions/{n}/restore`, and a link's
  `PUT` and `DELETE`.
- **These refuse it, `400`:** `move-children`, `tags/rename`,
  `tags/remove`. One call changes many nodes, so it makes many change
  rows; and each is already built to be called again until nothing is left.
  A header silently ignored there would look like a promise.
- Every other route ignores it (reads, keys, login).

### What the server does with it

In the write's own job, after the key is checked and **before the node is
read** (so before the `412`, the `404` and every `409`):

| The account's change rows hold this ID | The server |
|---|---|
| no | Does the write as today. If it made a change row, the ID is put on that row, in the same transaction. |
| yes, on a change this request would have made | **Replays:** changes nothing, answers as below. |
| yes, on another change | Refuses: `409`, code `request_id_reused`. |

"A change this request would have made" is judged on what the row holds:

- the same node;
- the route's operation (`create` for a `PUT` with `If-None-Match: *`,
  `update` for one with `If-Match`, `archive`, `move`, `link`, and so on);
- the same `If-Match`: the row's revision is the request's plus one (a
  create's is 1);
- for a link, the same type and target, **and no revision compared:** a
  link has no precondition.

**Not judged: the body,** nor a move's new parent, nor the revision a
restore copies. The same ID on the same node, operation and `If-Match`
with another of those is replayed silently. Catching it needs a hash
of each request kept for ever; a client that makes a new ID for each new
intent never meets it.

### A replay's answer

`200`, the header `Techo-Replayed: true`, no `ETag`, and **the feed's item
for that change**, exactly as `GET /v1/changes` shows it:

```json
{"seq":412,"op":"update","id":"0193…","revision":8,"created":1764547200000,
 "request":"5f0c…","node":{"id":"0193…","revision":9,"snapshot":8,"…":"…"}}
```

- `revision` is the revision **that request produced**: the merge base.
- `node` is the node **as it is now**, without its body, or `null` once it
  is purged. When `node.revision` equals `revision`, the node shown is what
  the request produced, and its body is the one sent. When it is above,
  someone wrote after you: read the head.
- A link's replay carries `link`, as the feed's item does.
- A write that applies now answers as today (`201`, `200`, `204`), with no
  `Techo-Replayed`.

One shape for every route, true for a purged node, and never a second
`201`.

### The feed

Each item gains `request`: the ID that made the change, or `null`, on every
item whose write carried one, a create's too. A client can know its own
writes on the feed without comparing content.

### Asking without writing (the review's F1; J7)

`GET /v1/requests/{id}` answers the feed's item for the change that ID
made, `200`, or `404` when the account has none. It is the wrapper's lookup
as a read. It writes nothing, so it is the safe question about an ID the
client has given up on, where sending the write again might apply it.

**A `404` is "not so far".** A copy still in flight can land later.

### What a client may rely on

1. **Send it again with the same ID, same route, same `If-Match`.** It
   applies now, or it is replayed. Never both, however many copies are in
   flight, and after a `500`, a `504` or no answer alike.
2. **A refusal is not remembered.** A request refused (`404`, `409`, `412`,
   `400`…) made no change, so its ID is free: sent again later, it is
   judged again and may apply.
   - **So most refusals are not final.** Final for an ID: an answer that
     applied, a replay, a `412`, and on a node's own routes a `404` for a
     node the client has seen. Never a link's `404`: it also means "no
     such link", and one can be made later.
     Any other refusal says "not at that moment": a copy still in flight
     can land later, when a parent is back from the trash, say.
   - **An applied answer or a replay is the truth whenever it arrives,**
     before or after a refusal for the same ID.
   - To learn what became of an ID given up after such a refusal, ask
     `GET /v1/requests/{id}` or watch the feed's `request`. Do not send the
     write again: it may apply.
3. **An ID is remembered only on a change.** A link's `PUT` that found the
   link already there (`200`), a link's `DELETE` that found none (`404`)
   and a write that was refused leave no trace.
   - **So links are not fenced.** A late copy of such a `PUT` can make the
     link again after it was removed, and a late copy of such a `DELETE`
     can remove one made since. That is so today, without IDs. A client
     that sees a link item on the feed carrying one of its old IDs should
     compare the node's links with what it expects.
   - **A replay needs a request that passes the checks made before the
     job:** a valid body, under its caps. The checks inside the job (the
     props against the stored kind, a Task's status) come after the lookup
     and are not made on a replay.
4. **A `412` on a request with an ID is a real conflict:** that request did
   not land, and no copy of it ever can (a revision only grows; an ID is
   never used again). The merge base is the revision the request expected.
   This holds when the `If-Match` is a revision this server has answered:
   a node below the revision named is a `412` too, and such a request can
   apply once the node gets there. A restore from a backup is the way a
   client meets that: rule 7.
5. **IDs are per account.** Two accounts may use the same one.
6. **For ever.** No window; days offline are fine.
7. **After a restore from a backup** the IDs are the backup's. A write made
   after the backup is gone, and its ID with it: sent again, it applies.
   So a "final" answer is final only on one lineage. The feed's cursor
   already tells a client the server was restored (`410`).
8. **A new intent wants a new ID.**

## The design

### The schema: migration 11, "a change's request"

```sql
ALTER TABLE changes ADD COLUMN request BLOB
  CHECK (request IS NULL OR length(request) = 16);
CREATE UNIQUE INDEX changes_request ON changes(owner, request)
  WHERE request IS NOT NULL;
```

Old rows hold `NULL`. A row without an ID costs the index nothing; one with
an ID costs about 60 bytes, as much again as the change row, and a third
of a millisecond (measured, in the review).

### The pure part

In `(techo nodes)`, or a small library of its own:

- `parse-request-id : String -> (U Bytevector 'invalid)`.
- `request-command`, a table: what the lookup found (`none`, `same`,
  `other`) to `apply`, `replay`, `refuse-reused`; and, after `apply`, how
  many change rows the job made (0, 1, more) to `nothing`, `stamp`, and an
  assertion violation.
- `same-request?`: a change row and a request's node, operation, expected
  revision and link, as "judged" above.
- `(techo feed)`: `change-item` gains `request`; `row-digest` takes the ID
  as one more field **only when the row has one**, so an old row's digest
  is what it was and no cursor expires on the upgrade.

### The shell

- **One wrapper around a write's work,** in `(techo node-routes)`: look
  the ID up; replay or refuse; else read the owner's newest seq, run the
  work, read it again, and stamp the one new row. The node's, the Task's
  and the link's tables are not touched, and no store procedure gains an
  argument.
- **The store** gains three statements, in `node-store-statements`, each
  naming the owner: the lookup (the feed's page statement, by
  `owner` and `request`), the stamp (`UPDATE … WHERE owner = ? AND seq = ?
  AND request IS NULL`, exactly one row), and the page and digest reads
  select `request`. A test holds the lookup's plan on `changes_request`.
- **Before the job,** on the loop's thread: the header's shape, and the
  `400` on the three bulk commands.
- A refused work raises, the job rolls back, nothing is stamped.

The other way to store it, an argument down through `insert-node!`,
`write-node!` and five more to `insert-change!`, was weighed: it writes the
row once, not twice, but changes seven signatures and every test that calls
them. The plan's review should say which.

### Not done here

- A replay still reads the request's body before its job: the `PUT` reads
  the body between the key's job and the write's. Looking the ID up in the
  key's job would skip it, for a second lookup in the write's.
- A link write that changed nothing keeps no ID (rule 3): it has no change
  row to put it on.
- A late copy of a tag's rename or removal can act on tags added since.
  That is today's behaviour; the bulk commands take no ID.

## Tests

- **The table,** exhaustively, and `same-request?` over every route's
  operation.
- **The store:** the migration on a file with rows; the unique index
  refuses a second row with one ID in one account and takes it in another;
  the lookup's plan.
- **The routes, against real SQLite,** each watched failing first:
  - a `PUT` that landed, sent again with its stale `If-Match`: `200`
    replay, not `412`; the node's revision and the account's newest seq
    unchanged;
  - a create sent again: replay, not `412`;
  - every one of the thirteen routes replays;
  - a refusal is not remembered: `invalid_parent`, then the parent made,
    then the same request applies;
  - a purge's replay has `node: null`; a replay after a later write shows
    the later head;
  - the same ID on another node, another operation, another `If-Match`,
    another link: `409`;
  - another account's same ID applies;
  - the three bulk commands with the header: `400`; a bad header: `400`;
  - the review's F1, as a test: a create refused `invalid_parent`, the
    parent untrashed, the same request applies; a second create of that
    node under a new ID is a `412`; `GET /v1/requests/{id}` shows the first
    ID's item and a `404` for the second;
  - a replay of a `PUT` whose props would now be refused in the job (the
    stored kind's, a Task's status): replay, not the refusal;
  - `GET /v1/requests/{id}`: another account's ID is a `404`; a bad id a
    `400`;
  - a job that raises after its change row is written keeps no ID.
- **The model** (`tests/nodes-model.sls`): its random walks reuse IDs, and
  hold that a replay changes no row and answers the first change.
- **The feed:** `request` on items; a cursor made before the migration
  still pages after it.
- **Integration, by chez-curl:** two copies of one write, one after the
  other; the second is the replay.

## Tasks

| | Task | Files |
|---|---|---|
| 0 | Records: ADR-0014; ADR-0002, ADR-0004, ADR-0007 and ADR-0008 amended; the constraints. | `.plans/` |
| 1 | Done by the review: its measurements stand in for the probe. | none |
| 2 | The pure part and its tests. | `nodes.sls` or new, `feed.sls`, `errors.sls` |
| 3 | The migration, the statements, the store's tests, and every fixture the review's P2 lists. | `migrations.sls`, `node-store.sls`, `tests/` |
| 4 | The wrapper, the header, the replay answer, `GET /v1/requests/{id}`; the routes', model's and integration tests. | `node-routes.sls`, `tests/` |
| 5 | The guide: a "Request IDs" section; the three "if the answer never arrives" passages; the feed's item; the error table. `CHANGELOG.md`, `schema.md`, the machines. | `docs/api.md` and others |
| 6 | A read-only adversarial review. | none |

## Decided (the owner, 2026-11-30)

| | Question | Ruling |
|---|---|---|
| J1 | What a replay answers. | The feed's item for the change, `200`, `Techo-Replayed: true`. |
| J2 | The bulk commands (`move-children`, tag rename and removal). | They refuse the header. |
| J3 | The same ID with another body. | Replayed silently; no hash kept. |
| J4 | The other writes: a key's regenerate and revoke, login. | Not in this slice: they make no change row. |
| J5 | The feed's digest. | Covers the ID where there is one; no cursor expires. |
| J6 | A release. | None by this slice; the changelog's next entry. |
| J7 | `GET /v1/requests/{id}`, the lookup as a read (the review's F1). | Add it: one route, one read job, the statement the wrapper already has. |

## Not checked by anyone

By the plan's author, nothing was run; the review ran the migration and
the statements (below), and lists what it left.

## The client's review (2026-11-30)

By the techo.el session, as the party that lives with the contract; by
reasoning, nothing run. It did not look at the server's internals.

**Rule 4 held.** A `412` is answered only after the lookup found no row, in
the same job, and nothing can make that request apply later. With rule 1
the client drops its unresolved-send flag, the probe of revision e+1, the
second head read and the two candidate bases.

| | Finding | In the plan now |
|---|---|---|
| F1, medium | A refusal other than a `412` is not final while a copy is in flight, and "send it again" is not a safe way to ask: it may apply a write the user gave up. Sequence: a create with ID x refused `invalid_parent`; the user edits, a new create of the node with ID y; the parent is untrashed; x's late copy lands; y gets a `412` for the client's own node. | Rule 2 says which answers are final. `GET /v1/requests/{id}` is added (J7). A test. |
| F2, low to medium | A link write that changed nothing keeps no ID, so a late copy can undo a later unlink, or a later link. True today; the header could seem to close it. | Stated under rule 3, with what the client does. Not closed. |
| F3, low | Two answers for one ID can come in either order. | Rule 2: an applied answer or a replay is the truth whenever it arrives. |
| F4, low | A replay still needs a body that passes the checks before the job. | Stated under rule 3. The checks inside the job come after the lookup (checked in `put-work`: `props-command` runs only once the node's table has named a write). |

Its answers to the plan's questions:

1. The feed's item is enough as a replay's answer. No body wanted.
2. Links: F2.
3. Rule 4 is enough to drop the flag, with F1's caveat.
4. It withdraws its ask for the ID on the tag commands and `move-children`.
   A `400` is right.
5. Lower-case UUIDs, version 4 or 7, one a request, written to disk before
   the first send.
6. A move's parent and a restore's source revision are not judged either
   (now said). A restore from a backup undoes a "final" answer (rule 7; the
   client's lineage ask, not this slice).

The client's pin is `eec26de`; it moves when this slice lands.

## The server's review (2026-11-30)

One Opus agent, read-only, with probes under `build/plan-review-10/`.
Verdict: **build with changes; no blocker.** The foreman checked its cited
lines for P2, P4 and P5, and its bytes against the probe's two files.

### What it confirmed

- Each of the thirteen routes writes 0 or 1 change row, on the node its
  path names (a link's: the source). "The same request" never misfires,
  with a link's revision left uncompared.
- Migration 11 runs on the real table with 51,500 rows in 11 ms. The CHECK,
  STRICT and the unique index refuse what they should; another account's
  same ID is taken.
- The lookup searches `changes_request (owner=? AND request=?)`; the stamp
  the primary key. No existing statement's plan changes.
- The digest's encoding is unambiguous and old cursors stay valid. Backup
  and restore do not touch it.
- The wrapper's place is right: inside the work, after the version check
  and the key.

### Measured

| | |
|---|---|
| A write's change-row part, no ID | 1.08 ms (median of 500 commits) |
| With an ID, by stamp | 1.43 ms |
| With an ID, written by the insert | 1.41 ms |
| A replay's lookup | 0.02 ms |
| Bytes for an ID | 58 a row packed, 65 live: `changes` doubles for writes that carry one |
| Schema objects | 27, from 26 |

The cost is one more page at the commit, the same either way. SQLite
3.53.1; CI's 3.45.1 not tried.

### What changes in the plan

| | Finding | Change |
|---|---|---|
| P1 | Records not named. | ADR-0007 is amended: `request-command` answers before stale, and the constraints' order rule says so. ADR-0008's "a maybe is retried safely" points to ADR-0014. traps.md's rule binds `changes`, now of two indexes: tests hold the plans of the lookup, the stamp and `insert-change`. |
| P2 | Fixtures the migration changes. | Task 3 takes them: `tests/shipped-migrations.scm`; `test-migrations.sps` (ten migrations; a frozen text for 11); `test-db.sps` and `test-integration.sps` (`shipped-objects` 27; a file at 10 with change rows migrates); `test-node-store.sps` (the statements' texts, "those on changes are these seven", the row records); `test-feed.sps` (the items' alists). |
| P3 | Tests that pass with the feature broken. | See "Tests, corrected". |
| P4 | A link's `404` is not final. | Rule 2, above. |
| P5 | A `412` is final only for a revision the server has answered. | Rule 4, above. |
| P6 | About 60 bytes an ID, not 40. | Above; recorded in ADR-0014's consequences. |
| P7 | The wrapper's invariant. | A constraint: a route that takes the header writes at most one change row, on the node its path names. The model holds it. |
| P8 | The order of checks. | The header is judged in the route's prepare: after the path and the preconditions, before the key's read job and any body. Its 16 bytes reach the job as plain data, in the Reader's data for a write with a body. The parser trims spaces as `precondition` does. The pure part is not named `(techo requests)`: taken. |
| P9 | The wrapper. | Built as planned, wrapping the whole Plan, work and answer, since `written` and `linked` refuse a command they do not know. It catches nothing around the work (traps.md). The stamp is the only `UPDATE` on `changes`, held by a test. |
| P10 | The lookup's `404` is an unknown path's too. | K3. `Techo-Replayed` is absent on the lookup. |
| P12 | "Every write makes one change row" was false. | Reworded, above. |
| P13 | The feed. | The guide says an item may gain members. |

### Tests, corrected

- "Each route replays" asserts `Techo-Replayed: true`, the item's `seq`, no
  `ETag`, and the newest seq unchanged: a link's second `PUT` is a `200`
  without the feature too.
- "A refusal is not remembered", "another account's same ID applies" and
  "a job that raises keeps no ID" each carry a positive control: the same
  flow, applied, sent again, replays.
- Each `409` test sends a second request that would apply without the ID,
  or a `412` hides the `409`.
- The digest: a row with an ID differs from the same row without, and from
  one with another ID; the old form keeps its recorded constants; a row's
  `request` changed behind the server expires its cursor.
- Added: two copies truly at once, one applies and one replays; two IDs on
  two rows of one account; the header on a read; the header twice, in two
  cases; upper-case hex; a node id's text as an ID; a bad key with a bad
  header is the `401`; a bad header is the `400` before the key's job and
  the body; a `409` then the lookup.

### Decided (the owner, 2026-11-30)

| | Question | Ruling |
|---|---|---|
| K1 | The ID by a stamp (an `UPDATE` of the new row), or an argument to `insert-change!`, so a change row is never updated? The cost is equal. | The stamp: one place, no store procedure changed. |
| K2 | Key regenerate and revoke, and login: ignore the header (J4), or refuse it as the bulk commands do? | Ignore, and say so in the guide. |
| K3 | A client ahead of its server: the lookup's `404` is "no such path" too, and an older server applies a resent write twice. | The lookup's `404` gets its own code, and every answer to a write that kept or replayed an ID echoes `Techo-Request-Id`: no echo, no promise. |
| K4 | The header's text. | Lower-case only, the shape only: any version, any variant. |
| K5 | `changes` doubles for writes that carry an ID, for ever. | Accept: 60 bytes beside a snapshot. |
| K6 | A replay in the request log. | No: a plain `200`. |

### The machines (the owner's question, 2026-11-30)

**One new machine, the request's; none of the nine others changes.** The
wrapper answers before the write's, the lifecycle's, the Task's and the
link's tables are asked, and a replay asks none of them.

An ID's life has two states, `unused` and `used`, and no end:

| State | Event | Next | Command |
|---|---|---|---|
| unused | a request that changes something | used | apply, stamp |
| unused | a request that changes nothing, or is refused | unused | apply |
| used | the same request | used | replay |
| used | another request | used | refuse-reused |

ADR-0007's three layers, each a task of this slice:

1. **The table, exhaustively:** every state reached, one row a state and
   event, `used` never left.
2. **The diagram:** `.plans/machines/request.md`, by `make machines`
   (`scripts/render-machines.sps`, the Makefile's list, the test that the
   file is the table's).
3. **The model:** `tests/nodes-model.sls` keeps each ID's state beside the
   node's. Its walks send IDs new, used by the same request and used by
   another, and compare the handlers and SQLite with the step. On a replay
   and on a `409` the other machines' states must not move: the node's
   revision, state and Task status, its links, the account's newest seq.
   It also holds P7: a stamped row is on the node the path names.

ADR-0007 is amended (P1): a fourth pure function, asked before the others.
`write.md`'s line "the next state is what the same request would find if
sent again" is for a request with no ID, and says so.

Not touched: the key's, login's, the doorway's, the transaction's,
migrate's, restore's, the read cell's and health's.

### Not checked by anyone

SQLite 3.45.1's plans. A whole route's time with an ID. No suite was run.
`test-node-routes.sps`, `test-feed-sync.sps` and the router's internals
were not read. Timing across accounts on the lookup is reasoned.

## The client's second look (2026-11-30)

By the techo.el session, on what changed for it; by reasoning. The lookup's
own `404` code, rule 2's `404` and rule 4's correction are fine: its queue
never names a revision the server has not answered.

**One finding, low to medium, on K3's echo. The owner ruled K7 on
2026-11-30, as the default below: K3's echo is replaced.** With
the echo only where an ID was kept or replayed, a `412` carries none, so a
client ahead of its server cannot trust the first `412` it sees:

1. `PUT` with ID x, `If-Match` 7, to a server older than this slice. It
   lands as 8; the answer is lost.
2. A peer writes 9. The client sends x again: `412`.
3. By rule 4 that is "x did not land, the base is 7". It did land. The
   client merges over the peer's write from a stale base.

| | Question | Ruling |
|---|---|---|
| K7 | When is `Techo-Request-Id` echoed? | **On every answer of a route that takes the header, when the request carried a good one:** a refusal and a `412` too. The echo then means "this server keeps the contract", and the rest of the answer says what became of the ID. Simpler to build than K3's: one wrapper over the thirteen routes. |

If K3 stays as ruled, the guide must say: do not apply rule 4 until this
server has shown an echo, or the lookup's own `404`.

Left out, the client's suggestion: a `412` that says whether the node is
above or below the revision named (a restore from a backup). It belongs to
the client's lineage ask, not this slice.

## The protocol, modelled and verified (the owner's ask, 2026-11-30)

The request machine's table says what the server does with one request.
The promise is about more: a client, a peer, copies in flight, answers
lost. That is checked on its own, in four layers, by the project's own
means: `tests/explore.sls`, a replay on the real server as the migration's
and the transaction's models have, and a simulated client as the feed's
sync suite has.

### Layer 1: the model, explored exhaustively

`tests/request-model.sls` and `tests/test-request-model.sps`. A world is:

- **the server:** each node's revision, state and a mark for its content;
  whether its parent can hold it; which ID is on which change;
- **the wire:** the copies of requests in flight, and the answers in
  flight;
- **the client:** its frozen requests, each with its ID, what it has been
  answered, and what it believes (landed at revision r; did not land and
  never will; not known); the IDs it gave up;
- **a peer,** with a budget of writes.

The steps: the client sends a request, or sends it again; a copy arrives,
now or after any other step; an answer arrives or is lost; the client
restarts, keeping what it wrote to disk; the client gives a request up and
freezes a new one (rule 8); the client asks `GET /v1/requests/{id}`; the
peer writes, trashes or untrashes a parent, purges, makes or removes a
link.

**The server's step is the real one:** `request-command`,
`same-request?`, `found` and `node-command` from `src/`, not a copy. **The
client's step is the contract's:** `tests/request-client.sls`, a pure step
function that follows rules 1 to 8 to the letter and nothing else. The
guide's rules are written from it.

Bounds, small enough to explore whole: two nodes, three IDs, two copies a
request, two peer writes, one restart. The suite prints the number of
worlds.

What must hold in every world:

| | Property |
|---|---|
| S1 | **At most once.** No ID is on two changes, and no request changes the server twice. |
| S2 | **A final belief is true.** "Landed at r": the ID's change is at r. "Never will": no change holds the ID, in this world or any later one. |
| S3 | **No blind write.** Every write of the client's that applies names as its base a revision whose content the client has seen. |
| S4 | **Mine is mine.** After a create's final answer, the client takes the node for its own exactly when one of its IDs made it. |
| S5 | **The echo is the promise.** The client holds a final belief only from an answer that carried the echo. |

And at every world with no step left: **every request is resolved** (the
explorer's final check), and no cycle but the ones named.

### The model's own mutants

A model that finds nothing proves nothing. Each of these is a variant of
the server or the client, and the explorer must answer `violated`, with
the shortest trace held by the test:

| | Variant | Breaks |
|---|---|---|
| V1 | The lookup after the precondition. | S2: a write that landed reads as a `412`. |
| V2 | No lookup: the ID ignored (a server before this slice), the client trusting a `412` without the echo. | S2, S3: K7's sequence. With the client's echo rule in, no violation. |
| V3 | The echo only where an ID was kept (K3 as first ruled). | S5, by the same trace. |
| V4 | A refusal remembered. | The final check: a request refused once never applies. |
| V5 | The client sends a given-up ID again, where the rules say ask. | S3: the review's F1. |
| V6 | The stamp on the wrong row, or none. | S1, S2. |
| V7 | A link's revision compared in `same-request?`. | A false `409` on a true replay. |

Two limits are held as tests too, so they are known and not forgotten: a
late copy of a link write that changed nothing undoes a later one (rule
3), and a restore from a backup undoes a final belief (rule 7). Each is a
property the explorer is expected to break, with its trace in the guide.

### Layer 2: the model's traces, replayed on the real server

`tests/test-request-replay.sps`: the real routes (`make-app`, circuit's
test host) on a real file behind the test doorway. Every trace of the
model to a fixed depth, and each variant's shortest trace against the
right server, is made real: a copy in flight is a request the harness
holds and sends later; a lost answer is one it throws away. At each step
the real answer is compared with the model's: the status, the code,
`Techo-Replayed`, the echo, the item's `seq` and `revision`; and after
each, the node's row and the account's newest seq.

### Layer 3: a simulated client, at random

`tests/test-request-sync.sps`, seeded, as `test-feed-sync.sps`: the
reference client of layer 1 against the real routes, with a second device
writing between its requests, answers dropped, copies sent twice and out
of order, restarts. It ends when the wire is empty, and holds: the
client's view of each node is the server's; no peer's write was written
over unseen; every ID is on at most one change.

### Layer 4: two copies truly at once

Already in "Tests, corrected": two connections, one write job each, one
applies and one replays.

### Not TLA+

ADR-0007 allows TLA+ for the multi-client protocol. It is not proposed:
the explorer does the same search over the real step functions, where a
specification would be a second copy to keep true, and TLC is a new
dependency. ADR-0014 records it. **K8, the owner, 2026-11-30: the
project's explorer for now, expanded as the model needs; critical and
rigorous. Layer 1, once green, is checked with the techo.el session.**

### For the client

The reference client and the model's traces are the contract in a form
that runs. The techo.el session should check that `request-client`'s
rules are its queue's, and may take the traces as its own cases. A brief
goes to it once layer 1 is green.

### Tasks, again

| | Task | Files |
|---|---|---|
| 0 | Records, as above; ADR-0014 names the four layers. | `.plans/` |
| 2 | The pure part and its tests, the request machine and its diagram. | `src/`, `tests/`, `.plans/machines/` |
| 2b | **Layer 1,** before any shell: the model, the reference client, the properties, the seven variants. A flaw in the contract shows here, with nothing built. | `tests/request-model.sls`, `tests/request-client.sls`, `tests/test-request-model.sps` |
| 3 | The migration, the statements, the fixtures. | as above |
| 4 | The wrapper, the header, the echo on the thirteen routes, the replay answer, the lookup; the routes' tests and the nodes model. | as above |
| 4b | **Layers 2 and 3.** | `tests/test-request-replay.sps`, `tests/test-request-sync.sps` |
| 5 | The guide, written from the reference client; the changelog; the machines. | as above |
| 6 | A read-only adversarial review, which plants its own variants in the model and its own mutants in the server. | none |

### Not checked by the model

More than one client device of the plan's kind at once (the peer writes
blind). A server that changes build between two copies, but for V2. Time:
the model has orders, not clocks.

## Layer 1, built (2026-11-30)

One Opus agent built the pure library `(techo request-id)`, the request
machine and its diagram, the two error codes, the reference client
(`tests/request-client.sls`), the model (`tests/request-model.sls`) and
`explore-find` in the explorer. The foreman ran its suites again (green,
47 s for four) and planted three faults of his own: a purge that forgets
the node's IDs, a create's row never stamped (both broken by the model),
and a used ID on another request applied again (broken by the library's
suite; the model's client never reuses an ID).

The model explores 1,346,167 worlds in 35 s, over four scenarios (replace,
replace twice, create, link), with and without the user giving a request
up, on this slice's server and on one before it. Every server decision is
`request-command`, `request-step`, `found`, `node-command` or
`link-command` from `src/`.

### Two flaws in the rules, found by the explorer

**L1. The review's F1 was not closed: rule 2 says "ask the lookup", and
no rule says when.** 14 steps, on the right server:

1. The peer trashes P. x1, a create of A under P, is refused
   `invalid_parent`: not final.
2. P is untrashed. The client sends x1 again, as rule 2 allows. It
   applies; its `201` is in flight.
3. The user, who saw the `409`, gives x1 up and freezes x2: a create of A
   with x1's text, edited.
4. x2 gets a `412`, echoed. Rule 4: the client reads the head, takes A for
   someone else's, and merges from "no node" as x3.
5. x3 applies. x1's text is in A twice: a merge from the wrong base (S3).

Proposed, as rule 9 (a client's rule; nothing changes in the server):
**before a merge on a node, settle every ID given up on that node. Read
the head first, then ask `GET /v1/requests/{id}` for each.** Found: it
landed, and its revision is the base. `unknown_request` is final once the
head just read is past that request's precondition: a create's node
exists, or the head is above its `If-Match`. The order matters: the lookup
first and the head after is unsound. With it, every scenario holds. It
also lets a client close a given-up ID, which otherwise it keeps for ever.

**L2. A node's `404` is final only with the echo, as a `412` is.** 7
steps, on a server before this slice: x1 lands at revision 2, its answer
lost; the peer trashes and purges A; x1 sent again gets a `404`, no echo;
rule 2 took it as final, and x1 had landed. This is K7's own principle
(S5), which rule 2's text did not carry. Taken as ruled: rules 2 and 4
both say "with the echo".

### The plan's variants, as the explorer found them

- **V3** (the echo only where an ID was kept) breaks the final check, not
  S5: a `412` is never echoed, so the request is never resolved.
- **V5** (send a given-up ID again) cannot be told from the right design
  without rule 9: a copy already in flight does what a resend does. Its
  trace is L1's. With rule 9 it holds.
- Added: a `409` taken as final, and a link's `404` taken as final, each
  broken (S2). R1, a new property: a true copy is never answered
  `request_id_reused` (V7 breaks it).
- The two limits break as expected: rule 3's link (7 steps), rule 7's
  restore (4 steps).

### Where the rules were silent

The reference client does nothing where no rule speaks. The foreman's
proposals, for the client's session to check:

| | Gap | Proposed |
|---|---|---|
| G1 | `request_id_reused`. | Final for that ID: it is spent, and the client has a fault. |
| G2 | A link's `PUT` that found the link (`200`). | Resolved as "kept": nothing changed, no ID kept, rule 3's limit applies. |
| G3 | An unlink's `404`. | The same: the link is not there now. Resolved as "kept". |
| G4 | A create's `412`: the merge base. | None, once rule 9 has settled the given-up IDs. |
| G5 | May a request with no answer be given up? | Yes; its ID is then one to settle by rule 9. |
| G6 | "A node the client has seen". | One it holds a revision of, from a read or an echoed answer. |

### What the model's bounds leave out

Two nodes, one account, three IDs, two copies or answers of a request in
flight, one loss, one restart, two peer steps. The client sends only
creates, replaces, links and unlinks; the other routes are held by
`same-request?`'s tests. No move, no Task, no feed, no body, no client
that reuses an ID. A read is one step. The client sends again only once
the server has changed since an answer it holds.

Two traps, both reproduced by the builder, to record: `machine-problems`
does not see a dropped row when it is its event's only one; and a model
in which giving up is always a step makes the final check vacuous.

## The client's check of layer 1 (2026-11-30)

By the techo.el session, which read `tests/request-client.sls` whole; by
reasoning. **Rule 9 is right, natural for its queue and implementable;**
its reads need not be atomic together, since a head only grows and a
change row is never removed. L2 agreed. It found no sequence that breaks
rule 9, and three things to change:

| | Finding | Taken |
|---|---|---|
| C1 | **Rule 9's wording never closes a given-up create of a purged node:** the head read is a `404`, so "the node exists" is never shown. Sequence: a peer creates A and purges it; x1 (create A), refused earlier, was given up; x2 (create A) gets an echoed `412`; the head is a `404`; the lookup says `unknown_request`. | For a create, the precondition is passed by **an echoed `412` to any create of that node**, as well as by a head that shows it: the id is taken or purged, for ever. |
| C2 | **A move as a client's request is L1's shape and is not modelled:** refused for another node's sake (`invalid_parent`, `would_loop`) while its own `If-Match` holds; given up; a second move with the same `If-Match`; the first copy lands. A move keeps no copy to compare. | The model grows a move scenario before the server is built. |
| C3 | **Two unresolved requests on two nodes at once** are never explored: its queue runs nodes side by side, a parent's create before its child's. | A parent-then-child scenario. |
| C4 | A given-up ID with no successor is never settled by rule 9: no merge follows. Not a hole: the feed or a lookup closes it. | One sentence in the guide: expect its node to appear. |

On G1 to G6: agreed, with G6 widened (a revision from a feed's item too),
and G4 as a statement of the contract only: its own queue never merges
into a node none of its IDs made; it stops for a review.

Where its queue differs from the reference client, and the model
therefore says nothing: one frozen request a node, not one in all (C3);
it reads the head at once on a replay that shows a later head; it gives up
only after a refusal or a cancel, never for want of an answer; it sends
again on a timeout whether or not the server changed (safe by S1); with
no echo it leaves the contract for its old guessing.

Low value, it says, and not to hold the build for: lifecycle writes, Task
commands and a restore as the client's requests. Their refusals turn on
the node's own state, which cannot change without a revision.

**It will take the model's traces as data** (JSON, or one s-expression a
trace): the start world, each step, the server's answer at each arrival
(status, code, replayed, echo, the item's revision), the final beliefs.
Most wanted: each variant's shortest trace, L1, L2, the two limits, and a
few hundred traces to a fixed depth. It will check its own Python model of
the server against them.

## Layer 1, grown (2026-11-30)

The same agent, on the client's check. The foreman ran the suites again
(green; the model's 134 tests in 18 s), ran `make request-traces`, and
planted three more faults: a move's row never stamped, the lookup's `404`
final whatever the client knew, and a found ID not taken as landed. The
model broke all three.

**Now rules of the reference client, not switches:** rule 9 with C1, L2,
G1 to G6, and one frozen request a node (C3). Each old behaviour is a
variant the explorer must break.

**Seven scenarios,** 666,986 worlds in 13 s: replace, replace twice,
create, link, move, a create of a purged node, two nodes. Each is explored
keeping every request with two copies in flight, and free to give up once
with one copy.

| | What the grown model found | Taken |
|---|---|---|
| N1 | **C1's `412` has rule 9's order too.** x1 (create A) is given up for x2 before any answer; x1's lookup says `unknown_request` while x1 is in flight; x1 lands; x2 gets its `412`. Judged together, x1 is "never", and it made A. | Rule 9 says: the head, or the `412`, must be known **before** the lookup is asked. |
| N2 | **L1 is not only a create's.** Giving up a replace or a move whose answer is in flight breaks S3 without rule 9, in 9 steps. On a move the harm is a false conflict: the client takes its own move for a peer's. | Rule 9 holds in all seven scenarios. C2's `would_loop` sequence is held, 14 steps. |
| N3 | C1 closes an ID; it is not about safety. Without it x1 stays unknown for ever and nothing false is believed. | Held as a test both ways. |
| N4 | C3's rule, the parent final before the child is sent, is not needed for safety: the child is refused `invalid_parent`, not final, and lands later. | Said in the guide: it saves requests. |
| N5 | L2 read exactly: **a refusal, or a "kept" answer, is final only with the echo. An answer that applied, or a replay, is true on any server.** | So ruled into the rules' text. |
| N6 | A gap: a replace of a node a read showed gone. | The client freezes nothing: the node is gone and the intent with it (the techo.el queue's own rule). |

The traces are data now: `make request-traces` writes 17 JSON files into
`build/request-traces/` (format `techo-request-traces/1`, described in
`scripts/request-traces.sps`): every trace to depth 5 or 6 a scenario (319
to 502 each), and the named ones: L1, L2, C1, C2, each variant's shortest,
the two limits. A test reads each named trace back.

Still outside the bounds: two copies in flight together with giving up
(a create holds at 595,177 worlds; a replace is too large); more than one
give-up a run; Tasks, lifecycle writes and a restore as the client's own
requests; the feed; bodies; one account; a client that reuses an ID.

A trap for traps.md, once reproduced by the foreman: a model in which
giving up is always a step makes the final check vacuous; a budget of
give-ups mends it.

## The client's three questions (2026-11-30)

Asked after the client rebuilt its create and upload models on this
contract. It has no disagreement with N1 to N6.

| | Question | Answer |
|---|---|---|
| Q1 | Do `401`, `500`, `503` and `504` carry the echo? | **Open: K9, the owner's.** As the server is built, the `500`, `503` and `504` are made outside the router (`wrap-catch`, `wrap-busy`, `wrap-db`, `wrap-timeout`, from a raise or a timer), so the routes' wrapper never sees them. A `401` is the route's own answer. Proposed: the echo is **promised on no `401`, `500`, `503` or `504`**; none of them is final; the guide says not to expect it there. K7's words become "every answer but these four". |
| Q2 | Is the lookup's `404` always `unknown_request`? | Yes, on a server of this slice: an ID never used, or another account's. Its other answers: `400` (the ID's shape), `401`, `500`, `503`, `504`. A plain `not_found` there comes from something that is no server of this slice. Task 4 gets a test for each. |
| Q3 | Does a create's or a replace's revision always have a copy, with tags? | Yes: `create-node!` and `replace-node!` each insert the snapshot in the write's own transaction, and `docs/api.md` promises both the copy and its tags. The only delete of `revisions` is a purge's. So for a revision a replay named with op `create` or `update`, the read's `404` means purged (or a restore from a backup, which takes the ID back too). The tags are the node's **as stored**: folded and sorted, and the node's own when the replace sent none. Not so for the other ops: a state change, a move and a link keep no copy. |

## The client's replay of the traces (2026-11-30)

The client replayed 1461 traces of 14 files against its own Python model
of the server: 1314 arrivals, 336 lookups, 2216 end nodes, no
disagreement; v1, v3, v4 and v6-none each disagree where they should. Not
compared: link, move, v7 (its next slice), the replace side's lookups.

| | Raised | Outcome |
|---|---|---|
| T1 | Does a purge take a revision? The client's model did not give it one. | Yes: `purge-node!` sets revision + 1 and its change row carries it. The model is right. |
| T2 | `v6-wrong` cannot be seen: its only answer is the same on either server. | A trace's end now has `changes`: each change row's seq, node, op, revision and the ID on it. Two tests hold it (136 now). Still format `techo-request-traces/1`: a field added. |
| T3 | The reference client merges into a node none of its IDs made. | Its choice, not a rule. The guide (task 5) says a client may stop there instead; rule 9 comes first either way, as it is what tells whose node it is. |

## The client's adversarial review: an upgrade between copies (2026-12-01)

The plan listed "a server that changes build between two copies" as not
checked. The client's review found what it hides, and reproduced it in its
own models.

**U1, high.** A copy applied by a server before this slice stored no ID.
After the upgrade a resend gets a `412` **with** the echo, which rule 4
calls final, and the lookup says `unknown_request`, which rule 9 takes as
final. Both are false: the request landed. The echo proves the server
keeps the contract now, not when an earlier copy arrived.

- Replace: x1 lands on the old server, its answer lost; upgrade; resend:
  echoed `412`; the client merges on a wrong base.
- Create: the same, then the lookup's `unknown_request`: the client takes
  its own node for another's.

**The window is once per database** (checked in the code): an older build
refuses a database a newer `techo migrate` has touched ("this binary is
older than the database"; a running one answers 503), and the run lock
gives one server per database. So after migration 11 no copy lands
unstamped, but through a restore from a backup taken before it: rule 7's
case.

**The client's fix, to be checked in our model:** a durable flag "this
server keeps the contract", set by an echo or by the lookup's own answer.
A request is covered only if the flag was set before its first send and
stayed set. An uncovered request's applied and replay answers are true;
its `412`, `404` and `unknown_request` are never final. A lookup of a
fresh ID before the first write is the probe.

| | Open, the owner's | Proposed |
|---|---|---|
| K10 | State the limit in "What a client may rely on"? | Yes, beside rule 7: a final answer is final only for a request all of whose copies went to a server of this slice. And: the lookup of a fresh ID is the supported way to learn, before writing, that the server keeps the contract. No server change. |
| K11 | Promise a write's order of checks (404, then 412, then `wrong_state`, `kind_fixed`, the props' refusals)? | Yes, in the guide: it is built, the node machine's table holds it, and the client's "a refused replace cannot land" rests on it. Today the guide promises only "the 412 first" for state. Not promised: that a later build refuses what an earlier one refused. |

Also from the review:

- S5's words: a final belief needs the echo **or the lookup's own answer**
  (`unknown_request`, or a 200). The lookup takes no header and has no echo.
- The traces get `node_revision` on a replay's and a found lookup's answer,
  and given traces that reach `409 request_id_reused`.
- The client corrected "agrees with every answer": the item's node, a
  reused ID and the replace side's head reads were not compared.

Model work for U1 is with an Opus agent (the `upgrade` step, the covered
rule, its variants and mutants, the trace additions).

## The upgrade, modelled (2026-12-01)

Built by an Opus agent, verified by me: the suite rerun (210 passes, 2.4
million worlds, 59 s), 19 trace files, two faults of my own caught (a send
while the flag is clear never marks its request; an answer without the
echo never clears the flag).

**U1 is reproduced.** With the client as it was, an old start and one
upgrade, the shortest trace needs no lost answer:
`(send x1) (arrive x1) (upgrade) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t))`.
It breaks S2 for a replace and a move, S2 and S4 for a create; with a
merge after it, S3. Only a copy the old build applied breaks. A copy that
lands after the upgrade is stamped, so "a refusal without the echo, then
the copy lands" breaks nothing.

**The covered rule holds** in replace, create, create-purged, move and
link, each keeping every request and free to give one up: S1 to S5, R1,
the final check, no cycle. The rule as built: a request is uncovered for
life once a copy of it is sent while the flag is not set. Its echoed
`412`, its `404` and its `unknown_request` are then never final; the
client is in **review**.

| | Finding | Outcome |
|---|---|---|
| M1 | "Flag set at the first send" alone also holds here, as no build goes back. | Keep the stricter "every send": it costs only liveness, and holds where a server can go back. Not explored: a downgrade. |
| M2 | S1 cannot hold across an old build: it applies a link twice by itself. And a link the old build made is made again by the new one if it was removed between (links have no precondition). | S1 counts only changes made under the contract. The whole count is S1o, a limit, with its trace. Goes in the guide beside rule 3. |
| M3 | The send bound counted change rows, so a request the old build answered was never sent again. | The clock counts the upgrade. A trap for traps.md. |
| M4 | A request given up while uncovered: its successor is covered when sent with the flag set; the given-up one's lookup is never final, so the merge waits for ever (review). | Sound. A liveness cost, the client's to handle. |
| M5 | **Open, the client's.** Two nodes: a parent's create in review holds its child's create back for ever under C3. Treating the child as in review too holds without give-up (72,651 worlds), not with it. "C3 waits only on covered parents" was not checked: the run passed 5.6 GB. | C3 is not needed for safety (N4). Review is a human's to end; the child waits on that. |

Bounds: ids 3, peer 2 (3 for create-purged), one loss, one restart, one
upgrade, no downgrade. The link run that keeps every request has one copy
in flight in the suite (two: 1.1 million worlds, holds, outside the suite).
Not in the model: 401, 500, 503, 504.

The traces: `upgrade.json` and `reused.json` are new (three traces reach
`409 request_id_reused`). Added fields: a run's `mode` and `contract`, a
belief's `covered`, the end's `contract`, `node_revision` on a replay and
a found lookup; steps `upgrade`, `probe`, `reuse`, `arrive_reused`,
`drop_reused`.

The agent: Opus, 367k tokens, 58 minutes.

## The client's fifth review (2026-12-01)

| | Raised | Outcome |
|---|---|---|
| K12 | **Open, the owner's.** A cached `404` `unknown_request` from before the evidence would defeat N1's order. | Proposed: `Cache-Control: no-store` on the lookup's `200` and its `404`, as the key routes already send it, and on a replay's answer. One header, held by a test in task 4. Every request carries `Authorization`, so a shared cache should not store these anyway; the header makes it a promise. |
| | The client now gives up a refused request's ID always: an intermediary can duplicate a PUT, so "every send was answered" does not prove no copy is out. A given-up ID at If-Match e is dropped when one of its own requests is known to have taken e to e+1. | The client's. Sound: one write takes a revision. The reference client already keeps a given-up ID until rule 9 settles it. |

## Decided (the owner, 2026-12-01)

| | Ruling |
|---|---|
| K9 | The echo is promised on no `401`, `500`, `503` or `504`. None of them is final. K7 reads "every answer but these four". |
| K10 | The guide states the upgrade's limit beside rule 7: a final answer is final only for a request all of whose copies went to a server of this slice. The lookup of a fresh ID is the supported way to learn, before writing, that the server keeps the contract. |
| K11 | The guide promises a write's order of checks: `404`, then `412`, then `wrong_state`, `kind_fixed`, the props' refusals. Not promised: that a later build refuses what an earlier one refused. |
| K12 | `Cache-Control: no-store` on the lookup's `200` and `404`, and on a replay's answer. |
| Rule 9 | Approved, with C1 and N1's order: the head, or the `412`, known before the lookup is asked. |
| | The server build may start: tasks 0, 3, 4, 4b, 5, 6. |

## Task 3, built (2026-12-01)

Migration 11, the store and the feed's pure part, by an Opus agent (331k
tokens, 33 minutes), verified by me: the whole suite rerun (55 of 55),
migrations 1 to 10 unchanged by a byte, three faults of my own caught (the
digest ignoring the ID's value; the item's request always null; the stamp
by `seq <= ?`). The agent's ten mutants were all caught.

- `change-of-request : Tx Bytevector Bytevector -> (U FeedRow #f)`, by the
  feed's page statement with `WHERE c.owner = ? AND c.request = ?`; its
  plan is held on `changes_request`.
- `stamp-request! : Tx Bytevector Natural Bytevector -> Void`: an assertion
  violation unless one row changed. The only `UPDATE` on `changes`, held
  over the statement list.
- The newest seq is `changes-newest`: no new statement.
- Nine statements touch `changes` now, not P2's seven; each plan is held.
- `row-digest` and `change-item` take the request last. Their old forms
  stay until task 4 moves the routes.
- `docs/schema.md` does not exist: task 5 has nothing to change there.
- Plans were checked on SQLite 3.53.1 only.

For traps.md, to reproduce first: `hex(NULL)` is `''`, not NULL; a wrong
argument count is itself an assertion violation in Chez, so "it raises an
assertion violation" passes before the new arity exists.

## Task 4, built (2026-12-01)

The routes, by an Opus agent (585k tokens, 65 minutes), verified by me:
three faults of my own caught by `tests/test-request-routes.sps` (a reused
ID replayed, not refused; `Techo-Replayed: false`; no echo on a `404`),
and the whole suite rerun. The agent's 20 mutants were all caught.

- **The wrapper is `requested`,** around the whole Plan of the thirteen
  routes: the lookup, `request-command`, then newest seq, the work, newest
  seq, `request-made`, `request-step`, the stamp. It catches nothing.
- **The echo is `echoed`,** around each of the thirteen handlers.
- **A write with a body** judges the header in its prepare; the 16 bytes
  ride in the Reader's closure into the Upload or Shift record.
- `GET /v1/requests/:id` is a read job. `no-store` is on every answer it
  makes, its `400` and `401` too. Its path's ID is not trimmed.
- The feed's routes use the eight-argument forms; the seven-argument forms
  are gone.
- A new suite, `tests/test-request-routes.sps` (50 tests), with layer 4:
  two copies at once through the real doorway, a write job held by a flag.
- The nodes model's walks reuse IDs, with an oracle of its own.

| | Found in the build | Outcome |
|---|---|---|
| B1 | A body past the cap was a `413` made by `wrap-catch`, outside the route: no echo, against K7. | `read-body` answers `&body-failed` itself, with its own status, as `wrap-catch` and `wrap-errors` did. It changes who answers for every body route, the bulk three too; no status or body changed, and every suite passes. For the closing review to attack. |
| B2 | More answers have no echo than K9's four: the router's own `404` and `405` on these paths, and the server's refusals before any handler (a malformed request, a `Content-Length` past the server's cap, a `431`). | The guide says so: the echo is on every answer the route makes. |
| B3 | A `401` carries the echo, as it falls out (probed, not tested). | Not promised (K9). The guide says a client reads nothing from it. |
| B4 | A replay is a committed write job, so it moves the key's `last_used` when due. A `409` rolls back and does not. | ADR-0014 says so. |

Not covered: that a key's routes and login ignore the header, at route
level; the model sends only well-shaped IDs; SQLite 3.53.1 only.

For traps.md, to reproduce first: the test doorway's `worker-call` blocks
the loop, so two connections on one test host never overlap; real overlap
needs `make-doorway` and polling.

### A flake, seen once (2026-12-01): open

My first rerun of the whole suite after task 4 was 55 of 56. I had piped
it through `tail` and lost which suite. The next whole run, its log kept,
was 56 of 56, and the four suites task 4 touched passed six times over.
The agent's own whole run was 56 of 56. So: one unnamed failure in three
whole runs, not reproduced.

- Every whole run from here writes its log under `build/`.
- A flake gets its own task when first seen (progress.md, 2026-11-25):
  the closing review hunts it, and the slice does not merge with it
  unexplained unless the owner says so.

## Task 4b, built (2026-12-01): layers 2 and 3

Nothing under `src/` changed. New: `tests/request-rig.sls` (shared),
`tests/test-request-replay.sps` (layer 2, 21 tests),
`tests/test-request-sync.sps` (layer 3, 8 tests). The model exports
`scenario-script`, `scenario-peer` and `blindness`. The suite count is 58.

- **Layer 2:** each trace gets its own account on one SQLite file. 7,499
  traces of the eight runs (the seven scenarios, and replace with a client
  that reuses IDs) and 11 named ones: 9,290 arrivals, 3,235 lookups.
  Compared at each arrival and lookup: status, code, `Techo-Replayed`, the
  echo, the revisions, the item's `request` and `seq`. At the end: every
  node, link and change row, the ID on it included.
- **The model's right server and the real routes agree** on every compared
  field of every trace.
- **Teeth:** the nine wrong-server traces (v1, v3, v4, v6, v7) each
  disagree with the real server where expected.
- **Layer 3:** 500 fixed seeds, per-seed budgets and step weights, the
  seven scenarios and a mixed one (six nodes, four requests open). Checked
  per step: beliefs true, one row per ID, no blind write, no true copy
  refused as reused, every row a request made carries its ID.
- **Not compared:** body text, content marks, timestamps, ETag,
  `Cache-Control`. Rows are compared at a trace's end, not after each step.
  Layer 3 does not check that the client's view of a node is the server's.

Verified by me: the four request suites rerun green; three faults of my
own planted in `node-routes.sls` and restored (`cmp`):

| Fault | Layers 2 and 3 | Elsewhere |
|---|---|---|
| a replay answered `201` | both fail | |
| a link's `PUT` that found the link stamps the row before | both fail | |
| no stamp on a purge | **both pass**: the model's client never purges | `test-request-routes` fails (3 tests) |

The agent's own survivors: a reused ID replayed passes layer 3 (the
reference client never reuses one; layer 2's reuse run catches it); a
client that reads the head after the lookup passes 2,000 random seeds
(layer 1 catches it in 7 steps).

### Finding F: the reference client merged an intent in twice (fixed)

Layer 3 found it on seeds 90, 137 and 153; the model hid it behind its
bound of three IDs. I reproduced it with four:

`(peer write A) (send x1) (arrive x1) (deliver x1 412) (merge x1 x2)
(send x2) (arrive x2) (give-up x2 x3) (deliver x2 applied 3) (send x3)
(arrive x3) (deliver x3 412) (merge x3 x4) (send x4) (arrive x4)`:
x4 carries x1's intent, which x2 landed.

- **The flaw was the client's, not the server's.** Its merge dropped an
  intent only when that intent's own request had landed, not when a merge
  or a successor that carried it had.
- **The fix** (`carried-landed?` in `tests/request-client.sls`): a merge
  drops any intent that a request of the client's, believed landed on the
  node, carried. It is what the guide already says: "That write is yours:
  do not merge it in a second time."
- **Tests, each watched failing first:** three four-ID runs in the model
  suite (replace, replace-twice, create; 213 tests, 2,714,236 worlds, the
  three-ID runs' count unchanged), and layer 3's F test now expects no
  seed to meet it (it met seed 262 before the fix).
- **For the client session:** check techo.el's own merge for the same.

## Task 5, written (2026-12-01): the guide

- `docs/api.md`: a "Request IDs" section (the header, the routes, replay,
  the echo, the lookup, what a client may rely on, giving a request up),
  `request` on a feed item, the two codes, the order of checks (K11).
- `docs/running.md`: the admin's part of the upgrade (K10).
- `CHANGELOG.md`: the entry, under Unreleased.

## The closing review (2026-12-01)

A read-only adversarial review (Opus). **It found no fault in the server
that a client can see.** B1 answers as `main` does, byte for byte, on 34
raw requests, apart from the echo. The faults are in the guide, the
reference client and the tests.

| | Finding | Outcome |
|---|---|---|
| R1 | **The guide's rule 9 dropped its condition:** `unknown_request` read as final after any read. The decided rule (`client-passed?`) needs the read to show the request cannot apply. A client following the guide could believe "never" of a write that then lands, in 4 steps. | Guide fixed: step 4 of "Giving a request up" states the condition; the section opens "refused, or got no answer". |
| R2 | **A node's `404` "for a node you have seen" is unsound for a write sent before its node's create is answered** (`If-Match: "1"` guessed). S2 breaks in 14 steps. The model could not see it: its client never sends a revision it was not given. | Guide fixed: the `404` takes the `412`'s clause, and such a write's `404` and `412` are not final. The reference client and a scenario: the builder's task. **A change to the contract's text: for the owner and the client session to see.** |
| R3 | The lookup's `400` and `401` `no-store` is untested. | Builder. |
| R4 | "Every answer has `no-store`" is false of the lookup's `500`, `503`, `504` and `405`; a plain `not_found` also comes for an empty ID. | Guide and ADR-0014 reworded. |
| R5 | B1's status-from-the-failure path is untested (no suite sends a chunked body). A malformed body's `400` carries the echo. | Builder; guide's no-echo list reworded. |
| R6 | The model's client never purges, so a purge's ID bug passes layers 1 to 3. | Builder: a trash-then-purge scenario in layers 1 and 2. |
| R7 | Tests that cannot fail: the route-level trim test; the four-ID create run. | Builder. |
| R8 | Records disagreed: the echo's exceptions (ADR-0002, the constraints, ADR-0014, the guide); `write.md` unamended; C4, N4 and G1 missing from the guide; the header's `400`s missing from the list; `done`, `wontdo` and `reopen` keep a copy too. | All fixed. |

**The flake.** Not caught, but a mechanism fits: `make test` kills a suite
at 300 s, and `test-integration` (175 to 183 s quiet) and `test-restore`
(151 to 195 s) passed 300 s under another session's load in 3 of 4 runs.
A second fits too: my own faults planted in `src/` while a whole run was
going. Ruled out: the two-copies tests (20 of 20) and the suites with
millisecond bounds (20 of 20 each). The whole suite now takes about 18
minutes here. Open for the owner: raise `TEST_TIMEOUT`, or split the two
long suites.

Wider bounds the review ran, all holding: five IDs; two give-ups with five
IDs; two copies with a give-up in six scenarios; the upgrade with four and
five IDs. Not run: SQLite 3.45.1's query plan for the lookup (CI's
version), login ignoring the header, and four explorations that timed out.

Traps named above and not yet in traps.md (not reproduced by me):
`machine-problems` and a dropped row; a model where giving up is always a
step; a send bound keyed on change rows; the test doorway's `worker-call`;
a random run's property checked only at the end; fixed step weights
starving a race; a long suite on the slow cores.

### The review's gaps, closed (2026-12-01)

A builder (Opus), test files only.

- **R6, a client that purges.** A trash-then-purge scenario in layer 1
  (holds: 90,661 worlds keeping every request, 47,052 with a give-up,
  237,580 across the upgrade) and a wrong server `v6-purge` (no stamp on a
  purge row: S2 breaks in 9 steps). Layer 2 replays it: 1,453 more traces.
  "No stamp on a purge" now fails layer 2 (4 tests). **Layer 3 still never
  purges.**
- **R2, a write sent before its create is answered.** A Request has a
  `guessed` bit; flags `pipeline` (a client that does it) and
  `seen-at-belief` (the wrong client). The `404` and the `412` are final
  only for a request not guessed. The guarded client holds (17,211
  worlds); the wrong one breaks S2 in the review's 14 steps. The `412`
  half is held by a clause test only: no run reaches it.
- **A limit found:** a client that sends early **and** gives the create up
  breaks S3 in 11 steps, guard or no guard: the guessed replace lands
  blind on the successor's node. Held as a limit test; the guide says so.
- **R3, R5, R7:** the lookup's `no-store` on `400` and `401`; a malformed
  chunked body is `400`, echoed on a node's `PUT` and not on
  `move-children` (the key's read job runs before the body is read); the
  trim test renamed for what it shows; the four-ID create run now has two
  give-ups (443,712 worlds) and breaks under finding F's fault.
- Layer 1: 227 tests, 3,585,458 worlds, about 89 s. Layer 2: 25 tests,
  about 74 s. Routes: 51.
- Not done: the early-write run across the upgrade (26 s; holds, 684,964
  worlds, outside the suite); the new scenarios are not in the exported
  traces for the client session.

### Decided (the owner, 2026-12-01)

- **The early-write wording stays as written:** a write sent before its
  node's create is answered is not final by a `404` or a `412`, and can
  land unseen if the create is given up. Not forbidden outright.
- **`TEST_TIMEOUT` is 600 s** (was 300): the two long suites passed 300 s
  under load. Splitting them is left for later.
- Commit and open the pull request.

## After the merge (2026-12-01): the guide's seven sentences, the export

Branch `guide-and-trace-export`, at the owner's word. The client session's
slice 0d found seven places where the guide was silent or loose. Each
sentence is true of the build and held by a test already there; none
changes behaviour.

| | Where | Added |
|---|---|---|
| 1 | Folders | `move-children` takes a trashed folder (T7). |
| 2 | Folders, move | `would_loop` only when the new parent is there and not in the trash. Not the five-step order: four of its causes answer one code. |
| 3 | Links | A `404` before any `409`; a link already there is `200` even if an end is trashed. |
| 4 | Tasks | A node in the trash takes no command, whatever its kind or status; an archived Task does. |
| 5 | Replay | A link's `revision` is the source's when the link was made or removed. |
| 6 | Rule 3 | The final `404` includes a node's `DELETE`. |
| 7 | `move-children` | A missing, trashed or childless new parent is `invalid_parent`, not a `404`. |

The export (`scripts/request-traces.sps`, format unchanged in name):
two more depth files, `depth-trash-purge` and `depth-create-replace` (a
client that sends early, flag `pipeline`); `end.links`; a request's
`guessed`; ops `trash` and `purge`. 21 files. Four tests, each watched
failing on the old export. Not exported: the wrong server `v6-purge` and
the wrong client `seen-at-belief`, as named traces.

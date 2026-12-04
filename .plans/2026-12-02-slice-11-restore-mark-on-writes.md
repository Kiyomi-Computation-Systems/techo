# Slice 11: a write says which file it believes in

Date: 2026-12-02
Status: planned 2026-12-02. The owner decided N1 to N7 on 2026-12-02, each
as the default shown. Reviewed by the client session the same day (N7; the last
section: where it and the text above disagree, the review wins). The owner
decided N8 the same day: yes; N9 and N10 on 2026-12-03. Built, reviewed
(the last sections), uncommitted.
It follows [slice 10](2026-11-30-slice-10-request-id.md), merged as #29.
Records it would make or amend: a new ADR-0015; ADR-0002 (a header, an
error code); ADR-0004 (what a revision number means across a restore).
Asked for by the client: techo.el `.plans/incoming.md`, question 5 of its
slice 0h.

## The hole

A revision number is only true inside one history of the file. `techo
restore` starts another history, and **the numbers are used again.**

1. A client holds node A at revision 2.
2. The operator restores a backup in which A is at revision 1.
3. Another device replaces A. It is revision 2 again, with other text.
4. The client, which has not read the feed since, sends its replace with
   `If-Match: "2"`.
5. It matches. The other device's text is replaced, unseen. The answer is
   a plain `200`.

Neither side ever learns. The feed's `410` comes too late: it only tells
a client that reads the feed first, and a write can always be in flight.

**Reproduced in the model** (2026-12-02), which already has a restore
step that no test runs. With one restore allowed and only S3 (no blind
write) asked for, the explorer answers in nine steps:

```
(peer write A) (send x1) (arrive x1)
(deliver x1 (refused precondition_failed #t)) (merge x1 x2)
(restore) (peer write A) (send x2) (arrive x2)
S3: x2 replaced (2 (a0 p2) active #f) taking it for (2 (a0 p1) active #f)
```

Not yet reproduced on the real routes: that is task 2's first test.

**How bad:** one edit lost, silently, per node written in the window.
Only after a restore, and only for a node another device wrote first. A
restore is rare; a silent loss is what this API exists to prevent.

## What this slice does

The file already has a **restore mark** (slice 9a): a random number that
`techo restore` and `techo backup` change, carried inside every cursor.

After this slice the server **shows the mark** on its answers, and a
write **may send it back**. A write whose mark is not the file's changes
nothing and is refused. So a revision is checked together with the
history it came from.

## The contract (proposed)

### The mark on answers

`Techo-Mark: <16 lower-case hex digits>` on every `2xx` answer of a node
route, a link route, the list, search, the feed and `latest`. It is read
in the same job as the answer's data, so the two always agree.

### The mark on writes

`Techo-Mark: <mark>` on a write. Optional: a write without one behaves
exactly as today.

- A bad shape, or the header twice, is a `400` before any job.
- **Every write route takes it,** the three bulk ones too
  (`move-children`, `tags/rename`, `tags/remove`): it names no revision,
  so it fits them.
- **A mark that is not the file's is a `412`,** code `restored`, nothing
  written. The answer carries the file's own `Techo-Mark`.
- It is judged in the write's own job, **after the key and the request
  ID, before the node is read.** So a copy of a write that already
  landed in this file is still replayed, whatever mark it sends: the
  replay is true.

### What a client does

1. **Keep the mark with every revision you hold**: the one from the same
   answer.
2. **Send it with every write**, beside `If-Match`.
3. **On `412` `restored`:** nothing was written. Sync again as after a
   `410`. An edit you still hold was made on text from the old history:
   merge it into what you now read, and send it with the new revision
   and the new mark. Never send the old revision with the new mark.
4. **A server that answers no `Techo-Mark` does not check it** (a Techo
   from before this slice). Then you are not covered, as with request
   IDs.

### What it does not cover

- **A database file swapped in by hand that was not made by `techo
  backup`** keeps its mark. The guide already says to use the commands.
  This is the admin's part.
- A client that sends no mark, or keeps one mark for its whole copy and
  refreshes it from any answer.

## Other ways, and why not

| Way | Why not |
|---|---|
| The mark inside the ETag (`"7.9f3a…"`) | Breaks every client that sends `"7"`. The guide says to build `If-Match` from the JSON's `revision`, because a proxy may change the ETag's text. |
| Send the feed's cursor with a write; an expired one refuses it | No new value to learn, but it ties a write to the feed, and it is too coarse: a client that has synced again holds a fresh cursor and can still send an old edit's revision. |
| `techo restore` raises every node's revision past any number used | Rewrites history in the backup: snapshots, change rows, every digest. And the restored file cannot know how far the lost history went. |
| Leave it, and say so in the guide | It is the one case the client cannot work around (its question 5). |

## The design

- **No migration.** The mark is migration 10's `restores` row, and the
  store already reads it (`restore-mark`).
- **Pure:** `parse-mark` (16 characters of `0-9a-f`, worth 1 to 2^63 - 1,
  or `'invalid`) and `mark->string`, in `(techo feed)` beside the
  cursor's, which already writes the same 16 digits.
- **The write machine** (ADR-0007): one new event field, the mark's
  verdict (`absent`, `same`, `other`), and one new outcome. The table in
  `.plans/machines/write.md` and `request.md` gains the row; the pure
  step stays the judge.
- **The shell:** each write job reads the mark once, before the node.
  Each answering job reads it with its data. A wrapper sets the header,
  as `echoed` does for the request ID.
- **Cost, to measure:** one more one-row read per job.

## Verification

The four layers of slice 10, each extended. The model comes first and
must be green before any server code.

1. **The model.** The server holds a mark and `(restore)` changes it. A
   request carries the mark its base came with. A new client step, the
   sync after `restored`. Properties with one restore allowed:
   - S3 holds (no blind write): the nine-step trace above is refused.
   - S2 is restated: a belief "landed" is true, or the client has since
     been told of a restore.
   - **Wrong servers that must be caught:** one that ignores the mark
     (today's build); one that judges it after the write; one that
     judges it before the request ID and so refuses a true replay.
   - **Wrong clients that must be caught:** one mark for the whole copy;
     the old revision sent with the new mark.
   - **A limit, kept as a test:** a client that sends no mark still
     loses the write.
2. **Traces on the real routes**, with a real restore between steps. The
   rig stops the doorway, puts a `techo backup` copy back with `techo
   restore`'s own steps, and starts again. First test: the nine steps
   above, red on today's build.
3. **The random client**, with restores among its steps.
4. **The routes suite:** each write route with the mark absent, the
   same, another, and badly shaped; each answering route shows it.
   One test with the true `techo backup` and `techo restore` commands.

Every test is watched failing. Each hand-back is checked with a fault of
my own. New named traces are exported for the client
(`make request-traces`).

## Tasks

| # | Task | Who |
|---|---|---|
| 1 | The model: the mark, the restore, the sync step, the wrong servers and clients | Opus |
| 2 | The pure parse, the machine's row, the store read, the routes, their suites | Opus |
| 3 | Layers 2 and 3 with a real restore; the trace export | Opus |
| 4 | The guide, ADR-0015, the amendments, `global-constraints.md`, the machines' pages, the changelog, the ledger | me |
| 5 | A read-only adversarial review of the whole | Opus |

One agent at a time: tasks 2 and 3 share the routes and the rig.

## Not in this slice

- A normalise route for tags (issue 33): a short slice of its own, after
  this one (the owner, 2026-12-02).
- Any change to the cursor, the feed's `410`, or `techo restore` itself.
- Detecting a file swapped by hand.

## Decided (the owner, 2026-12-02): each as the default

| # | Question | Default |
|---|---|---|
| N1 | Close the hole with a separate `Techo-Mark` header, as above? | Yes |
| N2 | Optional on writes, so today's clients keep working? | Yes |
| N3 | The refusal: `412` with a code of its own, `restored`? | Yes: the client must sync again, not just read one node, so it should not look like a stale revision |
| N4 | The three bulk routes take the mark too? | Yes |
| N5 | A replay wins over a wrong mark? | Yes: the write is in this file, and saying so is true |
| N6 | Which answers show the mark: every `2xx` of the routes listed, or only those that hold a revision? | Every `2xx` listed: one rule, and a client can check it is covered from any answer |
| N7 | The client session reviews this plan before the build, as in slice 10? | Yes |

## Not checked by anyone

- The hole on the real routes (task 2's first test).
- The cost of the extra read.
- Whether search and the list can carry the header without a second job.

## The client's review (2026-12-02)

By reading, against techo.el's `.plans/incoming.md` and its feed model;
it ran nothing. **It closes the client's trace**, and one mark per held
revision is workable there. Six points, each taken unless said.

**A. Rule 3's last sentence forbade a correct resend.** A restore can
leave a node as it was: same revision, same `updated`, new mark. The
client reads it again and sends its held request unchanged, with the new
mark. The rule becomes: **"Send a revision only with the mark from the
answer you read it in. After `restored`, read the node again before you
write it."**
Fact, for the guide: `techo backup` gives the **copy** a new mark, never
the live file (`src/techo/backup.sls`, step 5). A backup alone refuses
nothing and expires no cursor.

**B. A new client rule: "An answer whose `Techo-Mark` is not the one you
hold means the file was restored: sync again as after a `410`."** Else a
true replay (N5) answers `2xx` under the new mark and the client goes on
holding other nodes' revisions under the old one.

**C. A fourth wrong server for the model:** one that reads the mark in
another job than the answer's data. A restore between the two labels old
data with the new mark, and the hole is open with every rule followed.

**D. The request ID and `restored`.** Stated, as the design already
implies:
- A write refused as `restored` writes nothing, so it keeps no request
  ID: the same ID may be sent again.
- The mark is no part of what makes two sends one request. Slice 10
  judges an ID by the change it is on, not by the request's headers.
- The `restored` answer is the route's own, made in its job: it carries
  the request-ID echo.
Each gets a test.

**E. Answers that are not `2xx`, and the lookup (N8, decided: yes).** The
request lookup was not in N6's list, and its `404` is no `2xx`. A lookup
served before a restore and delivered after it says "landed" of a change
the file no longer has. A `412`'s node and a `404` are facts about one
history too. Proposed: **`Techo-Mark` on every answer made inside a
job**, whatever its status, the lookup's included. This widens N6.

**F. A write that names no revision** (a create, a link, the bulk
routes): **"it sends the newest mark you hold."** Refused once as
`restored` after a restore, then sent again after the sync (needs D).

**Smaller.** A proxy that strips the header leaves a client uncovered
with no sign (rule 4 says so). A cache handing out an old node read: a
node read has no `Cache-Control` today; a request with `Authorization`
is not stored by a shared cache unless the answer says it may be. To
check in the build, not assumed.

| # | Question | Default |
|---|---|---|
| N8 | The mark on every answer made inside a job, the lookup's and the `4xx` ones too (E)? | Yes |

## Layer 1, built (2026-12-02)

The model and the reference client hold the mark (task 1; uncommitted).
`tests/test-request-model.sps`: 271 tests (230 before), 6,634,592 worlds,
185 to 220 s. With no restore the older runs explore 3,585,458 worlds, as
before. Checked by me: the suite run again, and a fault of my own (the
`restored` refusal shows the sender's mark, not the file's) fails 32
tests.

- **Caught, each with its shortest trace:** a server that ignores the
  mark (the plan's nine steps), judges it after the write, judges it
  before the request ID, or shows the mark as it is at delivery; a client
  with one mark for its whole copy; a client that sends the old revision
  with the new mark unread. **The limit:** a client that sends no mark
  still loses the write.
- **S2 and S4 cannot hold across a restore:** the belief is false the
  moment the file is put back, before any answer can say so. The restore
  runs use S2m and S4m, which judge an answer against the file whose mark
  it carries. The old S2 and S4 are unchanged and still run where there
  is no restore. R2 is new: a copy of a write that landed in the file now
  serving is never answered `restored`.

### A flaw in the rules, found by the explorer (N9, decided 2026-12-03: yes)

With two copies in flight the plan's rules break S2m in eleven steps:

```
(peer write A) (send x1) (arrive x1) (restore) (send x1) (arrive x1)
(deliver x1 (refused restored #t m1)) (sync) (send x1) (arrive x1 m1)
(deliver x1 (refused precondition_failed #t))
S2m: x1 is believed never to land, and landed at 2
```

x1's first copy was refused `412` by the old file, and that answer is
still on its way. After the restore and the sync, x1 is sent again with
the new mark and lands. Then the old `412` arrives, and slice 10's rule 3
takes it as final. Held as two tests marked FLAW.

**Proposed rule (M5):** an answer settles a request only when it carries
the mark the request is now sent with. The agent modelled it for
refusals and a link's kept answer, and the right runs hold with it. Not
yet modelled for an old file's "landed" answer, which today still
settles a request the sync had sent again.

### Not run

More than one restore; pipelining or the upgrade together with a
restore; replace-twice with two copies (stopped after ten minutes). Five
give-up runs hold but are left out of the suite for their time.

| # | Question | Default |
|---|---|---|
| N9 | Take M5, and for every answer, a landed one too: an answer whose mark is not the one the request is now sent with settles nothing? | Yes, once the model holds with it |

### N9, modelled (2026-12-03)

The rule is the reference client's own: **an answer settles a request
only when it carries the mark the request is now sent with**, a landed
one and a link's kept one too. Every restore run holds with it.

- **Two new properties,** since no older one caught a client that lets
  an old file's answer settle a request the sync had sent again:
  - **S6:** a request believed landed, a copy of which was ever sent
    under the mark of the file now serving, made a change in that file.
  - **S6k:** a request believed kept, likewise, rests on a kept answer
    from that file.
- **Wrong clients, each caught with its shortest trace:** no answer
  scoped (the plan's first rules, eleven steps); landings not scoped
  (ten); a link's kept answer not scoped (eleven, and the unlink's
  mirror, sixteen). The last was a fault of mine that the suite let
  pass; it needed two copies in flight on a link, a run the suite now
  has.
- **Two suites:** `tests/test-request-model.sps` is as it was on `main`
  (230 tests, 3,585,458 worlds, about 90 s quiet).
  `tests/test-request-mark.sps` is new (46 tests, 3,431,352 worlds,
  about 125 s). Checked by me: both run, and my fault now fails four
  tests.
- **Still not modelled:** the lookup is one step, so a lookup answered
  before a restore and read after it cannot happen in the model; more
  than one restore.

## The server, built (2026-12-03)

Task 2 (uncommitted). The contract is met as written; no route needed a
nearest honest thing.

- **Pure:** `parse-mark` and `mark->string` in `(techo feed)`; a test
  holds a cursor's last 16 digits equal to `mark->string`.
- **The machine extended is the request machine** (`request-id.sls`,
  `.plans/machines/request.md`): events `mark-absent`, `mark-same`,
  `mark-other`, command `refuse-restored`. It already owned "asked before
  the node". A write with no request ID is judged as one whose ID is
  unused (`mark-command`).
- **The routes:** `marked` reads the mark once, first in the job, and
  sets `Techo-Mark` on the answer and on every refusal the work raises.
  `judged` serves the sixteen write routes: the ID, then the mark, then
  the work. A bad mark is a `400` before any job.
- **`(techo auth)` changed:** a plan may now answer the refusals its own
  job raises (`make-plan`'s optional third argument). Without it the
  refusals are built by auth, which never sees the mark. The key's own
  `401` still shows none. An amendment to ADR-0006.
- **The hole on the real routes, reproduced and closed:** a held
  `If-Match: "2"` sent with no mark to a file where revision 2 is another
  device's lands with a plain `200`; sent with the old mark it is `412
  restored` and the node is unchanged. The second file stands for the
  restored one; a real restore between requests is task 3's.
- **Cost:** 2,000 reads and 2,000 replaces, six interleaved pairs on
  tmpfs: medians 259.5 and 680 ms before, 259 and 656 ms after. No
  difference above the noise.
- **`Cache-Control`:** a node read carries none, today as before.

Checked by me: `tests/test-mark-routes.sps` (154 tests, 10 s) run again;
two faults of my own (the mark ignored when a request ID is sent; a mark
sent twice taken as its first) fail 16 tests each. **A flaky test found
and fixed:** the "upper case" case upper-cased the file's own random
mark, which is its own upper case when it has no letter; it now pins a
mark with letters, and was watched failing on a digits-only one.

## Layers 2 and 3, and the export, built (2026-12-03)

Task 3 (uncommitted). **The real server and the model's right server
agree on every replayed trace,** with a restore and without.

- **The rig's restore is the real one:** `backup!` as `techo backup`
  calls it, at a run's start; then the doorway stopped, `restore!` as
  `techo restore` calls it, and a new doorway. The mark is the one
  `restore!` writes. **Not exercised by the rig:** the program's own
  arguments and exit status, the run lock (the in-process server takes
  none), `techo serve`'s stop and start, two processes.
- **One test with the true commands** (`tests/test-restore.sps`): real
  `techo serve`, `techo backup`, `techo restore` processes. After the
  restore another device writes; the held `If-Match` with the old mark is
  `412 restored`, and with no mark it lands (the limit).
- **Layer 2** (`tests/test-request-replay.sps`, 43 tests, 25 before):
  every copy carries its mark and every answer's mark is compared, in
  slice 10's traces too. New: the hole's nine steps; a replay winning
  over a wrong mark; a sync that sends again unchanged and one that
  merges; a create, a link, a move, a trash and a lookup across a
  restore; the unlink's mirror; each wrong client's trace against the
  right server; all 743 exported restore traces.
- **Layer 3** (`tests/test-request-sync.sps`, 13 tests, 8 before): 500
  seeds with one real restore each and the same 500 with none; S2m, S3,
  S4m, S6, S6k and R2 after every step. It catches the `no-mark`,
  `one-mark` and `no-reread` clients. **It does not catch `any-mark`,
  `landed-any-mark` or `kept-any-mark` in 500 seeds:** their race needs
  an old answer delivered after the sync. Layer 1 catches each.
- **The export:** 27 files. The 21 older ones are byte for byte as
  before (`cmp` against a copy kept from `main`, by me). Six new:
  `depth-restore-replace`, `-create`, `-link`, `restore-hole`,
  `restore-clients`, `restore-limits`. Only they show a `mark`, a `sync`
  step and `restored`.
- **Times on this host, under load:** layer 2 about 200 s, the restore
  suite about 170 s, layer 3 about 120 s. The kill is 600 s.

Checked by me: a fault of my own (a link's routes ignore the mark) fails
4 tests of layer 2, layer 3's main test, and 5 route tests.

### Not checked by anyone

- More than one restore in a run.
- A lookup answered before a restore and read after it (the model's
  lookup is one step; no layer 2 trace has it).
- Pipelining or the upgrade together with a restore.
- The run lock around a restore beside a real server, beyond the
  true-commands test's one path.

## The closing review (2026-12-03)

A read-only adversarial review, told to attack the plan first. The
server, the auth change, the records and the export it found sound. Two
blockers, both in the client's rules, both run again by me.

**B1. A restore to a backup that holds the client's own write leaves
the client with a false "never" (N10, open).** Every layer restored only
to the run's start, so no run had it. With a restore that puts back the
file as it then is (last night's backup, after a write whose answer was
lost), the right server and the reference client break S2m in eight
steps:

```
(send x1) (arrive x1) (lose x1 (applied 2 #t)) (restore) (send x1)
(arrive x1) (deliver x1 (replay 2 #t m1)) (sync)
S2m: x1 is believed never to land, and landed at 2
```

The replay tells the truth, and N9 makes the client drop it: it shows
m1 and x1 was sent with m0. The sync then finds the node is not x1's
base (it holds x1's own text) and calls x1 lost. No text is overwritten
on the server; the client's merge then applies its own landed edit a
second time, and a create is taken for another's.

**Proposed (N10):** after the sync's read, a request sent with another
mark is settled by the lookup, `GET /v1/requests/{id}`, in the file now
serving: found, it landed; `unknown_request`, it did not and never will
(every copy of it carries the old mark and is refused). Only then is it
sent again or merged. A given-up request likewise. And the model's
restore may put back the file as it was at any earlier step, layer 3's
backup taken at a random step.

**B2. The guide's rule 4 compared "same revision, same content"; the
reference client compares the whole node a read shows, state and parent
too.** A client that follows the guide's words lets a held move land on
another device's move after a restore: S3 in thirteen steps, on a move
scenario with a third parent the suite did not have. The guide's words
are wrong, and a restore run where the peer moves the node is missing.

**Should fix:** the guide's older request-ID rules 2 and 3 contradict
the new rule 5 and were not narrowed in place, and "Giving a request up"
does not mention the mark; "what it does not cover" should name a backup
copy put back by hand twice, and a snapshot rollback (one mark, numbers
used again); no test pinned that a `restored` refusal rolls its job back
(a fault that commits it passes the route suite and layer 2; only the
key's `last_used` shows it).

**Minor:** a job's own `400` carries the mark, and the guide said no
`400` does (nothing pinned it either); `move-children` names a revision;
"the newest mark you hold" is undefined; the first write; marks of 0 and
above 2^63 are a `400` too; a merged request needs a new ID; the trap's
odds are one in 1,150, not 1,850; the export should say a replayer reads
the mark before step 1.

| # | Question | Default |
|---|---|---|
| N10 | After a sync, settle a request sent with another mark by the lookup before sending it again or merging (B1)? | Yes, once the model holds with a restore to any earlier state. **Decided 2026-12-03: yes.** |

## After the review: N10 modelled, the findings closed (2026-12-03)

**N10 is the reference client's rule, and every run holds with it.**
The owner decided it on 2026-12-03: yes, and the lookup is asked before
a plain re-send too, as one rule. After a sync, a request sent with another
mark is held back, judged under the mark the sync read, until the file
now serving settles it: by an answer already held that shows that mark,
or by the lookup. After `unknown_request` it is sent again unchanged if
the node read is its base, else merged with a new ID. N9 is unchanged:
N10 only moves the mark a request is judged under, at the sync.

- **A backup at any step** is in the model (`(backup)`, once a run, and
  `(restore)` puts it back with a fresh mark), in a suite of its own,
  `tests/test-request-backup.sps`: 15 runs, 3,524,773 worlds, about
  147 s. The old sync is a wrong client, `no-sync-lookup`: S2m in nine
  steps on a replace, S2m and S4m on a create, its own edit applied twice
  with S3 alone, and the given-up variant.
- **`unknown_request` after the sync is final because** no copy carried
  the file's mark or no mark, and no file takes a mark it had before.
  Attacked: a copy with no mark still lands (the limit); an old copy in
  flight when the lookup answers is refused; one backup restored twice
  holds; a restore that kept the backup's mark breaks at once.
- **A cycle N10 caused,** before any sync, in the reference client's
  view of a node: fixed, the view takes only answers that settle.
- **B2 is pinned:** a third-parent move scenario; a client that compares
  only revision and content at the sync breaks S3 in fourteen steps.
- **A fault of mine got past both suites:** the comparison without the
  node's state. It is real: a write merged onto a trashed node at
  revision 2 lands, after the restore, on the node archived at revision
  2. A `states` scenario and a `no-state` wrong client now hold it; each
  of revision, content, state and parent is caught alone.
- **The lookup is not needed before a plain re-send** (a request whose
  base the read shows cannot have landed). Kept anyway, as one rule (the
  owner, 2026-12-03).
- **The route suite** now compares each key's `last_used`, so a
  `restored` refusal that commits its job is caught (the review's S3),
  and pins the mark on a job's own `400` (M1). 155 tests.
- **The guide** is rewritten to these rules; the older request-ID rules
  2 and 3 and "Giving a request up" are narrowed in place.
- **The export:** the 21 older files and the three named-trace files are
  as they were; the three restore depth files changed with the lookup.

**Not modelled:** more than one backup in a run (so "an answer showing
the new mark must not settle before the sync" is argued, not run); the
lookup as two steps; pipelining or the upgrade with a restore.

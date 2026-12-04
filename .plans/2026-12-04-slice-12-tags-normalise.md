# Slice 12: a route that folds tags and stores nothing

Date: 2026-12-04
Status: planned 2026-12-04. Read by the client session the same day (the
last section; its four additions are taken). The owner decided P1 to P10
on 2026-12-04, each as the default shown. Built and reviewed (the last
sections), uncommitted.
It follows [slice 11](2026-12-02-slice-11-restore-mark-on-writes.md),
merged as #36.
Records it would amend: ADR-0002 (a POST that is no command), ADR-0006
(a fourth way into the database: a read with a body).
Asked for by the client:
[issue 33](https://github.com/Kiyomi-Computation-Systems/techo/issues/33).

## What this slice does

Techo keeps one form of each tag: `Work`, `WORK` and `ＷＯＲＫ` are all
`work`. The fold uses the server's Unicode tables, and a client cannot
copy it for words outside ASCII. So a client cannot tell whether a word
typed offline is a tag the server already holds.

After this slice a client can ask: **"what would you store for these
words?"** The server answers each word's stored form, or that it is
refused. It stores nothing and writes no change.

## What it is worth (an assessment, read-only, 2026-12-02)

- **It removes one manual review in the client.** During a sync the
  client is online; it can fold a word it could not prove, and merge
  instead of asking a person.
- **It does not replace the client's copy of the refused-character
  lists.** The client refuses a word as it is typed, often offline.
- **The client is safe without it** (the issue says so). This is a
  convenience.

## The contract (proposed)

```
POST /v1/tags/normalise
{"tags": ["Work", "日本", "❤️"]}

200
{"stored": ["work", "日本", null]}
```

- **The request** is exactly `{"tags": [...]}`: the same member a write
  sends. At most 50 entries, counted as sent; the body at most 16 KiB.
- **The answer** has one entry for each sent, in the order sent,
  duplicates kept. A string is the stored form. `null` means refused.
- **No reason is given for a refusal.** The fold answers only "invalid"
  today. A reason would make the order of its checks part of the API.
- An entry that is no string is a `400` for the whole request, as a
  write refuses `[1]`.
- **Nothing is written:** no node, no change, no feed item. It does not
  set the key's `last_used`.
- It takes no `If-Match`, and ignores `Techo-Request-Id` and
  `Techo-Mark`, as a read does. Sending it twice is always safe.
- **It shows no `Techo-Mark`.** The answer reads nothing from the
  database, so it is true in any history. The guide's list of answers
  without a mark gains this route.
- **A Techo from before this route** answers `404` `not_found`.

### Where it differs from the issue's shape

| The issue | This plan | Why |
|---|---|---|
| `{"sent", "stored"}` for each word | the stored form alone | The order pairs them. An echo doubles the answer and writes back strings the server refused. |
| `{"error": "invalid"}` | `null` | One member, one meaning; it does not look like an error answer. |
| the answer named `tags` | `stored` | Everywhere else `tags` is a sorted set of stored forms. This list keeps order, duplicates and nulls. |

### What a client may keep

- **A stored form, for as long as the tag.** The guide already promises
  a later Techo never refuses a tag this one takes, and stores it the
  same.
- **A refusal, only for now.** A later Techo may take the word. Ask
  again.

### Checks, in order

`401` (the key's shape, then the key's read job); `415`; `413` over
16 KiB; `400` `invalid_json`; `400` `invalid_request` (the body's shape,
over 50 entries, an entry that is no string); else `200`. No new error
code.

## The design

- **Pure:** `parse-normalise-body : Any -> (U (Listof (U String #f)) 'invalid)`
  in `(techo tags)`, built on `normalise-tag`. It never raises, and its
  work is bounded before any string is read (50 entries; a string over
  256 characters is refused unread).
- **A fourth way into the database, `db-read-with-body-as`,** in `(techo
  auth)`: the key is checked in one read job, before a byte of the body;
  then the body is read and answered, with no second job. Today's three
  ways do not fit: a read takes no body, and a write with a body takes
  the writer and sets `last_used`.
- **The handler** in `node-routes.sls`, and one line in the route table.
- **No state machine.** Nothing here has states (ADR-0007 does not
  bind). No migration.
- **Worst case, to measure:** the fold of the largest request that fits
  16 KiB, on the loop's thread. Estimated 6 to 9 ms from slice 7a's
  figures; a write's tags already cost up to 15 to 20 ms.

## Also in this slice: pin the fold itself

The guide promises a stored tag is stored the same by every later Techo.
Unicode guarantees that for normalisation, **not for lower-casing**, and
nothing pins the lower-case mappings today. A test will hold a digest of
the stored form of every code point, so a Chez upgrade that changes one
is seen before it ships. If it ever fails, that is a decision for the
owner, not a number to update.

## Tests

Each watched failing; each hand-back checked with a fault of my own.

- `test-tags`: the body's shapes, the order, duplicates, nulls, the caps;
  every stored answer folds to itself; the digest above.
- `test-auth`: the new entry point. `401` before the body is read; one
  job only; no `last_used`; the account noted; a raise passed on.
- `test-node-routes` (or a small suite of its own): the route, each
  check in order, nothing written, no `Techo-Mark`, the headers it
  ignores.
- `test-app`: reached through the whole stack; `405` for other methods.
- `test-integration`: one request over real HTTP, with non-ASCII words.

## Tasks

| # | Task | Who |
|---|---|---|
| 1 | The pure parse, the auth entry point, the route, their tests, the digest | Opus |
| 2 | The guide, the two amendments, `global-constraints.md`, the changelog, the ledger | me |
| 3 | A read-only adversarial review: the auth path above all | Opus |

## Not in this slice

- Reasons for a refusal.
- A server or Unicode version exposed to clients.
- Any change to the fold or to the stored tags.

## Decided (the owner, 2026-12-04): each as the default

| # | Question | Default |
|---|---|---|
| P1 | The path and method: `POST /v1/tags/normalise`? | Yes |
| P2 | The answer: `{"stored": [String or null]}`, in sent order, no echo? | Yes |
| P3 | No reason for a refusal? | Yes. If you expect to want reasons later, say so now: the answer would then be a list of objects. |
| P4 | An entry that is no string refuses the whole request (`400`)? | Yes |
| P5 | Caps: 50 entries, 16 KiB? | Yes |
| P6 | A new `db-read-with-body-as` in auth, with an ADR-0006 amendment? | Yes. The other way needs no auth code but hides a body read inside an answer. |
| P7 | It ignores `Techo-Request-Id`, `If-Match` and `Techo-Mark`, as a read does? | Yes. Its sibling tag commands refuse the first two, but they write. |
| P8 | It shows no `Techo-Mark`? | Yes |
| P9 | Pin the fold with a digest over every code point? | Yes |
| P10 | The client session reviews this plan before the build? | Yes: the shape is theirs to use |

## Not checked by anyone

- The worst-case fold time under 16 KiB (estimated, not measured).
- How the JSON reader takes a lone surrogate escape in a tag.
- Whether the client's JSON encoder escapes non-ASCII (it would reach
  16 KiB sooner).

## The client's review (2026-12-04)

By reading the plan against techo.el's `tags.md`; one fact by a run (its
JSON encoder writes non-ASCII as UTF-8, not `\u` escapes). **The shape
is enough:** the client pairs answers by position, needs no echo and no
reason. `404` as "not offered" is usable, remembered for a session only.
The assessment was right that the route cannot replace the client's own
lists.

Four sentences the contract must say, each to get a test:

1. **A stored form answered is exactly what a node's write, and a
   rename's `to`, would store for that word.** Without it an answer
   proves nothing. One function does all three; a test will send the
   same words through the route and through a real write and compare.
2. **A word over 256 characters as sent is a `null`,** not a `400`.
3. **Each word is answered alone:** its answer does not depend on the
   others in the request, two words that fold to one form each get that
   form, and a node's cap of 50 tags plays no part. So a client may
   split one node's words over several requests. It will need to: 50
   legal words can be 38 KiB, over the body's 16 KiB.
4. **It counts against nothing:** no rate limit (only login has one), no
   `last_used`.

## Built (2026-12-04)

Task 1, one Opus builder. The contract is met as written.

- `parse-normalise-body` in `(techo tags)`; `db-read-with-body-as` in
  `(techo auth)`, sharing a private `pre-checked` with
  `db-write-with-body-as` (the write path's steps and order unchanged,
  read line by line by me and by the review); the handler and one route.
- A new suite, `tests/test-normalise-routes.sps` (30 tests, 5 s); more in
  `test-tags` (494), `test-auth` (106), `test-app`, `test-integration`,
  `test-mark-routes`.
- **The fold is pinned by two digests** over every scalar value: alone
  (`#xce287097269a471d`, 955,042 refused) and after the letter a
  (`#x15c9f07dfcb08b5a`, 952,692 refused). Chez 10.4.1, Unicode 17.0.
- **Measured:** the worst body that fits 16 KiB is 22 words of U+FDFA:
  about 9 ms of CPU to fold, 13 ms through the whole stack.
- **Found:** half a surrogate pair as an escape is `400` `invalid_json`
  for the whole request (the JSON reader's, before the route).

Checked by me: the suites run again; three faults of my own (the cap off
by one, a refused word answered `""`, the media type unchecked) each
caught.

## The closing review (2026-12-04)

Read-only, Opus. **No blocker.** The auth path it found sound: no body
byte is read, parsed or size-checked before the key is good (a declared
length of 999,999,999,999 and `Expect: 100-continue` included); the
refactor keeps the write path, line by line against `main`; refusals
match `tags/rename` across fifteen cases; no sent word reaches a log
line; about sixty odd bodies gave only `200` or `400`.

- **This plan's cost comparison was wrong.** "A write's tags already
  cost up to 15 to 20 ms" is the cost of folding all 50 words, which no
  write does: a write stops at the first word it refuses (1.35 ms through
  the stack for the same words). The route does not raise the cost of one
  request (a 2 MiB write's JSON costs 27 to 161 ms), but it spends the
  most CPU for each byte of any route, with no rate limit. Now stated in
  ADR-0006's amendment and `global-constraints.md`.
- **The digest pinned each code point alone, not inside a word:** a mark
  that composed differently, and the final sigma's rule, got past it. A
  second digest, each code point after a letter, now catches both.
- **Tests that could not fail, fixed:** the media type's rule (a `+json`
  type, a charset parameter); the log's `db_ms` (any line matched, a `-`
  too); the write path's `who`, and what `plan-of` answers that is no
  plan. Each of the review's six surviving faults now fails a test.
- **Stated, not enforced:** the new entry point is only for an answer
  made from the body alone. Nothing stops a handler calling its runner
  directly; a source scan could, and is not written.
- **Not checked:** `HEAD` and `OPTIONS` on the path; refused words
  compared with a real write only at the pure level; that Unicode keeps a
  character's category (a mark's) stable, which it does not promise: the
  digests would show a change.

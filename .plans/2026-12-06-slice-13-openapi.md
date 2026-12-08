# Slice 13: an OpenAPI description of the API

Date: 2026-12-06
Status: planned 2026-12-06. The owner decided Q1 to Q12 on 2026-12-06,
each as the default shown. Built and reviewed 2026-12-06 (the last
sections), uncommitted.
It follows [slice 12](2026-12-04-slice-12-tags-normalise.md), merged as
#37, and the guide's sentences of #38.
Records it would add: ADR-0016 (the API has a machine-readable
description, made from data and checked against the routes).
Asked for by the owner, 2026-12-06: "a comprehensive OpenAPI Spec YAML
file for the API ... for public consumption".

## What this slice does

Today the API is described once, in prose: [the guide](../docs/api.md).
A person can read it. A tool cannot.

After this slice there is **one YAML file, `docs/openapi.yaml`,** that
tools read: client generators, API browsers, mock servers. It lists every
route, every header, every body, every answer and every error code.

It changes no route and no answer. It ships no new code in the server.

## The risk this plan is built around

**A description nobody checks goes stale, and a stale one is worse than
none:** a generated client trusts it. The guide is held by tests one
sentence at a time. A 2,000-line YAML file written by hand would be held
by nothing: this project has no YAML reader, and the Guix container has
no Python, Node or `yq`.

So the plan does not write the YAML by hand.

## The design (proposed)

1. **The description is data,** one Scheme value in `tests/openapi.sls`,
   pure. It is the OpenAPI document as lists and strings.
   (`tests/request-traces.sls` is the precedent: data in `tests/`, a
   printer in `scripts/`, a `make` target, a suite that holds the two
   together.)
2. **A printer writes it as YAML:** `scripts/openapi.sps`, and
   `make openapi` writes `docs/openapi.yaml`. Block style, keys in a
   fixed order, every string double-quoted, so no word is read as a
   number, a date or `no`.
3. **The file is committed,** and a check fails when the committed file
   is not what the data prints. CI runs it.
4. **A suite, `tests/test-openapi.sps`, holds the data to the build:**
   - **Routes.** Every route and method the router serves is in the
     description, and every one described is served. Both directions.
     As planned, circuit could not list a router's routes
     ([the brief](briefs/circuit-route-table.md),
     [circuit issue 60](https://github.com/Kiyomi-Computation-Systems/circuit/issues/60)).
     It can now, and the build uses it (see Built).
   - **Error codes.** Every code in `(techo errors)` is described with
     its status, and no operation names a code that does not exist.
   - **Answers.** Real answers from the real app, one or more for each
     operation and each status it lists, are checked against the
     description's schemas by a small checker (types, members, required,
     enums, arrays, `oneOf`; no regular expressions).
   - **Headers.** `ETag`, `Techo-Mark`, the request ID's echo and
     `Cache-Control` are on the answers the description says, and not on
     those it says they are not.
   - **The text.** The YAML printed is read back by a reader for exactly
     the subset the printer writes, and equals the data.
   - **Itself.** Every `$ref` points at something; every operation has
     an ID, a summary, and a link to its section of the guide.
5. **Checked once by an outside tool, on the host, not in CI:** the
   finished file is run through one public OpenAPI linter in a
   `techo-check-…` container, and the result is recorded in this plan.
   That is the only proof that other people's tools take the file. It is
   not repeated on each change (Q6).

### What the description holds

- **Every route:** health, login, account, keys, nodes, revisions,
  putting away, tasks' transitions, moves, links, tags and the fold,
  search, changes, requests. About 35 operations.
- **The headers:** `Authorization`, `If-Match`, `If-None-Match`,
  `Techo-Request-Id`, `Techo-Mark`, and on answers `ETag`, `Techo-Mark`,
  the echo, `Cache-Control`, `Retry-After` where sent.
- **The bodies:** a node by kind (Note, Task, Contact and the rest, each
  with its own props), a When, a link, a revision, a feed item, a key, a
  page.
- **Every error:** one `application/problem+json` shape, each code named
  on the operations that can answer it.
- **Examples** taken from the guide, each one checked against its own
  schema by the suite.

### What it does not hold

- **The client's rules.** How to use a request ID, what to do after a
  restore, how to keep a copy: a schema cannot say these. Each operation
  links to its section of the guide instead of repeating it.
- **Limits a schema cannot express** (a tag's refused characters, the
  search grammar) are named in a description and linked.

**The guide stays the contract.** Where the two differ, the guide wins
and the description has a bug.

## Tasks

1. **The machinery** (one agent, Opus): the printer, the reader, the
   schema checker, `make openapi`, the stale-file check, the suite's
   frame, with a description of two routes (health, account) to prove
   each check can fail.
2. **The content** (one agent, Opus, after 1): the other routes, in the
   data file alone, each with its answers checked against the real app.
3. **The outside lint** (me, on the host).
4. **A closing review** (Opus, read-only, adversarial): the description
   against the guide and the source, route by route. Then the records:
   ADR-0016, the ledger, the constraints, `CHANGELOG.md`, a line in the
   guide and the README that point at the file.

## Not in this slice

- Serving the file from the server (`GET /openapi.yaml`).
- A generated client, or hosted API pages.
- Any change to a route. If the work finds the guide and the build
  apart, that is reported to the owner, not fixed here.

## Decided (the owner, 2026-12-06): each as the default

Each default below is the decision.

- **Q1. Where the file lives.** *Default:* `docs/openapi.yaml`.
- **Q2. The version of OpenAPI.** *Default:* 3.1.0. It can say "a string
  or null" plainly, which the API uses. 3.0.3 is read by more old tools
  and says it awkwardly.
- **Q3. Made from data, not written by hand** (the design above).
  *Default:* yes. The other way is a hand-written file with no check
  but the outside lint.
- **Q4. The source in `tests/openapi.sls`,** beside the request traces'.
  *Default:* yes. It is not server code, so not `src/`.
- **Q5. The guide wins.** *Default:* yes, as above.
- **Q6. The outside linter runs once, on the host, and is not a
  dependency.** *Default:* yes. In CI it would be a new dependency
  pulled from the network on every run, and needs its own decision.
- **Q7. How strict the schemas are.** *Default:* a request is described
  as the server judges it (an unknown member refused where the server
  refuses one). An answer is left open: the guide already says an item
  "may gain members later".
- **Q8. What the file says of itself.** *Default:* title "Techo API";
  version, the server's (`techo-version`); licence BSD-3-Clause; no
  contact address; one server, `http://127.0.0.1:8080`, marked as an
  example to replace.
- **Q9. Links to the guide** go to
  `https://github.com/Kiyomi-Computation-Systems/techo/blob/main/docs/api.md#…`
  (the repository is public). *Default:* yes. The suite checks each
  anchor exists in the guide.
- **Q10. The client's rules are linked, not restated.** *Default:* yes.
- **Q11. One decision record, ADR-0016.** *Default:* yes.
- **Q12. The client session reads the finished file** before the PR, as
  it read slices 11 and 12. *Default:* yes; its notes carry no authority.

## Not checked by anyone (as planned)

- That every tool takes the file: one linter, once.
- A status an operation can answer but the suite could not make happen
  (a `503`, a `504`): described from the source, listed by name in the
  build record.
- Prose in descriptions: read by the review, held by no test.

## Built (2026-12-06)

- **The file:** `docs/openapi.yaml`, about 5,200 lines: 33 operations, 87
  schemas, 25 parameters, 12 headers, 23 responses.
- **The data and its tools,** all in `tests/`: `openapi.sls` (the
  document), `openapi-yaml.sls` (the writer, and a reader of exactly what
  it writes), `openapi-check.sls` (the schema checker), `openapi-pattern.sls` (a
  pattern, matched).
  `scripts/openapi.sps` prints. `make openapi` writes the file;
  `make check-openapi` fails on a stale one, and CI runs it.
- **The suite,** `tests/test-openapi.sps`: 823 tests, about half a
  minute. 383 answer cases (every status every operation lists, made to
  happen on the real app; 127 are generated: each operation's 401, 500,
  503 and 504), 75 request-body rows, 58 query-parameter rows.
  `statuses-not-exercised` is empty.
- **Routes are asked of circuit,** not scanned.
  [circuit issue 60](https://github.com/Kiyomi-Computation-Systems/circuit/issues/60)
  was taken up the same day: `routes-table`. circuit's pin moved from
  `a39346c` to `45697ce` (one docs commit and that one). `(techo app)`
  exports `app-routes`, the list `make-app` hands the router; `make-app`
  behaves as before.
- **Two codes no operation lists:** `method_not_allowed` (the router's
  own) and `error` (the fallback for an odd status; the suite cannot make
  it).
- **No route answers 304.** `If-None-Match` on a `GET` is ignored.

### The patterns, compared with the source by hand

Each was compared twice, by the builder and by the reviewer. Since the
owner's word the same day, the suite reads them too (below, "Patterns
and parameters").

- **Exact:** a v7 id (`parse-node-id`), any UUID (`parse-id`), a request
  ID (`uuid-bytes`; the header also trims spaces), a link cursor, a key's
  secret, a content type, a Contact's map key and `countryCode`, the
  `parent` query.
- **Wider than the server:** `If-Match` and `ETag` (16 digits, so above
  2^53 too); a When (the shape, not real dates); the mark (the server
  refuses sixteen zeros with a `400`; found by the edge rows, the hand
  comparison had called it exact).
- **Removed as narrower:** the changes cursor (below, B1) and
  `format: email`.

### The outside lint (once, on the host)

Redocly CLI 2.87.0
(`redocly/cli@sha256:7c66f62d9416d49a348f50abfe573328a679ab725d5d64187bc8a0c61bc24f67`),
in a `techo-check-openapi-lint` container with no network.

- **The file is valid.**
- **Ten warnings were real and are fixed:** the node schema's branch for
  each kind did not require `kind`, so a value could fit two.
- **45 warnings are the linter's default:** it reads an open object as
  closed when it checks an example. With
  `allowAdditionalProperties: true` they are gone. Answers are open by
  Q7.
- **One is true to the server:** `GET /health` has no `4xx`.

### Faults watched

Task 1 planted 40, task 2 planted 24, and I planted nine of my own
(a wrong constant; a checker that ignores `const`; a member the server
never sends; a wrong length limit; a request schema left open; an
undescribed route added to the app; the table read without a login kit;
and the two for the review's tests, below). Each failed a named test and
was restored byte for byte.

### What the guide and the build disagree on (for the owner)

- **The Request IDs example** (`docs/api.md`, "Request IDs") sent a
  replace body with no `content_type`. The server answers `400`, as the
  guide's own replace section says. **Fixed here, on the owner's word.**
- **The Errors table** omitted `not_a_task`, `wrong_status`,
  `status_fixed` and `props_too_large`, which the guide uses elsewhere.
  **Added here, on the owner's word.**
- **`HEAD`** is answered on every `GET` route, by the router. The guide
  does not say so; the description leaves it out.
- **The guide's list of answers without a mark** did not name "a 400 for
  a bad query". The server sends none there. **Added here, on the
  owner's word (2026-12-07).**
- **`GET /health`** has no section in the guide.
- The guide's example cursor ends in a mark that is not its example
  `Techo-Mark`.

The other three are left as they are, on the owner's word: `HEAD`
stays unpromised, `/health` stays in the admin's guide, and the example
cursor stays.

## The closing review (2026-12-06, Opus, read-only)

It read the data whole, all 33 operations against the guide and the
handlers, and every limit and pattern against the source.

- **B1, fixed. The changes cursor was described as exactly 64 hex
  digits.** The server takes an older Techo's 48 and answers `410`, which
  the guide tells a client to act on, and the guide allows 255. A client
  that checks its parameters would never have sent it. Now opaque text,
  1 to 255. A test holds the three lengths. The suite had the 48-digit
  case and passed, because no request was checked against its parameter's
  schema.
- **S1, fixed. `format: email`** is narrower than the server, which takes
  letters outside ASCII in an account's email. Removed everywhere.
- **S2, fixed.** The `Techo-Mark` parameter's text gave only the rule for
  a write with a revision. It now gives the rule for a create, a link and
  a tag command too.
- **S3, fixed.** "Described is served" asked the router with no key, so a
  wrong path that a parameter route answers would pass. A second test
  now compares with circuit's table exactly.
- **S4, fixed.** A header's value was never checked against its schema.
  It is now.
- **Prose corrected** (N4 to N11): which 400s name a header; the login
  limit counts every try; a tag's removal keeps no copy; what `left`
  means; a kept copy's 404; no promise that a `503` did nothing; a
  replayed create is a `200`.
- **N15, fixed.** The example key was well formed and looked real. It is
  now the hex digits in order.
- **`make-app` behaves as before** (read, not run).

## Patterns and parameters (2026-12-06, on the owner's word)

Two of the gaps below were closed before the PR.

- **The checker reads `pattern`.** `tests/openapi-pattern.sls` turns a
  pattern into an SRFI 115 expression (chez-srfi has SRFI 115; no new
  dependency) and matches it. It reads the forms the 12 patterns use and
  raises on any other, so an unknown form fails a test. Every answer,
  header, example and body row now passes through the patterns. None
  disagreed with the app.
- **Request bodies have rows at each pattern's edges:** 21 rows for the
  content type, a Contact's map key, `countryCode`, a When and a
  parent's id. A planted narrower `content_type` pattern passed the
  suite before these rows: no accepted row used a capital or a space.
- **Every request a case sends is held to its operation's parameters.**
  The rig records each request. If the app did not answer `400`: each
  parameter sent fits its schema; each header and query name is a
  parameter; a `2xx` had every required one. This alone now fails on the
  review's B1.
- **Two cases send a header to show the app ignores it** (`If-None-Match`
  on a read; a mark, a request ID and `If-Match` on `normalise`). They
  are listed in `headers-sent-to-be-ignored`, and a stale entry fails.
- **Parameters have edge rows too:** 37 in `edge-params`, for the ids in
  a path, the three `after` cursors with a pattern, the `parent` query,
  `If-Match`, the request ID and the mark. Each row says whether the
  schema takes the value and what the app answers. Two rows record a
  schema wider than the app, which is allowed: an `If-Match` past 2^53,
  and a mark of sixteen zeros.
- **The checker reads `format`:** `uuid` as any UUID in either case,
  `uri` by the server's own judge (`uri-string?`, RFC 3986 with a
  scheme). Any other format is an error, as an unknown keyword is. No
  answer disagreed.
- **Faults watched:** 28 planted, each failed a named test. One did not
  at first (the `content_type` one above), which is why the edge rows
  exist.

## Not checked by anyone

- **What a generator does with a `format` is its own.** 3.1 calls it a
  hint. A tool's URI parser may be narrower than RFC 3986.
- **The matcher is not ECMA-262's.** The forms it reads mean the same in
  both.
- **Examples are not compared with real answers,** only with their
  schemas. Problem examples are compared with the real bodies.
- **A replay's case can pass on an answer that is no replay,** where the
  schema is "the answer, or a feed item". The header-coverage test is
  what catches it today.
- **The YAML was read by one outside tool, once.** The round trip uses
  this project's own reader.
- **Prose.** Read by one review.
- The echo on a `DELETE`'s replay-only `200` is always sent and is not
  marked required.
- `info.version` is the server's, `0.0.0` until a release.

## The client's read (2026-12-07, Q12)

The techo.el session read the file at `ef122af`, by reading and not by
running. Every request techo.el sends fits the file. It sent eight
notes on text that could mislead a client author. Its notes are not
decisions; the owner ruled.

- **Fixed in the description's prose:**
  - a `412` is told apart by code: `precondition_failed` is read, merge,
    write again; `restored` is sync first, do not merge yet;
  - a replace's `200` no longer reads as if a create's replay were the
    whole node;
  - `Techo-Mark`: an answer without it (an older Techo, a proxy) is not
    covered, not malformed;
  - a plain `not_found` on the request lookup and on `normalise` is a
    Techo from before the route;
  - the `Mark` parameter says to send none before the first answer, and
    the replace's text fits a create.
- **Closed request schemas stay** (Q7). The replace's text now warns
  that a later Techo takes more members and words, so a client must not
  check what it sends back against an older copy of the file.
- **The guide's `unavailable` row gains "Has `Retry-After`".** The server
  sends it on every `503` and the suite holds that; the guide had
  promised it for login only.
- **The mark's pattern and the guide's "16 hex digits" are both left.**
  A client copies a mark and never makes one.
- **Left, as already on record:** revision bounds that differ by place;
  a create with no `kind` fits the replace branch (the server tells them
  apart by header); `/health` lists no error.

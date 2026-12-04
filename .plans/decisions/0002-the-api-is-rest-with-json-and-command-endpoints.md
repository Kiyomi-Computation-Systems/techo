# 0002: The API is REST with JSON, and commands are POST sub-resources

Date: 2026-11-22
Status: accepted (owner, 2026-11-22, in the planning discussion)
Plan: [the outline](../outline.md) §5

## Context

- Writes must be checked against a version. HTTP already has `If-Match`, `ETag`, 412
  and 428. JSON-RPC would rebuild them inside its envelope.
- circuit gives a router, JSON middleware and handler tests, shaped around resources.
- Some operations are not create, read, update or delete: moving a node, changing a
  task's status, regenerating a key.

## Decision

1. **Resources over HTTP, JSON bodies**: nodes, revisions, links, tags, search,
   changes, API keys.
2. **A command is a `POST` to a sub-resource**, such as `POST /nodes/{id}/move`. Each
   command is one event of one state machine (ADR-0007).
3. **Every refusal uses one error format.**
4. **Every list is paged, with a cap** the server enforces.

## Consequences

- A client needs only an HTTP library. Emacs's own will do.
- The error format and the paging scheme are designed in the slice that first needs
  them, slice 4.

## Amendment, 2026-11-24: the error format, paging, times and the prefix

Status: accepted (owner, 2026-11-24, as slice 3's D7, D8, D9 and D15)
Plan: [slice 3](../2026-11-24-slice-3-accounts.md)

The record left the error format and the paging scheme to slice 4. Slice 3 has the
first refusals and the first list, so they are decided here.

1. **A refusal is RFC 9457 problem details,** sent as `application/problem+json`:
   `type`, `title`, `status`, `detail`, and one member of Techo's own, `code`.
   - `code` is a fixed word a client switches on. `detail` is for a person.
   - `type` is `about:blank`: a self-hosted server has no fixed address for a URI
     for each kind of error. Real ones can come later; a client that reads `code`
     will not notice.
   - One outer middleware puts every answer of 400 or more into the format. What the
     server refuses before any handler runs is not covered.
2. **A list is paged by `limit` and `after`.** `limit` defaults to 50 and is capped at
   100. `after` is the last id seen. The answer is `{"items": [...], "next": id or
   null}`.
3. **A time is whole milliseconds since 1970, UTC,** the number the database holds.
4. **Routes live under `/v1`.** `/health` does not.

**Consequences**

- A client compares and sorts times as numbers, and formats them itself.
- A later slice's list uses the same two parameters.

## Amendment, 2026-11-25: a list may page by a number

Status: accepted (owner, 2026-11-25, with slice 4's plan)
Plan: [slice 4](../2026-11-25-slice-4-nodes.md)

A node's revisions are listed newest first. Their `after` and `next` are revision
numbers, not ids, and the page starts below `after`. Every other rule of paging
holds. Three codes join the error format: `precondition_failed` (412),
`precondition_required` (428) and `kind_fixed` (409).

## Amendment, 2026-11-25: slice 4b's routes

Status: accepted (owner, 2026-11-25, as slice 4b's L3, L6 and L9)
Plan: [slice 4b](../2026-11-25-slice-4b-node-lifecycle.md)

- **Archive, unarchive, trash and untrash are `POST` commands** on the node.
  They answer the node without its body.
- **A purge is `DELETE` on the node,** with `If-Match`. It answers 204.
- **The nodes list shows active nodes,** or one other state with `?state=`.
- **One code more:** `wrong_state` (409), when the node's state does not allow
  the request.

## Amendment, 2026-11-26: slice 5a's routes

Status: accepted (owner, 2026-11-26, as slice 5a's T3, T7, T9 and T10)
Plan: [slice 5a](../2026-11-26-slice-5a-tree.md)

- **A move is `POST /v1/nodes/{id}/move`,** and a bulk move of a node's children
  `POST /v1/nodes/{id}/move-children`. Each takes `{"parent": id or null}`.
- **The nodes list takes `?parent=`,** an id or `null` for the top level.
- **Three codes more,** all 409: `invalid_parent`, `would_loop`, `has_children`.
- **A command is one event of a table, and may need facts beside the state:**
  a move's answer also takes what was found of the new parent.

## Amendment, 2026-11-26: slice 5b's routes

Status: accepted (owner, 2026-11-26, as slice 5b's K3 and K8)
Plan: [slice 5b](../2026-11-26-slice-5b-links.md)

- **A link is `PUT` and `DELETE /v1/nodes/{id}/links/{type}/{target}`,** with
  no request body and no precondition. The `PUT` answers 201 when it makes the
  link and 200 when it was there; the `DELETE` 204.
- **A node's links are `GET /v1/nodes/{id}/links`,** with `direction` (`out` or
  `in`) and `type`, paged. An item carries the node at the other end, without
  its body.
- **No new code.** A missing end, and a link that is not there, are 404.

## Amendment, 2026-11-27: slice 6's routes, and a When

Status: accepted (owner, 2026-11-27, as slice 6's P6, P7 and P11)
Plan: [slice 6](../2026-11-27-slice-6-kinds-and-props.md)

- **A Task's status changes by `POST /v1/nodes/{id}/done`, `/wontdo` and
  `/reopen`,** each with `If-Match`.
- **A When is the one exception to "a time is whole milliseconds".** A date
  or time the user sets in props is a string in one of three forms: a date
  `2026-12-01`, a local time `2026-12-01T15:00`, a moment
  `2026-12-01T20:00:00Z`. The server checks it, stores it as given, and never
  converts or compares it. A time the server sets stays milliseconds.
- **The forms are fixed:** a fourth would break a client that reads the three.
- **Four codes more:** `props_too_large` (413); `not_a_task`, `wrong_status`
  and `status_fixed` (409).

## Amendment, 2026-11-27: slice 7a's routes

Status: accepted (owner, 2026-11-27, as slice 7a's G6 and G8)
Plan: [slice 7a](../2026-11-27-slice-7a-tags.md)

1. **`GET /v1/nodes` takes `tag`,** up to ten times: the nodes that carry
   every tag named.
2. **`GET /v1/tags`** lists the account's tags in order, each with a count
   that stops at 1,000 ("1,000 or more"). It pages by `limit` and `after`,
   and `after` is the last tag seen.
3. **`POST /v1/tags/rename` and `POST /v1/tags/remove`** are commands on no
   one node. Each names its tag in the body, takes no `If-Match`, changes at
   most 500 nodes, and answers how many it changed and how many are left.
   The client repeats it until none is left.
4. **A tag in a query must be percent-encoded.** A `+` there is a space.

## Amendment, 2026-11-28: search

Status: accepted (owner, 2026-11-28, as slice 7b's R1, R6, R8, H2, H3 and H4)
Plan: [slice 7b](../2026-11-27-slice-7b-search.md)

1. **`GET /v1/search?q=`** takes the list's `state`, `kind`, `tag`, `parent`,
   `limit` and `after`, and answers `{"items": [...], "next": id or null}`.
   An item is the list's item and an `excerpt`.
2. **Its order is newest made first,** not by id. `after` is still the last
   item's id: the server reads that node's place from it, purged or not.
3. **The query is techo's own:** words, all required; `"a phrase"`;
   `prefix*`. SQLite's syntax never passes through, so no query is a syntax
   error.
4. **`q` is 1 to 256 characters and at most 10 terms,** with no U+0000. A
   prefix is at least 2 letters or digits, and a query has at most one, until
   slice 7c. Past any of these: 400.
5. **`q` is not folded.** A full-width query misses a tag.
6. **An excerpt** is plain text from the body, at most 24 words and 240
   characters, with no marks; `null` for a body over 64 KiB.

## Amendment, 2026-11-28: the excerpt, and a cap on words

Status: accepted (owner, 2026-11-28, as slice 7b's E1 and E2, after the build's review)
Plan: [slice 7b](../2026-11-27-slice-7b-search.md)

1. **An excerpt is the newest body's opening 240 characters,** always a
   string. This replaces point 6 of the amendment above. FTS5's `snippet`
   cost 5 s for one note of 65 KiB of one word, and nothing can interrupt a
   read yet.
2. **A query holds at most 16 words in all,** beside its 10 terms: a phrase
   is one term however long.

**Consequences**

- An excerpt does not show where the match is. One that does can come back
  in the same member once slice 7c can interrupt a read.

## Amendment, 2026-11-29: the excerpt shows the match

Status: accepted (owner, 2026-11-29, as slice 7c's D4, D5 and E1 to E4)
Plan: [slice 7c](../2026-11-28-slice-7c-interrupt.md)

1. **An excerpt is 240 characters of the newest body around its first
   match,** starting 80 before it, and moved back to fill 240 when the match
   is near the end. It is the body's own text, with no marks.
2. **It is the body's opening, as before,** when the body has no match, is
   over 16 KiB in bytes, or holds U+0001 (the mark that finds the match).
3. **It may start between a letter and its combining mark.**
4. **A query still has at most one prefix term.** "Until slice 7c" in the
   first amendment's point 4 is withdrawn: the limit has no end date.

**Consequences**

- A client cannot tell from the member whether it got a passage or an
  opening.
- An excerpt changes for every result whose body holds a match. Nothing else
  in the answer does.

## Amendment, 2026-11-29: the change feed

Status: accepted (owner, 2026-11-29, as slice 8's F1, F2, F5, F6 and E3)
Plan: [slice 8](../2026-11-29-slice-8-change-feed.md)

1. **`GET /v1/changes` pages the account's changes** by `after` and `limit`,
   and `GET /v1/changes/latest` answers the newest cursor and its `seq`.
2. **The feed's page names where to resume as `cursor`, never `null`,** not
   as `next`: an empty page gives `after` back. A loop that pages until
   `null` would not end. `after` is a cursor, not an id.
3. **A page carries `latest`, the newest `seq` alone.** A cursor there would
   invite a client to resume from it and skip rows.
4. **An expired cursor is `410`, code `cursor_expired`.** The client rebuilds.

## Amendment, 2026-12-01: a request ID

Status: accepted (owner, 2026-11-30 and 2026-12-01, as slice 10's J1 to J7 and K1 to K12)
Plan: [slice 10](../2026-11-30-slice-10-request-id.md)

The whole decision is [ADR-0014](0014-a-write-may-carry-a-request-id-and-is-replayed-not-repeated.md).
For the API:

1. **Thirteen routes take `Techo-Request-Id`,** a UUID in lower-case hex. A
   bad one, or two, is a `400` before any job. `move-children` and a tag's
   rename and removal refuse it, `400`. Every other route ignores it.
2. **Those routes echo it** on every answer to a request that carried a good
   one that the route itself makes. Not promised on a `401`; absent on a
   `500`, `503`, `504`, the router's own `404` and `405`, and the server's
   refusals before any handler (ADR-0014, point 8).
3. **A replay is `200` with `Techo-Replayed: true`,** no `ETag`, and the
   feed's item for the change.
4. **`GET /v1/requests/{id}`** answers the feed's item, or `404`
   `unknown_request`. A used ID on another request is `409`
   `request_id_reused`.
5. **The feed's item gains `request`.** An item may gain members: a client
   ignores one it does not know.
6. **A write's order of checks is promised:** `404`, `412`, `wrong_state`,
   `kind_fixed`, the props' refusals.

## Amendment, 2026-12-03: the restore mark

- **One more header, both ways: `Techo-Mark`,** 16 lower-case hex digits
  (ADR-0015). On answers it is the file's; on a write it is optional, and
  a bad one or two is a `400` `invalid_request` before any job.
- **One more code: `restored`, `412`.** A bare `412` is still
  `precondition_failed`.

## Amendment, 2026-12-04: a POST that asks and changes nothing

- **`POST /v1/tags/normalise` is no command.** It answers each sent tag's
  stored form, or `null`, and writes nothing (slice 12, issue 33). It is a
  `POST` only because it needs a body: a query string would turn a `+`
  into a space and bad UTF-8 into U+FFFD, for exactly the words it exists
  for, and would put them in a proxy's log.
- **Its answer is `{"stored": [...]}`,** in the order sent: not `tags`,
  which everywhere else is a sorted set, and not `items`, for it is no
  page: the request's 50 bound it.
- **It gives no reason for a refusal,** so the order of the fold's checks
  stays out of the API.
- **It ignores the headers a write judges** (`If-Match`,
  `Techo-Request-Id`, `Techo-Mark`) and shows no `Techo-Mark`: its answer
  reads nothing from the database.

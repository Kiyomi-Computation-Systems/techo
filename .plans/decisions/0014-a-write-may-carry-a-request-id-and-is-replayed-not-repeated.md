# 0014: A write may carry a request ID, and is replayed, not repeated

Date: 2026-11-30
Status: accepted (owner, 2026-11-30 and 2026-12-01, answering the slice 10
plan's J1 to J7 and K1 to K12)
Plan: [the slice 10 plan](../2026-11-30-slice-10-request-id.md)

## Context

- **A client whose answer is lost cannot learn whether its write landed.** A
  revision records what was written, not which request wrote it. ADR-0008
  called a `500` or no answer a "maybe" and left the client to send again
  and read a `412` as "the first try got through".
- **That reading loses data.** The client's reviews found five ways: a peer
  writes the same content; a state change, a move and a tag's rename keep
  no copy to compare; a `404` on a revision means two things; a create
  refused once can land later; a stored form the client cannot predict.
- **The server is built for the fix.** One writer runs each write as one
  transaction (ADR-0008, ADR-0013). Each write makes a change row in that
  transaction, and no change row is deleted (ADR-0004).

## Decision

1. **A write may carry `Techo-Request-Id`,** a UUID in lower-case hex, any
   version. Optional: without one a write is as before.
2. **The ID is kept on the change row the write made,** in the same
   transaction, unique in the account, for ever. A purge keeps it.
3. **The same ID again is replayed, not repeated.** The server looks the ID
   up in the write's own job, before it reads the node: so before the
   `412`, the `404` and every `409`.
   - On the change this request would have made: nothing changes, and the
     answer is that change.
   - On another change: `409`, `request_id_reused`.
4. **"The same request" is judged on what the row holds:** the node, the
   operation, the `If-Match` (the row's revision less one; a create's row
   is revision 1), and a link's type and target. A link's revision is not
   compared. The body, a move's parent and a restore's source are not
   judged.
5. **A replay answers `200`, `Techo-Replayed: true`, no `ETag`, and the
   feed's item for the change:** its revision is the one the request
   produced; its node is the node as it is now, or `null` once purged.
   A replay is a write job that changes no node: it moves the asking
   key's `last_used` when that is due, and nothing else.
6. **A refusal is not remembered,** and neither is a write that changed
   nothing: an ID is kept only on a change.
7. **Thirteen routes take it:** a node's `PUT` and `DELETE`, the four state
   changes, a Task's three commands, a move, a restore, and a link's `PUT`
   and `DELETE`. `move-children` and a tag's rename and removal refuse it,
   `400`: one call makes many change rows. Every other route ignores it.
8. **The echo is the promise.** Every answer of a route that takes the
   header, to a request that carried a good one, carries it back, but a
   `401`, a `500`, a `503` and a `504`: they are made outside the route,
   and none of them is final. Nor has it an answer no route made: the
   router's own `404` and `405`, and the server's refusal of a request it
   could not read. A client
   takes no refusal as final without it, a `412` and a node's `404`
   alike: a server before this record ignores the header. An answer that
   applied, or a replay, is true on any server.
9. **`GET /v1/requests/{id}` asks without writing:** the feed's item, or a
   `404` with a code of its own, `unknown_request`, which says "not so
   far". It takes no header and has no echo: its own answer is the
   promise. The answers it makes (`200`, `400`, `401`, `404`) and a replay
   carry `Cache-Control: no-store`; a `500`, `503`, `504` or `405`, made
   outside the route, does not.
10. **The feed's item carries `request`,** the ID or `null`. The row's
    digest covers the ID where there is one, so no cursor made before
    expires.
11. **The ID is put on the row by an `UPDATE` of the row the job just
    made,** by one wrapper around a write's work. It is the only `UPDATE`
    on `changes`. A route that takes the header writes at most one change
    row, on the node its path names (a link's: its source).
12. **The request's life is a table,** `unused` and `used`
    ([machines/request.md](../machines/request.md)), asked before every
    other (ADR-0007, amended).
13. **The protocol is verified in four layers:** a model of a client, a
    peer, copies in flight and lost answers, explored whole, whose server
    steps are the real pure functions and whose client follows the guide's
    rules to the letter; the model's traces replayed on the real routes; a
    simulated client at random; and two copies truly at once. The model
    carries wrong variants it must break.
14. **No TLA+ for now.** The project's explorer searches the real step
    functions; a specification would be a second copy to keep true, and
    TLC a new dependency.

## Consequences

- **A client's recovery is one rule:** send it again with the same ID. It
  applies now or is replayed, never both, after a `500`, a `504` or no
  answer alike.
- **A `412` with an ID and its echo is a real conflict,** when the
  `If-Match` named a revision the server has answered.
- **Most refusals are not final:** a copy in flight can land later. An
  applied answer or a replay is the truth whenever it arrives.
- **A client that gives a request up must settle its ID before it merges
  on that node** (the plan's rule 9): the head read, or an echoed `412` to
  a create, first; then the lookup. Without it a late copy of the given-up
  request is merged in twice. The model found it; no server change mends
  it.
- **Links are not fenced:** a link write that changed nothing keeps no ID,
  and a late copy can undo a later one.
- **A restore from a backup takes the IDs back with it.** A final answer is
  final on one lineage.
- **A server before this record stored no ID.** A final answer is final
  only for a request all of whose copies went to a server of this record.
  A client keeps a durable flag, set by an echo or by the lookup's own
  answer and cleared by a route's answer without the echo; a request with
  a copy sent while the flag was not set is never final but by an applied
  answer or a replay. The lookup of a fresh ID is the probe. The model
  found the flaw with an `upgrade` step and holds the rule. It happens
  once per database: an older build does not serve a migrated file.
- **A write's order of checks is promised:** `404`, then `412`, then
  `wrong_state`, `kind_fixed`, the props' refusals. That a later build
  refuses what an earlier one refused is not.
- **A link the old build made can be made again by the new one,** if it
  was removed between: a link has no precondition.
- **An ID costs about 60 bytes,** as much again as its change row, and a
  third of a millisecond a write (the plan's review, measured).
- **Not covered:** a key's regenerate and revoke, and login. They make no
  change row.

## Amendment, 2026-12-03: the request ID and the restore mark

- **The ID is judged before the mark** (ADR-0015): a replay, and
  `request_id_reused`, stand whatever mark a copy sends.
- **A write refused as `restored` keeps no ID,** as every refusal; its
  answer carries the echo.
- **The mark is no part of what makes two sends one request.**
- **A client's rule 3 narrows:** a refusal, and every other answer,
  settles a request only when it shows the mark the request is now sent
  with.

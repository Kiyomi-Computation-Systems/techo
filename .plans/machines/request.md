# The request machine

Generated from the table in `src/techo/request-id.sls`. Do not edit.
Regenerate with `scripts/guix-env make machines`; a test fails when this file differs.

A request ID's life, in one account. It starts `unused` and has no end, on
purpose: no change row is deleted, so an ID is kept for ever and outlives its
node.

A write that carries an ID asks this table first, in its own job, after the
key and before the node is read: so before the 412, the 404 and every 409.
`request-command` looks the ID up among the account's change rows. None found,
the ID is `unused`, and the mark the write sent is judged (slice 11):
`mark-absent` for none, `mark-same` for the file's own, `mark-other` for any
other. A write with no ID is judged the same way, by `mark-command`, as one
whose ID is unused. `apply` runs the write's work, and `request-made` names
the event by the change rows the work made, `changed` for one and `unchanged`
for none.
More is an assertion violation: a route that takes the header makes at most
one change row, on the node its path names. Found, the ID is `used`, and
`same-request?` names the event: `same` when the row is the change this
request would have made, else `other`.

`stamp` puts the ID on the work's one change row, in the same transaction.
`nothing` keeps no trace: a refusal, and a link's `PUT` that found the link
there, are not remembered. `refuse-restored` is the 412 `restored`: the write
believes in another history of the file, so nothing is written and no ID is
kept. `replay` changes nothing and answers the feed's item for the ID's
change. `refuse-reused` is the 409 `request_id_reused`. A used ID is never
judged by its mark: a copy of a write that landed is replayed whatever mark
it sends.
The node's, the Task's and the link's tables are asked only after `apply`.

```mermaid
stateDiagram-v2
    unused --> unused: mark-absent, mark-same, mark-other, unchanged
    unused --> used: changed
    used --> used: same, other
```

## The command each cell names

| State | mark-absent | mark-same | mark-other | changed | unchanged | same | other |
|---|---|---|---|---|---|---|---|
| unused | apply | apply | refuse-restored | -> used, stamp | nothing | cannot happen | cannot happen |
| used | cannot happen | cannot happen | cannot happen | cannot happen | cannot happen | replay | refuse-reused |

## Why a cell cannot happen

| State | On | Why |
|---|---|---|
| unused | same | an unused ID is on no change row, so the lookup finds none to judge |
| unused | other | an unused ID is on no change row, so the lookup finds none to judge |
| used | mark-absent | a used ID is judged by its change row, never by the mark: a replay, or request_id_reused, whatever mark it sends |
| used | mark-same | a used ID is judged by its change row, never by the mark: a replay, or request_id_reused, whatever mark it sends |
| used | mark-other | a used ID is judged by its change row, never by the mark: a replay, or request_id_reused, whatever mark it sends |
| used | changed | a used ID is found before the node is read, so the work never runs |
| used | unchanged | a used ID is found before the node is read, so the work never runs |

## The same request

`same-request?` judges the row that holds the ID on what it holds: the same
node (a link's source), the op below, and the revision below. A link's type
and target must be the same too, and its revision is not compared: a link has
no precondition, and its row is at the source's revision as the job read it.
Not judged: the body, a move's new parent, the revision a restore copies.

| Operation | Precondition | Op | The row's revision |
|---|---|---|---|
| put | `If-None-Match: *` | `create` | 1 |
| put | `If-Match: n` | `update` | n + 1 |
| purge | `If-Match: n` | `purge` | n + 1 |
| archive | `If-Match: n` | `archive` | n + 1 |
| unarchive | `If-Match: n` | `unarchive` | n + 1 |
| trash | `If-Match: n` | `trash` | n + 1 |
| untrash | `If-Match: n` | `untrash` | n + 1 |
| done | `If-Match: n` | `done` | n + 1 |
| wontdo | `If-Match: n` | `wontdo` | n + 1 |
| reopen | `If-Match: n` | `reopen` | n + 1 |
| move | `If-Match: n` | `move` | n + 1 |
| restore | `If-Match: n` | `restore` | n + 1 |
| link | none | `link` | not compared |
| unlink | none | `unlink` | not compared |

# The request machine

Generated from the table in `src/techo/request-id.sls`. Do not edit.
Regenerate with `scripts/guix-env make machines`; a test fails when this file differs.

A request ID's life, in one account. It starts `unused` and has no end, on
purpose: no change row is deleted, so an ID is kept for ever and outlives its
node.

A write that carries an ID asks this table first, in its own job, after the
key and before the node is read: so before the 412, the 404 and every 409.
`request-command` looks the ID up among the account's change rows. None found,
the ID is `unused`: the write's work runs, and `request-made` names the event
by the change rows the work made, `changed` for one and `unchanged` for none.
More is an assertion violation: a route that takes the header makes at most
one change row, on the node its path names. Found, the ID is `used`, and
`same-request?` names the event: `same` when the row is the change this
request would have made, else `other`.

`stamp` puts the ID on the work's one change row, in the same transaction.
`nothing` keeps no trace: a refusal, and a link's `PUT` that found the link
there, are not remembered. `replay` changes nothing and answers the feed's
item for the ID's change. `refuse-reused` is the 409 `request_id_reused`.
The node's, the Task's and the link's tables are asked only after `apply`.

```mermaid
stateDiagram-v2
    unused --> used: changed
    unused --> unused: unchanged
    used --> used: same, other
```

## The command each cell names

| State | changed | unchanged | same | other |
|---|---|---|---|---|
| unused | -> used, stamp | nothing | cannot happen | cannot happen |
| used | cannot happen | cannot happen | replay | refuse-reused |

## Why a cell cannot happen

| State | On | Why |
|---|---|---|
| unused | same | an unused ID is on no change row, so the lookup finds none to judge |
| unused | other | an unused ID is on no change row, so the lookup finds none to judge |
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

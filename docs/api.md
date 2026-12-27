# The API

Every route is under `/v1`, speaks JSON, and needs an API key, except
`POST /v1/login`, which is how you get one. `GET /health` needs none.

An account is made at the command line, not over the API: see
[Make an account](running.md#make-an-account).

For tools there is [`openapi.yaml`](openapi.yaml), an OpenAPI 3.1
description of every route. This guide is the contract: it says how a
client should behave, which that file cannot.

The first release is the oldest Techo this guide describes. Nothing here
covers a build from before it. Until the first release, this guide
describes `main`.

## Log in

An email and a password make a new API key.

```sh
curl -H 'Content-Type: application/json' \
  -d '{"email":"ada@example.com","password":"correct horse battery","name":"laptop"}' \
  http://127.0.0.1:8080/v1/login
```

```json
{"id":"0193a5c0-8000-7000-8000-000000000001","name":"laptop","created":1795515226123,"last_used":null,"revoked":null,"key":"techo_9f2c…"}
```

- It answers `201`, with `Cache-Control: no-store`.
- `name` is the key's name, 1 to 64 characters. It is needed.
- The email's ASCII letters are not case sensitive. The password is, all of it.
- **The key is shown once.** Keep it. Log in again for another.
- Every login makes a new key. Send it as the [Bearer key](#authenticate) below.
- **If a login's answer never arrives, a key may have been made.** It counts
  toward the 100, and [`GET /v1/keys`](#get-v1keys) lists it under its `name`.

What can go wrong:

| Status | `code` | When |
|---|---|---|
| 400 | `invalid_json` | The body is not JSON. |
| 400 | `invalid_request` | Not an object; a field missing, given twice, or unknown; a value that is not text; a bad email or key name; a password over 1,024 bytes. |
| 401 | `invalid_credentials` | The email or the password is wrong. |
| 409 | `too_many_keys` | The password was right, but the account has 100 active keys. |
| 413 | `payload_too_large` | The body is over 16 KiB. |
| 415 | `unsupported_media_type` | `Content-Type` is not `application/json`. |
| 429 | `rate_limited` | Too many tries. `Retry-After` says how many seconds to wait. |
| 503 | `unavailable` | Busy: too many logins at once, or the server is short of memory. `Retry-After: 5`. |

**A wrong email and a wrong password get the same answer** on purpose: the same
status, body and headers. So nobody can use login to find out which emails have
accounts. Do not try to tell them apart.

**The limit:** 5 wrong tries for one email, and 20 tries from one address, in 15
minutes. The next try is a `429`, and `Retry-After` is a whole number of seconds,
at most `900`, until the window ends. A good login clears the email's count.
[Login limits](running.md#login-limits) says more.

**The 100-key cap:** an account may have 100 active keys. At the cap, a login with
the right password is a `409`. Revoke a key you do not use
(`POST /v1/keys/{id}/revoke`, with a key you still have), then log in again. With
no working key, `techo user password` revokes them all (see
[Make an account](running.md#make-an-account)).

## Authenticate

Send the key in a header:

```sh
curl -H 'Authorization: Bearer techo_0123…' http://127.0.0.1:8080/v1/account
```

- A key is `techo_` and 64 lowercase hex digits: 70 characters.
- It is **shown once**, when it is made. Techo keeps only a hash of it, so a lost
  key cannot be looked up. Regenerate it while it still works.
- No header, a key in the wrong shape, an unknown key and a revoked key all get
  the same `401`. Every `401` has `WWW-Authenticate: Bearer`, a login's too.
- **A key that gets a `401` does not work again,** unless the database is
  restored from a backup made before the key was revoked.

## The routes

### `GET /v1/account`

Who the key belongs to.

```sh
curl -H "Authorization: Bearer $KEY" http://127.0.0.1:8080/v1/account
```

```json
{"id":"0193a5c0-7b1e-7000-8000-0123456789ab","username":"ada","email":"ada@example.com","created":1795515226123}
```

**An account's `id` never changes.** A restore from a backup keeps it, and so
does moving the server to another address. One exception: an account made
after the backup is gone with the restore, and made again it has a new `id`.

### `GET /v1/keys`

The account's keys, in id order. Never a secret. **Revoked keys stay in the
list,** with `revoked` set.

```sh
curl -H "Authorization: Bearer $KEY" 'http://127.0.0.1:8080/v1/keys?limit=2'
```

```json
{"items":[
  {"id":"0193a5c0-8000-7000-8000-000000000001","name":"laptop","created":1795515226123,"last_used":1795601626123,"revoked":null},
  {"id":"0193a5c0-8000-7000-8000-000000000002","name":"phone","created":1795515300000,"last_used":null,"revoked":null}],
 "next":"0193a5c0-8000-7000-8000-000000000002"}
```

### `POST /v1/keys/{id}/revoke`

Stops a key from working. It takes no body. It answers the key, with `revoked` set.
Revoking a key twice is fine: it answers the same. But a key that revoked *itself*
no longer works, so its second try is a `401`.

```sh
curl -X POST -H "Authorization: Bearer $KEY" \
  http://127.0.0.1:8080/v1/keys/0193a5c0-8000-7000-8000-000000000002/revoke
```

```json
{"id":"0193a5c0-8000-7000-8000-000000000002","name":"phone","created":1795515300000,"last_used":null,"revoked":1795602000000}
```

### `POST /v1/keys/{id}/regenerate`

Swaps a key's secret for a new one. The old secret stops working at once. It takes no
body. It answers the key and `key`, the new secret: **the only time you see it.** The
answer has `Cache-Control: no-store`.

**If the answer never arrives** (a timeout, a dropped connection), the old secret may
already be dead and the new one lost. Try the old secret once. If it gets a `401`,
that key is gone: revoke it from another key.

```sh
curl -X POST -H "Authorization: Bearer $KEY" \
  http://127.0.0.1:8080/v1/keys/0193a5c0-8000-7000-8000-000000000001/regenerate
```

```json
{"id":"0193a5c0-8000-7000-8000-000000000001","name":"laptop","created":1795515226123,"last_used":1795601626123,"revoked":null,"key":"techo_9f2c…"}
```

## Nodes

A node is one note: a title, a body of text, and what kind of note it is. Every
write is checked against the node's revision, and every change of its content is kept until the
node is deleted. A [rename or removal of a tag](#rename-or-remove-a-tag) is an exception to both: it
takes no `If-Match` and keeps no copy.

```json
{"id":"0193a5c0-9000-7000-8000-000000000001","kind":"note","state":"active",
 "parent":null,"title":"Shopping","body":"* apples\n* pears","content_type":"text/org","props":{},
 "tags":["errands"],"revision":1,"created":1795515226123,"updated":1795515226123}
```

| Field | What it is |
|---|---|
| `id` | A UUID of **version 7**, which you make. Anything else is a `400`. Upper case and lower case are the same node wherever an id is sent: in a path, as a `parent`, as a link's target. Techo answers in lower case. |
| `kind` | `project`, `journal`, `note`, `task` or `contact`. Set when the node is made; it never changes. |
| `state` | `active`, `archived` or `trashed`. See [putting a node away](#putting-a-node-away). You never send it. |
| `parent` | The id of the Project or Journal it is in, or `null` at the top level. See [folders](#folders). You may give it when you make the node, and never in a replace. |
| `title` | Up to 1,000 characters (code points). May be empty. Kept as sent: line breaks and spaces at either end stay, and nothing is normalised. |
| `body` | Text, up to 1 MiB (1,048,576 bytes of UTF-8). May be empty. Kept as sent, character for character: `\r\n`, a lone `\r`, and a final newline or none all stay. Techo never reads it. |
| `content_type` | What the body is, such as `text/org`: 1 to 255 printable ASCII characters (a space is fine, a tab is not) with a `/`. Techo stores it character for character and does nothing with it: a parameter (`text/org; charset=utf-8`) is kept as part of the string. Clients agree on [how to write and read it](#a-link-written-in-a-body). |
| `props` | What is particular to the kind: a Task's status, a Contact's details. See [props](#props-by-kind). 4,096 bytes at most. |
| `tags` | Short labels, at most 50: a list, sorted, `[]` for none. Techo stores each in one form. See [tags](#tags). |
| `revision` | 1 when made, one more after every write, every change of state, every move, every Task command, and every rename or removal of a tag it carries. |
| `created`, `updated` | [Times](#times). `updated` changes only when `revision` does. |

Neither the title nor the body may hold the character U+0000.

**"Kept as sent" is a promise about the server.** Another client may store a
value in a form that cannot hold all of it, such as a title without spaces
at its ends or a body that ends in a newline, and send that form with its
next change. Do not rely on another client to keep your exact bytes.

### The revision is the ETag

- An answer that is one node (a read, or a write's `200` or `201`) has
  `ETag: "7"`, the revision in quotes. A list, a search, a feed item and a
  [replay](#request-ids) have none.
- **A write must say what it expects**, in a header:
  - `If-None-Match: *` to make a node: "only if this id is not used yet".
  - `If-Match: "7"` to change one: "only if it is still at revision 7".
- A write with neither is a `428`. A write that expected wrong is a `412`, and
  nothing is changed.
- **After a `412` `precondition_failed`, read the node**, merge your change
  into what you get, from the revision you expected, and write again with its
  revision. Techo never merges. The read shows a revision past the one you
  sent, or a `404`. One at or below it means the database was restored: see
  [the restore mark](#the-restore-mark).
- **A `412` `restored` is different:** sync first, and do not merge yet. See
  [the restore mark](#what-a-client-does).
- **Build `If-Match` from the JSON's `revision`,** not by copying the `ETag`
  header: a proxy in between may change the header's text.
- `If-Match` is one revision in quotes and nothing else. `*`, a list, and a weak
  tag (`W/"7"`) are a `400`.
- A revision is true only until the database is restored from a backup:
  send [the restore mark](#the-restore-mark) with it.

### `PUT /v1/nodes/{id}`: make a node

```sh
curl -X PUT -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -H 'If-None-Match: *' \
  -d '{"kind":"note","title":"Shopping","body":"* apples","content_type":"text/org"}' \
  http://127.0.0.1:8080/v1/nodes/0193a5c0-9000-7000-8000-000000000001
```

It answers `201`, the node, `ETag: "1"`, and `Location`.

A create needs `kind`, `title`, `body` and `content_type`. `title` and `body`
may be `""`. Leaving one out is a `400`.

Add `"parent":"<id>"` to make it inside a Project or a Journal. See
[folders](#folders).

**If the answer never arrives,** send it again with the same
[request ID](#request-ids): it is applied or replayed, never both. Without
one, a `412` then means the first try may have got through, or someone
else's write did: read the node.

### `PUT /v1/nodes/{id}`: replace a node's content

The same route with `If-Match`. Send the whole content: `title`, `body` and
`content_type`. Leaving one out is a `400`. It answers `200`, the node, and the new `ETag`.
The `content_type` may differ from the one stored: a replace can change it.

```sh
curl -X PUT -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -H 'If-Match: "1"' \
  -d '{"title":"Shopping","body":"* apples\n* pears","content_type":"text/org"}' \
  http://127.0.0.1:8080/v1/nodes/0193a5c0-9000-7000-8000-000000000001
```

- `kind` may be left out. Given, it must be the node's own, or it is a `409`.
- `props` may be left out, and the node's are then kept. Send `{}` to clear
  them. See [props](#props-by-kind).
- `tags` may be left out, and the node's are then kept. Send `[]` to clear
  them. See [tags](#tags).
- Send only the six content fields. Anything else is a `400` in a request:
  `id`, `revision` and the times, and `parent` and `state` too.
- The same content sent twice makes two revisions.

### `GET /v1/nodes/{id}`

The whole node, `body` included, with its `ETag`. An archived or trashed node answers `200` too.

### `GET /v1/nodes`

Your **active** nodes, in id order, **without their bodies**. [Paged](#paging).

- `?state=archived` or `?state=trashed` lists those instead. One state a call.
- `?state=active` is the default. Any other value is a `400`.
- `?parent=<id>` lists one node's children, and `?parent=null` the top level.
  A `parent` that is no node of yours, or is deleted, is a `404`, not an
  empty page.
  Without it the list is flat: every node, wherever it is. See
  [folders](#folders).
- `?tag=work` lists the nodes that carry a tag, and `&tag=` again those that
  carry every one. See [tags](#tags).
- To find nodes by their words, [search](#search).

### `GET /v1/nodes/{id}/revisions`

Every copy of the node's content Techo kept, newest first, without bodies:
`revision`, `title`, `content_type`, `props`, `created`. A write, a restore
and a Task command each keep one. [Paged](#paging), but `after` and `next` are
revision numbers here.

**The numbers can skip.** A change of state, a move, and a rename or removal
of a tag each take a revision number and keep no copy. A node at revision 2
that is archived is at revision 3 and still lists 2, 1. Write it again and it
lists 4, 2, 1. Revision 3 is a `404`.

### `GET /v1/nodes/{id}/revisions/{n}`

One old revision, whole, with its `body` and its `tags`.

A `404` is a revision that kept no copy, or a node that is gone: read the node
to tell which.

### `POST /v1/nodes/{id}/revisions/{n}/restore`

Makes a **new** revision with revision `n`'s title, body, content type, props
and tags. Nothing old is changed. A Task keeps its present `status` and `closed`: see
[a Task](#a-task). It needs `If-Match`, takes no body, and answers `200`,
the node, and the new `ETag`.

```sh
curl -X POST -H "Authorization: Bearer $KEY" -H 'If-Match: "2"' \
  http://127.0.0.1:8080/v1/nodes/0193a5c0-9000-7000-8000-000000000001/revisions/1/restore
```

### Putting a node away

A node is `active`, `archived` or `trashed`.

| Route | From | To |
|---|---|---|
| `POST /v1/nodes/{id}/archive` | active | archived |
| `POST /v1/nodes/{id}/unarchive` | archived | active |
| `POST /v1/nodes/{id}/trash` | active or archived | trashed |
| `POST /v1/nodes/{id}/untrash` | trashed | active |
| `DELETE /v1/nodes/{id}` | trashed | gone, for good |

```sh
curl -X POST -H "Authorization: Bearer $KEY" -H 'If-Match: "3"' \
  http://127.0.0.1:8080/v1/nodes/0193a5c0-9000-7000-8000-000000000001/trash
```

- **All five need `If-Match`** and take no body.
- The four `POST`s answer `200`, the node **without its body**, and the new
  `ETag`. The revision goes up by one, so your next write needs the new one.
  `updated` changes too.
- Any other move is a `409` `wrong_state`: archiving a trashed node, deleting one
  that is not trashed.
- **An archived node is an ordinary node** that the default list leaves out. You
  can still read and write it, and it stays archived. It can be moved, and an
  archived folder can be a parent: archiving changes neither.
- **A trashed node cannot be written.** A replace, a restore or a move is a
  `409` `wrong_state`. Untrash
  it first. Untrash always gives an active node, even if it was archived before.
- If your revision is stale you get the `412` first. Read the node: its `state`
  tells you the rest.

**`DELETE` removes the node and every revision of it.** It answers `204` with
no body; a [replay](#request-ids) is a `200`. It cannot be undone.

- Afterwards every route answers `404` for that id, and making a node with it
  is a `412`, for everyone. Use a new id.
- A node with a very large history takes a moment to delete: about half a
  second for 200 MiB. Other writes wait meanwhile.
- It does not reach your backups. Its times, and the fact that it existed, stay
  in the database.
- It is gone from [search](#search) at once.
- [The feed](#changes) keeps its earlier changes, each with `node: null`: its
  id, its times and what kind of change each was. No title or text.
- The text is wiped from the database file at once, but for the search
  index: its words can stay there until `techo search rebuild` runs with the
  server stopped (see [the search index](running.md#the-search-index)). A
  copy can stay in the `-wal` file beside it until the next write.

**If an answer never arrives,** send it again with the same
[request ID](#request-ids). Without one: for the four `POST`s a `412` then
means the first try may have got through, read the node; for the `DELETE` a
`404` means it is done.

### Folders

A **Project** or a **Journal** can hold other nodes. Nothing else can.

| Parent | May hold |
|---|---|
| Project | any kind, other Projects too |
| Journal | Notes only |
| Note, Task, Contact | nothing |

A node has one parent, or none: then it is at the top level. Its `parent` field
says which. Techo keeps no order among a parent's children. Sort them yourself.

**Make a node in a folder** by giving `parent` when you make it.

**Move a node:**

```sh
curl -X POST -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -H 'If-Match: "3"' -d '{"parent":"0193a5c0-9000-7000-8000-000000000002"}' \
  http://127.0.0.1:8080/v1/nodes/0193a5c0-9000-7000-8000-000000000001/move
```

- The body is exactly `{"parent": "<id>"}`, or `{"parent": null}` for the top
  level.
- The body may be 16 KiB at most.
- It answers `200`, the node without its body, and the new `ETag`. The revision
  goes up by one, as for any change, even when the parent is the one it had.
- A move changes the node's parent, its revision and `updated`, and nothing
  else.
- A move keeps no copy in the node's revisions. **Restoring an old revision does
  not move a node back.** Move it back yourself.
- **If the answer never arrives,** send it again with the same
  [request ID](#request-ids). Without one, a `412` then means the first try
  may have got through: read the node.

**List a folder:** `GET /v1/nodes?parent=<id>`. It shows active children. Ask
again with `?state=archived` and `?state=trashed` to see them all.

**What a parent must be,** or the answer is a `409` `invalid_parent`:

- a Project or Journal of yours that may hold this kind;
- not in the trash;
- not too deep: a parent may have at most 63 folders above it.

A parent that is someone else's gets the same answer as one that does not
exist.

**A folder 64 levels down can hold nothing.** Moving a whole folder under a deep
one can push what is inside it further down than that. Those nodes are fine,
but nothing can be made in them or moved into them. The answer does not say
which reason applied: count the parents above it if you need to know.

**A node cannot go inside itself,** or inside anything under it. That is a `409`
`would_loop`. (More than 64 levels under it, the answer is `invalid_parent`
instead: too deep is found first.) `would_loop` is answered only when the new
parent is there and not in the trash: a trashed folder under the node is an
`invalid_parent`.

#### Trashing a folder does not trash what is in it

**Trash and archive change that one node only.** Everything inside it, at every
level, keeps its own state.

What that means for a client:

- The nodes inside still show in the flat list, and under `?parent=<id>`. They
  are `active`, so they are **not** in `?state=trashed`.
- A client that walks down from the top level never reaches them: the default
  list leaves the trashed folder out. So they are in no view you get by
  walking.
- **If you show a flat list, hide every node that has a trashed folder anywhere
  above it.** Follow `parent` upward to find out. Techo does not do this for
  you.
- Untrashing the folder brings everything back as it was, because nothing
  inside was changed.
- You may trash the nodes inside as well, one by one. Then untrashing the
  folder does not untrash them: each is its own node.

What Techo checks, and what it does not:

- Nothing can be made **directly** in a trashed folder or moved directly into
  it, and a trashed node cannot be moved. Untrash it first. Things can be moved
  **out**: `move-children` takes a trashed folder, and moves out its children
  that are not in the trash and that the new parent can hold.
- Only the folder you name is looked at. A folder that is active but sits
  inside a trashed one still takes new nodes.

#### Deleting a folder

`DELETE` is refused with a `409` `has_children` while the node holds anything,
in any state. Empty it first:

```sh
curl -X POST -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -H 'If-Match: "5"' -d '{"parent":null}' \
  http://127.0.0.1:8080/v1/nodes/0193a5c0-9000-7000-8000-000000000002/move-children
```

`move-children` moves a node's children to another parent in one go.

- `If-Match` is the **folder's** revision, which does not change.
- It answers `{"moved": 12, "left": 3}`, with no `ETag`.
- It moves at most 1,000 a call. **Call it until `moved` is `0`.**
- `left` counts what is still inside. Once `moved` is `0`, those are trashed, or
  of a kind the new parent cannot hold. Deal with each: untrash it and move it,
  move it somewhere that can hold it, or delete it. A trashed folder among them
  must be emptied itself before it can be deleted.
- **Sending it twice is safe.** The second call moves whatever is inside by
  then, which may include a node someone moved in meanwhile.
- **Each child it moves gets a new revision,** without being asked for its old
  one. No content is lost, but a write you had ready for one of them will get a
  `412`: read it again.
- [The feed](#changes) shows one `move` item for each child it moved, and
  none for the folder.
- The new parent cannot be the folder itself or anything inside it
  (`would_loop`), nor a node that is missing, in the trash, or that holds no
  children (`invalid_parent`, not a `404`: the `404` is for the folder you
  name).

There is no way yet to delete a folder and everything in it in one request.

### Links

A link says one node points at another. A node can have any number, to nodes in
any folder. **Techo never reads a body, so it finds no links itself:** you make
each one.

| Type | Means |
|---|---|
| `mentions` | this node names that one |
| `related` | the two belong together. It still has a direction: to see all of a node's, list both `out` and `in`, or make it both ways |
| `blocks` | this one must be done before that one |

Techo treats the three alike. The type only lets you ask for one sort.

**Make a link** from the first node to the second:

```sh
curl -X PUT -H "Authorization: Bearer $KEY" \
  http://127.0.0.1:8080/v1/nodes/0193a5c0-9000-7000-8000-000000000001/links/mentions/0193a5c0-9000-7000-8000-000000000002
```

```json
{"source":"0193a5c0-9000-7000-8000-000000000001","type":"mentions",
 "target":"0193a5c0-9000-7000-8000-000000000002","created":1795515226123}
```

- No body and no `If-Match`. Sending `If-Match` is a `400`: it would guard
  nothing.
- `201` when the link is made. `200` when it was already there, with the time
  it was first made. **So sending it twice is safe.**
- A link has a direction. From B to A is another link, and so is the same pair
  with another type.
- A node cannot link to itself: `400`.
- **A `404` comes before any `409`:** when either end is no node of yours. And
  a link that is already there answers `200` even if an end is now in the
  trash.
- **Neither node's revision changes,** and neither `ETag`. A link is no part of
  a node's history: restoring an old revision brings back no old links.

**Remove it** with `DELETE` on the same path. It answers `204`. A `404` means
there is no such link, or no such node of yours: the two look the same. After an answer that never arrived, a `404` on the
second try says the link is not there now. It settles the request only as
[request IDs](#what-you-may-rely-on), rule 3, says.

**List a node's links:** `GET /v1/nodes/{id}/links`. **A node's own read does
not show them:** a node without links and one with many read the same.

```json
{"items":[{"type":"mentions","created":1795515226123,
           "node":{"id":"0193a5c0-9000-7000-8000-000000000002","kind":"contact","state":"active",
                   "parent":null,"title":"Ada","content_type":"text/org","props":{},"tags":[],
                   "revision":4,"created":1795515200000,"updated":1795515220000}}],
 "next":null}
```

- `direction=out` (the default) lists what the node points at. `direction=in`
  lists what points at it: its backlinks.
- `type=mentions` shows one type. Without it you get all three.
- `node` is the node at the other end, without its body.
- The order is by type (`blocks`, `mentions`, `related`), then by the other
  node's id.
- It is [paged](#paging). `next` looks like
  `mentions:0193a5c0-9000-7000-8000-000000000002`; pass it back as `after`. With
  `type=`, the `after` must be of that type. **Following `next` always
  ends:** each page starts past the last link of the one before.
- There is no route that reads one link. To look without making it, list the
  node's links with its `type`.

**Links and the trash:**

- **No new link is made to or from a node in the trash:** `409` `wrong_state`.
  The answer does not say which end it was. An archived node links like any
  other, at either end.
- A `PUT` of a link that is already there still answers `200`, trash or not:
  nothing is made.
- Links made before stay, and can be removed. The list shows them with the
  other node's `state`: hide the trashed ones if you want to.
- A node inside a trashed folder is not itself in the trash (see above), so it
  can be linked.
- **Deleting a node deletes every link to and from it.** The nodes at the
  other ends do not change, and get no new revision.
- **[The feed](#changes) shows a link on its source only.** The node at the
  other end gets no item, for a link, an unlink or a delete.

#### A link written in a body

Techo checks none of this. It is what clients agree on, so that one can
follow a link another wrote.

- **In a `text/org` body, a link to a node is org's id link:**
  `[[id:0193a5c0-9000-7000-8000-000000000002][Ada]]`. Write the id in lower
  case, as Techo answers it: org matches it letter for letter. Other
  content types have no agreed way yet.
- **Write the bare type:** `text/org` for Org, `text/markdown` for Markdown,
  with no parameter. A body is always UTF-8, so a `charset` says nothing.
  A body you send back without editing it keeps the string you read.
  **When you read, compare the type before any `;`, without regard to
  case:** `Text/Org; charset=utf-8` is Org.
- **A link in a body makes no link on the server.** A client that wants
  backlinks for them works them out from the bodies it holds.
- **Do not make or remove `mentions`, `related` or `blocks` from what a body
  says.** Those are links a person made on purpose.
- **A body can name a node you cannot open: show the link as broken, do not
  fail.** A node in the trash still answers `200`, with `state` `trashed`.
  A deleted node, another account's, and an id nobody made all answer
  `404`, and nothing tells them apart. A node your copy has not reached
  yet looks the same until you sync.

### Props, by kind

`props` holds what is particular to a kind. Each kind has a fixed set of
members, and anything else is a `400`. The whole of `props` may be 4,096 bytes
at most, as Techo stores it: `413` `props_too_large`.

**`props` is always an object,** `{}` when a node has none: on a node you
read, in the list, in a feed item's `node` and on a revision. It is never
`null` and never missing, and it is whole wherever it shows. A revision
shows the props of that revision.

| Kind | Props |
|---|---|
| Project, Journal | none: `{}` |
| Note | `at` |
| Task | `status`, `closed`, `deadline`, `scheduled` |
| Contact | a contact's details, below |

**If you write a client, four rules:**

- **Send back what you do not know.** Techo will add members over time. Read
  `props`, change what you understand, and send the rest as you got it. A
  client that rebuilds `props` from the fields it knows deletes the others.
- **A member is only ever added.** None is removed or renamed, none becomes
  required, and no rule on a value gets stricter. What Techo takes today it
  will always take.
- **Expect values you do not know.** A member that takes one of a list of
  words (a contact's `kind`, a phone's `features`) may take more words later.
  Show or keep one you do not know. Do not fail on it.
- **Techo may rewrite what you send.** It stores one form: its own order of
  members, no member that only repeats a default. What you read back means
  the same and may not be byte for byte what you sent. **Only three things
  differ:** the order of members and of a map's entries; a member left out
  because it is at its default (a contact's `kind` `individual`, an
  `isOrdered` that is `false`, a title's `kind` `title`); and `"@type"`,
  which is not kept. A Task's `status` and `closed` are set at its
  create and after that only by `done`, `wontdo` and `reopen`: an answer
  shows them whether you sent them or not, `status` always, `closed` while
  the Task is closed.
- **`props` sent back exactly as an answer gave them are stored
  unchanged.**

**A replace with no `props` keeps the props the node has.** Send `{}` to clear
them.

**To remove something, leave it out.** A replace's `props` is the whole of
them: a member that is not there is gone.

| To remove | Send |
|---|---|
| one member, such as `deadline` | `props` without it |
| one entry of a list, such as an email | the `emails` map without that entry |
| the last entry of a list | `props` without `emails` at all |
| everything | `"props": {}` |

- **Nothing is ever empty.** An empty string, a string of nothing but spaces,
  an empty list and an empty map (`"emails": {}`) are each a `400`. Leave the
  member out instead.
- A Task's `status` and `closed` are the exception: left out, they are kept.
- **A name given twice is a `400`,** at any depth: a member of `props`, a
  member of an object inside it, an id in a map.
- **A number is whole, in digits alone:** `100`, never `100.0` or `1e2`.
  Each has its own range, and every one is below 2^53. Techo writes them
  the same way.

#### Dates and times you set: a When

`at`, `deadline` and `scheduled` each hold a **When**: a string in one of
three forms.

| Form | Example | Means |
|---|---|---|
| a date | `"2026-12-01"` | that day, wherever you are |
| a local time | `"2026-12-01T15:00"` | 15:00 on your own clock, wherever you are |
| a moment | `"2026-12-01T20:00:00Z"` | one instant, in UTC |

- Exactly these: 10, 16 or 20 characters, capital `T` and `Z`, no offset, no
  fraction, no other time zone. It must be a real date, with hours 00 to 23
  and minutes and seconds 00 to 59: no `24:00`, no leap second. Anything
  else is a `400`.
- **Techo stores it as you sent it and never converts or compares it.** What
  is overdue, and what order things come in, is yours to work out.
- Use a date for "due on the 1st", a local time for "09:00 wherever I am" (it
  is what org-mode means by a time), and a moment for something that happens
  once for everyone.
- There are only ever these three forms. A time in a named zone, a repeat and
  a range are not props: keep them in the body.

The times Techo sets itself (`created`, `updated`, a Task's `closed`) stay
[milliseconds](#times).

#### A Note

`{"at": "2026-12-01T15:00"}`, or `{}`. `at` says when the note is about, such
as a journal entry's time. It is never required, in a Journal or out.

#### A Task

```json
{"status":"DONE","closed":1795515226123,"deadline":"2026-12-01","scheduled":"2026-11-30T09:00"}
```

| Member | What it is |
|---|---|
| `status` | `TODO`, `DONE` or `WONTDO`. A new Task is `TODO` unless you say otherwise. |
| `closed` | When it stopped being `TODO`, in milliseconds. Techo sets it; you may give it only when you make a Task that is already finished. Not there while it is `TODO`. A whole number from 0 to 9,007,199,254,740,991. |
| `deadline`, `scheduled` | A When each, or left out. |

**Change the status with a command,** each with `If-Match` and no body:

| Route | From | To |
|---|---|---|
| `POST /v1/nodes/{id}/done` | `TODO` or `WONTDO` | `DONE` |
| `POST /v1/nodes/{id}/wontdo` | `TODO` or `DONE` | `WONTDO` |
| `POST /v1/nodes/{id}/reopen` | `DONE` or `WONTDO` | `TODO` |

```sh
curl -X POST -H "Authorization: Bearer $KEY" -H 'If-Match: "3"' \
  http://127.0.0.1:8080/v1/nodes/0193a5c0-9000-7000-8000-000000000004/done
```

- It answers `200`, the node without its body, and the new `ETag`.
- `closed` is set when a Task leaves `TODO`, kept between `DONE` and `WONTDO`,
  and removed by a reopen.
- A command that changes nothing (`done` on a `DONE` Task) is a `409`
  `wrong_status`. On a node that is no Task it is a `409` `not_a_task`. A
  node in the trash takes none: `409` `wrong_state`, whatever its kind or
  status. An archived Task takes them.
- **Each one is a revision,** with a copy of the Task as it then was.
- **A replace cannot change `status` or `closed`.** Send them back as you read
  them, or leave them out: both are kept. Another status, or another
  `closed`, is a `409` `status_fixed`. A `status` that is none of the three
  words is a `400`.
- **A restore does not change them either.** It brings back the old revision's
  `deadline` and `scheduled`, and the Task stays as done or not as it is now.
- **Bringing in finished Tasks:** when you make a Task you may give `status`,
  and for a `DONE` or `WONTDO` one its `closed` time. Left out, `closed` is
  the time you made it.

#### A Contact

A Contact's props are part of **JSContact** (RFC 9553), with its names and
shapes exactly. Every member is optional, and `{}` is a Contact.

```json
{"name":{"components":[{"kind":"given","value":"Ada"},{"kind":"surname","value":"Lovelace"}]},
 "emails":{"e1":{"address":"ada@example.com","contexts":{"work":true},"pref":1}},
 "phones":{"p1":{"number":"+44 20 7946 0000","features":{"mobile":true}}},
 "speakToAs":{"pronouns":{"k1":{"pronouns":"she/her"}}}}
```

| Member | Holds |
|---|---|
| `kind` | `individual` (assumed when left out), `org` or `location` |
| `name` | `components`, a list of `{"kind", "value"}`: `title`, `given`, `given2`, `surname`, `surname2`, `credential`, `generation`. And `isOrdered`. |
| `organizations` | each `name`, `units` (a list of `{"name"}`), `contexts`. Needs `name` or `units`. |
| `titles` | each **`name`**, `kind` (`title` or `role`), `organizationId`: a key of this contact's `organizations` |
| `emails` | each **`address`**, `contexts`, `pref`, `label` |
| `phones` | each **`number`**, `features`, `contexts`, `pref`, `label` |
| `addresses` | each `components`, `isOrdered`, `countryCode`, `full`, `contexts`, `pref`. Needs `components`, `countryCode` or `full`. |
| `anniversaries` | each **`kind`** (`birth`, `death`, `wedding`) and **`date`**: `{"year", "month", "day"}` |
| `links` | each **`uri`**, `kind` (`contact`), `contexts`, `pref`, `label` |
| `onlineServices` | each `service`, `uri`, `user`, `contexts`, `pref`, `label`. Needs `uri` or `user`. |
| `speakToAs` | `grammaticalGender` (`animate`, `common`, `feminine`, `inanimate`, `masculine`, `neuter`), and `pronouns`: each **`pronouns`**, `contexts`, `pref`. Needs one of the two. |

A member in **bold** must be there in each entry. A `name` needs its
`components`, and a component its `kind` and `value`.

- **A list of several things is a map,** keyed by a short id you choose: 1 to
  255 of letters, digits, `-` and `_`. Keep an entry's id when you change it.
  Techo stores the entries in the ids' order, capitals first: `B` comes
  before `a`.
- `contexts` is `{"work": true}`, `{"private": true}` or both; an address may
  add `billing` and `delivery`. `features` is the same shape: `mobile`,
  `voice`, `text`, `video`, `main-number`, `textphone`, `fax`, `pager`.
- `pref` is 1 to 100, and 1 is the most preferred.
- An address's `components` have a `kind` each: `room`, `apartment`, `floor`,
  `building`, `number`, `name` (the street's), `block`, `subdistrict`,
  `district`, `locality`, `region`, `postcode`, `country`, `direction`,
  `landmark`, `postOfficeBox`.
- A date may be partial: a year alone, a year and a month, or a month and a
  day with no year. 29 February with no year is a date. A year is 1 to
  9999, a month 1 to 12, a day 1 to 31.
- **The contact's full name is the node's `title`.** Props hold its parts.
- **[Search](#search) finds a Contact by its words:** every string in its
  props, in order: names, emails, phone numbers, addresses, labels, links,
  pronouns. Not the strings of `kind`, `grammaticalGender`, `organizationId`
  and `countryCode`, nor a map's ids.

**Where Techo is stricter than JSContact, or checks less:**

- A member Techo does not list is a `400`. JSContact has more: nicknames,
  photos, phonetics, translations and others are not held yet.
- An email address is plain `name@domain`, in ASCII: letters, digits, dots
  and ``!#$%&'*+-/=?^_`{|}~``. A quoted name (`"a b"@c`), an address in
  brackets and a letter outside ASCII (`élise@exemple.fr`) are refused.
- A `uri` must be a real URI with a scheme, in ASCII: `https://example.com/`,
  `mailto:ada@example.com`. Percent-encode anything else.
- **Techo takes any scheme,** `javascript:` and `file:` among them. Check the
  scheme yourself before you open a link.
- `countryCode` is two capital letters. **Techo does not check that the
  country exists.**
- A number is whole: `1`, never `1.0`.
- No string is empty or only white space, and none holds a control
  character or a Unicode line or paragraph separator (U+2028, U+2029).
- Each string is at most 1,000 characters, and an email address 3 to 254.
- **The one line break is `\n`, and only in an address's `full`.** `\r\n` is
  refused: send `\n`.
- A nested object may carry JSContact's `"@type"` if it names the right type.
  Techo does not keep it.

**To make a JSContact Card from a Contact,** add `"@type": "Card"`,
`"version": "1.0"`, a `uid` (such as `urn:uuid:` and the node's id), and
`name.full` from the title.

### Tags

A tag is a short label on a node. A node has at most 50. Send them as `tags`,
a list of strings, when you make or replace a node:

```sh
curl -X PUT -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -H 'If-None-Match: *' \
  -d '{"kind":"note","title":"Shopping","body":"* apples","content_type":"text/org","tags":["Errands","Home Life"]}' \
  http://127.0.0.1:8080/v1/nodes/0193a5c0-9000-7000-8000-000000000001
```

The node comes back with `"tags":["errands","home-life"]`.

**Techo keeps one form of each tag, and answers that form.** Show what Techo
answers, not what was typed.

| Sent | Stored |
|---|---|
| `Work`, `WORK`, full-width `ＷＯＲＫ` | `work` |
| `Work Space`, ` work  space `, `work-space` | `work-space` |
| `a–b`, `a—b`, `a−b`, `a‐b` | `a-b` |
| `日本` | `日本` |
| `Straße`, `STRASSE` | `straße`, `strasse`: two tags |
| `ひらがな`, `ヒラガナ` | two tags |

How: Unicode NFKC, lower case, NFKC again. Then each hyphen or dash
(`‐ ‑ ‒ – — ―` and the minus `−`, and their small and full-width forms)
becomes `-`. Then spaces are trimmed from both ends, and each run of spaces
inside is made one `-`. A `-` you send stays, and so does a run of dashes:
`a––b` is `a--b`.

**A stored tag, sent again, is stored as it is.**

A space is an ordinary space, a no-break space, an ideographic space, or one
of the typographic spaces (en, em, thin, hair and their kind). A tab is no
space: it is refused.

A character is a Unicode code point, not a byte: `é` sent as `e` and U+0301 is
two characters sent, and one stored.

These are a `400`:

| Refused | Example |
|---|---|
| over 256 characters as sent, or over 64 once stored | `ﷺﷺﷺﷺ`: 4 sent, 72 stored |
| empty, or only spaces | `""`, `"   "` |
| a tab, a line break, any control character | `"a\tb"` |
| an invisible character, from a fixed list: a zero-width space or joiner, a soft hyphen, a direction mark, a variation selector, a blank Braille cell | `"a​b"` |
| a private-use character | `"\uE000"` |
| a character Unicode has not assigned, until the server knows it | `"\u0378"` |
| a combining mark first, once stored: a lone accent, or a spacing accent alone | `"\u0301"`, `"´"` |
| more than 50, counted as sent | 51 times `"work"` |
| `tags` that is not a list of strings | `null`, `"work"`, `[1]` |

Only the first character counts: `e` and U+0301 is `é`, and `कः` keeps its
mark.

A later Techo may take more of these characters. It never refuses a tag
this one takes, and stores it the same.

**The invisible characters are a fixed list, and some emoji pay for it.**
`❤️` is U+2764 and U+FE0F, and U+FE0F is on the list. **Strip U+FE0F before
you send a tag:** `❤` alone is fine. These cannot be tags at all: an emoji
joined with U+200D (a ZWJ), such as 👨‍👩‍👧; the flags of England, Scotland and
Wales, which are built of invisible tag characters. A keycap such as #️⃣ is
taken only once you strip its U+FE0F, and some screens then draw it as
plain `#`.

- `["Work", "work"]` is one tag, not an error.
- A node's tags are a set, sorted by code point.
- **A replace with no `tags` keeps the node's tags.** `[]` clears them. A list
  replaces them whole.
- Tags are content. A write that changes them is a revision, which keeps the
  tags the node had then, and a restore brings those back. **A rename or
  removal rewrites no old revision:** one can hold a tag's old name, and
  restoring it, even the newest, brings the old tag back.
- Every node in every answer has `tags`, `[]` for none. The revisions list
  leaves them out; one revision, whole, has them.

#### Nodes by tag

`GET /v1/nodes?tag=errands` lists the nodes that carry `errands`. Give `tag`
again for nodes that carry every one:

```sh
curl -H "Authorization: Bearer $KEY" 'http://127.0.0.1:8080/v1/nodes?tag=Errands&tag=home-life'
```

- A tag here is folded as a stored one is: `?tag=Errands` finds `errands`.
- At most 10 `tag`s, counted as sent. More is a `400`, and so is an empty one
  or one Techo refuses.
- `state`, `parent` and [paging](#paging) work as without it: it lists only
  the state you ask for, `active` by default.
- **Percent-encode a tag in a query.** `+` means a space there: `?tag=c++`
  asks for `c`. **Send `+` as `%2B`:** `?tag=c%2B%2B`. Encode `/`, `&`, `#`,
  `%` and anything outside ASCII too: `?tag=%E6%97%A5%E6%9C%AC` is `日本`.
- Bad UTF-8 in an escape, such as `%FF`, reads as U+FFFD, not as an error.

#### `GET /v1/tags`

Your tags, in order, each with how many nodes carry it.

```sh
curl -H "Authorization: Bearer $KEY" 'http://127.0.0.1:8080/v1/tags?limit=2'
```

```json
{"items":[{"tag":"errands","count":12},{"tag":"home-life","count":1000}],"next":"home-life"}
```

- [Paged](#paging). `after` and `next` are a tag: **percent-encode `next`
  when you send it back as `after`.**
- **A count of `1000` means "1,000 or more".** Techo stops counting there.
- A count includes archived and trashed nodes, though `?tag=` lists only the
  state you ask for.

#### Rename or remove a tag

```sh
curl -X POST -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -d '{"from":"home-life","to":"home"}' http://127.0.0.1:8080/v1/tags/rename
```

```json
{"renamed":500,"left":700}
```

```sh
curl -X POST -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -d '{"tag":"errands"}' http://127.0.0.1:8080/v1/tags/remove
```

```json
{"removed":12,"left":0}
```

- Each call changes at most 500 nodes, and fewer when their bodies are
  large: it stops once their bodies pass 1 MiB in all, but always changes
  one. **Call it again until `left` is `0`.**
- A rename onto a tag that exists merges them: a node with both keeps one.
- It changes nodes in every state, trashed ones too.
- No `If-Match`: it names no one node. `If-Match` or `If-None-Match` is a
  `400`.
- The body is exactly `{"from", "to"}` or `{"tag"}`, at most 16 KiB. Each is
  folded as a node's tags are. A `from` and `to` that are one tag once
  stored are a `400`.
- Each node it changes gets one more revision and a `tags` item in
  [the feed](#changes).
- **Sending it twice is safe.** A tag no node carries answers
  `{"renamed":0,"left":0}` or `{"removed":0,"left":0}`, never a `404`.
- It answers `200`, with no `ETag`.
- **Each node it changes gets a new revision, but no copy.** So:
  - a device with an unsent edit to one of them gets a `412`: read the node
    again;
  - restoring a revision made before it, even the newest, brings the old tag
    back.
- `left` can grow between calls, if someone adds the tag meanwhile.

#### Ask what a tag would be stored as

You cannot work out a tag's stored form yourself for words outside ASCII:
it depends on the server's Unicode tables. So ask. **Nothing is stored.**

```sh
curl -X POST -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -d '{"tags":["Work","日本","a\tb"]}' http://127.0.0.1:8080/v1/tags/normalise
```

```json
{"stored":["work","日本",null]}
```

- The body is exactly `{"tags": [...]}`: at most 50 words, at most 16 KiB.
- **`stored` has one entry for each word, in the order you sent them.** A
  string is the stored form. `null` means Techo refuses that word as a
  tag; it does not say why.
- **A stored form is exactly what a write, or a rename's `to`, would store
  for that word.**
- **Each word is answered alone.** The others in the request change
  nothing, two words that are one tag each get that tag, and a node's
  limit of 50 tags plays no part. So you may split a long list over
  several requests.
- A word over 256 characters (code points) is a `null`. A word that is not text, or more
  than 50 words, is a `400` for the whole request.
- It writes nothing: no change in [the feed](#changes), and it does not
  count as the key being used. Sending it twice is safe.
- It ignores `If-Match`, `If-None-Match`, [`Techo-Request-Id`](#request-ids)
  and [`Techo-Mark`](#the-restore-mark), and shows no `Techo-Mark`: the answer
  is the same whatever the database holds.
- **Keep a stored form for as long as you like.** A `null` holds only for
  now: a later Techo may take the word, so ask again.

What can go wrong: a `400` `invalid_json` or `invalid_request`; a `413`
over 16 KiB; a `415` when `Content-Type` is not `application/json`. Half of
a surrogate pair written as an escape (`"\ud800"`) is `invalid_json`, and
refuses the whole request.

### Search

`GET /v1/search?q=` finds your nodes by their words.

```sh
curl -H "Authorization: Bearer $KEY" \
  'http://127.0.0.1:8080/v1/search?q=apples%20%22green%20pears%22'
```

```json
{"items":[{"id":"0193a5c0-9000-7000-8000-000000000001","kind":"note","state":"active",
 "parent":null,"title":"Shopping","content_type":"text/org","props":{},"tags":["errands"],
 "revision":2,"created":1795515226123,"updated":1795515300000,
 "excerpt":"* apples\n* green pears"}],"next":null}
```

**What it searches:** a node's title, its body (the newest revision only),
its tags, and a [Contact's words](#a-contact).

**The query, `q`:**

- Words, split at spaces. **Every word must be there:** `apples pears`
  finds the nodes that hold both.
- `"a phrase"` finds the words side by side, in order. A quote with no end
  runs to the end of `q`.
- `prefix*` finds the words that begin with it: `app*` finds `apple` and
  `application`. **One prefix a query,** ending in 2 letters or digits or more: `co-o*` is
  refused.
- Nothing else is special. `AND`, `OR`, `NOT`, `-`, `:` and brackets are
  plain text. No `q` is a syntax error.
- Capitals and most accents do not matter: `cafe` finds `Café`. A letter
  that is not a plain letter with a mark is itself: `strasse` misses
  `Straße`.
- A word is letters and digits. Punctuation splits words: `c++` is searched
  as `c`, and `work-space` as the phrase `"work space"`. A term with no
  letter or digit, such as `++` or an emoji, is left out: alone, it finds
  nothing.
- Text with no spaces, such as Japanese, is found only by a run between
  spaces or punctuation, or by a prefix: `日本*`.
- **`q` is not folded as a tag is.** Full-width `ｗｏｒｋ` does not find the
  tag `work`. Type `work`.
- 1 to 256 characters, at most 10 terms, and **at most 16 words in all**:
  a phrase of five words counts five, `work-space` two. A term given twice
  counts once.
- **Percent-encode `q`.** `+` means a space there: send `+` as `%2B`, `"` as
  `%22`, a space as `%20`.
- A short prefix, such as `ab*`, reads every word that begins with it. Its
  cost follows **the whole server's notes, not your account's**: with
  200,000 notes on the server it can take a few seconds.
- **A search that passes 10 seconds is stopped** and answers `504`. Close the
  connection and Techo stops the search too, so a search-as-you-type client
  can drop a stale search by hanging up.

**The rest of the query** is the [list's](#get-v1nodes):

- `state`: `active` unless you ask; `archived` or `trashed` instead. **A node
  is found by its own state,** not its folder's: a Note in a trashed Project
  is found as active.
- `kind`: one of the five. Without it, every kind.
- `tag`: the nodes that carry every tag named, as in
  [nodes by tag](#nodes-by-tag).
- `parent`: one node's children, or `null` for the top level.
- `limit` and `after`: [paging](#paging).

**The answer:** the list's items, **newest made first**, each with an
`excerpt`: **up to 240 characters of the body, around the first match**,
plain text. `""` for an empty body.

- It starts 80 characters before the first place the body matches. Near the
  body's end it starts earlier, so it is still 240 characters when the body
  has them.
- It is **the body's opening** instead when the match is only in the title,
  the tags or a Contact's props; when the body is over 16 KiB (16,384
  bytes); or when the body holds the character U+0001. Nothing in the answer
  says which.
- Characters are code points. An excerpt can start between a letter and its
  combining mark.

**A deleted node is gone from search at once.** A node deleted between two
pages does not stop the paging: send its id as `after`, and the next page
starts where it was.

What can go wrong: a `400` `invalid_request` for `q` missing, given twice,
empty, past its caps, holding U+0000, with nothing to search for (only
spaces, `""`), with two prefixes, or a prefix of under 2 letters or digits;
for a `kind` that is not one of the five, or given twice; for a `state`,
`parent`, `tag`, `limit` or `after` the list refuses. A `parent` that is no
node of yours is a `404`.

### Changes

`GET /v1/changes` lists every change to your nodes, oldest first. A client
that keeps its own copy asks "what changed since I last looked?" and gets
only that.

```sh
curl -H "Authorization: Bearer $KEY" \
  'http://127.0.0.1:8080/v1/changes?after=000000000000001000000000000000106a781d8b7f2679735d1c0a3f9e2b4471'
```

```json
{"items":[
  {"seq":17,"op":"link","id":"0193a5c0-9000-7000-8000-000000000001","revision":2,
   "created":1795515280000,
   "link":{"type":"mentions","target":"0193a5c0-9000-7000-8000-000000000002"},
   "request":null,
   "node":{"id":"0193a5c0-9000-7000-8000-000000000001","kind":"note","state":"active",
    "parent":null,"title":"Shopping","content_type":"text/org","props":{},"tags":[],
    "revision":3,"created":1795515226123,"updated":1795515300000,"snapshot":3}},
  {"seq":18,"op":"update","id":"0193a5c0-9000-7000-8000-000000000001","revision":3,
   "created":1795515300000,"request":"5f0c2f6e-8f0a-4c56-9d3b-2a1e7b9c4d10",
   "node":{"id":"0193a5c0-9000-7000-8000-000000000001","kind":"note","state":"active",
    "parent":null,"title":"Shopping","content_type":"text/org","props":{},"tags":[],
    "revision":3,"created":1795515226123,"updated":1795515300000,"snapshot":3}}],
 "cursor":"00000000000000120000000000000012dcb7ef5c130781745d1c0a3f9e2b4471",
 "latest":{"seq":18}}
```

**The request:**

- `after`: a cursor, exactly as an answer gave it. Without it the page
  starts at your first change. **Never build or edit a cursor.** Anything
  that is not one is a `400`.
- `limit`: as in [paging](#paging).

**The answer:**

- `items`: the changes after the cursor, in `seq` order. Every change is
  there, whatever state its node is in now.
- `cursor`: pass it as the next `after`. **It is never `null` and never
  empty.** An empty page gives your `after` back, or, with no `after`, a
  cursor from before your first change. It is at most 255 characters.
  **A page is empty only when your `after` is at `latest.seq`.**
- `latest.seq`: the newest change's `seq`, read at the same moment as the
  items. It is a number, not a cursor. **A read you send after this answer
  arrives sees every change up to it,** when it shows the same
  [mark](#the-restore-mark).

**An item:**

| Member | What it is |
|---|---|
| `seq` | The change's number in your account: 1, 2, 3, with none skipped. |
| `op` | What happened: `create`, `update`, `restore`, `archive`, `unarchive`, `trash`, `untrash`, `move`, `tags`, `done`, `wontdo`, `reopen`, `link`, `unlink`, `purge`. Treat a word you do not know as "this node changed". |
| `id` | The node. |
| `revision` | The node's revision **at that change**. Do not send it as `If-Match`. |
| `created` | When it happened. |
| `link` | On every `link` and `unlink` item, and on no other: the one edge made or removed, from `id` to `target`, of `type`. `null` on a change written before the feed was added: then read the node's [links](#links). Every `null` one comes before the first that names its edge. |
| `request` | The [request ID](#request-ids) of the write that made the change, or `null`. Your own writes are the ones that carry your IDs. |
| `node` | The node **as it is now**, as the list shows it, without its body. Its `revision` is the item's `revision` or later. `null` once the node is [deleted](#putting-a-node-away). |

An item may gain members later: ignore one you do not know.

`node.snapshot` is the revision of the node's newest kept content. A
`node` always has it: a number from 1 to `node.revision`. **The
body changed after revision R only if `snapshot` is above R.** An archive, a
move and a tag's rename raise `revision` and leave `snapshot`, so they cost
you no body fetch.

`GET /v1/changes/latest` answers `{"cursor": "...", "seq": 18}`: where the
feed ends now. With no change yet, `seq` is `0`. The two are read at the
same moment: a page from that cursor starts at `seq + 1`.

#### Keeping a copy

The first time:

1. `GET /v1/changes/latest`. Keep its `cursor`.
2. Read your nodes: [the list](#get-v1nodes), then each node's body and
   [links](#links).
3. Page `GET /v1/changes` from the kept cursor until you are caught up.
   This replays what was written while step 2 ran.

Or skip steps 1 and 2 and page from no `after`: every change since the
account began. Pick by `latest.seq`: a small number is quicker to replay.
The two copies differ: the list gives active nodes only, so the first way
holds an archived or trashed node only once it changes. The second holds
every node.

After that, page from your saved cursor whenever you like. A client that
polls unattended needs no more than one page a minute. **Save a
page's cursor only after you have applied its items and done every body and
links read they call for.** A cursor saved sooner, then a crash, and those
reads are never made.

The rules:

1. **Apply items in order.** `node` is the node now, so applying an item
   twice does no harm.
2. **Never skip a `link` or `unlink` item.** A link changes no revision, so
   the revision cannot tell you that you have it. You may skip any other
   item when you hold the node at `node.revision` or above.
3. **Fetch a body** when you hold none, or when `node.snapshot` is above the
   revision of the answer your body came from.
4. **`node` is `null`:** drop the node and every link to and from it, and
   do not apply that item's `link`. The nodes at the other ends get no item
   of their own. A `404` when you read a node or its links means the same.
5. **A node you first meet by an item other than its `create`** (it was
   archived or trashed when you read the list): read its links once.
6. **You are caught up** when a page is empty, or its last `seq` reaches
   that page's `latest.seq`. Do not judge by "fewer items than `limit`".
7. **On `410` `cursor_expired`, start again** from "the first time", and
   replace your copy with what you read. Keep edits you have not sent and
   writes you have not settled. If you keep marks,
   [the restore mark](#what-a-client-does)'s rule 5 says what to do with
   each. If not, send them again.

**What a `410` means:** the database was restored from a backup, so the
server may have lost changes you hold. Every cursor from before the restore
gets one, on every account, the cursor of an empty account too. An absent
`after` never does. A cursor Techo gave you expires only at a later
restore, or when the file is swapped in by hand (see below).

**A restore can bring a deleted node back.** A node deleted after the
backup was made is a node again, under the same id, as the backup had it.
"Deleted is for good" holds only between restores: if you dropped that id,
expect it back.

**What a restore can still hide.** Only when the operator swaps the database
file in by hand, not with `techo restore`: then a cursor expires only if its
own change is gone or different, and anything you read after that page can
differ from the server's for good. If you know the server was restored that
way, start again.

**What stays:** no change is ever removed from the feed. A `DELETE` adds
one change of its own, `op` `purge`. A deleted node's earlier items stay,
and all of them have `node: null`. Its id can still show as a link's
`target`. Its title and text are not in them.

What can go wrong: a `400` `invalid_request` for an `after` that is not a
cursor, or given twice, and for a `limit` the list refuses; a `410`
`cursor_expired`. A cursor from another account gets a `410` or your own
items, never theirs.

### Request IDs

A write whose answer you never got may or may not have landed. Give the
write an ID, and sending it again is always safe: **Techo applies it once
and replays it after that.**

```sh
curl -X PUT -H "Authorization: Bearer $KEY" -H 'If-Match: "7"' \
  -H 'Techo-Request-Id: 5f0c2f6e-8f0a-4c56-9d3b-2a1e7b9c4d10' \
  -H 'Content-Type: application/json' -d '{"title":"Shopping","body":"milk","content_type":"text/org"}' \
  http://127.0.0.1:8080/v1/nodes/0193a5c0-9000-7000-8000-000000000001
```

- The ID is a UUID you make: 36 characters, lower-case hex, any version. A
  bad one, or two, is a `400`.
- It is optional. A write without one behaves as it always did.
- **A new request gets a new ID.** The same ID goes only on copies of the
  same request: same route, same node, same `If-Match`.

**These take it:** a node's `PUT` and `DELETE`; `archive`, `unarchive`,
`trash`, `untrash`; `done`, `wontdo`, `reopen`; `move`; a revision's
`restore`; a link's `PUT` and `DELETE`.

**These refuse it, `400`:** `move-children`, and a tag's `rename` and
`remove`. One call changes many nodes; call them again until nothing is
left. Every other route ignores it.

#### What comes back

| The ID is | Techo |
|---|---|
| on no change of yours | does the write. If it changed something, the ID is kept on that change, for ever. |
| on the change this request made | **replays:** changes nothing, and answers as below. |
| on another change | refuses: `409` `request_id_reused`. |

"The change this request made" is judged by the node, the kind of write and
the `If-Match`; for a link, by its type and target. **Not by the body,** a
move's parent or the revision a restore copies.

A replay is `200` with `Techo-Replayed: true`, `Cache-Control: no-store`, no
`ETag`, and [the feed's item](#changes) for that change:

```json
{"seq":18,"op":"update","id":"0193a5c0-9000-7000-8000-000000000001","revision":8,
 "created":1795515300000,"request":"5f0c2f6e-8f0a-4c56-9d3b-2a1e7b9c4d10",
 "node":{"id":"0193a5c0-9000-7000-8000-000000000001","revision":9,"snapshot":8,"…":"…"}}
```

- `revision` is the revision **your request made**. For a link it is the
  source's revision when the link was made or removed: a link changes no
  revision.
- `node` is the node **as it is now**, without its body, or `null` once it
  is deleted. If `node.revision` equals `revision`, nobody wrote after you.
  If it is above, read the node; your own write is at
  `GET /v1/nodes/{id}/revisions/{revision}` for a create, a replace, a
  restore, and `done`, `wontdo` and `reopen`.
- A replay is checked like any request before it is looked up: send the
  same valid body.

#### The echo

Every answer one of those routes makes to a request with a good ID has the
ID back in `Techo-Request-Id`. **A refusal is final only with the echo:**
see [rule 3](#what-you-may-rely-on). An answer without one, on a route
that should carry it, may be a proxy's.

No echo, on any server: a `500`, a `503`, a `504`; a `404` or `405` for a
path or method Techo does not have; and a request that was not readable
HTTP or was past the server's size limit. Read nothing from an echo on a
`401`.

A `413` `payload_too_large` or `props_too_large` is Techo's answer and has
the echo. The size limit above is the HTTP server's own, met before Techo
reads the request.

#### `GET /v1/requests/{id}`

Asks what became of an ID without writing. It answers `200` and the feed's
item for the change the ID made, or `404` with the code
**`unknown_request`**: "not so far". A copy still on its way can land
later. Another account's ID is unknown too. A `404` with any other code
is not Techo's answer: it settles nothing. Its `200`, `400`, `401` and
`404` have `Cache-Control: no-store`.

#### What you may rely on

1. **Send it again with the same ID.** It is applied or replayed, never
   both, however many copies are on their way, after a `500`, a `504` or
   silence alike.
2. **An answer that applied, and a replay, are true whenever they arrive,**
   before or after a refusal for the same ID. True of the
   database that made them: after a restore, see
   [the restore mark](#what-a-client-does).
3. **A refusal is not remembered, and most are not final.** A refused
   request made no change and kept no ID: a copy still on its way can land
   later, when a parent is back from the trash, say. Final, **with the
   echo**, and with [the mark](#what-a-client-does) the request is judged
   under when you keep marks:
   - a `412` `precondition_failed` (never a `412` `restored`) to a create,
     or to a write whose `If-Match` was a revision the server gave you.
     That request did not land and never will; merge from the revision you
     expected, or for a create from no node.
   - a `404` on a node's own routes, its `DELETE` included, for a node you
     have seen, when your `If-Match` was a revision the server gave you. The
     node is gone, and not by this request.
   - a `409` `wrong_state` on a node's own routes, when your `If-Match` was
     a revision the server gave you. The node was at that revision in a
     state that refuses the request, and a state changes only with the
     revision. A link's `wrong_state` is not final: an end can come back
     from the trash.
   - a `409` `request_id_reused`: that ID is spent. Your client has a bug.
   - a link's `PUT` answered `200` (the link was there), and a link's
     `DELETE` answered `404` (there was none). Nothing changed, and the
     request is settled. A late copy can still act: see rule 4.
   - a link's `PUT` answered `404`, when you have seen both ends. One is
     deleted, and a deleted node's id is never a node again.
   - a `400`: the request itself is wrong, and every copy of it is refused
     the same way.

   After a refusal that is not final, send the request again later with
   the same ID, or [give it up](#giving-a-request-up).

   "The server gave you" means in an answer you have read. **Do not send a
   write to a node until an answer has given you its revision** (its
   create's `201`, or a read). A create that was refused, or not answered
   yet, gives none: do not guess `If-Match: "1"`. Such a write's `404` and
   `412` are not final, and if you give the create up, it can land on the
   node your next create makes, unseen.
4. **An ID is kept only on a change.** A link's `PUT` that found the link
   there (`200`) and a link's `DELETE` that found none (`404`) keep none.
   So a late copy of one can make a link again after it was removed, or
   remove one made since. When the feed shows a link item with one of your
   old IDs, compare the node's links with what you expect.
5. **IDs are per account, and kept for ever.** Days offline are fine.
6. **After a restore from a backup the IDs are the backup's.** A write made
   after the backup is gone, and its ID with it. The feed's `410` tells you
   the server was restored, and so does [the restore mark](#the-restore-mark),
   which also guards your next write.

#### Giving a request up

Say a request was refused, or got no answer, and you send a different one
in its place. **A copy of the old one may still land.** Before you merge
your work into that node (and after a restore, only once you have
[synced](#what-a-client-does): the read and the lookup must show one
[mark](#the-restore-mark)):

1. **First learn where the node stands:** read it, or, for a create, get an
   echoed `412` `precondition_failed` to a create of that node.
2. **Then, and only then,** ask `GET /v1/requests/{id}` for each ID you gave
   up on that node.
3. A `200`: it landed, at `revision`. That write is yours: do not merge it
   in a second time. Merge from that revision, not the one you expected.
4. `unknown_request` is final, "it did not land and never can", **only if
   step 1 showed the old request can no longer apply:**
   - a replace, a move or another write with `If-Match`: the node is past
     that revision, or gone;
   - a create: the node is there, or you hold an echoed `412`
     `precondition_failed` to a create of it. A `412` `restored` and a read
     that says `404` show nothing.

   Otherwise it still means "not so far".

In that order. Asked before step 1, `unknown_request` proves nothing: the
copy can land between the two. Do not send the old write again to find
out: it may apply.

What step 1 showed stays true however long the lookups take: a node past a
revision never returns to it. The node may have moved on again; your
merge's `If-Match` catches that.

If the node you find is one none of your IDs made, you may merge into it or
stop and ask a person. Both are safe.

Two smaller things:

- An ID you gave up and replaced with nothing is settled by no merge.
  Expect its node to appear: watch the feed, or ask the lookup.
- Send a child's create after its parent's is answered. Sent early it is
  only refused (`invalid_parent`, not final), but it wastes requests.

### The restore mark

A revision number is only true inside one history of the database. When
the operator restores a backup, another history starts and **the numbers
are used again**: revision 2 after the restore can be other text than the
revision 2 you hold. `If-Match: "2"` alone cannot tell them apart.

So the database has a **mark**, and a restore changes it. Techo shows the
mark on its answers, and a write may send it back:

```sh
curl -X PUT -H "Authorization: Bearer $KEY" -H 'If-Match: "7"' \
  -H 'Techo-Mark: 3f9a1c0be77d2a54' \
  -H 'Content-Type: application/json' -d '{"title":"Shopping","body":"milk","content_type":"text/org"}' \
  http://127.0.0.1:8080/v1/nodes/0193a5c0-9000-7000-8000-000000000001
```

**On answers.** `Techo-Mark` is 16 lower-case hex digits. It is on every
answer about your nodes, links, tags, changes and requests, whatever the
status: a `200`, a `404`, a `409`, a `410`, a `412`. It was read at the same moment
as the answer's data.

It is not on a `401`; a `413`, `415` or `428`, or a `400` for a bad
header, path, query or body shape (they are answered before anything is
read); a `500`, `503` or `504`; nor on login, keys, account, health and
[`tags/normalise`](#ask-what-a-tag-would-be-stored-as). A `400`
that needed the node read first has it.

**On writes.** Every write takes it, the bulk ones too
(`move-children`, a tag's `rename` and `remove`).

- It is optional. A write without one behaves as it always did.
- A bad one, or two, is a `400`. Send back exactly what an answer showed:
  anything else that is 16 hex digits may be refused too.
- **A mark that is not the database's is a `412` with the code
  `restored`. Nothing is written.** The answer shows the database's mark.
- A read ignores it.

**The order.** Techo judges a write's [request ID](#request-ids) first,
then the mark, then the node. So:

- a copy of a write that already landed is still replayed, whatever mark
  it sends, and `request_id_reused` is answered whatever mark it sends;
- a write refused as `restored` kept no ID: the same request may go again
  with the same ID, once [rule 5](#what-a-client-does) has settled it (a
  merged one is a new request, with a new ID);
- `restored` comes before the node's own `404`, `409` and `412`;
- the `restored` answer has the request ID's echo.

#### What a client does

1. **Keep the mark with every revision you hold,** from the same answer.
   A revision you held before you kept marks has none: read its node
   again before you write it.
2. **Send a revision only with the mark from the answer you read it in.**
   A write that names no revision (a create, a link, a tag's `rename` or
   `remove`) sends the mark of your last sync. **Before your first write,
   read once:** [`GET /v1/changes/latest`](#keeping-a-copy) gives you a
   mark. A client that keeps marks never sends a write without one. If
   that answer shows no mark, a proxy is stripping it: send no write.
3. **An answer whose mark is not the one you last synced to means the
   database was restored.** So does a `412` `restored`. Sync again, as
   after [the feed's `410`](#keeping-a-copy), and read again each node you
   have a write waiting on. Keep each waiting write with the node **as it
   was when you made the write**: you need that in step 5.

   **The mark you are now synced to is the one the sync's own reads
   show,** not the mark of the answer that told you: that answer may be a
   late one, from a database already replaced. Every read of one sync
   shows the same mark. If two differ, start the sync again.
4. **An answer settles a request only when it shows the mark the request
   is judged under:** the mark it was sent with, or, for a request rule 5
   holds back, the mark you synced to. An answer made by the database the restore
   replaced, arriving late, settles nothing: not a "landed", not a `412`,
   not a link that was "already there". Drop it.
5. **After the sync, hold back every request you sent with the old mark
   and had not settled,** one you gave up too. Do not send it again or
   merge it until the database now serving has settled it:
   - An answer you already hold that shows the new mark settles it. A
     replay that came back with the new mark means it landed.
   - Otherwise ask [`GET /v1/requests/{id}`](#get-v1requestsid). A `200`:
     it landed, at that revision; the backup held it. `unknown_request`:
     it did not land and never will, because every copy of it carries the
     old mark and is refused.
   - After `unknown_request`: if the node you read is as it was when you
     made the write (**the same revision and everything else a `GET`
     shows: content, state, parent, tags, props**; for a create, no node),
     send the request again unchanged, with the same ID and the new mark.
     If not, your write is lost to the restore: merge as after a `412`,
     and send the result as a new request with a new ID. Or stop and ask
     a person: both are safe.
   - A link or an unlink names no node to compare: after
     `unknown_request` it is sent again unchanged.
   - A request you gave up is never sent again or merged. The lookup
     settles it, and `unknown_request` is its end.
   - An edit made before the sync and not sent yet is held back the same
     way: its revision was read under the old mark. It has no ID to look
     up: read its node. If the node is as it was, send the edit with the
     new mark; if not, merge.

`unknown_request` is final here only because every copy carried a mark.
A copy sent with no mark can still land.

A write settled under the old mark is not held back. The restore may have
erased it: the sync shows what the server has now, and you do not send it
again.

#### What it does not cover

- **A client that sends no mark.** Its write can still land on another
  device's edit after a restore, unseen.
- **A proxy that strips the header.** No `Techo-Mark` on an answer that
  should have one means you are not covered.
- **A database file put back by hand.** A file `techo backup` did not
  make keeps its old mark. A `techo backup` copy has a mark of its own, but
  only one: put back by hand twice, or rolled back by a disk snapshot, it
  shows the same mark both times, and revisions are used again under it.
  **Use `techo restore`: it gives the database a fresh mark every time.**
  (`techo backup` marks the copy, never the running database.)

### What can go wrong with a node

| Status | `code` | When |
|---|---|---|
| 400 | `invalid_json` | The body is there and is not JSON. |
| 400 | `invalid_request` | Anything else wrong with the request. The list is below. |
| 404 | `not_found` | No such node, revision or link. **Another account's node looks the same,** and so does a deleted one. |
| 409 | `kind_fixed` | A replace named another kind. |
| 409 | `wrong_state` | The node's state does not allow this. See [putting a node away](#putting-a-node-away). |
| 409 | `invalid_parent` | The parent cannot hold this node. See [folders](#folders). |
| 409 | `would_loop` | The move would put a node under itself. |
| 409 | `has_children` | A `DELETE` of a node that still has children. |
| 409 | `not_a_task` | `done`, `wontdo` or `reopen` on a node that is no Task. |
| 409 | `wrong_status` | The Task's status does not allow the command. |
| 409 | `status_fixed` | A replace sent a `status` or `closed` other than the Task's own. |
| 409 | `request_id_reused` | The [request ID](#request-ids) is on another change. Make a new ID for a new request. |
| 412 | `precondition_failed` | The node is not at the revision you gave, or the id you want to make is in use. A deleted node's id stays in use. |
| 412 | `restored` | The [mark](#the-restore-mark) you sent is not the database's: it was restored from a backup. Sync again. |
| 413 | `payload_too_large` | The node's `body` is over 1 MiB, or the request's body is over 2 MiB. A move's request body, or a tag command's, is over 16 KiB. |
| 413 | `props_too_large` | `props` is over 4,096 bytes. |
| 415 | `unsupported_media_type` | `Content-Type` is not `application/json`. |
| 428 | `precondition_required` | A write with neither `If-Match` nor `If-None-Match`. |

A `400` `invalid_request` is one of:

- a bad id, revision, `limit`, `after`, `state`, `parent`, `tag`, `direction`
  or link type, or a link from a node to itself;
- a bad `q` or `kind` in a [search](#search);
- more than 10 `tag`s in a list's query;
- a bad `If-Match` or `If-None-Match`: both at once, `If-None-Match` that is not
  `*`, `If-None-Match` on any write but a create, or either on a link's `PUT`
  or `DELETE`, or on a tag's rename or removal;
- a `Techo-Request-Id` that is not a UUID as [above](#request-ids), sent
  twice, or sent to a route that refuses it;
- no body, or a body that is not one JSON object;
- a field missing, unknown, given twice or of the wrong type;
- a `kind` that is not one of the five, or `props` its kind does not take;
- `tags` that are not a list of at most 50, or a tag Techo
  [refuses](#tags); a rename whose `from` and `to` are one tag;
- a title or content type past its limit, or U+0000 in the title or body.

Other things to know:

- **A write is checked in a fixed order,** once its key and its body have
  passed: `404`, then `412`, then `wrong_state`, then `kind_fixed`, then
  what is wrong with the props. So a `409` means your revision was right.
  A later Techo may accept what this one refuses.
- **A `400` for what is wrong comes before a `413` for what is too big:**
  props that are invalid and over 4,096 bytes are a `400`, and so are bad
  props or tags beside a `body` over 1 MiB. Only a request body over 2 MiB
  is refused first.
- **A bad key is a `401` before the body is looked at.** So fix the key first: a
  `PUT` with a bad key and a bad body answers `401`, not `400` or `413`.
  But a key Techo does not know is checked after the path, the query and
  the headers: with one, a bad id or link type is still a `400`, and a
  missing `If-Match` a `428`. No key at all is a `401` first.

- **Send text as UTF-8, not as `\u` escapes.** The request's body may be
  2 MiB, in bytes as sent; headers do not count. A client that escapes every
  non-ASCII character can pass that with a node's `body` well under 1 MiB.
- **A limit in characters counts Unicode code points** of the text once the
  JSON is read: not bytes, not UTF-16 units, not what a person sees as one
  letter. A limit in bytes says so.
- **A large write must arrive within 10 seconds,** or it is a `504`.
- An id is unique across all accounts. Making a node with an id someone else
  holds is a `412`, and reading it is a `404`.

## A key's fields

| Field | What it is |
|---|---|
| `id` | The key's id: a UUID. Not the secret. |
| `name` | The device it was made for. |
| `created` | When it was made. |
| `last_used` | The last time this key **changed** something, to the day. `null` if it never has. |
| `revoked` | When it was revoked. `null` while it works. |

**`last_used` counts writes, not reads.** A key that only reads shows `null`, however
often it is used. Reads do not write to the database, so Techo cannot note them: a
device that only reads will look unused.

## Revoke or regenerate

| | Your own key | Another key of your account | Another account's key |
|---|---|---|---|
| revoke | yes | yes | `404` |
| regenerate | yes | `403` | `404` |

Another account's key looks like no key: `404`. Revoke a lost device's key from any
other key. To replace a key's secret, use that key.

## Paging

`GET /v1/keys`, `GET /v1/nodes`, a node's revisions, a node's links,
`GET /v1/tags` and `GET /v1/search` take:

- `limit`: how many, 1 or more. Default `50`. Over `100` counts as `100`. Anything
  else is a `400`.
- `after`: an id. The page starts after it. Use the last answer's `next`.

`next` is the id to pass as `after`, or `null` on the last page. For a node's
revisions both are revision numbers, and the page starts below `after`. For a
node's links both are a type and an id, as `mentions:<id>`. For the tags both
are a tag, so **percent-encode `next` as `after`**, `+` as `%2B`. Sent as it
is, `c++` reads as `c`, and you get the same page back, forever. A search's
page is newest made first, and `next` is still the last node's id: an
`after` that is no node of yours gives an empty page.

[The feed](#changes) takes `limit` too, but its `after` is a cursor and its
answer has `cursor`, never `null` or empty, in place of `next`.

## Times

A time is whole milliseconds since 1970, UTC: `1795515226123`.

The one exception is a date or time you set in `props`, which is a
[When](#dates-and-times-you-set-a-when).

## Errors

An error is [RFC 9457](https://www.rfc-editor.org/rfc/rfc9457) problem details,
`Content-Type: application/problem+json`:

```json
{"type":"about:blank","title":"Not Found","status":404,"code":"not_found","detail":"There is no such thing here."}
```

| Member | What it is |
|---|---|
| `type` | Always `about:blank`. |
| `title` | The status's standard name. |
| `status` | The HTTP status again. |
| `code` | Techo's own word. **Switch on this.** |
| `detail` | A plain sentence. Show it to a person, do not parse it. |

| `code` | Status | Meaning |
|---|---|---|
| `invalid_json` | 400 | The request body is not valid JSON. |
| `invalid_request` | 400 | The request is not valid. |
| `unauthorized` | 401 | A valid API key is needed. Has `WWW-Authenticate: Bearer`. |
| `invalid_credentials` | 401 | The email or password is wrong. Login only. |
| `forbidden` | 403 | A key can only regenerate itself. |
| `not_found` | 404 | There is no such thing here. |
| `unknown_request` | 404 | No change carries this request ID. `GET /v1/requests/{id}` only. |
| `method_not_allowed` | 405 | That method is not allowed here. Has `Allow`. |
| `too_many_keys` | 409 | The account has 100 active keys; revoke one first. Login only. |
| `kind_fixed` | 409 | A node's kind cannot be changed. |
| `wrong_state` | 409 | The node's state does not allow this request. |
| `invalid_parent` | 409 | The parent cannot hold this node. |
| `would_loop` | 409 | The move would put a node under itself. |
| `has_children` | 409 | The node still has children. |
| `not_a_task` | 409 | The node is not a Task. |
| `wrong_status` | 409 | The Task's status does not allow this request. |
| `status_fixed` | 409 | A replace cannot change a Task's status or closed time. |
| `request_id_reused` | 409 | The request ID was used for another request. |
| `cursor_expired` | 410 | The feed's cursor no longer fits the server's changes; sync again from the start. |
| `precondition_failed` | 412 | The node has changed, or already exists; read it again. |
| `restored` | 412 | The data was restored from a backup since you read it; sync again. |
| `payload_too_large` | 413 | The request body is too large. |
| `props_too_large` | 413 | A node's `props` are too large. |
| `unsupported_media_type` | 415 | The request body must be `application/json`. |
| `precondition_required` | 428 | A write needs `If-Match`, or `If-None-Match: *` to make a node. |
| `rate_limited` | 429 | Too many login attempts. Has `Retry-After`. |
| `internal` | 500 | Something went wrong on the server. |
| `unavailable` | 503 | The service is busy or not ready; try again soon. Has `Retry-After`. |
| `timeout` | 504 | The request took too long. |
| `error` | other | The request could not be completed. |

A request the server refuses before Techo sees it, such as a malformed target, gets a
bare status and no body in this format.

**Every refusal of Techo's has a `code` from this table,** on every route:
`move-children` and a tag's `rename` and `remove` too, which have no
[echo](#the-echo) to go by. A `4xx` without one, a proxy's say, is not
Techo's: Techo did not judge the request. A `code` alone does not prove
the answer is Techo's.

**A `404` is Techo's only with the code `not_found` or `unknown_request`.**
Any other `404` does not tell you a node is gone.

**When Techo is busy:**

- **A `503`'s `Retry-After` is a whole number of seconds.** A `503` may be
  about one kind of request (a write that had to wait too long, too many
  logins at once), but waiting that long on every route is always safe.
- **Only a login is answered `429`.**
- **To learn whether Techo answers again, read
  [`GET /v1/changes/latest`](#changes).** `/health` says only that the
  process is up: it does not ask the database.

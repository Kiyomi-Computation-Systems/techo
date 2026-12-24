# Running Techo

Techo is one program. It is the server and the admin tool.

## What it needs

libsodium 1.0.18 or later, on the machine. Techo uses it for hashing and random
bytes. Without it, every command (`migrate`, `serve`, even `version`) stops at
the start with the library's own message and a non-zero status. Install the
package, then run it again.

SQLite 3.44 or later, built with FTS5, its full-text search. Most builds
have it.

On Linux, glibc 2.33 or later, for `backup` and `restore`. On an older
one they stop with a line that names the missing call.

## Prepare the database

```sh
TECHO_DB_PATH=/var/lib/techo/techo.db make run ARGS=migrate
```

It makes the file if it is missing, and brings it to the schema this Techo
expects. The directory must exist.

```
converted the database to WAL
applied migration 1
the database is at version 1
```

Run it:

- before the first start;
- after each upgrade;
- after restoring a backup older than this Techo ([restore](#back-up-and-restore)
  says when).

**Stop the server first** ([Upgrading](#upgrading) says what happens if you
do not). Running it twice is safe: the second run prints `nothing to do`.

It exits 0 when the database is ready, and 1 when it is not:

| It says | What it means |
|---|---|
| `refused: this binary is older than the database` | A newer Techo made this file. Use that one. |
| `refused: not Techo's database` | The file belongs to another program. It was not changed. |
| `busy` | Something else holds the file: another `migrate`, or a reader. It can take 20 seconds to say so. Run it again. |
| `failed` | A migration did not apply. The line says why. |
| `the database's version is unknown` | The last step failed part way. Run it again. |
| `cannot open the database` | The line says why. Often the path, the directory or the permissions. |

A failed migration is undone, and the file stays at the version before it.

If it says `an interrupted write is still in the database`, the file was
copied by hand while something was writing it. Open it once with
`sqlite3 FILE 'select 1'`, then run `techo migrate` again.

If it says `the file is a copy or a backup that did not finish and holds
nothing`, believe it: do not open it with `sqlite3`, which would empty it.
Make the backup again with [`techo backup`](#back-up-and-restore).

Migrations only go forward. To undo one, restore a backup.

## Start it

```sh
TECHO_DB_PATH=/var/lib/techo/techo.db make run ARGS=serve
```

It prints `listening 127.0.0.1 8080` once it is ready.

It will not start on a database that is missing, empty, behind, newer than
it, not in WAL mode, not its own, or that it may not write. It says which, and exits with status 1. Most of the time the
answer is to run `techo migrate`.

## Make an account

Nobody signs up over the API. You make accounts at the command line:

```sh
printf 'correct horse battery\n' | TECHO_DB_PATH=/var/lib/techo/techo.db \
  make run ARGS='user add --username ada --email ada@example.com'
```

```
added ada ada@example.com 0193a5c0-7b1e-7000-8000-0123456789ab
```

The password is **never** an option: it would show in `ps`. Techo reads it from
standard input.

- At a terminal it asks twice, and shows nothing as you type. The two must match.
  It needs `stty` to hide what you type. Without it the command refuses, so pipe
  the password in.
- From a pipe or a file it takes the first line. It drops one `\r` at the end.
- **Spaces are part of the password,** at the start and end too. An empty line is refused.

The rules:

| | Rule |
|---|---|
| username | 1 to 32 characters: lowercase letters, digits, `_` and `-`. It starts with a letter or digit. |
| email | One `@` with text on each side, no spaces, 254 bytes at most. It is kept in lower case. |
| password | 8 characters or more, and 1,024 bytes at most. |

Then the person can [log in](api.md#log-in).

To set a new password (a forgotten one), or to cut off every device at once:

```sh
printf 'a brand new password\n' | TECHO_DB_PATH=/var/lib/techo/techo.db \
  make run ARGS='user password --email ada@example.com'
```

```
password set for ada@example.com; 1 key revoked
```

It **revokes every key** of the account. Each device must log in again.

A device that keeps trying the old password uses up the email's 5 tries, and the new
password then gets a `429` too. Wait 15 minutes, or restart the server to clear the
counts.

Both commands work while the server runs. Run them where the database file is.

| Status | Meaning |
|---|---|
| `0` | Done. |
| `1` | Refused, with a line on standard error: a name or email already taken, a bad value, no such email, no password given, or the database is missing, not migrated or busy. |
| `2` | The command line or a setting is wrong. For a bad command line the usage is printed. |
| `255` | Stopped with Ctrl-C at the password prompt. The echo is restored. |

A refused command changes nothing. `user add` on a missing or unmigrated file makes
no file: run `techo migrate` first. Both commands look at the name, the email and
the database before they ask for the password.

## The request log

Each request Techo answers writes one line to standard output, when its answer ends:

```
request method=GET path=/v1/keys status=200 ending=written ms=4 db_ms=1 account=0193a5c0-7b1e-7000-8000-0123456789ab address=203.0.113.9
```

| Field | What it is |
|---|---|
| `method`, `path` | What was asked. |
| `status` | The status the client got. `-` if Techo never answered. |
| `ending` | How the answer ended: `written` is the normal one. |
| `ms` | How long the request took. |
| `db_ms` | How long the database part took, queue included. `-` if it had none. |
| `account` | The account's id, once Techo had checked the key. That includes a `500` or `504`. `-` with no key or a bad one, and when the request never got that far: still queued, or waiting for the write lock. Such a write may still commit afterwards. A login shows the account only when the password matched. |
| `address` | The client's address. Behind proxies, with [`TECHO_BEHIND_PROXY`](#behind-a-proxy) set, it is the entry Techo takes from `X-Forwarded-For`. Otherwise, or when that entry is no address, it is whoever connected. |

Two other lines can appear:

- `request-refused 400 …`: the server refused the request before Techo saw it. There
  is no `request` line for it.
- `handler-failed …`: beside a `500`'s `request` line, with what went wrong.

A field with nothing to show is `-`. The line never holds a query string, a
header or a body, so it never holds a key.

## Login limits

Login is limited so nobody can guess a password:

- **5 tries for one email**, and **20 tries from one address**, in 15 minutes.
- A good login counts toward the address's 20 as well. Only the email's count is
  cleared by it.
- The window starts at the first try. The next try after the limit is a `429` with
  `Retry-After`.
- A good login clears the email's count.

The counts live **in memory**. So:

- A restart forgets them.
- Two servers on one database file each keep their own. **Run one `serve` for each
  database file.** Nothing enforces it.

Two costs you should know about:

- Anyone who knows an email can send 5 wrong tries and block **new** logins for
  that email for 15 minutes. Keys already issued keep working.
- Someone with many addresses can fill the table of 10,000 counts, and block every
  login for a while. Techo logs one `limiter full=1` line when that happens. A login
  then gets a `429` with `Retry-After: 60`.

The address is the one that connected, unless you [tell Techo about your
proxies](#behind-a-proxy).

## Behind a proxy

If a proxy (nginx, a load balancer, a CDN) sits in front of Techo, every request
seems to come from the proxy. Techo limits logins by address, so it needs the
client's real address. A proxy writes that into the `X-Forwarded-For` header.
`TECHO_BEHIND_PROXY` says how far to trust it.

**The number is how many proxies you run in front of Techo that add to
`X-Forwarded-For`.** `0` (the default) means none: Techo uses the address that
connected and ignores the header.

Each proxy **appends** the address that connected to it. So the header is a list,
the oldest on the left, and the entry Techo takes is the Nth from the **right**.
That is the one entry no client can write: your own proxy wrote it.

**How to count:** list what a request passes through between the client and Techo.
Count each hop that adds to the header. Do not count Techo.

### One proxy (nginx)

```
client 203.0.113.9  ->  nginx  ->  Techo
```

nginx adds the client's address, with `proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;`.
Techo receives:

```
X-Forwarded-For: 203.0.113.9
```

Set `TECHO_BEHIND_PROXY=1`. Techo takes the 1st from the right: `203.0.113.9`.

If the client sends its own `X-Forwarded-For: 1.2.3.4`, nginx appends and Techo gets
`1.2.3.4, 203.0.113.9`. The 1st from the right is still `203.0.113.9`. The lie is
ignored.

### A CDN in front of a proxy

```
client 203.0.113.9  ->  CDN edge 198.51.100.7  ->  nginx  ->  Techo
```

The CDN adds the client. nginx adds the CDN's address. Techo receives:

```
X-Forwarded-For: 203.0.113.9, 198.51.100.7
```

Two hops add to it, so set `TECHO_BEHIND_PROXY=2`. The 2nd from the right is
`203.0.113.9`: the client. (With `1` you would take `198.51.100.7`, the CDN, and
every visitor would share one count.)

### What goes wrong

- **The number is too low.** Techo takes a proxy's address, not the client's. Every
  client shares one count, and **20 tries of any kind, good logins too, lock everyone
  out** for 15
  minutes. With `0` behind a proxy, that is the proxy's own address.
- **The number is too high, or Techo's port can be reached directly.** A client can
  write its own address into the header, and a different one on each try, to dodge
  the per-address limit. Put Techo where only your proxy can reach it
  (`CHEZ_HTTP_HOST=127.0.0.1`, or a firewall).
- **A proxy that replaces the header** (it writes one entry and drops what came
  before) hides every hop before it. Techo sees a list of one. So count that proxy
  as the **only** hop, and you get the address that proxy saw. If a CDN sits in
  front of that proxy, that address is the CDN's, and the client is lost. Set the
  proxy to append instead. Check what yours does: send `X-Forwarded-For: 1.1.1.1`
  and look at what arrives.
- **A CDN that can be bypassed.** If people can reach your proxy without going
  through the CDN, the header has one entry fewer than you counted, and the 2nd from
  the right is the client's own forgery. Allow only the CDN's addresses to reach the
  proxy, or count only what you can force.

### What Techo understands

- An entry with a port (`203.0.113.9:5555`) or brackets (`[2001:db8::1]`,
  `[2001:db8::1]:443`) is read as the address alone.
- A list with fewer entries than the number, or an entry that is not an address
  (`unknown`, a host name), falls back to the address that connected. Behind a proxy
  that is the proxy's: everyone then shares one count.
- The `Forwarded` header is **not** read, only `X-Forwarded-For`.
- An IPv6 client is counted by its `/64`: two addresses in the same `/64` share a
  count. IPv4 addresses are counted one by one.
- The [request log](#the-request-log)'s `address` is the same address the login
  limit counts: the client's when the number finds one, else whoever connected.
  So a wrong number shows up in the log: every line with the proxy's own address
  means it is too low.

A number that is not `0` to `8` stops Techo before it listens, with status 2. The
line names `TECHO_BEHIND_PROXY`, not what you wrote.

## Memory

A login checks the password with Argon2, which is slow and large on purpose. Each
login hashes with **64 MiB**, one at a time, in about 50 ms. A wrong password costs
twice that: Techo also does one more hash so a wrong email and a wrong password take
the same time.

- Up to 8 hashes wait in a queue: 8 good logins, or 4 wrong ones, since a wrong one
  hashes twice. When it is full the next login gets a `503` with `Retry-After`.
- If the machine is short of memory, a login may answer `503`. Under a container
  limit the kernel may kill the process instead, with no line in the log.
- **Give a container 256 MiB.** The server uses about 50 MiB idle and about
  125 MiB while it checks a login. Every `techo` command run in the same
  container counts against the same limit: 50 MiB each, and 110 MiB for
  `user add` or `user password`. At 192 MiB a `user add` during a login got
  the server killed.

## Disk

Three files live side by side: the database, `-wal` and `-shm`.

- **Deleting a node does not shrink the database file.** The space is wiped and
  used again by later writes.
- **Every change is kept** for the feed: about 60 bytes each, 58 MiB a
  million. Nothing removes them.
- **The search index takes room too:** from two thirds to all of the size of your
  nodes' text.
- **The `-wal` file can grow for a moment** by the size of a deleted node's
  history, then shrinks back to 16 MiB. Keep that much room free: a node with
  200 MiB of history needs 200 MiB more while it is deleted.
- **A large delete holds every other write** while it runs: about half a second
  for 200 MiB on a quiet disk, three times that on a busy one. Reads carry on.
- **Deleting a node with very many links is the same kind of write,** and
  nothing caps how many a node has. Measured: 0.2 s for 110,000 links, 2.6 s
  and 360 MB of `-wal` for 1 million, 6 s and 500 MB for 3 million. Every
  account's writes wait meanwhile. Past 10 seconds the answer is a `504`, and
  the delete still finishes.
- A deleted node's text is overwritten in the database file at once, but for
  its words in the search index: they stay until
  [a rebuild](#the-search-index) with the server stopped. The text can stay
  in the `-wal` until the next write, and it stays in any backup you took.
- **A backup is about the size of the database.** `techo restore` needs room
  for the database twice over, and each restore leaves the old database
  beside the new one until you remove it.

## Check it

```sh
curl http://127.0.0.1:8080/health
```

```json
{"status":"ok"}
```

Or, where there is no `curl`, as in the Docker image:

```sh
techo health
```

- It asks the server at `CHEZ_HTTP_HOST` and `CHEZ_HTTP_PORT`, the server's
  own settings. A server on `0.0.0.0` is asked at `127.0.0.1`.
- It prints `ok` and exits 0 when the server answers.
- It prints one line and exits 1 when it does not: nothing listens, no
  answer in 3 seconds, or an answer that is not a 200.
- It exits 2 on a `CHEZ_HTTP_HOST` or `CHEZ_HTTP_PORT` the server would
  refuse, and on `CHEZ_HTTP_PORT=0`: it cannot know which port the server got.
- It needs no `TECHO_DB_PATH`.

Both say only that the server answers. Neither looks at the database.

## In the Guix container

The container has its own environment and its own network. Set the variables
inside it, and check it from inside it too:

```sh
scripts/guix-env sh -c 'TECHO_DB_PATH=/var/lib/techo/techo.db make run ARGS=serve'
```

`curl` on the host cannot reach a server in the container.

## Run it in Docker

The image holds Techo and nothing to manage it with: no shell at `/bin/sh`,
no `curl`. It runs as user 10001, keeps the database in `/data`, and
listens on port 8080. It is for amd64.

**Get it.** A built image is at
`ghcr.io/kiyomi-computation-systems/techo:0.0.0`. The commands below call
it `techo:0.0.0`, so give it that name:

```sh
docker pull ghcr.io/kiyomi-computation-systems/techo:0.0.0
docker tag ghcr.io/kiyomi-computation-systems/techo:0.0.0 techo:0.0.0
```

If the pull is refused, the package is not public yet: `docker login
ghcr.io` with an account that may read it, or build the image.

**Or build it** (on a machine with Guix and Docker):

```sh
make image
```

**First run:**

```sh
docker volume create techo-data
docker run --rm -v techo-data:/data techo:0.0.0 migrate
printf 'a long password\n' | docker run --rm -i -v techo-data:/data techo:0.0.0 \
  user add --username ada --email ada@example.com
```

**Start it:**

```sh
docker run -d --name techo \
  -v techo-data:/data -v techo-backups:/backups \
  -p 127.0.0.1:8080:8080 \
  --memory 256m --memory-swap 256m \
  --stop-timeout 30 --restart unless-stopped \
  --log-opt max-size=10m --log-opt max-file=3 \
  techo:0.0.0
```

Or with Compose:

```yaml
services:
  techo:
    image: techo:0.0.0
    restart: unless-stopped
    ports: ["127.0.0.1:8080:8080"]
    volumes: [data:/data, backups:/backups]
    mem_limit: 256m
    memswap_limit: 256m
    stop_grace_period: 30s
volumes:
  data:
    name: techo-data
  backups:
    name: techo-backups
```

**Admin commands** run in the server's container:

```sh
docker exec techo techo health
printf 'another long password\n' | docker exec -i techo techo user add --username bob --email bob@example.com
docker exec techo techo backup /backups/techo-2026-11-30.db
```

- **Pipe the password in,** with `-i` and without `-t`. The image has no
  way to hide what you type, so at a terminal `user add` refuses.

**Restore** with the server stopped, in a container of its own:

```sh
docker stop techo
docker run --rm -v techo-data:/data -v techo-backups:/backups techo:0.0.0 \
  restore /backups/techo-2026-11-30.db
docker start techo
```

- [The deal](#restore) holds here too. Restore refuses while a server runs
  on the volume, from any container.
- **Restore cannot see a program outside its own container.** Before a
  restore, stop everything else that has the volume: another container, a
  `sqlite3` on the host.

**Upgrade** to an image `NEW`:

```sh
docker exec techo techo backup /backups/before-upgrade.db
docker stop techo && docker rm techo
docker run --rm -v techo-data:/data NEW migrate
```

Then start it as above, with `NEW`. An older image refuses a database a
newer one migrated.

What to know:

- **One server a volume.** Nothing stops a second one. One-off commands
  beside the server are fine, but stop it for `migrate` and `restore`.
- **Mount a directory at `/data`, never the database file alone.** The
  database has files beside it, and the lock is the directory's.
- **A fresh named volume at `/data` or `/backups` belongs to user 10001.**
  A directory you bind from the host does not: give it to 10001, or run
  with `--user` as its owner.
- **Memory:** 256 MiB, [as above](#memory).
- **Stopping:** `docker stop` is a clean stop. Give it 30 seconds, as the
  lines above do: Docker's own 10 can cut a request in hand. `--init` is
  not needed.
- **Health:** the image runs `techo health` every 30 seconds, and
  `docker ps` shows the result. It says the server answers,
  [no more](#check-it). Each check writes one line in the request log.
- **Addresses:** a client keeps its address through a published port. One
  that comes through the host's own loopback, as from a proxy on the host,
  shows as Docker's gateway: [set `TECHO_BEHIND_PROXY`](#behind-a-proxy),
  and publish on `127.0.0.1` as above so nobody reaches Techo past the
  proxy. A port published on every address is open past most host
  firewalls.
- **A read-only root works:** `--read-only --tmpfs /tmp`. Techo writes to
  the volumes, and SQLite may put a large sort in `/tmp`.
- **Not tested:** Docker Desktop, rootless Docker, Podman, Kubernetes, a
  volume on a network disk.

## Stop it

Send it SIGTERM, or press Ctrl-C. It finishes the requests in hand, prints
`stopped`, closes the database, and exits.

- It waits up to 10 seconds for requests in hand (`CHEZ_HTTP_DRAIN_TIMEOUT`).
- Then it waits for a write that is still running, however long that takes.
- So give it 30 seconds before you kill it. Docker's default is 10: set
  `stop_grace_period: 30s`.

A second SIGTERM or Ctrl-C while it waits for that write kills it at once.

Killing it is safe. A write that was running is either all there or not there
at all. The next start takes a moment longer.

## Upgrading

In this order:

1. Stop the server.
2. Back it up: [`techo backup`](#back-up-and-restore). The new Techo's
   `backup` reads an older database.
3. Run the new `techo migrate`.
4. Start the new `techo serve`.

**If `migrate` runs while an old server is still up,** the migration succeeds
and the old server stops using the database. It will not read or write a
schema it does not know.

How to tell:

- every request that needs the database gets `503`;
- `/health` still says `ok`, because it does not touch the database;
- the server prints this, once:

```
database moved: the file is at version 3 and this server expects 2; a newer techo migrate ran beside it; database requests get 503 until the newer techo serves
```

The cure: stop the old server and start the new one. No data is lost.

**Upgrading to search (migration 8)** builds the search index from every
node: about 20 seconds for 200,000 notes. It needs free disk for the index,
up to the size of your nodes' text, and as much again for the
`-wal`, which grows until the migration ends.

**Upgrading to the change feed (migration 9)** adds two columns to the
log of changes: about a second for 6 million changes. Links made
before it show in [the feed](api.md#changes) with `link: null`.

**Upgrading to the restore mark (migration 10)** is instant. Every
[feed](api.md#changes) cursor saved before it gets one `410`, so each
syncing client syncs again once.

**Upgrading to request IDs (migration 11)** adds one column and one index
to the log of changes. A write that landed on the old Techo kept no
[request ID](api.md#request-ids). A client that sends it again after the
upgrade is told it did not land. So:

- **let clients finish, or stop them, before you stop the old server;**
- a careful client asks a person about such a write rather than guess.

Putting back a backup taken before this upgrade loses the IDs of every
write since, as it loses the writes.

## Back up and restore

### Back up

```sh
TECHO_DB_PATH=/var/lib/techo/techo.db make run ARGS='backup /backups/techo-2026-11-30.db'
```

```
backed up to /backups/techo-2026-11-30.db: 1204 nodes, 8437760 bytes
```

- **The server may keep running.** No request waits. The backup is the
  database at one moment.
- **The backup is one file.** It appears under its name only when it is
  whole. `backup` never replaces a file: pick a new name each time.
- **A backup may hold the words of deleted nodes,** in the search index's
  part of the file. Add `--scrub` to leave them out. It takes about three
  times as long (5 s against 2 s for 200 MB).
- If it is killed part way, it leaves `PATH.<numbers>.part`, and perhaps a
  `-journal` beside it. Delete them.
- **It refuses while a restore runs,** as `serve` and every other command
  do. Run it again afterwards.
- Run with the server stopped, it leaves an empty `-wal` and `-shm` beside
  the database. They are harmless.

| Status | Meaning |
|---|---|
| `0` | Done. |
| `1` | Refused or failed, with a line on standard error. No file named `PATH` was made. |
| `2` | The command line or a setting is wrong. |

| It says | What it means |
|---|---|
| `PATH is already there: backup never replaces a file` | Pick another name. |
| `the directory DIR does not exist` | Make it first. |
| `the database file is missing` / `is empty` | Check `TECHO_DB_PATH`. |
| `not Techo's database` | The file belongs to another program. |
| `PATH is the database's own -wal file` (or `-journal`, `-shm`) | Pick a name that is not beside the database under its name. |
| `a techo restore is running on this database: wait for it to finish` | Run it again when the restore is done. |
| `--scrub needs version 8 or later` | The database is from before search. Back up without `--scrub`. |
| `--scrub needs a techo that knows it` | The database is newer than this Techo. Back up without `--scrub`, or use the newer one. |

### Restore

**The deal.** Restore keeps Techo's own commands apart. Everything else
that has the database open is yours to stop.

- **Restore's part:**
  - it refuses while a server, or any other `techo` command, runs on the
    database;
  - it keeps the old database, and never changes the backup;
  - killed part way, it is finished by running it again.
- **Your part:**
  - stop the server;
  - close every other program that has the database open, an idle
    `sqlite3` shell too;
  - keep one database in a directory, on a local disk.

Then:

```sh
TECHO_DB_PATH=/var/lib/techo/techo.db make run ARGS='restore /backups/techo-2026-11-30.db'
```

```
restored /backups/techo-2026-11-30.db to /var/lib/techo/techo.db
the old database is at /var/lib/techo/techo.db.before-restore-20261130T101346.123Z
```

- **The old database is kept,** under the name the second line gives. A
  `-wal` and a `-shm` may sit beside it: delete all three together, when
  you are sure. To undo a restore, copy that one file (not its `-wal` or
  `-shm`: it holds everything) to another name and restore the copy.
- **The backup file is not changed.** You can restore it again.
- **How it keeps Techo's commands apart:** each holds a lock on the
  database's directory while it runs, and restore wants it alone. Run it
  as the user the server runs as.
- **Why one database in a directory:** the lock is the directory's, so a
  server on another database there blocks a restore too.
- **Why a local disk:** some network disks cannot lock a directory.
  Restore says so and goes on, and then two restores at once are not kept
  apart.
- **Why every other program must close the file:** one left open can
  write the old database's pages beside the restored file later, and
  damage it.
- **Restore looks for such programs, as a seatbelt.** It refuses and
  names each by its process id. It is not a promise. It cannot see:
  - another user's programs, unless it runs as root (and in a container
    root needs more: `--cap-add SYS_PTRACE`);
  - a program outside its container: on the host, or in another one;
  - a program that opens the file in the instant after it looked.
- **The restored file keeps the old file's permissions.** Run as root, it
  keeps the owner and group too. With no old file, it gets the usual ones.
- **A link is kept.** If `TECHO_DB_PATH` is a link, restore works beside
  the file it leads to and leaves the link alone.
- If the last line says `run techo migrate`, the backup is older than this
  Techo. Run [`techo migrate`](#prepare-the-database), then start the server.
- If it is killed part way, run it again. It starts over from the backup
  and removes the unfinished copy (`techo.db.<numbers>.<letters>.part`).
  Every run lists the databases earlier runs set aside. The time in each
  name (UTC) tells them apart: the oldest of them is the database from
  before the first try.
- A killed restore may leave a `-shm`, `-wal` or `-journal` under a
  `.before-restore-` name with no database beside it. It holds nothing:
  delete it.
- **Never copy a backup over the database by hand.** A leftover `-wal`
  beside it can corrupt the copy, and a running server keeps writing to the
  file it had.

| Status | Meaning |
|---|---|
| `0` | Done. |
| `1` | Refused or failed, with a line on standard error that says where the old database is when it is not in its place. |
| `2` | The command line or a setting is wrong. |

| It says | What it means |
|---|---|
| `another techo command is using a database in DIR` | A server, a backup, a migrate or another restore is running there. Stop the server, or wait. |
| `the database is in use: stop the server first` | Another program has the file open and is using it. |
| `is open in another program (pid 123)` | That program has the file open. Stop it, then run restore again. |
| `cannot see which programs have ... open: restore goes on` | Not an error. This system has no `/proc` (macOS has none). Make sure nothing else has the file open. |
| `the directory DIR cannot be locked here: restore goes on` | Not an error. This disk cannot lock a directory, so restore checks the database's own lock only. Make sure nothing else is running. |
| `changed while restore ran` / `went away while restore ran` | Something else replaced or moved the database. Run restore again. |
| `cannot write the directory DIR` | Run it as a user who may write there. |
| `cannot write ..., so cannot tell whether a server holds it` | Run it as the server's user. |
| `...-wal is left` / `...-journal is left` | A stray file sits beside the database's path. Move it away, then run restore again. |
| `...-wal is beside it: restore a file techo backup made` | The backup was copied by hand from a live database. Use a `techo backup` file. |
| `is not a Techo database` / `holds another program's database` | Wrong file, or wrong `TECHO_DB_PATH`. |
| `newer than this binary's` | The backup came from a newer Techo. Restore it with that one. |
| `fails its check` | The backup is damaged. Use another. |
| `was set aside by an earlier restore` | Copy it to another name, then restore the copy. |

### A restore and syncing clients

A client that follows [the feed](api.md#changes) holds a cursor. After
`techo restore`, every cursor gets a `410`, and each client syncs again
from the start. So no client keeps a note the server lost.

- This happens even when the restore lost nothing, and when you move the
  database to another machine by backup and restore.
- A database swapped in by hand does not promise it. Use the command.

## The search index

[Search](api.md#search) reads an index inside the database file. Every
write keeps it up to date. To build it again from the nodes:

```sh
TECHO_DB_PATH=/var/lib/techo/techo.db make run ARGS='search rebuild'
```

```
the search index is rebuilt: 1204 nodes
```

Run it:

- **to wipe a deleted node's words from the file.** A deleted node is gone
  from search at once, but its words' bytes can stay in the index's part of
  the file. **Stop the server first:** only then does the rebuild leave none.
- **after upgrading SQLite** to a version that splits text into words
  another way: the old index would go wrong at the next change. If you are
  not sure, rebuild. It is always safe.
- if search misses a node it should find, or answers `500`.

It may run while the server runs. Searches answer from the old index until
it is done. Writes wait for it, and those that wait too long get a `503`:
send them again. It takes about as long as the upgrade did, and needs the
same room.

| Status | Meaning |
|---|---|
| `0` | Done. It says how many nodes it indexed. |
| `1` | Refused, with a line on standard error: the database is missing, not migrated, not writable, busy, or migrated under it. |
| `2` | The command line or a setting is wrong. |

## When a request fails

| Status | What it means | Retry? |
|---|---|---|
| `503` with `Retry-After` | Techo did not do it: it is busy, stopping, or the database moved (above). | Yes, later. |
| `504` | It took too long. A read in progress was stopped. A write was not: it may or may not have happened, the log line says `504`, and the write can still land after it. | Yes: a write is safe to send again. |
| `500` | Something broke. A write may or may not have happened. | Yes, once; then look at the log. |

If the log says `database unavailable: a connection was closed after a failed
rollback`, restart Techo.

**A read stops when nobody waits for it.** At its `504`, or when its client
hangs up, Techo interrupts the read and its thread is free within
milliseconds. A prefix search can run on for up to half a second, measured with
200,000 notes, before the interrupt reaches it; a read waiting for a lock
waits it out. A write is never stopped.
No log line is added.

## Settings

Every setting is an environment variable. There is no configuration file.

| Variable | Needed | What it is |
|---|---|---|
| `TECHO_DB_PATH` | yes | Where the database file lives. An absolute path to a file. It may be a link to the file. A link to nothing is refused: `TECHO_DB_PATH is a link to nothing`. |
| `TECHO_DB_READERS` | no | How many threads read the database: 1 to 16. Default `2`. One more thread always writes. A read is stopped once nobody waits for its answer ([above](#when-a-request-fails)). |
| `CHEZ_HTTP_HOST` | no | The address to listen on. Default `127.0.0.1`. |
| `CHEZ_HTTP_PORT` | no | The port. Default `8080`. `0` picks a free one, and the `listening` line says which. |
| `TECHO_BEHIND_PROXY` | no | How many proxies sit in front and add to `X-Forwarded-For`: `0` to `8`. Default `0`. [Read this section first](#behind-a-proxy) if you run one. |

A setting that is missing or wrong stops Techo before it listens. It says
which one, and exits with status 2. A port that is already in use is not a
wrong setting: the server's own error is printed, and the status is 1.

## Commands

| Command | What it does |
|---|---|
| `techo migrate` | Prepares or upgrades the database. |
| `techo serve` | Runs the server. |
| `techo user add --username NAME --email EMAIL` | Makes an account. The password is read from standard input. |
| `techo user password --email EMAIL` | Sets a password and revokes the account's keys. |
| `techo search rebuild` | Builds the search index again. See [the search index](#the-search-index). |
| `techo backup PATH [--scrub]` | Copies the database to `PATH`. The server may run. See [back up and restore](#back-up-and-restore). |
| `techo restore FILE` | Puts the backup `FILE` in place. Stop the server first. |
| `techo health` | Asks the running server's `/health`. See [check it](#check-it). |
| `techo version` | Prints the version. |
| `techo help` | Lists the commands. |

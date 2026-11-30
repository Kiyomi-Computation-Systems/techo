# 0009: Twelve-factor, one binary, in a container, with the database on a volume

Date: 2026-11-22
Status: accepted (owner, 2026-11-22, in the planning discussion)
Plan: [the outline](../outline.md) §10

## Context

- The owner deploys Docker containers, with SQLite files kept outside the container.
- `AGENTS.md` asks for the 12 Factor Apps philosophy.

## Decision

1. **All configuration comes from the environment.** There is no configuration file.
2. **One binary is the server and the admin CLI:** `techo serve`, `techo user add`,
   and the rest.
3. **SQLite runs in WAL mode.** The database's directory is the mounted volume, so its
   `-wal` and `-shm` files sit beside it.
4. **Backup is a CLI command** that runs `VACUUM INTO`, safe while the server runs.
5. **Migrations run from the CLI.**
6. **The server logs to standard output.**

## Consequences

- The server's host and port are chez-http-server's own variables, `CHEZ_HTTP_HOST`
  and `CHEZ_HTTP_PORT`. Techo does not rename them.
- The Docker image is slice 9.

## Amendment, 2026-11-24: the request log

Status: accepted (owner, 2026-11-24, as slice 3's D10, offered and not objected to)

- **One line a request,** on standard output, when its answer ends: the method, the
  path, the status, how the answer ended, the time taken, the time the database took,
  the account, and the peer's address.
- **Never in it:** a query string, a header or a body. So never a key.
- It is one write, from the loop's thread (ADR-0013).

## Amendment, 2026-11-25: the proxy count, and one server a file

Status: accepted (owner, 2026-11-24, as slice 3's D13 and D14: "make it a count of
proxies, well documented")

- **`TECHO_BEHIND_PROXY=N` says how many proxies stand in front.** The client's
  address for the login limit is then the Nth from the end of `X-Forwarded-For`.
  Unset or `0`, it is the peer's. Anything but 0 to 8 refuses to start, exit 2.
- An entry may carry a port or brackets. One that is still no address, or a list
  shorter than N, gives the peer's address.
- Too low a number puts every client on the proxy's count. Too high, or a port that
  can be reached past the proxy, lets a client write its own address.
- **Run one `techo serve` for each database file.** The database is safe with two,
  but each keeps its own login counts. Nothing enforces it.
- **The request log's `address` is that same address** (owner, 2026-11-25: "show the
  client's address when possible"): the client's when the count finds one, else the
  peer's.

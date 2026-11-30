# 0001: Techo runs on Linux, on the Kiyomi Chez stack

Date: 2026-11-22
Status: accepted (owner: `AGENTS.md`, and the planning discussion of 2026-11-22)
Plan: [the outline](../outline.md) §11

## Context

- Techo is deployed as a Docker container on the owner's Linux server.
- The owner's libraries cover HTTP, SQLite, an HTTP client and threading macros, and
  each already pins its toolchain in a Guix container.
- circuit sets the floor: Chez Scheme 10.4.1, threaded, and libuv 1.48.

## Decision

1. **Linux only.** CI runs on Linux. No macOS runner is ever set up.
2. **Chez Scheme 10.4.1 or later, threaded.** The code stays close to R6RS where that
   is free.
3. **The stack:**
   - circuit, on chez-http-server, for HTTP;
   - chez-sqlite3 for the database;
   - chez-curl for the integration tests, and later for an object store;
   - threading for its macros;
   - SRFI-64, from chez-srfi, for the suites;
   - chez-sodium for hashing and random bytes;
   - unique-id for ids.
4. **Akku 1.2.0 manages what the Akku index holds.** On 2026-11-22 it holds threading,
   chez-srfi, chez-http-server and what that brings, and jsonparse. It does not hold
   circuit, chez-sqlite3, chez-curl, chez-sodium or unique-id.
5. **Builds and tests run in a pinned Guix container with no network**, through
   `scripts/guix-env`, as the siblings' do.

## Consequences

- How the five libraries outside the index are fetched and pinned is ADR-0011.
- chez-sodium and unique-id are new. Techo's auth slice waits on the first, its node
  slice on the second.

## Amendment, 2026-11-24: the Makefile also runs on macOS, for development

Status: accepted (owner, 2026-11-24: "the Makefile should support macOS for
development. We can periodically test on the mac by hand (do not setup a CI runner)")

- **Techo still runs on Linux only.** That is what ships and what CI tests.
- **The Makefile's everyday targets also work on macOS:** `submodules`, `deps`,
  `test`, `run`, `clean`, `help`. The owner tests there by hand, now and then.
- **No macOS CI runner,** as before.
- **What it does not cover:** the Guix container, `check-pins` and `fetch` (GNU
  `diff`), and chez-sodium's own search for libsodium, which is Linux only
  (its ADR-0010): on macOS `CHEZ_SODIUM_LIBRARY` names the library.

## Amendment, 2026-11-27: jsonparse and chez-uri are the server's own

Status: accepted (owner, 2026-11-27, as slice 6's P12)
Plan: [slice 6](../2026-11-27-slice-6-kinds-and-props.md)

- **`src/` may import `jsonparse` and `chez-uri`.** Both come from the Akku
  index and were in `Akku.lock` already, as circuit's and chez-http-server's
  own. No pin moves.
- **Why:** stored props are read back and written in one canonical form, and
  circuit's JSON reads a request and writes an answer only. A Contact's link
  must be a URI as RFC 3986 has it, and `uri-string?` judges that.

## Amendment, 2026-11-30: chez-libuv is the server's own

Status: accepted (owner, 2026-11-30, as slice 9b's I5)
Plan: [slice 9b](../2026-11-30-slice-9b-image.md)

- **`src/` may import `(libuv)`,** chez-libuv. It comes from the Akku index
  and is in `Akku.lock` already, as chez-http-server's own. No pin moves.
- **Why:** `techo health` is a client of the server's `/health`, so the
  image needs no `curl`. chez-libuv has the TCP client and the timer, and
  every command loads it today.
- **Only `(techo health)` imports it.**

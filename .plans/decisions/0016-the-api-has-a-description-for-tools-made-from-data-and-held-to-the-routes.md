# 0016: The API has a description for tools, made from data and held to the routes

Date: 2026-12-06
Status: accepted (owner, 2026-12-06, answering the slice 13 plan's Q1 to
Q12)
Plan: [the slice 13 plan](../2026-12-06-slice-13-openapi.md)

## Context

- **The API was described once, in prose:** [the guide](../../docs/api.md).
  A tool cannot read it: no client generator, no API browser.
- **A description nobody checks goes stale,** and a generated client
  trusts it. This project has no YAML reader, and the container has no
  Python or Node, so a hand-written file would be held by nothing.

## Decision

1. **`docs/openapi.yaml` describes the whole API** in OpenAPI 3.1.0:
   every route, header, body, answer and error code.
2. **The guide stays the contract.** Where the two differ, the guide wins
   and the description has a bug. The client's rules (request IDs, the
   restore mark, keeping a copy) are linked, not restated.
3. **The description is data,** one value in `tests/openapi.sls`.
   `make openapi` prints it as YAML. The file is committed, and
   `make check-openapi`, which CI runs, fails when it is not what the data
   prints. Nobody edits the YAML by hand.
4. **`tests/test-openapi.sps` holds the data to the build:**
   - every route and method the router serves is described, and every one
     described is served (circuit's `routes-table` on `app-routes`);
   - every error code a response names is `(techo errors)`'s, at that
     status;
   - for every status an operation lists, a real answer of the real app
     fits the described content type, schema and headers;
   - request bodies both ways: the guide's examples fit and are taken; a
     body the schema refuses is refused;
   - the YAML reads back equal to the data.
5. **A request is described as the server judges it; an answer is left
   open** to members added later.
6. **An outside linter is run by hand, not in CI.** It is no dependency.
7. **The server does not serve the file.**

## Consequences

- **A route, a status, a header or a member added to the server fails the
  suite until it is described.** That is the point.
- **A `pattern` is read by the suite, and so is a `format`.** The
  checker reads the two formats the file uses: `uuid`, and `uri` as the
  server's own judge takes one. Any other format fails. Chez has no
  regular expressions. chez-srfi, already there for SRFI-64, has SRFI
  115, whose patterns are s-expressions. `tests/openapi-pattern.sls`
  turns the few forms the description uses into those, and refuses any
  other form. No dependency was added. A pattern must never be narrower
  than the server: a generated client would refuse a valid value. An
  account's email has no `format` for that reason.
- **A request a test sends is held to the description too.** If the app
  did not answer `400`, each parameter sent must fit its schema and be
  one the operation names.
- **Prose in a description is held only by review.**
- `(techo app)` exports `app-routes`, the list it hands the router, so
  the suite can list it. circuit's pin moved to `45697ce` for
  `routes-table` ([circuit issue 60](https://github.com/Kiyomi-Computation-Systems/circuit/issues/60)).
- The linter reads an open object as closed when it checks examples, and
  warns. That is its default, not a fault here.

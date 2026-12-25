# 0017: A docs-only pull request runs the docs' checks, not every suite

Date: 2026-12-24
Status: accepted when its pull request is merged (the owner asked for the
work on 2026-12-24)
Plan: none; the change is this record, `scripts/ci/change-scope.sh`,
`tests/check-change-scope.sh` and `.github/workflows/ci.yml`

## Context

- **CI had one job that ran everything for every change:** 23 to 33
  minutes, most of it `make test`.
- **Fourteen pull requests in a row changed words only** (#48 to #61).
  Each waited half an hour for suites its diff could not reach.
- **Some docs are tested.** `tests/test-openapi.sps` reads `docs/api.md`,
  and `make check-openapi` holds `docs/openapi.yaml`. Ten suites read
  the eleven diagrams under `.plans/machines`.
- **`main` is not protected,** so no required check can be left pending
  by a step that does not run.

## Decision

1. **A pull request is `docs` or `full`.** `scripts/ci/change-scope.sh`
   says which, from the names of the files changed. It is pure: names in,
   one word out.
2. **`docs` needs every name to be docs-only:** a file under `docs/`, a
   file under `.plans/` but not `.plans/machines/`, or `CHANGELOG.md`.
3. **It fails closed.** No name, an unusual name, a `.` or `..` part, a
   diff that fails, a checkout that is no merge: each is `full`.
4. **A push to `main` is always `full`.**
5. **A `docs` run** builds as before and runs `check-help`,
   `check-suites`, `check-ci`, `check-makefile`, `check-openapi` and
   `make test SUITES=tests/test-openapi.sps`. It skips the other suites,
   `check-test-fails`, `check-program`, `check-pins` and
   `check-akku-lock`.
6. **One job, still named `linux`.** The steps are gated, not the job, so
   a check of that name always reports.
7. **A check holds the assumption.** `tests/check-change-scope.sh`, run
   by `make check-ci`, fails when a suite, script or library other than
   the docs run's names a docs-only path in quotes.

## Consequences

- A words-only change is checked in minutes, by what can see it.
- **A new reader of a docs-only file must be dealt with:** add its suite
  to the docs run and to the check's `READERS`, or make the path `full`
  in the script. The check says so when it fails.
- **The check reads text.** A path a suite builds at run time is not
  seen. Do not build one.
- A change to the script or the workflow is itself `full`.
- `main` still gets every suite after each merge, so a wrong `docs`
  verdict shows there, late but not never.
- If `main` is ever protected with `linux` required, nothing changes: the
  job always runs.

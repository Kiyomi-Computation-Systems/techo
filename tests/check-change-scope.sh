#!/bin/sh
# tests/check-change-scope.sh
#
# Holds scripts/ci/change-scope.sh, which CI asks what a pull request's
# changed files call for, and the one assumption its "docs" answer rests on.
#
# 1. The cases: each list of names, and the scope it must get. "docs" only
#    when there is at least one name and every name is a docs-only one;
#    "full" for everything else, an empty list and a name git quoted too.
#
# 2. The assumption: a "docs" run makes only tests/test-openapi.sps, so no
#    other suite, script or library may read a docs-only path. Every quoted
#    path under docs/, .plans/ or CHANGELOG in tests/, scripts/, src/,
#    techo.sps and the Makefile is put to change-scope.sh: a path it calls
#    "docs" must be in a file of READERS below. The diagrams under
#    .plans/machines are "full", so the suites that read them pass. This
#    reads text, not code: a path built at run time is not seen.
#
# It prints one line on a pass, or each fault on stderr. Exits 0 or 1.

set -u
cd "$(dirname "$0")/.." || exit 1
scope=scripts/ci/change-scope.sh
faults=0
nl='
'

# The files a "docs" run reads docs-only paths through.
READERS='tests/test-openapi.sps'

fault() { echo "check-change-scope: $1" >&2; faults=$((faults + 1)); }

# expect SCOPE NAMES     NAMES is the list, one name a line
expect() {
  got=$(printf '%s' "$2" | sh "$scope" 2>/dev/null) || got="exit $?"
  [ "$got" = "$1" ] || fault "wanted $1, got $got, for: $(printf '%s' "$2" | tr '\n' ' ')"
}

cases=0
while IFS='|' read -r want names; do
  [ -n "$want" ] || continue
  cases=$((cases + 1))
  expect "$want" "$(printf '%s' "$names" | tr ',' '\n')$nl"
done <<'CASES'
docs|docs/api.md
docs|docs/running.md
docs|docs/openapi.yaml
docs|CHANGELOG.md
docs|.plans/progress.md
docs|.plans/decisions/0017-x.md
docs|.plans/research/2026-11-22-loop-stall/run.sh
docs|docs/api.md,CHANGELOG.md,.plans/traps.md
full|.plans/machines/key.md
full|docs/api.md,.plans/machines/key.md
full|src/techo/nodes.sls
full|docs/api.md,src/techo/nodes.sls
full|tests/openapi.sls
full|Makefile
full|.github/workflows/ci.yml
full|scripts/ci/change-scope.sh
full|vendor/circuit
full|AGENTS.md
full|README.md
full|docs
full|docs/
full|xdocs/api.md
full|src/docs/api.md
full|CHANGELOG.md.sls
full|CHANGELOG
full|.plans
full|.plansx/a.md
full|"docs/caf\303\251.md"
full|docs/a b.md
full|docs/../Makefile
full|docs/./../src/techo/nodes.sls
full|./docs/api.md
full|/docs/api.md
CASES

# An empty list, and a list of one empty line: nothing was seen to change.
expect full ''
expect full "$nl"
# A last name with no newline after it is still read.
got=$(printf 'docs/api.md\nsrc/techo/nodes.sls' | sh "$scope" 2>/dev/null)
[ "$got" = full ] || fault "wanted full, got $got, for a last line with no newline"

# 2. No reader of a docs-only path outside READERS.
found=0
tmp=$(mktemp) || exit 1
grep -rnoE '"[^" ]*(docs/|\.plans/|CHANGELOG)[^" ]*"' tests scripts src techo.sps Makefile 2>/dev/null \
  | grep -v '^tests/check-change-scope\.sh:' | grep -v '://' > "$tmp"
while IFS=: read -r file line text; do
  found=$((found + 1))
  path=$(printf '%s' "$text" | tr -d '"')
  [ "$(printf '%s\n' "$path" | sh "$scope" 2>/dev/null)" = docs ] || continue
  case " $READERS " in
    *" $file "*) ;;
    *) fault "$file:$line reads $path, which a docs run does not test: add its suite to the docs run and to READERS, or make the path full" ;;
  esac
done < "$tmp"
rm -f "$tmp"
[ "$found" -ge 10 ] || fault "found only $found quoted docs paths: the search is broken"

[ "$faults" -eq 0 ] || exit 1
echo "check-change-scope: $cases lists and $found quoted paths hold"

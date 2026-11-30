#!/bin/sh
# `make check-program`: holds the one compiled program, one case each:
#
#   same-twice    two builds, each into a fresh directory, are byte-equal
#   version       the program prints this tree's version
#   no-path       it runs from an empty directory with no library path
#   migrate       it makes a database
#   serve         it listens, and `techo health` (the same program) says ok
#   stop          a SIGTERM ends it with exit 0 and `stopped`
#
# Needs CHEZ and LIBDIRS, which the Makefile passes. COMPILE names another
# compile script, for watching same-twice fail. Works under
# build/check-program, made afresh. Linux, and macOS by hand.
set -u

: "${CHEZ:?CHEZ is not set}" "${LIBDIRS:?LIBDIRS is not set}"
: "${COMPILE:=scripts/compile-program.ss}"

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root" || exit 2
work=$root/build/check-program
rm -rf "$work"
mkdir -p "$work/run" || exit 2

server=
fail() {
  echo "check-program: FAILED: $*" >&2
  [ -n "$server" ] && kill -KILL "$server" 2>/dev/null
  exit 1
}

# same-twice
for d in a b; do
  "$CHEZ" --script "$COMPILE" "$LIBDIRS" "$work/$d" > "$work/$d.log" 2>&1 || {
    tail -20 "$work/$d.log" >&2
    fail "the build did not finish (build $d)"
  }
done
cmp -s "$work/a/techo.so" "$work/b/techo.so" || fail "same-twice: two builds differ"

# The program, from an empty directory, with no library path of any kind.
program() {
  (cd "$work/run" && env -u CHEZSCHEMELIBDIRS -u CHEZSCHEMELIBEXTS \
     "$CHEZ" --program "$work/a/techo.so" "$@")
}

# version, no-path
want="techo $(sed -n 's/^ *(define techo-version "\(.*\)").*/\1/p' src/techo/version.sls)"
[ "$want" != "techo " ] || fail "version: cannot read src/techo/version.sls"
got=$(program version 2>&1) || fail "no-path: version exited non-zero: $got"
[ "$got" = "$want" ] || fail "version: wanted '$want', got '$got'"

# migrate
TECHO_DB_PATH=$work/run/techo.db
export TECHO_DB_PATH
program migrate > "$work/migrate.log" 2>&1 || { cat "$work/migrate.log" >&2; fail "migrate"; }
[ -s "$TECHO_DB_PATH" ] || fail "migrate: no database at $TECHO_DB_PATH"

# serve, on a port the system picks
(cd "$work/run" && CHEZ_HTTP_PORT=0 exec env -u CHEZSCHEMELIBDIRS -u CHEZSCHEMELIBEXTS \
   "$CHEZ" --program "$work/a/techo.so" serve) > "$work/serve.log" 2>&1 &
server=$!
port=
n=0
while [ $n -lt 100 ]; do
  port=$(sed -n 's/^listening [^ ]* \([0-9][0-9]*\).*/\1/p' "$work/serve.log" | head -1)
  [ -n "$port" ] && break
  kill -0 "$server" 2>/dev/null || { cat "$work/serve.log" >&2; fail "serve: it ended before it listened"; }
  sleep 0.1
  n=$((n + 1))
done
[ -n "$port" ] || { cat "$work/serve.log" >&2; fail "serve: no listening line in 10 seconds"; }

got=$(CHEZ_HTTP_PORT=$port program health 2>&1) || fail "serve: health exited non-zero: $got"
[ "$got" = "ok" ] || fail "serve: health said '$got'"

# stop
kill -TERM "$server"
n=0
while kill -0 "$server" 2>/dev/null; do
  [ $n -lt 300 ] || { cat "$work/serve.log" >&2; fail "stop: still running 30 seconds after SIGTERM"; }
  sleep 0.1
  n=$((n + 1))
done
wait "$server"
status=$?
server=
[ "$status" -eq 0 ] || { cat "$work/serve.log" >&2; fail "stop: exit $status after SIGTERM"; }
grep -q '^stopped' "$work/serve.log" || { cat "$work/serve.log" >&2; fail "stop: no stopped line"; }

# Health against nothing: the check above must not pass by itself.
if CHEZ_HTTP_PORT=$port program health > /dev/null 2>&1; then
  fail "serve: health says ok with no server"
fi

echo "check-program: ok ($(wc -c < "$work/a/techo.so" | tr -d ' ') bytes)"

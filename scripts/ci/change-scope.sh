#!/bin/sh
# scripts/ci/change-scope.sh < NAMES
#
# What a change calls for, from the names of the files it touched, one a
# line, as `git diff --name-only` prints them. It prints one word:
#
#   docs   every name is a docs-only one, and there is at least one. CI then
#          makes the checks and the one suite that reads the docs
#          (tests/test-openapi.sps), not every suite.
#   full   anything else: run everything.
#
# A docs-only name is a file under docs/, a file under .plans/ but not under
# .plans/machines/ (the suites read those diagrams), or CHANGELOG.md. It is
# made of letters, digits, `.`, `_`, `-` and `/` only, and no part of it is
# `.` or `..`.
#
# It fails closed. No name at all is full: nothing was seen to change. So is
# a name with any other character: git quotes a name it finds unusual, and a
# quoted name is not the file's. An empty line is skipped.
#
# tests/check-change-scope.sh holds this, and holds that no suite but the
# docs run's reads a docs-only path. It always exits 0.

seen=0
scope=docs
while IFS= read -r name || [ -n "$name" ]; do
  [ -n "$name" ] || continue
  seen=1
  case "$name" in
    *[!A-Za-z0-9._/-]*) scope=full ;;
    ./*|*/./*|../*|*/../*|*/.|*/..|*//*) scope=full ;;
    .plans/machines/*) scope=full ;;
    docs/?*|.plans/?*|CHANGELOG.md) ;;
    *) scope=full ;;
  esac
done
[ "$seen" -eq 1 ] || scope=full
echo "$scope"

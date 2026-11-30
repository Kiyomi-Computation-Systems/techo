#!/bin/sh
# `make check-image`: holds the Docker image IMAGE, one case each. On the
# host: it needs Docker, curl, and the stock image debian:trixie-slim as a
# helper (cases 7, 8, 12, 14).
#
#   1  labels       the revision label is this commit, the source label
#                   the repository; `version` prints this tree's version
#   2  first-run    migrate and user add (the password piped) by docker
#                   run --rm; serve; a login over the published port;
#                   health by docker exec
#   3  stop         docker stop ends in under 5 s, exit 0, `stopped` logged
#   4  early-stop   a stop sent at once after run ends in under 3 s (tini),
#                   exit 143 or 0, with and without --init; under --init
#                   tini warns of nothing
#   5  read-only    --read-only, only the volume writable: migrate, serve,
#                   and backup by exec
#   6  memory       under --memory MEMORY with no swap, a health check each
#                   second, logins in a loop and a user add by exec: no
#                   process is killed
#   7  uid          every process runs as 10001; the database's files are
#                   10001's
#   8  backup       backup by exec to /data, and to a fresh named volume at
#                   /backups
#   9  lock-across  restore in a second container on the volume, beside the
#                   server, is refused by the run lock, in its own line
#   10 lock-exec    restore by docker exec in the server's container: the
#                   same
#   11 restore      server stopped, restore by docker run --rm; the next
#                   start serves the backup's data, and a cursor from
#                   before is answered 410
#   12 scan         restore refuses, naming the pid, a helper that holds
#                   the file open in its pid namespace; without --pid it
#                   goes on: the limit ADR-0009 states
#   13 files        no curl, no /bin/sh, no .sls or .sps; the licences
#   14 health       the health state turns healthy, then unhealthy once the
#                   server is frozen
#   15 user-add-tty user add with -t refuses with its line; without -i it
#                   says no password was given
#
# Needs IMAGE, VERSION (this tree's) and REVISION (this commit), which the
# Makefile passes, and LICENSES, the licences directory of the context the
# image was built from. CASES="3 9" runs only those; MEMORY sets case 6's
# limit. Every container and volume is named techo-check-<pid>-..., each
# port is published on 127.0.0.1 at a port Docker picks, and all of them
# are removed at the end, pass or fail. Scratch files go in WORK.
set -u

: "${IMAGE:?IMAGE is not set}" "${VERSION:?VERSION is not set}" "${REVISION:?REVISION is not set}"
: "${LICENSES:=build/image/ctx/licenses}"
: "${CASES:=1 2 3 4 5 6 7 8 9 10 11 12 13 14 15}"
# The guide's floor. Measured (2026-11-30) with case 6's own load, three
# runs a limit: 128, 160 and 192 MiB were killed each time, 224 MiB never
# (its peak touched the limit), 256 and 320 never. 256 is a step above 224.
: "${MEMORY:=256m}"
: "${WORK:=build/image/check}"
HELPER=debian:trixie-slim
SOURCE=https://github.com/Kiyomi-Computation-Systems/techo
PASSWORD='correct horse battery'
LOCK_LINE='techo: another techo command is using a database in /data (a server, a backup, a migrate or another restore: restore cannot tell which): stop the server first'

run=techo-check-$$
current=
pids=

rm -rf "$WORK"
mkdir -p "$WORK" || exit 2

# Everything this run made, and only that: its names start with $run-.
cleanup() {
  for p in $pids; do kill "$p" 2>/dev/null; done
  cs=$(docker ps -a --format '{{.Names}}' | grep "^$run-")
  # -v: a container made with no volume named for /data got one with no
  # name, and only this removes it.
  [ -n "$cs" ] && docker rm -fv $cs > /dev/null 2>&1
  vs=$(docker volume ls -q | grep "^$run-")
  [ -n "$vs" ] && docker volume rm $vs > /dev/null 2>&1
  return 0
}
trap cleanup EXIT
trap 'exit 130' INT TERM

fail() {
  echo "check-image: FAILED: case $current: $*" >&2
  exit 1
}
note() { echo "check-image:   $current: $*"; }

now_ms() { date +%s%3N; }

# volume NAME: a fresh named volume, $run-NAME.
volume() { docker volume create "$run-$1" > /dev/null || fail "cannot make volume $run-$1"; }

# oneoff VOLUME ARG...: techo ARG... in a container of its own on the
# volume; standard input passes through.
oneoff() {
  v=$1; shift
  docker run --rm -i --no-healthcheck -v "$run-$v:/data" "$IMAGE" "$@"
}

# fresh VOLUME: a volume with a migrated database and the account ada.
fresh() {
  volume "$1"
  out=$(oneoff "$1" migrate < /dev/null 2>&1) || fail "migrate on a fresh volume: $out"
  out=$(printf '%s\n' "$PASSWORD" | oneoff "$1" user add --username ada --email ada@example.com 2>&1) \
    || fail "user add on a fresh volume: $out"
}

# listening NAME: how many listening lines NAME has logged.
listening() { docker logs "$1" 2>&1 | grep -c '^listening'; }

# wait_listening NAME N: until NAME has logged more than N listening lines.
wait_listening() {
  i=0
  while [ "$i" -lt 150 ]; do
    [ "$(listening "$1")" -gt "$2" ] && return 0
    if [ "$(docker inspect -f '{{.State.Running}}' "$1")" != true ]; then
      docker logs "$1" >&2
      fail "$1 ended before it listened ($(docker inspect -f 'exit {{.State.ExitCode}}, OOMKilled {{.State.OOMKilled}}' "$1"))"
    fi
    sleep 0.1
    i=$((i + 1))
  done
  docker logs "$1" >&2
  fail "$1 logged no listening line in 15 s"
}

# serve NAME VOLUME [ARG...]: $run-NAME serves the volume, detached, its
# port published on 127.0.0.1 at a port Docker picks; ARGs go to docker
# run. Waits until it listens.
serve() {
  c=$1 v=$2; shift 2
  docker run -d --name "$run-$c" -v "$run-$v:/data" -p 127.0.0.1::8080 "$@" "$IMAGE" > /dev/null \
    || fail "docker run $run-$c"
  wait_listening "$run-$c" 0
}

# port NAME: the host port $run-NAME's 8080 is published at.
port() { docker port "$run-$1" 8080/tcp | head -1 | sed 's/.*://'; }

# http METHOD PORT PATH [CURL-ARG...]: the status; the body in $WORK/body.
http() {
  m=$1 p=$2 path=$3; shift 3
  curl -s -o "$WORK/body" -w '%{http_code}' -X "$m" "$@" "http://127.0.0.1:$p$path"
}

# login PORT: ada's new key, or fails.
login() {
  code=$(http POST "$1" /v1/login -H 'Content-Type: application/json' \
    -d "{\"email\":\"ada@example.com\",\"password\":\"$PASSWORD\",\"name\":\"check\"}")
  [ "$code" = 201 ] || fail "a login over the published port answered $code: $(cat "$WORK/body")"
  sed -n 's/.*"key":"\([^"]*\)".*/\1/p' "$WORK/body"
}

# note PORT KEY ID TITLE: makes the note, or fails.
make_note() {
  code=$(http PUT "$1" "/v1/nodes/$3" -H "Authorization: Bearer $2" -H 'Content-Type: application/json' \
    -H 'If-None-Match: *' -d "{\"kind\":\"note\",\"title\":\"$4\",\"body\":\"* x\",\"content_type\":\"text/org\"}")
  [ "$code" = 201 ] || fail "making note $3 answered $code: $(cat "$WORK/body")"
}

# helper ARG...: the stock helper image, removed at its end.
helper() { docker run --rm "$@"; }

# in_ns NAME SCRIPT: SCRIPT in sh, as root, in $run-NAME's pid namespace.
in_ns() { helper --pid "container:$run-$1" "$HELPER" sh -c "$2"; }

# serve_pid NAME: the pid of techo serve inside $run-NAME's namespace: the
# process whose argv is scheme --program .../techo.so serve.
serve_pid() {
  in_ns "$1" 'for p in /proc/[0-9]*; do
      set -- $(tr "\0" " " < $p/cmdline 2>/dev/null)
      case "${1:-} ${2:-} ${4:-}" in */bin/scheme\ --program\ serve) echo ${p#/proc/} ;; esac
    done'
}

# cgroup_file NAME FILE: FILE of $run-NAME's cgroup (v2), as the host sees
# it; empty when it cannot be read.
cgroup_file() {
  hp=$(docker inspect -f '{{.State.Pid}}' "$run-$1")
  cg=$(sed -n 's/^0:://p' "/proc/$hp/cgroup" 2>/dev/null)
  [ -n "$cg" ] && cat "/sys/fs/cgroup$cg/$2" 2>/dev/null
}

# timed_stop NAME [ARG...]: docker stop; sets ms and code.
timed_stop() {
  c=$1; shift
  t0=$(now_ms)
  docker stop "$@" "$run-$c" > /dev/null || fail "docker stop $run-$c"
  ms=$(( $(now_ms) - t0 ))
  code=$(docker inspect -f '{{.State.ExitCode}}' "$run-$c")
}

# --- the cases ----------------------------------------------------------------

case_1() {
  got=$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$IMAGE") \
    || fail "no image $IMAGE"
  [ "$got" = "$REVISION" ] || fail "the revision label is '$got', not this commit, $REVISION"
  got=$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.source"}}' "$IMAGE")
  [ "$got" = "$SOURCE" ] || fail "the source label is '$got', not $SOURCE"
  # What the image is set to do, whole: a setting added or changed in
  # image/Dockerfile fails here until this text is changed with it.
  config() { docker image inspect -f "$1" "$IMAGE"; }
  got=$(config '{{range .Config.Env}}{{println .}}{{end}}' | grep -E '^(TECHO|CHEZ)_' | sort | tr '\n' ' ')
  want='CHEZ_HTTP_HOST=0.0.0.0 CHEZ_HTTP_PORT=8080 TECHO_DB_PATH=/data/techo.db '
  [ "$got" = "$want" ] || fail "the image's settings are '$got', not '$want'"
  for pair in \
    '{{json .Config.Volumes}}={"/data":{}}' \
    '{{json .Config.ExposedPorts}}={"8080/tcp":{}}' \
    '{{json .Config.Entrypoint}}=["/bin/tini","-s","--","/bin/techo"]' \
    '{{json .Config.Cmd}}=["serve"]' \
    '{{json .Config.Healthcheck}}={"Test":["CMD","/bin/techo","health"],"Interval":30000000000,"Timeout":5000000000,"StartPeriod":10000000000,"Retries":3}' \
    '{{.Config.StopSignal}}='
  do
    got=$(config "${pair%%=*}")
    [ "$got" = "${pair#*=}" ] || fail "the image's ${pair%%=*} is '$got', not '${pair#*=}'"
  done
  got=$(docker run --rm --no-healthcheck "$IMAGE" version 2>&1) || fail "version exited non-zero: $got"
  [ "$got" = "techo $VERSION" ] || fail "version printed '$got', not 'techo $VERSION'"
}

case_2() {
  volume c2
  out=$(oneoff c2 migrate < /dev/null 2>&1) || fail "migrate: $out"
  printf '%s\n' "$out" | grep -q '^the database is at version [0-9]' || fail "migrate said: $out"
  out=$(printf '%s\n' "$PASSWORD" | oneoff c2 user add --username ada --email ada@example.com 2>&1) \
    || fail "user add, the password piped: $out"
  printf '%s\n' "$out" | grep -q '^added ada ada@example.com ' || fail "user add said: $out"
  serve c2 c2
  key=$(login "$(port c2)") || exit 1
  [ -n "$key" ] || fail "the login's answer holds no key"
  out=$(docker exec "$run-c2" techo health 2>&1) || fail "health by docker exec: $out"
  [ "$out" = ok ] || fail "health by docker exec said '$out'"
}

case_3() {
  fresh c3
  serve c3 c3
  timed_stop c3
  [ "$ms" -lt 5000 ] || fail "docker stop took $ms ms (exit $code)"
  [ "$code" = 0 ] || fail "after docker stop, exit $code"
  docker logs "$run-c3" 2>&1 | grep -q '^stopped' || { docker logs "$run-c3" >&2; fail "no stopped line"; }
  note "docker stop: $ms ms, exit $code"
}

case_4() {
  fresh c4
  for init in none init; do
    flag=; [ "$init" = init ] && flag=--init
    docker run -d $flag --name "$run-c4-$init" -v "$run-c4:/data" "$IMAGE" > /dev/null || fail "docker run ($init)"
    timed_stop "c4-$init" -t 10
    [ "$ms" -lt 3000 ] || fail "a stop at once after docker run (--init: $init) took $ms ms, exit $code"
    case $code in 0|143) ;; *) fail "a stop at once after docker run (--init: $init): exit $code" ;; esac
    note "a stop at once after run (--init: $init): $ms ms, exit $code"
    docker rm -f "$run-c4-$init" > /dev/null
  done
  out=$(docker run --rm --init --no-healthcheck "$IMAGE" version 2>&1)
  [ "$out" = "techo $VERSION" ] || fail "under --init, version printed: $out"
}

case_5() {
  volume c5
  out=$(docker run --rm --read-only --no-healthcheck -v "$run-c5:/data" "$IMAGE" migrate 2>&1) \
    || fail "migrate with --read-only: $out"
  serve c5 c5 --read-only
  out=$(docker exec "$run-c5" techo backup /data/ro.db 2>&1) || fail "backup by exec with --read-only: $out"
  printf '%s\n' "$out" | grep -q '^backed up to /data/ro.db: ' || fail "backup said: $out"
  out=$(docker exec "$run-c5" techo health 2>&1) || fail "health with --read-only: $out"
}

# Three clients log in, over and over, each try from an address of its own
# (TECHO_BEHIND_PROXY=1 reads X-Forwarded-For), so no limit stops the
# hashing: each good login hashes with 64 MiB. Past 100 keys a login is a
# 409, after its hash.
login_loop() { # PORT CLIENT SECONDS
  end=$(( $(date +%s) + $3 )); i=0
  while [ "$(date +%s)" -lt "$end" ]; do
    i=$((i + 1))
    curl -s -o /dev/null -w '%{http_code}\n' -H 'Content-Type: application/json' \
      -H "X-Forwarded-For: 10.$2.$((i / 250)).$((i % 250 + 1))" \
      -d "{\"email\":\"ada@example.com\",\"password\":\"$PASSWORD\",\"name\":\"m\"}" \
      "http://127.0.0.1:$1/v1/login"
  done > "$WORK/logins-$2"
}

case_6() {
  fresh c6
  serve c6 c6 --memory "$MEMORY" --memory-swap "$MEMORY" --health-interval 1s -e TECHO_BEHIND_PROXY=1
  p=$(port c6)
  for client in 1 2 3; do login_loop "$p" "$client" 10 & pids="$pids $!"; done
  sleep 2
  out=$(printf 'another good password\n' | docker exec -i "$run-c6" techo user add --username bob --email bob@example.com 2>&1)
  st=$?
  for x in $pids; do wait "$x"; done; pids=
  sleep 2
  events=$(cgroup_file c6 memory.events | tr '\n' ' ')
  peak=$(cgroup_file c6 memory.peak)
  hp=$(docker top "$run-c6" -eo pid,args 2>/dev/null | awk '/techo.so serve/ {print $1; exit}')
  hwm=$(awk '/^VmHWM/ {print $2, $3}' "/proc/$hp/status" 2>/dev/null)
  state=$(docker inspect -f 'running={{.State.Running}} OOMKilled={{.State.OOMKilled}}' "$run-c6")
  codes=$(cat "$WORK"/logins-* | sort | uniq -c | awk '{printf "%s×%s ", $2, $1}')
  note "--memory $MEMORY: $state; logins $codes; cgroup peak ${peak:-?} bytes; serve's VmHWM ${hwm:-?}; $events"
  [ "$state" = 'running=true OOMKilled=false' ] || { docker logs "$run-c6" 2>&1 | tail -5 >&2; fail "the server under --memory $MEMORY: $state"; }
  [ "$st" -eq 0 ] || fail "user add by exec under --memory $MEMORY: exit $st: $out"
  case $events in *"oom_kill 0 "*|"") ;; *) fail "a process was killed under --memory $MEMORY: $events" ;; esac
  bad=$(docker inspect -f '{{range .State.Health.Log}}{{if ne .ExitCode 0}}{{.ExitCode}} {{end}}{{end}}' "$run-c6")
  [ -z "$bad" ] || fail "a health check under --memory $MEMORY ended $bad"
  grep -qv '^\(201\|409\)$' "$WORK"/logins-* && fail "a login under --memory $MEMORY answered: $codes"
  return 0
}

case_7() {
  fresh c7
  serve c7 c7
  user=$(docker image inspect -f '{{.Config.User}}' "$IMAGE")
  [ "$user" = 10001:10001 ] || fail "the image's user is '$user'"
  procs=$(docker top "$run-c7" -eo pid,uid,gid,args | tail -n +2)
  [ -n "$procs" ] || fail "docker top lists no process"
  printf '%s\n' "$procs" | awk '$2 != 10001 || $3 != 10001' | grep . \
    && fail "a process runs as another user than 10001: $procs"
  out=$(helper -v "$run-c7:/data" "$HELPER" stat -c '%u:%g %n' /data /data/techo.db /data/techo.db-wal /data/techo.db-shm 2>&1) \
    || fail "stat on the volume: $out"
  printf '%s\n' "$out" | grep -v '^10001:10001 ' | grep . && fail "a file on the volume is not 10001's: $out"
  return 0
}

case_8() {
  fresh c8
  volume c8-backups
  serve c8 c8 -v "$run-c8-backups:/backups"
  out=$(docker exec "$run-c8" techo backup /data/b1.db 2>&1) || fail "backup by exec to /data: $out"
  printf '%s\n' "$out" | grep -q '^backed up to /data/b1.db: ' || fail "backup to /data said: $out"
  out=$(docker exec "$run-c8" techo backup /backups/b2.db 2>&1) || fail "backup by exec to a fresh volume at /backups: $out"
  printf '%s\n' "$out" | grep -q '^backed up to /backups/b2.db: ' || fail "backup to /backups said: $out"
  out=$(helper -v "$run-c8:/data" -v "$run-c8-backups:/backups" "$HELPER" stat -c '%u:%g %s %n' /data/b1.db /backups/b2.db 2>&1) \
    || fail "the backups are not there: $out"
  printf '%s\n' "$out" | grep -v '^10001:10001 [1-9][0-9]* ' | grep . && fail "a backup is empty or not 10001's: $out"
  return 0
}

case_9() {
  fresh c9
  serve c9 c9
  out=$(docker exec "$run-c9" techo backup /data/b.db 2>&1) || fail "backup by exec: $out"
  out=$(oneoff c9 restore /data/b.db < /dev/null 2>&1); st=$?
  [ "$st" -eq 1 ] || fail "restore in a second container beside the server: exit $st: $out"
  [ "$out" = "$LOCK_LINE" ] || fail "restore in a second container beside the server said: $out"
}

case_10() {
  fresh c10
  serve c10 c10
  out=$(docker exec "$run-c10" techo backup /data/b.db 2>&1) || fail "backup by exec: $out"
  out=$(docker exec "$run-c10" techo restore /data/b.db 2>&1); st=$?
  [ "$st" -eq 1 ] || fail "restore by exec beside the server: exit $st: $out"
  [ "$out" = "$LOCK_LINE" ] || fail "restore by exec beside the server said: $out"
}

case_11() {
  a=0193a5c0-9000-7000-8000-00000000000a
  b=0193a5c0-9000-7000-8000-00000000000b
  fresh c11
  serve c11 c11
  p=$(port c11)
  key=$(login "$p") || exit 1
  make_note "$p" "$key" "$a" before
  out=$(docker exec "$run-c11" techo backup /data/b.db 2>&1) || fail "backup by exec: $out"
  make_note "$p" "$key" "$b" after
  code=$(http GET "$p" /v1/changes/latest -H "Authorization: Bearer $key")
  [ "$code" = 200 ] || fail "GET /v1/changes/latest answered $code"
  cursor=$(sed -n 's/.*"cursor":"\([^"]*\)".*/\1/p' "$WORK/body")
  [ -n "$cursor" ] || fail "no cursor in: $(cat "$WORK/body")"
  timed_stop c11
  out=$(oneoff c11 restore /data/b.db < /dev/null 2>&1) || fail "restore with the server stopped: $out"
  printf '%s\n' "$out" | grep -qx 'restored /data/b.db to /data/techo.db' || fail "restore said: $out"
  n=$(listening "$run-c11")
  docker start "$run-c11" > /dev/null || fail "docker start"
  wait_listening "$run-c11" "$n"
  p=$(port c11)
  code=$(http GET "$p" "/v1/nodes/$a" -H "Authorization: Bearer $key")
  [ "$code" = 200 ] || fail "the note made before the backup answered $code after the restore"
  code=$(http GET "$p" "/v1/nodes/$b" -H "Authorization: Bearer $key")
  [ "$code" = 404 ] || fail "the note made after the backup answered $code after the restore, not 404"
  code=$(http GET "$p" "/v1/changes?after=$cursor" -H "Authorization: Bearer $key")
  [ "$code" = 410 ] || fail "a cursor from before the restore answered $code, not 410: $(cat "$WORK/body")"
  grep -q '"cursor_expired"' "$WORK/body" || fail "the 410's body: $(cat "$WORK/body")"
}

case_12() {
  fresh c12
  out=$(oneoff c12 backup /data/b.db < /dev/null 2>&1) || fail "backup: $out"
  # A program that is not techo holds the database open, as the server's
  # user, with no lock: what restore's /proc scan is for.
  holder=10001:10001
  docker run -d --name "$run-c12-holder" -u "$holder" -v "$run-c12:/data" "$HELPER" \
    sh -c 'exec sleep 600 < /data/techo.db' > /dev/null || fail "the holder did not start"
  i=0
  # As the holder's user: root in a container lacks CAP_SYS_PTRACE, so
  # cannot read another user's /proc/PID/fd.
  until helper --pid "container:$run-c12-holder" -u "$holder" "$HELPER" ls -l /proc/1/fd/0 2>/dev/null \
      | grep -q techo.db; do
    i=$((i + 1)); [ "$i" -lt 50 ] || fail "the holder never opened the file"; sleep 0.1
  done
  out=$(docker run --rm --no-healthcheck --pid "container:$run-c12-holder" -v "$run-c12:/data" "$IMAGE" restore /data/b.db 2>&1)
  st=$?
  [ "$st" -eq 1 ] || fail "restore in the holder's pid namespace: exit $st: $out"
  printf '%s\n' "$out" | grep -qx 'techo: /data/techo.db is open in another program (pid [0-9][0-9]*): stop it, then run restore again' \
    || fail "restore in the holder's pid namespace said: $out"
  note "with --pid: $out"
  # The limit ADR-0009 (amended 2026-11-30, item 13) states: restore cannot
  # see a process in another pid namespace. In a container of its own it
  # does not see the holder, and goes on.
  out=$(oneoff c12 restore /data/b.db < /dev/null 2>&1) || fail "restore without --pid, the stated limit: $out"
  printf '%s\n' "$out" | grep -qx 'restored /data/b.db to /data/techo.db' || fail "restore without --pid said: $out"
}

case_13() {
  docker create --name "$run-c13" -v "$run-c13:/data" "$IMAGE" > /dev/null || fail "docker create"
  docker export "$run-c13" | tar -t > "$WORK/files" || fail "docker export"
  [ "$(wc -l < "$WORK/files")" -gt 100 ] || fail "the image lists $(wc -l < "$WORK/files") files"
  grep -E '(^|/)(curl|libcurl[^/]*)$' "$WORK/files" && fail "the image holds curl"
  grep -E '\.(sls|sps)$' "$WORK/files" && fail "the image holds a Scheme source file"
  grep -E '^(bin|gnu/store/[^/]*-profile/bin)/sh$' "$WORK/files" && fail "the image has a /bin/sh"
  out=$(docker run --rm --no-healthcheck --entrypoint /bin/sh "$IMAGE" -c true 2>&1) && fail "/bin/sh runs: $out"
  [ -d "$LICENSES" ] || fail "no $LICENSES: run make image first"
  want=$(cd "$LICENSES" && find . -type f | sed 's|^\./||' | sort)
  [ -n "$want" ] || fail "$LICENSES is empty"
  for f in $want; do
    grep -qE "^gnu/store/[^/]*-techo-$VERSION/share/doc/techo/$f\$" "$WORK/files" \
      || fail "the image has no share/doc/techo/$f"
  done
  note "$(wc -l < "$WORK/files" | tr -d ' ') entries; $(printf '%s\n' "$want" | wc -l | tr -d ' ') licence files"
}

# health STATE NAME SECONDS: waits until $run-NAME's health is STATE.
wait_health() {
  i=0
  while [ "$i" -lt $(($3 * 10)) ]; do
    got=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$run-$2")
    [ "$got" = "$1" ] && return 0
    sleep 0.1; i=$((i + 1))
  done
  fail "the health state is '$got' after $3 s, not $1: $(docker inspect -f '{{json .State.Health}}' "$run-$2" | tail -c 600)"
}

case_14() {
  fresh c14
  serve c14 c14 --health-interval 1s
  wait_health healthy c14 30
  t0=$(now_ms)
  pid=$(serve_pid c14)
  case $pid in ''|*[!0-9]*) fail "cannot find techo serve's one pid: '$pid'" ;; esac
  # Frozen: the socket still takes a connection, and nothing answers.
  in_ns c14 "kill -STOP $pid" || fail "cannot stop pid $pid"
  wait_health unhealthy c14 40
  note "unhealthy $(( ($(now_ms) - t0) / 1000 )) s after pid $pid was stopped"
}

case_15() {
  fresh c15
  serve c15 c15
  docker exec -t "$run-c15" techo user add --username bob --email bob@example.com > "$WORK/tty" 2>&1
  st=$?
  out=$(tr -d '\r' < "$WORK/tty")
  [ "$st" -eq 1 ] || fail "user add with -t: exit $st: $out"
  [ "$out" = "techo: cannot turn off the terminal's echo; pipe the password in instead" ] \
    || fail "user add with -t said: $out"
  out=$(docker exec "$run-c15" techo user add --username bob --email bob@example.com 2>&1); st=$?
  [ "$st" -eq 1 ] || fail "user add without -i: exit $st: $out"
  [ "$out" = 'techo: no password was given' ] || fail "user add without -i said: $out"
}

docker image inspect "$IMAGE" > /dev/null 2>&1 || { echo "check-image: no image $IMAGE: run make image" >&2; exit 1; }
for current in $CASES; do
  t=$(now_ms)
  "case_$current"
  echo "check-image: ok $current ($(( ($(now_ms) - t) / 1000 )) s)"
done
current=
echo "check-image: ok, $IMAGE"

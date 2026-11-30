#!/bin/bash
# walk.sh IMAGE NAME PORT LS_IMAGE: the spike's walk-through on one image.
# Containers are techo-spike-NAME*, the volume techo-spike-NAME-data, the
# port 127.0.0.1:PORT. LS_IMAGE is an image with ls, to look at the volume.
set -u
img=$1; name=$2; port=$3; lsimg=$4
c=techo-spike-$name; vol=techo-spike-$name-data
base=http://127.0.0.1:$port
say() { printf '\n== %s\n' "$*"; }
now() { date +%s.%N; }
since() { python3 -c "print(round($(now) - $1, 2))"; }
wait_listening() { # container [listening lines already in its log]
  local n0=${2:-0}
  for i in $(seq 1 100); do [ "$(docker logs "$1" 2>&1 | grep -c '^listening')" -gt "$n0" ] && return 0; sleep 0.1; done
  echo "never listened"; docker logs "$1"; return 1
}
caught_term() { # container: does PID 1 catch SIGTERM (bit 15 of SigCgt)?
  local pid; pid=$(docker inspect -f '{{.State.Pid}}' "$1")
  echo "host pid $pid, cmdline: $(tr '\0' ' ' < /proc/$pid/cmdline)"
  local cgt; cgt=$(awk '/^SigCgt/ {print $2}' /proc/$pid/status)
  local ign; ign=$(awk '/^SigIgn/ {print $2}' /proc/$pid/status)
  python3 -c "c=int('$cgt',16); i=int('$ign',16); print('SigCgt', '$cgt', 'TERM caught:', bool(c>>14&1), 'INT caught:', bool(c>>1&1), 'TERM ignored:', bool(i>>14&1))"
}
stop_timed() { # container grace
  local s; s=$(now)
  docker stop -t "$2" "$1" > /dev/null
  echo "docker stop -t $2: $(since $s) s; exit code $(docker inspect -f '{{.State.ExitCode}} oom={{.State.OOMKilled}}' "$1")"
  echo "last log lines:"; docker logs "$1" 2>&1 | tail -3 | sed 's/^/  /'
}

docker rm -f "$c" "$c-ro" "$c-m128" "$c-m64" > /dev/null 2>&1
docker volume rm "$vol" > /dev/null 2>&1
docker volume create "$vol" > /dev/null

say "migrate, a one-off container on the volume"
docker run --rm --name "$c-migrate" -v "$vol:/data" "$img" migrate; echo "exit $?"

say "serve, detached, port on 127.0.0.1 only"
s=$(now)
docker run -d --name "$c" -v "$vol:/data" -p "127.0.0.1:$port:8080" "$img" > /dev/null
wait_listening "$c" && echo "listening after $(since $s) s (docker run to the listening line)"
docker port "$c"
curl -s "$base/health"; echo
caught_term "$c"

say "user add by docker exec, password on stdin"
printf 'correct horse battery\n' | docker exec -i "$c" techo user add --username ada --email ada@example.com; echo "exit $?"

say "login"
code=$(curl -s -o /tmp/techo-spike-$name-login.json -w '%{http_code}' -H 'Content-Type: application/json' \
  -d '{"email":"ada@example.com","password":"correct horse battery","name":"laptop"}' "$base/v1/login")
echo "status $code"; sed 's/"key":"[^"]*"/"key":"<redacted>"/' /tmp/techo-spike-$name-login.json; echo
key=$(python3 -c "import json;print(json.load(open('/tmp/techo-spike-$name-login.json'))['key'])")
rm -f /tmp/techo-spike-$name-login.json

say "PUT a node, then GET it"
id=0193a5c0-9000-7000-8000-000000000001
curl -s -X PUT -H "Authorization: Bearer $key" -H 'Content-Type: application/json' -H 'If-None-Match: *' \
  -d '{"kind":"note","title":"Shopping","body":"* apples","content_type":"text/org"}' \
  -w '\nstatus %{http_code}\n' "$base/v1/nodes/$id"
curl -s -H "Authorization: Bearer $key" -w '\nstatus %{http_code}\n' "$base/v1/nodes/$id"

say "deeper check: a well-shaped unknown key on GET /v1/account (one read job)"
fake="Bearer techo_$(printf '0%.0s' $(seq 1 64))"
curl -s -o /dev/null -w 'well-shaped unknown key: %{http_code}\n' -H "Authorization: $fake" "$base/v1/account"
curl -s -o /dev/null -w 'no key: %{http_code}\n' "$base/v1/account"

say "docker logs"
docker logs "$c" 2>&1 | sed 's/^/  /'

say "memory, idle and after the login"
docker stats --no-stream --format '{{.Name}} {{.MemUsage}}' "$c"

say "stop with the default grace (10 s)"
stop_timed "$c" 10

say "start again, stop with 30 s grace"
n0=$(docker logs "$c" 2>&1 | grep -c '^listening'); docker start "$c" > /dev/null; wait_listening "$c" "$n0"
stop_timed "$c" 30

say "stop while a login hashes (SIGTERM mid-request)"
n0=$(docker logs "$c" 2>&1 | grep -c '^listening'); docker start "$c" > /dev/null; wait_listening "$c" "$n0"
( curl -s -o /dev/null -w 'in-flight login answered %{http_code}\n' -H 'Content-Type: application/json' \
    -d '{"email":"ada@example.com","password":"wrong password here","name":"x"}' "$base/v1/login" ) &
sleep 0.03; stop_timed "$c" 10; wait

say "the volume's files"
docker run --rm --name "$c-ls" -v "$vol:/data" --entrypoint ls "$lsimg" -lan /data

say "read-only root, only /data writable"
docker run -d --name "$c-ro" --read-only -v "$vol:/data" -p "127.0.0.1:$((port+10)):8080" "$img" > /dev/null
if wait_listening "$c-ro"; then
  curl -s "http://127.0.0.1:$((port+10))/health"; echo
  printf 'another good password\n' | docker exec -i "$c-ro" techo user add --username bob --email bob@example.com; echo "user add exit $?"
  curl -s -o /dev/null -w 'login %{http_code}\n' -H 'Content-Type: application/json' \
    -d '{"email":"bob@example.com","password":"another good password","name":"ro"}' "http://127.0.0.1:$((port+10))/v1/login"
  docker exec "$c-ro" techo migrate; echo "migrate (read-only root) exit $?"
  pid=$(docker inspect -f '{{.State.Pid}}' "$c-ro")
  echo "open files:"; ls -l /proc/$pid/fd 2>/dev/null | awk '{print $NF}' | grep -v 'socket:\|pipe:\|anon_inode' | sort -u | sed 's/^/  /'
  stop_timed "$c-ro" 10
fi
docker rm -f "$c-ro" > /dev/null

for m in 128 64; do
  say "memory limit ${m}m (swap off), login good then wrong"
  docker run -d --name "$c-m$m" --memory "${m}m" --memory-swap "${m}m" -v "$vol:/data" -p "127.0.0.1:$((port+12)):8080" "$img" > /dev/null
  if wait_listening "$c-m$m"; then
    docker stats --no-stream --format 'idle: {{.MemUsage}}' "$c-m$m"
    curl -s -o /dev/null -w 'good login %{http_code}\n' -H 'Content-Type: application/json' \
      -d '{"email":"ada@example.com","password":"correct horse battery","name":"m"}' "http://127.0.0.1:$((port+12))/v1/login"
    curl -s -o /dev/null -w 'wrong login %{http_code}\n' -H 'Content-Type: application/json' \
      -d '{"email":"ada@example.com","password":"wrong password here","name":"m"}' "http://127.0.0.1:$((port+12))/v1/login"
    sleep 0.5
    echo "state: $(docker inspect -f 'running={{.State.Running}} exit={{.State.ExitCode}} oom={{.State.OOMKilled}}' "$c-m$m")"
    docker stats --no-stream --format 'after: {{.MemUsage}}' "$c-m$m" 2>/dev/null
    docker logs "$c-m$m" 2>&1 | tail -4 | sed 's/^/  /'
  else
    echo "state: $(docker inspect -f 'running={{.State.Running}} exit={{.State.ExitCode}} oom={{.State.OOMKilled}}' "$c-m$m")"
  fi
  docker rm -f "$c-m$m" > /dev/null
done

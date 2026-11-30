#!/bin/bash
# mem-start.sh IMAGE NAME VOLUME: start serve under memory limits; report
# whether it listened, OOM, and the cgroup's memory.peak.
img=$1; name=$2; vol=$3
peak() { local id; id=$(docker inspect -f '{{.Id}}' $1); cat /sys/fs/cgroup/system.slice/docker-$id.scope/memory.peak 2>/dev/null | awk '{printf "%.1f MiB", $1/1048576}'; }
c=techo-spike-$name-mem
for spec in "none" "64m:64m" "64m:default" "72m:72m" "80m:80m" "96m:96m"; do
  docker rm -f $c >/dev/null 2>&1
  args=()
  if [ "$spec" != none ]; then m=${spec%%:*}; sw=${spec#*:}; args=(--memory $m); [ "$sw" != default ] && args+=(--memory-swap $sw); fi
  docker run -d "${args[@]}" --name $c -v $vol:/data $img > /dev/null
  sleep 2
  printf '%-12s %s, peak %s, logs: %s\n' "$spec" "$(docker inspect -f 'running={{.State.Running}} exit={{.State.ExitCode}} oom={{.State.OOMKilled}}' $c)" "$(peak $c)" "$(docker logs $c 2>&1 | head -2 | tr '\n' '|')"
  docker rm -f $c >/dev/null
done

#!/bin/bash
# sig-window.sh IMAGE NAME VOLUME: SIGTERM sent at once after docker run,
# before the server can have installed its handler, without and with --init.
img=$1; name=$2; vol=$3
for init in "" "--init"; do
  for delay in 0 0.05 0.5; do
    c=techo-spike-$name-sig
    docker rm -f $c >/dev/null 2>&1
    docker run -d $init --name $c -v $vol:/data $img > /dev/null
    sleep $delay
    s=$(date +%s.%N)
    docker stop -t 10 $c > /dev/null
    e=$(date +%s.%N)
    printf 'init=%-6s delay=%-4s stop took %5.2f s, exit %s, logs: %s\n' "${init:-none}" $delay \
      "$(python3 -c "print($e-$s)")" "$(docker inspect -f '{{.State.ExitCode}}' $c)" \
      "$(docker logs $c 2>&1 | tr '\n' '|')"
    docker rm -f $c >/dev/null
  done
done

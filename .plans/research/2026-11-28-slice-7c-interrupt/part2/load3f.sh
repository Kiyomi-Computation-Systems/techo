# Spike 7c item 3, a flood: FLOODERS clients each send the slow search again
# and again for SECS seconds, and a fast read is sent every 0.5 s meanwhile.
#   load3f.sh LIBS VARIANT DB TIMEOUT_MS QFILE STATE LABEL FLOODERS SECS
. build/spike-7c/srv.sh
libs=$1; variant=$2; db=$3; tmo=$4; qfile=$5; state=$6; label=$7; k=$8; secs=$9
o=build/spike-7c/out/load3f-$label
srv_start $libs $db 2 $tmo 18474 $o SPIKE_VARIANT=$variant SPIKE_QUIET=1 || exit 1
H="Authorization: Bearer $KEY"
node='http://127.0.0.1:18474/v1/nodes/019a0100-0000-7000-8000-0000000004d2'
end=$(( $(date +%s) + secs ))
: > $o.slow
pids=""
for f in $(seq 1 $k); do
  ( while [ $(date +%s) -lt $end ]; do
      curl -s -o /dev/null -w "%{http_code} %{time_total}\n" -G -H "$H" --data-urlencode "q@$qfile" --data-urlencode "state=$state" http://127.0.0.1:18474/v1/search >> $o.slow
    done ) &
  pids="$pids $!"
done
sleep 1
: > $o.fast
while [ $(date +%s) -lt $end ]; do
  curl -s -o /dev/null -w "%{http_code} %{time_total}\n" -H "$H" $node >> $o.fast &
  pids="$pids $!"
  sleep 0.5
done
wait $pids
srv_stop
echo "$label: fast reads $(wc -l < $o.fast): by status $(cut -d' ' -f1 $o.fast | sort | uniq -c | tr '\n' ' ')"
echo "  fast seconds sorted: $(cut -d' ' -f2 $o.fast | sort -n | awk '{a[NR]=$1} END {printf "min %s p50 %s p90 %s max %s", a[1], a[int(NR*0.5)+1], a[int(NR*0.9)+1], a[NR]}')"
echo "  slow searches $(wc -l < $o.slow): by status $(cut -d' ' -f1 $o.slow | sort | uniq -c | tr '\n' ' ')"

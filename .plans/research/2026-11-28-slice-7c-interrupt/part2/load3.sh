# Spike 7c item 3: with both readers held by a slow search, how long a fast read waits.
#   load3.sh LIBS VARIANT DB TIMEOUT_MS QFILE STATE LABEL [TRIALS]
. build/spike-7c/srv.sh
libs=$1; variant=$2; db=$3; tmo=$4; qfile=$5; state=$6; label=$7; trials=${8:-3}
o=build/spike-7c/out/load3-$label
srv_start $libs $db 2 $tmo 18473 $o SPIKE_VARIANT=$variant SPIKE_QUIET=1 || exit 1
H="Authorization: Bearer $KEY"
node='http://127.0.0.1:18473/v1/nodes/019a0100-0000-7000-8000-0000000004d2'
for i in $(seq 1 $trials); do
  # wait until both readers are free: two fast reads answer at once
  j=0; while :; do
    t=$(curl -s -o /dev/null -w '%{time_total}' -H "$H" $node); tt=$(curl -s -o /dev/null -w '%{time_total}' -H "$H" $node)
    case "$t$tt" in 0.00*0.00*) break;; esac; j=$((j+1)); [ $j -gt 600 ] && break; sleep 0.1; done
  pids=""
  for s in 1 2; do
    curl -s -o /dev/null -w "  slow $s: %{http_code} %{time_total} s\n" -G -H "$H" --data-urlencode "q@$qfile" --data-urlencode "state=$state" http://127.0.0.1:18473/v1/search > $o.slow$s &
    pids="$pids $!"
  done
  sleep 0.2
  r=$(curl -s -o /dev/null -w '%{http_code} %{time_total}' -H "$H" $node)
  wait $pids
  echo "$label trial $i: fast read (sent 0.2 s after the two slow ones): $r s | $(cat $o.slow1 | tr -d '\n') |$(cat $o.slow2 | tr -d '\n')"
done
srv_stop

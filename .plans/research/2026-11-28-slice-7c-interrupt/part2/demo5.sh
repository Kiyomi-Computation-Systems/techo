# Spike 7c item 5: a client hangs up on a slow search.
#   demo5.sh LIBSET ONCLOSE DB Q-STATE-QUERY
. build/spike-7c/srv.sh
set_=$1; onclose=$2; db=${3:-p50}; qs=${4:-'q=ba*&state=trashed'}
o=build/spike-7c/out/demo5-$set_-$onclose-$db
srv_start $set_ $db 1 10000 18472 $o SPIKE_ON_CLOSE=$onclose || exit 1
H="Authorization: Bearer $KEY"
ms() { echo $(( $(date +%s%N) / 1000 )); }
for i in 1 2 3; do
  t0=$(ms)
  curl -s -o /dev/null --max-time 0.2 -H "$H" "http://127.0.0.1:18472/v1/search?$qs"; rc=$?
  t1=$(ms)
  curl -s -o /dev/null -w "%{http_code} %{time_total}" -H "$H" 'http://127.0.0.1:18472/v1/nodes/019a0100-0000-7000-8000-0000000004d2' > $o.node; t2=$(ms)
  echo "trial $i: curl gave up (rc $rc) at $(( (t1-t0)/1000 )) ms; wall us of the hang-up $t1; then a node on the one reader: $(cat $o.node) s"
  sleep 1.5
done
srv_stop
echo "== request log"; grep -v health $o.log
echo "== events"; grep -v "begin ok\|read-version ok" $o.err

# Spike 7c: start the spike server in the background inside the container.
#   . build/spike-7c/srv.sh  LIBSET(proto|today) DB READERS TIMEOUT_MS PORT [extra env...]
# sets SRV_PID; the request log goes to $OUT.log, stderr to $OUT.err
srv_start() {
  set_=$1; db=$2; readers=$3; tmo=$4; port=$5; out=$6; shift 6
  L=""; for d in $(echo $set_ | tr ':' ' '); do L="${L}build/spike-7c/$d:"; done
  L="${L}build/spike-7c/lib:$(make -s libdirs)"
  env TECHO_DB_PATH=$PWD/build/spike-7c/data/$db.db TECHO_DB_READERS=$readers SPIKE_TIMEOUT_MS=$tmo \
      CHEZ_HTTP_HOST=127.0.0.1 CHEZ_HTTP_PORT=$port "$@" \
      scheme --libdirs "$L" --program build/spike-7c/serve.sps > $out.log 2> $out.err &
  SRV_PID=$!
  i=0; until curl -s -o /dev/null http://127.0.0.1:$port/health; do i=$((i+1)); [ $i -gt 300 ] && { echo "server did not start"; cat $out.err; return 1; }; sleep 0.1; done
}
srv_stop() { kill -TERM $SRV_PID; wait $SRV_PID 2>/dev/null; }
KEY=techo_0000000100000002000000030000000400000005000000060000000700000008

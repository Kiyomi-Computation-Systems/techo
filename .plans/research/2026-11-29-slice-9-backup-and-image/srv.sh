# Spike 9a item 5: a real `techo serve` on loopback, clients writing (2
# loops) and reading the feed (1 loop) through curl, and VACUUM INTO from a
# second process 5 s in.   sh srv.sh LIVE PORT TAG   (container, repo root)
L="build/spike-9/backup/lib:$(make -s libdirs)"
B=build/spike-9/backup; D=$B/data; LIVE=$1; PORT=$2; T=$B/srv-$3
rm -f $T-*.out $D/srv-$3-backup.db $D/srv-$3-backup.db-journal
TECHO_DB_PATH=$PWD/$LIVE CHEZ_HTTP_HOST=127.0.0.1 CHEZ_HTTP_PORT=$PORT scheme --libdirs "$L" --program techo.sps serve > $T-server.out 2>&1 &
S=$!
until grep -q listening $T-server.out 2>/dev/null; do sleep 0.2; done
KEY=$(curl -s -H 'Content-Type: application/json' -d '{"email":"dave@example.com","password":"correct horse battery staple","name":"spike"}' http://127.0.0.1:$PORT/v1/login | sed 's/.*"key":"\([^"]*\)".*/\1/')
echo "key ${KEY%${KEY#techo_????}}..."
BODY=$(head -c 2000 /dev/zero | tr '\0' b)
writer() {  # $1 = loop number
  i=0; end=$(( $(date +%s) + 17 ))
  while [ $(date +%s) -lt $end ]; do
    i=$((i+1)); id=$(printf '0190b3a4-5c6d-7e8f-9a%02x-%012x' $1 $i)
    s=$(date +%s%3N)
    r=$(curl -s -o /dev/null -w '%{http_code} %{time_total}' -X PUT -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' -H 'If-None-Match: *' \
        -d "{\"kind\":\"note\",\"title\":\"w$1 n$i\",\"body\":\"$BODY\",\"content_type\":\"text/plain\"}" http://127.0.0.1:$PORT/v1/nodes/$id)
    echo "$s $r"
  done > $T-w$1.out
}
reader() {
  end=$(( $(date +%s) + 17 ))
  while [ $(date +%s) -lt $end ]; do
    s=$(date +%s%3N)
    r=$(curl -s -o /dev/null -w '%{http_code} %{time_total}' -H "Authorization: Bearer $KEY" "http://127.0.0.1:$PORT/v1/changes?limit=100")
    echo "$s $r"
  done > $T-r.out
}
writer 1 & W1=$!; writer 2 & W2=$!; reader & R=$!
sleep 5
scheme --libdirs "$L" --program $B/vin-t.sps $LIVE $D/srv-$3-backup.db > $T-vin.out 2>&1
cat $T-vin.out
wait $W1 $W2 $R
kill -TERM $S; wait $S; echo "server exit $?"
tail -3 $T-server.out

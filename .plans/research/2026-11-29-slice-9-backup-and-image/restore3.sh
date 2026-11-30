# Spike 9a item 6 (a), small writes: a killed server's -wal holding only a
# few in-place updates, beside a backup copied over the live file.
#   sh restore3.sh   (container, repo root)
. build/spike-9/backup/client.sh
L="build/spike-9/backup/lib:$(make -s libdirs)"
B=build/spike-9/backup; D=$B/data; R=$D/restore
files() { ls -la $1* 2>/dev/null | awk '{print $5, $9}' | tr '\n' ' '; echo; }
Q="PRAGMA integrity_check; SELECT 'nodes', count(*) FROM nodes; SELECT 'dave nodes', count(*), group_concat(state) FROM nodes WHERE owner = (SELECT id FROM accounts WHERE username='dave'); SELECT 'changes', count(*) FROM changes;"
cp $R/base.db $R/s.db
start_server $R/s.db 18955 $R/s-server.out; login 18955
ID=0190b3a4-5c6d-7e8f-9c00-000000000001
curl -s -o /dev/null -w 'create %{http_code}\n' -X PUT -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' -H 'If-None-Match: *' -d '{"kind":"note","title":"small","body":"b","content_type":"text/plain"}' http://127.0.0.1:18955/v1/nodes/$ID
kill -TERM $SPID; wait $SPID
echo "clean stop: $(files $R/s.db)"
scheme --libdirs "$L" --program $B/vin.sps $R/s.db $R/s-bk.db | tail -1
TECHO_DB_PATH=$PWD/$R/s-bk.db scheme --libdirs "$L" --program techo.sps migrate | tail -1
echo "backup: $(sqlite3 -readonly $R/s-bk.db "$Q" | tr '\n' ' ')"
start_server $R/s.db 18955 $R/s-server2.out
for r in 2 3 4 5; do
  case $r in 2|4) v=archive;; *) v=unarchive;; esac
  curl -s -o /dev/null -w "$v %{http_code}\n" -X POST -H "Authorization: Bearer $KEY" -H "If-Match: \"$((r-1))\"" http://127.0.0.1:18955/v1/nodes/$ID/$v
done
kill -9 $SPID; wait $SPID 2>/dev/null
echo "after kill -9: $(files $R/s.db)"
echo "live as it was: $(sqlite3 -readonly $R/s.db "$Q" | tr '\n' ' ')"
cp $R/s-bk.db $R/s.db
echo "backup copied over, -wal left: $(sqlite3 -readonly $R/s.db "$Q" 2>&1 | tr '\n' ' ')"
TECHO_DB_PATH=$PWD/$R/s.db CHEZ_HTTP_PORT=18956 timeout 5 scheme --libdirs "$L" --program techo.sps serve 2>&1 | head -2

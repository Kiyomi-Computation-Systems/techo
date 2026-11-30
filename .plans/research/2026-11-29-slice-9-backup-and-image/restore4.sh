# Spike 9a item 6 (a): serve the careless restore of restore3.sh and stop it
# cleanly: does its close fold the old -wal into the restored file?
. build/spike-9/backup/client.sh
R=build/spike-9/backup/data/restore
for s in "" -wal -shm; do cp $R/s.db$s $R/s4.db$s; done
start_server $R/s4.db 18957 $R/s4-server.out
curl -s -o /dev/null -w 'health %{http_code}\n' http://127.0.0.1:18957/health
kill -TERM $SPID; wait $SPID; echo "serve exit $?"; cat $R/s4-server.out
ls -la $R/s4.db* | awk '{print $5, $9}'
echo "cmp with the backup: $(cmp $R/s4.db $R/s-bk.db 2>&1 | head -1)"
sqlite3 -readonly $R/s4.db "PRAGMA integrity_check;" 2>&1 | head -4

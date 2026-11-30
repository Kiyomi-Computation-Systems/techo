# Spike 9a item 6: restores done carelessly, and the lock probes.
#   sh restore.sh   (container, repo root)
. build/spike-9/backup/client.sh
L="build/spike-9/backup/lib:$(make -s libdirs)"
B=build/spike-9/backup; D=$B/data; R=$D/restore
rm -rf $R; mkdir -p $R
P() { scheme --libdirs "$L" --program $B/lockprobe.sps "$@"; }
look() {  # a read-only look that leaves the file as it is: integrity, nodes, dave's nodes
  sqlite3 -readonly "$1" "PRAGMA integrity_check; SELECT 'nodes', count(*) FROM nodes; SELECT 'dave nodes', count(*) FROM nodes WHERE owner = (SELECT id FROM accounts WHERE username='dave'); SELECT 'journal', * FROM pragma_journal_mode;" 2>&1 | head -8 | tr '\n' ' '; echo
}
files() { ls -la $1* 2>/dev/null | awk '{print $5, $9}' | tr '\n' ' '; echo; }
cp $D/src.db $R/base.db
printf 'correct horse battery staple\n' | TECHO_DB_PATH=$PWD/$R/base.db scheme --libdirs "$L" --program techo.sps user add --username dave --email dave@example.com
scheme --libdirs "$L" --program $B/vin.sps $R/base.db $R/bk-r.db | tail -1
cp $R/bk-r.db $R/bk-w.db; TECHO_DB_PATH=$PWD/$R/bk-w.db scheme --libdirs "$L" --program techo.sps migrate | tail -1
echo "backup: "; look $R/bk-w.db

echo "=== (a) a killed server's -wal beside a backup copied over the live file"
for v in w r; do
  cp $R/base.db $R/a$v.db
  start_server $R/a$v.db 18951 $R/a$v-server.out; login 18951
  writes 18951 1 4 $R/a$v-w.out
  echo "writes answered: $(cut -d' ' -f2 $R/a$v-w.out | sort | uniq -c | tr '\n' ' ')"
  kill -9 $SPID; wait $SPID 2>/dev/null
  echo "after kill -9: $(files $R/a$v.db)"
  echo "the live file as it was (read-only look): $(look $R/a$v.db)"
  cp $R/bk-$v.db $R/a$v.db
  echo "-- cp bk-$v.db over it, -wal and -shm left: $(files $R/a$v.db)"
  echo "read-only look: $(look $R/a$v.db)"
  echo "techo serve's check:"; TECHO_DB_PATH=$PWD/$R/a$v.db CHEZ_HTTP_PORT=18952 timeout 5 scheme --libdirs "$L" --program techo.sps serve 2>&1 | head -3
  echo "techo migrate:"; TECHO_DB_PATH=$PWD/$R/a$v.db scheme --libdirs "$L" --program techo.sps migrate 2>&1 | tail -2
  echo "after migrate: $(files $R/a$v.db)"
  echo "read-only look after migrate: $(look $R/a$v.db)"
done
echo "-- control: the same kill, then -wal and -shm removed before the copy"
cp $R/base.db $R/ac.db
start_server $R/ac.db 18951 $R/ac-server.out; login 18951; writes 18951 1 3 $R/ac-w.out
kill -9 $SPID; wait $SPID 2>/dev/null
rm $R/ac.db-wal $R/ac.db-shm; cp $R/bk-w.db $R/ac.db
echo "look: $(look $R/ac.db)"

echo "=== lock probes"
cp $R/base.db $R/lk.db
echo "no server:"; P $R/lk.db fcntl-db fcntl-shm sqlite-x ckpt; echo "  files after: $(files $R/lk.db)"
start_server $R/lk.db 18953 $R/lk-server.out; login 18953
echo "server pid $SPID, idle:"; P $R/lk.db fcntl-db fcntl-shm sqlite-x ckpt
writes 18953 1 4 $R/lk-w.out & WP=$!
sleep 1; echo "server busy (a client writing):"; P $R/lk.db fcntl-db fcntl-shm sqlite-x
wait $WP; echo "  the writes during the probes: $(cut -d' ' -f2 $R/lk-w.out | sort | uniq -c | tr '\n' ' ')"
kill -TERM $SPID; wait $SPID
echo "server stopped:"; P $R/lk.db fcntl-db fcntl-shm sqlite-x

echo "=== (b) a restore while the server runs"
for how in mv cp; do
  cp $R/base.db $R/b$how.db; cp $R/bk-w.db $R/b$how-backup.db
  start_server $R/b$how.db 18954 $R/b$how-server.out; login 18954
  writes 18954 2 10 $R/b$how-w.out & WP=$!
  sleep 3
  T=$(date +%s%3N)
  if [ $how = mv ]; then mv $R/b$how-backup.db $R/b$how.db; else cp $R/b$how-backup.db $R/b$how.db; fi
  echo "-- $how backup over the live file at $T: $(files $R/b$how.db)"
  sleep 3
  echo "a second process's read-only look, server still up: $(look $R/b$how.db)"
  wait $WP
  kill -TERM $SPID; wait $SPID; echo "server exit $?"
  awk -v t=$T '{ if ($1 < t) b[$2]++; else a[$2]++ } END { printf "PUT answers before the %s: ", "'$how'"; for (k in b) printf "%s x%d ", k, b[k]; printf "; after: "; for (k in a) printf "%s x%d ", k, a[k]; print "" }' $R/b$how-w.out
  echo "server log statuses: $(grep -o 'status=[0-9]*' $R/b$how-server.out | sort | uniq -c | tr '\n' ' ')"
  grep -v '^request' $R/b$how-server.out | head -5
  echo "after the stop: $(files $R/b$how.db)"
  echo "look: $(look $R/b$how.db)"
  ok_after=$(awk -v t=$T '$1 >= t && $2 == 201 {print $4}' $R/b$how-w.out | tail -1)
  echo "the last node acknowledged after the $how, $ok_after: $(sqlite3 -readonly $R/b$how.db "SELECT count(*) FROM nodes WHERE title LIKE 't2 n%'" 2>&1) of client 2's nodes in the file"
done

# Spike 9a item 6, after restore.sh: what is under the -wal that was left,
# and what a read-write open of a careless restore does.   sh restore2.sh
B=build/spike-9/backup; D=$B/data; R=$D/restore
look() {
  sqlite3 -readonly "$1" "PRAGMA integrity_check; SELECT 'nodes', count(*) FROM nodes; SELECT 'dave nodes', count(*) FROM nodes WHERE owner = (SELECT id FROM accounts WHERE username='dave'); SELECT 'journal', * FROM pragma_journal_mode;" 2>&1 | head -8 | tr '\n' ' '; echo
}
files() { ls -la $1* 2>/dev/null | awk '{print $5, $9}' | tr '\n' ' '; echo; }
for f in bmv bcp; do
  cp $R/$f.db $R/$f-x.db
  echo "$f: the main file alone (its -wal and -shm not copied): $(look $R/$f-x.db)"
  echo "  cmp with the backup: $(cmp $R/$f-x.db $R/bk-w.db && echo identical)"
done
echo "--- (a) again: aw.db, the backup with the killed server's -wal beside it"
for s in "" -wal -shm; do cp $R/aw.db$s $R/aw2.db$s; done
echo "before: $(files $R/aw2.db)"
echo "sqlite3 read-write 'select 1': $(sqlite3 $R/aw2.db 'select 1' 2>&1)"
echo "after: $(files $R/aw2.db)"
echo "cmp main file with the backup: $(cmp $R/aw2.db $R/bk-w.db 2>&1 | head -1)"
echo "look: $(look $R/aw2.db)"
echo "sqlite3 read-write 'PRAGMA integrity_check': $(sqlite3 $R/aw2.db 'PRAGMA integrity_check' 2>&1 | head -3 | tr '\n' ' ')"
echo "after: $(files $R/aw2.db)"

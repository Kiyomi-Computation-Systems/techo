# Spike 9a item 4, more edges: a target that is a valid database; migrate on
# a partial file after its journal was rolled back; a partial file whose
# journal was deleted.   sh edge2.sh   (inside the container, repo root)
L="build/spike-9/backup/lib:$(make -s libdirs)"
B=build/spike-9/backup; D=$B/data; E=$D/edge
V() { scheme --libdirs "$L" --program $B/vin.sps "$@" 2>&1 | grep -v '^sqlite '; }
echo "--- 1b. target is a valid, non-empty database"; cp $D/copy353.db $E/valid.db; V $D/src.db $E/valid.db; ls -la $E/valid.db* | awk '{print $5, $9}'
echo "--- 7e. migrate on the rolled-back (0-byte) partial file"
ls -la $E/killed2.db | awk '{print $5, $9}'
TECHO_DB_PATH=$PWD/$E/killed2.db scheme --libdirs "$L" --program techo.sps migrate; echo "migrate exit $?"
sqlite3 $E/killed2.db 'SELECT count(*) FROM nodes; SELECT count(*) FROM accounts;'
echo "--- 9. kill -9 after 0.7 s, then the journal deleted"
rm -f $E/k3.db $E/k3.db-journal
scheme --libdirs "$L" --program $B/vin.sps $D/big.db $E/k3.db > /dev/null 2>&1 & P=$!; sleep 0.7; kill -9 $P; wait $P 2>/dev/null; echo "exit $?"
rm $E/k3.db-journal; ls -la $E/k3.db* | awk '{print $5, $9}'
od -A d -t u1 -j 16 -N 4 $E/k3.db | head -1
sqlite3 "file:$E/k3.db?immutable=1" 'PRAGMA page_count; PRAGMA user_version; PRAGMA application_id;' 2>&1 | head -3
TECHO_DB_PATH=$PWD/$E/k3.db CHEZ_HTTP_PORT=18932 timeout 10 scheme --libdirs "$L" --program techo.sps serve; echo "serve exit $?"
cp $E/k3.db $E/k3m.db
TECHO_DB_PATH=$PWD/$E/k3m.db scheme --libdirs "$L" --program techo.sps migrate; echo "migrate exit $?"
sqlite3 "file:$E/k3m.db?immutable=1" 'PRAGMA quick_check;' 2>&1 | head -3
sqlite3 "file:$E/k3m.db?immutable=1" 'SELECT count(*) FROM accounts; SELECT count(*) FROM changes;' 2>&1 | head -3
echo "--- 9b. VACUUM INTO over the journal-less partial"; V $D/src.db $E/k3.db

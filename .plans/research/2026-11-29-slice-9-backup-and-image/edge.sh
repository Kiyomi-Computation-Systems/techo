# Spike 9a item 4: VACUUM INTO's edges: the target exists, empty, a
# read-only or missing directory, a full disk (RLIMIT_FSIZE, /dev/full), and
# a kill part way.   sh edge.sh   (inside the container, repo root)
L="build/spike-9/backup/lib:$(make -s libdirs)"
B=build/spike-9/backup; D=$B/data; E=$D/edge
rm -rf $E; mkdir -p $E
V() { scheme --libdirs "$L" --program $B/vin.sps "$@" 2>&1 | grep -v '^sqlite '; }
echo "--- 1. target exists, not empty (a 4 KiB file of x)"; head -c 4096 /dev/zero | tr '\0' x > $E/exists.db; V $D/src.db $E/exists.db; ls -la $E/exists.db* | awk '{print $5, $9}'
echo "--- 2. target exists, empty"; : > $E/empty.db; V $D/src.db $E/empty.db; ls -la $E/empty.db* | awk '{print $5, $9}'
echo "--- 3. target directory read-only"; mkdir $E/ro; chmod 555 $E/ro; V $D/src.db $E/ro/x.db; ls -la $E/ro; chmod 755 $E/ro
echo "--- 4. target directory missing"; V $D/src.db $E/nodir/x.db
echo "--- 5. file size limit 100 MiB (SIGXFSZ ignored, so a write gets EFBIG)"
( trap '' XFSZ; ulimit -f 102400; V $D/big.db $E/fsize.db ); ls -la $E/fsize.db* | awk '{print $5, $9}'
echo "--- 6. /dev/full as the target"; V $D/src.db /dev/full
echo "--- 7. kill -9 after 0.7 s"
scheme --libdirs "$L" --program $B/vin.sps $D/big.db $E/killed.db > /dev/null 2>&1 & P=$!; sleep 0.7; kill -9 $P; wait $P; echo "exit $?"
ls -la $E/killed.db* | awk '{print $5, $9}'
od -A d -t x1 -N 32 $E/killed.db-journal | head -2
echo "--- 7b. techo serve's check on the partial file (read-only open)"
cp $E/killed.db $E/killed2.db; cp $E/killed.db-journal $E/killed2.db-journal
TECHO_DB_PATH=$PWD/$E/killed2.db CHEZ_HTTP_PORT=18932 timeout 10 scheme --libdirs "$L" --program techo.sps serve; echo "serve exit $?"
TECHO_DB_PATH=$PWD/$E/killed2.db scheme --libdirs "$L" --program techo.sps migrate; echo "migrate exit $?"
echo "--- 7c. a read-write open (sqlite3 CLI) of the partial file rolls the journal back"
sqlite3 $E/killed2.db 'PRAGMA integrity_check; PRAGMA page_count; PRAGMA user_version;' 2>&1 | head -5
ls -la $E/killed2.db* | awk '{print $5, $9}'
echo "--- 7d. VACUUM INTO the killed path again"; V $D/src.db $E/killed.db
echo "--- 8. kill -TERM after 0.7 s"
scheme --libdirs "$L" --program $B/vin.sps $D/big.db $E/termed.db > /dev/null 2>&1 & P=$!; sleep 0.7; kill -TERM $P; wait $P; echo "exit $?"
ls -la $E/termed.db* | awk '{print $5, $9}'

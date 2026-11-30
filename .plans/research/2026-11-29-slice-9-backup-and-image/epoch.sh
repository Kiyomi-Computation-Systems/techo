# Spike 9a item 7: a one-row counter table survives VACUUM INTO, and its cost.
B=build/spike-9/backup; D=$B/data; L="$B/lib:$(make -s libdirs)"
E=$D/epoch; rm -rf $E; mkdir -p $E
cp $D/src.db $E/e.db
sqlite3 $E/e.db "CREATE TABLE restores (id INTEGER PRIMARY KEY CHECK (id = 1), n INTEGER NOT NULL) STRICT; INSERT INTO restores VALUES (1, 0); UPDATE restores SET n = n + 7;"
scheme --libdirs "$L" --program $B/vin.sps $E/e.db $E/e-copy.db | tail -1
for f in e.db e-copy.db; do echo "$f: $(sqlite3 "file:$E/$f?immutable=1" "SELECT 'restores.n', n FROM restores; SELECT 'user_version', user_version FROM pragma_user_version; SELECT 'application_id', application_id FROM pragma_application_id; SELECT 'schema_version', schema_version FROM pragma_schema_version;" | tr '\n' ' ')"; done
echo "the copy's check with an extra table: $(TECHO_DB_PATH=$PWD/$E/e-copy.db scheme --libdirs "$(make -s libdirs)" --program techo.sps migrate | tr '\n' ' ')"
echo "--- cost, on live5.db (account A: 5,000,000 changes)"
sqlite3 $D/live5.db "CREATE TABLE IF NOT EXISTS restores (id INTEGER PRIMARY KEY CHECK (id = 1), n INTEGER NOT NULL) STRICT; INSERT OR IGNORE INTO restores VALUES (1, 0);"
scheme --libdirs "$L" --program $B/feedcost.sps $D/live5.db 200
CHEZ_SQLITE3_LIBRARY=$PWD/build/ci-sqlite/libsqlite3.so scheme --libdirs "$L" --program $B/feedcost.sps $D/live5.db 200
ls -la $D/live5.db* | awk '{print $5, $9}'

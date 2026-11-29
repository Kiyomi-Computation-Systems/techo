d=build/spike-7c
L="build/review-7b-build:$(make -s libdirs)"
echo "== default sqlite"; scheme --libdirs "$L" --program $d/intr.sps build/review-7b-build/p50.db $d/s1.db 2>&1
echo "== 3.45.1"; CHEZ_SQLITE3_LIBRARY=$PWD/build/ci-sqlite/libsqlite3.so scheme --libdirs "$L" --program $d/intr.sps build/review-7b-build/p50.db $d/s2.db 2>&1

# items 1 and 2, both files, both versions, one after another
d=build/spike-7c
L="$d/lib:$(make -s libdirs)"
for f in p50 p200; do
  scheme --libdirs "$L" --program $d/cost.sps $d/data/$f.db all > $d/out/cost-$f-353.txt 2>&1
  CHEZ_SQLITE3_LIBRARY=$PWD/build/ci-sqlite/libsqlite3.so scheme --libdirs "$L" --program $d/cost.sps $d/data/$f.db all > $d/out/cost-$f-345.txt 2>&1
done
echo done > $d/out/cost-done.txt

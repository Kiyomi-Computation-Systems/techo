# Spike 7c item 2 again, quiet: the heavy 200k cases' interrupt latency.
d=build/spike-7c
L="$d/lib:$(make -s libdirs)"
while [ ! -f $d/out/load-done.txt ]; do sleep 5; done
for c in "in caps: ba* active" "in caps: ba* trashed" "in caps: ba* deep page" "lifted: 10 distinct"; do
  scheme --libdirs "$L" --program $d/cost.sps $d/data/p200.db "$c" >> $d/out/lat-p200-353-quiet.txt 2>&1
  CHEZ_SQLITE3_LIBRARY=$PWD/build/ci-sqlite/libsqlite3.so scheme --libdirs "$L" --program $d/cost.sps $d/data/p200.db "$c" >> $d/out/lat-p200-345-quiet.txt 2>&1
done
echo done > $d/out/lat-done.txt

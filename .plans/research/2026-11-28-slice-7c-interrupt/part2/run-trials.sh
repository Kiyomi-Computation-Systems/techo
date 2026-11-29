# Spike 7c item 4 b-d: the full trial runs, one after another.
d=build/spike-7c
L="$d/proto:$d/lib:$(make -s libdirs)"
t() { scheme --libdirs "$L" --program $d/trials.sps $d/data/p50.db "$@"; }
for v in sketch watchdog fixed fixed-watchdog; do
  for j in search-light search-scan short; do
    t $v $j 10000 2 > $d/out/trials-353-$v-$j.txt 2>&1
  done
done
for v in sketch fixed-watchdog; do t $v search-prefix 400 4 > $d/out/trials-353-$v-search-prefix.txt 2>&1; done
for v in bug-keep-db bug-no-mutex; do t $v search-light 2000 2 > $d/out/trials-353-$v-search-light.txt 2>&1; done
export CHEZ_SQLITE3_LIBRARY=$PWD/build/ci-sqlite/libsqlite3.so
for v in sketch fixed-watchdog; do
  for j in search-light short; do t $v $j 10000 2 > $d/out/trials-345-$v-$j.txt 2>&1; done
done
echo done > $d/out/trials-done.txt

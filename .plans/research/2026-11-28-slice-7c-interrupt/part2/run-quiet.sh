# Spike 7c: the runs that want a quiet machine, after cost and trials.
d=build/spike-7c
L="$d/lib:$(make -s libdirs)"; LP="$d/proto:$L"
V345="CHEZ_SQLITE3_LIBRARY=$PWD/build/ci-sqlite/libsqlite3.so"
# every case again, alone, on a quiet machine (the first runs had other probes beside them)
for f in p50 p200; do
  scheme --libdirs "$L" --program $d/cost.sps $d/data/$f.db all alone > $d/out/cost-$f-353-quiet.txt 2>&1
  env $V345 scheme --libdirs "$L" --program $d/cost.sps $d/data/$f.db all alone > $d/out/cost-$f-345-quiet.txt 2>&1
done
# windows forced, and their width
env $V345 scheme --libdirs "$LP" --program $d/window.sps $d/data/p50.db > $d/out/window-345.txt 2>&1
scheme --libdirs "$LP" --program $d/wsize.sps $d/data/p50.db > $d/out/wsize-353.txt 2>&1
env $V345 scheme --libdirs "$LP" --program $d/wsize.sps $d/data/p50.db > $d/out/wsize-345.txt 2>&1
# the watchdog's cost to fast reads
scheme --libdirs "$LP" --program $d/fastlat.sps $d/data/p50.db 5 > $d/out/fastlat-353.txt 2>&1
# the highlight page
mkdir -p $d/data/hl353 $d/data/hl345
scheme --libdirs "$L" --program $d/hl-cost.sps $d/data/hl353 > $d/out/hl-cost-353.txt 2>&1
env $V345 scheme --libdirs "$L" --program $d/hl-cost.sps $d/data/hl345 > $d/out/hl-cost-345.txt 2>&1
echo done > $d/out/quiet-done.txt

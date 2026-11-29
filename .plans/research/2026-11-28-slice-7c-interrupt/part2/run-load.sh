# Spike 7c item 3 (and item 5 at 200k): servers on loopback, curl as clients.
d=build/spike-7c
qa=$d/out/q-ba.txt; ql=$d/out/q-lift10.txt
{
echo "== A: two readers held by ba* trashed (in the caps), 200k notes"
sh $d/load3.sh today sketch p200 10000 $qa trashed A-today-10s
sh $d/load3.sh today sketch p200 1000 $qa trashed A-today-1s
for t in 10000 5000 2000 1000; do sh $d/load3.sh proto sketch p200 $t $qa trashed A-proto-$t; done
echo "== B: two readers held by 10 spellings of ba* (prefix cap lifted), 200k notes"
sh $d/load3.sh lift:today sketch p200 10000 $ql trashed B-today-10s
sh $d/load3.sh lift:today sketch p200 1000 $ql trashed B-today-1s
for t in 10000 5000 2000 1000; do sh $d/load3.sh lift:proto sketch p200 $t $ql trashed B-proto-$t; done
echo "== C: a flood, 4 clients sending ba* trashed again and again for 20 s, 200k notes"
sh $d/load3f.sh today sketch p200 10000 $qa trashed C-today-10s 4 20
sh $d/load3f.sh proto sketch p200 2000 $qa trashed C-proto-2s 4 20
sh $d/load3f.sh proto sketch p200 1000 $qa trashed C-proto-1s 4 20
echo "== item 5 at 200k"
sh $d/demo5.sh today 1 p200
sh $d/demo5.sh proto 1 p200
} > $d/out/load.txt 2>&1
echo done > $d/out/load-done.txt

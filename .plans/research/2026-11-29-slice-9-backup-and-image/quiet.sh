# Spike 9a item 4: VACUUM INTO of big.db on a quiet file, sampled every 200 ms.
#   sh quiet.sh TAG   (inside the container; CHEZ_SQLITE3_LIBRARY picks the SQLite)
L="build/spike-9/backup/lib:$(make -s libdirs)"
D=build/spike-9/backup/data
O=$D/out-$1.db
rm -f $O $O-journal
df -k --output=avail $D | tail -1 > $D/df0
scheme --libdirs "$L" --program build/spike-9/backup/vin.sps $D/big.db $O &
P=$!
peak=0; base=$(cat $D/df0); maxj=0; maxo=0
while kill -0 $P 2>/dev/null; do
  a=$(df -k --output=avail $D | tail -1); used=$((base - a)); [ $used -gt $peak ] && peak=$used
  j=$(stat -c %s $O-journal 2>/dev/null || echo 0); [ $j -gt $maxj ] && maxj=$j
  o=$(stat -c %s $O 2>/dev/null || echo 0); [ $o -gt $maxo ] && maxo=$o
  t=$(ls /tmp 2>/dev/null | wc -l)
  sleep 0.2
done
wait $P
echo "peak df growth KiB $peak; max out bytes $maxo; max journal bytes $maxj; files in /tmp $t"
ls -la $O* | awk '{print $5, $9}'

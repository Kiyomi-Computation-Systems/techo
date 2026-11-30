# Spike 9a item 1: what `techo serve` and `techo migrate` say of a VACUUM INTO copy.
#   sh cli-copy.sh COPY  (run inside the container from the repo root)
L=$(make -s libdirs)
D=build/spike-9/backup/data
C=$D/cli-$(basename $1)
rm -f $C $C-wal $C-shm; cp $1 $C
echo "--- serve on the copy as it is"
TECHO_DB_PATH=$PWD/$C CHEZ_HTTP_HOST=127.0.0.1 CHEZ_HTTP_PORT=18931 timeout 20 scheme --libdirs "$L" --program techo.sps serve; echo "exit $?"
ls $C* | tr '\n' ' '; echo
echo "--- migrate on the copy"
TECHO_DB_PATH=$PWD/$C scheme --libdirs "$L" --program techo.sps migrate; echo "exit $?"
ls -la $C* | awk '{print $5, $9}'
od -A d -t u1 -j 18 -N 2 $C | head -1
echo "--- migrate again"
TECHO_DB_PATH=$PWD/$C scheme --libdirs "$L" --program techo.sps migrate; echo "exit $?"
echo "--- serve on the migrated copy (SIGTERM after 3 s)"
TECHO_DB_PATH=$PWD/$C CHEZ_HTTP_HOST=127.0.0.1 CHEZ_HTTP_PORT=18931 scheme --libdirs "$L" --program techo.sps serve > $C.serve.log 2>&1 &
P=$!; sleep 3; curl -s -o /dev/null -w 'health %{http_code}\n' http://127.0.0.1:18931/health; kill -TERM $P; wait $P; echo "exit $?"; cat $C.serve.log
ls $C* | tr '\n' ' '; echo

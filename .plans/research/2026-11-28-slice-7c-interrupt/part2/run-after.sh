# waits for the cost and trial runs, then runs the quiet ones and the load ones
d=build/spike-7c
while [ ! -f $d/out/cost-done.txt ] || [ ! -f $d/out/trials-done.txt ]; do sleep 5; done
sh $d/run-quiet.sh > $d/out/run-quiet.log 2>&1
sh $d/run-load.sh > $d/out/run-load.log 2>&1

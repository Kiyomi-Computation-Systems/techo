# Spike 7c item 4a: a read stopped at its deadline, end to end.
. build/spike-7c/srv.sh
o=build/spike-7c/out/demo4a-fw
srv_start proto p50 1 300 18477 $o SPIKE_VARIANT=${VARIANT:-sketch} || exit 1
H="Authorization: Bearer $KEY"
echo "== search ba* trashed (700 ms alone), deadline 300 ms, one reader"
curl -s -o /dev/null -w 'search: %{http_code} after %{time_total} s\n' -H "$H" 'http://127.0.0.1:18477/v1/search?q=ba*&state=trashed'
echo "== at once, a node on the same reader"
curl -s -w '\nnode: %{http_code} after %{time_total} s\n' -H "$H" 'http://127.0.0.1:18477/v1/nodes/019a0100-0000-7000-8000-0000000004d2' | cut -c1-160
sleep 0.5
echo "== today, the same search with no deadline issue: search baaa"
curl -s -o /dev/null -w 'search baaa: %{http_code} after %{time_total} s\n' -H "$H" 'http://127.0.0.1:18477/v1/search?q=baaa'
srv_stop
echo "== request log"; cat $o.log
echo "== the prototype's events (stderr)"; cat $o.err

# loose-ends runner v3 (root, rc hook of the throwaway copy le_prof.img): cmd.N from the Mac in the background,
# out.N uploaded every 15 s and at the end; killed after T s (first line "#T=<s>", default 300)
trap "" HUP TERM INT; B=http://192.168.1.28:8765; n=1
echo "le runner v4 (HUP/TERM ignored) $(date +%s)" > /tmp/le_out.0; /usr/bin/curl -s -m 30 -T /tmp/le_out.0 $B/up/out.0
while :; do
  if /usr/bin/curl -s -f -m 20 -o /tmp/le_cmd.$n $B/cmd.$n; then
    grep -q LE_STOP /tmp/le_cmd.$n && break
    T=$(sed -n '1s/^#T=//p' /tmp/le_cmd.$n); T=${T:-300}
    /usr/bin/nohup /bin/sh /tmp/le_cmd.$n > /tmp/le_out.$n 2>&1 & p=$!; t=0
    while kill -0 $p 2>/dev/null && [ $t -lt $T ]; do sleep 15; t=$((t+15)); /usr/bin/curl -s -m 30 -T /tmp/le_out.$n $B/up/out.$n; done
    kill -0 $p 2>/dev/null && { kill -9 $p; echo "LE: killed after ${T}s" >> /tmp/le_out.$n; }
    echo "LE: end $(date +%s)" >> /tmp/le_out.$n; /usr/bin/curl -s -m 60 -T /tmp/le_out.$n $B/up/out.$n; n=$((n+1))
  else sleep 10; fi
done

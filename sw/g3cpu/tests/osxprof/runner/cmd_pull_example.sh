#T=400
snap() { echo "=== $1 $(date +%s)"; /usr/sbin/netstat -s -p tcp; /usr/sbin/netstat -s -p ip; /usr/sbin/netstat -in; /usr/sbin/netstat -m; }
snap before
t0=$(date +%s); /usr/bin/curl -s http://192.168.1.80/100MB.bin | /usr/bin/openssl md5; echo "pull $(( $(date +%s) - t0 )) s"
snap after

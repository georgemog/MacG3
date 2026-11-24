#!/bin/sh
# ofq.sh WAIT "cmd" ... : type each OF line, print new console output with echo noise stripped
cd /media/fat/macg3/puma; W=$1; shift
for c in "$@"; do L=$(wc -c < tty.log); ./of.sh "$c"; sleep $W
  echo ">>> $c"; tail -c +$((L+1)) tty.log | tr -d '\033' | sed 's/\[[0-9]*[A-Z@]//g; s/\[1@.//g' | tr '\r' '\n' | grep -v '^ *$' | tail -n 40; done

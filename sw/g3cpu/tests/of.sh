#!/bin/sh
# Type one line at the guest's Open Firmware prompt over /dev/ttyS1 (one char per 50 ms, then CR).
# Usage: ./of.sh "printenv boot-device"
s="$1"
while [ -n "$s" ]; do
  c=$(printf "%s" "$s" | cut -c1); s=$(printf "%s" "$s" | cut -c2-)
  [ -z "$c" ] && c=" "
  printf "%s" "$c" > /dev/ttyS1; sleep 0.05
done
printf "\r" > /dev/ttyS1

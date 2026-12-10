#!/bin/sh
# G3CORE wrapper for run_main.sh (tests only): `powerwatch` lets the guest run on for SLOW seconds (default 15) after
# Cuda POWER_DOWN / RESTART_SYSTEM before the real powerwatch stops core #1, so the screen shows what the guest does
# after the command (OS X: the kernel's last console lines) instead of being frozen ~100 ms later. Everything else
# goes straight to g3core.
G=/media/fat/macg3/main/g3core
if [ "$1" = powerwatch ]; then
  n=$(( ${2:-30} * 10 ))
  while [ $n -gt 0 ]; do
    $G power > /dev/null 2>&1; rc=$?
    [ $rc -eq 10 ] || [ $rc -eq 11 ] && { sleep ${SLOW:-15}; exec $G "$@"; }
    usleep 100000 2> /dev/null || sleep 0.1
    n=$((n - 1))
  done
  exit 0          # timeout, as g3core powerwatch
fi
exec $G "$@"

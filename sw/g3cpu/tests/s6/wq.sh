#!/bin/sh
# wait (max $2 s) for line "$1" in chain.log, then: sh "$@" (rest)
P=$1; T=$2; shift 2; i=0
until grep -q "$P" chain.log; do sleep 5; i=$((i+5)); [ $i -ge $T ] && { echo "$(date +%T) wq gave up on $P" >> chain.log; exit 1; }; done
sh "$@"

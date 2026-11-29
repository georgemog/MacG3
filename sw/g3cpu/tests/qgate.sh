#!/bin/sh
# qgate.sh: enforce session priority on board.lock waiters (coordinator, 2026-11-29).
# Priority order (first = highest): cs (clean-shutdown), jt (jit-translate), ab (ab922), ls (jit-ldst-fallback), rt (jit-smc-retrans),
# nv (nvram86-slow), cow (disk-cow), kit (coordinator kit installs, last).
# Owner of a process = first "<tag>/" path token (tag from ORDER, not preceded by a letter) in its cmdline.
# A waiting flock (a flock process with no children = not holding the lock) is SIGSTOPped while any
# higher-priority owner still has live processes, and SIGCONTed once none do. Lock holders are never touched.
# Nothing is killed. Idles while no owner has processes; exits after 36 h. Log: /media/fat/macg3/qgate.log
#
# Cost (v2, 2026-11-29): v1 forked a tr|grep|head|grep pipeline per PID every 5 s (~5 s CPU per scan on MiSTer2's
# single Linux CPU, the one Main_MiSTer uses for hps_io), which slowed guest boots. v2 reads /proc/*/stat with
# shell builtins (no fork), runs one grep over all cmdlines per cycle, and scans every ${QG_INT:-15} s.
ORDER="cs jt ab ls rt nv cow kit"
ALT=$(echo $ORDER | tr " " "|")
LOG=/media/fat/macg3/qgate.log
INT=${QG_INT:-15}
END=$(( $(date +%s) + 129600 ))

echo "$(date '+%F %T') qgate v2 start pid $$ order: $ORDER int ${INT}s" >> $LOG
while [ $(date +%s) -lt $END ]; do
	# one fork: "pid tag" for every process whose cmdline names a tag path (first match per pid)
	owners=$(grep -a -o -H -E "(^|[^a-z])($ALT)/" /proc/[0-9]*/cmdline 2>/dev/null |
		awk -F: -v me=$$ '{ split($1, a, "/"); p = a[3]; if (p == me || (p in s)) next;
			t = $2; gsub(/[^a-z]/, "", t); s[p] = 1; print p, t }')
	if [ -z "$owners" ]; then sleep 30; continue; fi
	live=" $(echo "$owners" | awk '{print $2}' | tr '\n' ' ')"
	# builtins only: collect flock pids, their state, and every ppid
	flocks=""; ppids=" "
	for f in /proc/[0-9]*/stat; do
		{ read -r line < "$f"; } 2>/dev/null || continue
		set -- $line
		ppids="$ppids$4 "
		[ "$2" = "(flock)" ] && flocks="$flocks $1:$3"
	done
	for fs in $flocks; do
		p=${fs%%:*}; st=${fs#*:}
		case "$ppids" in *" $p "*) continue;; esac          # has a child: lock holder, leave alone
		o=$(echo "$owners" | awk -v p=$p '$1 == p {print $2}')
		[ -n "$o" ] || continue
		block=0
		for h in $ORDER; do
			[ "$h" = "$o" ] && break
			case "$live" in *" $h "*) block=1; break;; esac
		done
		if [ $block = 1 ] && [ "$st" != "T" ]; then
			kill -STOP $p && echo "$(date '+%F %T') STOP $p ($o) live:$live" >> $LOG
		elif [ $block = 0 ] && [ "$st" = "T" ]; then
			kill -CONT $p && echo "$(date '+%F %T') CONT $p ($o) live:$live" >> $LOG
		fi
	done
	sleep $INT
done
# safety: resume anything still stopped
for f in /proc/[0-9]*/stat; do
	{ read -r line < "$f"; } 2>/dev/null || continue
	set -- $line
	[ "$2" = "(flock)" ] && [ "$3" = "T" ] && kill -CONT $1 && echo "$(date '+%F %T') CONT $1 (exit)" >> $LOG
done
echo "$(date '+%F %T') qgate exit" >> $LOG

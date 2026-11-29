#!/bin/sh
# qgate.sh: enforce session priority on board.lock waiters (coordinator, 2026-11-29).
# Priority order (first = highest): cs (clean-shutdown), jt (jit-translate), ab (ab922), ls (jit-ldst-fallback), nv (nvram86-slow),
# cow (disk-cow), kit (coordinator kit installs, last).
# Owner of a process = first "<tag>/" path token (tag from ORDER) in its cmdline (cwd /media/fat/macg3/main).
# A waiting flock (a flock process with no children = not holding the lock) is SIGSTOPped while any
# higher-priority owner still has live processes, and SIGCONTed once none do. Lock holders are never touched.
# Nothing is killed. Idles while no owner has processes; exits after 36 h. Log: /media/fat/macg3/qgate.log
ORDER="cs jt ab ls nv cow kit"
ALT=$(echo $ORDER | tr " " "|")
LOG=/media/fat/macg3/qgate.log
END=$(( $(date +%s) + 129600 ))

owner() { # $1 = pid -> owner tag or empty
	{ tr '\0' ' ' < /proc/$1/cmdline; } 2>/dev/null | grep -oE "(^| |=|/main/)($ALT)/" | head -1 | grep -oE "($ALT)"
}
haschild() { grep -lqs "^PPid:[[:space:]]*$1\$" /proc/[0-9]*/status; }

echo "$(date '+%F %T') qgate start pid $$ order: $ORDER" >> $LOG
while [ $(date +%s) -lt $END ]; do
	live=""
	for p in $(ls /proc | grep -E '^[0-9]+$'); do
		[ "$p" = "$$" ] && continue
		o=$(owner $p); [ -n "$o" ] && live="$live $o"
	done
	[ -z "$live" ] && { sleep 30; continue; }   # idle: wait for new jobs (until END)
	for p in $(ls /proc | grep -E '^[0-9]+$'); do
		c=$(cat /proc/$p/comm 2>/dev/null); [ "$c" = "flock" ] || continue
		haschild $p && continue                 # holder: leave alone
		o=$(owner $p); [ -n "$o" ] || continue
		block=0
		for h in $ORDER; do
			[ "$h" = "$o" ] && break
			case " $live " in *" $h "*) block=1; break;; esac
		done
		st=$(awk '/^State:/{print $2}' /proc/$p/status 2>/dev/null)
		if [ $block = 1 ] && [ "$st" != "T" ]; then
			kill -STOP $p && echo "$(date '+%F %T') STOP $p ($o) live:$live" >> $LOG
		elif [ $block = 0 ] && [ "$st" = "T" ]; then
			kill -CONT $p && echo "$(date '+%F %T') CONT $p ($o) live:$live" >> $LOG
		fi
	done
	sleep 5
done
# safety: resume anything still stopped
for p in $(ls /proc | grep -E '^[0-9]+$'); do
	[ "$(cat /proc/$p/comm 2>/dev/null)" = "flock" ] || continue
	[ "$(awk '/^State:/{print $2}' /proc/$p/status 2>/dev/null)" = "T" ] && kill -CONT $p && echo "$(date '+%F %T') CONT $p (exit)" >> $LOG
done
echo "$(date '+%F %T') qgate exit" >> $LOG

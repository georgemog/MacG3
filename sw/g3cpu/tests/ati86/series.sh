#!/bin/sh
# series.sh NAME... : (SKIPQ=NAME: that job is already queued) for each: queue ati_job.sh NAME under board.lock on MiSTer2, wait for its run_main start, drive.sh
# NAME (Speedometer x3 + ASP + Shut Down), wait for "end NAME" in ati.log.
H=root@192.168.1.98; W=$(cd $(dirname $0); pwd)
for N in "$@"; do
  # lines of ati.log after the last "start NAME"
  AFT="awk '/ start $N\$/{b=\"\"} {b=b \$0 \"\\n\"} END{printf \"%s\", b}' /media/fat/macg3/ati86/ati.log"
  C=$(ssh -o BatchMode=yes $H "grep -c ' start $N\$' /media/fat/macg3/ati86/ati.log")   # this job's start = one more
  [ "$N" = "$SKIPQ" ] || ssh -o BatchMode=yes $H "cd /media/fat/macg3/ati86 && (nohup flock /media/fat/macg3/board.lock sh ati_job.sh $N $JSECS > /dev/null 2>&1 &)"
  sleep 5
  until ssh -o BatchMode=yes $H "[ \$(grep -c ' start $N\$' /media/fat/macg3/ati86/ati.log) -gt $C ] && $AFT | grep -q 'job MON13\|fail'"; do sleep 10; done
  ssh -o BatchMode=yes $H "$AFT | grep -q 'prep $N failed'" && { echo "$N prep failed"; exit 1; }
  sleep 30; echo "$N booting $(date +%T)"
  sh $W/${DRIVE:-drive.sh} $N
  until ssh -o BatchMode=yes $H "$AFT | grep -q 'end $N\$'"; do sleep 10; done
  echo "$N done $(date +%T)"
done

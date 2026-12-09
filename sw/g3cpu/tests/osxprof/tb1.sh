#!/bin/sh
# OS X boot timing, one boot (board side, MiSTer2). usage: sh tb1.sh <dir> ; env SECS (run_main watch, default 330),
# SHOT0/SHOT1/SHOTDT (HDMI screenshots from SHOT0 to SHOT1 s after "0 bootr", every SHOTDT s; default 90 / 230 / 5).
# Boots the test copy MacOSPuma2_prof.img (auto login) through the kit run_main.sh under board.lock and writes
# <dir>/t0.txt (board epochs: run_main start, "0 bootr" seen, each screenshot: "shot <slot> <cmd epoch> <file seen epoch>
# <MiSTer file name or none>"; only files that were not in the screenshot dir before the run), shots/tNNN.png,
# run.out, progress.txt, done. The guest is read from the Mac (the board cannot reach its own bridged guest).
D=$1; H=/media/fat/macg3/osxprof; K=/media/fat/macg3/main; L=/media/fat/macg3/board.lock
SECS=${SECS:-330}; SHOT0=${SHOT0:-90}; SHOT1=${SHOT1:-230}; SHOTDT=${SHOTDT:-5}
mkdir -p $D/shots; rm -f $D/done
flock $L sh -c "
  cd $K; rm -f progress.txt
  echo \"run_main_start \$(date +%s.%N)\" > $D/t0.txt
  OS=osx MGL=macg3_prof_osx.mgl IMGOVR=/media/usb0/games/MacG3/MacOSPuma2_prof.img SECS=$SECS MAXBOOTS=1 sh run_main.sh > $D/run.out 2>&1 &
  RM=\$!
  until grep -q bootr progress.txt 2>/dev/null; do sleep 0.2; done; B=\$(date +%s.%N); echo \"bootr \$B\" >> $D/t0.txt
  B=\${B%.*}; t=$SHOT0; S=/media/fat/screenshots/MacG3
  ls \$S > $D/old_shots.txt
  while [ \$t -le $SHOT1 ]; do
    while [ \$(date +%s) -lt \$((B + t)) ]; do sleep 0.2; done
    echo screenshot > /dev/MiSTer_cmd; T=\$(date +%s.%N)
    # wait (up to 15 s; a desktop PNG can take > 4 s to write) for a file that was not there before the run
    i=0; f=; while [ -z \"\$f\" ] && [ \$i -lt 75 ]; do sleep 0.2; f=\$(ls \$S | grep -vxFf $D/old_shots.txt | head -1); i=\$((i+1)); done
    if [ -n \"\$f\" ]; then sleep 0.5; mv \"\$S/\$f\" $D/shots/t\$(printf %04d \$t).png; fi
    echo \"shot \$t \$T \$(date +%s.%N) \${f:-none}\" >> $D/t0.txt
    t=\$((t + $SHOTDT))
  done
  wait \$RM; cp progress.txt $D/progress.txt"
date +%s.%N > $D/done

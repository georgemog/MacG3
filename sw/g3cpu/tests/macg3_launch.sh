#!/bin/sh
# macg3_launch.sh -- board launcher for the MacG3 core (docs/osd_menu.md). Lives in one folder with MiSTer_MacG3 (the
# MacG3 Main_MiSTer build, selected for this core only by MiSTer.ini "[MacG3] main=<folder>/MiSTer_MacG3"),
# run_main.sh and the kit tools (g3core, g3disk, macg3_net, g3mem.ko, lowmem, dfa_alert.py, jitrom.bin, NVRAM
# templates, xpram_beige.bin, pram.bin; ../p1/beige.rom). MiSTer_MacG3 runs it:
#   start    3 s after each MacG3 core load: boots Mac OS unless the OSD says "Start Mac OS at load: No"
#   stop     synchronously, before anything takes the FPGA or the bridges from core #1 (another core, the same core
#            again, menu.rbf, a reboot): PRAM saved, core #1 stopped, the session (run_main.sh and its daemons) killed
#   power    OSD "Power key": the ADB power key while Mac OS runs (its Shut Down dialog), else boots Mac OS
#   restart  OSD "Restart Mac": core #1 stopped, Mac OS booted again (hard restart, as the reset button of a real Mac).
#            The session keeps board.lock across it: its wrapper shell (holder of the lock fd) runs run_main.sh again
#            with the new OSD settings, so a scripted job queued on `flock board.lock` cannot take the board in between
#   shutdown (ssh / scripts) clean Mac OS Shut Down of a running session (as the user would), then board.lock is free:
#            run this before a scripted run_main.sh, whose `flock board.lock` would otherwise wait for the session
#   status   one line: session state
# The session is run_main.sh (NOLOAD=1 MGL=- MMIDLE=0) with the settings from the OSD (seam OSD register 0x94) and the
# disks Main_MiSTer mounted (config/MacG3.s0-s3): SCSI 0 = s0, IDE 0 = s1, CD-ROM = s2 (the floppy, s3, is served by
# Main_MiSTer itself). OSD "Mac OS": Auto = SCSI 0 mounted -> Mac OS 8/9 (OF `bye`, the ROM boots the SCSI disk),
# IDE 0 mounted -> Mac OS X (OF `0 bootr`, nvram_osx.bin) or, for a Mac OS 8/9 disk with an ATA driver partition
# (Apple_Driver_ATA), Mac OS 8/9 from IDE 0 (OF `bye`, run_main.sh HDBUS=ide0: the ROM boots the ATA disk); both ->
# the one mounted last (OSD or MGL: an MGL that mounts one disk picks its OS); "8 / 9" and "X" force it (8 / 9: SCSI 0
# first, else IDE 0). Disk check (UT-3, g3ossniff.py in this folder): each mounted hard disk image is sniffed (HFS+
# blessed folder CoreServices = Mac OS X, another blessed folder = 8/9; `--ata`: ATA driver present); a disk whose OS
# cannot boot from its bus (an X image on SCSI 0, an 8/9 image with no ATA driver on IDE 0: the ROM shows the
# flashing "?" disk, a disk with no system) is left out by Auto and not booted when forced (launch.log says why;
# `status` repeats it). Unknown (no python3,
# not an HFS disk): booted as before, and run_main.sh stops a boot loop (3 guest restarts in a row, each < 60 s).
# OSD "CPU": Auto = run_main's
# default (OS X: G3 750, 8/9: G4 7400). The session holds board.lock (it stands down when the lock is held: scripted
# runs over ssh). OSD "PRAM / NVRAM" = Reset at boot (bit 15): pram.bin and the image's NVRAM file are set aside
# (*.reset-bak) before the boot, as Cmd-Opt-P-R. Mac OS Shut Down ends the session (chipset held in reset, HDMI blank); Power key boots it again.
# Logs: logs/launch.log (this script), logs/session_<date>.log (run_main.sh), run_main's own logs in the folder.
# env (tests): LOCK (default /media/fat/macg3/board.lock), SECS (session length, default 1 year), MAXBOOTS (1000),
# CFG (Main_MiSTer's slot files, default /media/fat/config), OSDO (OSD register value instead of seam 0x94).
# a clean environment whoever runs it (run_main.sh honours many variables): only the test overrides are kept
[ -n "$MACG3_CLEAN" ] || exec env -i MACG3_CLEAN=1 PATH=/usr/bin:/bin:/usr/sbin:/sbin:/media/fat/linux HOME=/root \
  ${LOCK:+LOCK=$LOCK} ${SECS:+SECS=$SECS} ${MAXBOOTS:+MAXBOOTS=$MAXBOOTS} ${SDWAIT:+SDWAIT=$SDWAIT} \
  ${CFG:+CFG=$CFG} ${OSDO:+OSDO=$OSDO} /bin/sh "$0" "$@"
L=$(cd "$(dirname "$0")" && pwd); cd $L || exit 1
LOCK=${LOCK:-/media/fat/macg3/board.lock}; S=$L/state; mkdir -p $S $L/logs
G3CORE=$L/g3core; LOG=$L/logs/launch.log; CFG=${CFG:-/media/fat/config}
log() { echo "$(date '+%F %T') $*" >> $LOG; }
why() { log "$*"; echo "$(date '+%F %T') $*" > $S/last_error; }   # a boot refused: launch.log, `status`

running() {   # session pid (= its process group: the wrapper shell holding board.lock) while the session is alive
  p=$(cat $S/session.pid 2>/dev/null); [ -n "$p" ] && kill -0 $p 2>/dev/null && \
    tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null | grep -q run_main && { echo $p; return 0; }
  return 1
}

slot() {   # path Main_MiSTer stored for OSD slot $1 (may be relative to /media/fat), if the file exists. The file is
  # a 1024-byte buffer rewritten in place: the path ends at the first NUL, old bytes may follow it ("x.iso\0mg"),
  # and an unmounted slot starts with a NUL
  p=$(tr '\000' '\n' 2>/dev/null < $CFG/MacG3.s$1 | head -1); [ -n "$p" ] || return 1
  case $p in /*) ;; ./*) p=/media/fat/${p#./} ;; *) p=/media/fat/$p ;; esac
  [ -f "$p" ] && echo "$p"
}

coreok() { [ "$(cat /tmp/CORENAME 2>/dev/null)" = MacG3 ]; }

group() {   # pids in process group $1 except $1 itself (the session wrapper); /proc/<pid>/stat: pgrp = 3rd field after
  # the ")" that ends the command name. Shell built-ins only (one /proc scan with a fork per entry took seconds)
  for d in /proc/[0-9]*; do q=${d#/proc/}; [ "$q" = "$1" ] && continue
    l=; read -r l 2>/dev/null < $d/stat || continue; l=${l##*) }; set -- "$1" $l; [ "$4" = "$1" ] && echo $q; done
}

rmpid() {   # run_main.sh in session $1 (the wrapper's child)
  for q in $(group $1); do tr '\0' ' ' 2>/dev/null < /proc/$q/cmdline | grep -q "^sh $L/run_main.sh" && { echo $q; return 0; }; done
  return 1
}

sniff() {   # Mac OS on image $1 (g3ossniff.py: osx / 89 / none / ?); ? when it cannot tell
  r=; [ -f $L/g3ossniff.py ] && r=$(python3 $L/g3ossniff.py "$1" 2>/dev/null); echo ${r:-?}
}
ata() {   # yes / no: image $1 has an Apple_Driver_ATA partition (g3ossniff.py --ata)
  r=; [ -f $L/g3ossniff.py ] && r=$(python3 $L/g3ossniff.py --ata "$1" 2>/dev/null); echo ${r:-no}
}

kill_session() {   # core #1 first (no more chipset/bridge traffic from the guest), then run_main and its daemons
  p=$(running) || return 0
  if $G3CORE status 2>/dev/null | head -1 | grep -q RUNNING; then
    $G3CORE pram save $L/pram.bin > /dev/null 2>&1; $G3CORE stop > /dev/null 2>&1
  fi
  kill -9 -$p 2>/dev/null; i=0; while kill -0 $p 2>/dev/null && [ $i -lt 40 ]; do sleep 0.05; i=$((i+1)); done
  rm -f $S/session.pid /tmp/macg3_guest
  log "$1: session $p killed (core #1 stopped)"
}

holder() {   # processes with $LOCK open (/proc/locks names the `flock` that took it, often gone: its fd lives on in
  # the shell that opened it and that shell's children)
  h=; for d in /proc/[0-9]*; do ls -l $d/fd 2>/dev/null | grep -q " $LOCK\$" && \
    h="$h${h:+; }${d#/proc/} $(tr '\0' ' ' < $d/cmdline 2>/dev/null | cut -c1-60)"; done
  echo "${h:-holder not found}"
}

mkenv() {   # $1: why. Settings from the OSD, disks from Main_MiSTer's slot files -> $S/session.env; 1: no boot
  if [ -n "$OSDO" ]; then V=test; O=$((OSDO))   # tests: no bridge access
  else V=$(devmem 0xFF200004 32); O=0; [ $((V)) -ge $((0x0003000A)) ] && O=$(($(devmem 0xFF200094 32))); fi
  S0=$(slot 0); S1=$(slot 1); S2=$(slot 2)
  K0=; K1=; [ -n "$S0" ] && K0=$(sniff "$S0"); [ -n "$S1" ] && K1=$(sniff "$S1")   # UT-3 disk check (header)
  AT1=; [ "$K1" = 89 ] && AT1=$(ata "$S1")   # 8/9 on IDE 0: the ROM needs the disk's ATA driver (header)
  SK=   # what cannot boot, for the log
  B0=; [ -n "$S0" ] && case $K0 in   # B0 / B1: the Mac OS this slot can boot from its bus (89 / osx), empty if none
    osx|none) SK="SCSI 0 $(basename "$S0") is $([ $K0 = osx ] && echo 'Mac OS X' || echo 'not bootable')" ;;
    *) B0=89 ;; esac
  B1=; [ -n "$S1" ] && case $K1:$AT1 in
    none:*) SK="$SK${SK:+; }IDE 0 $(basename "$S1") is not bootable" ;;
    89:yes) B1=89 ;;
    89:*) SK="$SK${SK:+; }IDE 0 $(basename "$S1") is Mac OS 8/9 with no ATA driver (Apple_Driver_ATA; a SCSI-only disk: put it on SCSI 0)" ;;
    *) B1=osx ;; esac
  case $(( (O >> 9) & 3 )) in   # HB: the disk that boots, s0 (SCSI 0) or s1 (IDE 0)
    1) OSK=89; HB=; [ "$B0" = 89 ] && HB=s0; [ -z "$HB" ] && [ "$B1" = 89 ] && HB=s1
       if [ -z "$HB" ]; then
         if [ -z "$S0$S1" ]; then why "$1: Mac OS 8/9 needs an image on SCSI 0 (or a disk with an ATA driver on IDE 0) (OSD CD & HDD), not booting"
         else why "$1: Mac OS 8/9 chosen but ${SK:-no Mac OS 8/9 disk mounted} (Mac OS 8/9 boots from SCSI 0, or IDE 0 with an ATA driver; Mac OS X from IDE 0), not booting"; fi
         return 1
       fi ;;
    2) OSK=osx; HB=s1
       [ -n "$S1" ] || { why "$1: Mac OS X needs an image on IDE 0 (OSD CD & HDD), not booting"; return 1; }
       [ "$B1" = osx ] || { why "$1: Mac OS X chosen but IDE 0 $(basename "$S1") is $([ "$K1" = 89 ] && echo 'Mac OS 8/9' || echo 'not bootable') (Mac OS X boots from IDE 0), not booting"; return 1; } ;;
    *) # Auto: whichever slot can boot; both: the one mounted last (Main_MiSTer rewrites config/MacG3.sN at each
       # OSD or MGL mount)
       HB=; [ -n "$B0" ] && HB=s0; [ -z "$HB" ] && [ -n "$B1" ] && HB=s1
       [ -n "$B0" ] && [ -n "$B1" ] && [ $(stat -c %Y $CFG/MacG3.s1) -gt $(stat -c %Y $CFG/MacG3.s0) ] && HB=s1
       if [ -z "$HB" ]; then
         if [ -n "$SK" ]; then why "$1: Mac OS Auto: $SK (Mac OS 8/9 boots from SCSI 0, or IDE 0 with an ATA driver; Mac OS X from IDE 0), not booting"
         else why "$1: no hard disk image mounted on SCSI 0 or IDE 0 (OSD CD & HDD), not booting"; fi
         return 1
       fi
       OSK=89; [ $HB = s1 ] && OSK=$B1
       [ -n "$SK" ] && log "$1: Mac OS Auto: $SK, left out" ;;
  esac
  case $HB in
    s0) IMG=$S0; U="SCSI 0"; K=$K0; HDB=scsi ;;
    s1) IMG=$S1; U="IDE 0"; K=$K1; HDB=ide0 ;;
  esac
  ROS=922; [ $OSK = osx ] && ROS=osx
  rm -f $S/last_error
  NVN="nvram_$(basename "$IMG" | sed 's/\.[^.]*$//' | tr -c 'A-Za-z0-9_.\n-' _).bin"
  if [ $(( (O >> 15) & 1 )) = 1 ]; then   # OSD PRAM / NVRAM = Reset at boot (Cmd-Opt-P-R): boot from blank Cuda PRAM
    # and the NVRAM template; the old files are kept as *.reset-bak. MiSTer_MacG3 sees pram_reset.done and sets the
    # OSD back to Keep (also in the saved config), so this happens once
    for f in pram.bin "$NVN"; do [ -e "$L/$f" ] && mv -f "$L/$f" "$L/$f.reset-bak"; done
    : > $S/pram_reset.done; log "$1: OSD PRAM / NVRAM reset: pram.bin and $NVN moved to *.reset-bak"
  fi
  q() { printf "export %s='%s'\n" "$1" "$(echo "$2" | sed "s/'/'\\\\''/g")"; }   # one quoted export line
  { q OS $ROS; q IMGOVR "$IMG"; q NVF "$NVN"; q HDBUS $HDB
    case $(( (O >> 11) & 3 )) in 1) q PVR 0x00080202 ;; 2) q PVR "" ;; esac
    case $(( (O >> 18) & 3 )) in   # OSD Ethernet: eth0 / eth1 / tun / Off; not possible here -> Off (as Minimig)
      1) if [ -e /sys/class/net/eth1 ]; then q NETIF eth1; else q NET 0; fi ;;
      2) if [ -c /dev/net/tun ]; then q NETIF tap0; else q NET 0; fi ;;
      3) q NET 0 ;;
    esac
    [ -n "$S2" ] && q CD "$S2"
    q KIT $L; q NOLOAD 1; q MGL -; q MMIDLE 0; q SECS ${SECS:-31536000}; q MAXBOOTS ${MAXBOOTS:-1000}
  } > $S/session.env
  # right after a Linux boot (Computer -> MacG3 reboots with maxcpus=1) NTP may not have set the clock yet: wait up
  # to 60 s, else keep the guest clock saved in PRAM (run_main.sh RTCSET=0) rather than set it to 1970
  i=0; while [ $(date +%Y) -lt 2025 ] && [ $i -lt 60 ]; do sleep 1; i=$((i+1)); done
  if [ $(date +%Y) -lt 2025 ]; then echo "export RTCSET='0'" >> $S/session.env; log "$1: Linux clock not set after 60 s, guest clock from PRAM"
  elif [ $i -gt 0 ]; then log "$1: waited ${i}s for the Linux clock (NTP)"; fi
  BOOTMSG="booting Mac OS $OSK from $U $IMG (disk: $K; OSD 0x$(printf %x $O), seam $V)${S2:+, CD $S2}"
}

boot() {   # $1: why
  coreok || { log "$1: CORENAME $(cat /tmp/CORENAME), not booting"; return 1; }
  running > /dev/null && { log "$1: session already running"; return 0; }
  flock -n -x $LOCK true || { log "$1: $LOCK held (a scripted run: $(holder)), not booting"; return 1; }
  mkenv "$1" || return 1
  SL=$L/logs/session_$(date +%Y%m%d_%H%M%S).log
  log "$1: $BOOTMSG -> $SL"
  # own session (process group = its pid): a wrapper shell holding board.lock runs run_main.sh, and again while
  # $S/restart.req is there (OSD Restart Mac: the lock is never let go); Main_MiSTer's stop kills the whole group
  rm -f $S/restart.req
  setsid sh -c "exec 9>>$LOCK; flock -n 9 || exit 3; echo \$\$ > $S/session.pid; \
    while :; do rm -f $S/restart.req; (. $S/session.env; cat $S/session.env; exec sh $L/run_main.sh); \
      [ -e $S/restart.req ] || break; echo \"\$(date '+%F %T') Restart Mac: run_main.sh again, board.lock kept\"; done" \
    < /dev/null > $SL 2>&1 &
  i=0; while ! running > /dev/null && [ $i -lt 20 ]; do sleep 0.1; i=$((i+1)); done
  running > /dev/null || log "$1: session did not start: $(tail -2 $SL | tr '\n' ' ')"
}

case $1 in
  start)
    coreok || exit 0
    V=$(devmem 0xFF200004 32); O=0; [ $((V)) -ge $((0x0003000C)) ] && O=$(($(devmem 0xFF200094 32)))
    if [ $(( (O >> 14) & 1 )) = 1 ]; then log "start: OSD Start Mac OS at load = No (Power key boots)"; exit 0; fi
    boot "core load" ;;
  stop)
    coreok || exit 0   # Main_MiSTer runs this before the reprogram: CORENAME is still MacG3
    if running > /dev/null; then kill_session stop
    elif $G3CORE status 2>/dev/null | head -1 | grep -q RUNNING; then   # a guest from a scripted run (ssh)
      $G3CORE stop > /dev/null 2>&1; killall -9 g3disk macg3_net > /dev/null 2>&1
      log "stop: core #1 of a scripted run stopped, its g3disk/macg3_net killed"
    fi ;;
  power)
    if running > /dev/null; then   # OS X sleeps the display after ~5 min idle and a power key then only wakes it:
      # a mouse wiggle first (net 0), as run_main.sh's Shut Down does (2026-12-10: an idle OS X ignored the OSD one)
      $G3CORE adb mouse 8 0 > /dev/null; sleep 0.2; $G3CORE adb mouse -8 0 > /dev/null; sleep 2
      $G3CORE adb down 0x7f 0x7f > /dev/null; sleep 0.1; $G3CORE adb up 0x7f 0x7f > /dev/null; log "power: ADB power key"
    else boot "Power key"; fi ;;
  restart)   # board.lock stays with the session (header): new settings, core #1 stopped, run_main.sh killed; the
    # wrapper sees restart.req and runs it again
    if p=$(running) && coreok; then
      $G3CORE status 2>/dev/null | head -1 | grep -q RUNNING && $G3CORE pram save $L/pram.bin > /dev/null 2>&1
      if ! mkenv Restart; then kill_session restart; exit 0; fi   # no bootable disk now: the session ends (why logged)
      : > $S/restart.req
      $G3CORE stop > /dev/null 2>&1; rm -f /tmp/macg3_guest
      # freeze run_main.sh and its children (SIGSTOP until the list stops growing: a stopped process forks no more, and
      # the wrapper waits for its stopped child), then kill that list only: the wrapper's next run_main.sh is not in it
      r=$(rmpid $p); g=; n=0
      while [ $n -lt 10 ]; do g2=$(group $p); kill -STOP $g2 2>/dev/null; [ "$g2" = "$g" ] && break; g=$g2; n=$((n+1)); done
      kill -9 $g 2>/dev/null
      i=0; while [ -n "$r" ] && kill -0 $r 2>/dev/null && [ $i -lt 40 ]; do sleep 0.05; i=$((i+1)); done
      i=0; while ! rmpid $p > /dev/null && kill -0 $p 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
      if r2=$(rmpid $p); then log "Restart: run_main.sh $r killed (core #1 stopped), $BOOTMSG as $r2, session $p keeps board.lock"
      else log "Restart: session $p did not run run_main.sh again"; rm -f $S/restart.req; fi
    else
      kill_session restart; boot "Restart"
    fi ;;
  shutdown)   # (ssh, scripted runs) clean end of a menu session: run_main.sh's TERM trap shuts Mac OS down the way a
    # user would (mouse wiggle, power key, Return; Cuda POWER_DOWN) and frees board.lock. Waits up to SDWAIT s
    # (default 660: OS X's limit in run_main.sh is 600 s)
    p=$(running) || { echo "no session"; exit 0; }
    r=$(rmpid $p) || r=$p   # TERM to run_main.sh (its trap), not to the wrapper; restart.req gone: no re-run
    rm -f $S/restart.req; log "shutdown: session $p, clean guest Shut Down (run_main.sh $r TERM)"; kill -TERM $r
    i=0; while kill -0 $p 2>/dev/null && [ $i -lt ${SDWAIT:-660} ]; do sleep 1; i=$((i+1)); done
    if kill -0 $p 2>/dev/null; then kill_session shutdown; else rm -f $S/session.pid; fi
    r=$(grep -E "shutdown: guest Shut Down|shutdown failed" $(ls -t $L/logs/session_*.log | head -1) | tail -1 | sed "s/^[0-9]*s //")
    log "shutdown: ${r:-session ended} after ${i}s"; echo "${r:-session ended} after ${i}s" ;;
  status)
    if p=$(running); then echo "session $p: $(tail -1 $L/progress.txt 2>/dev/null)"
    else echo "no session$([ -e $S/last_error ] && echo ": $(cat $S/last_error)")"; fi ;;
  *) echo "usage: $0 start|stop|power|restart|shutdown|status"; exit 1 ;;
esac
exit 0

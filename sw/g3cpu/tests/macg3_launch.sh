#!/bin/sh
# macg3_launch.sh -- board launcher for the MacG3 core (docs/osd_menu.md). Lives in one folder with MiSTer_MacG3 (the
# MacG3 Main_MiSTer build, selected for this core only by MiSTer.ini "[MacG3] main=<folder>/MiSTer_MacG3"),
# run_main.sh and the kit tools (g3core, g3disk, macg3_net, g3mem.ko, lowmem, dfa_alert.py, jitrom.bin, NVRAM
# templates, xpram_beige.bin, pram.bin; ../p1/beige.rom). MiSTer_MacG3 runs it:
#   start    3 s after each MacG3 core load: boots Mac OS unless the OSD says "Start Mac OS at load: No"
#   stop     synchronously, before anything takes the FPGA or the bridges from core #1 (another core, the same core
#            again, menu.rbf, a reboot): PRAM saved, core #1 stopped, the session (run_main.sh and its daemons) killed
#   power    OSD "Power key": the ADB power key while Mac OS runs (its Shut Down dialog), else boots Mac OS
#   restart  OSD "Restart Mac": core #1 stopped, Mac OS booted again (hard restart, as the reset button of a real Mac)
#   status   one line: session state
# The session is run_main.sh (NOLOAD=1 MGL=- MMIDLE=0) with the settings from the OSD (seam OSD register 0x94) and the
# disks Main_MiSTer mounted (config/MacG3.s0-s3): SCSI 0 = s0, IDE 0 = s1, CD-ROM = s2 (the floppy, s3, is served by
# Main_MiSTer itself). OSD "Mac OS": Auto = SCSI 0 mounted -> Mac OS 8/9 (OF `bye`, the ROM boots the SCSI disk),
# IDE 0 mounted -> Mac OS X (OF `0 bootr`, nvram_osx.bin), both -> the one mounted last (OSD or MGL: an MGL that
# mounts one disk picks its OS); "8 / 9" and "X" force it. OSD "CPU": Auto = run_main's
# default (OS X: G3 750, 8/9: G4 7400). The session holds board.lock (it stands down when the lock is held: scripted
# runs over ssh). Mac OS Shut Down ends the session (chipset held in reset, HDMI blank); Power key boots it again.
# Logs: logs/launch.log (this script), logs/session_<date>.log (run_main.sh), run_main's own logs in the folder.
# env (tests): LOCK (default /media/fat/macg3/board.lock), SECS (session length, default 1 year), MAXBOOTS (1000).
# a clean environment whoever runs it (run_main.sh honours many variables): only the test overrides are kept
[ -n "$MACG3_CLEAN" ] || exec env -i MACG3_CLEAN=1 PATH=/usr/bin:/bin:/usr/sbin:/sbin:/media/fat/linux HOME=/root \
  ${LOCK:+LOCK=$LOCK} ${SECS:+SECS=$SECS} ${MAXBOOTS:+MAXBOOTS=$MAXBOOTS} /bin/sh "$0" "$@"
L=$(cd "$(dirname "$0")" && pwd); cd $L || exit 1
LOCK=${LOCK:-/media/fat/macg3/board.lock}; S=$L/state; mkdir -p $S $L/logs
G3CORE=$L/g3core; LOG=$L/logs/launch.log; CFG=/media/fat/config
log() { echo "$(date '+%F %T') $*" >> $LOG; }

running() {   # session pid (= its process group) while run_main.sh is alive
  p=$(cat $S/session.pid 2>/dev/null); [ -n "$p" ] && kill -0 $p 2>/dev/null && \
    tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null | grep -q run_main && { echo $p; return 0; }
  return 1
}

slot() {   # path Main_MiSTer stored for OSD slot $1 (NUL padded; may be relative to /media/fat), if the file exists
  p=$(tr -d '\000' < $CFG/MacG3.s$1 2>/dev/null); [ -n "$p" ] || return 1
  case $p in /*) ;; ./*) p=/media/fat/${p#./} ;; *) p=/media/fat/$p ;; esac
  [ -f "$p" ] && echo "$p"
}

coreok() { [ "$(cat /tmp/CORENAME 2>/dev/null)" = MacG3 ]; }

kill_session() {   # core #1 first (no more chipset/bridge traffic from the guest), then run_main and its daemons
  p=$(running) || return 0
  if $G3CORE status 2>/dev/null | head -1 | grep -q RUNNING; then
    $G3CORE pram save $L/pram.bin > /dev/null 2>&1; $G3CORE stop > /dev/null 2>&1
  fi
  kill -9 -$p 2>/dev/null; i=0; while kill -0 $p 2>/dev/null && [ $i -lt 40 ]; do sleep 0.05; i=$((i+1)); done
  rm -f $S/session.pid /tmp/macg3_guest
  log "$1: session $p killed (core #1 stopped)"
}

boot() {   # $1: why. Settings from the OSD, disks from Main_MiSTer's slot files
  coreok || { log "$1: CORENAME $(cat /tmp/CORENAME), not booting"; return 1; }
  running > /dev/null && { log "$1: session already running"; return 0; }
  flock -n -x $LOCK true || { log "$1: $LOCK held (a scripted run), not booting"; return 1; }
  V=$(devmem 0xFF200004 32); O=0; [ $((V)) -ge $((0x0003000A)) ] && O=$(($(devmem 0xFF200094 32)))
  S0=$(slot 0); S1=$(slot 1); S2=$(slot 2)
  case $(( (O >> 9) & 3 )) in
    1) OSK=89 ;; 2) OSK=osx ;;
    *) OSK=; [ -n "$S0" ] && OSK=89; [ -z "$OSK" ] && [ -n "$S1" ] && OSK=osx
       # both mounted: the one mounted last (Main_MiSTer rewrites config/MacG3.sN at each OSD or MGL mount)
       [ -n "$S0" ] && [ -n "$S1" ] && [ $(stat -c %Y $CFG/MacG3.s1) -gt $(stat -c %Y $CFG/MacG3.s0) ] && OSK=osx ;;
  esac
  case $OSK in
    89)  IMG=$S0; ROS=922; U="SCSI 0" ;;
    osx) IMG=$S1; ROS=osx; U="IDE 0" ;;
    *)   log "$1: no hard disk image mounted on SCSI 0 or IDE 0 (OSD Disks), not booting"; return 1 ;;
  esac
  [ -n "$IMG" ] || { log "$1: Mac OS $OSK needs an image on $U (OSD Disks), not booting"; return 1; }
  q() { printf "export %s='%s'\n" "$1" "$(echo "$2" | sed "s/'/'\\\\''/g")"; }   # one quoted export line
  { q OS $ROS; q IMGOVR "$IMG"; q NVF "nvram_$(basename "$IMG" | sed 's/\.[^.]*$//' | tr -c 'A-Za-z0-9_.\n-' _).bin"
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
  SL=$L/logs/session_$(date +%Y%m%d_%H%M%S).log
  log "$1: booting Mac OS $OSK from $U $IMG (OSD 0x$(printf %x $O), seam $V)${S2:+, CD $S2} -> $SL"
  # own session (process group = its pid) holding board.lock; Main_MiSTer's stop kills the whole group
  setsid sh -c "exec 9>>$LOCK; flock -n 9 || exit 3; echo \$\$ > $S/session.pid; . $S/session.env; \
    cat $S/session.env; exec sh $L/run_main.sh" < /dev/null > $SL 2>&1 &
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
    if running > /dev/null; then
      $G3CORE adb down 0x7f 0x7f > /dev/null; sleep 0.1; $G3CORE adb up 0x7f 0x7f > /dev/null; log "power: ADB power key"
    else boot "Power key"; fi ;;
  restart)
    kill_session restart; boot "Restart" ;;
  status)
    if p=$(running); then echo "session $p: $(tail -1 $L/progress.txt 2>/dev/null)"; else echo "no session"; fi ;;
  *) echo "usage: $0 start|stop|power|restart|status"; exit 1 ;;
esac
exit 0

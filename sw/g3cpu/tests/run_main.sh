#!/bin/sh
# Standard MacG3 board kit (/media/fat/macg3/main): one core + one firmware built from main, booted from an MGL.
#   OS=922  Mac OS 9.2.2, /media/usb0/games/MacG3/macos922.img on SCSI ID 0 (MiSTer1)   -> `bye` at the OF prompt
#   OS=86   Mac OS 8.6,   /media/usb0/games/MacG3/macos86_scsi.img on SCSI ID 0 (MiSTer2) -> `bye`
#   OS=osx  Mac OS X 10.1, /media/usb0/games/MacG3/MacOSPuma2.img on IDE0 (MiSTer2), NVRAM nvram_osx.bin
#           (Apple's Old World OF 2.0f1 patch in nvramrc, boot-device ide0/disk@0:3) -> `0 bootr` at the OF prompt
# Run on the board:  cd /media/fat/macg3/main && OS=922 flock /media/fat/macg3/board.lock sh run_main.sh
# Shut Down / Restart in the guest work (seam >= v3.5, g3core powerwatch): Shut Down -> core #1 stopped, chipset held in
# reset (HDMI blank), script ends; Restart -> guest re-run from the ROM, the OF command typed again (up to MAXBOOTS).
# Battery-backed Cuda PRAM + RTC (seam >= v3.6): loaded from pram.bin, clock set from Linux, saved every 30 s.
# Mac OS settings (xPRAM, in the 8 KB Heathrow NVRAM): booted from nvram_$OS.bin when it exists, else from the template
# (nvram_ab_false.bin; nvram_osx.bin for OS=osx); saved to nvram_$OS.bin on Shut Down / Restart (NVSAVE=0: off; off by
# default for osx so the nvramrc patch always comes from the template).
# progress.txt: one line per 30 s, one per power event, "FINDER at Ns" once low memory shows the Finder (OS 8/9).
# Launcher mode (2026-12-10, docs/osd_menu.md): macg3_launch.sh, run by the MacG3 Main_MiSTer (MiSTer_MacG3) when the
# core loads or from the OSD, calls this script with NOLOAD=1 MGL=- MMIDLE=0 and the OS / image / options taken from
# the OSD (KIT = the launcher's folder).
# RTCSET=0 (launcher, right after a Linux boot before NTP has set the clock): keep the guest clock saved in PRAM
# instead of setting it from Linux (which would say 1970).
# env: OS (default 922), IMGOVR (another disk image for OS, e.g. a test copy; the MGL must mount it), HDBUS (scsi|ide0:
#      the hard disk's bus; default scsi for 86/922 (SCSI ID 0), ide0 for osx; HDBUS=ide0 with 86/922 = Mac OS 8/9 from
#      the ATA disk on IDE0 via `bye`, the ROM's own boot, startup device the ATA disk when a disc is in the drive), OFCMD (tests: OF command line instead of bye / 0 bootr), MGL (default macg3_main_$OS.mgl; NOLOAD=1 keeps the loaded core), FW (default jitrom.bin),
#      G3CORE (default ./g3core), SECS (watch time, default 3600), MAXBOOTS (default 5), RESTORE=1 (copy the image back
#      from <img>.pristine first; stops the guest first and always reloads the core; RESTORE=cow: overlay, below), BARGS (osx: extra boot args, e.g.
#      -v), G3X (more g3core run args), PVR (CPU PVR for g3core --pvr; OS=osx default 0x00080202, the Beige G3's
#      750: OS X then runs no AltiVec code, which the JIT interprets, and boots ~6 s faster to login and Dock, ~14 s to
#      settled (2026-12-09, MiSTer2 10-boot A/B, docs/osx_boot_timing.md); 922/86 and PVR=: g3core's default, a 7400 G4), RAM (default 128 MB), PRAM (default pram.bin; PRAM= skips PRAM/RTC),
#      DFA (default 1: dismiss the finished Disk First Aid alert, below; DFAPY: its checker, default ./dfa_alert.py),
#      FLOPPY (opt-in, off by default: a raw 1.44 MB or 720 KB floppy image for the SWIM3 drive, below),
#      FASTSECS/FASTMAX (boot loop stop, default 60 s / 3: below), LOADWAIT (core load wait, default 60 s: below),
#      FINDEREND=n (OS 8/9, opt-in: end the run n s after the FINDER line instead of at SECS; polls every 5 s),
#      LOWMEM (low-memory reader for the FINDER mark and DFA, default ./lowmem in KIT: copy it into private folders),
#      CD (a CD-ROM image for SCSI ID 3, below), BOOT (hd|cd, default: the OSD "Boot from"), CDHOLD (default 20), CDREP (default 2),
#      CDBUS (scsi|ide1, default: the OSD "CD-ROM bus"; ide1 = the CD image as an ATAPI drive on IDE1, seam >= v3.11,
#      rtl/atapi_cd.v; written to seam CFG bit 0 at every boot).
# OSD settings (seam >= v3.10, 2026-12-08): the core's OSD has "Boot from" (Hard disk / CD-ROM) and "RAM" (128 / 256 /
# 64 MB) next to "Monitor"; the script reads them from the seam OSD register (0xFF200094) at every boot, so a change
# in the OSD applies at the next boot or guest Restart. Main_MiSTer keeps them across core loads (and so across runs,
# which always load the core) once saved with the OSD's System page > "Save settings" (config/MacG3.CFG, loaded by
# Main_MiSTer at every core load). RAM= and BOOT= in the environment override the OSD. Older cores: 128 MB, hard disk.
# CD=<image>: an ISO / raw 2048-byte CD image on the CD-ROM (SCSI ID 3): added to a copy of the MGL on hps_io slot 2
# (the OSD's "CD-ROM (ID 3)", so it stays in the drive after the run) and, when g3disk runs (DISK=ddr, RESTORE=cow),
# also served by g3disk -c (faster). Without CD= the drive holds what the OSD / Main_MiSTer last mounted there.
# BOOT=cd (or OSD "Boot from: CD-ROM"), OS 8/9: boot from the CD the way a user does on a real Mac, holding C at the
# start: ADB key C (0x08) down before `bye` and again every CDREP s (default 2), up CDHOLD s later. Every boot (a guest Restart too) while it is set; no
# disc in the drive: hard disk, logged. OS=osx: Open Firmware boots BootX from the CD, which must be the ATAPI drive (CDBUS=ide1)
# and given with CD= (its first Apple_HFS entry in the 2048-byte partition map, counted from 0 as OF does, is the partition):
# boot-device ide1/@0:<n>,\\:tbxi is set and `0 bootr` typed; otherwise hard disk, logged (docs/cdrom_boot.md).
# Startup device (2026-12-08, MiSTer2 tests t2-t4, e1-e2): with no valid default startup device the ROM boots any
# bootable CD in the drive, C or not. The template NVRAM's xPRAM (0x1300-0x13FF) is blank (no 'NuMc' signature at
# xPRAM 0x0C), so the ROM re-initialises all of it at boot and a startup device written there is lost; a saved xPRAM
# with 0x6666 at 0x7A (MiSTer1 nvram_922.bin, never set) also lets the CD win. So while a disc is in the drive (seam
# BLK DRIVES bit 2), each OS 8/9 boot uses a copy of its NVRAM, nvram_boot.bin: a blank xPRAM is replaced by XPRAM
# (default xpram_beige.bin, sw/g3cpu/tools: MiSTer1's saved 9.2.2 xPRAM with 0xB1 = 0, the 8.6 slow-boot byte, and the
# map location 0xE4-0xEF zeroed), then the default startup device (xPRAM 0x78-0x7B = 0, 0, driver refnum; NVRAM
# 0x1378) is set to the SCSI disk at ID 0 (refnum -33: BOOT=hd) or the CD-ROM at ID 3 (-36: BOOT=cd; for the ATAPI CD-ROM, CDBUS=ide1, the ATA driver's Driver Gestalt 'boot' record bus 1, partition 0, 0x20,
# device 0: 01 00 20 00, and no skip of the wait since its driver loads late), and bit 7 of
# xPRAM 0x01 (NVRAM 0x1301) is set. xPRAM 0x01 is the ROM's _InternalWait byte (Beige ROM 0xFFC02782: low 5 bits
# timeout in s, 0 = 25 s; bits 5-7 wait flags): with a default startup device set the ROM waits up to the timeout for
# that drive (ROM 0xFFC02012, 15-tick polls) and on this core never sees it in time, so every such boot lost ~20 s
# (8.6 disk 62 vs 42 s, 9.2.2 CD 73 vs 52 s); flag bit 7 skips that wait, and the startup device is still honoured
# (2026-12-08, MiSTer1 x1/h1, c1; docs/cdrom_boot.md). No disc: the NVRAM is used as it is, as before. A Startup Disk choice made in the guest is overridden while a disc is in the
# drive. STARTDEV=off: leave the NVRAM alone (tests).
# FLOPPY=<image>: the core is loaded from a copy of the MGL with the image added on hps_io slot 3 (the OSD's
# "Floppy (1.44 MB)" entry; needs a core with SWIM3, seam >= v3.7; docs/swim3.md). The image is in the drive at every
# boot; Eject in the guest takes it out (`devmem 0xFF200084 32 2` or re-selecting it in the OSD puts it back), and
# guest writes go straight into the image file. Raw images only (DiskCopy 4.2 .image: strip the 84-byte header).
# Each boot pulses the chipset reset (seam CTRL bit 0) first, as a core load does: g3core run alone resets only the CPU,
# so a Restart or NOLOAD=1 run starts from the same chipset state as the first boot.
# OS=osx: OF "can't OPEN:" + Mac ROM floppy "?" means a damaged image (2026-11-28: left by a crash at the end of a
# RESTORE copy); the script logs a hint, RESTORE=1 fixes it.
# RESTORE=1 copy (2026-11-30): MiSTer2 died once (2026-11-28 09:57) at the end of a 4 GB copy, followed by a core load,
# while an 8.6 guest was still running on core #1 (the script then neither stopped the guest nor reloaded in order);
# the identical copy with no guest running survived, and so did every RESTORE=1 run since the guest is stopped first.
# Reprogramming the FPGA (any core load, the Menu core too) under a running core #1 takes away the bridges it is
# using. So: core #1 must be STOPPED before the copy and the core load (else the script exits); the copy is
# `dd bs=4M conv=notrunc,fsync` in place (no truncate + 4 GB cluster re-allocation on the sync-mounted exFAT USB
# disk; not niced: Main_MiSTer busy-loops at nice 0 on the one Linux CPU, so nice 10 + O_DIRECT made a 4 GB copy take
# 781 s instead of ~680 s, and the page cache never got tight: MemAvailable >= 457 MB throughout, 2026-11-30 r1);
# logs/restore_<date>.log: memory (MemAvailable,
# Cached, Dirty, Writeback, Shmem, /tmp) every 10 s and the dmesg tail before/after. Memory guard: /tmp is a RAM
# tmpfs (246 MB of ~490 MB, no swap; a script once left 257 MB of dumps there): with /tmp > 64 MB or MemAvailable
# < 160 MB the script lists /tmp's biggest entries and RESTORE=1 refuses to run. Keep dumps under /media/fat.
# RESTORE=cow: copy-on-write disk instead of the 4 GB copy (2026-11-29). g3disk (LW block server override, G3DISK,
# default ./g3disk) serves the unit (osx: ATA IDE0, 86/922: SCSI ID 0) from <img>.pristine opened read only; guest
# writes stay in g3disk's RAM (512-byte sectors in a hash, ~0.5 KB each), so every run starts from the identical
# pristine disk in seconds and <img> itself is not touched (the MGL's hps_io mount of it is shadowed while g3disk
# runs). At the end, and in the EXIT/INT/TERM trap, the guest is shut down (SHUTDOWN=1) or stopped, then g3disk exits
# and the overlay is gone; a guest never outlives its g3disk (the unit would fall back to the hps_io image under it).
# disk.log: g3disk's counters (requests, overlay sectors) every 30 s and at exit. MiSTer2 kernel 6.18 has no device
# mapper (no dm-snapshot) and no overlayfs, hence the user-space overlay; docs/boards.md "Copy-on-write disk".
# Cost (MiSTer2 OS X -v, 2026-11-29): ~12 min less per run (restore 682-724 s -> 9-11 s), but the boot is ~30 s
# slower (menu bar ~400 s vs ~370 s): g3disk polls from Linux next to Main_MiSTer on one CPU. G3DNICE (default -10,
# nice, never real time) won 10-18 s of the 35-50 s. Compare cow runs with cow runs, not with hps_io (RESTORE=1) runs.
# DISK=ddr (default since 2026-12-02, docs/disk_ddr.md phase 2; DISK=hps: the old hps_io path): g3disk --ddr serves the
# unit (as RESTORE=cow: osx IDE0, 86/922 SCSI ID 0) and the sector data goes through the disk DDR buffer (PA 0x3A000000)
# and the core's ACP engine instead of hps_io (Main_MiSTer). Without RESTORE=cow it serves <img> itself, write-through
# (-w; after the RESTORE=1 copy when asked); with RESTORE=cow the pristine image + RAM overlay as above. Same "no guest
# without its g3disk" rule. g3disk --ddr spins 100 ms after each request (its --ddr default; G3DX="--spin-us N"
# overrides): 9.2.2 Finder 190 s (hps_io) -> 180 s, OS X ~-18 s, at the cost of Main_MiSTer CPU (77 -> 36 % during the
# boot). A core without the DDR engine (seam < v3.9) or no g3disk: hps_io, with a log line (older cores/MGLs still boot).
# KIT=<dir> (default /media/fat/macg3/main): run from another folder with its own MGL/core/firmware (tests).
# MMIDLE=<ms> (default 20 since 2026-12-04, 0 = off; docs/main_mister.md): before the core load (core #1 stopped), restart the stock
# Main_MiSTer with the mmidle.so shim (LD_PRELOAD, MMIDLE_SO default ./mmidle.so): its input poll() sleeps up to <ms>
# (20 recommended) while the MacG3 core is loaded, instead of spinning, and runs flat out for 200 ms after every
# image seek (hps_io disk / floppy service). 9.2.2 Finder ~-6.5 s, OS X menu bar ~-12 s, 8.6 no change; frees ~90 % of
# the Linux CPU. Input wakes it at once. The shimmed Main_MiSTer is left running after the script (inert on other
# cores); a Main_MiSTer that already has the shim is kept. Same arguments as the running one, so no FPGA reprogram;
# the lock fd is closed so Main_MiSTer never holds board.lock. MMIDLE=0 does not undo an earlier MMIDLE run: restart
# Main_MiSTer (or the board) for the stock behaviour.
# Boot loop (UT-3, 2026-12-18): FASTMAX (3) guest Restarts in a row that each come < FASTSECS (60) s after their
# boot's start end the run ("boot loop: ..." in progress.txt): core #1 stopped, chipset held in reset, as a Shut Down.
# A disk the OS choice cannot start (a Mac OS 8/9 image booted as OS X) did that every ~30 s with MAXBOOTS=1000.
# Core load (2026-12-18): the script waits for /tmp/CORENAME to be rewritten (its mtime) by the new Main_MiSTer, then
# 5 s, before any bridge access; a MacG3 -> MacG3 reload used to pass at once on the old CORENAME (fixed sleeps only).
# Old logs (tty.N.log, run.N.log, progress.txt) move to logs/<date>/ at the start. Killing the script kills its
# background readers (EXIT/INT/TERM trap), so none keeps holding board.lock.
# Clean Shut Down (SHUTDOWN=1, default): every run ends with the guest shut down the way a user would, so the next
# boot does not run Disk First Aid. At the end (SECS expired, MAXBOOTS) and in the EXIT/INT/TERM trap, and at the start
# when the guest an earlier run_main.sh booted is still running (/tmp/macg3_guest: its OS and NVRAM file; gone after
# a Shut Down, a stop or a Linux reboot): ADB power key (Talk R0 = 7F 7F, which `g3core adb down 0x7f 0x7f` queues;
# `adb tap 0x7f` sends 7F FF, which Mac OS ignores) -> "Are you sure you want to shut down your computer now?" (8.6,
# 9.2.2, OS X 10.1; Shut Down is the default button) -> Return every 5 s (the dialog took 4-45 s to appear on 9.2.2,
# busy with start-up items; a Return before it only toggles a Finder rename), the power key again every 60 s. OS X
# drops some power keys (one only wakes a sleeping display; the dialog comes 4-6 s after one it takes), and a power key
# during its logout opens a second dialog with no default button that stalls the Shut Down: power key every 120 s,
# Return only 10 and 15 s after each. OS X puts the display to sleep after ~5 min with no input, and a power key then
# only wakes the display (2026-11-30: the runs that failed or took 162-172 s), so 10 s before every power key an ADB
# mouse wiggle (net 0) wakes it first; harmless on 8.6/9.2.2.
# Done when g3core powerwatch sees Cuda POWER_DOWN (chipset held in reset, PRAM + RTC saved; the NVRAM only with
# SDNVSAVE=1: a saved nvram_86.bin makes the next 8.6 boot 110 s instead of 68 s, so scripted runs keep booting from
# the file they found, as before; a Shut Down chosen in the guest still saves it). After SDSECS (default 180 s;
# OS X 600 s, its shut down takes minutes) with none: g3core stop (unclean, as before), "shutdown failed" logged.
# SHUTDOWN=0: the old behaviour (after SECS the guest keeps running; the next run stops it).
# Disk First Aid (OS 8/9): a boot after an unclean stop (any run that did not end in Shut Down) checks the disk behind
# "Your computer did not shut down properly"; when the check is done, Mac OS 9.2.2's alert waits ~100 s with nothing
# else happening before it closes itself (2026-11-29: ~100 of the 487 s to the Finder). DFA=1 (default) watches for that
# finished alert (dfa_alert.py reads the frame buffer from VRAM, only while the disk is idle and before the menu bar)
# and presses Return; progress.txt logs "DFA alert dismissed". DFA=0: leave it.
# NET=1 (default since 2026-12-02; NET=0 turns it off: the guest then sees its Ethernet port with no cable): the guest's
# Ethernet on the LAN (seam >= v3.8, BMac core). macg3_net (MACG3_NET, default ./macg3_net) writes
# the guest MAC (NETMAC, default Apple's OUI 00:05:02 + the last 3 bytes of the host interface's MAC, as Minimig's A2065
# does with Commodore's OUI, so each board differs; 02:47:33 + those bytes before 2026-12-10) before the first boot,
# then bridges the BMac frame slots to the host interface (NETIF, default eth0; eth1 = a second, USB NIC; tap0 = a tap
# device, a link to the MiSTer itself whose IP setup / NAT is up to the host: OSD Ethernet eth0/eth1/tun) with a raw
# packet socket (net.log: counters every 60 s; NETLOG=1 also
# one line per frame in netframes.log, NETLOG=N > 1 also N payload bytes in hex). No change to eth0 (no tap, no bridge): ssh is untouched. The guest cannot reach
# the MiSTer itself, only the rest of the LAN. Stopped with the script (after the guest is off). If it cannot start
# (no macg3_net, a core without the BMac window, the daemon exits) the run logs "net: ... no cable" and boots anyway;
# if it dies during the run that is logged too (the guest keeps running with no frames).
KIT=${KIT:-/media/fat/macg3/main}; cd $KIT || exit 1
OS=${OS:-922}; FW=${FW:-jitrom.bin}; G3CORE=${G3CORE:-./g3core}; SECS=${SECS:-3600}; MAXBOOTS=${MAXBOOTS:-5}
RAMENV=$RAM; BOOTENV=$BOOT; CDBUSENV=$CDBUS; XPRAM=${XPRAM:-xpram_beige.bin}; CDHOLD=${CDHOLD:-20}; CDREP=${CDREP:-2}; HK=; MGL=${MGL:-macg3_main_$OS.mgl}; PRAM=${PRAM-pram.bin}; DFA=${DFA:-1}
DFAPY=${DFAPY:-./dfa_alert.py}; LOWMEM=${LOWMEM:-./lowmem}; SHUTDOWN=${SHUTDOWN:-1}; SDNVSAVE=${SDNVSAVE:-0}; GSTATE=/tmp/macg3_guest
G3DISK=${G3DISK:-./g3disk}; G3DNICE=${G3DNICE:--10}; GD=; DISK=${DISK:-ddr}
MACG3_NET=${MACG3_NET:-./macg3_net}; NET=${NET:-1}; ND=
PVRD=
case $OS in
  922) IMG=/media/usb0/games/MacG3/macos922.img;      NVT=nvram_ab_false.bin; CMD=bye;               NVSAVE=${NVSAVE:-1} ;;
  86)  IMG=/media/usb0/games/MacG3/macos86_scsi.img;  NVT=nvram_ab_false.bin; CMD=bye;               NVSAVE=${NVSAVE:-1} ;;
  osx) IMG=/media/usb0/games/MacG3/MacOSPuma2.img;    NVT=nvram_osx.bin;      CMD="0 bootr $BARGS";  NVSAVE=${NVSAVE:-0}; PVRD=0x00080202 ;;
  *)   echo "OS must be 922, 86 or osx"; exit 1 ;;
esac
[ -n "$IMGOVR" ] && IMG=$IMGOVR   # another image for this OS (tests; the MGL must mount it)
[ -n "$OFCMD" ] && CMD=$OFCMD     # another OF command line instead of bye / 0 bootr (tests)
PVR=${PVR-$PVRD}; PX=; [ -n "$PVR" ] && PX="--pvr $PVR"   # CPU PVR (osx: 750; PVR= keeps g3core's 7400 default)
NVF=${NVF:-nvram_$OS.bin}
[ "$(cat /tmp/CORENAME)" = MENU ] && { echo "Menu core loaded: load another core first"; exit 1; }
[ -e $IMG ] || { echo "image $IMG missing"; exit 1; }
[ -e $NVT ] || { echo "NVRAM template $NVT missing"; exit 1; }
# MGL=- (macg3_launch.sh, docs/osd_menu.md): the core is loaded and the images mounted by Main_MiSTer from the OSD;
# no MGL to check or build (FLOPPY= is ignored: the OSD's floppy is in the drive; CD= is only used for g3disk -c and
# the OS X CD partition)
if [ "$MGL" = - ]; then
  [ -n "$NOLOAD" ] || { echo "MGL=- needs NOLOAD=1"; exit 1; }; FLOPPY=
else grep -q "path=\"$IMG\"" $MGL || { echo "$MGL does not mount $IMG"; exit 1; }; fi
if [ -n "$FLOPPY" ]; then
  [ -e "$FLOPPY" ] || { echo "floppy image $FLOPPY missing"; exit 1; }
  case $(stat -c %s "$FLOPPY") in 1474560|737280) ;; *) echo "FLOPPY: need a raw 1474560 or 737280 byte image"; exit 1 ;; esac
  [ -n "$NOLOAD" ] && { echo "FLOPPY: NOLOAD ignored, the core is loaded with the floppy MGL"; NOLOAD=; }
  FMGL=$(dirname $MGL)/floppy_$(basename $MGL)
  sed "s#</mistergamedescription>#\t<file delay=\"1\" type=\"s\" index=\"3\" path=\"$FLOPPY\"/>\n</mistergamedescription>#" \
    $MGL > $FMGL || exit 1
  MGL=$FMGL
fi
if [ -n "$CD" ]; then
  [ -e "$CD" ] || { echo "CD image $CD missing"; exit 1; }
  [ $(( $(stat -c %s "$CD") % 512 )) = 0 ] || { echo "CD: need a raw image (ISO, 2048-byte blocks; size a multiple of 512)"; exit 1; }
  if [ "$MGL" != - ]; then
    [ -n "$NOLOAD" ] && { echo "CD: NOLOAD ignored, the core is loaded with the CD MGL"; NOLOAD=; }
    CMGL=$(dirname $MGL)/cd_$(basename $MGL)
    sed "s#</mistergamedescription>#\t<file delay=\"1\" type=\"s\" index=\"2\" path=\"$CD\"/>\n</mistergamedescription>#" \
      $MGL > $CMGL || exit 1
    MGL=$CMGL
  fi
fi
PW=; [ -n "$PRAM" ] && PW="--pram $PRAM"
T0=$(date +%s); UP=
log() { echo "$(( $(date +%s) - T0 ))s $*" | tee -a progress.txt; }
nvsave() { [ -n "$1" ] && [ "$1" != - ] && $G3CORE nvram save $1 > /dev/null && log "NVRAM saved to $1"; }

wake() { $G3CORE adb mouse 8 0 > /dev/null; sleep 0.2; $G3CORE adb mouse -8 0 > /dev/null; }   # wiggle, net 0

guest_off() {   # clean guest Shut Down (header); 0 = Cuda POWER_DOWN, else the guest is stopped (unclean)
  UP=; [ "$SHUTDOWN" = 1 ] && [ -e $GSTATE ] || return 1; set -- $(cat $GSTATE); rm -f $GSTATE
  sds=180; kn=12; [ "$1" = osx ] && { sds=600; kn=24; }; sds=${SDSECS:-$sds}   # by the guest's OS
  [ "$(cat /tmp/CORENAME)" = MacG3 ] || return 1   # a core change unmaps the seam: no LW access then
  $G3CORE status | head -1 | grep -q RUNNING || return 1
  ts=$(date +%s); log "shutdown: OS $1 guest, mouse wiggle, ADB power key + Return"
  $G3CORE powerwatch $sds $PW > /dev/null & pw=$!; n=0; kw=$((kn - 2))
  wake; sleep 5   # display sleep: a power key then only wakes the display (header)
  while sleep 5; kill -0 $pw 2>/dev/null; do
    case $(( n % kn )) in
      0) $G3CORE adb down 0x7f 0x7f; sleep 0.1; $G3CORE adb up 0x7f 0x7f ;;   # n=0 is at 10 s
      2|3) $G3CORE adb tap 0x24 ;;   # Return 10 and 15 s after the power key
      $kw) wake; [ $kn = 24 ] || $G3CORE adb tap 0x24 ;;   # 10 s before the next power key
      *) [ $kn = 24 ] || $G3CORE adb tap 0x24 ;;   # OS 8/9: every 5 s (9.2.2's dialog can take 45 s)
    esac; n=$((n + 1))
  done
  wait $pw; rc=$?
  if [ $rc = 10 ]; then
    log "shutdown: guest Shut Down (Cuda POWER_DOWN) after $(( $(date +%s) - ts ))s"
    [ "$SDNVSAVE" = 1 ] && { nvsave $2; devmem 0xFF200008 32 1; }   # nvram save took the chipset out of reset
    return 0
  fi
  log "shutdown failed: powerwatch exit $rc after $(( $(date +%s) - ts ))s, g3core stop (unclean)"
  $G3CORE stop > /dev/null 2>&1; return 1
}

guest_off   # the guest an earlier run booted, if still up
$G3CORE stop >/dev/null 2>&1   # no guest running during a 4 GB restore (MiSTer2 once died at the end of one)
# core #1 must be stopped before a copy or a core load (FPGA reprogram under a running core #1: header "RESTORE=1")
# Mailbox state RUNNING after the stop: look at the heartbeat over 2 s and at MPUMODRST (g3core info). A firmware that
# does not read the doorbell within 200 ms (lock-step builds before jit/0178: every ~5 s) never parks, so g3core stop
# holds core #1 in reset but the mailbox keeps the stale RUNNING (2026-12-01: every boot refused until a power cycle).
# Heartbeat frozen + core #1 held in reset = stopped, carry on; frozen and not in reset = jammed, exit 2.
hb() { $G3CORE status | head -1 | sed -n 's/.*heartbeat \([0-9]*\).*/\1/p'; }
if [ "$(cat /tmp/CORENAME)" = MacG3 ] && $G3CORE status | head -1 | grep -q RUNNING; then
  h1=$(hb); sleep 2; h2=$(hb)
  if [ "$h1" != "$h2" ]; then
    echo "core #1 still RUNNING after g3core stop (heartbeat $h1 -> $h2): no restore / core load"; exit 1
  elif $G3CORE info | grep -q "cpu1 held in reset"; then
    echo "core #1 jammed (heartbeat frozen at $h2) but held in reset by g3core stop: stale mailbox state, continuing"
  else
    echo "core #1 jammed (heartbeat frozen at $h2, not in reset): no restore / core load; power-cycle the board"; exit 2
  fi
fi
tmpk=$(du -sk /tmp 2>/dev/null | cut -f1); avk=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
if [ "${tmpk:-0}" -gt 65536 ] || [ "${avk:-0}" -lt 163840 ]; then   # /tmp is RAM (tmpfs, no swap): header
  echo "low memory: /tmp ${tmpk} KB used, MemAvailable ${avk} KB; biggest in /tmp:"; du -sk /tmp/* 2>/dev/null | sort -n | tail -5
  [ "$RESTORE" = 1 ] && { echo "RESTORE=1 refused: free /tmp first (keep dumps under /media/fat)"; exit 1; }
fi
[ -n "$RESTORE" ] && { [ -e $IMG.pristine ] || { echo "no $IMG.pristine"; exit 1; }; }
HDBUS=${HDBUS:-$([ "$OS" = osx ] && echo ide0 || echo scsi)}
case $HDBUS in scsi|ide0) ;; *) echo "HDBUS must be scsi or ide0"; exit 1 ;; esac
GDU=-s; [ "$HDBUS" = ide0 ] && GDU=-a   # g3disk unit: IDE0 (osx default) or SCSI ID 0 (86/922 default)
[ "$RESTORE" = cow ] && { [ -x $G3DISK ] || { echo "RESTORE=cow: no $G3DISK"; exit 1; }; }
DDRWHY=; [ "$DISK" = ddr ] && [ ! -x $G3DISK ] && { DDRWHY="no $G3DISK"; DISK=hps; }   # logged after the core load
if [ "$RESTORE" = cow ]; then :
elif [ -n "$RESTORE" ]; then
  [ -n "$NOLOAD" ] && { echo "RESTORE=1: NOLOAD ignored, the core is reloaded after the copy"; NOLOAD=; }
  mkdir -p logs; RL=logs/restore_$(date +%Y%m%d_%H%M%S).log; rt=$(date +%s)
  memlog() { echo "$(date +%T) $(awk '/^(MemFree|MemAvailable|Cached|Dirty|Writeback|Shmem):/ {printf "%s%s ", $1, $2}' /proc/meminfo)tmp $(du -sk /tmp | cut -f1) load $(cut -d' ' -f1 /proc/loadavg)"; }
  { echo "restore $IMG.pristine -> $IMG"; dmesg | tail -5; memlog; } > $RL
  ( while sleep 10; do memlog; done ) >> $RL 2>&1 & ML=$!
  # in place: no truncate + 4 GB cluster re-allocation on the sync-mounted exFAT (header)
  if [ "$(stat -c %s $IMG.pristine)" = "$(stat -c %s $IMG)" ]; then
    dd if=$IMG.pristine of=$IMG bs=4M conv=notrunc,fsync status=none; rc=$?
  else cp $IMG.pristine $IMG; rc=$?; fi
  sync; kill $ML 2>/dev/null; { memlog; dmesg | tail -5; echo "rc $rc, $(( $(date +%s) - rt )) s"; } >> $RL
  echo "RESTORE=1: copy rc $rc in $(( $(date +%s) - rt )) s ($RL)"; [ $rc = 0 ] || exit 1
fi
mmidle() {   # MMIDLE: restart Main_MiSTer under the shim (header); never fatal
  # MiSTer.ini [MacG3] main= (docs/osd_menu.md): MacG3 gets MiSTer_MacG3, which has the idle poll built in. A restarted
  # stock Main_MiSTer would exec MiSTer_MacG3 at once (MacG3 loaded), find no "MiSTer" process, and the fallback below
  # would start a second Main: 2026-12-10 22:54 MiSTer1 rebooted that way (stock Main still running right after the
  # osdkit install). Never restart Main_MiSTer then.
  grep -qi '^\[MacG3\]' /media/fat/MiSTer.ini 2>/dev/null && { echo "MMIDLE: MiSTer.ini has [MacG3] (MiSTer_MacG3 idles by itself), Main_MiSTer not restarted"; return 1; }
  so=$(readlink -f ${MMIDLE_SO:-./mmidle.so}); P=$(pidof MiSTer)
  [ -f "$so" ] && [ -n "$P" ] || { echo "MMIDLE: no $so or no Main_MiSTer, stock Main_MiSTer kept"; return 1; }
  tr '\0' '\n' < /proc/$P/environ | grep -q "^LD_PRELOAD=$so" && return 0
  [ "$(cat /tmp/CORENAME)" = MacG3 ] && $G3CORE status | head -1 | grep -q RUNNING && { echo "MMIDLE: core #1 running, not restarted"; return 1; }
  A=$(tr '\0' ' ' < /proc/$P/cmdline | cut -d' ' -f2-)
  kill $P; i=0; while kill -0 $P 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
  kill -0 $P 2>/dev/null && kill -9 $P; sleep 0.5
  ( cd / && exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- && LD_PRELOAD=$so MMIDLE_MS=$MMIDLE setsid /media/fat/MiSTer $A < /dev/null > /dev/console 2>&1 & )
  i=0; while ! ls -l /proc/$(pidof MiSTer)/fd 2>/dev/null | grep -q MiSTer_cmd && [ $i -lt 50 ]; do sleep 0.2; i=$((i+1)); done
  if [ -z "$(pidof MiSTer)$(pidof MiSTer_MacG3)" ]; then   # never leave the board without Main_MiSTer (nor start a second one)
    ( cd / && exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- && setsid /media/fat/MiSTer $A < /dev/null > /dev/console 2>&1 & ); sleep 3
    echo "MMIDLE: shimmed Main_MiSTer did not start, stock one restarted"; return 1
  fi
  sleep 1; echo "MMIDLE: Main_MiSTer restarted with $so, MMIDLE_MS=$MMIDLE (pid $(pidof MiSTer))"
}
MMIDLE=${MMIDLE:-20}; [ "$MMIDLE" -gt 0 ] 2>/dev/null && mmidle
if [ -z "$NOLOAD" ]; then
  # Wait for this load, not the CORENAME of the core already there (MacG3 -> MacG3 reload: it says MacG3 all along).
  # The new Main_MiSTer writes /tmp/CORENAME (user_io.cpp SetUARTMode) after the FPGA reprogram, so its mtime (ns on
  # tmpfs) changing marks the end of the load; then CORENAME + 5 s before any LW / H2F bridge access (devmem,
  # g3core, ttyS1): bridge access during a load hangs the board. No access at all if it never changes (LOADWAIT s).
  cn0=$(stat -c %y /tmp/CORENAME 2>/dev/null); lt=$(date +%s)
  echo "load_core $KIT/$MGL" > /dev/MiSTer_cmd
  i=0; while [ "$(stat -c %y /tmp/CORENAME 2>/dev/null)" = "$cn0" ] && [ $i -lt $(( ${LOADWAIT:-60} * 5 )) ]; do sleep 0.2; i=$((i+1)); done
  if [ "$(stat -c %y /tmp/CORENAME 2>/dev/null)" = "$cn0" ]; then
    echo "core load: /tmp/CORENAME not rewritten ${LOADWAIT:-60} s after load_core (load failed or still going), no bridge access, exiting"; exit 1
  fi
  echo "core load: /tmp/CORENAME = $(cat /tmp/CORENAME) rewritten $(( $(date +%s) - lt )) s after load_core, waiting 5 s"
  sleep 5
fi
[ "$(cat /tmp/CORENAME)" = MacG3 ] || { echo "MacG3 core not loaded"; exit 1; }
V=$(devmem 0xFF200004 32); echo "core $(cat /tmp/CORENAME) seam $V OS $OS"
[ $((V)) -ge $((0x00030006)) ] || { echo "need the seam v3.6 core"; exit 1; }
[ -n "$FLOPPY" ] && [ $((V)) -lt $((0x00030007)) ] && { echo "FLOPPY: need a core with SWIM3 (seam v3.7)"; exit 1; }
[ "$DISK" = ddr ] && [ $((V)) -lt $((0x00030009)) ] && { DDRWHY="seam $V has no DDR disk engine (< v3.9)"; DISK=hps; }
[ "$(cat /sys/devices/system/cpu/cpu1/online)" = 0 ] || echo 0 > /sys/devices/system/cpu/cpu1/online
lsmod | grep -q g3mem || insmod ./g3mem.ko || exit 1     # this board's own build (vermagic must match)
stty -F /dev/ttyS1 115200 raw -echo -crtscts
if ls tty.*.log run.*.log progress.txt >/dev/null 2>&1; then   # keep the previous run's logs
  L=logs/$(date +%Y%m%d_%H%M%S); mkdir -p $L && mv -f tty.*.log run.*.log progress.txt disk.log disk.req net.log netframes.log $L/ 2>/dev/null
fi
T0=$(date +%s); CAT=; LW=; DW=; boots=0; fast=0; NVS=-; [ "$NVSAVE" = 1 ] && NVS=$NVF
FASTSECS=${FASTSECS:-60}; FASTMAX=${FASTMAX:-3}   # boot loop (UT-3): FASTMAX guest restarts in a row < FASTSECS s after boot start
# background children inherit the flock fd: never leave them; then the clean Shut Down of a guest still up
trap 'kill $CAT $LW $DW $HK 2>/dev/null; [ -n "$HK" ] && $G3CORE adb up 0x08 > /dev/null 2>&1; [ -n "$UP" ] && guest_off; cow_off; net_off' EXIT
trap 'exit 130' INT; trap 'exit 143' TERM
: > progress.txt
[ -n "$DDRWHY" ] && log "disk: DISK=ddr not possible ($DDRWHY), using hps_io"
[ "$DISK" = ddr ] || [ "$RESTORE" = cow ] || log "disk: hps_io (DISK=$DISK)"

cow_off() {   # RESTORE=cow: no guest without its g3disk, then g3disk exits (overlay discarded, counters to disk.log)
  [ -n "$GD" ] || return 0
  $G3CORE status | head -1 | grep -q RUNNING && { log "cow: guest still running, g3core stop"; $G3CORE stop > /dev/null 2>&1; }
  kill $GD 2>/dev/null; wait $GD 2>/dev/null; GD=
  # one stats line per unit (ata, scsi, cd); the engine copy count is all units together
  log "g3disk done: $(for u in ata scsi cd; do grep "\] $u " disk.log | tail -1 | \
    sed -n "s#.*\] \($u\) *\(R [0-9]* req / [0-9]* sect, W [0-9]* req / [0-9]* sect, overlay [0-9]*\).*#\1 \2; #p"; \
    done | tr -d "\n")$(grep -o 'ddr engine copies.*' disk.log | tail -1)"
}
if [ "$RESTORE" = cow ] || [ "$DISK" = ddr ]; then   # before the first boot: the ROM probes the drives at reset
  GDI="$IMG.pristine"; GDW=; [ "$RESTORE" = cow ] || { GDI=$IMG; GDW=-w; }
  GDD=; [ "$DISK" = ddr ] && GDD=--ddr
  GDL=; [ "${G3DLOG:-0}" = 1 ] && GDL="--log disk.req"   # one line per request with g3disk's service time
  GDC=; [ -n "$CD" ] && GDC=1   # the CD too (read only: the drive is write protected)
  # the OSD's CD: g3disk follows its slot file, so a disc change in the OSD reaches the guest (media change)
  CDSLOTF=/media/fat/config/MacG3.s2; GDS=
  if [ -n "$CD" ] && [ -f "$CDSLOTF" ]; then   # path up to the first NUL (Main_MiSTer rewrites the 1 KB buffer in place); retry 5 s
    k=0; while [ $k -lt 10 ]; do
      sp=$(tr '\000' '\n' < "$CDSLOTF" | head -1); case "$sp" in /*) ;; ?*) sp=/media/fat/$sp ;; esac
      [ -n "$sp" ] && [ "$CD" -ef "$sp" ] && { GDS=$CDSLOTF; break; }
      sleep 0.5; k=$((k+1))
    done
    [ -n "$GDS" ] || log "g3disk: the CD is not the OSD slot's ($sp): no disc changes from the OSD"
  fi
  # "$GDI" and ${CD:+-c "$CD"} stay one argument each: image and CD names may contain spaces
  nice -n $G3DNICE $G3DISK $GDU "$GDI" ${CD:+-c "$CD"} ${GDS:+--cd-slot "$GDS"} $GDW $GDD $GDL $G3DX --stats 30 > disk.log 2>&1 & GD=$!   # G3DX: extra args (tests)
  i=0; while ! $G3DISK --status | grep -q 'present \[LW/g3disk\]' && [ $i -lt 20 ]; do sleep 0.5; i=$((i+1)); done
  gdok=1; $G3DISK --status | grep -q 'present \[LW/g3disk\]' || gdok=; [ "$DISK" = ddr ] && ! grep -q 'DDR buffer' disk.log && gdok=
  if [ -z "$gdok" ]; then
    [ "$RESTORE" = cow ] && { echo "RESTORE=cow: g3disk did not take the unit$([ "$DISK" = ddr ] && echo ' / not on the DDR path')"; cat disk.log; exit 1; }
    kill $GD 2>/dev/null; wait $GD 2>/dev/null; GD=   # its exit clears CFG/DDRBASE: the unit is back on hps_io
    log "disk: g3disk --ddr did not start ($(tail -1 disk.log)), using hps_io"; DISK=hps
  fi
fi
if [ -n "$GD" ]; then
  log "g3disk: $GDI on $([ $GDU = -a ] && echo IDE0 || echo SCSI 0)$([ -n "$GDC" ] && echo ", $CD on CD-ROM ID 3")$([ -n "$GDW" ] && echo ', write-through' || echo ', read only, writes to RAM')$([ -n "$GDD" ] && echo ', data through DDR')$([ -n "$GDS" ] && echo ', CD follows the OSD slot')"
fi

net_off() {   # NET=1: after the guest is off (the daemon sets the link down as it exits)
  [ -n "$ND" ] || return 0
  kill $ND 2>/dev/null; wait $ND 2>/dev/null; ND=; log "net: macg3_net stopped: $(tail -1 net.log)"
}
net_on() {   # before the first boot: OF reads the station address from the SROM. Never fatal: no cable instead.
  [ -x $MACG3_NET ] || { log "net: no $MACG3_NET, booting with no cable"; return 1; }
  [ $(($(devmem 0xFF200004 32))) -ge $((0x00030008)) ] || { log "net: seam $(devmem 0xFF200004 32) has no BMac window, booting with no cable"; return 1; }
  NM=; [ -n "$NETMAC" ] && NM="-m $NETMAC"; NL=; [ -n "$NETLOG" ] && [ "$NETLOG" != 0 ] && NL="--log netframes.log"; [ "${NETLOG:-0}" -gt 1 ] 2>/dev/null && NL="$NL --log-bytes $NETLOG"
  NM="$NM -i ${NETIF:-eth0}"
  m=$($MACG3_NET $NM --set-mac 2>&1) || { log "net: macg3_net --set-mac failed ($m), booting with no cable"; return 1; }
  log "net: $(echo "$m" | sed 's/^macg3_net: //')"
  $MACG3_NET $NM --stats 60 $NL $NETX > net.log 2>&1 & ND=$!   # NETX: extra daemon args (tests)
  sleep 1; kill -0 $ND 2>/dev/null || { ND=; log "net: macg3_net exited ($(tail -1 net.log)), booting with no cable"; return 1; }
  log "net: macg3_net bridging the BMac to ${NETIF:-eth0} ($(head -1 net.log | sed 's/^macg3_net: //'))"
}
if [ "$NET" = 1 ]; then net_on
else   # link down even if an earlier daemon died with it up (BMac window CTRL, LW 0x23004)
  [ $(($(devmem 0xFF200004 32))) -ge $((0x00030008)) ] && devmem 0xFF223004 32 0
  log "net: NET=$NET, the guest sees no cable"
fi

lowwatch() {   # OS 8/9: first "app=Finder mbar=20" after the menu bar has been away (old guest RAM survives reloads)
  [ -x "$LOWMEM" ] || { log "boot $boots: no $LOWMEM, no FINDER mark (copy lowmem into a private KIT folder)"; return; }
  seen=; while :; do sleep 5; L=$($LOWMEM 2>/dev/null)
    echo "$L" | grep -q 'mbar=20' || seen=1
    if [ -n "$seen" ] && echo "$L" | grep -q 'app=Finder mbar=20'; then log "FINDER at $(( $(date +%s) - TB ))s after boot $boots start"; break; fi
  done; }

dfawatch() {   # OS 8/9: press Return on the finished Disk First Aid alert (dfa_alert.py), once, before the menu bar
  [ -x "$LOWMEM" ] || return   # lowwatch logs it
  d0=; seen=; while [ $(( $(date +%s) - TB )) -lt 900 ]; do sleep 3; L=$($LOWMEM 2>/dev/null)
    if echo "$L" | grep -q 'mbar=20'; then [ -n "$seen" ] && break; else seen=1; fi   # old RAM: as lowwatch
    d=$(devmem 0xFF20002C 32); [ "$d" = "$d0" ] || { d0=$d; continue; }   # the alert waits with the disk idle
    if python3 $DFAPY; then $G3CORE adb tap 0x24; log "DFA alert dismissed (Return) at $(( $(date +%s) - TB ))s after boot $boots start"; break; fi
  done; }

cdhfs() {   # OF partition number of the first Apple_HFS entry in a CD image's 2048-byte partition map (OF counts from 0)
  n=1; while [ $n -le 16 ]; do
    if [ "$(dd if="$1" bs=2048 skip=$n count=1 2> /dev/null | head -c 2)" = PM ] && \
       [ "$(dd if="$1" bs=1 skip=$((n * 2048 + 48)) count=32 2> /dev/null | tr -d '\000')" = Apple_HFS ]; then echo $((n - 1)); return; fi
    n=$((n + 1)); done
}

osd() {   # OSD settings for this boot (header): sets RAM and BOOTDEV; the environment wins
  O=0; [ $(($(devmem 0xFF200004 32))) -ge $((0x0003000A)) ] && O=$(($(devmem 0xFF200094 32)))
  if [ -n "$RAMENV" ]; then RAM=$RAMENV
  else case $(( (O >> 6) & 3 )) in 1) RAM=0x10000000 ;; 2) RAM=0x4000000 ;; *) RAM=0x8000000 ;; esac; fi
  BOOTDEV=hd; [ $(( O & 0x20 )) != 0 ] && BOOTDEV=cd; [ -n "$BOOTENV" ] && BOOTDEV=$BOOTENV
  CDBUS=scsi; [ $(( O & 0x100 )) != 0 ] && CDBUS=ide1; [ -n "$CDBUSENV" ] && CDBUS=$CDBUSENV   # CD-ROM bus (header)
  if [ $(($(devmem 0xFF200004 32))) -ge $((0x0003000B)) ]; then
    devmem 0xFF200098 32 $([ "$CDBUS" = ide1 ] && echo 1 || echo 0)   # seam CFG bit 0: CD-ROM on IDE1 (ATAPI)
  elif [ "$CDBUS" = ide1 ]; then log "boot $boots: CDBUS=ide1 needs seam v3.11 (ATAPI core), CD-ROM stays on SCSI ID 3"; CDBUS=scsi; fi
  if [ "$BOOTDEV" = cd ]; then
    if [ $(( $(devmem 0xFF218068 32) & 4 )) = 0 ]; then log "boot $boots: CD-ROM boot asked but no disc in the drive, booting the hard disk"; BOOTDEV=hd
    elif [ "$OS" = osx ]; then   # OF boots the CD itself: ATAPI on IDE1 only, partition from the image (header)
      OSXCD=; [ "$CDBUS" = ide1 ] && [ -n "$CD" ] && OSXCD=$(cdhfs "$CD")
      if [ -z "$OSXCD" ]; then log "boot $boots: OS=osx CD-ROM boot needs CDBUS=ide1 and CD= with an Apple_HFS partition in its 2048-byte map, booting the hard disk"; BOOTDEV=hd
      else OSXCD=ide1/@0:$OSXCD; fi
    fi
  fi
}

boot() {
  boots=$((boots + 1)); TB=$(date +%s)
  osd
  NV=$NVT; [ "$NVSAVE" = 1 ] && [ -e $NVF ] && NV=$NVF
  [ -n "$CAT" ] && kill $CAT 2>/dev/null; [ -n "$LW" ] && kill $LW 2>/dev/null; [ -n "$DW" ] && kill $DW 2>/dev/null
  C=$(devmem 0xFF200008 32)   # chipset reset pulse (core #1 is stopped): IDE/SCSI/DBDMA/VIA as after a core load
  devmem 0xFF200008 32 $(( (C | 1) )); sleep 0.1; devmem 0xFF200008 32 $(( C & ~1 )); sleep 0.1
  if [ -n "$PRAM" ]; then     # after the pulse: Cuda PRAM + RTC as left by the last save
    [ -e "$PRAM" ] && $G3CORE pram load "$PRAM"
    if [ "${RTCSET:-1}" = 1 ]; then $G3CORE rtc set; else log "boot $boots: Linux clock not set (RTCSET=0), guest clock from $PRAM"; fi
  fi
  if [ "$CMD" = bye ] && [ "$STARTDEV" != off ] && [ $(( $(devmem 0xFF218068 32) & 4 )) != 0 ]; then   # disc in the drive: startup device (header)
    cp $NV nvram_boot.bin && NV=nvram_boot.bin
    if [ "$(dd if=$NV bs=1 skip=$((0x130C)) count=4 2> /dev/null | tr -d '\000')" != NuMc ]; then   # blank xPRAM (template): see header
      if [ -e "$XPRAM" ]; then dd if=$XPRAM of=$NV bs=256 seek=$((0x13)) count=1 conv=notrunc 2> /dev/null
      else log "boot $boots: no $XPRAM: blank xPRAM, the ROM may boot the CD whatever BOOT says"; fi
    fi
    if [ "$BOOTDEV" != cd ] && [ "$HDBUS" = ide0 ]; then printf '\000\000\040\000'   # ATA disk, bus 0 (as ATAPI's record)
    elif [ "$BOOTDEV" != cd ]; then printf '\000\000\377\337'; elif [ "$CDBUS" = ide1 ]; then printf '\001\000\040\000'
    else printf '\000\000\377\334'; fi | \
      dd of=nvram_boot.bin bs=1 seek=$((0x1378)) conv=notrunc 2> /dev/null
    [ -n "$SDREC" ] && printf "$(echo $SDREC | sed 's/../\\x&/g')" | dd of=nvram_boot.bin bs=1 seek=$((0x1378)) conv=notrunc 2> /dev/null   # tests: raw 4-byte record (hex)
    w=$(( $(od -An -tu1 -j $((0x1301)) -N 1 nvram_boot.bin) | 0x80 ))   # no wait for the default drive (header)
    [ "$BOOTDEV" = cd ] && [ "$CDBUS" = ide1 ] && w=$(( w & 0x7F ))       # ATAPI: its driver loads late, wait for it
    printf "\\$(printf %o $w)" | dd of=nvram_boot.bin bs=1 seek=$((0x1301)) conv=notrunc 2> /dev/null
  fi
  cat /dev/ttyS1 > tty.$boots.log & CAT=$!
  $G3CORE run $FW --flavour rom --rom ../p1/beige.rom --bus mister --ram-size $RAM $PX ${G3X} \
      --nvram $NV --timebase host > run.$boots.log 2>&1
  i=0; while ! grep -q " ok" tty.$boots.log && [ $i -lt 120 ]; do sleep 1; i=$((i+1)); done
  log "boot $boots: OF ok after ${i}s (NVRAM $NV, RAM $(( RAM >> 20 )) MB, boot $([ $BOOTDEV = cd ] && echo CD-ROM || echo 'hard disk'), CD-ROM on $CDBUS)"; sleep 1
  if [ "$BOOTDEV" = cd ] && [ "$CMD" = bye ]; then   # hold C from before `bye` until CDHOLD s after it
    [ -n "$HK" ] && kill $HK 2>/dev/null
    ( t=0; while [ $t -lt $CDHOLD ]; do $G3CORE adb down 0x08 > /dev/null; sleep $CDREP; t=$((t + CDREP)); done
      $G3CORE adb up 0x08 > /dev/null ) & HK=$!   # down again every CDREP s: the ROM resets ADB after `bye`
    log "boot $boots: holding C for ${CDHOLD}s (CD-ROM boot)"
  fi
  s=$CMD; [ "$OS" = osx ] && [ "$BOOTDEV" = cd ] && [ -z "$OFCMD" ] && \
    s="\" $OSXCD,\\\\:tbxi\" \" boot-device\" \$setenv 0 bootr $BARGS"   # OS X from the ATAPI CD (header)
  while [ -n "$s" ]; do printf "%s" "${s%"${s#?}"}" > /dev/ttyS1; s=${s#?}; sleep 0.2; done
  printf "\r" > /dev/ttyS1
  if [ "$CMD" = bye ]; then
    sleep 8; D=$(devmem 0xFF20002C 32); [ $((D)) -gt $((0x30000)) ] || { log "retry-cr"; printf "\r" > /dev/ttyS1; }
    lowwatch & LW=$!
    [ "$DFA" = 1 ] && [ -e $DFAPY ] && { dfawatch & DW=$!; }
  fi
  log "boot $boots: $CMD sent"
  echo "$OS $NVS" > $GSTATE; UP=1
  if [ "$OS" = osx ]; then sleep 10; grep -aq "can't OPEN" tty.$boots.log && \
    log "OF can't OPEN the boot disk: image damaged (e.g. by a crash during a RESTORE copy)? rerun with RESTORE=1"; fi
}

boot
PWI=30; [ -n "$FINDEREND" ] && PWI=5; LM=-30   # FINDEREND: 5 s polls, the status line still every 30 s
UT() { cut -d. -f1 /proc/uptime; }; U0=$(UT)   # SECS on the monotonic clock: NTP may move the date during a run
while [ $(( $(UT) - U0 )) -lt $SECS ]; do
  $G3CORE powerwatch $PWI $PW; rc=$?
  case $rc in
    0)  if [ -n "$FINDEREND" ]; then
          FE=$(sed -n 's/^\([0-9]*\)s FINDER at.*/\1/p' progress.txt | tail -1)
          [ -n "$FE" ] && [ $(( $(date +%s) - T0 )) -ge $(( FE + FINDEREND )) ] && { log "FINDEREND: ${FINDEREND}s after the Finder, ending the run"; break; }
          [ $(( $(date +%s) - T0 - LM )) -lt 30 ] && continue; LM=$(( $(date +%s) - T0 ))
        fi
        [ -n "$PW" ] && $G3CORE pram save "$PRAM" > /dev/null
        log "mmio $(devmem 0xFF200024 32) dma $(devmem 0xFF20002C 32) derr $(devmem 0xFF200030 32) ata $(devmem 0xFF200074 32) $($G3CORE status | head -1 | sed s/.*state//)${GD:+ $(grep -o 'overlay [0-9]*' disk.log | tail -1)}"
        [ -n "$ND" ] && ! kill -0 $ND 2>/dev/null && { ND=; log "net: macg3_net exited during the run ($(tail -1 net.log)); no frames from now on"; }
        if [ -n "$GD" ] && ! kill -0 $GD 2>/dev/null; then   # the unit would fall back to the hps_io image
          GD=; UP=; rm -f $GSTATE; log "cow: g3disk exited, g3core stop"; $G3CORE stop > /dev/null 2>&1; tail -3 disk.log; break
        fi ;;
    10) UP=; rm -f $GSTATE; log "guest Shut Down: Cuda POWER_DOWN, board idle"; nvsave $NVS
        devmem 0xFF200008 32 1; break ;;   # nvram save took the chipset out of reset
    11) UP=; rm -f $GSTATE; tr=$(( $(date +%s) - TB )); log "guest Restart: Cuda RESTART_SYSTEM ${tr}s after boot $boots start"; nvsave $NVS
        [ $boots -ge $MAXBOOTS ] && { log "MAXBOOTS $MAXBOOTS reached, stopping"; break; }
        # UT-3: a disk the chosen OS cannot start (an 8/9 image booted as OS X: OF "no bootable HFS partition", then
        # Cuda RESTART_SYSTEM ~23 s after 0 bootr) restarts for ever; stop instead, as after a Shut Down (core #1
        # stopped, chipset held in reset, HDMI blank)
        if [ $tr -lt $FASTSECS ]; then fast=$((fast + 1)); else fast=0; fi
        if [ $fast -ge $FASTMAX ]; then
          log "boot loop: $fast guest restarts in a row, each < ${FASTSECS}s after boot start: $IMG does not start Mac OS $OS? stopping (core #1 stopped, board idle)"
          $G3CORE stop > /dev/null 2>&1; devmem 0xFF200008 32 1; break
        fi
        boot ;;
    *)  UP=; rm -f $GSTATE; log "powerwatch exit $rc"; break ;;
  esac
done
kill $CAT $LW $DW $HK 2>/dev/null; CAT=; LW=; DW=; HK=
[ -n "$UP" ] && guest_off   # SHUTDOWN=0: no-op, the guest keeps running (RESTORE=cow: stopped by cow_off)
cow_off
net_off
$G3CORE status | head -4; tail -3 progress.txt; sync
exit 0

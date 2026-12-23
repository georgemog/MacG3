#!/bin/sh
# install_macg3.sh - install the MacG3 core and kit on a MiSTer.
#
# Put this script, MacG3_20261223.rbf and MacG3_kit_20261223b.tar.gz in one folder on the MiSTer (e.g.
# /media/fat/macg3_install/), load any core but MacG3 (the menu is fine) and run, as root over ssh:
#
#   sh install_macg3.sh
#
# What it does (nothing is deleted; every file it replaces is copied to macg3/backup/install_<date>/ first):
#   - checks the MD5 of the core and the kit bundle, and of every file in the bundle (KIT_MD5SUMS);
#   - core:  MacG3_20261223.rbf -> /media/fat/_Computer/MacG3.rbf and /media/fat/macg3/main/MacG3_20261223.rbf
#            (the MGLs load it under that name); _Computer/MacG3.txt (maxcpus=1 boot);
#   - kit:   MiSTer_MacG3, launcher, run_main.sh, firmware, tools, templates, MGLs -> /media/fat/macg3/main/;
#   - MiSTer.ini: adds the [MacG3] section (main=macg3/main/MiSTer_MacG3, plus waitmount=/media/usb0 when a USB
#            drive is mounted) if it has none;
#   - creates /media/fat/macg3/p1/ for the ROM and reports what is still missing (ROM, g3mem.ko, nvram_osx.bin).
# Kept as they are: pram.bin, nvram_*.bin, logs, config/MacG3.* (OSD settings and mounted disks), your disk images.
#
# Options (environment):
#   ROOT=<dir>   install into <dir> instead of /media/fat (a dry run into an empty folder; skips the core checks)
#   NOINI=1      leave MiSTer.ini alone
#
# Undo (another core loaded): copy the files in macg3/backup/install_<date>/ back to the same places under /media/fat,
# then delete the files listed in macg3/backup/install_<date>/NEW_FILES.txt (they were not there before this install):
#   cd /media/fat && B=macg3/backup/install_<date> && cp -a $B/_Computer $B/macg3 . 2>/dev/null; \
#   [ -f $B/NEW_FILES.txt ] && xargs rm -f < $B/NEW_FILES.txt
# If it added the [MacG3] section, the MiSTer.ini from before is in that folder too (copy it back by hand, or delete
# the section, if you have not changed MiSTer.ini since).
set -e
RBF=MacG3_20261223.rbf;  RBF_MD5=26b2311477646a2ff6e4b12ad2f58cee
KIT=MacG3_kit_20261223b.tar.gz; KIT_MD5=afbd9622488fa5e42c365e66cb88ef64
ROM_MD5=b8612cc39a56d141feade9dc6361ba20
ROOT=${ROOT:-/media/fat}
HERE=$(cd "$(dirname "$0")" && pwd)
M=$ROOT/macg3/main
TS=$(date +%Y%m%d_%H%M%S)
B=$ROOT/macg3/backup/install_$TS
T=$ROOT/macg3/.install_$TS
INI=$ROOT/MiSTer.ini

md() { md5sum < "$1" | cut -c1-32; }
# true if a process runs program $1: as its argv[0], or as the script (argv[1]) of a shell. Not `ps w | grep`, which
# also matches any command line that merely names it (an ssh command, an editor)
runs() {
	for c in /proc/[0-9]*/cmdline; do
		a0=$(tr '\0' '\n' < "$c" 2>/dev/null | sed -n 1p); [ -n "$a0" ] || continue
		[ "${a0##*/}" = "$1" ] && return 0
		case "${a0##*/}" in sh|ash|bash|busybox)
			a1=$(tr '\0' '\n' < "$c" 2>/dev/null | sed -n 2p); [ "${a1##*/}" = "$1" ] && return 0 ;;
		esac
	done
	return 1
}
die() { echo "install_macg3: $*" >&2; [ -d "$T" ] && rm -rf "$T"; exit 1; }
say() { echo "install_macg3: $*"; }

# 1. files and their checksums
cd "$HERE"
[ -f "$RBF" ] || die "$RBF not found next to this script"
[ -f "$KIT" ] || die "$KIT not found next to this script"
[ "$(md "$RBF")" = $RBF_MD5 ] || die "$RBF: wrong MD5 (damaged download?)"
[ "$(md "$KIT")" = $KIT_MD5 ] || die "$KIT: wrong MD5 (damaged download?)"
[ -d "$ROOT" ] || die "$ROOT not found"

# 2. the board must not be running MacG3: MiSTer_MacG3 re-executes its own file at every core load, and replacing it
#    while it runs makes the next core load cold-reboot the board
if [ "$ROOT" = /media/fat ]; then
	[ "$(cat /tmp/CORENAME 2>/dev/null)" != MacG3 ] || die "the MacG3 core is loaded: load another core (e.g. the menu) first"
	runs MiSTer_MacG3 && die "MiSTer_MacG3 is running: load another core (e.g. the menu) first"
	runs run_main.sh && die "a Mac OS session (run_main.sh) is running: shut it down first"
	mkdir -p "$ROOT/macg3"
	if command -v flock >/dev/null 2>&1; then
		exec 9>"$ROOT/macg3/board.lock"
		flock -n 9 || die "$ROOT/macg3/board.lock is held (a Mac OS session or job): shut it down first"
	fi
fi

# 3. unpack into a temporary folder and check every file
mkdir -p "$T"
tar xzf "$KIT" -C "$T" || die "could not unpack $KIT"
(cd "$T" && md5sum -c macg3/main/KIT_MD5SUMS >/dev/null 2>&1) || die "a file in $KIT has a wrong MD5"
cp "$RBF" "$T/macg3/main/$RBF"
mkdir -p "$T/_Computer"; cp "$RBF" "$T/_Computer/MacG3.rbf"
[ "$(md "$T/_Computer/MacG3.rbf")" = $RBF_MD5 ] || die "copy of $RBF bad"

# 4. back up what will be replaced, then install file by file (copy to .new, then rename)
LIST=$(cd "$T" && find . -type f | sed 's#^\./##' | sort)
n=0; mkdir -p "$B"; : > "$B/NEW_FILES.txt"
for f in $LIST; do
	if [ -f "$ROOT/$f" ]; then mkdir -p "$B/$(dirname "$f")"; cp -p "$ROOT/$f" "$B/$f"; n=$((n+1))
	else echo "$f" >> "$B/NEW_FILES.txt"; fi
done
for f in $LIST; do
	mkdir -p "$ROOT/$(dirname "$f")"
	cp -p "$T/$f" "$ROOT/$f.new"
	[ "$(md "$ROOT/$f.new")" = "$(md "$T/$f")" ] || die "copy of $f bad (disk full?); old files in $B"
	mv "$ROOT/$f.new" "$ROOT/$f"
done
chmod 755 "$M/MiSTer_MacG3" "$M/g3core" "$M/g3disk" "$M/macg3_net" "$M/lowmem" "$M"/*.sh "$M"/*.py
rm -rf "$T"
mkdir -p "$ROOT/macg3/p1" "$M/logs"
say "installed $(echo "$LIST" | wc -l) files ($n replaced, old ones in $B; $(wc -l < "$B/NEW_FILES.txt") new, listed in $B/NEW_FILES.txt)"

# 5. MiSTer.ini: switch to MiSTer_MacG3 for this core only
if [ -n "$NOINI" ]; then
	say "MiSTer.ini left alone (NOINI)"
elif [ ! -f "$INI" ]; then
	say "no $INI: add this section to your MiSTer.ini yourself:"
	printf '  [MacG3]\n  main=macg3/main/MiSTer_MacG3\n'
elif grep -qi '^\[MacG3\]' "$INI"; then
	grep -qi '^main=macg3/main/MiSTer_MacG3' "$INI" && say "MiSTer.ini already has the [MacG3] section" ||
		say "MiSTer.ini has a [MacG3] section without main=macg3/main/MiSTer_MacG3: check it"
else
	mkdir -p "$B"; cp -p "$INI" "$B/MiSTer.ini"
	WM=; grep -q ' /media/usb0 ' /proc/mounts 2>/dev/null && WM='waitmount=/media/usb0\n'
	cp "$INI" "$INI.new"; [ -z "$(tail -c1 "$INI.new")" ] || echo >> "$INI.new"
	printf "\n[MacG3]\nmain=macg3/main/MiSTer_MacG3\n$WM" >> "$INI.new"; mv "$INI.new" "$INI"
	say "MiSTer.ini: [MacG3] section added$([ -n "$WM" ] && echo ' (with waitmount=/media/usb0: disk images on a USB drive)'); old one in $B"
fi
mkdir -p "$ROOT/macg3/backup"
echo "$(date +%F): install_macg3.sh: core $RBF ($RBF_MD5), kit $KIT; replaced files in ${B#$ROOT/}/." >> "$ROOT/macg3/backup/README.txt"
sync

# 6. what is still needed
miss=0
if [ ! -f "$ROOT/macg3/p1/beige.rom" ]; then
	say "TODO: put your 4 MB Beige G3 ROM at $ROOT/macg3/p1/beige.rom (MD5 $ROM_MD5)"; miss=1
elif [ "$(md "$ROOT/macg3/p1/beige.rom")" != $ROM_MD5 ]; then
	say "note: $ROOT/macg3/p1/beige.rom is not the tested ROM 79D68D63 (MD5 $ROM_MD5)"
fi
[ -f "$M/g3mem.ko" ] || { say "TODO: build g3mem.ko for your MiSTer kernel (sw/kernel/g3mem/build.sh) and copy it to $M/"; miss=1; }
[ -f "$M/nvram_osx.bin" ] || say "for Mac OS X: $M/nvram_osx.bin from your OS X disk (sw/g3cpu/tools/nvram_gen.py)"
say "disk images: Mac OS 8.6 / 9.x on SCSI 0, Mac OS X 10.1 on IDE 0 (e.g. in /media/usb0/games/MacG3/)"
[ $miss = 0 ] && say "done: pick Computer -> MacG3 in the menu, then mount a disk in the OSD (F12)" ||
	say "done, with the TODO items above still to do; then pick Computer -> MacG3"

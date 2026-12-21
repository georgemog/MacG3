# User testing log (hand-testing the kit)

Started 2026-12-12. Issues found by the user while hand-testing the MacG3 core on both boards.
Collected and checked here; fixes happen later in separate sessions.

## Kit under test

| Board | OS | Core (`_Computer/MacG3.rbf`) | jitrom | Disk / CD at session start |
|---|---|---|---|---|
| MiSTer1 (`root@mister`) | Mac OS 9.2.2 | 4a08388b | 6586c653 (JIT x1) | `macos922.img`, CD `cdb/Mac-OS-9.2.2.iso` |
| MiSTer2 (`root@192.168.1.98`) | Mac OS 8.6 (+ATI GA), Mac OS X | 4a08388b | 6586c653 (JIT x1) | `macos86_scsi.img`, CD `puma101.iso` |

Launch: MiSTer menu -> Computer -> MacG3 (MiSTer.ini `[MacG3] main=macg3/main/MiSTer_MacG3`), OSD Disks/System pages.

Known before testing (not re-logged unless the user hits them):
- 9.2.2 hangs at "Starting Up" with any CD on IDE1 (workaround: CD on SCSI ID 3). `docs/osd_menu.md` §7.3. Fixed in
  `rtl/atapi_cd.v` 2026-12-19 (Iomega Driver IDENTIFY DEVICE deadlock); kit core 47b41a0f on both boards since 2026-12-21.
- Speedometer KWhetstones maybe 5–8 % slower on JIT x1, cause not found. `docs/speedometer.md`.

Severity: **crash/hang**, **wrong behaviour**, **cosmetic**. Status: new / confirmed / known / needs-info.

## Summary

(Written when testing is done.)

## Checked OK (no issue)

- 2026-12-13 MiSTer2, Mac OS 8.6: sound works in Mac OS (user). First by-ear check of sound inside Mac OS; before
  this only the ROM startup chime had been heard (2026-11-21, `docs/phase3.md`). Not yet checked: 9.2.2, OS X.

## Issues

### UT-1 — OSD Disks page shows "-" instead of the mounted disk name

- **Date:** 2026-12-12 (reported ~14:10)
- **Board / OS:** MiSTer2, Mac OS 8.6 (user, 14:25); reproduced on MiSTer1 9.2.2 (14:26)
- **Steps:** load MacG3 from the MiSTer menu (Computer -> MacG3, i.e. the `MacG3.txt` maxcpus=1 reboot), open the
  OSD, go to the Disks page.
- **Expected:** each line shows the label and file, e.g. `SCSI 0: macos922.img` (`docs/osd_menu.md` §1 and §3).
- **Actual:** the disk line shows only `-`.
- **Severity:** cosmetic (the launcher still boots the right disk: g3disk on MiSTer1 has `macos922.img`, on MiSTer2
  `macos86_scsi.img`, both taken from the slot files).
- **Status:** **fixed, verified 2026-12-14** on MiSTer1 (config fix: `waitmount=/media/usb0`; see "Verified" at the end of this entry). Was: confirmed, root cause found (USB disk not mounted yet when Main_MiSTer remounts the slots; see below).

**Evidence (read-only, 14:08–14:20):**
- Slot files are fine on both boards: `config/MacG3.s0`–`s3` hold absolute paths (`/media/usb0/games/MacG3/...`).
  Exception: MiSTer2 `MacG3.s3` holds `|./usb0/games/MacG3/fdosd|fdtwo.img` (a leading NUL, so it reads as empty,
  plus stale bytes) = no floppy; that line would rightly show `-`.
- Code (`~/Development/Main_MiSTer_macg3`, kit MiSTer_MacG3 md5 5a07b769 on both): `menu.cpp:2361` prints
  `macg3_slot_label(lab, get_image_name(num) ? ... : "-")`. `get_image_name()` (`user_io.cpp:107`) returns NULL when
  Main's own `sd_image[num].size == 0`, i.e. Main_MiSTer itself has no file open on that slot. Main opens them at
  core load in `user_io_init` (`user_io.cpp:750`: `SC` lines read `config/<corename>.sN` and call
  `user_io_file_mount`). So "-" = that remount did not happen or failed. The launcher/g3disk path is separate,
  which is why Mac OS still boots.
- **Difference between boards:** MiSTer1 runs `MiSTer_MacG3 /media/fat/_Computer/MacG3.rbf`; MiSTer2 (booted
  14:05) runs `MiSTer_MacG3 ""` with an empty core path and an empty `/tmp/RBFNAME` (`/tmp/CORENAME` = MacG3).
  If Main_MiSTer did not get the core path, the slot remount may be skipped or use a different name. Strong
  suspect if the user saw this on MiSTer2.
- MiSTer2 `MiSTer.ini` is only 6 lines (103 bytes): `[BigMig]`, `[NeXT-Color]`, `[MacG3]` `main=` entries, no
  `[MiSTer]` section, so all Main defaults. MiSTer1 has a full ini (`bootcore` commented out).
- MiSTer2 was rebooted at ~14:05 (kernel cmdline `maxcpus=1`), i.e. this MacG3 load came through the `MacG3.txt`
  maxcpus=1 reboot; MiSTer1 has been up since ~10:25 with no reboot since, and its Main got the core path. Main
  enters `user_io_init(argc > 1 ? argv[1] : "")` (`main.cpp:73`); with an empty path it still reads CONF_STR and
  the core name, and `parse_config()` (`user_io.cpp:1403`) should still run the `SC` remount, so the empty path
  alone does not explain it. Unproven: the remount may run but `user_io_file_mount` fail, or the post-reboot
  start may skip it. Main's stdout is not logged on the board, so no direct evidence.
- **Confirmed 14:30 via `/proc/<pid>/fd` (read-only):** MiSTer1 `MiSTer_MacG3` (pid 733, started with the core
  path) has all four slot images open (fd 5–8: `macos922.img`, `sd/MacOSPuma2_sd.img`, `cdb/Mac-OS-9.2.2.iso`,
  `fd/fdtest.img`) -> its OSD should show the names. MiSTer2 `MiSTer_MacG3` (pid 935, empty core path, started
  after the 14:05 reboot) has **no** image open -> `get_image_name()` NULL -> "-". So Main_MiSTer's `SC` slot
  remount did not happen on MiSTer2. Link to the empty core path / post-reboot start is the lead.
- Cheap check for the fix session (or the user, with no risk): on MiSTer2, load MacG3 again from the menu without a
  reboot and see if the names appear; and mount a disk from the Disks page and see if that line then shows the name.

**Reproduced on MiSTer1 (14:16–14:27, user OK to reboot):** launcher `shutdown` (see UT-2), `reboot` (lands in
the menu core), user picked Computer -> MacG3 in the OSD. Result: kernel cmdline `maxcpus=1`, `MiSTer_MacG3` pid
596 started with an empty core path, **no** image open (0 fds on usb0), while g3disk/run_main run Mac OS fine.
MiSTer1 has no `config/MacG3.CFG`, so a saved OSD config is not needed for the bug (user's first impression was
"when the OSD loads a saved config"; the common factor is the boot-time start after the reboot).

**Root cause:** `MiSTer_MacG3` pid 596 started 2.77 s after boot (`/proc/596/stat` starttime 277 ticks). The USB
disk holding `/media/usb0` (MiSTer1 `/dev/sdb2`, exFAT) was detected at 3.0 s (`usb-storage 1-1.6`) and its SCSI
disks came up from 4.07 s. `user_io_init` -> `parse_config` (`user_io.cpp:750`) reads `config/MacG3.sN` and calls
`user_io_file_mount("/media/usb0/...")`, whose `FileOpenEx` fails because the mount isn't there yet. The failure
is silent and Main never retries, so `sd_image[n].size` stays 0 and the line shows "-". The launcher starts ~3 s
later, after usb0 is mounted, which is why Mac OS still boots. Before, MiSTer1 showed the names only because MacG3
had been loaded with `load_core` long after boot.

Neither board sets `waitmount=` in MiSTer.ini. Main_MiSTer already has it: `user_io.cpp` after `cfg_parse()`
loops `while (cfg.waitmount[0] && !is_menu())` until `mount | grep <waitmount>` matches.

**Fix options (for the fix session):**
1. Config only: add `waitmount=/media/usb0` under `[MacG3]` in MiSTer.ini (kit install + `docs/osd_menu.md` §4).
   Check that a per-core section applies before `parse_config()` (the order in `user_io_init`: `cfg_parse()` +
   waitmount loop, then the `main=` exec, then `parse_config()` in MiSTer_MacG3). Cost: a second or two of extra
   start-up. Kit disks on the SD card (`/media/fat/games/...`) would not need it.
2. Code: in MiSTer_MacG3 (`support/macg3/macg3.cpp`), remount the `SC` slots once usb0 appears (e.g. in
   `macg3_poll`, or before `macg3_launch.sh start`), so the OSD and Main's own state catch up.
Option 1 first (no code), verify by the user's steps on both boards.

**Area:** OSD/launcher — Main_MiSTer start-up order vs USB mount (`user_io.cpp` `user_io_init`/`parse_config`,
MiSTer.ini `[MacG3]`, `support/macg3/macg3.cpp`). One small fix session.

**Earlier area guess:** OSD/launcher — Main_MiSTer remount of saved slots under MiSTer_MacG3 (`user_io.cpp` `user_io_init`
SC branch, `support/macg3/macg3.cpp` exec/start path, `menu.cpp:2361`), or how MiSTer2 got to MacG3 with no
core path (boot after the `MacG3.txt` maxcpus=1 reboot).

**Verified (2026-12-14, MiSTer1, OSD stage 2 install: core `2b948b7c`, `MiSTer_MacG3` `1e1a00de`, launcher
`dc0b7862`, MiSTer.ini `[MacG3] waitmount=/media/usb0`):** clean launcher shutdown of 9.2.2 (20 s), `reboot` over
ssh (lands in the menu core), user picked Computer -> MacG3 in the menu: second boot with `maxcpus=1`, `MiSTer_MacG3`
(pid 802, empty core path as before) started at 7.37 s (was 2.77 s: it now waits for the usb0 mount) and has all four
slot images open (fd 5-8: `fd/fdtest.img`, `macos922.img`, `sd/MacOSPuma2_sd.img`, `cdb/Mac-OS-9.2.2.iso`). OSD
(osdkey + osdshot) CD & HDD page shows each file name under its drive line
(`docs/img/osd_stage2/ut1_reboot_cdhdd.png`); the launcher booted 9.2.2 from SCSI 0 as before. Cost: ~4.6 s more
start-up after the menu pick.

Also verified on **MiSTer2** (the board of the first report, 2026-12-14 10:42, after its stage 2 install): menu pick ->
maxcpus=1 boot, `MiSTer_MacG3` started at 8.0 s with the three mounted slot images open (`macos86_scsi.img`,
`MacOSPuma2.img`, `OS10.1_Developer_Tools.iso`; the floppy slot `MacG3.s3` is empty, so its line rightly shows no
disk); launcher booted OS X from IDE 0 with the saved `MacG3.CFG` 0x1550.

### UT-2 — Launcher "shutdown" cannot shut Mac OS 9.2.2 down (seen while checking UT-1)

- **Date:** 2026-12-12 14:13 (found by Claude, not by the user's hand-testing)
- **Board / OS:** MiSTer1, Mac OS 9.2.2 (kit, session up ~88 min, at the Finder as far as known)
- **Steps:** `sh /media/fat/macg3/main/macg3_launch.sh shutdown` over ssh (run_main.sh TERM trap: mouse wiggle, ADB
  power key, Return; then wait for Cuda POWER_DOWN).
- **Expected:** Mac OS Shut Down dialog, Return = Shut Down, power off, `shutdown: guest Shut Down`.
- **Actual:** session log: `5346s shutdown: OS 922 guest, mouse wiggle, ADB power key + Return`, then
  `5528s shutdown failed: powerwatch exit 0 after 182s, g3core stop (unclean)`. The core was stopped hard; the next
  9.2.2 boot will see an unclean disk (Disk First Aid).
- **Severity:** wrong behaviour (same path as the OSD **Power key** and as stopping the session before another core
  loads, so an unclean 9.2.2 disk is likely whenever it misfires).
- **Status:** closed 2026-12-19, not reproduced: four clean 9.2.2 Shut Downs from the launcher on MiSTer1 (launcher-fixes session, osd_menu.md §7.5). Was: new, needs-info (screen not seen: dialog may have not appeared, or appeared and Return went
  elsewhere, e.g. a Finder window or a CD window had the keys — `docs/speedometer.md` notes the 9.2.2 CD window
  taking keys). A user test of OSD **Power key** on 9.2.2 would tell.
- **Area guess:** OSD/launcher + input (ADB power key / Return timing): `run_main.sh` TERM trap and
  `macg3_launch.sh shutdown`/`power`; 9.2.2-specific (OSD follow-ups showed clean Shut Downs on 8.6 and OS X).
- **2026-12-18 (launcher fixes session):** not reproduced: 9.2.2 (`macos922_osd.img`) Shut Downs through run_main.sh
  on MiSTer1 were clean four times (26, 25, 47, 42 s; `launcher_fixes_test.sh`), each a minute or two after the
  Finder. The failing case was a session up ~88 min; a long-idle 9.2.2 (screen saver, sleep?) is the next thing to
  try. No change made.


### UT-3 — MiSTer2 reboot loop: 8.6 disk on IDE 0 boots as OS X, restarts forever

- **Date:** 2026-12-12 ~14:16–14:30 (user report via the coordinator session; diagnosis by the coordinator, read-only,
  plus a check here)
- **Board / OS:** MiSTer2, Mac OS 8.6 images
- **User report:** "MiSTer2 is in a reboot loop — the Mac starts and reboots after the happy Mac".
- **Steps:** OSD Disks page: mount an 8.6 image on the **IDE 0** line (three tries: `macos86_full.img`,
  `macos86_full_speedo.img`, `macos86_hires.img`); CD `puma101.iso` on the CD-ROM line (SCSI ID 3); System page
  Mac OS = Auto; start Mac OS.
- **Expected:** Mac OS 8.6 boots, or the launcher says the disk/OS choice can't boot and stops.
- **Actual:** OF `0 bootr` (OS X path, `nvram_osx.bin`), OF prints "no bootable HFS partition" repeatedly, Cuda
  RESTART_SYSTEM ~23 s after `0 bootr`, run_main.sh boots again every ~32 s; `MAXBOOTS=1000`, so it never stops.
- **Severity:** **crash/hang** (endless loop), high: easy to reach from the OSD.
- **Status:** fixed (loop stop + disk check, 2026-12-18/19) and **8/9 on IDE 0 supported since 2026-12-21** for disks
  with an ATA driver partition (see the last two parts below). Was: confirmed (logs); `docs/osd_menu.md` §1 then said
  "A Mac OS 8/9 disk on IDE 0 is not supported by the launcher", and nothing in the OSD or launcher stopped it.

**Evidence (MiSTer2 `/media/fat/macg3/main/logs/session_20261212_141619/142359/142728.log`, tty.N.log, dmesg):**
- Each session: `export OS='osx'`, `core MacG3 seam 0x0003000C OS osx`, `g3disk: .../macos86_*.img on IDE0,
  .../puma101.iso on CD-ROM ID 3`, `boot 1: OF ok ... (NVRAM nvram_osx.bin, RAM 256 MB, boot hard disk, CD-ROM on
  scsi)`, `0 bootr sent`, then `boot 2` ~29 s later, and so on.
- `config/MacG3.CFG` = `50 00 ...` -> bits [10:9] = 0 = **Mac OS Auto** (bit 4 Monitor, bit 6 RAM 256 MB). The
  coordinator's note said "System page set to OS X"; it is Auto. Auto picks the OS from the slot mounted last:
  `MacG3.s1` (IDE 0) written 14:27:15, `MacG3.s0` (SCSI 0, `macos86_scsi.img`) 12:43 -> IDE 0 -> OS X.
- The CD on SCSI ID 3 means the OS X CD boot path is off too (needs `CDBUS=ide1`), so nothing bootable for `0 bootr`.

**Launcher bugs (coordinator):**
1. No check that the disk matches the OS choice (e.g. look for an Apple_HFS partition with BootX /
   `System/Library/CoreServices` before `0 bootr`, or a blessed 8/9 System Folder before `bye`). With Auto, it could
   pick 8/9 when the IDE 0 disk has no OS X, or boot the 8.6 image from IDE 0 via the ROM if that works.
2. No limit on restarts in a row: a boot that fails at once loops forever with `MAXBOOTS=1000`. Should stop after ~3
   restarts within ~60 s each and say why (OSD/screen message, launcher log).
- UX side: the Disks page lets a Mac OS 8/9 image go on IDE 0 with no hint. Maybe say "IDE 0: Mac OS X" in the label.

**Area:** OSD/launcher: `macg3_launch.sh` (OS = Auto choice, disk check), `run_main.sh` (restart loop, MAXBOOTS),
CONF_STR labels in `fpga/MacG3.sv:56-60`. One fix session (both launcher bugs together).

**OSD stage 2 (2026-12-14) covers the UX side only:** drive headers `SCSI 0 (Mac OS 8 / 9)` and `IDE 0 (Mac OS X)`
on the CD & HDD page, and the main page's `Mac OS:` line says what Auto will boot and from where (e.g.
`Mac OS 8/9 on SCSI 0 (Auto)`, MiSTer1 2026-12-14), so a Mac OS 8/9 image on IDE 0 now shows as `Mac OS X on IDE 0`
before the boot. Launcher bugs 1 (no disk/OS check) and 2 (endless restarts, `MAXBOOTS=1000`) are **still open**:
the launcher and `run_main.sh` were not changed for them. Status stays confirmed.

**Launcher fix (2026-12-18, branch `claude/launcher-fixes`, not installed yet; `docs/osd_menu.md` §2 "Disk check",
§7.5):**
1. Disk check: `g3ossniff.py` reads each mounted hard disk's blessed folder (HFS+ `CoreServices` = OS X, another =
   8/9). Mac OS Auto leaves out a disk on the wrong bus (8/9 on IDE 0, X on SCSI 0) or with no system; nothing left,
   or a forced OS with the other OS's disk: no boot, reason in `logs/launch.log` and `macg3_launch.sh status`. The
   UT-3 setup (8.6 on IDE 0 alone, Auto) now does not boot at all; with an 8/9 disk on SCSI 0 too, that one boots.
2. Boot loop stop in `run_main.sh`: 3 guest Restarts in a row, each < 60 s after its boot's start, end the session
   as a Shut Down (core #1 stopped, HDMI blank, `boot loop:` line in progress.txt).
- Checked on MiSTer1 (9.2.2 image on IDE 0: refused with Auto and with X; forced loop via OF `reset-all`: stopped
  after 3 restarts in 27 s). Found on the way: 9.2.2 on IDE 0 booted as OS X does **not** loop (OF boots its Mac OS
  ROM file). Not rerun: the original 8.6-on-IDE 0 loop on MiSTer2 (board busy).
- Still open: no OSD message (the launcher cannot write to the OSD; needs a MiSTer_MacG3 change), and the OSD's
  `Mac OS:` line does not sniff, so with Auto it can name a disk the launcher then leaves out.
  (Both done 2026-12-21 in MiSTer_MacG3 patch 0006, see the end of this entry.)
- **Status:** fixed; installed on both boards 2026-12-19 (MiSTer2 08:58), merged in main 6d758fb, in release d9efac7 (osd_menu.md §7.5).

**Mac OS 8/9 from IDE 0 (2026-12-21, main 219bbc2, installed on both boards; `docs/osd_menu.md` §1, §7.8):** the
original request ("Mac OS 8.6 boots") now works for the right kind of disk.
- Why it could not boot before: the launcher sent every IDE 0 disk down the OS X path (OF `0 bootr`; 8.6 has no
  Mac OS ROM file, so OF cannot start it), and `run_main.sh` served 8/9 disks only as SCSI 0. The core was never the
  blocker: through `bye` the Mac ROM boots an ATA disk itself.
- What the ROM needs: the disk's own ATA driver partition (`Apple_Driver_ATA`, as on a disk initialised by Drive
  Setup on an ATA Mac). `macos86_full.img` (one of the UT-3 images) has it; the kit `macos86_scsi.img` has only the
  SCSI driver (`Apple_Driver43`), and on IDE 0 the ROM reads one sector and shows the flashing "?" disk.
- Change: `run_main.sh HDBUS=ide0` (g3disk serves the disk as the ATA drive on IDE0; with a disc in the drive the
  startup device is the ATA disk), `g3ossniff.py --ata` (driver present: yes / no), `macg3_launch.sh` boots an 8/9
  disk on IDE 0 with Mac OS Auto or 8 / 9 when it has the driver, and refuses it otherwise ("is Mac OS 8/9 with no
  ATA driver ... put it on SCSI 0"). Both disks mounted: the one mounted last (Auto); Mac OS 8 / 9 takes SCSI 0 first.
  Mac OS X on IDE 0 unchanged.
- Checked on MiSTer2 (core `47b41a0f`): copy of `macos86_full.img` alone on IDE 0 -> 8.6 desktop (user saw it),
  clean Shut Down 21 s; launcher decision test `launcher_fixes_test.sh ide89` 9/9 PASS; real launcher boot from
  IDE 0 with a CD in the drive: Finder 74 s, clean Shut Down 21 s, AXI 0. Kit smokes after the install: MiSTer1 9.2.2
  (SCSI 0) Finder 95 s, MiSTer2 OS X (IDE 0), both clean.
- So the UT-3 setup itself (8.6 `macos86_full.img` on IDE 0, Mac OS Auto) now boots Mac OS 8.6. `macos86_scsi.img`
  on IDE 0 is refused with the reason (put it on SCSI 0).
- OSD side (2026-12-21, branch claude/osd-followups-2-c7cf6d, MiSTer_MacG3 patch 0006, tested on MiSTer2 from a
  private folder, **not installed** on the kit yet; `docs/osd_menu.md` §7.9): IDE 0 header `IDE 0   (X, 8/9 ATA
  driver)`; the `Mac OS:` line runs the launcher's disk check (C++ port of `g3ossniff.py`) and agreed with the
  launcher in 15 / 15 cases; a refused boot shows an OSD message `No boot` with the reason and ` ! Mac OS was not
  started` on the main page until the next boot.

### UT-4 — How to unmount ("unselect") a disk is not documented

- **Date:** 2026-12-12 (user question "How do you unselect a disk?", relayed by the coordinator session)
- **Board / OS:** both (OSD, any OS)
- **Steps:** OSD Disks page, want to empty a slot (e.g. take an 8.6 image off IDE 0, see UT-3).
- **Expected:** docs (osd_menu.md / release README) say how.
- **Actual:** not documented. The way: open the slot's file browser and press **Backspace** (with no filter typed),
  or on a gamepad hold B + A. Main_MiSTer `menu.cpp:2769` sets `SCANO_UMOUNT` for MacG3 `S` slots;
  `menu.cpp:6348` ejects on `KEY_BACKSPACE` when the filter is empty; the browser's scrolling help shows the stock
  eject hint (`HELPTEXT_EJECT`, `menu.cpp:6332`), easy to miss.
- **Covered by OSD stage 2 (2026-12-14):** the CD & HDD page has the line `Eject: Enter then Backspace`
  (seen on MiSTer1 2026-12-14, `docs/img/osd_stage2/ut1_reboot_cdhdd.png`), and `docs/osd_menu.md` §1 documents it.
  An empty slot shows `* no disk *`. Status: fixed (docs + OSD hint); the release README gets the same line.
- **Severity:** cosmetic (docs).
- **Status:** fixed (docs). Tried 2026-12-21 on MiSTer2 (core `47b41a0f`): Enter then Backspace on IDE 0, CD-ROM,
  floppy and SCSI 0 each gave `* no disk *` and rewrote `config/MacG3.sN` at once (first byte NUL). Written up in
  `docs/osd_menu.md` §1 "Mounting and unmounting disks" and the release README draft (`docs/release_repo.md` §6).
  Config files and board restored, MiSTer2 left at Menu.
- **Note:** an empty slot is also how to steer Mac OS = Auto (UT-3): the stored name is cleared
  (`config/MacG3.sN`), so the launcher should then ignore that slot. Worth one line in the docs next to the Auto rule.
- **Area:** OSD/docs: add the hint to the Disks section of `docs/osd_menu.md` (§1) and to the release README.
  Could ride along with the UT-1 or UT-3 fix session.

### UT-5 — Mac OS 8.6: TCP/IP shows no Ethernet, only "AppleTalk (MacIP)"

- **Date:** 2026-12-12 ~17:00
- **Board / OS:** MiSTer2, Mac OS 8.6, disk `macos86_full_speedo.img` on SCSI 0 (session 16:46:55, Finder at 63 s)
- **Steps:** Control Panels -> TCP/IP -> "Connect via" pop-up (user followed a standard 8.6 DHCP how-to: Connect via
  Ethernet, Configure Using DHCP Server).
- **Expected:** "Ethernet" (built-in) in Connect via, DHCP lease from the router (as 9.2.2 and OS X get).
- **Actual:** only "AppleTalk (MacIP)" offered; no Ethernet.
- **Severity:** wrong behaviour (no networking on 8.6).
- **Status:** works on kit core 8646d031 (re-test 2026-12-19 below: lease + 22/23 md5-checked 10 MB transfers); changed 2026-12-13 (port now present after the user added extensions; no DHCP lease). Partly known: 8.6 networking was never tested. Every 8.6 run so far logged
  "8.6 sends no frames (OT not on Ethernet)" (`docs/phase2.md:649,653`, `docs/boards.md:552`,
  `docs/coordinator_handover.md:110`), read then as a setting, not a missing port.

**Evidence (MiSTer2, read-only, ~17:00):**
- Session log: `net: macg3_net bridging the BMac to eth0 (eth0 link up <-> guest 00:05:02:2b:47:6c)`, OS path 8/9
  (`bye`), `nvram_macos86_full_speedo.bin`.
- `net.log` at 780 s: `tx 0 (err 0, core drop 0) rx 0 (filtered 9338, ...)`: the guest never sent a frame and
  never took one in, so Open Transport has no Ethernet port open. Hardware/bridge path works for 9.2.2 (MiSTer1 DHCP +
  ping, 2026-12-02) and OS X 10.1 (lease, ping) on the same core and daemon.
- The 8.6 "full" disk was installed under QEMU mac99 (`docs/disk_86_full.md`): the Recommended install chose the
  iMac-flavoured set for that host. Open Transport (AppleTalk, TCP/IP, Remote Access, Modem) is installed; whether the
  Beige G3 built-in Ethernet pieces are there (OT's "Apple Enet" DLPI extension / the BMac ndrv match) was not checked.
  Not checked yet: the kit 8.6 disk `macos86_scsi.img`.
- **User, ~17:10:** the AppleTalk control panel's "Connect via" has no Ethernet either. So Open Transport has no
  Ethernet port at all (not a TCP/IP setting): either the driver is missing or it didn't match the hardware.

**Area guess:** network, two candidates:
1. Guest software (more likely): 8.6 disk lacks the Ethernet driver set for the Beige G3 BMac (mac99 install), so
   OT lists no Ethernet port. Check: list the disk's Extensions folder (e.g. "Apple Enet", "Apple Enet DLPI Support",
   "EtherTalk Phase 2"), compare with 9.2.2's; fix by installing the Ethernet pieces (Mac OS 8.6 installer "Custom"
   -> Open Transport / Network Software for the Beige G3) on a copy, or copying them from the 8.6 CD.
2. Device tree / BMac model: 8.6's driver matches the `bmac` node differently from 9.2.2 (`name`/`compatible`
   `bmac+`, the ROM's `driver,AAPL,MacOS,PowerPC` ndrv), so no port is registered. Files: OF device tree setup and
   BMac RTL (`rtl/` bmac, `sw/g3cpu` OF/NVRAM), `docs/phase2.md` BMac sections.
One fix session: check 1 first (cheap, disk copy + QEMU or board), then 2 if the drivers are present.

**Update 2026-12-13 (user + MiSTer2 screenshots `20261213_131524`, `20261213_131817`, session 12:27:47, disk
`macos86_full_speedo.img`, CD `Mac-OS-8.6-apm.iso` on SCSI ID 3):**
- User says the right extensions are installed. Screenshot 13:18 (Extensions folder, 145 items): `Apple Enet`
  (Apr 1 1999), `Apple Built-In Ethernet` (1996), `EtherTalk Phase 2`, `Apple Ethernet CS/CS II/LC/NB`; `Apple CD/DVD
  Driver` dated today 1:12 pm (user has been adding pieces from the 8.6 CD).
- Screenshot 13:15: TCP/IP **Connect via: Ethernet** now offered, Configure: Using DHCP Server, all fields still
  `<will be supplied by server>` -> the port exists now, but **no DHCP lease**.
- `net.log`: tx 0 / rx 0 up to 2,880 s; at 2,940 s (~13:16, right after selecting Ethernet) **tx 20**, then tx stays
  20 (3,000 / 3,060 / 3,120 s); rx to the guest climbs 573 -> 1,138 -> 1,823 -> 2,336 (broadcast/multicast passed in).
- 30 s raw sniff on eth0 at ~13:20 (python AF_PACKET, read-only): **no frame from the guest MAC, no DHCP frames at
  all**. So 8.6 sent one burst of 20 frames (likely DHCP DISCOVER retries + AARP) and went quiet; whether the router
  answered that burst is unknown (before the sniff).
- So the problem moved: was "no Ethernet port" (missing driver, now fixed in the guest by the user), now "port up,
  no lease, guest stops sending". 9.2.2 and OS X get leases on the same core and daemon.

**Area guess now:** network: BMac receive path for unicast/broadcast DHCP OFFER to 8.6 (`macg3_net` filter, BMac RX
in RTL, 8.6's `Apple Enet` driver using the BMac differently from 9.2.2's, e.g. hash filter / promiscuous bits /
RX DMA ring), or the guest TX path wedging after 20 frames (TX DBDMA ring not reclaimed). Next check: sniff while
the user re-triggers DHCP (TCP/IP close + Save, or open a browser) to see DISCOVER and OFFER on the wire, plus BMac
register dump (`g3core` seam) to see the RX filter state.
- **Capture 13:21:45–13:23:45 (2 min, user asked to re-trigger DHCP in that window):** **0 frames** from the
  guest MAC and 0 DHCP frames on eth0; `macg3_net` tx stayed at **20** (3,180 -> 3,300 s) while rx to the guest kept
  climbing (2,811 -> 3,776). **User confirmed they re-triggered DHCP in that window** -> 8.6's TX path is stuck
  after the first 20 frames. RX is alive (frames keep reaching the guest).

**Area (narrowed):** network, BMac transmit under 8.6's `Apple Enet` driver. `rtl/bmac.v` was modelled on the
9.2.2/OS X driver (`BMacEnet`): tx = DBDMA ch 2 (+0x8200) into 2 host slots, `tx_ready` low (channel stalls) while
both slots wait for `macg3_net`; device status S5 gates BMacEnet's descriptors; `TxFrameSent` set `TXDONE_CLKS`
after each frame after the descriptor's trailing `LOAD_QUAD` of STAT. 8.6's older driver likely uses a different
tx program (another wait/branch bit, a different STAT/interrupt bit such as a tx-complete or collision status, or
no trailing STAT read), so after a ring's worth of frames (~20) it waits for a completion the model never gives.
Fix session: trace 8.6's tx DBDMA program and BMac register accesses (sim or board cardlog-style trace of
+0x11000 / +0x8200, `docs/phase2.md` §12–13), compare with BMacEnet's, and complete the missing status/interrupt.
Files: `rtl/bmac.v`, `rtl/dbdma.v`, `sw/g3cpu` `macg3_net` / seam `G3NET_*`. One fix session.

**Re-test 2026-12-19 (session ut5, MiSTer2, kit core `8646d031` = main 876b0a5 with the PIC DMA / VIA IFR / MESH
int_stat race fixes, jitrom `895b2ae2`, macg3_net `b301dd39`): 8.6 networking works; no RTL change needed.**
Disk: a byte-identical copy of the user's `macos86_full_speedo.img` (md5 `5dab96c8…`) as `ut5_86.img.pristine`,
booted `RESTORE=cow` (writes to g3disk's RAM overlay; the user's image and NVRAM untouched), 256 MB, NET=1. Job
folder `/media/fat/macg3/ut5/` (run.sh, sniff.py eth0 sniffer, insp.sh, logs).
- **The "tx stuck at 20" was a misreading.** A sniff from boot shows the burst is AppleTalk Phase 2 only (10 AARP
  probes, 6 ZIP, 3 RTMP, 4 NBP, 23 frames by 83 s), after which AppleTalk is quiet with no router: normal. Open
  Transport's TCP/IP is load-on-demand, so opening TCP/IP or changing + saving it sends nothing (tried: 0 frames,
  the same as the 13:21 capture). Chooser > AppleShare then sent NBP lookups every 0.8 s: tx was never wedged.
- **DHCP lease as soon as a TCP client starts** (Browse the Internet -> IE 4.5): DISCOVER -> OFFER 3.5 s ->
  REQUEST -> ACK, 192.168.1.178, ARP, DNS, HTTP to Apple. So for the user: the port needs a TCP app (browser,
  Fetch...) to bring TCP/IP up; the panel alone shows `<will be supplied by server>` until then.
- 8.6's tx program (tx ring dump at the stop): one `OUTPUT_LAST` (no wait/interrupt bits) + `STOP` + `NOP`
  branch back, one frame at a time; INTDISABLE `FCFF` (FrameSent + TxUnderrun enabled), PIC mask2 `80000402` (BMac
  42 + rx DMA 33; tx DMA 32 masked): completion comes from STAT FrameSent via PIC 42, which the model gives.
- Transfers: ping from a LAN Mac 300 x 1472 B and 200 x 56 B, 0 % loss. IE downloaded `10MB.bin` from the tool
  server (~150 KB/s, to disk); 8.6 Web Sharing served it back to the Mac 23 times (230 MB guest tx, ~330-385 KB/s):
  **22/23 md5 OK** (`f1c9645d…` = source). The one failure (chain 1 pull 6) was a short read (7.1 of 10 MB in 98 s):
  the guest kept retransmitting full segments with TCP backoff (0.8 .. 20.8 s gaps) until the server gave up, so
  ACKs were lost somewhere; the board sniffer drops frames under load and the Mac can't capture (no bpf access), so
  the side is unknown. Chain 2 (10 pulls, stalldet 5 ms rx-stall poller + eth0 capture): 10/10 OK, 0 rx stalls,
  core drop 0, ring full 5 in the whole run. Clean Shut Down after 2,577 s: tx 179,256, rx 123,133, AXI errors 0.
- 9.2.2 / OS X: not re-run (no core, firmware or daemon change; OS X wget stress on 8646d031 in
  `docs/net_wget_stress.md`).
- **Status:** works on 8646d031. Open (minor): one stalled 8.6 HTTP serve in 23; re-test if it recurs with a
  capture taken off the board (e.g. a switch mirror or a Mac with tcpdump rights).

### UT-6 — Request: OSD in the Minimig layout

- **Date:** 2026-12-13
- **Board / OS:** both (OSD)
- **Request:** user sent seven Minimig OSD screenshots (main page with df0–df3 on top and `* no disk *`, CD32/CDTV
  start lines, Joystick Swap / User Port, sub-pages CD & HDD, System, Audio & Video; Load preset / Load configuration /
  Save configuration with configs named from their contents, e.g. `020/AGA/P/HD 2M+256M HRT` + `A1200.47.115.rom`,
  a Startup config, `< EMPTY >` slots; Reset) and asked for a MacG3 OSD written the same way.
- **Severity:** feature request (usability; also covers UT-1, UT-3 and UT-4 in the UI).
- **Status:** done: built as OSD stage 1 + 2 (core 2b948b7c, MiSTer_MacG3 1e1a00de), on both boards and in release f66628b (osd_menu.md §1, §7.4). Was: design written: `docs/osd_minimig_layout.md` (page mock-ups, config naming
  `<CPU>/<OS>/<boot drive> <RAM> <net>` + image name, what needs stock CONF_STR vs MiSTer_MacG3 code, order, open
  questions). Not built. User review 2026-12-13: all drives (floppy at the top) on the CD & HDD page, 8 config slots, no presets.
- **Build (2026-12-13/14, session osd-build `local_aa669261`, branch `claude/sad-brattain-bebb8f`, last 416d447):**
  stage 1 (CONF_STR regroup, UT-1 waitmount, `* no disk *`) OK'd by the user on MiSTer1; stage 2 (8 Load/Save
  configuration slots, Mac OS / ROM / JIT lines) tested on MiSTer1, two "Mac OS:" line bugs found and fixed. MiSTer1
  restored (md5s match, 9.2.2 Finder 130 s).
- **Installed on MiSTer1 (2026-12-14, 6eae244):** new OSD is MiSTer1's normal setup, user's `macos922.img` Finder
  95 s; old files backed up for rollback; MiSTer2 unchanged. UT-1 waitmount fix **not yet exercised** (no Linux
  reboot): check on the next Computer -> MacG3 pick after a power-up. Not merged or pushed.
- **Area:** OSD/launcher: `fpga/MacG3.sv` CONF_STR, `~/Development/Main_MiSTer_macg3` (`menu.cpp`,
  `support/macg3/macg3.cpp`), launcher for the PRAM reset bit. Two fix sessions: CONF_STR regroup (cheap, stock
  syntax), then MiSTer_MacG3 config slots/status line (bigger, user OK first).

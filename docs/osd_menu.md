# OSD menu and the menu-runnable core (2026-12-10)

Picking **Computer → MacG3** in the MiSTer OSD boots Mac OS, with no ssh. The disks, the Mac OS to start and the
machine options come from the core's OSD. This design follows the Minimig/BigMig cores: a menu with pages, plus a
core-specific Main_MiSTer that starts and stops the CPU on core #1. (HANDOFF §6.01 items 2 and 3.)

## 1. The menu

The Minimig-style layout (UT-6, design in `docs/osd_minimig_layout.md`, 2026-12-13). Stage 1 (stock CONF_STR
syntax) was OK'd by the user on MiSTer1; stage 2 adds the lines MiSTer_MacG3 fills in and the config pages:

```
MacG3
 Mac OS: 8 / 9 on SCSI 0 (Auto)                                         stage 2: what will boot
 Power key
 Restart Mac

 CD & HDD                   >      Floppy (1.44 MB / 720 KB)            header line (text)
                                      * no disk *                       slot 3, raw 1.44 MB / 720 KB
                                   SCSI 0  (Mac OS 8 / 9)
                                      macos922.img                      slot 0, hard disk, SCSI ID 0
                                   IDE 0   (X, 8/9 ATA driver)
                                      MacOSPuma2.img                    slot 1, hard disk, ATA IDE0
                                   CD-ROM
                                      puma101.iso                       slot 2
                                   CD-ROM bus  SCSI ID 3 / IDE1 (ATAPI)
                                   Boot from   Hard disk / CD-ROM
                                   Eject: Enter then Backspace
 System                     >      Mac OS        Auto / 8 / 9 / X
                                   CPU           Auto / G3 (750) / G4 (7400)
                                   RAM           128 MB / 256 MB / 64 MB

                                   ROM: beige.rom (xxxxxxxx)            stage 2: info, md5 prefix
                                   PRAM / NVRAM  Keep / Reset at boot

                                   Ethernet      eth0 / eth1 / tun / Off
                                   Start at load Yes / No
                                   JIT: jitrom.bin (6586c653)           stage 2: info, md5 prefix
                                   (Applies at the next boot)
 Video & Sound              >      Monitor  13in RGB 640x480 / MultiScan 17in / MultiScan 21in / VGA-SVGA
                                   (Monitor applies at restart)

 Load configuration                (stage 2, page below)
 Save configuration                (stage 2, page below)

 Reset settings
```

- The drives: each one is a text line with its name and which Mac OS belongs on it (UT-3), then the slot line with only the file name, indented. Under MiSTer_MacG3 an empty slot reads
  `* no disk *` (before: `-`). Under the stock Main the slot line shows the stock text (`SCSI 0: *.IMG`).
  IDE 0 reads `IDE 0   (X / 8/9 ATA drv)` (patch 0008, 2026-12-23; `IDE 0   (X, 8/9 ATA driver)` with 0006, §7.9):
  Mac OS X, or a Mac OS 8/9 disk with an ATA driver partition. Cores after `47b41a0f` carry this text in CONF_STR;
  kit cores up to `47b41a0f` carry the old `IDE 0   (Mac OS X)`, which MiSTer_MacG3 rewrites. No comma in CONF_STR
  text: Main_MiSTer's `substrcpy()` splits fields on every `,` (§7.11).
- Eject (UT-4): Enter on a drive opens the file browser; Backspace there ejects the disk (stock Main_MiSTer).
  See "Mounting and unmounting disks" below.
- **PRAM / NVRAM = Reset at boot** (bit 15, new): at the next boot the launcher sets aside `pram.bin` (Cuda PRAM +
  clock) and the image's `nvram_<image>.bin` (Mac OS settings in xPRAM, OF settings) as `*.reset-bak`, so the Mac
  boots from blank PRAM and the NVRAM template, as Cmd-Opt-P-R on a real Mac. It is one-shot: the launcher leaves
  `state/pram_reset.done`, and MiSTer_MacG3 then sets the option back to Keep, in the OSD and in the saved
  `config/MacG3.CFG` (only that bit), within a second. Undo: rename the `*.reset-bak` files back with Mac OS off.
- **Reset settings** (R[20], new): opens Main_MiSTer's own "Reset settings?" page (yes = all options to their
  defaults and saved; the disks stay mounted). Same as System page (Main_MiSTer's, right arrow) → Reset settings.
  Does nothing under the stock Main.
- **Mac OS:** line (stage 2): what the launcher would boot now, by the launcher's own rule (`macg3_launch.sh`
  mkenv, §2 disk check), since 2026-12-21 (patch 0006, §7.9) with the same disk check: MiSTer_MacG3 has
  `g3ossniff.py` in C++ (partition map, HFS / HFS+ blessed folder, `Apple_Driver_ATA`; a few KB read, cached per
  image by path, mtime and size, so a page draw costs a `stat()` per disk) and reads the slot files
  (`config/MacG3.s0`/`s1`) as the launcher does. Lines: `Mac OS 8/9 on SCSI 0 (Auto)`, `Mac OS 8/9 on IDE 0`,
  `Mac OS X on IDE 0 (Auto)` ("(Auto)" when Mac OS = Auto), "from CD-ROM" when Boot from = CD-ROM. A disk the
  launcher leaves out is left out here too; when nothing can boot: `No boot: SCSI 0 is Mac OS X`, `No boot: SCSI 0
  no system`, `No boot: IDE 0 no system`, `No boot: IDE 0 8/9, no ATA`, `No boot: IDE 0 is 8/9` (Mac OS = X),
  `No boot: no 8/9 disk`, `No boot: no bootable disk`; with no disk: `Mac OS 8/9? SCSI 0 empty`,
  `Mac OS X? IDE 0 is empty`, `Mac OS: none, no hard disk`; `Mac OS X? no CD-ROM`. Before 2026-12-21 it went by
  slot order only, so an 8.6 disk on IDE 0 (UT-3) read "X on IDE 0".
- **Refused boot** (patch 0006): when the launcher refuses a boot (its reason in `state/last_error`), MiSTer_MacG3
  shows it: after `start` (core load), Power key, Restart Mac or Load configuration it watches `state/last_error`
  for 90 s (the launcher may wait up to 60 s for the Linux clock first); a new one is shown as an OSD message titled
  `No boot` for 10 s, once the OSD is free (the reason without the date, cause and ", not booting"; the `(...)`
  explanations dropped from the end until it fits 7 lines of 28). The main page shows ` ! Mac OS was not started`
  on the blank line under Restart Mac while `state/last_error` exists (the launcher deletes it at the next boot). Tested
  for all four triggers (§7.9). "New" means `last_error` changed since the watch started (there now and not before,
  or another inode, size, mtime or ctime: patch 0007), not a time compare, so a clock step does not hide it.
  Pictures `docs/img/osd_followups2/`.
- **ROM / JIT** lines (stage 2): `../p1/beige.rom` and `jitrom.bin` next to MiSTer_MacG3, with the first 8 hex digits of
  their md5 (as the kit names files), or "missing". The md5 is cached until the file changes.
- The three info lines are CONF_STR text lines (`-,Mac OS:;`, `P2-,ROM:;`, `P2-,JIT:;`) that MiSTer_MacG3 fills in;
  under the stock Main they show only the label.

### Mounting and unmounting disks

Open **CD & HDD** (OSD → CD & HDD). Each drive is a header line and, under it, the image's file name:
`Floppy`, `SCSI 0` (Mac OS 8 / 9), `IDE 0` (Mac OS X, or 8 / 9 with an ATA-driver disk), `CD-ROM`.

- **Mount / change:** move to the file line, press **Enter**, pick an image in the file browser (Enter on a folder
  opens it; type letters to filter), Enter on the image.
- **Unmount (eject):** move to the file line, press **Enter** (the file browser opens), then **Backspace** with
  nothing typed in the filter (gamepad: hold B + A). "Unmounting the image" shows for a second, the browser closes
  and the line reads `* no disk *`. The page's last text line, `Eject: Enter then Backspace`, is the reminder.
- **What is stored:** every mount or unmount rewrites that slot's file `config/MacG3.s0` (SCSI 0), `.s1` (IDE 0),
  `.s2` (CD-ROM), `.s3` (floppy), so an empty slot stays empty after the next core load; nothing else to save.
  An emptied file starts with a NUL byte (old text may follow it: the launcher reads only the first line).
- Changing a disk applies at the next boot (Restart Mac). Take the disk off IDE 0 if you want **Mac OS = Auto**
  to pick the SCSI 0 disk (an empty slot is ignored by the launcher's Auto rule, §2).
- A launcher session already running keeps the disks it started with.

Checked on MiSTer2, 2026-12-21 (MiSTer_MacG3 `main/` build, core `47b41a0f`): IDE 0, CD-ROM, floppy and SCSI 0 each
ejected with Enter, Backspace; each line then read `* no disk *`, and its `MacG3.sN` was rewritten at once (first
byte NUL). Pictures: `docs/img/osd_ut4/`.

**Load / Save configuration** (stage 2, R[21] / R[22], as Minimig's Load config / Save config pages):

```
 Load config                            Save config: same page; an < EMPTY > slot can be picked
 Startup config:
  7400/8-9/SCSI 128M eth0               <- selected: its boot image on the second line
  macos922.img
 Other configs:
  750/X/IDE 256M eth0
  750/X/CD 256M eth0
  < EMPTY >                             (x5)
 Load restarts the Mac
            back
```

- 8 slots: **Startup config** = what Main_MiSTer loads at core load: `config/MacG3.CFG` (options) +
  `config/MacG3.s0-s3` (disks). Saving to it = System → Save settings (the disks are already in `.sN`, written at
  every mount; they are not rewritten, so the "mounted last" order of SCSI 0 / IDE 0 stays as it is). Others:
  `config/MacG3_cfg1.bin` … `MacG3_cfg7.bin`: magic `CMG3`, status[127:0] (16 bytes), the Mac OS that Auto resolved
  to at save time, then the four slot paths (1024 bytes each, as `.sN`); 4,128 bytes.
- Name = `<CPU>/<Mac OS>/<boot drive> <RAM> <net>` from the saved options, Auto shown resolved (CPU Auto: 750 for
  X, 7400 for 8 / 9; Mac OS 8-9 / X / -; boot drive SCSI / IDE / CD); second line = the boot image's file name or
  `* no disk *`. Names are made from the contents each time, nothing typed.
- **Load** = as Minimig's (which resets the Amiga): `macg3_launch.sh stop` (a running Mac OS is cut off as by
  Restart Mac: shut it down first if it matters), the options set, the four disks mounted (and their `.sN` written,
  as an OSD mount), then `macg3_launch.sh power` boots Mac OS. When the config had both hard disks and Auto, the
  `.sN` times are set so the launcher boots the same disk as when it was saved. Loading the Startup config sets its
  options and boots; its disks are the ones mounted.
- No presets (user review 2026-12-13). MGL files stay as named setups outside the OSD.

**Board test, MiSTer1 2026-12-14** (core `2b948b7c`, MiSTer_MacG3 `1e1a00de`, test folder `macg3/osd6`, 9.2.2 test
copy; everything restored after, md5s equal, kit 9.2.2 Finder 130 s). Save to slot 1 → `MacG3_cfg1.bin` 4,128 B;
RAM 256 MB + Save Startup → `MacG3.CFG` 0x40; Load slot 1 → launcher stop, options back to 0x0, disks remounted, s1
time set back, Mac OS booted (Finder 102 s); eject IDE 0 → `* no disk *`; Mac OS = X with IDE 0 empty →
`Mac OS X? IDE 0 is empty`. Two bugs found and fixed on the way: the Mac OS line ran past 28 characters ("(Au"), and
it read status[31:0] with one `user_io_status_get("[31:0]")`, which only reads a 16-bit window (bytes 0 and 3), so
Mac OS = X/8-9 was ignored. Pictures: `docs/img/osd_stage2/` (main, load, system, cdhdd, eject, warn).

**OSD pictures without a camera.** The MiSTer `screenshot` command saves the scaler's frame only (no OSD). The
OSD's text is in MiSTer_MacG3's `osdbuf` (32 lines × 256 columns, one byte = 8 vertical pixels) as last sent to the
FPGA: `sw/g3cpu/tools/osdshot/osddump.py` reads it from `/proc/<pid>/mem` (addresses from `nm MiSTer.elf`:
`_ZL6osdbuf`, `_ZL8osd_size`; the binary is not PIE, so they are fixed per build: check them after each rebuild)
and `osdrender.py out.bin out.png` draws it on the Mac (Pillow). Drive the OSD with `osdkey.py`.
- Bit 13 (Ethernet On/Off before 2026-12-10) stays unused: old saved configs may still have it set.

Main_MiSTer's own System page has **Save settings**. It keeps the options in `config/MacG3.CFG`. Disks are kept
anyway, one file per slot (`config/MacG3.s0`–`s3`, written at every mount, an MGL mount too). Main_MiSTer mounts
them again at every core load.

| Status bit | Item | Read by |
|---|---|---|
| [4:3] | Monitor | RTL (`mon_sel`), at the next guest restart |
| [5] | Boot from CD-ROM | run_main.sh (`osd()`): C key held (8/9) or OF boot-device (X) |
| [7:6] | RAM 128/256/64 MB | run_main.sh `--ram-size` |
| [8] | CD-ROM on IDE1 (ATAPI) | RTL (`cd_atapi`) + run_main.sh |
| [10:9] | Mac OS Auto / 8-9 / X | macg3_launch.sh |
| [12:11] | CPU Auto / 750 / 7400 | macg3_launch.sh → run_main.sh `PVR` (g3core `--pvr`) |
| [19:18] | Ethernet eth0 / eth1 / tun / Off | macg3_launch.sh → run_main.sh `NETIF` (`eth0`, `eth1`, `tap0`) or `NET=0`; MiSTer_MacG3 skips eth1 / tun in the OSD when the board has no second NIC / no `/dev/net/tun` |
| [14] | Start at load: No | macg3_launch.sh `start` |
| [15] | PRAM / NVRAM: Reset at boot (one-shot) | macg3_launch.sh (sets `pram.bin`, `nvram_<image>.bin` aside); MiSTer_MacG3 clears it after |
| R[16] | Power key (closes the OSD, so the Mac's Shut Down dialog shows) | MiSTer_MacG3 → `macg3_launch.sh power` |
| R[17] | Restart Mac | MiSTer_MacG3 → `macg3_launch.sh restart` |
| R[20] | Reset settings | MiSTer_MacG3 → Main_MiSTer's "Reset settings?" page |

The seam OSD register (LW `0xFF200094`) mirrors status[31:0]; seam VERSION is `0x0003000C` (v3.12) from this core.

**Removed:** the "CPU runs on HPS core #1" and "Console: /dev/ttyS1" info lines, the hint lines, Video
(Rage Pro / Debug strip / Test bars) and its RTL, and "Reset chipset" (T/R[0]). The OSD reset, Main_MiSTer's core
reset and the USER button no longer reset the chipset: doing that under a running core #1 only crashes the guest,
and it resets the seam's AXI slave while core #1 may be using it. The chipset is reset by a core load, or by run_main.sh at each boot (seam CTRL bit 0).

**Ethernet** (as Minimig's A2065 menu in Main_MiSTer): **eth0** = the MiSTer's own NIC, shared through a raw packet
socket (the guest is on the LAN with its own MAC; it cannot reach the MiSTer itself). **eth1** = a second (USB) NIC,
brought up by macg3_net if it is down; offered only when `/sys/class/net/eth1` exists. **tun** = a tap device `tap0`
created by macg3_net while Mac OS runs: a link between the Mac and the MiSTer only; giving `tap0` an address, NAT
or DHCP is up to the host (as for Minimig's tap0), e.g. `ip addr add 10.0.3.1/24 dev tap0`. **Off** = no cable. A
saved choice that is no longer possible (USB NIC unplugged) boots with Off.
**Guest MAC** (as Minimig, which uses Commodore's OUI): Apple's OUI `00:05:02` + the last three bytes of the selected
interface's MAC, e.g. eth0 `aa:4b:55:2b:47:6c` → `00:05:02:2b:47:6c`. `tap0` is given the MAC `02:00:00` + eth0's
last three bytes when it is created, so the guest's MAC is the same from run to run (before 2026-12-10:
`02:47:33` + eth0's last three bytes).

**Mac OS = Auto**: SCSI 0 mounted → Mac OS 8/9 (OF `bye`; the ROM boots the SCSI disk). IDE 0 mounted → Mac OS X
(OF `0 bootr` with `nvram_osx.bin`, boot-device `ide0/disk@0:3`). Both mounted → the one mounted last (Main_MiSTer
rewrites `config/MacG3.sN` at each mount, from the OSD or an MGL, so an MGL that mounts one disk picks its OS). **CPU = Auto**: run_main.sh's default
(OS X a G3 750, 8/9 a G4 7400). **Mac OS 8/9 on IDE 0** (2026-12-21): a Mac OS 8/9 disk on IDE 0 boots through
the ROM (OF `bye`, run_main.sh `HDBUS=ide0`: g3disk serves the image as the ATA disk on IDE0) when its partition map
has an ATA driver partition (`Apple_Driver_ATA`, as a Drive Setup disk initialised on an ATA Mac has); a disk set up
for SCSI only (`Apple_Driver43` alone, e.g. the kit `macos86_scsi.img`) shows the flashing "?" disk there (the ROM
reads sector 0 and finds no driver it can load) and the launcher refuses it. Mac OS = 8 / 9 boots SCSI 0 first, else
IDE 0.

**Disk check (UT-3, 2026-12-18).** Before a boot the launcher runs `g3ossniff.py` (in the launcher folder, python3,
reads a few KB, ~0.5 s per 4 GB image on the board) on each mounted hard disk image: Apple partition map, HFS / HFS+
volume header, blessed folder (`finderInfo[0]`) and its name from the catalog B-tree. `osx` = an HFS+ volume whose
blessed folder is `CoreServices` (BootX), `89` = another blessed folder (a System Folder), `none` = no blessed
folder, `?` = cannot tell. Checked on every image on both boards (`MacOSPuma2*.img` osx; `macos922*.img`,
`macos86_scsi.img` (HFS), `macos86_full_speedo.img` 89).
- `g3ossniff.py --ata <image>`: `yes` / `no`, an `Apple_Driver_ATA` partition in the map (for `89` on IDE 0).
- Auto leaves out a disk on the wrong bus (`osx` on SCSI 0, `89` with no ATA driver on IDE 0) or with no system (`none`), and logs it
  ("Mac OS Auto: IDE 0 x.img is Mac OS 8/9, left out"); with nothing left it does not boot:
  `Power key: Mac OS Auto: IDE 0 macos922_osd.img is Mac OS 8/9 (Mac OS 8/9 boots from SCSI 0, Mac OS X from IDE 0), not booting`.
- Mac OS = 8 / 9 or X with a disk for the other OS (or none): not booted, the same kind of line.
- `?` (no `g3ossniff.py`, no python3, not an HFS disk): booted as before.
- The reason is in `logs/launch.log` and in `macg3_launch.sh status` ("no session: <why>"), and (since
  2026-12-21, MiSTer_MacG3 patch 0006) on the OSD: an OSD message and a line on the main page (§1, Refused boot).
  The OSD's `Mac OS:` line runs the same check (C++ port), so it names what the launcher will boot.
- **Boot loop stop** (run_main.sh, for whatever the check lets through): 3 guest Restarts in a row, each within 60 s
  of its boot's start (`FASTMAX`, `FASTSECS`), end the session as a Shut Down does (core #1 stopped, chipset held in
  reset, HDMI blank; `boot loop: ...` in progress.txt). UT-3's loop restarted every ~30 s with `MAXBOOTS=1000`.
- Seen 2026-12-18 on MiSTer1: a 9.2.2 image on IDE 0 forced through `0 bootr` (OS=osx) did **not** loop: OF booted
  its Mac OS ROM file and Mac OS shut down cleanly 25 s after a power key. Only 8.6 disks (no Mac OS ROM file)
  loop. The launcher still refuses 8/9 on IDE 0 (not tested beyond that boot).

## 2. How Mac OS starts and stops

```
OSD: Computer -> MacG3            stock Main_MiSTer (/media/fat/MiSTer)
  MacG3.txt -> reboot maxcpus=1     loads the core, reads MiSTer.ini, finds [MacG3] main=macg3/main/MiSTer_MacG3
                                    -> execs MiSTer_MacG3 (same arguments, no FPGA reprogram)
MiSTer_MacG3 (this core only)     user_io_init: mounts config/MacG3.s0-s3 again
  3 s later                       -> macg3_launch.sh start
                                     reads the OSD (seam 0x94) + slot files -> run_main.sh NOLOAD=1 MGL=- ...
                                     session = own process group, holds board.lock
OSD: Power key                    -> macg3_launch.sh power: mouse wiggle + ADB power key (Mac OS Shut Down
                                     dialog; Return = Shut Down), or boot when Mac OS is off
OSD: Restart Mac                  -> macg3_launch.sh restart: core #1 stopped, run_main.sh killed; the session's
                                     wrapper runs it again with the new settings, board.lock never let go
Mac OS: Shut Down                 run_main.sh ends (Cuda POWER_DOWN, chipset held in reset): Power key boots again
Mac OS: Restart                   run_main.sh boots again (MAXBOOTS 1000; 3 in a row < 60 s after boot = boot
                                     loop: stopped as a Shut Down)
OSD: any core / MGL / menu.rbf,   MiSTer_MacG3: fpga_load_rbf / reboot / app_restart -> macg3_launch.sh stop
     load_core, MacG3 again          (synchronous, before anything touches the FPGA or the bridges): PRAM saved,
                                     core #1 stopped, the session group killed; then the load goes on. The next
                                     core's user_io_init execs the stock MiSTer again (no main= for it)
```

**Another core while Mac OS runs = pulling the plug.** The stop hook must finish before the load (it cannot wait
minutes for a Shut Down), so it saves PRAM and stops core #1. Disk writes already sent are on the image (g3disk
writes through), but Mac OS did not unmount: 9.2.2 runs Disk First Aid at its next boot (run_main.sh's DFA
watcher dismisses the alert), OS X fsck's. Shut Mac OS down first (OSD Power key, Return).

**No bridge access during a core load.** (Scripted run_main.sh loads: below.) The stop runs inside Main_MiSTer before the load starts. Main_MiSTer
does nothing else meanwhile, so no LW access can overlap the load. The start runs 3 s after the MiSTer_MacG3
process started. A process starts only once a load has finished (every core load re-executes Main_MiSTer), so the
"CORENAME + 5 s" guess is not needed. After its stop, MiSTer_MacG3 never touches the core again (`left` flag).
This matters because CORENAME is still MacG3 until the new process starts.

**run_main.sh's own core load (scripted runs, fixed 2026-12-18).** It used to wait for `/tmp/CORENAME` to read
MacG3, which on a MacG3 -> MacG3 reload is true before the load even starts, and then relied on fixed sleeps (3 + 5
s). It now records the file's mtime (ns, tmpfs) before `load_core` and waits for it to change: the new Main_MiSTer
writes CORENAME in `user_io_init` (SetUARTMode), after the FPGA reprogram and the exec. Then 5 s, then the first
bridge access. No change in `LOADWAIT` (60) s: exit with no bridge access. MiSTer1 2026-12-18: rewritten 1 s after
`load_core` (MacG3 -> MacG3), Menu -> MacG3 < 1 s.

**`MacG3.txt` keeps working.** Picking the `.rbf` reboots Linux with `maxcpus=1` as before; the stop runs first
(the hook is at the top of `fpga_load_rbf`, before the `.txt` reboot path). MGL and `load_core` loads do not reboot.
The launcher's run_main.sh takes cpu1 offline itself (hotplug), as before.

**Idle.** MiSTer_MacG3 gives the input `poll()` a 20 ms timeout while idle, and runs flat out for 200 ms after any
image seek (hps_io disk or floppy). This is the `mmidle.so` preload built in (docs/main_mister.md), so the launcher
runs run_main.sh with `MMIDLE=0`. A Main_MiSTer that still has the preload (`LD_PRELOAD` survives the exec) is
harmless.

**Is `mmidle.so` still needed? (2026-12-10)** Not for the menu path: MiSTer_MacG3 has the same idle rule built in
(20 ms poll timeout when idle, flat out for 200 ms after an image seek), and it is the Main whenever MacG3 is loaded
under the `[MacG3]` section, for menu sessions and for scripted runs alike (run_main.sh's MMIDLE restart finds no
process named `MiSTer` and skips itself). Only a scripted run with **no** `[MacG3]` section (stock Main_MiSTer)
still uses it. **Same-image A/B (2026-12-11, §7.3): keep it.** Under the stock Main the shim still saves
2.45 s on 9.2.2 (Finder 95.0 vs 97.45 s after OF `ok`, every shim run ahead of every stock run) and 0.9 s on 8.6
(37.15 vs 38.03 s), and takes Main_MiSTer from 28-30 % of the Linux CPU to 1.5-2 %. It costs 4 KB and run_main.sh
skips it by itself when MiSTer.ini has the `[MacG3]` section, so it only acts where it helps (a board without the
section: the undo path, a release user who skips the MiSTer.ini step). MiSTer_MacG3's built-in idle is a little
better again (9.2.2 93.3 s, 8.6 36.5 s, Main 1.1 %). Drop the shim only if the release makes the `[MacG3]` section
mandatory.

**Environment.** Main_MiSTer can carry a shell's variables: run_main.sh's MMIDLE restart starts it from an ssh
shell, which once left `SECS=240` and `OS=86` in its environment. run_main.sh honours those (and `RESTORE=1`
would copy a 4 GB image). So MiSTer_MacG3 runs the launcher with a fixed `PATH`/`HOME`, and the launcher
re-executes itself under `env -i`.

**Power key and a sleeping display.** OS X 10.1 puts the display to sleep after ~5 min with no input, and a power
key then only wakes the display. The launcher's `power` therefore wiggles the mouse first (net 0), waits 2 s and
then sends the power key, so one OSD press always brings up the dialog (2026-12-10: before this an idle OS X ignored
the first press). As on a real Mac the dialog waits for the user: Return (or a click on Shut Down) shuts down,
Restart restarts.

**Restart Mac and a waiting job (fixed 2026-12-18).** `restart` used to kill the session (which freed
`board.lock`) and then take the lock again for the new boot. A scripted job already blocked in `flock board.lock`
could win that gap; the launcher then logged "board.lock held (...)" and the Mac stayed off (MiSTer2 2026-12-10
21:07, twice more on 2026-12-11 with another session's `ati_job.sh` queue). Now the session is a wrapper shell
that holds the lock fd and runs run_main.sh as its child, again while `state/restart.req` exists. `restart`:
PRAM saved, the new settings read (session.env; no bootable disk now -> the session ends, reason logged),
`restart.req` written, core #1 stopped, run_main.sh and its children frozen (SIGSTOP until the list stops
growing) and killed; the wrapper starts run_main.sh again. Same session pid, same lock, same session log
("Restart Mac: run_main.sh again, board.lock kept"). `shutdown` sends TERM to run_main.sh, not to the wrapper.
Checked on MiSTer1 (2026-12-18, `launcher_fixes_test.sh restart`, §7.5): a job queued on the session's lock
stayed blocked through the Restart and the Finder after it, and got the lock right after `shutdown`.

**Scripted runs (kit checks, JIT chains) alongside the menu.** Without the `[MacG3]` section nothing changes: stock
Main_MiSTer, run_main.sh over ssh as before. With it:
- A scripted run is started as before, `flock /media/fat/macg3/board.lock sh run_main.sh` (the chains and kit
  checks already do this). Its MGL load starts MiSTer_MacG3 (the core is MacG3), whose `start` finds the lock held
  and stands down (`launch.log`: "board.lock held (a scripted run: <pid> <command>), not booting"). Tested on
  MiSTer1: 9.2.2 scripted run with the section active, Finder 100 s, clean Shut Down 21 s, no launcher session.
- A menu session holds `board.lock` itself, so a scripted `flock` waits for it (for ever: a session runs until Mac
  OS shuts down). End it first with a clean Shut Down: `sh /media/fat/macg3/main/macg3_launch.sh shutdown` (run_main's
  TERM trap: mouse wiggle, power key, Return until Cuda POWER_DOWN; then the lock is free). Use `flock -w <s>` in
  unattended chains so a session left running fails the job instead of blocking the queue.
- The stop hook also stops core #1 and kills `g3disk`/`macg3_net` of a scripted run before a core load: such a run
  must never be left polling the bridges across a reprogram.
- run_main.sh's MMIDLE restart (kit default `MMIDLE=20`) is skipped when MiSTer.ini has a `[MacG3]` section
  (run_main.sh `84391bb9`, 2026-12-10): MiSTer_MacG3's built-in idle poll does the same job. An older run_main
  restarts a process named `MiSTer`; while the stock Main runs with MacG3 loaded (right after an install, before
  the next core load) that restart exec's MiSTer_MacG3, finds no `MiSTer`, starts a second Main, and the board
  reboots (MiSTer1, 2026-12-10 22:54). Private kit copies must take the new run_main.sh or use `MMIDLE=0`. Lock-step (`boot_lockstep.sh`) goes through the same
  `board.lock` and needs nothing else.

**Disk slots.** Main_MiSTer stores each slot's path in `config/MacG3.sN`, a 1024-byte buffer rewritten in place: the
path ends at the first NUL and old bytes may follow it (`puma101.iso\0mg`); an unmounted slot starts with a NUL. The
launcher reads up to the first NUL (until 2026-12-10 it dropped the NULs and glued the tail on, so the CD path was
wrong and the CD was never passed to run_main.sh; an empty slot looked like a path).

## 3. Mechanism: the options and the choice

| | Watcher daemon (`linux/user-startup.sh`) + `mmidle.so` hook | MGL-driven | **Per-core Main (chosen, as BigMig)** |
|---|---|---|---|
| Start | polls `/tmp/CORENAME` (+ mtime for MacG3 over MacG3), waits 5 s | an MGL can only load and mount: something must still start core #1 | Main_MiSTer knows the load is done |
| Stop before a reprogram | only by hooking `open()` of `.rbf`/`.mgl` in the preload; the `MacG3.txt` path (core reset, bridges off, reboot) opens no `.rbf` first: not covered | none | `fpga_load_rbf`/`reboot`/`app_restart`, all paths |
| OSD actions (Power key, Restart) | T bits are pulses: needs an RTL sticky latch + polling | none | handled in the menu code |
| Main_MiSTer | stock for every core | stock | stock for every other core; MiSTer_MacG3 only while MacG3 is loaded (`main=` is a stock MiSTer.ini key) |
| Board config | `user-startup.sh` + Main_MiSTer restarted with a preload at boot | none | one MiSTer.ini section |
| Cost | shell guesswork, races at core changes | does not solve it | a Main_MiSTer patch to rebase on new releases (small: one module + 9 hook lines) |

BigMig (Minimig + Emu68-A9 on core #1) uses the per-core Main: `[BigMig] main=MiSTer_BigMig`. Its Main starts
and stops Emu68, does the `maxcpus=1` reboot itself (including the reverse reboot when another core is picked),
and has the full Minimig menu with config slots. MacG3 keeps its reboot in `MacG3.txt`. It also keeps the
heavy lifting in shell (run_main.sh, unchanged apart from `MGL=-`), so the C part stays small.

**Stock-Main compatibility.** The CONF_STR uses only stock syntax (pages P1/P2, `O[..]`, `T`/`R`, `SC`), so the
core works under stock Main_MiSTer too: same menu, with no autostart and with Power key/Restart doing nothing.
Stock Main_MiSTer from Release 20261203 already shows the mounted file name on `S` lines; MiSTer_MacG3 adds the
drive label in front ("SCSI 0: macos922.img").

Minimig-style config slots were added in 2026-12-13 (§1, Load / Save configuration); MGL files still act as named
setups outside the OSD: each one picks the disks, and Mac OS = Auto picks the OS from them. A
Minimig-style one-page drive list with eject/insert keys was also not done: the stock generic menu with pages is close.

## 4. Install (board)

Folder `/media/fat/macg3/main` (the kit), or a test folder:

1. `MiSTer_MacG3` (built from `sw/main_mister/*.patch`, §5), `macg3_launch.sh`, the updated `run_main.sh`, plus the
   kit files (`g3core`, `g3disk`, `macg3_net`, `g3mem.ko`, `lowmem`, `dfa_alert.py`, `g3ossniff.py`, `jitrom.bin`,
   `nvram_ab_false.bin`, `nvram_osx.bin`, `xpram_beige.bin`, `pram.bin`); the ROM at `../p1/beige.rom`.
2. The core as `_Computer/MacG3.rbf`, with `MacG3.txt` (`maxcpus=1`) next to it.
3. `/media/fat/MiSTer.ini`, an extra section (MiSTer.ini sections match the core name, so this affects only MacG3):
   ```ini
   [MacG3]
   main=macg3/main/MiSTer_MacG3
   waitmount=/media/usb0
   ```
   `waitmount` (stock Main_MiSTer key) only when disk images live on a USB drive (`/media/usb0`): Computer → MacG3
   reboots Linux (`MacG3.txt`, maxcpus=1) and Main_MiSTer starts ~2.8 s into that boot, before the USB drive is
   mounted. Without the line the saved slots (`config/MacG3.s0-s3`) fail to mount again with no message, the OSD
   shows `* no disk *` and the launcher finds no disk (UT-1). With it Main_MiSTer waits for the mount, checking once
   a second, before it loads the core's settings and disks. **It waits for ever** if that drive is not plugged in:
   then the MacG3 OSD never comes up (other cores are not affected: the key is in the `[MacG3]` section only). Take
   the line out when the images move to the SD card.
4. In the OSD: Disks → mount the hard disk image(s) (and a CD or floppy), System → Mac OS / RAM / ..., then System
   page → Save settings. Next time, Computer → MacG3 boots straight to Mac OS.

Undo: delete the `[MacG3]` section (stock Main_MiSTer, run_main.sh over ssh as before).

The stock Main_MiSTer must know the `main=` key (Main_MiSTer `e61b111`, 2024-03-25, "Add INI option Main for
custom binary"); both boards' binaries have it (MiSTer1 `803d2a76`, MiSTer2 `531f328b`).

**Kit install on our boards:** `sw/g3cpu/tests/osdkit/osdkit_install.sh` (staged in `/media/fat/macg3/osdkit/`,
run under `board.lock` with another core loaded under the stock Main), undo `osdkit_undo.sh`; recipe and checks in
`docs/boards.md` (2026-12-10 evening entry).

**Kit MGLs** name the core file directly (`<rbf>macg3/main/MacG3_<rtl>`), so they must follow a CONF_STR change:
an MGL that still loads an older core (e.g. `MacG3_ae1f670`) gets the new `MiSTer_MacG3` with the old CONF_STR,
i.e. the old menu without the stage 2 lines. Since 2026-12-14 the kit MGLs in `main/` on both boards load
`MacG3_2b948b7c` (stage 2); MGLs in test folders keep the core of their test.

**Replace `MiSTer_MacG3` only while another core is loaded** (stock Main_MiSTer running). A running Main_MiSTer
re-executes its own binary at every core load (`/proc/self/exe`). If the file was replaced under it, that exec
fails, and Main_MiSTer's fallback is a cold reboot into the Menu core (seen on MiSTer2, 2026-12-10 16:22).

Logs: `logs/launch.log` (one line per start/stop/power/restart), `logs/session_<date>.log` (run_main.sh), and
run_main.sh's own `progress.txt`, `tty.N.log`, `run.N.log`.

## 5. Building MiSTer_MacG3

Main_MiSTer Release 20261203 (`5aed6c8`) plus `sw/main_mister/0001-*.patch` to `0008-*.patch` (0003: Ethernet
modes; 0004: OSD stage 1, `* no disk *`, Reset settings, one-shot PRAM reset; 0005: stage 2, Load / Save
configuration and the Mac OS / ROM / JIT lines; 0006: IDE 0 label, the Mac OS line's disk check, refused boot shown; 0007: the refused-boot watch is not fooled by a
clock step; 0008: IDE 0 label without a comma, §7.11). The patches add
the module `support/macg3/macg3.{h,cpp}` and one-line hooks in `fpga_io.cpp` (load/reboot/restart), `user_io.cpp`
(poll), `input.cpp` (poll timeout), `file_io.cpp` (seek), `menu.cpp` (T/R entries, disk labels) and `support.h`.
Local branch: `macg3-main` in `~/Development/Main_MiSTer` (worktree `~/Development/Main_MiSTer_macg3`).

```sh
git -C Main_MiSTer checkout -b macg3-main 5aed6c8 && git -C Main_MiSTer am ../MacG3/sw/main_mister/*.patch
# box: gcc 10.2 arm-none-linux-gnueabihf (~/toolchains/gcc-arm-10.2-2020.11-x86_64-arm-none-linux-gnueabihf)
PATH=~/toolchains/gcc-arm-10.2-2020.11-x86_64-arm-none-linux-gnueabihf/bin:$PATH make -j2   # -> bin/MiSTer
```
Install `bin/MiSTer` as `MiSTer_MacG3`. The launcher is found next to the binary (`/proc/self/exe`).

## 6. Tests

`sw/g3cpu/tests/osd_menu_test.sh` (run from the launcher's folder) wraps the steps used in §7: core loads, waits for
the session / Finder / Shut Down, OSD Power key and Restart Mac through the real OSD, screenshots, lock holders.
`sw/g3cpu/tools/osdkey.py` drives the OSD from a shell: it creates a uinput keyboard that Main_MiSTer takes like a
USB one (`python3 osdkey.py f12 down down down down enter` presses Power key).

Main_MiSTer keeps the last page (Disks / System) open across F12 (stock behaviour): to script the OSD, leave a page
with Backspace before closing it, so the next F12 starts on the top page. Unsaved OSD changes last until the next
core load; Main_MiSTer then loads `config/MacG3.CFG` again (System → Save settings keeps them).

**Clock after Computer → MacG3.** That pick reboots Linux, and at the launcher's start NTP may not have set the
clock yet (1970). run_main.sh sets the guest's clock from Linux, and it timed `SECS` on the date, so when NTP then
moved the date ~56 years forward the run "ended" and shut the Mac down (first menu-pick test). Now
run_main.sh times `SECS` on `/proc/uptime`, and the launcher waits up to 60 s for the date. If it is still not
set, the launcher passes `RTCSET=0`: the guest keeps the clock saved in PRAM.

## 7. Results

### 7.1 Seed-1 core `4a08388b` (RTL `ae1f670`, +0.376 ns setup, +0.180 ns hold, 29,582 ALMs), 2026-12-10 evening

Test folders `/media/fat/macg3/launch` on both boards (MiSTer1 created for this: MiSTer1's own kit tools + the test
files), `[MacG3] main=macg3/launch/MiSTer_MacG3` in MiSTer.ini only for the window (reverted on both boards at
21:03 / 21:11, `launch/logs/osdtest.log`). Keys through `osdkey.py` (real OSD), loads through `load_core` (= an MGL
or core-browser pick), helper `sw/g3cpu/tests/osd_menu_test.sh`. Launcher `e135f197`.

| Test | Board | Result |
|---|---|---|
| Menu -> `_Computer/MacG3_osd.rbf` (`.txt`, the core-browser path) | MiSTer2 | stock Main -> MiSTer_MacG3, autostart OS X 10.1 (IDE 0 mounted last), desktop at 200 s |
| OS X idle 7 min (display asleep), OSD Power key | MiSTer2 | first fix needed (below); then the dialog shows on one press, Return -> Shut Down 10 s |
| OS X: Power key -> Restart (R) | MiSTer2 | Cuda RESTART_SYSTEM, desktop again |
| `macg3_launch.sh shutdown` (OS X, 8.6, 9.2.2) | both | clean Shut Down 21-32 s (+ up to 30 s for run_main's trap), lock freed |
| 9.2.2 autostart from an MGL pick (`macos922_osd.img`) | MiSTer1 | stock Main -> MiSTer_MacG3, Finder 103 s |
| 9.2.2 guest Restart (Power key, R) / OSD Restart Mac / OSD Power key + Return / Power key boot | MiSTer1 | Finder 99 s / 105 s / Shut Down clean / Finder 101 s |
| 9.2.2 CD boot: OSD System -> Boot from CD-ROM, Restart Mac (SCSI CD, `Mac-OS-9.2.2.iso`) | both | holding C, Finder 60-61 s on the CD (screenshot: CD window); Power key + Return -> Shut Down |
| 8.6 (`macos86_osd.img`) switch loops x3: MacG3 -> C64 -> MacG3, MacG3 -> Menu -> MacG3, MacG3 -> MacG3 reload, guest running at each switch | MiSTer2 | 12 switches, `stop: session N killed (core #1 stopped)` before every load, autostart after every MacG3 load, Finder 42-52 s each time, no hang |
| 9.2.2 MacG3 -> MacPlus with the guest running | MiSTer1 | stop hook first, MacPlus loaded; the rest of the MiSTer1 loops stood down (another session's job held board.lock, see §2 "Scripted runs") |
| Scripted `flock board.lock sh run_main.sh` (9.2.2, MGL load) with the section active | MiSTer1 | launcher stood down, Finder 100 s, Shut Down 21 s |
| Another session's kit job (`speedo`, OS=86, kit MGL) started while the section was active | both | MiSTer_MacG3 became the Main for its load; launcher logged "board.lock held (a scripted run: <pid> flock ... job.sh ...), not booting" each time; the job ran |

Fixes from these tests (launcher): slot paths cut at the first NUL (the CD was never passed before; §2 "Disk
slots"); mouse wiggle before the OSD power key (OS X display sleep); `shutdown` command; the stand-down log names
the lock holders (processes with the lock file open; `/proc/locks` only names the `flock` that took it).

Not covered here: OS X installer CD boot from IDE1 through the OSD (the Restart lost the lock to the other session's
queued job; done 2026-12-11, 3 of 3, §7.3). A real Linux reboot on the `.txt` pick (both boards already run with cpu1 offline, so Main
did not reboot; the reboot path was seen in §7.2).

### 7.2 Earlier core `0c836d05` and kit core (MiSTer2, 2026-12-10 afternoon)

Test folder `/media/fat/macg3/launch` (MiSTer_MacG3 + launcher + copies of the kit tools), `[MacG3]` section only
during test windows (board.lock free, osx-boot-speed-2 told). Keys through `osdkey.py` (real OSD navigation),
loads through `load_core` (as an MGL pick) and one real core-browser pick with the `.txt` reboot.

| Test | Result |
|---|---|
| Kit core `d0867093` + MiSTer_MacG3, MGL load | stock Main → MiSTer_MacG3; launcher booted 8.6 from slot s0, Finder 42 s |
| end of run / launcher power, power with no session | clean Shut Down 21 s; Power key boots again (Finder 42 s) |
| guest Restart (power key + R), launcher hard Restart | boot 2 Finder 42 s; hard restart Finder 42 s |
| MacG3 → MacG3 reload, MacG3 → Menu → MacG3 with the guest running | stop hook first (`stop: session killed (core #1 stopped)`), stock Main on Menu, autostart again on MacG3 (Finder 41 s); no hang |
| New core v3.12 (`0c836d05`), 8.6 | autostart Finder 45 s; **OSD Power key** → Shut Down 21 s; OSD Restart Mac → Finder 45 s |
| 9.2.2 (`macos922_osd.img`, copy of MiSTer1's pristine), loaded over a running 8.6 | stop hook, autostart, Finder 99 s; guest Restart Finder 100 s; OSD Power key Shut Down |
| OS X 10.1 (MacOSPuma2.img), via Menu → MGL | Mac OS Auto picked X (IDE 0 mounted last); desktop (1152x870); guest Restart → desktop; OSD Power key → Shut Down 24 s |
| **Computer → MacG3_osd from the core browser** (`.txt`) | Linux rebooted with `maxcpus=1`, stock Main → MiSTer_MacG3, OS X autostarted to the desktop. Found the 1970 clock issue (above), fixed |
| Ethernet (Main + macg3_net update) | guest MAC `00:05:02:2b:47:6c` on eth0 (eth0 `aa:4b:55:2b:47:6c`); OSD Ethernet steps eth0 → tun → Off → eth0, eth1 skipped (MiSTer2 has no second NIC); tun: `tap0` `02:00:00:2b:47:6c` created; OS X sent 11 frames to tap0 (DHCP), 3 broadcasts from the host reached it; OS X on eth0: tx 88 / rx 823 |

### 7.3 OS X installer CD from the OSD and the `mmidle.so` A/B (kit core `4a08388b`, 2026-12-11)

Kit as installed (core `4a08388b` = `main/MacG3_ae1f670.rbf`, `MiSTer_MacG3` `5a07b769`, launcher `e135f197`, run_main
`84391bb9`, JIT v7 `b020ecd6`). Test files in `/media/fat/macg3/osdfu` on both boards (scripts in
`sw/g3cpu/tests/osdfu/`); `config/MacG3.CFG`/`.s0-.s3`, `MiSTer.ini` and `main/pram.bin` backed up in `osdfu/bak/`
first and restored after (md5 checked; MiSTer2's restore queued behind another session's job). No kit disk was
booted: test copies only.

**OS X 10.1 installer CD, from the OSD (MiSTer1).** MGL pick of the kit core with `MacOSPuma2_osdfu.img` (a copy, on
IDE 0) and `cdb/puma101.iso` (CD-ROM slot): the launcher autostarted OS X from the disk (OSD defaults); then, through
the real OSD (`osdkey.py`): Disks → CD-ROM bus = IDE1 (ATAPI), System → Mac OS = X, Boot from = CD-ROM (register
`0x520`). Run 1 started with OSD **Restart Mac**, runs 2 and 3 with OSD **Power key** (Mac off). Each run ended with
`macg3_launch.sh stop` (PRAM saved, `g3core stop`, session killed; the installer ignores the power key; the CD is
read-only and the disk was not written).

| Run | Start | Screen at 90 s / 150 s after OF `ok` | CD requests / sectors | IDE 0 |
|---|---|---|---|---|
| 1 | Restart Mac | **Select Language** / **Select Language** | 6070 / 91,944 | R 7, W 0 |
| 2 | Power key | installer window (empty) / **Select Language** | 6064 / 91,856 | R 7, W 0 |
| 3 | Power key | installer window (empty) / **Select Language** | 6074 / 92,024 | R 7, W 0 |

Same as the ATAPI kit reference (`docs/cdrom_boot.md` §3: 5 of 5 at 150 s, 6044-6056 requests, 7 ATA reads). Launch
log: `Restart: booting Mac OS osx from IDE 0 … (OSD 0x520 …), CD …/puma101.iso`; run_main: `boot CD-ROM, CD-ROM on
ide1`, `0 bootr`. Nothing to fix in the launcher or run_main for this path.

**9.2.2 regression with the CD on IDE1: hangs (not new, not the launcher).** `macos922_osd.img` on SCSI 0,
`cdb/Mac-OS-9.2.2.iso` on the CD-ROM slot, CD-ROM bus = IDE1:

| Case | Result |
|---|---|
| OSD, Boot from CD-ROM (C held 20 s) | the ROM boots the disk (the Toast image is not bootable over ATAPI, §3 of cdrom_boot.md), then **hangs on "Starting Up…"** with 5 extension icons; guest MMIO/DMA counters frozen from ~110 s, heartbeat running; CD 42 requests |
| OSD, Boot from Hard disk (no C) | same hang |
| OSD, same CD on **SCSI ID 3**, Boot from Hard disk | Finder 99 s |
| OSD, `puma101.iso` on IDE1, Boot from Hard disk | same hang (CD 99 requests) |
| scripted run_main.sh `BOOT=hd CDBUS=ide1 CD=Mac-OS-9.2.2.iso`, kit core | same hang (no Finder; Shut Down failed, `g3core stop`) |
| same, old ATAPI core `0704cd22` (`main/MacG3_e2a6101.rbf`) | same hang |

So Mac OS 9.2.2 cannot start with any CD on the ATAPI drive, on this core and on the core that added ATAPI; 8.6
with the 9.2.2 CD on IDE1 did boot (cdrom_boot.md s6). A guest/ATAPI interaction in 9.2.2's extension loading
(ATA/ATAPI drivers), not the OSD path. Workaround: CD-ROM bus = SCSI ID 3 for Mac OS 9 (IDE1 is only needed for
OS X CDs). Open item at the time; **fixed 2026-12-19, below**. (The killed 9.2.2 runs left `macos922_osd.img`, a test copy, unclean.)

**Fixed 2026-12-19 (`rtl/atapi_cd.v`, branch `claude/amazing-bose-8772c1`, not installed).** Cause: 9.2.2's
`Iomega Driver` 6.0.8 INIT sends ATA Manager DriveIdentify to the drive, which goes out as IDENTIFY DEVICE (`0xEC`);
the drive's ATAPI abort runs an error path in the Heathrow ATA plugin that never completes the request (its
Time Manager timeout stays armed while the blue task waits synchronously): deadlock at "Starting Up". The drive now
answers `0xEC` with its IDENTIFY PACKET data (signature unchanged). Analysis: `docs/cdrom_boot.md` §3, "Mac OS 9.2.2
hang with a CD on IDE1". Kit firmware `895b2ae2`, scripted runs from `/media/fat/macg3/ide922` (MiSTer1; MiSTer2 was
in a user session), core built from main + the fix (box `~/Development/MacG3-ide922c`):

| Test | Core 8646d031 (kit) | Fixed core |
|---|---|---|
| 9.2.2 (SCSI 0) + 9.2.2 CD on IDE1 | hangs on "Starting Up" (k1, MMIO flat from ~86 s) | **Finder 98 s**, CD "Mac OS 9.2.2" mounted, window opens (a1) |
| CD reads, 9.2.2 Finder copy of the CD's `Utilities` folder to a write-through test disk, md5 vs the ISO | - | **About the Utilities, Drive Setup, Drive Setup Guide: 3/3 identical**; clean Shut Down |
| 9.2.2 + the same CD on SCSI ID 3 | Finder 94-107 s | Finder 97 s, clean Shut Down (b1) |
| 8.6 (SCSI 0) + 9.2.2 CD on IDE1 | Finder 42 s | Finder 42 s, CD mounted, clean Shut Down (c1) |
| OS X 10.1 installer from `puma101.iso` on IDE1 (BOOT=cd) | "Select Language", 6044-6070 CD requests | **"Select Language"** at ~150 s, 6057 CD requests (d1) |
| OS X 10.1 from IDE 0 with the Puma CD on IDE1 | - | boots, clean Shut Down (d1 first attempt, BOOT=hd by mistake) |

Timing: the fixed RTL missed setup at fitter seeds 1-4 (−0.440, −0.109, −0.460, −0.373 ns; the rows above are the
seed 2 build `35d6823d`). **Seed 5 meets timing: core `47b41a0f`, 29,672 ALMs (71 %), setup +0.203 ns, hold +0.189 ns,
recovery +3.812 ns, removal +0.913 ns** (box `~/Development/MacG3-ide922c/fpga/MacG3_seed5.rbf`, on MiSTer1 as
`/media/fat/macg3/ide922/MacG3_ec5.rbf`). Re-checked on it: 9.2.2 + CD on IDE1 Finder 98 s, clean Shut Down (f1);
8.6 + CD on IDE1 Finder 42 s, clean Shut Down (f2). This is the build to install. Test images: `macos922_ide1.img` (new copy of
`macos922.img.pristine`, now holds the copied files), `MacOSPuma2_osdfu.img` (written by the OS X boot), copy-on-write
for the rest. Workaround no longer needed once installed: the CD can stay on IDE1 for Mac OS 9.

**`mmidle.so` A/B.** `osdfu/chain.sh`: phase A with the `[MacG3]` section taken out of MiSTer.ini (stock Main;
restored right after, md5 checked), paired `K x x K x K K x`: K = run_main.sh `MMIDLE=20` (kit default: Main_MiSTer
restarted under the shim), x = `MMIDLE=0` (stock Main restarted without the preload first). Phase B with the
section back: M = the same scripted run under MiSTer_MacG3 (run_main skips the shim by itself), L = a launcher
session from an MGL pick (MiSTer1 only: with the chain holding board.lock throughout, MiSTer2 ran M only). Test
images `macos922_osd.img` (MiSTer1) / `macos86_osd.img` (MiSTer2), copies of the kit tools in `osdfu/`
(`KIT=osdfu`), `FINDEREND=15`, clean Shut Down after each run. FINDER2 = s from OF `ok` to the Finder (`lowmem`,
0.5 s polls); CPU = Main_MiSTer's utime+stime over that window; idle = Linux idle over that window.

| 9.2.2, MiSTer1 | FINDER2 (s) | mean | Main_MiSTer CPU | Linux idle |
|---|---|---|---|---|
| K stock Main + shim | 95.1, 95.1, 95.0, 94.8 | **95.0** | 1.5 % | 23-24 % |
| x stock Main, no shim | 97.5, 97.1, 97.7, 97.5 | **97.45** | 28.0-28.4 % | 0 % |
| M MiSTer_MacG3, scripted | 93.1, 93.4, 93.6, 93.2 | **93.3** | 1.1 % | 21-23 % |
| L MiSTer_MacG3, launcher session | 96.2, 96.2, 96.1, 96.4 | 96.2 | 1.1 % | 18-19 % |

| 8.6, MiSTer2 | FINDER2 (s) | mean | Main_MiSTer CPU | Linux idle |
|---|---|---|---|---|
| K stock Main + shim | 38.0, 36.7, 36.8, 37.1 | **37.15** | 2.0 % | 24-26 % |
| x stock Main, no shim | 38.2, 38.0, 37.9, 38.0 | **38.03** | 29.3-29.9 % | 0 % |
| M MiSTer_MacG3, scripted | 36.3, 36.5, 36.7, 36.5 | **36.5** | 1.0-1.1 % | 25 % |

Reading:
- The shim still pays under the stock Main: **−2.45 s (−2.5 %) on 9.2.2**, every K run ahead of every x run, spread
  under 1 s; **−0.9 s (−2.3 %) on 8.6** (3 of 4 K runs 0.8-1.3 s ahead; the first K run, right after the
  MiSTer.ini change, tied). (The 2026-12-03 A/B found no 8.6 effect; the JIT has got faster since, a likely
  but untested reason.)
- MiSTer_MacG3's built-in idle beats the shim slightly (9.2.2 −1.7 s, 8.6 −0.65 s vs K; why was not measured).
- L vs M (3 s on 9.2.2) is not the Main: the launcher passes `NVF=nvram_<image>.bin`, which does not exist for a
  test image, so run_main boots from the `nvram_ab_false.bin` template (OF `ok` 5 s vs 8 s), while the scripted runs
  used the saved `nvram_922.bin`. Same Main CPU (1.1 %).
- **Recommendation: keep** `main/mmidle.so` and run_main.sh's `MMIDLE=20` default. On our boards (with the section)
  it is skipped automatically and costs nothing; without the section it is worth 2.5 % and takes ~27 % of the Linux
  CPU off Main_MiSTer. Drop it only if the release makes the `[MacG3]` section mandatory.

### 7.4 OSD stage 2 as the boards' normal setup, UT-1 check (core `2b948b7c`, 2026-12-14)

Installed on MiSTer1 (09:50) and MiSTer2 (10:05): core `2b948b7c` (RTL `ae1f670` + the stage 2 CONF_STR, 29,767
ALMs, setup +0.441 ns, hold +0.246 ns), `MiSTer_MacG3` `1e1a00de` (Main_MiSTer `5aed6c8` + `sw/main_mister/0001-0005`;
a rebuild from those sources on the box differs only in the 7 bytes of its build date), launcher `dc0b7862`,
`[MacG3] waitmount=/media/usb0`. Saved settings and slots kept (MiSTer2 `MacG3.CFG` 0x1550 = Mac OS X). Details and
md5s in `docs/boards.md`.

| Test | Board | Result |
|---|---|---|
| UT-1: Linux reboot, menu pick Computer -> MacG3 (`MacG3.txt` maxcpus=1 boot), OSD CD & HDD page | MiSTer1 | **fixed**: `MiSTer_MacG3` starts at 7.4 s (waits for usb0; was 2.8 s), all four slot images open, names shown (`img/osd_stage2/ut1_reboot_cdhdd.png`); 9.2.2 boots from SCSI 0 |
| UT-1, same check | MiSTer2 | **fixed**: `MiSTer_MacG3` at 8.0 s, the three mounted images open (floppy slot empty); OS X boots from IDE 0 with the saved config 0x1550 |
| UT-4: eject | both | `Eject: Enter then Backspace` line on the CD & HDD page; §1 |
| UT-3: 8/9 image on IDE 0 with Mac OS Auto | - | OSD side only: drive headers name the OS, the main page's `Mac OS:` line shows what Auto will boot; launcher disk check and restart limit added 2026-12-18 (§2, §7.5) |
| 9.2.2 launcher shutdown (UT-2 path) | MiSTer1 | clean twice today (84 s, 20 s); UT-2 not reproduced, still open |
| OS X 10.1 launcher shutdown | MiSTer2 | clean (31 s) |


### 7.5 Launcher fixes: UT-3 disk check + boot loop stop, scripted core reload wait, Restart keeps the lock (2026-12-18)

Branch `claude/launcher-fixes`, MiSTer1 (kit core `2b948b7c`, f6 jitrom), from a private folder
`/media/fat/macg3/lfix` (copy of the kit files + this branch's `macg3_launch.sh`, `run_main.sh`, `g3ossniff.py`,
`launcher_fixes_test.sh`) under the real `board.lock`; the launcher ran with its own `LOCK=lfix/test.lock`,
fake slot files (`CFG=lfix/cfg`) and `OSDO` (OSD value, no bridge read), so the live launcher, `config/` and the OSD
were not touched. Images: `macos922_osd.img` (8/9), `MacOSPuma2_osdfu.img` (X). Not installed in `main/`.

| Test (`launcher_fixes_test.sh <t>`) | Result |
|---|---|
| `sniff` (both boards, every image) | 89 / osx as expected, 0.3-0.9 s per image |
| `auto`: 8/9 image on IDE 0 alone, Mac OS Auto, then X | "not booting" with the reason, no session; `status` = "no session: <reason>" |
| `auto`: X image on IDE 0 + 8/9 on SCSI 0 (mounted last) | boots 8/9 from SCSI 0 |
| `loop` with `LOOPOF=reset-all` (OF restarts at once) | restarts 9, 8, 9 s after boot start; `boot loop: 3 guest restarts ...` at 27 s, core #1 STOPPED |
| `loop` with the 9.2.2 image on IDE 0 as OS X (the UT-3 setup with 9.2.2) | no loop: OF booted the disk's Mac OS ROM file, clean Shut Down 25 s at the end (§2 disk check). The 8.6 case (MiSTer2) not rerun: board busy |
| `reload` (MacG3 -> MacG3, `macg3_main_922.mgl`) | "core load: /tmp/CORENAME = MacG3 rewritten 1 s after load_core, waiting 5 s", then the first `devmem`; Finder 131 s, Shut Down 26 s |
| `restart`: session up, job blocked on the session's lock, `restart` | 2 s, same session pid, new run_main.sh, job still blocked through the Finder (94 s after the restart); `shutdown` clean (42 s), job got the lock at once |

The first `restart` run took 22 s: one `/proc` scan forked `sed`+`cut` per process; now shell built-ins (0.12 s).

**Installed 2026-12-19** in `/media/fat/macg3/main` (`macg3_launch.sh`, `run_main.sh`, `g3ossniff.py`, each written
to a temp name and renamed, so a running `run_main.sh` keeps its old copy) by `/media/fat/macg3/lfix_install/lfix_install.sh`
under `board.lock`. Old files in `main/bak_launcher_20261219/`; undo: `flock /media/fat/macg3/board.lock sh
/media/fat/macg3/lfix_install/lfix_install.sh undo`. MiSTer1 08:46; its next boot (picrace `kit_boot.sh`, 08:48)
ran under the new session wrapper with "disk: 89". MiSTer2: queued on its `board.lock` (a long guest held it),
installs when the lock frees; `lfix_install/install.log` says when.

**After the merge (main `6d758fb`, kit core `8646d031`, 2026-12-19)**: both boards' `main/` match main (MiSTer2's
queued install landed 08:58). Normal core load from Menu (launcher session, live `board.lock`, the boards' own OSD
disks), then an OSD-style `restart`, then `shutdown`, then Menu:

| Board | Boot | Restart Mac | Shut Down |
|---|---|---|---|
| MiSTer1, 9.2.2 SCSI 0 | Finder 94 s | 6 s, same session keeps the lock; Finder 99 s | clean, 54 s; lock free |
| MiSTer2, X 10.1 (Puma) IDE 0 | Dock (screenshot 5 min) | 2 s (6 s on a first run), same session; Dock | clean, 46 s (174 s on the first run); lock free |

MiSTer2, 8.6 image (`disks/macos86_scsi.img`) on IDE 0, private folder under `board.lock`: `auto` refuses it with
Mac OS Auto and with X ("not booting", `status` gives the reason); booted as OS X by `run_main.sh` directly it **no
longer loops on core 8646d031** (no restart in 261 s, clean Shut Down), so the UT-3 loop does not reproduce on the
new core; the backstop with OF `reset-all` stops at 3 restarts, 28 s, core #1 STOPPED. Test folders removed;
`lfix_install/` kept for undo. Both boards left at Menu, lock free.

### 7.8 Mac OS 8/9 from IDE 0 (2026-12-21, branch claude/ide86-boot)

MiSTer2, core `47b41a0f`, kit firmware. run_main.sh `OS=86 HDBUS=ide0 RESTORE=cow NOLOAD=1 MGL=-` from a private
folder (`macg3/ide86`, OSD slots s0/s2 emptied for the run):

| Run | Disk on IDE 0 (alone) | Result |
|---|---|---|
| t2 | `macos86_scsi.img` (partition map: `Apple_Driver43` only) | flashing "?" disk; the ROM read 1 sector; no Mac OS, Shut Down impossible |
| t3 | copy of `old/macos86_full.img` (`Apple_Driver43` x2 + `Apple_Driver_ATA` x2, `Apple_FWDriver`, `Apple_Patches`) | Mac OS 8.6 desktop (user saw it), 6502 ATA reads, clean Shut Down 21 s, AXI 0 |

run_main.sh's Finder mark (low-memory `app=Finder`) did not fire on t3: the private folder was staged without the `lowmem` binary and `./lowmem 2>/dev/null` failed silently on every poll (2026-12-21 loose-ends; the disk is not the cause, the launcher boot of the same copy from the kit logged it). run_main.sh now takes `LOWMEM` (default `./lowmem`) and logs "no ./lowmem, no FINDER mark" instead of staying silent. Launcher
(`launcher_fixes_test.sh ide89`, private folder `macg3/ide86L`, fake slot files, OSDO): 9/9 PASS (ATA disk alone:
Auto and 8/9 boot it from IDE 0, X refused; SCSI-only 8.6 disk alone on IDE 0: refused "no ATA driver" with Auto and
8/9; both disks: the one mounted last, 8/9 forced takes SCSI 0; OS X image alone on IDE 0: X as before).
Real launcher boot (`macg3_launch.sh power`, private folder, fake slot files: the ATA-driver 8.6 copy alone on IDE 0,
Mac OS Auto, a CD in the drive so the startup device is the ATA disk record `00 00 20 00`): booted 8.6 from IDE 0,
FINDER at 74 s after boot start, `macg3_launch.sh shutdown` clean in 21 s, ata R 6507 req, AXI errors 0.
The OSD side (drive label, Mac OS line, refused-boot message): §7.9.

### 7.9 OSD follow-ups: IDE 0 label, Mac OS line disk check, refused boot shown (2026-12-21, branch claude/osd-followups-2-c7cf6d)

MiSTer_MacG3 `a53dd9fd` (patch 0006 on 0001-0005, `macg3-main` 0dda033; box build, gcc 10.2, no warnings; osdbuf
`0x1e4628`, osd_size `0x17c5d0`, as 0005), kit core `47b41a0f` (CONF_STR not rebuilt: the old IDE 0 text is
rewritten by MiSTer_MacG3). MiSTer2, private folder `macg3/osdfu2` (kit files from `main/`, launcher with its own
test lock while this test held the real `board.lock` throughout), `MiSTer.ini [MacG3] main=` pointed there for the
test, slot files and `MacG3.CFG` written per case and the core reloaded (Main_MiSTer mounts them, launcher `start`).
Not installed in `main/`.

- **Sniff port**: the C++ code (built alone for ARM) against `g3ossniff.py` and `--ata` on every image on MiSTer2
  (17 hard disk images, 7 ISOs: osx / 89 / none / ?, ATA yes / no): 24 / 24 the same.
- **Mac OS line = launcher** (`decide`: mkenv of a copy of the launcher, same slot files and OSD value), 15 cases,
  15 the same (`img/osd_followups2/lines_c.png`, `lines_d.png`):

| Case (SCSI 0 / IDE 0, Mac OS) | OSD line | Launcher |
|---|---|---|
| - / MacOSPuma2, Auto | Mac OS X on IDE 0 (Auto) | osx from IDE 0 |
| MacOSPuma2 / -, Auto | No boot: SCSI 0 is Mac OS X | refused |
| - / macos86_scsi, X | No boot: IDE 0 is 8/9 | refused |
| macos86_scsi / MacOSPuma2, Auto, IDE 0 last | Mac OS X on IDE 0 (Auto) | osx from IDE 0 |
| same, SCSI 0 last | Mac OS 8/9 on SCSI 0 (Auto) | 89 from SCSI 0 |
| - / Jaguar_Disc2.iso, Auto | No boot: IDE 0 no system | refused |
| macos86_scsi / MacOSPuma2, 8/9 | Mac OS 8/9 on SCSI 0 | 89 from SCSI 0 |
| - / -, Auto | Mac OS: none, no hard disk | refused |
| MacOSPuma2 / macos86_scsi, Auto | No boot: no bootable disk | refused |
| macos86_scsi / ATA 8.6 copy, Auto, IDE 0 last | Mac OS 8/9 on IDE 0 (Auto) | 89 from IDE 0 |
| same, SCSI 0 last | Mac OS 8/9 on SCSI 0 (Auto) | 89 from SCSI 0 |
| same, 8/9 | Mac OS 8/9 on SCSI 0 | 89 from SCSI 0 |
| same, X | No boot: IDE 0 is 8/9 | refused |
| - / ATA 8.6 copy, 8/9 | Mac OS 8/9 on IDE 0 | 89 from IDE 0 |
| ATA 8.6 copy / macos86_scsi, Auto, IDE 0 last | Mac OS 8/9 on SCSI 0 (Auto) | 89 from SCSI 0 |

- **8/9 ATA disk on IDE 0** (throwaway copy of `old/macos86_full.img`, alone, Auto, start at load): main page
  `Mac OS 8/9 on IDE 0 (Auto)`, CD & HDD page `IDE 0   (X, 8/9 ATA driver)`; launcher booted 8.6 from IDE 0,
  FINDER 73 s, Finder on screen, `macg3_launch.sh shutdown` clean in 21 s, ata R 6501 req, AXI errors 0; no
  refused line (`ata86_ide0_main.png`, `ata86_ide0_finder.png`).
- **`macos86_scsi.img` alone on IDE 0** (Auto): refused at core load and again from the OSD Power key; both times
  the `No boot` message came up with the launcher's reason ("Mac OS Auto: IDE 0 macos86_scsi.img is Mac OS 8/9
  with no ATA driver (Apple_Driver_ATA; a SCSI-only disk: put it on SCSI 0)"), the main page read `No boot: IDE 0
  8/9, no ATA` and ` ! Mac OS was not started` (`refused_popup.png`, `refused_main.png`, `cdhdd_ide0_label.png`).
  First build's title `Mac OS not started` was cut to 9 characters in the message's title bar: now `No boot`.
- MiSTer2 put back: Menu core, `MiSTer.ini`, `config/MacG3.CFG` (0x1150), `MacG3.s0-s3` (SCSI 0
  `macos86_scsi.img`, IDE 0 `MacOSPuma2.img`, CD `OS10.1_Developer_Tools.iso`; mtimes kept) md5 = before,
  `main/` untouched (`MiSTer_MacG3` 1e1a00de, `pram.bin`), test folder and the throwaway image deleted, lock free.
- The three cases left open above, tested 2026-12-22 on MiSTer2 with the kit build (`a53dd9fd`, already in
  `main/`) from a private folder `macg3/osdfu3` (same setup: own launcher test lock, real `board.lock` held
  throughout, `MiSTer.ini main=` pointed there), a throwaway copy of `macos86_scsi.img` on SCSI 0, IDE 0 and CD
  empty; keys through `osdkey.py`, pictures from osdbuf as above:
  - **Restart Mac, new settings refused**: 8.6 session from SCSI 0 (core load, Auto, FINDER 42 s), then System →
    Mac OS = X (main page at once: `Mac OS X? IDE 0 is empty`, `restart_x_before.png`), then Restart Mac. Launcher
    15:48:41 `Restart: Mac OS X needs an image on IDE 0 (OSD Disks), not booting` and `restart: session 9091 killed
    (core #1 stopped)` (the guest cut off, no Shut Down: why the throwaway copy); `No boot` message
    (`restart_refused_popup.png`), main page ` ! Mac OS was not started` (`restart_refused_main.png`). After: core #1
    STOPPED, no run_main.sh / g3disk / macg3_net left, launcher lock free. Next good boot: Mac OS back to Auto,
    Power key: 8.6 from SCSI 0, FINDER 42 s, the ` ! ` line gone.
  - **Load configuration, refused config**: the refused setup (X, SCSI 0 only) saved to an empty config slot (3),
    Mac OS set back to Auto, then, with that good 8.6 session running, Load configuration → 3. MiSTer_MacG3 ran
    `stop` (15:52:10 `stop: session 9767 killed`), set the options, then `power`: 15:52:11 `Power key: Mac OS X needs
    an image on IDE 0 (OSD Disks), not booting`; `No boot` message (`loadcfg_refused_popup.png`), main page line
    (`loadcfg_refused_main.png`), lock free. The config list shows a refused config as `7400/-/- 256M eth0` /
    `* no disk *` although it names a SCSI 0 image (`loadcfg_list.png`; minor, see below).
  - **Late / stepped Linux clock** (ntpd stopped for the test): every refusal in `mkenv` comes before its 60 s clock
    wait, and the watch's timer is `CLOCK_MONOTONIC`, so only the `st_mtime < refuse_since` check
    (`refuse_since = time(NULL) - 1` at watch start) can be hit:
    - Clock at 1970 (Linux refuses a clock earlier than the uptime: `date -s` to 1970-02-01): Power key and core
      load both refused and shown (`clock1970_load_popup.png`). `/media/fat` is exFAT, which stores no time before
      1980: `last_error` got mtime 1980-01-01, later than any 1970 `refuse_since`.
    - Step inside the window (Enter → `why()` is under 0.3 s: the step done by a loop that waits for
      `macg3_launch.sh power` in `ps`, `last_error` not there yet at the step): forward (−2 h → real time, as NTP
      after boot) shown (`clock_fwd_popup.png`). **Backward −1 h and backward −5 s: not shown**: `last_error`'s
      mtime was older than `refuse_since`, the watch skipped it and ran out (osdbuf still the old menu,
      `clock_back_no_popup.png`); the main page ` ! Mac OS was not started` line still shows, since it goes by the
      file being there (`clock_back_main.png`). A backward step of 2 s or more landing in that window hides the
      message. The window is well under a second and ntpd steps a board clock forward after boot, so it is
      unlikely in use. **Fixed** by patch 0007 (below).
  - **Patch 0007** (`macg3-main` 9d38bec, MiSTer_MacG3 `8919314f`; box build, no warnings, osdbuf / osd_size
    addresses as before; 0001-0007 on `5aed6c8` = the branch): the watch takes a snapshot of `last_error` at its start
    (there or not, dev, inode, size, mtime and ctime with ns) and takes any change as the refusal (an empty file:
    next poll). MiSTer2, private `osdfu3` again (same setup, this build in it, not in `main/`), ntpd stopped for the
    steps: core load refused → shown; backward step −1 h inside the window (no `last_error` before) → shown;
    **backward −5 s with an old `last_error` there** (rewritten in place) → shown (`clock_back_fixed_popup.png`);
    no step, old file there → shown; no false message: a good Power key boot with an old `last_error` there (the
    launcher deletes it) and a good Restart Mac of that session gave no message (osdbuf unchanged over 15-18 s),
    FINDER 42 s both, ` ! ` line gone; refused Restart Mac (X, IDE 0 empty) → shown, lock free. MiSTer2 put back as
    above (md5s = before, clock from the Mac, ntpd running, test folder and copy deleted, lock free). Installed on both
    boards' kits 2026-12-22 (user 'Install on kit'; `sw/g3cpu/tests/osd7kit/`, `docs/boards.md`).
  - Found: the launcher's refusal texts still say `(OSD Disks)` (`macg3_launch.sh` lines 114, 119, 127) for the
    page now named `CD & HDD`. Fixed 2026-12-22 (user 'fix the OSD disks text in the launcher'): the three texts say
    `(OSD CD & HDD)` (launcher f33d19cd -> ea1de161; checked with `mkenv` on MiSTer2 from a `/tmp` copy with its own
    slot files: the three refusals and an unchanged 8/9 boot). Installed on both boards' kits 2026-12-22 (`sw/g3cpu/tests/lt7kit/`,
    `docs/boards.md`).
  - MiSTer2 put back: Menu core, `MiSTer.ini`, `MacG3.CFG`, `MacG3.s0-s3` (mtimes kept), `MacG3_cfg1/2.bin` md5 =
    before, `MacG3_cfg3.bin` (test) deleted, `main/` untouched (`MiSTer_MacG3` a53dd9fd, `pram.bin` 1f04e49e),
    clock set from the Mac and ntpd started again (`date` = Mac UTC), test folder and the throwaway image deleted,
    `board.lock` free.

### 7.10 Launcher 9.2.2 NVRAM: template vs saved (2026-12-22)

HANDOFF had "a launcher 9.2.2 boot with no `nvram_<image>.bin` uses the NVRAM template (+3 s)" from §7.4's L vs M note.
Launcher sessions pass `NVF=nvram_<image>.bin` (`nvram_macos922.bin` on MiSTer1), which never exists: run_main.sh
saves NVRAM only at Restart, not at Shut Down (`SDNVSAVE=0`, header), so every launcher boot uses
`nvram_ab_false.bin`. A/B on MiSTer1, kit as of today (core 47b41a0f, MiSTer_MacG3 8919314f, launcher ea1de161),
core-browser load + launcher auto-boot, 9.2.2 from SCSI 0, alternating T S T S T S (S = saved `nvram_922.bin` copied
to `nvram_macos922.bin`, removed after; script `macg3/nvab/nvab.sh`):

| NVRAM | OF ok | FINDER | Shut Down |
|---|---|---|---|
| T: template (as now) | 5 s, 5 s, 5 s | 94, 95, 100 s | 21, 20, 21 s |
| S: saved `nvram_922.bin` | 8 s, 8 s, 8 s | 97, 97, 98 s | 26, 27, 26 s |

The template is the faster one (OF 3 s sooner, Finder about the same or sooner, Shut Down 5 s sooner); the "+3 s"
was the other way round. No launcher change. AXI errors 0 in all six; board back at Menu, lock free.

### 7.11 Core with the IDE 0 text in CONF_STR, patch 0008 (2026-12-23, branch claude/core-ide0-label)

**First build: the comma.** `fpga/MacG3.sv` had `P1-,IDE 0   (X, 8/9 ATA driver);` since §7.9. Core `53f5595e` (seed 5,
setup +0.265 / hold +0.248 ns, 29,860 ALMs) booted 9.2.2 on MiSTer1 (FINDER 100 s, clean Shut Down), but the CD & HDD
page showed `IDE 0   (X`: Main_MiSTer's `substrcpy()` (`user_io.cpp`) splits CONF_STR fields on every `,` (no
escape), and MiSTer_MacG3's rewrite only matched the old `(Mac OS X)` text. Not usable; not kept. The user chose a
comma-free label, `IDE 0   (X / 8/9 ATA drv)`.

**Patch 0008** (`Main_MiSTer` worktree branch `macg3-ide0lbl` `3132dcb` on `macg3-main` 9d38bec; 0006 left as
shipped): `IDE0_LABEL` = `" IDE 0   (X / 8/9 ATA drv)"`; the rewrite still turns the old `(Mac OS X)` of kit cores up
to `47b41a0f` into it and does nothing for newer cores (the text is already the same). MiSTer_MacG3 **`eb585b04`**
(box, gcc 10.2, 0001-0008 `git am` on `5aed6c8` = the branch tree, 0 warnings; osdbuf `0x1e4628`, osd_size
`0x17c5d0`, as 0007).

**Core** (`fpga/MacG3.sv` `P1-,IDE 0   (X / 8/9 ATA drv);`, RTL otherwise = `47b41a0f`'s `35ea928`; box
`~/Development/MacG3-ide0lbl`, full compile at seed 5 then a fitter-only sweep `sweep.sh`, reports in `fpga/seeds/`):

| Seed | 5 | 1 | 2 | 3 | 4 | 6 | 7 | 8 | **9** |
|---|---|---|---|---|---|---|---|---|---|
| Setup (ns) | −0.185 | −0.427 | −0.042 | −0.544 | −0.136 | −0.432 | −0.005 | −0.013 | **+0.011** |
| Hold (ns) | +0.245 | +0.183 | +0.254 | +0.197 | +0.207 | +0.247 | +0.237 | +0.210 | **+0.234** |

**Seed 9 = core `26b23114`** (`fpga/seeds/MacG3_seed9.rbf`): setup +0.011, hold +0.234, recovery +3.899, removal
+1.066 ns, 29,758 ALMs; `fpga/MacG3.qsf` SEED 9. Seed 5 (`c5b349cd`) was tested first at the user's word ('test out
the best one so far') and is not a release core. Every failing or near seed misses only `clk_sys` (the emu PLL);
HDMI passes (+0.036 to +0.59 ns). `report_timing` on seed 9 (`paths.tcl`): the 30 worst paths (+0.011 to +0.252 ns)
all end at DBDMA `m_addr` (bits 4, 18, 25, 29), from DBDMA `stat[1][10/11/15]` and SWIM3 `dma_ready` / `iqn[1]`:
the channel status / device ready -> round-robin pick (`pick_c`) -> `m_addr <= cptr[pick_c]` cone in `E_PICK`,
the same cone as the seed failures of 2026-12-09 (`docs/cdrom_boot.md`) and `ae1f670`. A one-cycle pick register
(E_PICK registers `pick_c`, the next state muxes) would take it off the edge at one clock per DMA unit; `E_XWR`
uses the data captured at pick time, so `dev_ready` / `dev_rdata` would need re-checking in the new state. Not done
here (RTL change, needs the sim and DMA regressions).

**Tests** from a private folder `macg3/ide0lbl` on each board (copy of `main/`'s top-level files + `state/`, this
MiSTer_MacG3 in it, `MiSTer.ini [MacG3] main=` pointed there during the test and put back; the launcher there takes
`board.lock` as in `main/`; script `sw/g3cpu/tests/ide0lbl/t.sh`). `confgrep.py` reads the CONF_STR that MiSTer_MacG3
got from the core (heap: the `P1-,IDE 0` form is only there). Pictures from osdbuf (`osddump.py`, `osdrender.py`):

| Board | Core | CONF_STR from core | CD & HDD page | Boot | Shut Down |
|---|---|---|---|---|---|
| MiSTer1 | `47b41a0f` (kit) | `IDE 0   (Mac OS X)` | `IDE 0   (X / 8/9 ATA drv)` (rewritten) | 9.2.2 SCSI 0, FINDER 99 s | clean 21 s, AXI 0 |
| MiSTer1 | `c5b349cd` | `IDE 0   (X / 8/9 ATA drv)` | same (no rewrite) | 9.2.2 SCSI 0, FINDER 94 s | clean 21 s, AXI 0 |
| MiSTer2 | `c5b349cd` | `IDE 0   (X / 8/9 ATA drv)` | same (no rewrite) | OS X IDE 0 (CD on IDE1), Finder + Dock at 440 s shot, derr 0 | clean 31 s, AXI 0 |
| MiSTer1 | **`26b23114`** (seed 9) | `IDE 0   (X / 8/9 ATA drv)` | same (no rewrite) | 9.2.2 SCSI 0, FINDER 95 s | clean 21 s, AXI 0 |
| MiSTer2 | **`26b23114`** (seed 9) | `IDE 0   (X / 8/9 ATA drv)` | same (no rewrite) | OS X IDE 0 (CD on IDE1), Finder + Dock at 440 s shot, derr 0 | clean 31 s, AXI 0 |

Both boards put back: Menu core, `MiSTer.ini` / `MacG3.s0-s3` / `MacG3.CFG` md5 = before, `main/` untouched, lock
free. **Installed on both kits 2026-12-23** (user 'Install on kit'; `sw/g3cpu/tests/ide0kit/`, `docs/boards.md`):
core `26b23114`, MiSTer_MacG3 `eb585b04`. One `osdkey.py` Enter was lost (new uinput device not picked up yet): dump after each key and repeat if needed.

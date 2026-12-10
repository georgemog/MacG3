# OSD menu and the menu-runnable core (2026-12-10)

Picking **Computer → MacG3** in the MiSTer OSD boots Mac OS, with no ssh. The disks, the Mac OS to start and the
machine options come from the core's OSD. This design follows the Minimig/BigMig cores: a menu with pages, plus a
core-specific Main_MiSTer that starts and stops the CPU on core #1. (HANDOFF §6.01 items 2 and 3.)

## 1. The menu

```
MacG3
 Disks                      >      SCSI 0: macos922.img      (slot 0, hard disk, SCSI ID 0)
                                   IDE 0: MacOSPuma2.img     (slot 1, hard disk, ATA IDE0)
                                   CD-ROM: puma101.iso       (slot 2)
                                   CD-ROM bus  SCSI ID 3 / IDE1 (ATAPI)
                                   Floppy: -                 (slot 3, raw 1.44 MB / 720 KB)
 System                     >      Mac OS      Auto / 8 / 9 / X
                                   Boot from   Hard disk / CD-ROM
                                   CPU         Auto / G3 (750) / G4 (7400)
                                   RAM         128 MB / 256 MB / 64 MB
                                   Ethernet    eth0 / eth1 / tun / Off
                                   (Applies at the next boot)
 Monitor     13in RGB 640x480 / MultiScan 17in / MultiScan 21in / VGA-SVGA   (applies at restart)
 Start Mac OS at load   Yes / No
 Power key
 Restart Mac
```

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
| [14] | Start Mac OS at load: No | macg3_launch.sh `start` |
| R[16] | Power key (closes the OSD, so the Mac's Shut Down dialog shows) | MiSTer_MacG3 → `macg3_launch.sh power` |
| R[17] | Restart Mac | MiSTer_MacG3 → `macg3_launch.sh restart` |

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
(OS X a G3 750, 8/9 a G4 7400). A Mac OS 8/9 disk on IDE 0 is not supported by the launcher.

## 2. How Mac OS starts and stops

```
OSD: Computer -> MacG3            stock Main_MiSTer (/media/fat/MiSTer)
  MacG3.txt -> reboot maxcpus=1     loads the core, reads MiSTer.ini, finds [MacG3] main=macg3/main/MiSTer_MacG3
                                    -> execs MiSTer_MacG3 (same arguments, no FPGA reprogram)
MiSTer_MacG3 (this core only)     user_io_init: mounts config/MacG3.s0-s3 again
  3 s later                       -> macg3_launch.sh start
                                     reads the OSD (seam 0x94) + slot files -> run_main.sh NOLOAD=1 MGL=- ...
                                     session = own process group, holds board.lock
OSD: Power key                    -> macg3_launch.sh power: ADB power key (Mac OS Shut Down dialog), or boot
OSD: Restart Mac                  -> macg3_launch.sh restart: core #1 stopped, boot again
Mac OS: Shut Down                 run_main.sh ends (Cuda POWER_DOWN, chipset held in reset): Power key boots again
Mac OS: Restart                   run_main.sh boots again (MAXBOOTS 1000)
OSD: any core / MGL / menu.rbf,   MiSTer_MacG3: fpga_load_rbf / reboot / app_restart -> macg3_launch.sh stop
     load_core, MacG3 again          (synchronous, before anything touches the FPGA or the bridges): PRAM saved,
                                     core #1 stopped, the session group killed; then the load goes on. The next
                                     core's user_io_init execs the stock MiSTer again (no main= for it)
```

**No bridge access during a core load.** The stop runs inside Main_MiSTer before the load starts. Main_MiSTer
does nothing else meanwhile, so no LW access can overlap the load. The start runs 3 s after the MiSTer_MacG3
process started. A process starts only once a load has finished (every core load re-executes Main_MiSTer), so the
"CORENAME + 5 s" guess is not needed. After its stop, MiSTer_MacG3 never touches the core again (`left` flag).
This matters because CORENAME is still MacG3 until the new process starts.

**`MacG3.txt` keeps working.** Picking the `.rbf` reboots Linux with `maxcpus=1` as before; the stop runs first
(the hook is at the top of `fpga_load_rbf`, before the `.txt` reboot path). MGL and `load_core` loads do not reboot.
The launcher's run_main.sh takes cpu1 offline itself (hotplug), as before.

**Idle.** MiSTer_MacG3 gives the input `poll()` a 20 ms timeout while idle, and runs flat out for 200 ms after any
image seek (hps_io disk or floppy). This is the `mmidle.so` preload built in (docs/main_mister.md), so the launcher
runs run_main.sh with `MMIDLE=0`. A Main_MiSTer that still has the preload (`LD_PRELOAD` survives the exec) is
harmless.

**Environment.** Main_MiSTer can carry a shell's variables: run_main.sh's MMIDLE restart starts it from an ssh
shell, which once left `SECS=240` and `OS=86` in its environment. run_main.sh honours those (and `RESTORE=1`
would copy a 4 GB image). So MiSTer_MacG3 runs the launcher with a fixed `PATH`/`HOME`, and the launcher
re-executes itself under `env -i`.

**Scripted runs.** Without the `[MacG3]` section nothing changes: stock Main_MiSTer, run_main.sh over ssh as
before. With it, a session holds `board.lock`, and `start` stands down when the lock is already held (a scripted
run). The stop hook also stops core #1 and kills `g3disk`/`macg3_net` of a scripted run before a core load: such a
run must never be left polling the bridges across a reprogram. MiSTer_MacG3's process name is not `MiSTer`, so
run_main.sh's MMIDLE restart finds no Main_MiSTer and keeps it.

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

**Not done (would need more Main_MiSTer code):** Minimig-style named config slots (Save/Load config 1–N).
Instead, MGL files act as named setups: each one picks the disks, and Mac OS = Auto picks the OS from them. A
Minimig-style one-page drive list with eject/insert keys was also not done: the stock generic menu with pages is close.

## 4. Install (board)

Folder `/media/fat/macg3/main` (the kit), or a test folder:

1. `MiSTer_MacG3` (built from `sw/main_mister/*.patch`, §5), `macg3_launch.sh`, the updated `run_main.sh`, plus the
   kit files (`g3core`, `g3disk`, `macg3_net`, `g3mem.ko`, `lowmem`, `dfa_alert.py`, `jitrom.bin`,
   `nvram_ab_false.bin`, `nvram_osx.bin`, `xpram_beige.bin`, `pram.bin`); the ROM at `../p1/beige.rom`.
2. The core as `_Computer/MacG3.rbf`, with `MacG3.txt` (`maxcpus=1`) next to it.
3. `/media/fat/MiSTer.ini`, an extra section (MiSTer.ini sections match the core name, so this affects only MacG3):
   ```ini
   [MacG3]
   main=macg3/main/MiSTer_MacG3
   ```
4. In the OSD: Disks → mount the hard disk image(s) (and a CD or floppy), System → Mac OS / RAM / ..., then System
   page → Save settings. Next time, Computer → MacG3 boots straight to Mac OS.

Undo: delete the `[MacG3]` section (stock Main_MiSTer, run_main.sh over ssh as before).

**Replace `MiSTer_MacG3` only while another core is loaded** (stock Main_MiSTer running). A running Main_MiSTer
re-executes its own binary at every core load (`/proc/self/exe`). If the file was replaced under it, that exec
fails, and Main_MiSTer's fallback is a cold reboot into the Menu core (seen on MiSTer2, 2026-12-10 16:22).

Logs: `logs/launch.log` (one line per start/stop/power/restart), `logs/session_<date>.log` (run_main.sh), and
run_main.sh's own `progress.txt`, `tty.N.log`, `run.N.log`.

## 5. Building MiSTer_MacG3

Main_MiSTer Release 20261203 (`5aed6c8`) plus `sw/main_mister/0001-*.patch` and `0002-*.patch`. The patches add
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

## 7. Results (MiSTer2, 2026-12-10)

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

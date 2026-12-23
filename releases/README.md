# MacG3 releases (2026-12-23)

| File | MD5 | What |
|---|---|---|
| `MacG3_20261223.rbf` | `26b2311477646a2ff6e4b12ad2f58cee` | FPGA core (built 2026-12-23: `fpga/` + `rtl/` as in this commit, OSD IDE 0 label `IDE 0   (X / 8/9 ATA drv)` in CONF_STR, Quartus 17.0, fitter seed 9, 29,758 ALMs, setup +0.011 ns, hold +0.234 ns; named `MacG3_26b23114.rbf` on the boards) |
| `MacG3_kit_20261223b.tar.gz` | `afbd9622488fa5e42c365e66cb88ef64` | everything else: `MiSTer_MacG3`, firmware, launcher, tools, templates, MGLs, `_Computer/MacG3.txt` (paths relative to `/media/fat`) |
| `install_macg3.sh` | `6e6aeff344e94c39c4af96ae7a896d62` | installer: puts the core and the kit in place on the MiSTer |

## Install

Copy the three files to one folder on the MiSTer (e.g. `/media/fat/macg3_install/`), load any core but MacG3 (the
menu is fine), and run as root over ssh:

```sh
cd /media/fat/macg3_install && sh install_macg3.sh
```

The script:

1. checks the MD5 of the core, the bundle and every file in it (`macg3/main/KIT_MD5SUMS`), and refuses to run while
   the MacG3 core or `MiSTer_MacG3` is loaded, a Mac OS session runs, or `macg3/board.lock` is held;
2. copies the core to `/media/fat/_Computer/MacG3.rbf` and `/media/fat/macg3/main/MacG3_20261223.rbf` (the name the
   MGLs load), `MacG3.txt` next to the first, and the kit to `/media/fat/macg3/main/`;
3. adds the `[MacG3]` section to `/media/fat/MiSTer.ini` if there is none (`main=macg3/main/MiSTer_MacG3`, plus
   `waitmount=/media/usb0` when a USB drive is mounted);
4. creates `/media/fat/macg3/p1/` and lists what is still missing: the ROM (`p1/beige.rom`, see the top-level
   README "The ROM"), `g3mem.ko` built for your kernel, and `nvram_osx.bin` for Mac OS X.

Every file it replaces is copied to `/media/fat/macg3/backup/install_<date>/` first, and the files it adds are listed
there in `NEW_FILES.txt`. It does not touch `pram.bin`, `nvram_*.bin`, logs, the OSD settings or disk images.
`ROOT=<dir> sh install_macg3.sh` installs into another folder instead (a dry run); `NOINI=1` leaves `MiSTer.ini`
alone.

Undo (another core loaded): copy the files in that folder back to the same places under `/media/fat`, then delete the
files listed in its `NEW_FILES.txt` (they were not there before), e.g.

```sh
cd /media/fat && B=macg3/backup/install_<date>
cp -a $B/_Computer $B/macg3 . 2>/dev/null
xargs rm -f < $B/NEW_FILES.txt
```

If the installer added the `[MacG3]` section, the old `MiSTer.ini` is in that folder too.

Then: ROM and `g3mem.ko` in place, disk images on the MiSTer, pick **Computer → MacG3** and mount a disk in the OSD
(top-level `README.md`, "Installing on a MiSTer").

Tested 2026-12-22 on MiSTer1 into a scratch folder (`ROOT=/tmp/...`): fresh install (20 files, MD5s right,
`MiSTer.ini` section added once), re-run (20 replaced and backed up; `pram.bin`, `g3mem.ko` and `MiSTer.ini` kept;
no TODO with ROM and module present), damaged bundle (refused before any change), undo (`NEW_FILES.txt`). On the real
`/media/fat` of MiSTer1 (2026-12-22): refused with the MacG3 core loaded and with `board.lock` held (nothing written),
installed and booted 9.2.2 to the Finder, undone md5-exact. Its process checks match a program's argv[0] or a shell's
script, not any command line that merely names `MiSTer_MacG3` or `run_main.sh` (2026-12-23). This bundle (2026-12-23, core
`26b23114`, MiSTer_MacG3 `eb585b04`) on MiSTer1 into a scratch folder: fresh install 20 files, kit check 0 failures,
re-run 20 replaced (`pram.bin` kept, `MiSTer.ini` section added once), a cut bundle refused with nothing written.

## Bundle contents

The files installed in `/media/fat/macg3/main/` on both of the author's boards on 2026-12-23 (copied from the
boards; the MGLs name the core `MacG3_20261223` instead of the boards' `MacG3_26b23114`). Kit change history:
`docs/boards.md`.

| File | MD5 | What | Source |
|---|---|---|---|
| `_Computer/MacG3.txt` | `41ed21518d5dd08bfe757ab1e0839336` | boot args next to the core (`maxcpus=1`: leaves CPU core #1 to the PowerPC) | kit |
| `macg3/main/MiSTer_MacG3` | `eb585b049dfeeaae7cd0ca2f2bb502b6` | Main_MiSTer for this core only (`MiSTer.ini` `[MacG3] main=`) | Main_MiSTer Release 20261203 + `sw/main_mister/0001-0008`, Arm GNU 10.2 |
| `macg3/main/macg3_launch.sh` | `ea1de161e3c810be4b9c27cc19bd2f22` | launcher: boots Mac OS from the OSD settings and mounted disks | `sw/g3cpu/tests/macg3_launch.sh` |
| `macg3/main/run_main.sh` | `8e9d7fd4883b110833cef3bd51217ba8` | kit run script (launcher back end, scripted runs) | `sw/g3cpu/tests/run_main.sh` |
| `macg3/main/g3ossniff.py` | `4deb77f00fd10c36fdb30b0a9174bc80` | disk OS check (`osx` / `89` / `none` / `?`; `--ata`) | `sw/g3cpu/tests/g3ossniff.py` |
| `macg3/main/jitrom.bin` | `895b2ae285409c6146dbb3807654c75d` | core #1 bare-metal PowerPC 750 firmware (ARMv7 JIT, ROM flavour, BE8) | f6: PearPC 2e27a1f + `patches/` through jit/0284, Arm GNU 10.2 |
| `macg3/main/g3core` | `281046e889af6c93bb0553e617083e3a` | core #1 loader / control CLI (also ADB input) | `sw/g3cpu/tools/g3core`, Linaro 6.5 static |
| `macg3/main/g3disk` | `e7f62edb422af8004953c018d89dabaf` | disk server (SCSI, IDE, ATAPI CD, floppy) through the DDR block engine | `sw/g3cpu/tools/g3disk`, Linaro 6.5 static |
| `macg3/main/macg3_net` | `b0a7191fb0d0784b31a7c36af51e2753` | BMac Ethernet bridge (eth0 / eth1 / tap0) | `sw/g3cpu/tools/macg3_net`, Linaro 6.5 static |
| `macg3/main/lowmem` | `dd8f6fc6991926e6c93ef59a76a5359e` | guest low-memory reader (Finder detection) | `sw/g3cpu/tools/lowmem.c`, Linaro 6.5 static |
| `macg3/main/mmidle.so` | `b0547a75c9afa67cf705506137c7edab` | idle shim for the stock Main_MiSTer (scripted runs without the `MiSTer.ini` section) | `sw/g3cpu/tools/mmprobe/mmidle.c` |
| `macg3/main/dfa_alert.py` | `a4fc8a0d71518b0a1d36ef810506d4a1` | presses Return on the finished Disk First Aid alert | `sw/g3cpu/tests/dfa_alert.py` |
| `macg3/main/nvram_ab_false.bin` | `ae483c19549431fadfceef6105a15a1d` | NVRAM template (Open Firmware block only, `auto-boot? false`) | `sw/g3cpu/tools/nvram_gen.py` |
| `macg3/main/xpram_beige.bin` | `a985cde7807727dfaafd880b61339959` | Mac OS PRAM block used while a CD is in the drive (startup device) | `sw/g3cpu/tools/xpram_beige.bin` |
| `macg3/main/macg3_main_922.mgl` | `443a113d999c86ed1e28ae24034dbd2b` | MGL: Mac OS 9.2.2 disk on SCSI 0 (edit the path) | kit |
| `macg3/main/macg3_main_86.mgl` | `3784156a31624e0b2a4da2d0856095e3` | MGL: Mac OS 8.6 disk on SCSI 0 (edit the path) | kit |
| `macg3/main/macg3_main_osx.mgl` | `66a40ba49f3f03019912f1d24222558c` | MGL: Mac OS X 10.1 disk on IDE 0 (edit the path) | kit |

Not included: the Apple ROM, disk images, `pram.bin` / `nvram_<image>.bin` (written by the kit at Shut Down),
`nvram_osx.bin` (holds Apple's Old World Open Firmware patch from your own Mac OS X disk; build it with
`sw/g3cpu/tools/nvram_gen.py`, `docs/boards.md`) and `g3mem.ko` (kernel-specific: build it for your MiSTer kernel
with `sw/kernel/g3mem/build.sh`).

Checked on both boards with these files (2026-12-23, `docs/boards.md`, after the IDE 0 label install: core
`26b23114`, MiSTer_MacG3 patch 0008; the MGLs then named the core `MacG3_26b23114`): MiSTer1 Mac OS 9.2.2 from
SCSI 0, Finder at 95 s, clean Shut Down 21 s; MiSTer2 Mac OS X 10.1 from IDE 0 running at 240 s, clean Shut Down
31 s; AXI errors 0; OSD CD & HDD page shows `IDE 0   (X / 8/9 ATA drv)`.

`jitrom.bin` is the board build and carries four build-path strings (`__FILE__`); the public release
(`BeigeMacG3_MiSTer`) ships a rebuild from its own tree without them, same JIT. A file here and the matching
source in this commit can differ only where `docs/boards.md` says so.

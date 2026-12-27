# MacG3 releases (2026-12-27)

| File | MD5 | What |
|---|---|---|
| `MacG3_20261227.rbf` | `4ed06e33def557e824e03f63c0bd4e73` | FPGA core (built 2026-12-26: `fpga/` + `rtl/` as in this commit, OSD CD changes reach Mac OS through `macg3_blk` CFG bit 2 (`docs/cdrom_boot.md` §5), Rage Pro CONFIG_CNTL [13:4] returns BAR0's address so Mac OS X 10.2's ATIRagePro.kext gets a correct VRAM descriptor (`docs/jaguar.md`), DBDMA channel pick registered (`docs/phase2.md` §14), OSD IDE 0 label `IDE 0   (X / 8/9 ATA drv)` in CONF_STR, Quartus 17.0, fitter seed 9, 30,366 ALMs, worst setup +0.575 ns, hold +0.208 ns; named `MacG3_4ed06e33.rbf` on the boards) |
| `MacG3_kit_20261227.tar.gz` | `3e8c45b80f30b7f4c29a3dc287c387e5` | everything else: `MiSTer_MacG3`, firmware, launcher, tools, templates, MGLs, `_Computer/MacG3.txt` (paths relative to `/media/fat`) |
| `install_macg3.sh` | `ad68b410726b15f7ce11c410427156bd` | installer: puts the core and the kit in place on the MiSTer |

## Install

Copy the three files to one folder on the MiSTer (e.g. `/media/fat/macg3_install/`), load any core but MacG3 (the
menu is fine), and run as root over ssh:

```sh
cd /media/fat/macg3_install && sh install_macg3.sh
```

The script:

1. checks the MD5 of the core, the bundle and every file in it (`macg3/main/KIT_MD5SUMS`), and refuses to run while
   the MacG3 core or `MiSTer_MacG3` is loaded, a Mac OS session runs, or `macg3/board.lock` is held;
2. copies the core to `/media/fat/_Computer/MacG3.rbf` and `/media/fat/macg3/main/MacG3_20261227.rbf` (the name the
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
script, not any command line that merely names `MiSTer_MacG3` or `run_main.sh` (2026-12-23). The 2026-12-23 bundle (core
`26b23114`, MiSTer_MacG3 `eb585b04`) on MiSTer1 into a scratch folder: fresh install 20 files, kit check 0 failures,
re-run 20 replaced (`pram.bin` kept, `MiSTer.ini` section added once), a cut bundle refused with nothing written.
The 2026-12-24 bundle (core `142fa5c3`): its public-release twin (same files except `MiSTer_MacG3`, rebuilt from
the release tree) passed the same installer checks on MiSTer1 and a 9.2.2 boot from its files (`docs/release_repo.md`
§21). This bundle (2026-12-26, core `04089f83`): the 2026-12-24 bundle with the three MGLs naming `MacG3_20261226`;
`KIT_MD5SUMS` 0 failures here (`docs/release_repo.md` §22). This bundle (2026-12-27, core
`4ed06e33`): `g3disk` `e57b48df`, `run_main.sh` `171487b6`, `jitrom.bin` `0796417e` (jit/0291) and the MGLs naming
`MacG3_20261227`; its public twin passed the installer checks on MiSTer1 (`docs/release_repo.md` §23).

## Bundle contents

The files installed in `/media/fat/macg3/main/` on both of the author's boards on 2026-12-26 (copied from the
boards; the MGLs name the core `MacG3_20261227` instead of the boards' `MacG3_4ed06e33`). Kit change history:
`docs/boards.md`.

| File | MD5 | What | Source |
|---|---|---|---|
| `_Computer/MacG3.txt` | `41ed21518d5dd08bfe757ab1e0839336` | boot args next to the core (`maxcpus=1`: leaves CPU core #1 to the PowerPC) | kit |
| `macg3/main/MiSTer_MacG3` | `eb585b049dfeeaae7cd0ca2f2bb502b6` | Main_MiSTer for this core only (`MiSTer.ini` `[MacG3] main=`) | Main_MiSTer Release 20261203 + `sw/main_mister/0001-0008`, Arm GNU 10.2 |
| `macg3/main/macg3_launch.sh` | `ea1de161e3c810be4b9c27cc19bd2f22` | launcher: boots Mac OS from the OSD settings and mounted disks | `sw/g3cpu/tests/macg3_launch.sh` |
| `macg3/main/run_main.sh` | `171487b65292163db9638de60a136c1e` | kit run script (launcher back end, scripted runs) | `sw/g3cpu/tests/run_main.sh` |
| `macg3/main/g3ossniff.py` | `4deb77f00fd10c36fdb30b0a9174bc80` | disk OS check (`osx` / `89` / `none` / `?`; `--ata`) | `sw/g3cpu/tests/g3ossniff.py` |
| `macg3/main/jitrom.bin` | `0796417e60adce6807659d4e8510630e` | core #1 bare-metal PowerPC 750 firmware (ARMv7 JIT, ROM flavour, BE8) | nv1: PearPC 2e27a1f + `patches/` through jit/0291, Arm GNU 10.2 |
| `macg3/main/g3core` | `281046e889af6c93bb0553e617083e3a` | core #1 loader / control CLI (also ADB input) | `sw/g3cpu/tools/g3core`, Linaro 6.5 static |
| `macg3/main/g3disk` | `e57b48dfe24c3d37332d367b65657a68` | disk server (SCSI, IDE, ATAPI CD, floppy) through the DDR block engine | `sw/g3cpu/tools/g3disk`, Linaro 6.5 static |
| `macg3/main/macg3_net` | `b0a7191fb0d0784b31a7c36af51e2753` | BMac Ethernet bridge (eth0 / eth1 / tap0) | `sw/g3cpu/tools/macg3_net`, Linaro 6.5 static |
| `macg3/main/lowmem` | `dd8f6fc6991926e6c93ef59a76a5359e` | guest low-memory reader (Finder detection) | `sw/g3cpu/tools/lowmem.c`, Linaro 6.5 static |
| `macg3/main/mmidle.so` | `b0547a75c9afa67cf705506137c7edab` | idle shim for the stock Main_MiSTer (scripted runs without the `MiSTer.ini` section) | `sw/g3cpu/tools/mmprobe/mmidle.c` |
| `macg3/main/dfa_alert.py` | `a4fc8a0d71518b0a1d36ef810506d4a1` | presses Return on the finished Disk First Aid alert | `sw/g3cpu/tests/dfa_alert.py` |
| `macg3/main/nvram_ab_false.bin` | `ae483c19549431fadfceef6105a15a1d` | NVRAM template (Open Firmware block only, `auto-boot? false`) | `sw/g3cpu/tools/nvram_gen.py` |
| `macg3/main/xpram_beige.bin` | `a985cde7807727dfaafd880b61339959` | Mac OS PRAM block used while a CD is in the drive (startup device) | `sw/g3cpu/tools/xpram_beige.bin` |
| `macg3/main/macg3_main_922.mgl` | `603836a9c22c81b47353e03d3af8ab93` | MGL: Mac OS 9.2.2 disk on SCSI 0 (edit the path) | kit |
| `macg3/main/macg3_main_86.mgl` | `2f064dbf599cef07305cba8dd8b3fd0e` | MGL: Mac OS 8.6 disk on SCSI 0 (edit the path) | kit |
| `macg3/main/macg3_main_osx.mgl` | `2f617313c6abc223051ec8ba38a17e48` | MGL: Mac OS X 10.1 disk on IDE 0 (edit the path) | kit |

Not included: the Apple ROM, disk images, `pram.bin` / `nvram_<image>.bin` (written by the kit at Shut Down),
`nvram_osx.bin` (holds Apple's Old World Open Firmware patch from your own Mac OS X disk; build it with
`sw/g3cpu/tools/nvram_gen.py`, `docs/boards.md`; for Mac OS X 10.2 with its ATI driver, then add the BAR2 patch
with `sw/g3cpu/tools/jaguar/atibar2.py`, `docs/jaguar.md`) and `g3mem.ko` (kernel-specific: build it for your MiSTer kernel
with `sw/kernel/g3mem/build.sh`).

Checked on both boards with these files (2026-12-26 evening, `docs/boards.md`, jaguar-followups kit, core `4ed06e33`,
MGLs naming `MacG3_4ed06e33`): MiSTer1 Mac OS 9.2.2 Finder at 100 s, Shut Down 31 s; MiSTer2 Mac OS 8.6 Finder at
42 s, Shut Down 21 s, Mac OS X 10.2 clean Shut Down 42 s; AXI errors 0; firmware lock-step 100 M instructions clean
on 9.2.2 and 8.6; an OSD disc change mounted the new CD in Mac OS 9.2.2 (`docs/cdrom_boot.md` §5). Before
(2026-12-26, after the Jaguar ATI install: core
`04089f83`; the MGLs then named the core `MacG3_04089f83`): MiSTer1 Mac OS 9.2.2 from SCSI 0, Finder at 97 s, clean
Shut Down 22 s; MiSTer2 Mac OS X 10.1 from IDE 0, Dock at ~247 s, clean Shut Down 31 s, and Mac OS X 10.2 with
ATIRagePro 1.2 loaded (BAR2-patched `nvram_osx.bin`), clean Shut Down 41 s; AXI errors 0. The previous core
`142fa5c3` passed 8.6 from SCSI 0 with the SCSI CD, a floppy mount and write, and OS X with the Developer Tools CD
(`docs/phase2.md` §14); `04089f83` changes only the Rage Pro CONFIG_CNTL read (8.6 Finder 42 s, `docs/jaguar.md`).

`jitrom.bin` is the board build and carries four build-path strings (`__FILE__`); the public release
(`BeigeMacG3_MiSTer`) ships a rebuild from its own tree without them, same JIT. A file here and the matching
source in this commit can differ only where `docs/boards.md` says so.

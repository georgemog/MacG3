# MacG3 kit snapshot (2026-12-22)

The files installed in `/media/fat/macg3/main/` on both of the author's boards (MiSTer1, MiSTer2) on 2026-12-22,
copied from the boards, plus `MacG3.txt` from `/media/fat/_Computer/`. Install steps: the top-level `README.md`,
"Installing on a MiSTer". History of every kit change: `docs/boards.md`.

Not included: the Apple ROM, disk images, `pram.bin` / `nvram_<image>.bin` (written by the kit at Shut Down),
`nvram_osx.bin` (holds Apple's Old World Open Firmware patch from your own Mac OS X disk; build it with
`sw/g3cpu/tools/nvram_gen.py`, `docs/boards.md`) and `g3mem.ko` (kernel-specific: build it for your MiSTer kernel
with `sw/kernel/g3mem/build.sh`).

| File | MD5 | What | Source |
|---|---|---|---|
| `MacG3_47b41a0f.rbf` | `47b41a0f28001a63c7becd3f9b6c3ada` | FPGA core (copy to `_Computer/MacG3.rbf` and keep this name in `macg3/main/` for the MGLs) | main 453f3da, Quartus 17.0, fitter seed 5: 29,672 ALMs, setup +0.203 ns, hold +0.189 ns |
| `MacG3.txt` | `41ed21518d5dd08bfe757ab1e0839336` | boot args next to the core (`maxcpus=1`: leaves CPU core #1 to the PowerPC) | kit |
| `MiSTer_MacG3` | `a53dd9fd2a7f1a2d1ed6da1cedd1e539` | Main_MiSTer for this core only (`MiSTer.ini` `[MacG3] main=`) | Main_MiSTer Release 20261203 + `sw/main_mister/0001-0006`, Arm GNU 10.2 |
| `macg3_launch.sh` | `f33d19cdd84215c20f7aaed12e504d94` | launcher: boots Mac OS from the OSD settings and mounted disks | `sw/g3cpu/tests/macg3_launch.sh` |
| `run_main.sh` | `8e9d7fd4883b110833cef3bd51217ba8` | kit run script (launcher back end, scripted runs) | `sw/g3cpu/tests/run_main.sh` |
| `g3ossniff.py` | `4deb77f00fd10c36fdb30b0a9174bc80` | disk OS check (`osx` / `89` / `none` / `?`; `--ata`) | `sw/g3cpu/tests/g3ossniff.py` |
| `jitrom.bin` | `895b2ae285409c6146dbb3807654c75d` | core #1 bare-metal PowerPC 750 firmware (ARMv7 JIT, ROM flavour, BE8) | f6: PearPC 2e27a1f + `patches/` through jit/0284, Arm GNU 10.2 |
| `g3core` | `281046e889af6c93bb0553e617083e3a` | core #1 loader / control CLI (also ADB input) | `sw/g3cpu/tools/g3core`, Linaro 6.5 static |
| `g3disk` | `e7f62edb422af8004953c018d89dabaf` | disk server (SCSI, IDE, ATAPI CD, floppy) through the DDR block engine | `sw/g3cpu/tools/g3disk`, Linaro 6.5 static |
| `macg3_net` | `b0a7191fb0d0784b31a7c36af51e2753` | BMac Ethernet bridge (eth0 / eth1 / tap0) | `sw/g3cpu/tools/macg3_net`, Linaro 6.5 static |
| `lowmem` | `dd8f6fc6991926e6c93ef59a76a5359e` | guest low-memory reader (Finder detection) | `sw/g3cpu/tools/lowmem.c`, Linaro 6.5 static |
| `mmidle.so` | `b0547a75c9afa67cf705506137c7edab` | idle shim for the stock Main_MiSTer (scripted runs without the `MiSTer.ini` section) | `sw/g3cpu/tools/mmprobe/mmidle.c` |
| `dfa_alert.py` | `a4fc8a0d71518b0a1d36ef810506d4a1` | presses Return on the finished Disk First Aid alert | `sw/g3cpu/tests/dfa_alert.py` |
| `nvram_ab_false.bin` | `ae483c19549431fadfceef6105a15a1d` | NVRAM template (Open Firmware block only, `auto-boot? false`) | `sw/g3cpu/tools/nvram_gen.py` |
| `xpram_beige.bin` | `a985cde7807727dfaafd880b61339959` | Mac OS PRAM block used while a CD is in the drive (startup device) | `sw/g3cpu/tools/xpram_beige.bin` |
| `macg3_main_922.mgl` | `c134e90859e5d61900a263f71af28a04` | MGL: Mac OS 9.2.2 disk on SCSI 0 (edit the path) | kit |
| `macg3_main_86.mgl` | `1536f22f17dcd3035ec3103572263887` | MGL: Mac OS 8.6 disk on SCSI 0 (edit the path) | kit |
| `macg3_main_osx.mgl` | `35c26b463143837f6f0bcabe23d54334` | MGL: Mac OS X 10.1 disk on IDE 0 (edit the path) | kit |

Checked on both boards with exactly these files (2026-12-22, `docs/boards.md`): MiSTer1 Mac OS 9.2.2 from SCSI 0,
Finder at 95 s, clean Shut Down; MiSTer2 Mac OS X 10.1 from IDE 0 running at 240 s, clean Shut Down; AXI errors 0.

`jitrom.bin` is the board build and carries four build-path strings (`__FILE__`); the public release
(`BeigeMacG3_MiSTer`) ships a rebuild from its own tree without them, same JIT. A file here and the matching
source in this commit can differ only where `docs/boards.md` says so.

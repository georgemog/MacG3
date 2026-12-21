# MacG3 — Beige Power Mac G3 for MiSTer (development repository)

A MiSTer (DE10-Nano) core for the **Power Macintosh G3 desktop/minitower** (Beige, "Gossamer", Old World ROM) with
its onboard **ATI 3D Rage Pro**. Mac OS 8.6, Mac OS 9.2.2 and Mac OS X 10.1 boot to the desktop from Apple's own
ROM. There's no high-level emulated firmware.

This is the **development repository**: RTL, the CPU emulator patch series, firmware, board tools, simulation, test
scripts and the full design and progress notes. The public release is
[BeigeMacG3_MiSTer](https://github.com/georgemog/BeigeMacG3_MiSTer). It's built from this tree by a scrub-sync
(`docs/release_repo.md`) and has its own README with the user install guide.

**No Apple ROM or Apple software is in this repository** (`sw/ROM/` and `sw/disks/` are git-ignored). Running Mac OS
needs your own 4 MB Beige G3 ROM image (`79D68D63`) and your own Mac OS installation on a disk image.

## How it works

```
 DE10-Nano
 ┌───────────────────────────── HPS (dual Cortex-A9) ─────────────────────────────┐
 │ core #0: Linux + Main_MiSTer        core #1: bare-metal PowerPC 750             │
 │  MiSTer_MacG3 (OSD, launcher hooks)  PearPC CPU core + ARMv7 JIT (jitrom.bin)    │
 │  macg3_launch.sh / run_main.sh       guest RAM cached in HPS DDR (g3mem.ko)      │
 │  g3disk (disk server), macg3_net                                                 │
 └──────────────┬──────────────────────────────────┬─────────────────────────────────┘
                │ LW bridge "seam" (control, OSD)   │ H2F: CPU bus cycles; F2H/ACP: DBDMA + IRQ
 ┌──────────────┴──────────────────────────────────┴───────── Cyclone V FPGA ──────┐
 │ Grackle host bridge · Heathrow I/O: MESH SCSI, ATA/ATAPI (IDE0/IDE1), SWIM3,     │
 │ ESCC, AWACS audio, BMac Ethernet, Cuda (ADB/PRAM/RTC), NVRAM, DBDMA, PIC         │
 │ ATI Rage Pro (2D engine, CRTC, VRAM) → HDMI                                      │
 └──────────────────────────────────────────────────────────────────────────────────┘
```

- **Only the CPU is emulated.** The PowerPC 750 runs on the second ARM core. It starts from PearPC's generic
  interpreter at a pinned commit, carried as a numbered patch series that adds a bus seam, 750 SPRs and exceptions,
  a freestanding build and an ARMv7 JIT.
- **Everything else is RTL** in `rtl/`, shared by the Quartus build and the Verilator simulation.
- Disk images are served from Linux (`g3disk`, through a DDR block engine); Ethernet is bridged to the MiSTer's
  `eth0` (`macg3_net`).
- `MiSTer_MacG3` is a patched Main_MiSTer that this core alone switches to through a `MiSTer.ini` section. It
  provides a Minimig-style OSD and starts and stops Mac OS through the board launcher.

## Status (2026-12-21)

| | |
|---|---|
| Kit core | `47b41a0f` (both boards); firmware `jitrom.bin` `895b2ae2` (JIT round 17) |
| Mac OS 9.2.2 | Finder ~95-100 s from SCSI 0; CD on SCSI ID 3 or ATAPI on IDE1 |
| Mac OS 8.6 | Finder ~42 s from SCSI 0; also from IDE 0 for disks with an ATA driver (`Apple_Driver_ATA`) |
| Mac OS X 10.1 | Dock ~155-170 s from IDE 0; installer CD boots from ATAPI on IDE1 |
| Devices | Rage Pro 2D (QuickDraw acceleration with the ATI driver), AWACS sound out, BMac Ethernet, SWIM3 floppy (raw images), ADB keyboard/mouse |
| Limits | one CPU; 64/128/256 MB guest RAM; no Rage Pro 3D; no sound input, CD audio or GCR floppies |

The current state, open items and rules for new work are in [`docs/HANDOFF.md`](docs/HANDOFF.md). The running log of
decisions and results is [`.agents/progress.md`](.agents/progress.md) (append-only).

## Repository layout

| Path | Contents |
|---|---|
| `rtl/` | Chipset RTL: `grackle.v`, `heathrow_top.v`, `mesh.v`, `ata.v`, `atapi_cd.v`, `swim3.v`, `escc.v`, `awacs.v`, `bmac.v`, `cuda_via.v`, `nvram.v`, `dbdma.v`, `heathrow_pic.v`, `ragepro*.v` |
| `fpga/` | MiSTer Quartus project (`MacG3.qpf`, top `MacG3.sv`), HPS seam and bridges, `sys/` MiSTer framework |
| `sim/` | Verilator simulation of the whole machine, block testbenches (`sim/tb/`), Rage Pro C model |
| `sw/g3cpu/` | PearPC submodule (`pearpc/`, unmodified), `patches/` (CPU changes and the ARMv7 JIT, `jit/0100…`), `platform/baremetal/` (core #1 firmware), `tools/` (HPS tools: `g3core`, `g3disk`, `macg3_net`, `lowmem`, `nvram_gen.py`, OSD helpers), `tests/` (kit scripts, board tests, install scripts), `bench/` |
| `sw/kernel/g3mem/` | Linux module: core #1 control and guest RAM mapping |
| `sw/main_mister/` | Patch series on Main_MiSTer for `MiSTer_MacG3` (launcher hooks, Ethernet, OSD stage 1 and 2) |
| `docs/` | Design notes, phase reports, JIT rounds, board setup, test write-ups |
| `PLAN.md` | Original architecture plan and target-machine decision |

## Building

**Core** (Quartus Prime Lite 17.0, Cyclone V). A full fit can run out of memory on a 4 GB machine; run one compile at a time:

```bash
cd fpga && quartus_sh --flow compile MacG3        # output_files/MacG3.rbf
```

Check `output_files/MacG3.fit.summary` (ALMs, about 29.7k) and `MacG3.sta.rpt` (setup and hold slack). Marginal
builds are re-fitted with other fitter seeds.

**Core #1 firmware and HPS tools** (armhf cross compilers: Linaro GCC 6.5 `arm-linux-gnueabihf`, Arm GNU 10.2
`arm-none-linux-gnueabihf`):

```bash
git submodule update --init                                   # PearPC at the pinned commit
CPU=jitc_armv7 sw/g3cpu/build_armhf.sh <out> rom              # patched PearPC, JIT, ROM flavour
make -C sw/g3cpu/platform/baremetal PP=<out>/src              # out/be8/g3cpu_fw_jitrom.bin -> jitrom.bin
make -C sw/g3cpu/tools/g3core
make -C sw/g3cpu/tools/g3disk
make -C sw/g3cpu/tools/macg3_net
```

The patch-series workflow (apply, edit, re-export) is in [`sw/g3cpu/README.md`](sw/g3cpu/README.md). JIT work follows
the gate and timing rules in `docs/jit_j5.md` and `docs/jit_speed_loop.md`.

**MiSTer_MacG3**: Main_MiSTer Release 20261203 (`5aed6c8`) plus `sw/main_mister/*.patch`, built with Arm GNU 10.2
(`docs/osd_menu.md` §5).

**Kernel module**: `sw/kernel/g3mem/build.sh <config.gz> <Linux-Kernel_MiSTer tree> <out-dir>`, built against
each board's own kernel.

**Simulation**: `make -C sim` (Verilator). Block testbenches live in `sim/tb/`, e.g. `tb_blocks` and the interrupt
race testbenches.

## Running on a board

The board kit lives in `/media/fat/macg3/main/`: `MiSTer_MacG3`, `macg3_launch.sh`, `run_main.sh`, `jitrom.bin`,
`g3core`, `g3disk`, `macg3_net`, `g3ossniff.py`, NVRAM templates and the core, with the ROM in
`/media/fat/macg3/p1/beige.rom`. Board setup and the history of every install are in
[`docs/boards.md`](docs/boards.md).

- **From the menu**: Computer → MacG3. The launcher boots Mac OS from the OSD settings and mounted disks: Mac OS 8/9
  on SCSI 0 (or IDE 0 with an ATA-driver disk), Mac OS X on IDE 0. OSD guide: [`docs/osd_menu.md`](docs/osd_menu.md).
- **Scripted** (tests, timing runs):

  ```sh
  cd /media/fat/macg3/main && OS=922 flock /media/fat/macg3/board.lock sh run_main.sh   # OS=922, 86 or osx
  ```

  The header of `run_main.sh` lists every option (copy-on-write disks `RESTORE=cow`, CD images, `HDBUS`, firmware,
  boot from CD, and more).
- **Always take `/media/fat/macg3/board.lock`.** It allows one job per board at a time. A menu session holds it; end
  that session with `sh macg3_launch.sh shutdown` (a clean Mac OS Shut Down).
- Replace `MiSTer_MacG3` only while another core is loaded.
- Kit changes go in through an install script with md5 checks and backups (`sw/g3cpu/tests/*kit/*_install.sh`),
  followed by a smoke boot on each board.

## Working on the project

- Start with [`docs/HANDOFF.md`](docs/HANDOFF.md) for status, rules and open items, then the topic doc.
- Work happens on short-lived `claude/*` branches in worktrees, merged into `main` after board tests. Kit installs
  and pushes happen only on the owner's OK.
- Log decisions, constraints, corrections and results in `.agents/progress.md`.
- Release: `docs/release_repo.md` (scrub rules, audit, smoke, push).

### Key documents

| Topic | Document |
|---|---|
| Status, rules, briefs | `docs/HANDOFF.md`, `docs/TEST_PLAN.md` |
| Architecture and plan | `PLAN.md`, `docs/phase1.md` … `docs/phase5.md` |
| CPU / JIT | `sw/g3cpu/README.md`, `docs/jit_abi.md`, `docs/jit_j5.md`, `docs/jit_speed_options.md` |
| Boards, kit, installs | `docs/boards.md`, `docs/main_mister.md` |
| OSD and launcher | `docs/osd_menu.md`, `docs/osd_minimig_layout.md` |
| Disks and CD-ROM | `docs/disk_ddr.md`, `docs/cdrom_boot.md`, `docs/disk_86_full.md` |
| Mac OS X | `docs/osx_boot_timing.md`, `docs/osx_shutdown.md` |
| Networking | `docs/net_wget_stress.md` |
| Rage Pro | `docs/hires.md`, `docs/ati_86.md` |
| User testing log | `docs/user_testing.md` |
| Release | `docs/release_repo.md` |

## Licence

GPL-2.0 (`fpga/LICENSE`). `sw/g3cpu/` derives from PearPC (GPL-2.0-only, © Sebastian Biallas and contributors).
`fpga/sys/` is the MiSTer framework (GPL-2.0). `sw/main_mister/` patches Main_MiSTer (GPL-3.0, © Sorgelig and
contributors).

Copyright (C) 2026 Nigel Shearman and MacG3 contributors.

Apple, Mac, Mac OS and Power Macintosh are trademarks of Apple Inc. This project is not affiliated with Apple.

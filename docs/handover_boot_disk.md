# Handover: boot disks, CD-ROM, ADB input, Mac OS 8/9 boot (2026-11-20)

> **Historical (2026-11-20).** Kept as the record of the boot-disk branch. Parts are out of date: the 9.2.2
> kernel stop described here was fixed by the `bcl` LR patch (`phase2/0024`, `jit/0123`), and 9.2.2 now reaches
> the Finder in the sim. Current 9.2.2 status and open items: [`docs/debug_922_crash.md`](debug_922_crash.md).

Branch `claude/boot-disk-4eee41` (pushed, **not merged**; the merge-tracks session is folding the tracks into
`main`). Details and evidence are in [`docs/phase2.md`](phase2.md) §9; this page is the map and the to-do.

## 1. What exists now

| Piece | Where | State |
|---|---|---|
| ATA disk on IDE0 (+0x20000, PIC 13, DBDMA ch 11) | `rtl/ata.v` | PIO + DMA, IDENTIFY, CHS/LBA28, errors; boots Mac OS 9.2.2 the same as SCSI |
| SCSI disk ID 0 + CD-ROM ID 3 on MESH (PIC 12, DBDMA ch 0) | `rtl/mesh.v`, `rtl/scsi_disk.v` | FIFO, PIO/DMA phases, INQUIRY/READ/WRITE/CAPACITY/MODE/TOC/sense, Apple mode page 0x30, write protect |
| Block-device ports on `macg3_top` | `disk_*` (ATA), `scsi_*` + `scsi_wp`, `cd_*` | req/ack + one 16-bit buffer word per clock; sim serves them from image files, the board must serve them from the HPS (Phase 3) |
| Sim disk I/O | `sim/sim_top.cpp` | `MACG3_SIM_DISK`, `MACG3_SIM_SCSI`, `MACG3_SIM_SCSI_RO`, `MACG3_SIM_CDROM`, `MACG3_SIM_DISK_WRITE`, `MACG3_SIM_DISK_LOG` |
| Live ADB input | `sim/sim_top.cpp` | `MACG3_SIM_ADB=<script or ->` (`wait`, `wait_console`, `down/up/tap`, `type`, `mouse`, `button`), `MACG3_SIM_ADB_TTY=1` |
| Debug aids | `sim/sim_top.cpp` | `MACG3_SIM_WATCH=<pa,...>` (RAM word changes + pc + 68k PC), `MACG3_SIM_TRACE_DISK=<n>` (trace from the nth disk request) |
| CPU patches | `sw/g3cpu/patches/phase2/0022`, `0023` | SPR 944–951 writes ignored; FP record forms update CR1, `fres`. Box `check_series.sh last`: 11/11, generic + jitc_armv7 link, 151 warnings (unchanged) |
| Tools | `sim/tools/mk_boot_disk.py`, `sim/tools/nklog.py` | wrap a bare HFS volume into a bootable SCSI disk (`--strip-xboo`); print the NanoKernel log from a RAM dump |
| Bench | `cd sim && make tb` | **251/251** (158 at the start of this branch) |
| OF-window diff vs DingusPPC | `sim/tools/trace_diff.py` | 5981/6000, unchanged with disks attached |

## 2. Disk images (local only, never commit; `sw/disks/` is gitignored)

All in `<main checkout>/sw/disks/`:

| Image | Origin | Result |
|---|---|---|
| `macos8_boot.vhd` | user, MacPPC7300 core on MiSTer1 (`mister`, 192.168.1.31), SCSI-formatted, Mac OS 8.0 | boots from MESH to the System file, then System Error 102: retail 8.0 does not support the Beige G3 (real-hardware behaviour) |
| `macos86_scsi.img` | built by `mk_boot_disk.py --strip-xboo` from `~/Downloads/Mac-OS-8.6.iso` (bare HFS volume) + driver from `macos8_boot.vhd` | boots to extensions (218 requests), then the 8.6 NanoKernel crashes on a stale pointer (`docs/phase2.md` §9) |
| `macos922.vhd` → `macos922.img` | user (made in QEMU; dynamic VHD, converted with `qemu-img convert -f vpc -O raw`), Drive Setup layout with SCSI **and** ATA drivers, HFS+ | boots over SCSI or ATA through System, Mac OS ROM, all Extensions, System Preferences (~3040 requests), then stops (§4) |

`~/Downloads/Mac-OS-8.5.iso` is truncated (last 161 MB zeros); a fresh download would boot on the CD-ROM target.

## 3. Reproduce the 9.2.2 boot

```sh
cd sim && make && make tb                                   # 251/251
PEARPC=<pristine pearpc 2e27a1f> sw/g3cpu/build_x86.sh <build>   # applies phase2/0022+0023
cp sw/g3cpu/tools/nvram_ab_false.bin <run>/nvram.bin
cd <run> && MACG3_SIM_DISK=<main>/sw/disks/macos922.img MACG3_SIM_DISK_LOG=1 \
  MACG3_SIM_RAMDUMP=ram.bin MACG3_SIM_CONSOLE_IN='bye\n' \
  <build>/ppc --headless --timebase=icount --bus-backend=verilator --rom-file=<rom> \
  --bus-nvram-file=nvram.bin --bus-pram-file=pram.bin 2> err.txt
# (MACG3_SIM_SCSI=... for the MESH path.) ~90 s wall to the stop; then kill -TERM and:
sim/tools/nklog.py ram.bin | tail
```

## 4. Open problem: Mac OS 9.2.2 stops after System Preferences

NanoKernel log ends with "Blue task terminated - no exception handler registered - srr1/0 0002d072 6806d3a4".
What is known (scratch CPU instrumentation, not committed):

1. 68k code calls the kernel through `moveq #2,d0; $FE06` (68k PC `2367a6`).
2. Kernel call 2 runs the code that prints **"Protecting the nanokernel: ffffffe4 00043fe4"** (`0019d7xx`); it loads
   kernel values into r29/r31 (`lwz` at `0019d810/0019d818`), prints, and returns −1 without restoring them.
3. The emulator, back at `6806d9c0` with r3 = −1, raises a 68k Line-F exception and dispatches through r29 (now a
   kernel address) → jumps to `001a7780` in user mode → bogus DSIs → kernel crash entry `mfspr r1,SPRG0` traps as
   privileged → nested exception → blue task terminated.
4. Not the cause: virtual memory (the disk asks for ~1 GB VM; with ⌘ held at boot, injected via `MACG3_SIM_ADB`,
   VMInit is skipped but step 2 still happens and fails the same way); PVR (`00080202`, 750 2.2); PearPC exception
   entry/`rfi`/`sc`/trap/cache ops (checked).

**Next step:** find why the protection call computes the range `ffffffe4..00043fe4` and fails. Read the kernel code
around `0019d700–0019d860` (from a RAM dump, capstone PPC) to see where its inputs come from (a ConfigInfo/ROM
field, a hardware probe, an earlier PearPC mis-execution). The expected range is the kernel's own physical area
("Kernel code base at 0x00195000"). A 68k-side caller lookup (who calls selector 2 and with which A0/D1) helps too.
Lock-step references are scarce: DingusPPC with the same disk sits in the same emulator loop.

Scratch instrumentation that found all this (rebuild it into the build tree's `src/cpu/cpu_generic`, never commit):
exception logger with a jump ring buffer, "NanoKernel code in user mode" detector (MSR PR=1 with IR=1 inside
`0x195000–0x1b8000`), per-instruction recorder from the `twui` trap with r8 = 2 to `6806d9c0`.

## 5. Other follow-ups

- Merge: `rtl/heathrow_top.v` and `rtl/macg3_top.v` gained `disk_*`, `scsi_*`, `scsi_wp`, `cd_*` ports; Phase 3 must
  tie them off or connect them to the HPS (MiSTer `sd_*`-style).
- 8.6 crash (`docs/phase2.md` §9) is probably the same class of problem as 9.2.2; revisit after §4.
- No display yet (Rage Pro integration is the ragepro session); Mac OS runs headless in the sim.
- ADB live input works (⌘ at boot proved it); typing at the OF prompt needs `input-device kbd` in NVRAM.

## 6. Housekeeping rules learned

- Stop your sim runs when done (`ps -axo pid,etime,command | grep "[/]ppc --headless"`, SIGTERM). DingusPPC ignores
  SIGTERM (enters its debugger): `kill -9`. Note in the shared notes folder: `sim-processes.md`.
- The build box has no git checkouts: rsync `sw/` + a pristine PearPC to `~/Development/MacG3-bootdisk` and run
  `flock ~/macg3-box.lock sw/g3cpu/tests/check_series.sh ~/work-bootdisk last` (log in `~/work-bootdisk.log`).
- `MACG3_SIM_ADB` `wait_console` must match contiguous console text; the OF line editor interleaves escape codes
  with echoed input, so trigger on prompts (` ok`) rather than on what was typed.

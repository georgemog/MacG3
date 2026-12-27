# MacG3 — session handoff

**Current state and next steps: §6.02 (2026-12-26).** The dated notes below and §6.01 and older are history.

**Handover 2026-11-23 (afternoon):** in-flight branches, board state and what waits on the user are in
[`docs/HANDOVER_2026-11-23.md`](HANDOVER_2026-11-23.md). Read it before merging `claude/recursing-cartwright-2b336e`.

**Update 2026-11-23:** `divw-by-zero` (up to `05caff8`), `mister2-core1`, `hps-disks`, `ragepro-board` and the
`boot-disk` docs are merged into `main` (§3 "Git (2026-11-23)"); the board core now carries both the `hps_io` disks
and the Rage Pro. Checklist: [`docs/PROGRESS_2026-11-23.md`](PROGRESS_2026-11-23.md).

**Update 2026-11-20:** the four parallel tracks started from `86c1f49` on 2026-11-19 are merged into `main`
(JIT J1 exit + J2 gate, boot disks, Rage Pro on PCI, Phase 3 first light); §3 and §6 are current, the paragraph
below is the 2026-11-14 picture.
Progress handover for the user, same day: [`docs/HANDOVER_2026-11-20.md`](HANDOVER_2026-11-20.md).

State on 2026-11-14 (late), after merging the JIT compile work and Phase 2 into `main`: Phases 0, 1, 1b done;
Track C J0 done; **J1: the ARMv7 JIT builds, links and passes the 11 test ELFs on the board**, but `test_bench`
live-locks under it, the lock-step validator has never run and there is no BE8 JIT build, so the J1 exit is not
met (`docs/jit_j1.md`). **Phase 2: the real ROM boots in Verilator sim through POST to the OF `ok` prompt**
(`auto-boot? false`), PRAM/RTC work at sim level; the boot-device search is blocked by a DSI at EA 0 in the 68k
emulator after `bye` (`docs/phase2.md` §6). Rage Pro model still on its own branch. Read this first, then the
document for your phase. Everything here points at files in the repo; the repo is the source of truth, this page
is the map. The 2026-11-14 review is [`docs/STATUS_2026-11-14.md`](STATUS_2026-11-14.md) (partly superseded by
this page); tests and pass criteria for every open step are in [`docs/TEST_PLAN.md`](TEST_PLAN.md).

## 1. The project in five lines

- MiSTer (DE10-Nano) core of a **Power Mac G3 Beige ("Gossamer")** with onboard **ATI 3D Rage Pro**
  (up to 6 MB VRAM). Real Apple Old World 4 MB ROM `79D68D63`, user-supplied.
- **Only the CPU is emulated**, in software on the HPS Cortex-A9: PearPC's generic PowerPC interpreter
  now, an ARMv7 JIT (`cpu_jitc_armv7`) later. **Every other block is FPGA RTL**: Grackle, Heathrow
  (PIC, ATA, DBDMA, ESCC, AWACS), Cuda/ADB, NVRAM, Rage Pro. No HLE Open Firmware, no HLE devices
  in the product.
- Product configuration: g3cpu runs **bare-metal on A9 core #1** (working since Phase 1b); Linux + Main_MiSTer keep
  core #0 (`maxcpus=1` via `MacG3.txt`). The Linux-process build is the dev, CI and lock-step target and the fallback.
- Two tracks: **Track C** (CPU software: JIT J1–J5) and **Track H** (RTL: Phases 2–6). The JIT is on the critical
  path (interpreter ≈ 7.5–7.8 MIPS bare-metal, ~1/50 of a real 750).
- OS target Mac OS 8/9; Mac OS X up to 10.2.8. No USB/FireWire.

## 2. Where everything is

| What | Where |
|---|---|
| Master plan (architecture, phases, resources, risks, open decisions) | [`PLAN.md`](../PLAN.md) |
| Status review 2026-11-14 (what is done, what is only written, problems, order of work) | [`docs/STATUS_2026-11-14.md`](STATUS_2026-11-14.md) |
| Phase 0 measurements, bare-metal option analysis | [`docs/baseline.md`](baseline.md) |
| Phase 1 results, exit status, reproduce steps, ROM boot trace | [`docs/phase1.md`](phase1.md) |
| JIT ABI (pinned regs, soft-TLB, helpers, IRQ word, timebase) | [`docs/jit_abi.md`](jit_abi.md) |
| Track C J0 result: emitter approach, A64→A32 mapping | [`docs/jit_j0.md`](jit_j0.md) |
| Phase 1b task plan (mechanism, carve-out map, mailbox protocol; plan deltas folded in) | [`docs/phase1b_plan.md`](phase1b_plan.md) |
| Phase 1b results, board facts, decisions 4/5, reproduce steps | [`docs/phase1b.md`](phase1b.md) |
| PearPC fork (pinned upstream submodule `2e27a1f`, never modified) | `sw/g3cpu/pearpc` |
| MacG3 changes to PearPC, as a patch series | `sw/g3cpu/patches/phase0/0001–0004`, `phase1/0005–0011`, `phase1b/0012–0017`, `phase2/0018–0024`, `phase5/0500`, `jit/0100–0128` (apply in that order) |
| Test plan for all open steps (gates, where each test runs, tests still to build) | [`docs/TEST_PLAN.md`](TEST_PLAN.md) |
| How the patch series works, build | [`sw/g3cpu/README.md`](../sw/g3cpu/README.md), `sw/g3cpu/build_armhf.sh` (phase0/1/1b only, `--enable-cpu=generic`) |
| CPU-core platform hooks (logging, lock, config, exit, console, poll) | `src/cpu/cpu_platform.h` in the patched tree; Linux: `cpu_generic/cpu_platform_linux.cc` |
| Bare-metal firmware (start-up, MMU, runtime, PearPC glue, self-tests, LE + BE8) | `sw/g3cpu/platform/baremetal/` (`memmap.h`, `mailbox.h`, `Makefile`) |
| Core #1 loader (`/dev/g3core`) + guest-RAM mapping (`/dev/g3mem`) | `sw/kernel/g3mem` (`g3mem_drv.c`, `g3core.c`, `g3core_uapi.h`) |
| Core #1 CLI (`run`, `stop`, `status`, `log`, `selftest`, `run-tests`, `stress`) | `sw/g3cpu/tools/g3core` |
| Guest images (PROM snapshots) for firmware and Linux | `sw/g3cpu/tools/mk_guest_image.sh`, `tests/run_images_linux.sh` |
| Series check (Linux 11/11 after every phase1b patch), board soak/stress scripts | `sw/g3cpu/tests/check_series.sh`, `soak.sh`, `stress_full.sh` |
| Benchmarks, ROM generators | `sw/g3cpu/bench`, `sw/g3cpu/tools` |
| Persistent requirements memory | `~/.claude/projects/-Volumes-Home-nigelshearman-Development-MacG3/memory/` |

Patch numbering: Phase 1b used 0012–0017; Phase 2 uses `phase2/0018–0024` (verilator backend, generic `mcrxr`, SPR 959, OE=1, SPR 944–951, FP record forms, `bc`/`bclr`/`bcctr` LR when not taken). **Next free: 0025.** The JIT series is `jit/0100–0128` (J2 leftovers used 0124–0139, J3 uses 0140 and up).

## 3. Status

| Phase | Status | Key result / where |
|---|---|---|
| 0 Baselines | done 2026-11-10 | Interpreter 6.83 MIPS; `/dev/mem` uncached (2.7 MIPS) → g3mem; `__clear_cache` 3.1 µs/KB + 2.4 µs/call; dispatcher 28 cyc/block vs 11 linked; no FMA on A9 |
| 1 Bus seam | done 2026-11-11 | `BusBackend` (`pearpc_legacy`, `null`, `verilator`/`mister` stubs); 11/11 test ELFs; real Beige ROM runs from `0xFFF00100` through Grackle/Heathrow/Cuda set-up on `null`; IRQ polled every 64 instr; TB = global timer / 12 |
| 1b Bare-metal core #1 | **done 2026-11-12, merged 2026-11-14** | `test_bench` on core #1 **7.54 MIPS LE, 7.79 MIPS BE8** (Linux 6.83); 11/11 ELFs LE and BE8; ROM's first 1000 MMIO accesses identical to Linux; soak 25/25 (~1 h); 200/200 start/stop; product boot (`MacG3.txt`, `maxcpus=1`) verified. Not done: JTAG (T0.5), full 8 h soak |
| Track C J0 | done | `docs/jit_j0.md`: fresh A32 emitter at the JITC method layer, PearPC translator/translation-cache structure kept |
| Track C J1 / J2 | **J1 exit met; J2 gate met (2026-11-20, merged)** | `jit/0100–0122`, `docs/jit_j1.md` §7, `docs/jit_j2.md`. J1: OE=1 XO forms + J1-U encoder goldens (`0118`), JIT in the bare-metal firmware LE + BE8 (`0119`, `make -C sw/g3cpu/platform/baremetal PP=<tree> jit`). J2: SMC invalidation (`0120`), same-page block linking (`0121`), inline soft-TLB (`0122`): **`test_bench` 66.9 MIPS on core #1 (LE and BE8), 27.9 MIPS Linux**, exact instruction count. J2 leftovers (`0124–0128`, 2026-11-22): soft-TLB for lmw/stmw, byte-reversed, update-indexed, dcbz and FP loads/stores; exact I-cache sync (the Linux `cacheflush` storm was `ppc_link_c` re-syncing linked sites: 253,073 → 200 calls); inline indirect-branch hash for blr/bctr and cross-page branches; the boot ROM under the JIT (750 exception prefix/SPRs ported from phase1/0006–0007). Linux test_bench 56.0 → 58.7 MIPS (A/B). Open: register caching |
| 2 Co-sim + chipset RTL | **merged 2026-11-14; P2-1/3/4/5/6/7/8 done (P2-3/P2-5/P2-7 guest from `claude/p2-5-boot`, merged 2026-11-19)** | ROM → POST → OF `ok` on ESCC → `bye` → NanoKernel → 68k Toolbox → boot-device search (MESH bus scan + ATA probes, repeating without a disk) in Verilator sim; guest xPRAM in NVRAM, guest RTC via Cuda one-second packets; block bench (`make -C sim tb`) **263/263** after the 2026-11-20 merges; MMIO trace diff vs a locally built DingusPPC: 5981/6000 accesses identical to OF `ok`; DBDMA engine plays the POST startup chime (DBDMA → AWACS, WAV capture in the sim); ADB keyboard + mouse behind Cuda (autopoll), same ADB traffic as the ref. Legacy SCC window (+0x12000) shares one Z85C30 cell with the MacRISC window, with Rx/Tx interrupts on PIC 15/16. Fixes: `phase2/0021` (OE=1 arithmetic, e.g. `addo.` in the 68k emulator), PIC Mac OS mode (IntClear bit 31, transition events), `rtl/mesh.v` empty bus (`docs/phase2.md` §6); from the diff: AWACS Screamer status, TDA7433, DBDMA registers, Cuda one-second packets (§8). **Boot disks (merged 2026-11-20, `docs/phase2.md` §9):** ATA disk on IDE0 (`rtl/ata.v`, DBDMA ch 11), SCSI disk ID 0 + CD-ROM ID 3 on MESH (`rtl/scsi_disk.v`), live host ADB input; Mac OS 8.6 (from the CD, `sim/tools/mk_boot_disk.py`) loads System + extensions over SCSI, then the NanoKernel debugger (stale native pointer); 9.2.2 gets through all extensions over SCSI or ATA after `phase2/0022` (SPR 944–951) and `0023` (FP record forms, `fres`), then a 68k-emulator double exception (`sim/tools/nklog.py`) |
| 5a Rage Pro model | **on the PCI bus in the sim; merged 2026-11-20** | `sim/ragepro/` (unit checks 30/30) behind `macg3_top`'s `pci_*` target port (Grackle dev 0x12, PCI memory/I/O), served by `sim_top.cpp`; real ROM: POST programs the card, OF creates `/pci/ATY,mach64_3DUPro`, after `bye` the Toolbox draws the grey desktop + flashing "?" (`docs/phase5a.md`, `MACG3_SIM_FBDUMP`). `phase5/0500` (was `phase5/0022`) puts it on `pearpc_legacy` with `-DMACG3_RAGEPRO`. Open: DingusPPC register diff over the display window, OF output on screen, legacy backend not run, VBLANK IRQ <br>**Board (2026-11-23, branch `claude/ragepro-board-4f90be`, not merged):** RTL card in the core, VRAM in DDR3 at `0x3C000000`, Toolbox grey desktop + "?" on HDMI on MiSTer1; 20,007 ALMs, timing met; see `docs/HANDOFF_ragepro_board.md` |
| 3 HW bring-up | **first light 2026-11-19, merged 2026-11-20** | `fpga/` MiSTer core (Template_MiSTer `sys/`, `macg3_fpga.v`: H2F → CPU bus, LW seam, F2H → ACP for DBDMA + IRQ mirror, AWACS → audio, ESCC → `/dev/ttyS1`), `mister` BusBackend in the firmware; Cuda PRAM/I2C and Grackle config writes reworked to fit (16k ALMs, timing met before the merge). ROM on core #1 → OF `ok` on ttyS1, MMIO trace identical to Verilator, chime frames over ACP; `bye` accepted, SCSI scan seen. `_Computer/MacG3.rbf` replaced. `docs/phase3.md` |
| 4, 5 RTL, 6–8; JIT J3–J5 | not started | |

Git (2026-11-23): merged with `--no-ff`, in order: `claude/divw-by-zero-bde651` up to `05caff8` (`phase2/0026` +
`jit/0129`: `divw`/`divwu` by zero and `0x80000000 / -1` do not trap; Rage Pro `CRTC_INT_CNTL` direct bus path;
sim/ragepro lock-step debug switches + latency histogram — later commits on that line merge later),
`claude/mister2-core1-65f434` (MiSTer2 core #1, `g3mem` for kernel 6.18, `docs/boards.md`),
`claude/hps-disks-2d43b5` (`hps_io` slots SC0–SC2 → `fpga/rtl/macg3_hpsdisk.v`, LW override `macg3_blk.v` +
`g3disk`, seam v3.3 with ADB key/mouse registers, ATA/SCSI sector buffers in M10K, `phase2/0027` byte-wise
misaligned accesses, `0028` crash dump GPRs), `claude/ragepro-board-4f90be` (DDR3 VRAM controller
`rtl/ragepro_vram.v`, `rtl/ragepro_sys.v`, `RAGEPRO_PRESENT=1` on the board, guest PCI memory
`0x80000000–0x83FFFFFF` in the low 64 MB of H2F, video diagnostics on the OSD), `claude/boot-disk-4eee41` (history
docs; `docs/handover_boot_disk.md` now points to `docs/debug_922_crash.md`). Only `.agents/progress.md` and the
board top (`fpga/MacG3.sv` CONF_STR, `fpga/rtl/macg3_fpga.v` header + `macg3_top` instance) conflicted; both sides
kept, no address overlap (disks: LW `0x10000–0x1FFFF` + `hps_io`; Rage Pro: H2F low 64 MB + DDR3 `0x3C000000`).
Checks on the merged tree: sim tb 287/287, `tb_ragepro` both seeds 0 mismatches, model 70/70, `tb_blk` 6794/6794,
ROM → OF `ok` → `bye` in Verilator, 9.2.2 SCSI (model card) to the Finder (16 983 reads + 108 writes, then disk idle); build box
`check_series.sh last` native 11/11 + `test_bcl` + `test_div`, J1-U 364/364, `fpu_ieee` 60 000/0, armhf generic +
JIT link, firmware LE + BE8; combined board core 23,794 ALMs (57 %), 31,792 registers, 110 RAM blocks, 40 DSP; clk_sys setup +0.821 ns, hold ≥ +0.207 ns, all clocks met (Quartus 17.0, rbf md5 d1923525; copy on the box in `~/macg3-fits/merge-1123/`); not run on a board. Not merged:
`claude/recursing-cartwright-2b336e` (11-20 alternative Phase 3; see `.agents/progress.md` 2026-11-23 for what it
has that `main` lacks).

Git (2026-11-20): `main` holds everything. Merged with `--no-ff` (track history kept), in this order:
`claude/jit-j1-exit-6a0034` (c3a0537), `claude/boot-disk-4eee41` (101ed9f), `claude/ragepro-integration-3b8495`
(7064e90), `claude/phase3-bringup-5bd60c` (83a84ae). Fixes made at the merge: `phase2/0023` includes `<string.h>`
(the freestanding firmware has no `<cstring>`); the Rage Pro patch renumbered `phase5/0022` → `phase5/0500` and all
three scripts apply phase0 → 1 → 1b → 2 → 5 (→ jit); `fpga/rtl/macg3_fpga.v` ties off the new block-device and
`pci_*` ports (`RAGEPRO_PRESENT=0` on the board), `fpga/files.qip` lists `ata.v`/`scsi_disk.v` instead of the removed
`ragepro_stub.v`. These four branches and their worktrees, and the Rage Pro model branch
`claude/affectionate-williamson-4a8c09` (its model came in via the integration branch), are safe to delete once their
sessions are done. Earlier housekeeping: 2026-11-15/16 deleted the merged branches and worktrees `determined-nash`,
`eloquent-hugle`, `jit-lockstep`, `merge-phase1b`, `nervous-swirles`, `phase1b-baremetal`, `sad-curie`,
`sleepy-hugle`, `work-review-status-report`, `adoring-galileo`, `confident-tereshkova`, `goofy-archimedes`,
`goofy-blackwell`, `gracious-brattain`, `inspiring-bhabha`, `laughing-stonebraker`, `musing-roentgen`,
`practical-lehmann` (leftover `.agents/progress.md` copies in the side-session notes folder `worktree-leftovers/`);
2026-11-19 `claude/housekeeping-5d1a` and `claude/p2-5-boot`. Remote `claude/*` branches are deleted from the user's
terminal (`git push origin --delete …`). Write `refs/remotes/origin/main` in git commands (a local branch named
`origin` exists).

### Things to know about the JIT patches

- `jit/0100–0109` apply on top of `phase1b/0012–0017` (refreshed 2026-11-15: phase0/0004, jit/0100, 0106, 0107, 0114 regenerated, offsets/context only; the whole series phase0 → jit now applies with GNU patch with zero offset/fuzz and yields the identical tree), and the full
  series still builds and passes 11/11 with `--enable-cpu=generic`.
- `jit/0110` (2026-11-14) ported `cpu_jitc_armv7/` to the 1b `cpu_platform.h` hooks (`CpuConfig`, `cpu_log`,
  `cpu_lock`, `cpu_platform_*`, timebase via `bus_platform_gt_*`, bus via `bus_read/bus_write`) and added three JIT
  hooks: `cpu_platform_code_alloc`, `cpu_platform_alloc`, `platform_sync_icache` (Linux in
  `cpu_jitc_armv7/cpu_platform_linux.cc`, bare-metal in `cpu_platform_bm.cc` + `mmu.c`). The first
  `--enable-cpu=jitc_armv7` armhf compile still fails in `ppc_alu/dec/fpu/mmu.cc` on AArch64 emitter leftovers
  (`W0`, `V0`, `A64_NE`, ...) and undeclared `ppc_opc_cmp*` (58 errors, all present before 0110); the dispatcher
  heartbeat stub must call the new `ppc_cpu_poll_timer()`, and icount mode needs ptb/pdec advanced per block (J2).
- 2026-11-14 (`docs/jit_j1.md`): `jit/0111–0114` fix the 58 errors, add the runtime glue that was missing
  (stub table, C dispatcher with `ppc_cpu_poll_timer()` heartbeat, interpreter pc/npc + post-call npc check,
  fragment linking) and emitter bugs (CMP encoded as ADC, shift-0, bl LK bit, bc skip, no SDIV/UDIV on A9).
  11/11 test ELFs pass under `jitc_armv7` on the board; `test_bench` live-locks in phase 3 (lock-step 0103
  next). `CPU=jitc_armv7 build_armhf.sh`, `check_series.sh` applies `jit/` and cross-builds the JIT;
  configure refuses `jitc_armv7` on non-ARM; binaries log `[MacG3] CPU core: …`. Next free JIT patch: 0115.
- 0109's missing post-call exception/npc check is fixed in 0112; still to be confirmed under lock-step.
- 2026-11-15 (`docs/jit_j1.md` §6): `jit/0115` lock-step validator (`CPU=jitc_armv7 LOCKSTEP=1
  build_armhf.sh`; every JIT block re-run by the core's interpreter functions and compared, first mismatch
  reported with disassembly + A32 words, exit 97), `jit/0116` instruction count from an exit-site word after
  each dispatch stub call (+ icount ptb/pdec, progress line), `jit/0117` fixes (`srawi.` CR0: scratch alias
  W17 was r12, the emitter helpers' implicit immediate temp → W17 = r2; `srawi.` SH=0; `mcrxr` reserved bit and
  the interpreter's `xer = ~…`). Differential ELFs without a PPC toolchain: `sw/g3cpu/tests/gen_jit_diff_elf.py`,
  `mk_jit_diff_set.sh`, `run_jit_diff.sh` (generic vs JIT vs lock-step). Board files: `/media/fat/macg3/ls/`.
  test_bench under the JIT: 1,036,179,152 instructions, 2.92 MIPS — slower than the interpreter because every
  load/store ends the block and every dispatch does a page-table walk in C (J2).
- `build_armhf.sh` and `check_series.sh` apply phase0 → 1 → 1b → 2 → jit. `check_series.sh` `JIT=0` skips only the `jitc_armv7` cross-build.

### Phase 0 carry-overs (still open)

From `docs/baseline.md` "Not measured / follow-ups"; none blocks Phase 2 or J1.

- **H2F / LW-H2F AXI read and write latency: not measured.** Needs a test core with an `hps2fpga_light_weight`
  register file. Proxy so far: HPS L4 register reads 186 ns (fpgamgr GPI) and 342 ns (rstmgr). Measure in Phase
  2/3; the JIT MMIO path (J4) and the IRQ-word design depend on it.
- **ACP / F2H DMA throughput: deferred to Phase 3**, with the DBDMA RTL.
- **`perf` on the MiSTer:** HW perf events exist but no `perf` binary. Cross-build it before J5 tuning.
- **J5 target:** ≥ 60 MIPS on `test_bench.elf`, stretch 100; J2 gate ≥ 25 MIPS. Basis was Linux 6.83 MIPS;
  bare-metal starts at 7.5–7.8.
- Phase 0 tools: `sw/g3cpu/bench/hpsbench.c`, `jitbench.c`; Linaro 6.5 (`-mfpu=vfpv3`), run with `taskset -c 0`.

### Phase 1 details worth knowing

- Interpreter config: `timebase=host` (TB = A9 global timer / 12, DEC deadline checked every 256 instr) is the
  default in the `rom` flavour, `timebase=icount` (TB = instr/10) in `testelf`. `mttbl`/`mttbu` implemented (0011).
- ROM window sized to the image, up to 8 MB, ending at `0xFFFFFFFF` (0010): the 4 MB Beige ROM maps at
  `0xFFC00000`, reset vector at image offset `0x300100`.
- On the `null` backend the Beige ROM ends spinning at `pc 0xfff042b8` after the AWACS codec write — expected;
  Phase 2's RTL takes over there. Trace in `docs/phase1.md` §4/§4b.
- `bus_trace=N`: negative values rejected; use a large N. Don't write big traces to `/media/fat` (mounted `sync`);
  pipe through `awk`.
- Loose ends: HID1 PLL default still models 3×; Rage Pro PCI device ID from the ROM's device tree (the 5a branch
  uses `0x4749`).

## 4. Decisions already made (do not reopen)

- Machine: Beige G3 + Rage Pro (2026-11-11; replaced B&W G3 + Rage 128 of 2026-11-10 because the Beige ROM is available).
- CPU only in software, on the HPS; no soft CPU in fabric; no HLE firmware or devices in the product.
- ARMv7 JIT early, parallel Track C (2026-11-10). A32 encodings, fresh emitter at the JITC method layer (J0).
- PearPC changes carried as a patch series on a pinned submodule (not a fork branch).
- **Bare-metal core #1 is the product configuration** (decision 5, confirmed 2026-11-12: +10 % LE / +14 % BE8, no
  jitter, ~10× cheaper I-cache maintenance). Core reservation via `maxcpus=1` in `MacG3.txt`; CPU hotplug
  (`cpu1/online=0`) for development. The Linux process build stays the dev/CI/lock-step target.
- **Host byte order: BE8 for the product firmware, LE for the Linux build** (decision 4). The JIT emitter supports
  both via one `emit_load_be32()`/`emit_store_be32()` macro (`docs/jit_abi.md` rule 3); BE8 code generators must
  store opcodes byte-swapped (instruction words stay LE in BE8).
- Core #1 maps only its carve-out and the MPCore private page (read-only); no H2F/LW-H2F windows until Phase 3
  needs them. ACTLR = `0x4F`. Loader cleans+invalidates PL310 over the firmware area before each release.
- Guest test images are **PROM snapshots** (patch 0017), not a host re-implementation of the PROM's ELF loader.
- Rage Pro: C++ software model is the golden reference; RTL checked against it; 5a = registers/display/2D (v1),
  5b = 3D (post-v1). DingusPPC (GPL-3.0) is reference only, never linked into GPL-2.0-only PearPC code.
- JIT ABI per `docs/jit_abi.md`: `r11` = `&gCPU`, `r10` = soft-TLB base; IRQ state polled from a word; timebase
  from the A9 global timer.
- Device-model reuse: PearPC `pic.cc`, `cuda.cc` etc. are **specs** for RTL and the `pearpc_legacy` test bench only.

Still open (PLAN.md §9): RAM size default; JIT FP mode default; VRAM backing.

## 5. Rules for every session

- **Code search over the patched CPU code:** the CPU/JIT/BusBackend code exists only as patches, so the
  CodeGraph index (`.codegraph/`, main checkout) reads a generated, read-only copy of the fully patched PearPC
  tree at `sw/g3cpu/patched/` (untracked nested repo; the pristine `sw/g3cpu/pearpc/` is `.gitignore`d for the
  index only). After changing any patch, re-run `sw/g3cpu/tools/mk_patched_tree.sh` in the main checkout
  (`--check` says whether it is stale). **Never edit `sw/g3cpu/patched/`** and never commit it; bumping the
  PearPC pin needs `git add -f sw/g3cpu/pearpc`. Verilog/SystemVerilog is not indexed — use grep for `rtl/`, `fpga/`.

- **Never commit the ROM** (`beige.rom`, `79D68D63`) or any Apple binary. It lives on the board in
  `/media/fat/macg3/p1/` and locally, untracked, at `sw/ROM/` in the main checkout.
- **Board** (`root@mister`): put every file under `/media/fat/macg3/…`, **never `/tmp`**. Phase 1b files are in
  `/media/fat/macg3/p1b/`.
- **Never run core #1 firmware or g3mem tests with the MiSTer Menu core loaded.** It zero-fills DDR
  0x24000000–0x3FFFFFFF continuously, wiping the carve-out (two board hangs in Phase 1b). Check `/tmp/CORENAME`;
  use the NeXT core (DDR only at 0x1FF00000 and 0x30000000+) or the MacG3 placeholder. Any MacG3 core must leave the
  carve-out alone.
- **Ask the user before** changing board boot config (`MiSTer.ini`, `MacG3.txt`, u-boot, kernel args),
  rebooting the board, loading a different FPGA core, or anything else hard to undo on it.
- **Builds** run on the Linux box `ssh nshearman@192.168.1.65` (4 cores / ~4 GB seen, not the 6/7 in the global
  CLAUDE.md): Quartus 17.0 at `/opt/altera/17.0/quartus/bin/quartus_sh`, one compile at a time, detached with nohup;
  g3cpu cross-builds (Linaro 6.5 for Linux, Arm GNU 10.2 freestanding for the firmware and `g3mem.ko`). Don't run a
  g3cpu `make -j` while a Quartus fit is running.
- Don't push, merge session branches, or open PRs without the user's OK.
- Keep the user's personal details out of anything sent to external services.
- Keep the Linux build passing 11/11 test ELFs after every new patch (`sw/g3cpu/tests/check_series.sh <dir> all`).
  For anything touching the CPU core, also rebuild the firmware (`make -C sw/g3cpu/platform/baremetal PP=<tree>`).
  A JIT claim needs a `--enable-cpu=jitc_armv7` build; a generic build proves only that nothing else broke.
- Record measurements and results in a `docs/phaseN.md`, and update the Status line in `PLAN.md` at exit.

## 6. Next steps (order from `docs/STATUS_2026-11-14.md` §4)

The user wants **each phase run as its own session**, each in its own worktree cut from `main`.

### 6.02 Current state and next steps (2026-12-27, `main` at `5175633`)

This block is the current picture; 6.01 and older are dated history. Full install history: `docs/boards.md`; running
log: `.agents/progress.md`; user-reported issues: `docs/user_testing.md`.

**Kit on both boards** (`/media/fat/macg3/main/`, MiSTer1 9.2.2 kit, MiSTer2 8.6 + OS X kit):

| Part | Version | Since |
|---|---|---|
| Core (`_Computer/MacG3.rbf`, `main/MacG3_4ed06e33.rbf`) | `4ed06e33` (`04089f83` + `macg3_blk` CFG bit2: a media change for an LW-owned unit, so a CD swapped in the OSD reaches Mac OS; `docs/cdrom_boot.md` §5; seed 9, setup +0.575 ns, hold +0.208 ns, 30,366 ALMs). Before: `04089f83` (Rage Pro CONFIG_CNTL = BAR0, `docs/jaguar.md`) | 2026-12-26 |
| `nvram_osx.bin` (OS X NVRAM template, boards only) | `250627b1` (`dba56f03` + `atibar2.py` BAR2 patch: Jaguar's ATIRagePro 1.2 starts) | 2026-12-26 |
| Firmware `jitrom.bin` | `0796417e` (f6 + `jit/0291`: AltiVec opcodes raise a program exception when the PVR has no AltiVec; default series ends at `jit/0291`; lock-step `main/jitromls_nv1.bin` `73305af2`, 100 M clean on 9.2.2 and 8.6). Before: `895b2ae2` (f6, JIT round 17) | 2026-12-26 |
| `MiSTer_MacG3` | `eb585b04` (Main_MiSTer 20261203 + `sw/main_mister/0001-0008`) | 2026-12-23 |
| `macg3_launch.sh` / `g3ossniff.py` | `ea1de161` / `4deb77f0` (Mac OS 8/9 from IDE 0 with `Apple_Driver_ATA`; refusal texts name `CD & HDD`) | 2026-12-22 |
| `run_main.sh` / `macg3_net` | `171487b6` (image and CD names with spaces; passes `--cd-slot` when the CD is the OSD slot's) / `b0a7191f` (`sock drop`) | 2026-12-26 |
| `g3disk` | `e57b48df` (`--cd-slot`: follows `config/MacG3.s2`, a new disc = SIZE + CFG bit2) | 2026-12-26 |

Boot times on the kit: 9.2.2 Finder ~95 s (SCSI 0), 8.6 Finder ~42 s (SCSI 0; IDE 0 ATA disk ~74 s), OS X Dock
~155-170 s (IDE 0; 10.1 ~247 s with the CD drive on IDE1), Jaguar Finder + Dock ~260-400 s. MiSTer2's OSD now
(2026-12-26): `MacG3.CFG` 0x1150, SCSI 0 empty, IDE 0 `MacOSJaguar.img`, CD `Jaguar_Disc1 converted.iso`. Release repo `BeigeMacG3_MiSTer` pushed at `ae0a852` (2026-12-24, refresh #6,
`docs/release_repo.md` §21: core `142fa5c3`) since 2026-12-26 at `18eeef1` (refresh #7, core `04089f83`, §22) and since 2026-12-27 at `f2c3ea2` (refresh #8, core
`4ed06e33`, release firmware `a99ffbad` = nv1 rebuilt from the release tree, §23). The dev repo's `releases/` = the
boards' kit snapshot: `MacG3_20261227.rbf` (`4ed06e33`), bundle `3e8c45b8`, installer `ad68b410`. Bundle steps: `docs/release_repo.md` §17.

**Closed since 6.01:** UT-1 to UT-4 and UT-6 (UT-5 works); OSD stage 2 and follow-ups (0004-0006); 9.2.2 hang with a
CD on IDE1 (`rtl/atapi_cd.v`); Mac OS 8/9 from IDE 0 (`docs/osd_menu.md` §7.8); JIT rounds 13-18 (kept in the
default series up to `jit/0284`; rejected work in `patches/jit-pending/`, `docs/jit_j5.md` §34-§40); loose ends
(missed FINDER mark = no `lowmem` in a private folder; TCP out-of-order not reproduced on `47b41a0f`; OS X Shut Down
after 3 h of system sleep clean, `docs/net_wget_stress.md` "Loose ends"); release refresh #3 and the `releases/`
bundle + installer (pushed 2026-12-22, `docs/release_repo.md` §15-§18), tested on a real `/media/fat` (MiSTer1:
refusals write nothing, install + 9.2.2 FINDER 100 s, undo md5-exact; `docs/boards.md` 2026-12-22); OSD 0006 open
cases (Restart Mac / Load configuration refused, clock steps; `docs/osd_menu.md` §7.9) and patch 0007 (refused-boot
watch compares a `last_error` stat snapshot, not `time()`; installed); launcher refusal texts name `CD & HDD`
(installed); launcher small items (NVRAM template is the faster boot, §7.10; Restart keeps the lock since `79f810f`);
release refresh #4 (pushed 2026-12-23, `d875783`, §19); IDE 0 label in the core (`26b23114`, seed 9 of 10, +0.011 ns,
with MiSTer_MacG3 `eb585b04` = patch 0008; the comma label could not work: Main_MiSTer splits CONF_STR on `,`;
`docs/osd_menu.md` §7.11; installed on both kits 2026-12-23); release refresh #5 (pushed 2026-12-24, `30d9ed8`, §20);
DBDMA timing margin (channel pick registered `E_PICK` -> `E_GO`, one more clock per DMA step; sim 474/474; clk_sys
+0.787..+1.668 ns over seeds 9/1/2/5, no DBDMA path in any worst 30; core `142fa5c3` merged `3782ac0`, installed on
both kits 2026-12-24 with `sw/g3cpu/tests/dbpick/dbkit_install.sh`, backup `macg3/backup/dbpick_20261224`); release
refresh #6 (pushed 2026-12-24, `ae0a852`, §21); Mac OS X 10.2 Jaguar on MiSTer2 (`docs/jaguar.md`, 2026-12-24/25:
installer from a patched Disc 1 `Jaguar_Disc1_noati.iso` built by `sw/g3cpu/tools/jaguar/`, GUI driven by
`sw/g3cpu/tests/osxui.py`; installed `MacOSJaguar.img` with `ATIRagePro.kext` moved to `Extensions.disabled` and
the kext caches deleted; cold boot from IDE 0 to the Dock ~277 s, OSD Shut Down clean; root cause of the kext panic:
ATIRagePro 1.2.0 needs BAR2 but the Beige OF ATI node's `assigned-addresses` lists BAR0 only, so `start()` fails and
`stop()` reads GUI_STAT through NULL, DAR 0x338; `rtl/ragepro.v` is fine); Jaguar's ATIRagePro 1.2 working (merge
`6f9034f`, kit 2026-12-26: `nvram_osx.bin` patched by `sw/g3cpu/tools/jaguar/atibar2.py` so `bootr` adds BAR2
0x83000000 to the ATI node, core `04089f83` returns BAR0 in CONFIG_CNTL; the real `MacOSJaguar.img` has the kext
back: Finder + Dock with ATIRagePro attached, 10.1 / 8.6 / 9.2.2 unchanged; 2D only, no OpenGL/3D model); Jaguar follow-ups (merge `6624f89`, kit 2026-12-26 with
`sw/g3cpu/tests/fukit/fukit_install.sh`, backup `macg3/backup/fukit_20261226`): MiSTer2's OSD restored (IDE 0
`MacOSJaguar.img`, CFG 0x1150), `run_main.sh` quoting, `jit/0291` AltiVec trap under 750, OSD CD change reaches
the guest (core `4ed06e33` + g3disk `--cd-slot`).

Open, in order:

1. **Jaguar Disc 2**: installed 2026-12-27 on MiSTer2 (`docs/jaguar.md`); clean Shut Down, OSD slots restored.
   OpenGL / Rage Pro
   3D: merged into main (`5175633`, `docs/ragepro_3d.md`): HPS rasteriser + capture path, not in the kit firmware
   (main's firmware with it builds clean, `~/w/m29`, 247,880 bytes); no GL consumer in 10.2 yet.
2. **OS X 15 h idle failure (2026-12-19)**: not reproduced by 25 min or 3 h of system sleep. 15.5 h run started
   2026-12-27 12:26 on MiSTer2 (`macg3/idle15/idle15.sh`, no board.lock of its own): kit `macg3_main_osx.mgl` from
   the menu, launcher boots 10.1 from IDE 0, idle 55800 s, then `macg3_launch.sh shutdown`; slots restored with
   `cp -p` after; result in `macg3/idle15/idle.log` (~04:00 2026-12-28).
3. **User testing left**: sound inside Mac OS on 9.2.2 and OS X (only 8.6 checked by ear; worth doing on `142fa5c3`,
   whose DMA steps take one more clock); UT-5's one stalled 8.6 HTTP serve in 23 (re-test only if it recurs).
4. **Parked**: JIT x1's KWhetstones loss (cause not found: profile before any new speed round; next ideas in
   `docs/jit_j5.md` "Next", 18.1/18.2, and item 13 for OS X); OS X boot speed (guest-side or broad JIT work only);
   Rage Pro 3D (Phase 5b; branch `claude/ragepro-3d-rave-a4edad`, 7 commits, kept unmerged: RAVE never engages
   without ATI Resource Manager / ATISmartMemory, `docs/phase5b.md` §9 on that branch); sound input, CD audio, GCR floppies;
   old private test folders under `/media/fat/macg3/` on both boards (dozens from earlier rounds; `main/`, `p1/`,
   `backup/`, `sd/` and the `*kit/` install folders are not test folders); HPS at 1 GHz (MiSTer1's clock manager,
   read 2026-12-24: main PLL VCO 1600 MHz, mpu = VCO/2 = 800 MHz with counter 0, so 1 GHz needs VCO 2000 MHz,
   likely above this speed grade's range; needs a rebuilt U-Boot SPL; parked).

`Main_MiSTer` (separate repo): `macg3-main` (worktree `~/Development/Main_MiSTer_macg3`) is at patch 0008 (`3132dcb`,
fast-forwarded 2026-12-24; equal to `sw/main_mister/0008` apart from index lines). `sw/main_mister/0001-0008` is the
source of truth.

Rules that bit recently: CONF_STR text must not contain `,` (Main_MiSTer field separator); smoke scripts must not hold `board.lock` themselves (the launcher stands down and an old
session log fakes a Finder line); private test folders need every kit tool they call (`lowmem`); restore OSD slot
files after a test (`config/MacG3.s0-s3`) with `cp -p` (OSD Mac OS = Auto boots the slot mounted last, by mtime); Mac-side ssh to the boards and the build box needs
`IdentityAgent=none` (the agent hangs).

### 6.01 Next steps (history; superseded by 6.02) (updated 2026-12-10 evening, `main` at `849fc73`)

Kit on both boards: core `d0867093` (OS X Shut Down fix), `run_main.sh` `38a0e53f` (OS X as a 750), JIT firmware v7
`b020ecd6`; release repo `d088dff` matches (firmware rebuilt from the release tree as `59678b49`).

Open, in order:

1. **OSD tidy-up + core runnable from the MiSTer menu: DONE, merged and installed 2026-12-10 (user "Merge and
   install").** BigMig route: `MiSTer_MacG3` (Main_MiSTer release 20261203 + `support/macg3`), MiSTer.ini
   `[MacG3] main=macg3/main/MiSTer_MacG3`, launcher `macg3_launch.sh` (start/stop/power/restart/shutdown), new
   Minimig-style OSD (v3.12), core `4a08388b` (seed 1). Tested on both boards from the OSD (9.2.2, 8.6, OS X, 9.2.2
   CD boot, Power key / Restart / guest Restart / Shut Down, 12 core switches with the guest running, scripted runs
   alongside): `docs/osd_menu.md` §7.1; install `docs/boards.md`. **Follow-ups closed 2026-12-11 (§7.3):** OS X
   installer CD from the OSD (IDE1, Boot from CD-ROM, Mac OS X) on the kit core: "Select Language" 3 of 3 (Restart
   Mac / Power key, ~6070 CD requests, disk not written, ended with `macg3_launch.sh stop`). `mmidle.so` A/B: keep it
   (stock Main: 9.2.2 −2.45 s, 8.6 −0.9 s, Main_MiSTer 28-30 % → 1.5-2 % CPU; skipped by itself under `[MacG3]`,
   where MiSTer_MacG3's built-in idle is slightly faster still). **New open item:** Mac OS 9.2.2 hangs on "Starting
   Up…" with any CD on IDE1 (ATAPI), on this core and on `0704cd22` (not a regression, not the launcher); use CD-ROM
   bus = SCSI ID 3 for Mac OS 9. **Fixed 2026-12-19** (`rtl/atapi_cd.v`: IDENTIFY DEVICE answered with the
   IDENTIFY PACKET data; cause = 9.2.2's Iomega Driver DriveIdentify deadlocking the Heathrow ATA plugin on the
   ATAPI abort; `docs/cdrom_boot.md` §3, results `docs/osd_menu.md` §7.3). 9.2.2 Finder 98 s with the CD on IDE1,
   CD files md5-identical; 9.2.2 SCSI CD, 8.6 + IDE1 CD, OS X IDE1 installer unchanged. Core to install: `47b41a0f`
   (fitter seed 5, setup +0.203 ns, hold +0.189 ns; seeds 1-4 missed setup), box
   `~/Development/MacG3-ide922c/fpga/MacG3_seed5.rbf`. Merged (main 453f3da) and installed as kit core on both boards 2026-12-21 (`docs/boards.md`). Also seen: launcher sessions boot 9.2.2 from the NVRAM template when no
   `nvram_<image>.bin` exists (+3 s vs the saved `nvram_922.bin`), and Restart Mac can lose `board.lock` to a queued
   job.
2. **Release repo refresh** after that kit change (scrub script, firmware rebuilt from the release tree on the box;
   the release must ship `MiSTer_MacG3` built from source in the tree and the MiSTer.ini step).
3. **OS X boot speed: parked.** Desktop settles ~182 s after `0 bootr`. Kernel -> syslogd (~85 s) is guest CPU work
   (kextd, kext linking/IOKit start, startup panel), no device timeout; fork/exec JIT changes jit/0253-0255 gave
   nothing on OS X and cost 8.6 0.2-0.5 %, dropped (docs/osx_boot_timing.md, jit_j5.md). Only guest-side or broad
   JIT-speed work is left.
4. Kept on purpose: `claude/ragepro-3d-a11bcf` (3D survey, unmerged), worktree `jit-retrans-gap-ae3d3c`
   (uncommitted jit 0172-0174), `../MacG3-boot` (untracked HPS clock-speed note), origin `922-rtl-card*`.
5. **Speedometer 4.02 benchmarks** (added 2026-12-10, user): download Speedometer 4.02
   (https://www.macintoshrepository.org/33334-speedometer-4-02), install it on the Mac OS 8.6 and 9.2.2 disks, run it
   on the boards and record the scores (CPU, FPU, graphics, disk, the "Performance Rating") against a real Beige G3 /
   reference machines. Session speedometer. **Done 2026-12-10 (docs/speedometer.md):** installed in
   `Mac OS 8.6:Applications:Speedometer 4.02` and `untitled:Applications (Mac OS 9):Speedometer 4.02` (backups
   `<img>.pre_speedometer`; `.pristine` not changed, so `RESTORE=1` removes it). Quadra 605 = 1.0; graphics n/a and
   no PR on any Power Mac. 8.6 640×480: CPU 6.21, Disk 3.86, Math 480.6; 9.2.2 640×480 (VM on): CPU 6.09, Disk
   2.89, Math 472.8; real Beige G3/266 (Low End Mac 2002): 21.05 / 3.54 / 745.5 → CPU ~0.30, Math ~0.64 of it.
6. **ATI 2D acceleration on the 8.6 kit disk** (2026-12-11, session ati-86, docs/ati_86.md): `ATI Graphics
   Accelerator` 3.8.9 alone takes Speedometer Color QD from 0.48 to 2.28 (= full 8.6 install / 9.2.2); iMac ATI
   Driver is inert on the Beige G3 (matches `ATY,RageIIC_C` only), ATI 3D/Video Accelerator add nothing to 2D. No
   boot (Finder 43.8 vs 44.5 s, paired) or Shut Down cost; clean at 640×480 and 1152×870. Kit update script
   `sw/g3cpu/tests/ati86/kit_ati_update.sh` (backup `<img>.pre_ati`, md5-checked; `PRISTINE=1` also does the
   `.pristine`). **Applied 2026-12-11** to MiSTer2 `macos86_scsi.img` + `.pristine` (backups `.pre_ati`); kit 8.6 Color QD now 2.30, Finder 48 s (docs/ati_86.md §7).

7. **JIT speed round 13: the redesign items** (2026-12-11, user reopened the campaign for them,
   `docs/jit_speed_redesign_prompt.md`; branch `claude/jit-speed13-621c6d`, **not merged / installed / pushed**;
   `docs/jit_j5.md` §34). Candidate **i7 = kit + jit/0256** (op-specialised interpret-first loop), jitrom
   `fc867422`, lock-step `6686803d`, prof `c53681e6` (box `~/w/s13/i7/fw`, boards `/media/fat/macg3/s13/fw/*_i7.bin`):
   9.2.2 FINDER2 −1.25 % (94.18 → 93.00 s), 8.6 −2.1 % (44.98 → 44.03 s), OS X within the kit's range; all six gates
   pass (check_series 81 warnings, diffi 60/60 + SMC, lock-step 100 M clean 9.2.2 + 8.6, IFCHECK/IFTEST 0 mismatches).
   Also in the series, prof only: jit/0253 (operand-traffic counters, `tools/opcnt.py`), jit/0254 (interpret-first
   ticks), jit/0257 (lazy-CR bound). Dropped: jit/0255 r3-for-XER (flat, `patches/jit-pending/`), register allocator
   (bound ~0.3–1 %), lazy CR (0.1 % of CR writes dead). Phase 5 (traces) is a proposal in §34 (est. 2–4 %), measure
   first. Install (on OK): `main/jitrom.bin` ← `s13/fw/jitrom_i7.bin`, `main/jitromls_i7.bin`, `jr/boot_lockstep.sh`
   default → it (as v7kit did). Note: §33's dropped OS X changes were also called "jit/0253–0255" in item 3 above;
   they never entered the series, the numbers in `patches/jit/` are this round's.

8. **JIT speed round 14: Phase 5 traces** (2026-12-11/12, user "do the long-trace proposal (Phase 5)"; branch
   `claude/jit-speed14-ed9e48`, **not merged / installed / pushed**; `docs/jit_j5.md` §35). Candidate **x1 = kit i7 +
   jit/0258 (prof counters) + jit/0259 (traces across `b`/`bl` in real-mode and IBAT-mapped code)**: jitrom `6586c653`,
   lock-step `be1d710b`, prof `3d98fa5e` (box `~/w/s14/x1/fw`, boards `/media/fat/macg3/s14/fw/*_x1.bin`). Chain c1:
   9.2.2 −5.3 % (92.45 → 87.55 s), 8.6 −4.1 % (43.78 → 42.00 s), both disjoint; all six gates pass (lock-step 100 M
   clean both, OS X within range). Return stack dropped at its bound (0.4–0.5 %); in-trace branches jit/0260/0261 in
   `patches/jit-pending/` (bound < 0.1 %; x5's same-page trace jump faulted, not debugged). New SMC ELF cases 7–9
   (`tests/gen_smc_elf.py`; on MiSTer2 in `/media/fat/macg3/s14/smc/`). Install (on OK): `main/jitrom.bin` ←
   `s14/fw/jitrom_x1.bin` (backup `jitrom_fc867422.bin`), `main/jitromls_x1.bin`, `jr/boot_lockstep.sh` default → it;
   also copy the new `test_smc.elf` to `main/jr/smc/test/`.
9. **JIT speed round 15: segment-mapped traces, link exits, KWhetstones** (2026-12-12, branch
   `claude/jit-speed15-8a62a9`, not merged; `docs/jit_j5.md` §36). **No product change**; kit stays x1 `6586c653`.
   Kept: jit/0262 (`-DMACG3_JIT_LS_TRACE` lock-step builds trace, `-DMACG3_JIT_LS_SKIP=n` checks from n instructions;
   tooling only). Rejected/parked in `patches/jit-pending/0263-0268` (+ `0263-0268-platform-prof.cc.diff`):
   segment-mapped traces 0263 (correct under LS-trace, diffi, boots, but 9.2.2 3–5 s slower from translation volume:
   86 k traces vs 10 k), same-page trace jumps 0266 (flat), loop look-ahead 0265 (flat, no KWhetstones effect), prof
   counters 0264/0267. Round 14's x5 fault localized to 0260/0261 (LS-trace: 3,560 instructions in one block, no budget
   check). Open: x1's KWhetstones loss (cause not found; profile it). MiSTer1 hung once during a kit boot (cause
   unknown); the "frozen screen" afterwards was the KVM.

Done since the 2026-12-10 morning list: OS X boot-speed-2 merged (849fc73, docs + osxprof rc-hook tools); merged
worktrees/branches removed, old note branches tagged `archive/*`; 7 finished sessions archived; release repo pushed
with JIT v7.

### 6.00 Current state (2026-11-29, `main` at `106ba49`)

Sections 6.1–6.4 below are older dated notes; this block is the current picture. **Boards:** MiSTer1 and MiSTer2
both run core **`8b78b09d`** and kit firmware **`59cedabd`** (`jit/0160–0164`: s2f, `0163` inline `mtmsr`, `0164`
per-page IB-hash drop; lock-step `9075e115`), with `run_main.sh` `1c9bec42` **`DFA=1`** by default (`dfa_alert.py`
reads the frame buffer from VRAM and presses Return on the finished Disk First Aid alert). Details and backups:
`docs/boards.md` §1a and the 2026-11-29 entries.
**2026-12-02:** both boards' `_Computer/MacG3.rbf` is now core **`8e190970`** (8b78b09d + SWIM3 floppy with OSD
insert/eject/swap, `docs/swim3.md`); the kit MGLs used by `run_main.sh`
name it too (`macg3/main/MacG3_fd5a86eff`; old MGLs in `macg3/backup/mgl_0a009f2/`). MiSTer2 8.6 kit boot
times vary 66-90 s run to run on any core or drive state (boards.md 2026-12-02), so the first 89 s was noise, not
the core.

| Boot (`run_main.sh`, fresh core load) | Now | Before |
|---|---|---|
| MiSTer1 Mac OS 9.2.2 to the Finder | **242–248 s** clean boot (no DFA alert), **293 s** dirty (alert dismissed at ~132 s) | 487 s (s2f kit, no DFA) |
| MiSTer2 Mac OS 8.6 to the Finder | **68 s** (template NVRAM) | 73 s |
| MiSTer2 OS X 10.1 (`OS=osx RESTORE=1 BARGS=-v`, fast path) | menu bar **≤ 368 s**, Dock **≤ 422 s** | ≤ 368 / ≤ 439 s (s2f) |

`DMA_ERR` 0 in all of them; 8.6 and 9.2.2 lock-step 100 M clean. Where the 9.2.2 time went and what 0164 + DFA cut:
`docs/jit_j5.md` §8.

**In flight** (own worktrees, not merged):
- `clean-shutdown` — `run_main.sh` ends runs with a clean guest Shut Down (9.2.2 31–32 s, 8.6 16 s; OS X check
  pending). Owns `run_main.sh`.
- `nvram86-slow` — 8.6 reaches the Finder in 68 s from the template NVRAM but 110–111 s from the `nvram_86.bin` saved
  at Shut Down; bisecting the 0x1000 / xPRAM / 0x1400 areas.
- `jit-translate` — cut translate/SMC cost in 9.2.2 extension loading (`jit/0165–0166`).
- `jit-ldst-fallback` — `lwbrx`/`stw`/`stwu`/`lbz` slow paths, **also numbered `jit/0166`**: the two clash, renumber
  one before either merges (overlap expected in `jitc_prof.h`, `prof.cc`, `profreport.py`, near `jitcTlbFillW`).

**Backlog:**
- ~~MiSTer2's Linux died at the end of `RESTORE=1`'s 4 GB image copy/sync~~ **Closed 2026-11-30 (zealous-jepsen,
  `docs/boards.md` §1a, 2026-11-30 "RESTORE=1 death closed").** The one death (2026-11-28 09:57) had an 8.6 guest still running on core #1
  through the copy and the core load after it (old script); the same copy with no guest survived, and every
  `RESTORE=1` since the 11-28 script fix (guest stopped first) passed. Repro with memory logging (4 GB copy, md5,
  core load, then a full `OS=86 RESTORE=1` run): no memory pressure (MemAvailable ≥ 457 MB, the page cache just
  recycles), no dmesg warnings. `run_main.sh` now refuses a copy / core load unless core #1 is STOPPED, refuses
  `RESTORE=1` when `/tmp` (RAM tmpfs) holds > 64 MB or MemAvailable < 160 MB, copies in place (`dd conv=notrunc`)
  and logs memory + dmesg to `logs/restore_<date>.log`.
- ~~BMac is unmodelled (reads 0): OS X brings `en0` up and may wait on DHCP/DNS. Needs a network stub and an A/B
  boot.~~ **Stub done 2026-12-01, not merged (bmac-stub, branch `claude/laughing-cerf-134e8d` 7749551).** `rtl/bmac.v`:
  chip ID B0, SROM MAC 00:05:02:4D:47:33, no PHY, link down, tx drained (FrameSent), rx idle, PIC 42; fit 26,202 ALMs,
  slack +0.420. A/B on MiSTer2: OS X menu bar / Dock unchanged (301/344–356 s after OF ok), network startup 29–30 s
  either way; 8.6 / 9.2.2 unchanged. No measurable gain, so left unmerged; it is the starting point for the next item.
- **Real network interface from the BMac stub (added 2026-12-01, user). IN PROGRESS 2026-12-02 (bmac-net, branch
  `claude/cool-kare-21a9a8`, not merged, not installed):** RTL frame path + `macg3_net` daemon + `run_main.sh NET=1`
  done; Mac OS 9.2.2 (MiSTer1) and OS X 10.1 (MiSTer2, test image with a DHCP service: the stock MacOSPuma2.img has
  none) get DHCP leases and answer pings from the LAN; 8.6 A/B shows no boot cost (`docs/phase2.md` §13). Fit 4 (main
  + SWIM3 + BMac): 27,669 ALMs, slack +0.410 ns; BMac window = seam v3.8. Left: file transfer, OS X image prefs,
  install/merge on the user's OK.
  Original item: Goal: the guest's built-in Ethernet works
  on the board's LAN (Mac OS 8.6/9.2.2 Open Transport and OS X `en0`: DHCP, ping, AppleShare/FTP/HTTP). Start from
  the stub on `claude/laughing-cerf-134e8d`. Steps: (1) BMac TX/RX register model as Mac OS and OS X's BMacEnet use it
  (tx/rx DBDMA channels at Heathrow +0x8200/+0x8300, FIFOs, rx status words, interrupts, multicast hash, promiscuous);
  (2) an MII PHY model so the driver sees link up/speed (or the XCVRIF link bit); (3) a frame path to the HPS: ring
  buffers in shared memory (DDR f2sdram or the LW bridge, cf. `g3disk`/`macg3_blk`) with a doorbell; (4) an HPS-side
  daemon that bridges frames to Linux, a `tap` device bridged to `eth0`, or a raw socket on `eth0` with the SROM MAC;
  (5) MAC from the SROM, settable per board so the two boards don't clash. Tests: tb for the register model and DMA
  descriptors, OF `/pci/mac-io/bmac` probe, 9.2.2 DHCP + ping + a file transfer, OS X DHCP + ping + HTTP, throughput,
  then an A/B boot to check it costs nothing. Risks: the guest's DBDMA on the frame path while core #1 runs, HPS CPU
  load (Main_MiSTer already spins 85–89 %), and Wi-Fi/bridge limits on the board. Refs: AppleBMacEthernet-1.3 source
  (read by bmac-stub), MAME/QEMU `heathrow`/BMac notes, `docs/phase2.md`. Cost: RTL + HPS daemon + core build + board
  tests (days to a week).
- ~~The pointer is lost in the scripted Shut Down (powertest)~~ **Fixed 2026-11-30 (zealous-jepsen).** Cause: the
  locator only knew the arrow bitmap; right after the Finder appears the pointer is the busy cursor, so `goto` gave
  up (`sys.exit`) with the button held for the menu drag, leaving the Special menu open. `macg3_mouse.py` now reads
  the pointer from guest low memory (`Mouse` 0x830) and the menu state from `TheMenu` (0xA26), checks the item
  highlight before the release, always releases the button and closes a sticky menu with Escape; Special menu
  layout per OS (`--os`, default from `/tmp/macg3_guest`). powertest PASS unattended: see `docs/boards.md` 5a.
- **Disk data path through DDR (added 2026-11-29; DEFERRED 2026-11-30, see the end of this item).** Guest disk I/O tops out at ~3.5 MB/s: every request costs
  ~0.15 ms + 0.14 ms/sector (`docs/jit_j5.md` §8), set by the `hps_io` `sd_*` link: Main_MiSTer moves each 512 B
  sector as 256 16-bit words over the HPS bus, one register access per word (~0.55 µs/word), busy-looping on the only
  Linux CPU (97 % in `top` on MiSTer2). The LW block server (`g3disk` / `macg3_blk.v`) is ~2× slower (`docs/phase3.md`
  §6). A plain RAM cache would not help: the boot's 62 MB is likely in the Linux page cache already, and the cost is
  the word-by-word transfer. Idea: keep the request/ack handshake on the slow link, but put the sector data in a
  reserved DDR buffer (written by `g3disk` or a Main_MiSTer-side helper) that `macg3_hpsdisk` / `macg3_blk` reads and
  writes through an f2sdram port (hundreds of MB/s). Possible gain: up to ~22 s of the 9.2.2 boot (21.8 s disk time,
  ~9 %), and it frees the Linux CPU. OS X's disk share on IDE0 is unmeasured; measure it first (per-request count,
  sectors/request and service time, e.g. in disk-cow's `g3disk` runs) to size the gain. Cost: RTL in
  `macg3_hpsdisk`/`macg3_blk`, a DDR buffer protocol, a core build and board tests (days).
  **Measured 2026-11-30, deferred by the user (`docs/disk_ddr.md`):** on kit fw `e509014c` disk service is 11–12 s of
  9.2.2's ~189 s and 26 s of OS X's 462 s to the Dock; the DDR path would save at most ~8.5 s / ~21 s (~5 %), would not
  free the Linux CPU (Main_MiSTer spins 85–89 % with the disk idle), and needs the already-used DDRAM port. Follow-up
  (same day): IDE0 is not slower than SCSI; its higher fit was page-cache misses on the 4 GB USB image after
  `RESTORE=1` (cold vs warm cache: 23.6 vs 18.6 s of OS X disk service).
  **Implemented 2026-12-02 on request (branch `claude/disk-ddr2`, NOT merged; `docs/disk_ddr.md` phase 2):** block
  engine in `macg3_blk` moves sectors between a DDR buffer (PA 0x3A000000) and the drives over the existing ACP master
  (non-cacheable bursts), helper `g3disk --ddr`, `run_main.sh DISK=ddr`. Fit 27,896 ALMs, emu setup +0.220 ns. A/B:
  9.2.2 Finder 190 → 187 s (g3disk default) / 180 s (`--spin-us 100000`), OS X desktop ~−10 / −18 s, 8.6 none / −3…−8 s;
  all clean, fsck OK. Limit now `g3disk`'s polling wake-up, not the data path; Main_MiSTer's busy loop itself costs the
  guest time (always-spin g3disk: 9.2.2 170 s).
- **SWIM3 floppy (added 2026-11-30; done 2026-12-02, merged main 7cb69d5, core `fd5a86eff` 8e190970
  installed as `_Computer/MacG3.rbf` on both boards (`docs/boards.md` 2026-12-02); `docs/swim3.md` §6: OSD insert/eject/swap, 8.6 + 9.2.2 floppy PASS, sector-level
  `rtl/swim3.v`, DBDMA channel 1 (not 2), OSD slot 3, `run_main.sh FLOPPY=`).** The real Beige G3 has a 1.44 MB SuperDrive on a SWIM3 controller in Heathrow
  (+0x15000, DBDMA channel 2, interrupt from the floppy). The core has only `rtl/swim3_stub.v`: every read returns 0,
  so the ROM and Mac OS see no drive. Goal: a working SWIM3 with a disk image (`.img`/`.dsk`, 1.44 MB MFM; 800 K GCR
  optional) served from the HPS like the other drives (MiSTer `sd_*` slot or `g3disk`). Lets the guest read and write
  floppy images (and boot a floppy: Disk Tools, OF/ROM floppy boot). Steps: SWIM3 register model (mode, status,
  phase/select, track/sector ID, DMA via DBDMA ch 2) at sector level rather than raw flux; drive ID/media sense so
  the ROM and the Mac OS floppy driver see a 1.44 MB drive; insert/eject via the MiSTer OSD; tests: ROM probe,
  Mac OS 8.6/9.2.2 mount + read/write + eject, OS X if supported. Cost: RTL + HPS image glue + core build + board
  tests (days). Refs: MAME `swim3.cpp`/`mac.cpp` and the Heathrow notes in `docs/phase2.md`.
- **JIT speed campaign: STOPPED 2026-12-07 (user), kit stays at j5 `343e0c41`.** Rounds 1-11 done; round 11 kept
  nothing and the campaign stop rule fired (`docs/jit_j5.md` §30). The round entries below are history. Further
  work only as a redesign (register allocator ~2-3 %, op-specialised interpreter), on an explicit user request.
- **JIT register map (added 2026-12-07, user request after the campaign stop; branch `claude/jit-regmap-b7e2`, not
  merged; `docs/jit_j5.md` §31).** jit/0238: guest CR, XER, r29, r24, r4 pinned in host r4–r7/r9 across all blocks
  (stores at the dispatch stubs, loads at `.Ljump`, helper calls through `jitcCallMap`), the jit/0151 GPR cache off
  (its registers; alone it was a net loss: 9.2.2 −4.7 %, 8.6 −3.6 %). jit/0239: CR insert, CR tests and gen_ls use the
  mapped registers in place. Candidate **m3 jitrom `103f71ab`** (lock-step `b0929ead`, prof `321241e0`). Paired vs
  kit j5: FINDER2 **9.2.2 94.75 → 88.43 s (−6.7 %)**, **8.6 46.10 → 42.95 s (−6.8 %)**, disjoint. check_series pass
  (81 warnings), diffi 60/60 + SMC both heats, lock-step 100 M clean 9.2.2 + 8.6, OS X same shots, Shut Down 31 s,
  91 boots clean. jit/0240 (cache off alone) and 0241 (ALU in place, −0.37 % on 9.2.2) in
  `sw/g3cpu/patches/jit-pending/`. Waiting for the user's OK to merge and install.
- **JIT speed, next round (added 2026-12-02, user; first round done 2026-12-02, branch `claude/gallant-ramanujan-263eff`,
  not merged/installed).** Items 1 + 4 as jit/0179–0189 (`docs/jit_j5.md` §19): dispatcher returns IB-hash hits
  directly, two-way IB hash, link budget, direct exits out of the page link through a per-site cache validated by IB
  table tags, BAT changes drop only the affected tables, cache hints no code, divw/divwu helper, interpreter word
  accesses via the soft-TLB, mtmsr POW inline (item 4's imm12, IB context mask and debug-log fixes were already in
  0170–0172; code-page stores already go through 0167's jitcLsFast). fw j6 `afa94aca` (ls `c0b22faa`, prof
  `bcf753f6`) vs kit `2aac6100`: **9.2.2 171.0 → 166.5 s, 8.6 vB1_10 81.7 → 74.5 s, OS X menu bar/Dock −28.5 s
  (257/287 → 229/259)**; lock-step 100 M clean on 9.2.2 and 8.6, Linux JIT diff set 60/60 + SMC. No RAS for blr
  (no cheaper than the hash here, §19). Install needs the user's OK. **Round 2 done 2026-12-03 (branch
  `claude/jit-speed2`, merged into main and installed 2026-12-03), jit/0190–0198 (`docs/jit_j5.md` §20):** BATs part of the context key
  (9.2.2's IBAT/DBAT0/1 off/on toggles become context switches), 16 contexts, a context miss retargets the LRU victim
  per segment (xnu's kernel code survives), TC eviction drops only the evicted pages' IB entries (no more global IB
  flush), tlbie scans only contexts/eighths of a page that had IB entries, interpret-first threshold 8 → 32, prof
  counters (0190). **Installed on both boards 2026-12-03 (user OK; backup `main/jitrom_afa94aca.bin`, lock-step
  default `main/jitromls_t6.bin`).** fw t6 `885d553e` (ls `11314a7a`, prof `291165ea`) vs kit j6 `afa94aca`: **9.2.2 161.7 → 155.3 s,
  8.6 vB1_10 77.0 → 72.0 s (before the Internet tools went onto the 8.6 disk; with them 77 = 77 s), OS X menu bar/Dock −15.5 s (236.5/268.5 → 221/253)**; lock-step 100 M clean on 9.2.2
  and 8.6 (t6); Linux JIT diff set 60/60 + SMC. Open: 8.6 lock-step sometimes stops at ROM `ff80b5e8` (kit j6
  lock-step fw too, intermittent) since the Internet tools went onto the 8.6 disk (likely tlbie congruence-class
  semantics, §20); tlbie still 2.0 % on OS X; VSID-tagged fill cache. **Follow-up 2026-12-04 (branch
  `claude/jit-tlbie-class`, merged into main and installed on both boards 2026-12-04 with the user's OK: kit fw c4
  `fda60a55`, backup `main/jitrom_885d553e.bin`, lock-step default `main/jitromls_c4.bin` `4bd8e53e`), jit/0199 (`docs/jit_j5.md` §21):** tlbie drops the 750's whole TLB
  congruence class (EA bits 12–17) from soft-TLBs/code TLBs, IB entries through per-context per-set page lists
  (other pages of the set re-walked, kept while the PA is unchanged), contexts that filled nothing of the set
  skipped; OS X tlbie 2.03 % → 0.58 % (+0.34 % page drops) of core #1. The 8.6 `ff80b5e8` stop did not recur and a
  diagnostic build found no stale set entries: cause still open (maybe a lock-step artefact).
  **Round 3 done 2026-12-04 (branch `claude/funny-boyd-46667d`,
  not merged; a8 installed), jit/0210–0215 (`docs/jit_j5.md` §22; measured without 0199):** translated code is I-cache/L2 bound (new
  `tools/tcprof.py` decodes profile samples against a TC dump), so load/store slow paths and conditional-branch exits
  go out of line after the run, the CR insert is 8 words, cmp + bc branches on the host flags, branches keep the GPR
  cache, interpreter fallbacks go through a C helper. fw a7 `c6dd742d` (ls `d2c7c966`, prof `f8071a78`) vs kit t6
  `885d553e`: **9.2.2 FINDER2 142.5 → 121.3 s (−15 %), 8.6 vB1_10 63.2 → 56.1 s (−11 %, the Internet-tools disk that
  gained nothing in round 2), OS X menu bar/Dock −39/−33 s (218.5/234.5 → 179.5/202)**; Linux JIT diff 60/60 + SMC,
  lock-step 100 M clean, check_series pass. Profiling builds' in-code counters cost ~13 % of core #1 (why prof boots are
  slow). Rebased on 0199: **a8 `54ea3df3` (ls `d29b8473`)** = c4 + 0210–0215, same gains vs kit c4 (9.2.2 143.2 → 121.9 s, 8.6 63.6 → 56.3 s), lock-step clean; **installed on both boards 2026-12-04 (user OK): `main/jitrom.bin` a8, backup `main/jitrom_fda60a55.bin`, lock-step default `main/jitromls_a8.bin` (`jr/boot_lockstep.sh`, old `jr/boot_lockstep.sh.c4`)**. Next round: below. Original text: Kit fw `2aac6100` (tc2). Candidates from the
  profiles in `docs/jit_j5.md` (§12 "Next", §13, §15 ranked list, §17), biggest first:
  1. **Dispatcher / block chaining**: `jitcNewPC` ~10 % of core #1 on 9.2.2 (55 k entries/s, 46 % IB-hash hits).
     Link translated blocks directly (patch exit stubs, unlink on SMC drop / eviction / context reset), a small
     return-address stack for `blr`, a larger or better IB hash. Est. 5-10 % on every OS.
  2. **MMU context cost (OS X)**: `jitcMmuContext` + `ppc_effective_to_physical` + `jitcTlbInvalidatePage` ~8 %;
     under tc2 still ~39 k soft-TLB flushes from context misses and ~30 k of 40 k IB resets from address-space
     switches. Keep entries for more contexts (tag, don't flush), per-context fill cache. Est. -10 to -20 s OS X.
  3. **Short-lived 68k-emulator code (8.6/9.2.2)**: ~4,900 freshly written ~11-word blocks/s; translation is ~28 %
     of core #1 on 8.6 (§13). A cheap first-pass translator, or tune rg6's heat threshold (`gJitcHeatN`) per page.
  4. Small fixes (hours each, a few s per boot): `arm_try_encode_imm12` in O(1) (`asmMOV` 4.8 %; patch
     `jit-smc-retrans_0170_imm12.patch` host-checked, not on a board); inline the `mtmsr` slow path, `lwarx`/`stwcx.`,
     `dcbt` (no-op), `divwu`, `icbi`, `dcbst` fallbacks (~2-3 %); stores to data words on code pages (~86 k/s) via
     jit/0167's code-page store path; `jitcIbDropWords` per-page context mask instead of 9 table probes per word;
     early return in `jitcDebugLogNewInstruction`/`jitcDebugLogAdd` when logging is off (0.5 %).
  5. Longer term: better code generation (lazy CR flags, guest registers kept in ARM registers across blocks;
     translated code is still ~50-55 % of core #1); PL310 L2 lockdown/partition for core #1 (shares the 512 KB L2
     with Linux + Main_MiSTer at 80-89 % CPU; untested).
  Suggested first round: 1 + all of 4, one A/B on 9.2.2 (MiSTer1), 8.6 (several runs: 66-90 s spread) and OS X
  (MiSTer2), lock-step 100 M clean on 8.6 and 9.2.2.
- **JIT speed, round 4 (added 2026-12-04, from round 3's profiles, revised after the a8 prof run; ranked list in
  `docs/jit_j5.md` §22 "Next").** Kit fw a8 `54ea3df3`. Product share of core #1 on 9.2.2 unless noted:
  1. **IB-hash exits (~10 %)**: shorten the fixed cost of every blr/bctr exit (budget, table pointer,
     current_code_base store); est. 2–4 %.
  2. **Stores into code pages (9.2.2, ~3 %)**: 16.7 M to the Finder through `jitcLsFast` + physical write + SMC check;
     inline path for stores to code-page words that hold no translated code.
  3. **Soft-TLB miss path (~1.5–2.5 %, 9.2.2 and OS X)**: inline RAM misses are 2.2 M (9.2.2) / 7.8 M (OS X, mostly
     empty slots); `jitcLsFast` refills them itself instead of the interpreter; hashed index only for 9.2.2's 1.5 M
     conflicts.
  4. **Short-lived 68k code (~11 % on 8.6 vB1_10, ~2 % on 9.2.2)**: cheap first-pass translator; larger job.
  5. Small: current_code_base load for bl/bcl LR (3.8 % of JIT samples); native lwarx/stwcx. (~1 %).
  6. Long term: guest registers across linked blocks.
  Suggested next session: 1 and 2 (each with a product 9.2.2 boot first for any code-layout change), A/B 9.2.2 + OS X,
  lock-step 100 M on 9.2.2 and 8.6.
  **Done 2026-12-04 (items 1–3, branch `claude/jit-speed4-05f64c`, not merged; `docs/jit_j5.md` §23):** jit/0216 link
  budget in r8 + table pointer off r11, 0217 code-page stores in asm (per-line map), 0218 `jitcLsFast` refills soft-TLB
  misses. Candidate **b3 jitrom `9ccb9028`** (lock-step `9566c5d1`, prof `97246e9a`; boards `s4/fw/`). 9.2.2 FINDER2
  122.4 → 118.0 s (**−3.6 %**, 4 K + 4 b3, two K x x K chains), 8.6 vB1_10 flat (−0.35 s), OS X same shots. check_series
  pass, diffi 60/60 + SMC both heats, lock-step 100 M clean 9.2.2 + 8.6, all boots clean Shut Down. Merged (main
  10cd5ce) and installed on both boards 2026-12-04 (user OK).
- **JIT speed, round 5 (added 2026-12-04, user "Do items 1, 2 & 3"; branch `claude/jit-speed5`, merged e6d8faa;
  `docs/jit_j5.md` §24).** jit/0219 prof SPR counts, 0220 combined CTR+CR `bc` + `twi` native, 0221 interpret-first and
  interpreter costs (fixes 0217's 8.6 line-recompute cost, byte/half soft-TLB fast path, throttled polls), 0222 PVR / SPR 0 /
  `icbi` / `lwarx` / `stwcx.` without the interpreter, 0223 the page's EA as a constant (LR, direct exits; pages entered at
  another EA dropped and translated with loads). Candidate **c1 jitrom `e8a6a9fc`** (lock-step `7957c15a`, prof `681f138d`).
  FINDER2 9.2.2 117.8 → 111.8 s (**−5.1 %**), 8.6 vB1_10 55.5 → 52.5 s (**−5.3 %**), OS X menu bar/Dock one shot (~15 s)
  earlier. check_series pass (81 warnings), diffi 60/60 + SMC both heats, lock-step 100 M clean 9.2.2 + 8.6, all boots
  clean Shut Down. Merged (main e6d8faa) and installed on both boards 2026-12-05 (user OK). Next: §24 "Next" (first-pass translator for 8.6's
  short-lived code, rfi through the hash, registers across blocks).
- **JIT speed, round 6 (added 2026-12-05, coordinator: §24 "Next" items 1–2; branch `claude/jit-speed6-9c611b`, merged
  f4a3d2a; `docs/jit_j5.md` §25).** jit/0224 `rfi` through the IB hash (jit/0160's old hang not reproduced: a diagnostic with
  the old byte-swapped r10 reload boots, 56 s slower; most likely cause that reload, not proven), 0225 TB/DEC divide by
  multiply, 0226 interpret-first re-entry. Candidate **e3 jitrom `658bad01`** (lock-step `adf2d9eb`, prof `2d728325`).
  FINDER2 9.2.2 112.12 → 112.08 s, 8.6 vB1_10 52.33 → 52.45 s (both flat, 6 + 6 boots each); OS X Dock one shot (~14 s)
  earlier on both e3 boots, menu bar same shot. Prof: 9.2.2 dispatches 6.22 → 4.59 M. Heat sweep on 8.6: default 8 best.
  check_series pass (81 warnings), diffi 60/60 + SMC both heats, lock-step 100 M clean 9.2.2 + 8.6, all boots clean Shut
  Down. Merged (main f4a3d2a) and installed on both boards 2026-12-05 (user OK); kit checks 9.2.2 122 s, 8.6 53 s, OS X clean.
- **JIT speed, round 7 (added 2026-12-05, coordinator: profile the flat 9.2.2 / 8.6 boots; branch
  `claude/jit-speed7-efe894`, merged 82cdb4b; `docs/jit_j5.md` §26).** Profile:
  boots are CPU-bound with a fixed guest instruction count, so the emitted templates are the lever. jit/0227 soft-TLB tags
  are page numbers (one `teq r2, rX, lsr #12` per inline load/store, −2 words), 0228 forward same-page branches skip the
  link-budget check (36 → 20–28 bytes; lock-step builds keep the old form), 0229 constant-EA pages' direct exits check
  the link-cache tag only. Candidate **g3 jitrom `2c6f85ff`** (lock-step `fb40f96b`, prof `3d5acfe2`). Paired K x x K
  ×2 vs kit e3: FINDER2 **9.2.2 112.0 → 106.4 s (−5.0 %)**, **8.6 vB1_10 52.3 → 50.3 s (−3.8 %)**, ranges disjoint; OS X
  menu bar / Dock same shots, Shut Down 36 s. check_series pass (81 warnings), diffi 60/60 + SMC both heats, lock-step 100 M clean 9.2.2 +
  8.6, all boots clean Shut Down. Merged (main 82cdb4b) and installed on both boards 2026-12-05 (user OK);
  kit checks 9.2.2 118 s, 8.6 52 s, OS X clean. Not pushed. Next (§26): thread branch-to-branch cross-page exits, conditional returns in line, a second-level
  soft-TLB in C.
- **JIT speed, round 8 (added 2026-12-06, coordinator: §26's Next list; branch `claude/jit-speed8-914739`, not merged;
  `docs/jit_j5.md` §27).** Prof counters first. jit/0230: conditional returns (`bclr` with a CR test) get their IB-hash
  exit in line again instead of jit/0214's cold code: 95 % of their 131 M executions (9.2.2) are taken. Measured and
  dropped: threading same-page jumps through one-instruction cross-page `b` blocks (only 1.2 M of 177 M link exits),
  and a C second-level soft-TLB (32 % hits, but 0.3–0.5 s slower); their patches are in the session notes
  (`jit-speed8-dropped/`). Candidate **h8 jitrom `b2d8dba4`** (lock-step `96a26dc3`, prof `e30ec39f`). Paired
  `K h8 h7 K h7 h8 K h8 h7 K` vs kit g3: FINDER2 **9.2.2 107.15 → 103.97 s (−3.0 %)**, **8.6 vB1_10 50.63 → 49.60 s
  (−2.0 %)**, ranges disjoint; OS X same shots, Shut Down 36 s. check_series pass (81 warnings), diffi 60/60 + SMC both
  heats, lock-step 100 M clean. Waiting for the user's OK to merge and install. Next (§27): find what enters the hot far
  direct exits, per-site layout of conditional bcctr, the asmDispatchRel emitAssure size mismatch.
- **JIT speed, round 9 (added 2026-12-06, coordinator: §27's Next list; branch `claude/jit-speed9-137658`, merged b896eb8;
  `docs/jit_j5.md` §28).** The hot far direct exits of §26/§27 were the translation cache's **fragment switches**: with
  512-byte fragments a direct exit (176-byte assure) started a new, usually non-adjacent fragment a third of the time,
  and every execution took a far `b` into a cold line: 352 M executed far switches to the 9.2.2 Finder (prof counter
  jit/0231), 7.2 % of all samples on the landing word. jit/0232: 4 KB fragments (far switches 352 → 35 M, eviction batch
  kept at 2 MB); jit/0233: `asmDispatchRel` assures the size it emits (§27 item 3). Candidate **i3 jitrom `d345895f`**
  (lock-step `61da71a9`, prof `942384d5`). Paired `K i3 i3 K i3 K K i3` vs kit h8: FINDER2 **9.2.2 104.40 → 96.15 s
  (−7.9 %)**, **8.6 vB1_10 49.70 → 46.45 s (−6.5 %)**, ranges disjoint; vs round 7's g3 in one chain −10.7 % / −8.3 %.
  OS X: Dock in the first shot (157 s) vs K's second (170 s), Shut Down 31 vs 36 s. check_series pass (81 warnings),
  diffi 60/60 + SMC both heats, lock-step 100 M clean 9.2.2 + 8.6, all boots clean Shut Down. OS X runs in `s9/step.sh`
  now end at 240 s. Merged (main b896eb8) and installed on both boards 2026-12-06 (user OK); kit checks 9.2.2 105 s,
  8.6 49 s, OS X Shut Down 31 s, all clean. Not pushed. Next (§28): the far switches left (adjacent
  allocation), dispatcher per-reason split, C load/store slow paths.
- **JIT speed, round 10 (added 2026-12-06, coordinator: §28's Next list; branch `claude/jit-speed10-6334c0`, merged eb34ba1;
  `docs/jit_j5.md` §29).** Measured and dropped: the far fragment switches left (32.0 M of 33.9 M go to a fragment next
  to one owned by another page; adjacent allocation would remove 1.9 M, ~0.05 s; patches in the session notes
  `jit-speed10-dropped/`) and a dispatcher split (jit/0234, prof counter: 4.46 M entries on 9.2.2, program exceptions
  1.46 M, IB conflicts 0.59 M, budget 0.2 M, the rest the way back from interpret-first blocks; no reason ≥ 1 %).
  jit/0235: the page-table walk reads the PTEGs off `gMemory` and writes R/C back only when they change; jit/0236: the
  walk skips the BAT loops for segments no valid BAT covers. Candidate **j5 jitrom `343e0c41`** (lock-step `3afd8313`,
  prof `174e1edb`). Paired `K j5 j5 K j5 K K j5` vs kit i3: FINDER2 **9.2.2 95.75 → 94.90 s (−0.89 %, disjoint)**, 8.6
  46.15 → 46.30 s (flat); 0236 alone vs j4 −0.33 s (overlapping), kept with 0235 (same function). OS X same shots,
  Shut Down 31 s. check_series pass (81 warnings), diffi 60/60 + SMC both heats, lock-step 100 M clean 9.2.2 + 8.6, all
  56 boots clean Shut Down. `boot_lockstep.sh` default → `jitromls_j5.bin` (branch only). Register allocation across
  blocks written up as a proposal (~2–3 %), not started. Campaign stop rule: not fired; one more round under 1 % on both
  OSes fires it. Merged (main eb34ba1) and installed on both boards 2026-12-06 (user OK): kit firmware j5 `343e0c41`.
- **JIT speed, round 11 (added 2026-12-07, coordinator: §29's Next list; branch `claude/jit-speed11-b7e2`, not merged;
  `docs/jit_j5.md` §30). Campaign stop rule fired: recommend stopping JIT speed work at kit j5.** Item 1 (stores into
  code pages, 16.5 M to the 9.2.2 Finder) tried twice as jit/0237: k1 (checks + store in every store's cold stub) and
  k2 (8-word stub + shared stackless `jitcStoreCodeHost`). Both passed every gate (check_series 81 warnings, diffi
  60/60 + SMC both heats, k1 lock-step 9.2.2 100 M clean) and both were slower in paired chains vs K = j5: 9.2.2
  +0.81 % (k1) / +0.74 % (k2), disjoint; 8.6 +0.9 % / +1.5 %. Same-day prof: `jitcLsStore_asm` −1.23 s, translated
  code +1.41 s / +0.97 s (bigger stubs: emitted words +20 % / +8 %, evictions +20 % / +8 %). jit/0237 not in the
  series (patches in the session notes `jit-speed11-dropped/`). Items 2–5 (interpret-first loop, 8 KB fragments, IB
  hash 15 bits, program exceptions) dropped at step 2, bounds ≤ 0.2–0.9 %. 41 boots, all clean Shut Down. Left: two
  redesigns, each under ~5 % (register allocator ~2–3 %, op-specialised interpret-first interpreter ~2 % / ~4 %),
  written up in §29/§30, not started. Nothing to install; kit stays j5.
- **CD-ROM boot + saved OSD settings (added 2026-12-08, user; branch `claude/cdboot-osd`, not merged, not installed;
  `docs/cdrom_boot.md`).** OSD "Boot from" (Hard disk / CD-ROM) and "RAM" (128/256/64 MB), seam v3.10 OSD register
  0x94, kept across core loads by stock Main_MiSTer System > "Save settings" (`config/MacG3.CFG`). `run_main.sh`:
  `CD=<iso>`, `BOOT=hd|cd` (default from the OSD), holds ADB C for a CD boot, and while a disc is in the drive sets
  the xPRAM default startup device (blank template xPRAM replaced by `xpram_beige.bin`, else the ROM boots any CD).
  MiSTer2: 9.2.2 CD boots, hard disk boots with the CD in the drive, no-CD boots unchanged, CFG -> OSD -> run_main
  end to end on core `9d80b94a` (28,691 ALMs, slack +0.113 ns). Left: OS X CDs, eject/media change, slower boots from
  the inserted xPRAM.
- **Main_MiSTer busy loop (added 2026-12-03, coordinator; measured 2026-12-04, main-mister, branch
  `claude/affectionate-lamport-4fa035`, not merged; installed on both boards 2026-12-04, user OK).** `docs/main_mister.md`. Stock Main_MiSTer
  never sleeps on a core (input `poll()` timeout 0): ~37 % of core #0 during a boot, ~9-14 M L1I refills/s into the
  shared L2/DDR. It slows the guest through memory traffic, not CPU time (an ALU spin on core #0 costs nothing, a
  512 KB stream +31 s). Fix: `tools/mmprobe/mmidle.so`, an `LD_PRELOAD` shim for the stock binary (input poll sleeps
  20 ms while the MacG3 core is loaded, flat out for 200 ms after each image seek), `run_main.sh MMIDLE=20` default
  (`MMIDLE=0` = off; kit `run_main.sh` `e9582234` + `main/mmidle.so` `b0547a75`, `docs/boards.md` §1a).
  A/B: 9.2.2 Finder **-6.5 s** (5 paired runs, 149.3-150.2 -> 142.9-143.8 s after OF ok), OS X menu bar ~-12 s
  (median 282 -> 270 s), 8.6 no change, hps_io floppy/disk unchanged; Main_MiSTer CPU 37 % -> 1-7 %. PL310 lockdown
  of Linux to one L2 way is worse (+18-28 s), so the JIT item 5 "L2 partition" must not starve core #0.
  Left: merge the branch to main; a Main_MiSTer patch doing the same without a preload. (OSD floppy swap STEP4 "failure" = the test's stale default
  core; 7/7 PASS on the kit core with the shim, 2026-12-04, docs/swim3.md §6.)

### 6.0 Housekeeping

Done 2026-11-15 (branch `claude/housekeeping-5d1a`): merged branches/worktrees deleted (all of them, §3 "Git"),
patches refreshed (zero offset/fuzz), `.gitignore` covers `sw/ROM/` and `.codegraph/`.
**2026-11-29 (branch `claude/housekeeping-851075`):** 17 merged, clean worktrees older than 24 h removed with their
local branches (`git worktree remove`, `git branch -d`; no remote branches touched). Kept: the four in-flight
worktrees above; merged ones touched in the last 24 h (`core-main`, `disk922-speed`, `fw-0164-install`,
`fw-s2f-install`, `jit-mtmsr`, `jit0159-merge`, `runmain-osx`); and branches with commits not on `main`
(`922-rtl-card` 3, `combined-fit` 2, `hps-disks` 1, `l2hwf-fix` 1, `osx-boot-speed2` 1, `recursing-cartwright` 5,
`relaxed-swartz` 1) plus `divw-by-zero` (uncommitted `progress.md` notes). List: `.agents/progress.md` 2026-11-29.

### 6.1 Track C — J2 → J3

J1 exit and the J2 gate (≥ 25 MIPS) are met (`docs/jit_j2.md`). Next, from `docs/jit_j2.md` "Next": soft-TLB for the
remaining memory ops (lmw/stmw, FP, byte-reversed); the Linux gap (27.9 vs 66.9 MIPS: one `cacheflush` per
translation fragment → batched flush); inline indirect-branch hash (`blr`/`bctr`) and cross-page direct branches;
register caching; a full lock-step `test_bench` run with `jit/0120–0122` (2+ h on the board). New patches from
`jit/0123`. Not yet done: running the ROM (`--flavour rom`) under the JIT.

### 6.2 Boot disks — past the extensions

**2026-11-23:** Mac OS 9.2.2 reaches an idle Finder in the sim with the C++ model card (SCSI, `bye`, Return on the
Disk First Aid alert; menu bar, desktop pattern, icons); keyboard and mouse button reach the Finder, mouse motion
does not (ADB follow-up). With the Rage Pro **RTL** card it crashes at ~13 341 requests — needs card interrupts and
RTL access timing together (`docs/debug_922_crash.md` §13; session `922-rtl-crash`). Mac OS 8.6: NanoKernel stop
not re-checked in the sim; on the board (MiSTer2 core #1, interpreter, `hps_io` SCSI) 8.6 reaches the NK nap loop
and stops on real-time VIA/Cuda/Time Manager behaviour (`docs/phase3.md` §6). IDE1 is unmodelled. The NanoKernel
debugger expects an SCC at `0x74000000`/`FF000000` (master aborts), so its dump is invisible. History:
[`docs/handover_boot_disk.md`](handover_boot_disk.md).

### 6.3 Phase 5a — Rage Pro finish

`docs/phase5a.md` "Left": a clean DingusPPC reference trace and diff over the display window (POST, OF, after `bye`),
OF output on the screen (`output-device screen`, or why `" screen" output` stays on ttya), run the legacy backend
with `phase5/0500`, the VBLANK interrupt to the PIC. **2026-11-23:** the RTL card is on the board (`ragepro_sys`,
VRAM in DDR3, `docs/phase5.md` "Board"): Toolbox grey desktop + "?" on MiSTer1 HDMI (power-cycle the board before
judging video). Open: 9.2.2 on the RTL card (§6.2), 2D throughput.

**To do (added 2026-12-06, user): Rage Pro 3D support (Phase 5b).** The RTL card has the 2D engine only (`docs/phase5.md`:
"No 3D (5b)"). Add the Rage Pro 3D engine (setup/triangle engine, texture mapping, Z buffer, alpha blend, scaler/overlay
as the ATI drivers use them) so the Mac OS ATI 3D accelerator / RAVE / QuickDraw 3D and OpenGL paths run in hardware.
Start: list which 3D registers and command paths the Mac OS 9 ATI drivers (ATI Rage Pro / RAVE engine) touch, in the sim
first, then size the RTL against the ALM budget.

### 6.3a Phase 3 — finish the bring-up

`docs/phase3.md` §5. Re-fit with the merged RTL done 2026-11-20 (box, Quartus 17.0): 16 115 ALMs (38 %), clk_sys setup
+1.243 ns, hold ≥ +0.237 ns, all clocks met; the ATA/SCSI/CD models are tied off on the board and mostly pruned,
so serving disks from the HPS will cost more. Not run on the board after the merge. Open: M3-5 evidence for the ATA probes
(per-window MMIO counters or a late trace); the 7 DBDMA accesses outside RAM/ROM; the chime by ear (user); log-ring
overrun at start with `--bus-trace`; H2F/LW/ACP latency numbers; boot from the OSD (user); Linux-process `mister`
backend, Main_MiSTer launcher, ADB from MiSTer input, disk images served from the HPS.
**2026-11-23:** disk images are served from the HPS (`hps_io` SC0 SCSI ID 0, SC1 ATA IDE0, SC2 CD ID 3; per-unit
LW override with `g3disk`; `docs/phase3.md` §6); ADB input through seam registers (`g3core adb`), not yet from
MiSTer USB. MiSTer2 is set up for core #1 (`docs/boards.md`); JIT ROM firmware prints nothing on the real core.
Next free patch numbers: phase2/0029; jit/0130–0139 (reserved by hps-disks, unused) or 0143.
**2026-11-21 (`claude/phase3-mister-backend-fd7be8`):** Linux-process `mister` backend done (`phase2/0025`,
`docs/phase3.md` "Linux-process `mister` backend"): ROM → OF `ok` + `printenv` on ttyS1, MMIO trace identical to the
bare-metal run, `bye` → MESH scan + ATA probes on both channels counted (M3-5 met); bridge latency measured (H2F 205 ns
read / 230 ns write, LW 332 ns, SO stores not posted). Next free phase2 patch after 0024 (9.2.2 session) and 0025: 0026.

### 6.4 Phase 1b leftovers (small, any session)

- **T0.5 JTAG**: OpenOCD (or Arm DS) over the on-board USB-Blaster II, halt/resume core #1 alone while Linux runs.
- **Full 8 h soak**: `./soak.sh 210` in `/media/fat/macg3/p1b` (NeXT or MacG3 placeholder core loaded).
- **Placeholder core**: `/media/fat/_Computer/MacG3.rbf` is a copy of the NeXT core; replace with a minimal MacG3
  test core (no DDR traffic in the carve-out) or the Phase 3 core.

## 7. Board state (last recorded 2026-11-12, ~15:30; current kit: §6.02 and `docs/boards.md`)

- Booted through **Computer → MacG3** with `maxcpus=1` (core #1 held in reset); NeXT-based placeholder core;
  `g3mem.ko` unloaded.
- Product boot files: `/media/fat/_Computer/MacG3.rbf` (NeXT copy) and `MacG3.txt` (`v=loglevel=4 maxcpus=1`). The
  `.txt` only takes effect when MacG3 is **picked in the OSD**; `load_core` via `/dev/MiSTer_cmd` ignores it.
- **Undo**: `echo 1 > /sys/devices/system/cpu/cpu1/online` gives Linux core #1 back without a reboot; deleting
  `MacG3.txt` (and `MacG3.rbf`) stops the single-CPU boot. Loading another core does **not** restore cpu1.

## 8. Known environment issues

- The desktop app's PreToolUse hook has timed out intermittently, blocking some tool calls. Retry or restart the app.
- App sessions can push to GitHub (since 2026-11-16, when the housekeeping session pushed 66bbac7); still only with
  the user's OK. The repo has had a local branch named `origin`, so push with
  `git push origin refs/heads/main:refs/heads/main`. DNS via the router has been flaky; Tailscale DNS worked.
- The build box has no `arm-none-eabi` toolchain; the firmware uses Arm GNU 10.2 `arm-none-linux-gnueabihf`
  freestanding, with its own AEABI runtime (`platform/baremetal/rt/`).
- The pearpc submodule is not initialised in worktrees; copy it from the main checkout
  (`git -C <main>/sw/g3cpu/pearpc archive 2e27a1f`).
- The context7 MCP server failed to connect (keychain credential read failure).
- `/media/fat` on the board is mounted `sync`: writing big traces there is slow.

# MacG3 — session handoff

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
| MacG3 changes to PearPC, as a patch series | `sw/g3cpu/patches/phase0/0001–0004`, `phase1/0005–0011`, `phase1b/0012–0017`, `phase2/0018–0020`, `jit/0100–0117` (apply in that order) |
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

Patch numbering: Phase 1b used 0012–0017; Phase 2 uses `phase2/0018–0020` (verilator backend, generic `mcrxr`, SPR 959). **Next free: 0021.** The JIT series is `jit/0100–0117`; it continues at 0118.

## 3. Status

| Phase | Status | Key result / where |
|---|---|---|
| 0 Baselines | done 2026-11-10 | Interpreter 6.83 MIPS; `/dev/mem` uncached (2.7 MIPS) → g3mem; `__clear_cache` 3.1 µs/KB + 2.4 µs/call; dispatcher 28 cyc/block vs 11 linked; no FMA on A9 |
| 1 Bus seam | done 2026-11-11 | `BusBackend` (`pearpc_legacy`, `null`, `verilator`/`mister` stubs); 11/11 test ELFs; real Beige ROM runs from `0xFFF00100` through Grackle/Heathrow/Cuda set-up on `null`; IRQ polled every 64 instr; TB = global timer / 12 |
| 1b Bare-metal core #1 | **done 2026-11-12, merged 2026-11-14** | `test_bench` on core #1 **7.54 MIPS LE, 7.79 MIPS BE8** (Linux 6.83); 11/11 ELFs LE and BE8; ROM's first 1000 MMIO accesses identical to Linux; soak 25/25 (~1 h); 200/200 start/stop; product boot (`MacG3.txt`, `maxcpus=1`) verified. Not done: JTAG (T0.5), full 8 h soak |
| Track C J0 | done | `docs/jit_j0.md`: fresh A32 emitter at the JITC method layer, PearPC translator/translation-cache structure kept |
| Track C J1 | **JIT builds, links, 11/11 ELFs and test_bench (exact count, 2.92 MIPS) under the JIT; lock-step clean over all of test_bench, 1.04 × 10⁹ instructions (J1-S3 met, 2026-11-15); J1 exit not met (J1-S2)** | `jit/0100–0117`, results in `docs/jit_j1.md` §6. test_bench was never live-locked (JIT 2.4× slower than the interpreter). Lock-step + J1-D differential ELFs found and fixed `srawi.` CR0 (×2) and `mcrxr` (×2). JIT counts instructions, TB/DEC advance in icount. Open: no BE8/bare-metal JIT build (J1-S2), JIT slower than the interpreter (J2), no ROM-window execution, OE=1 ops unimplemented in the JIT (generic interpreter has them since `phase2/0021`) |
| 2 Co-sim + chipset RTL | **merged 2026-11-14; P2-1/3/4/5/6/7/8 done (P2-3/P2-5/P2-7 guest from `claude/p2-5-boot`, merged 2026-11-19)** | ROM → POST → OF `ok` on ESCC → `bye` → NanoKernel → 68k Toolbox → boot-device search (MESH bus scan + ATA probes, repeating without a disk) in Verilator sim; guest xPRAM in NVRAM, guest RTC via Cuda one-second packets; 158/158 block bench checks; MMIO trace diff vs a locally built DingusPPC: 5981/6000 accesses identical to OF `ok`; DBDMA engine plays the POST startup chime (DBDMA → AWACS, WAV capture in the sim); ADB keyboard + mouse behind Cuda (autopoll), same ADB traffic as the ref. Legacy SCC window (+0x12000) shares one Z85C30 cell with the MacRISC window, with Rx/Tx interrupts on PIC 15/16. Fixes: `phase2/0021` (OE=1 arithmetic, e.g. `addo.` in the 68k emulator), PIC Mac OS mode (IntClear bit 31, transition events), `rtl/mesh.v` empty bus (`docs/phase2.md` §6); from the diff: AWACS Screamer status, TDA7433, DBDMA registers, Cuda one-second packets (§8) |
| 5a Rage Pro model | model + 15/15 unit checks; integration missing; **not merged** | Branch `claude/affectionate-williamson-4a8c09`: `sim/ragepro/` (PCI config `0x1002:0x4749` rev `0x5C`, register file, PLL, DAC, CRTC, FIFO/GUI_STAT, 2D engine, framebuffer dump) |
| 3, 4, 5 RTL, 6–8; JIT J2–J5 | not started | |

Git: `main` holds everything except the Rage Pro model (`claude/affectionate-williamson-4a8c09`, unmerged, keep).
Housekeeping 2026-11-15 deleted the merged local branches and their (clean) worktrees: `determined-nash`,
`eloquent-hugle`, `jit-lockstep`, `merge-phase1b`, `nervous-swirles`, `phase1b-baremetal`, `sad-curie`,
`sleepy-hugle`, `work-review-status-report` (the last was a rebased copy of 78e8c73, content identical).
On the user's OK (2026-11-16) also deleted, with their worktrees (only uncommitted `.agents/progress.md`; copies
in the side-session notes folder `worktree-leftovers/`): `adoring-galileo`, `confident-tereshkova`,
`goofy-archimedes`, `goofy-blackwell`, `gracious-brattain`, `inspiring-bhabha`, `laughing-stonebraker`,
`musing-roentgen`, and `practical-lehmann` (279dbd0, identical copy of `jit/0103`, superseded by
`jit/0115–0117`). Merged to `main` and deleted with their worktrees on 2026-11-19: `claude/housekeeping-5d1a`
and `claude/p2-5-boot` (Phase 2, rebased onto `main`). Local branches left: `main` and the Rage Pro model. Remote `claude/*`
branches are deleted from the user's terminal (`git push origin --delete …`). Write `refs/remotes/origin/main` in git
commands (a local branch named `origin` existed earlier).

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

### 6.0 Housekeeping

Done 2026-11-15 (branch `claude/housekeeping-5d1a`): merged branches/worktrees deleted (all of them, §3 "Git"),
patches refreshed (zero offset/fuzz), `.gitignore` covers `sw/ROM/` and `.codegraph/`.

### 6.1 Track C — J1 exit

> Finish J1 of MacG3's ARMv7 JIT (read `docs/HANDOFF.md`, `docs/jit_j1.md` §6, `docs/TEST_PLAN.md` §2,
> `docs/jit_abi.md`). Done 2026-11-15: lock-step validator, instruction count, test_bench exact under the JIT,
> J1-D differential ELFs, four op fixes (`jit/0115–0117`). Left: build the JIT into the bare-metal BE8 firmware
> and pass `g3core run-tests` (J1-S2), J1-U encoder golden tests. Keep the 11 ELFs, `run_jit_diff.sh` and the
> lock-step build clean after each patch. New patches from `jit/0118`. Board: NeXT core loaded, never the Menu
> core; files under `/media/fat/macg3/`. Then J2 — speed first: the JIT (2.9 MIPS) is slower than the
> interpreter (6.9).

### 6.2 Phase 2 — boot-device search (P2-5)

Done 2026-11-16/17 on `claude/p2-5-boot`, merged to `main` 2026-11-19 (`docs/phase2.md` §5–§8): after `bye` the Toolbox scans the MESH
bus and probes ATA, repeating without a boot disk; guest xPRAM lives in NVRAM, the guest gets RTC one-second packets
from Cuda; P2-3 diff against DingusPPC done (built locally with the user's OK). DBDMA engine, ADB keyboard/mouse
and the legacy SCC window are done too. Boot disks (2026-11-20, branch `claude/boot-disk-4eee41`, `docs/phase2.md` §9):
SCSI disk at ID 0 on MESH (`rtl/scsi_disk.v`, DBDMA ch 0) boots the user's Mac OS 8 image (SCSI-formatted, from the
MacPPC7300 core) through the driver, the HFS boot blocks by DMA and into the System file, which then stops with System
Error 102 (`dsOldSystem`: retail 8.0 does not support the Beige G3, as on real hardware; needs 8.5+); ATA disk on IDE0
(`rtl/ata.v`, DBDMA ch 11) needs an ATA-formatted image; live host ADB input in the sim. New `macg3_top` ports
`disk_*`/`scsi_*` (block devices) to merge with Phase 3. Later the same day: SCSI CD-ROM (ID 3), Mac OS 8.6 and 9.2.2
boots (9.2.2 reaches System Preferences, then a kernel crash) and CPU patches `phase2/0022`/`0023`; handover in
[`docs/handover_boot_disk.md`](handover_boot_disk.md). Then Phase 3 (hardware bring-up).

### 6.3 Phase 5a model — finish

> BusBackend integration of `sim/ragepro/` (usable from `pearpc_legacy` and the Verilator bench); drive it with the
> real ROM's ATI driver until the framebuffer dump shows the grey/happy-Mac screen and register reads match
> DingusPPC on the same trace.

### 6.4 Phase 1b leftovers (small, any session)

- **T0.5 JTAG**: OpenOCD (or Arm DS) over the on-board USB-Blaster II, halt/resume core #1 alone while Linux runs.
- **Full 8 h soak**: `./soak.sh 210` in `/media/fat/macg3/p1b` (NeXT or MacG3 placeholder core loaded).
- **Placeholder core**: `/media/fat/_Computer/MacG3.rbf` is a copy of the NeXT core; replace with a minimal MacG3
  test core (no DDR traffic in the carve-out) or the Phase 3 core.

## 7. Board state (last recorded 2026-11-12, ~15:30)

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

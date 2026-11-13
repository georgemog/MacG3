# MacG3 — session handoff

State on 2026-11-12 (updated after Phase 1b finished): Phases 0, 1 and 1b done; Rage Pro method revised. Read this first, then
the document for your phase. Everything here points at files in the repo; the repo is the
source of truth, this page is the map.

## 1. The project in five lines

- MiSTer (DE10-Nano) core of a **Power Mac G3 Beige ("Gossamer")** with onboard **ATI 3D Rage Pro**
  (up to 6 MB VRAM). Real Apple Old World 4 MB ROM `79D68D63`, user-supplied.
- **Only the CPU is emulated**, in software on the HPS Cortex-A9: PearPC's generic PowerPC interpreter
  now, an ARMv7 JIT (`cpu_jitc_armv7`) later. **Every other block is FPGA RTL**: Grackle, Heathrow
  (PIC, ATA, DBDMA, ESCC, AWACS), Cuda/ADB, NVRAM, Rage Pro. No HLE Open Firmware, no HLE devices
  in the product.
- Product configuration: g3cpu runs **bare-metal on A9 core #1**; Linux + Main_MiSTer keep core #0
  (`maxcpus=1`). The Linux-process build is the dev, CI and lock-step target and the fallback.
- Two tracks after Phase 1: **Track C** (CPU software: Phase 1b, JIT J1–J5) and **Track H**
  (RTL: Phases 2–6). The JIT is on the critical path (interpreter is ≈6.8 MIPS, ~1/50 of a real 750).
- OS target Mac OS 8/9; Mac OS X up to 10.2.8. No USB/FireWire.

## 2. Where everything is

| What | Where |
|---|---|
| Master plan (architecture, phases, resources, risks, open decisions) | [`PLAN.md`](../PLAN.md) |
| Phase 0 measurements, bare-metal option analysis | [`docs/baseline.md`](baseline.md) |
| Phase 1 results, exit status, reproduce steps, ROM boot trace | [`docs/phase1.md`](phase1.md) |
| JIT ABI (pinned regs, soft-TLB, helpers, IRQ word, timebase) | [`docs/jit_abi.md`](jit_abi.md) |
| **Phase 1b task plan, core #1 reservation, carve-out map, mailbox** | [`docs/phase1b_plan.md`](phase1b_plan.md) |
| **Phase 1b results** (board facts, Menu-core finding, MIPS, decisions 4/5, plan deltas, reproduce) | `docs/phase1b.md` — **on branch `claude/phase1b-baremetal-ebf146` only, not yet merged** |
| Bare-metal firmware, `g3core` loader/CLI (Phase 1b) | `sw/g3cpu/platform/baremetal/`, `sw/kernel/g3mem/` (`g3mem_drv.c`, `g3core_uapi.h`) — same branch |
| PearPC fork (pinned upstream submodule `2e27a1f`, never modified) | `sw/g3cpu/pearpc` |
| MacG3 changes to PearPC, as a patch series | `sw/g3cpu/patches/phase0/0001–0004`, `phase1/0005–0011` |
| How the patch series works, build | [`sw/g3cpu/README.md`](../sw/g3cpu/README.md), `sw/g3cpu/build_armhf.sh` |
| Benchmarks, test scripts, ROM generators | `sw/g3cpu/bench`, `sw/g3cpu/tests`, `sw/g3cpu/tools` |
| Cacheable guest-RAM carve-out kernel module (dev config) | `sw/kernel/g3mem` |
| Persistent requirements memory | `~/.claude/projects/-Volumes-Home-nigelshearman-Development-MacG3/memory/` |

Patch numbering: Phase 1b used 0012–0017 (`patches/phase1b/`, on its branch; 0018–0019 unused, BE8 needed no
patch). **Next free: 0018.** The JIT series starts at 0100 (`patches/jit/`).

## 3. Status

| Phase | Status | Key result |
|---|---|---|
| 0 Baselines | done 2026-11-10 | Interpreter 6.83 MIPS; `/dev/mem` uncached (2.7 MIPS) → g3mem; `__clear_cache` 3.1 µs/KB + 2.4 µs/call; dispatcher 28 cyc/block vs 11 linked; no FMA on A9 |
| 1 Bus seam | done 2026-11-11 | `BusBackend` (`pearpc_legacy`, `null`, `verilator`/`mister` stubs); 11/11 test ELFs; g3mem = malloc = 6.83 MIPS; real Beige ROM runs from `0xFFF00100` through Grackle/Heathrow/Cuda set-up on `null`; IRQ polled every 64 instr; TB = global timer / 12 |
| 1b Bare-metal core #1 | **done 2026-11-12** (branch, unmerged) | `test_bench` bare-metal **7.54 MIPS LE / 7.79 MIPS BE8** (Linux 6.83); 11/11 ELFs LE and BE8; ROM's first 1000 MMIO accesses byte-identical to Linux build; 25/25 soak exact (~1 h, not the full 8 h); 200/200 start/stop; product boot with `MacG3.txt` `maxcpus=1` verified. JTAG (T0.5) not set up |
| Track C J0/J1 | not started | J0 = evaluate Emu68-A964 A64-on-A32 encoder approach (≤1 wk), then J1 |
| 2 Co-sim + chipset RTL | not started | Order of blocks taken from the Phase 1 ROM trace; DingusPPC Gossamer as trace-diff reference (PLAN.md Phase 2) |
| 5 Rage Pro | not started; **method revised** | Software model first (`sim/ragepro/`), RTL checked against it; 5a = registers/display/2D (v1), 5b = 3D (post-v1). Model can start alongside Phase 2 |
| 3–8 | not started | |

Git (checked 2026-11-12): remote is the private repo `https://github.com/georgemog/MacG3`. `main` is **4 commits
ahead of `origin/main`** (Phase 1b plan, handoff, Rage Pro plan, handoff update) plus this edit, not pushed — the
user pushes from their terminal. Phase 1b is **13 commits** on `refs/heads/claude/phase1b-baremetal-ebf146`
(worktree `.claude/worktrees/phase1b-baremetal-ebf146`, forked from `6131b49`), already pushed to
`origin/claude/phase1b-baremetal-ebf146`, **not merged into `main`**; merge only on the user's word.
It also carries small `PLAN.md` edits (Phase 1b result line), its own rewrite of this file (**conflicts with
`main`'s copy on merge**: keep `main`'s and carry over anything newer from the branch), and 8 proposed deltas to
`docs/phase1b_plan.md` listed at the end of `docs/phase1b.md`.

### Phase 0 carry-overs (still open)

From `docs/baseline.md` "Not measured / follow-ups"; none blocks Phase 2 or J1.

- **H2F / LW-H2F AXI read and write latency: not measured.** Stock MiSTer `sys/` leaves both bridges unused, so it
  needs a test core (Template_MiSTer + an `hps2fpga_light_weight` register file). The only proxy so far is HPS L4
  register reads: 186 ns (fpgamgr GPI) and 342 ns (rstmgr). Measure it in Phase 2/3, when the first MacG3 core
  has the bridge; the JIT MMIO path (J4) and the IRQ-word design depend on the number.
- **ACP / F2H DMA throughput: deferred to Phase 3**, with the DBDMA RTL.
- **`perf` on the MiSTer:** the kernel has HW perf events but there is no `perf` binary. Cross-build it before J5 tuning.
- **J5 target** from Phase 0: >= 60 MIPS on `test_bench.elf`, stretch 100; J2 gate >= 25 MIPS (already in `PLAN.md`).
  The basis was the Linux 6.83 MIPS; bare-metal starts at 7.5-7.8, so the targets are conservative there.
- Phase 0 tools: `sw/g3cpu/bench/hpsbench.c` (memory/register latency; read-only on device registers) and
  `jitbench.c` (`__clear_cache`, call/return, dispatcher, LDR+REV, VFP, RWX mmap). Both are built with the Linaro
  6.5 cross compiler (`-mfpu=vfpv3`, since GCC 6.5 rejects `vfpv3-d32`) and run pinned with `taskset -c 0`.

### Phase 1 details worth knowing

- Interpreter config: `timebase=host` (TB = A9 global timer / 12, DEC as a deadline checked every 256 instr)
  is the default in the `rom` flavour, `timebase=icount` (TB = instr/10) in `testelf`. Both give the same
  `test_bench` speed (6.88 icount / 6.85 host MIPS). `mttbl`/`mttbu` implemented (patch 0011).
- ROM window sized to the image, up to 8 MB, ending at `0xFFFFFFFF` (patch 0010): the 4 MB Beige ROM maps at
  `0xFFC00000`, reset vector at image offset `0x300100`.
- On the `null` backend the Beige ROM ends spinning at `pc 0xfff042b8` after the AWACS codec write — expected;
  this is where Phase 2's RTL takes over. Full trace and access list in `docs/phase1.md` §4/§4b.
- `bus_trace=N`: negative values are rejected, use a large N to log everything. Don't write big traces to
  `/media/fat` (exFAT mounted `sync`, throttles the emulator); pipe through `awk` instead.
- Phase 1 board files: `/media/fat/macg3/p1/` (`ppc-testelf`, `ppc-rom`, `ppc-rom2`, `ppc-*-0011`, `beige.rom`,
  `tb.rom`, `tbtest.sh`, logs). Timebase test: `sw/g3cpu/tools/mk_tb_rom.py` + `sw/g3cpu/tests/tbtest.sh`
  (4 × 1 s TB intervals = 4.02 s wall, 3 DEC IRQs ~1 s apart).
- Loose ends (not blocking): HID1 PLL default still models 3×; Rage Pro PCI device ID still to be read from the
  ROM's device tree (ROM names both `ATY,mach64_3DUPro` and `ATY,mach64_3DU`) — Phase 5a's first task.

## 4. Decisions already made (do not reopen)

- Machine: Beige G3 + Rage Pro (2026-11-11; replaced B&W G3 + Rage 128 of 2026-11-10 because the Beige ROM is available).
- CPU only in software, on the HPS; no soft CPU in fabric; no HLE firmware or devices in the product.
- ARMv7 JIT early, parallel Track C (2026-11-10). A32 encodings first; basis is PearPC `cpu_jitc_aarch64` structure.
- PearPC changes carried as a patch series on a pinned submodule (not a fork branch).
- **Bare-metal core #1 is the product configuration** (decision 5, confirmed at Phase 1b exit: +10 % LE / +14 % BE8,
  no jitter, ~10× cheaper I-cache maintenance). Core reservation via `maxcpus=1` in `MacG3.txt`; CPU hotplug
  (`cpu1/online=0`) for development. The Linux process build stays the dev/CI/lock-step target.
- **Host byte order: BE8 for the product firmware, LE for the Linux build** (decision 4). The JIT emitter supports
  both from J1 via one `emit_load_be32()`/`emit_store_be32()` macro (`docs/jit_abi.md` rule 3); BE8 code
  generators must store opcodes byte-swapped (instruction words stay LE in BE8).
- Core #1 maps only its carve-out and the MPCore private page (read-only); no H2F/LW-H2F windows until Phase 3
  needs them. ACTLR = `0x4F`. Loader cleans+invalidates PL310 over the firmware area before each release.
- Rage Pro: C++ software model is the golden reference; RTL checked against it; exact `CONFIG_CHIP_ID`/ASIC rev
  (`0x5C`)/`CONFIG_STAT0`; DingusPPC (GPL-3.0) is reference only, never linked into GPL-2.0-only PearPC code.
- JIT ABI per `docs/jit_abi.md`: `r11` = `&gCPU`, `r10` = soft-TLB base; IRQ state polled from a word
  (no Linux interrupts in the CPU path); timebase from the A9 global timer.
- Device-model reuse: PearPC `pic.cc`, `cuda.cc` etc. are **specs** for RTL and the `pearpc_legacy` test bench only.

Still open (PLAN.md §9): RAM size default; JIT FP mode default; VRAM backing. (Decisions 4 and 5 are settled
above; `PLAN.md` §9 gets updated when the Phase 1b branch is merged.)

## 5. Rules for every session

- **Never commit the ROM** (`beige.rom`, `79D68D63`) or any Apple binary. It lives only on the board in
  `/media/fat/macg3/p1/` and locally outside git.
- **Board** (`root@mister`): put every file under `/media/fat/macg3/…`, **never `/tmp`**.
- **Ask the user before** changing board boot config (`MiSTer.ini`, `MacG3.txt`, u-boot, kernel args),
  rebooting the board, or anything else hard to undo on it.
- **Never run core #1 work with the MiSTer Menu core loaded.** Its RTL zero-fills DDR 0x24000000–0x3FFFFFFF
  forever (outside framebuffer mode), wiping the firmware and guest RAM under a running core #1; that caused the
  two board hangs in Phase 1b. Use the NeXT core (touches only 0x1FF00000 and 0x30000000+) or a MacG3 core.
- **Board state now:** `/media/fat/_Computer/MacG3.rbf` (copy of the NeXT core, placeholder) and `MacG3.txt`
  (`maxcpus=1`) are installed. Picking Computer → MacG3 in the OSD boots Linux on one CPU with core #1 held in reset.
  Loading another core afterwards does **not** give Linux cpu1 back. Undo now: `echo 1 >
  /sys/devices/system/cpu/cpu1/online`; permanently: delete `MacG3.txt` (and the placeholder `.rbf`) and reboot.
  Phase 1b board files are in `/media/fat/macg3/p1b`.
- **Quartus builds** run on the Linux box: `ssh nshearman@192.168.1.65`, Quartus 17.0 at
  `/opt/altera/17.0/quartus/bin/quartus_sh`, one compile at a time, detached with nohup (details in the
  user's global CLAUDE.md). The ARM cross-build of g3cpu also runs there or locally per `build_armhf.sh`.
- Don't push, merge session branches, or open PRs without the user's OK.
- Keep the user's personal details out of anything sent to external services.
- Keep the Linux build passing 11/11 test ELFs after every new patch.
- Record measurements and results in a `docs/phaseN.md`, and update the Status line in `PLAN.md` at exit.

## 6. Next steps

The user wants **each phase run as its own session** ("start each phase as a new card"). Step 6.0 comes first
because the others build on Phase 1b's code; 6.1–6.3 are then independent and can run in parallel, each in its
own worktree cut from `main`. Briefs are self-contained.

### 6.0 Merge Phase 1b (needs the user's OK)

Merge `refs/heads/claude/phase1b-baremetal-ebf146` into `main` (11 commits; touches `PLAN.md`, so resolve against
the Rage Pro edit `3c27f99`), apply the 8 plan deltas listed at the end of `docs/phase1b.md` to
`docs/phase1b_plan.md`, mark decisions 4 and 5 done in `PLAN.md` §9, rebuild and re-run the Linux 11/11 check.
Phase 1b session: [phase-1b](#local_2d3ec583-c959-42c6-ba36-8bbd86492178) (idle; it has the full context).

### 6.1 Track C J0 + J1 — ARMv7 JIT start

> Start Track C of MacG3 (read `docs/HANDOFF.md`, `PLAN.md` "Track C", `docs/jit_abi.md`, `docs/phase1b.md` and
> §7 of `docs/phase1b_plan.md`). J0 (≤ 1 week): evaluate Emu68-A964's approach of implementing an A64 encoder
> interface in A32 against PearPC `src/cpu/cpu_jitc_aarch64`, respecting licences (MPL-2.0 reusable, GPL-3.0
> files excluded); write the result and chosen approach in `docs/jit_j0.md`. Then J1: ARM emitter, dispatcher,
> translation cache, integer ALU/logic/rotate, branches, CR ops, interpreter fallback for the rest, lock-step
> validator adapted from `jitc_debug.cc`. Host byte order is decided: **BE8 in the bare-metal firmware, LE in the
> Linux build**, so the emitter supports both from the start through `emit_load_be32()`/`emit_store_be32()` and
> stores BE8 opcodes byte-swapped. Develop and lock-step on Linux LE; check BE8 with the firmware's `run-tests`.
> Use `platform_sync_icache` and the code-buffer hooks so one JIT runs in both builds. Patch series
> `sw/g3cpu/patches/jit/` from 0100. Never load the Menu core while core #1 runs (it zero-fills the carve-out).
> Exit: `test/` ELFs pass under the JIT in both builds; lock-step clean over 10⁹ instructions.

### 6.2 Phase 2 — Verilator co-sim + Beige chipset RTL (Track H)

> Start Phase 2 of MacG3 (read `docs/HANDOFF.md`, `PLAN.md` §2–§3 and Phase 2, and the ROM boot trace in
> `docs/phase1.md`). Build `sim/`: a Verilator model of the FPGA top linked into g3cpu through the `verilator`
> BusBackend stub (interpreter CPU, shared C++ RAM model, MMIO trace log). Then write RTL in the order the Beige
> ROM touches it: Grackle (config, PICR1/2, MCCR, error regs) → ROM decode → Heathrow config/BAR, feature
> control, PIC → Cuda/VIA (ADB, PRAM, RTC) → AWACS ready/busy → NVRAM → ESCC polling → DBDMA → stubs for MESH,
> SWIM3 and Rage Pro PCI config. Diff MMIO traces against DingusPPC's Gossamer machine run as a separate program
> (GPL-3.0: reference only, never linked). PearPC device models are specs only. Never commit the ROM; load it from
> a local path. Exit: in sim the ROM passes POST, the Toolbox searches for a boot device, OF `ok` prompt on ESCC
> with `auto-boot? false`, PRAM/RTC work.

### 6.3 Phase 5a model — Rage Pro software model (Track H, can run alongside Phase 2)

> Start the Rage Pro software model for MacG3 (read `docs/HANDOFF.md` and `PLAN.md` §2a and Phase 5a). Write a
> C++ model in `sim/ragepro/` behind the BusBackend (usable from `pearpc_legacy` and the `verilator` bench):
> PCI config + BARs → register file with both aperture views and exact `CONFIG_CHIP_ID`/ASIC rev (`0x5C`)/
> `CONFIG_STAT0` for 6 MB SGRAM → PLL/CRTC/DAC/cursor → `FIFO_STAT` (128 entries)/`GUI_STAT` busy-idle →
> 2D engine (fill, blit + ROP, host-data expand, clipping), driven by traces of what the Mac OS ATI driver
> actually issues. References: Linux `include/video/mach64.h`, Xorg `atiregs.h`, DingusPPC `atirage.cpp`
> (GPL-3.0: read as reference, write the model fresh). Add a framebuffer dump for later RTL comparison. 3D stays
> absent/idle. Exit: the Beige ROM's ATI driver brings up a screen in the model (grey/happy Mac image from the
> dump), and the model's register reads match DingusPPC on the same ROM trace.

## 7. Known environment issues

- The desktop app's PreToolUse hook was timing out on 2026-11-11/12 ("PreToolUse hook did not respond before
  its timeout"), which blocked starting sessions and the task-list/wrap-up tools. If it recurs, restart the app
  or check the configured hooks.
- `gh` was not authenticated inside the app (keychain not readable, SSH key not on GitHub); `git fetch`/`push`
  fail here with "could not read Username". Push from the user's terminal, or `gh auth login -h github.com
  --insecure-storage` in the app.
- The context7 MCP server failed to connect (keychain credential read failure).
- The Linux build box (`192.168.1.65`) reported **4 cores / 3.9 GB RAM** during Phase 0, not the 6 cores / 7 GB in
  the user's global CLAUDE.md. Don't run a g3cpu `make -j` while a Quartus fit is running there.

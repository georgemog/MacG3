# MacG3 — session handoff

State on 2026-11-12, after Phase 0, Phase 1 and **Phase 1b (bare-metal g3cpu on core #1, done)**. Read this
first, then the document for your phase. Everything here points at files in the repo; the repo is the source of
truth, this page is the map.

## 1. The project in five lines

- MiSTer (DE10-Nano) core of a **Power Mac G3 Beige ("Gossamer")** with onboard **ATI 3D Rage Pro**
  (up to 6 MB VRAM). Real Apple Old World 4 MB ROM `79D68D63`, user-supplied.
- **Only the CPU is emulated**, in software on the HPS Cortex-A9: PearPC's generic PowerPC interpreter
  now, an ARMv7 JIT (`cpu_jitc_armv7`) later. **Every other block is FPGA RTL**: Grackle, Heathrow
  (PIC, ATA, DBDMA, ESCC, AWACS), Cuda/ADB, NVRAM, Rage Pro. No HLE Open Firmware, no HLE devices
  in the product.
- Product configuration: g3cpu runs **bare-metal on A9 core #1** (working since Phase 1b); Linux + Main_MiSTer keep
  core #0 (`maxcpus=1` via `MacG3.txt`). The Linux-process build is the dev, CI and lock-step target.
- Two tracks: **Track C** (CPU software: JIT J0/J1–J5, next) and **Track H** (RTL: Phases 2–6). The JIT is on the
  critical path (interpreter ≈ 7.5–7.8 MIPS bare-metal, ~1/50 of a real 750).
- OS target Mac OS 8/9; Mac OS X up to 10.2.8. No USB/FireWire.

## 2. Where everything is

| What | Where |
|---|---|
| Master plan (architecture, phases, resources, risks, open decisions) | [`PLAN.md`](../PLAN.md) |
| Phase 0 measurements, bare-metal option analysis | [`docs/baseline.md`](baseline.md) |
| Phase 1 results, exit status, reproduce steps, ROM boot trace | [`docs/phase1.md`](phase1.md) |
| JIT ABI (pinned regs, soft-TLB, helpers, IRQ word, timebase) | [`docs/jit_abi.md`](jit_abi.md) |
| Phase 1b task plan (mechanism, carve-out map, mailbox protocol) | [`docs/phase1b_plan.md`](phase1b_plan.md) |
| **Phase 1b results, board facts, decisions 4/5, plan deltas, reproduce steps** | [`docs/phase1b.md`](phase1b.md) |
| PearPC fork (pinned upstream submodule `2e27a1f`, never modified) | `sw/g3cpu/pearpc` |
| MacG3 changes to PearPC, as a patch series | `sw/g3cpu/patches/phase0/0001–0004`, `phase1/0005–0011`, `phase1b/0012–0017` |
| How the patch series works, build | [`sw/g3cpu/README.md`](../sw/g3cpu/README.md), `sw/g3cpu/build_armhf.sh` |
| **CPU-core platform hooks** (logging, lock, config, exit, console, poll) | `src/cpu/cpu_platform.h` in the patched tree; Linux: `cpu_generic/cpu_platform_linux.cc` |
| **Bare-metal firmware** (start-up, MMU, runtime, PearPC glue, self-tests, LE + BE8) | `sw/g3cpu/platform/baremetal/` (`memmap.h`, `mailbox.h`, `Makefile`) |
| Core #1 loader (`/dev/g3core`) + guest-RAM mapping (`/dev/g3mem`) | `sw/kernel/g3mem` (`g3core.c`, `g3core_uapi.h`) |
| Core #1 CLI (`run`, `stop`, `status`, `log`, `selftest`, `run-tests`, `stress`) | `sw/g3cpu/tools/g3core` |
| Guest images (PROM snapshots) for firmware and Linux | `sw/g3cpu/tools/mk_guest_image.sh`, `tests/run_images_linux.sh` |
| Series check (Linux 11/11 after every patch), board soak/stress scripts | `sw/g3cpu/tests/check_series.sh`, `soak.sh`, `stress_full.sh` |
| Benchmarks, ROM generators | `sw/g3cpu/bench`, `sw/g3cpu/tools` |
| Persistent requirements memory | `~/.claude/projects/-Volumes-Home-nigelshearman-Development-MacG3/memory/` |

Next patch numbers: Phase 1b used **0012–0017** (0018/0019 unused; no BE8 patch was needed). Track C starts its
series at **0100** (`sw/g3cpu/patches/jit/`).

## 3. Status

| Phase | Status | Key result |
|---|---|---|
| 0 Baselines | done 2026-11-10 | Interpreter 6.83 MIPS; `/dev/mem` uncached (2.7 MIPS) → g3mem; `__clear_cache` 3.1 µs/KB + 2.4 µs/call; dispatcher 28 cyc/block vs 11 linked; no FMA on A9 |
| 1 Bus seam | done 2026-11-11 | `BusBackend` (`pearpc_legacy`, `null`, `verilator`/`mister` stubs); 11/11 test ELFs; g3mem = malloc = 6.83 MIPS; real Beige ROM runs from `0xFFF00100` on `null`; IRQ polled every 64 instr; TB = global timer / 12 |
| **1b Bare-metal core #1** | **done 2026-11-12** | `test_bench` on core #1 **7.54 MIPS LE, 7.79 MIPS BE8** (Linux 6.83); **11/11 test ELFs LE and BE8**; Beige ROM MMIO trace byte-identical to Linux; soak 25/25; 200/200 start/stop; verified on the hotplug dev path and in the product boot (`MacG3.txt`, `maxcpus=1`). Not done: JTAG (T0.5), full 8 h soak |
| Track C J0/J1 | not started | J0 = evaluate Emu68-A964 A64-on-A32 encoder approach (≤1 wk), then J1 |
| 2 Co-sim + chipset RTL | not started | Order of blocks taken from the Phase 1 ROM trace (PLAN.md Phase 2) |
| 3–8 | not started | |

Git: Phase 1b is on branch **`claude/phase1b-baremetal-ebf146`** (all commits on top of `origin/main`, including the
two earlier docs commits `c6a3326`, `6131b49`). **Not pushed and not merged**: pushing from the app failed (keychain
`-25308`, invalid `gh` token, SSH key not accepted). The user pushes from their terminal:
`git push -u origin claude/phase1b-baremetal-ebf146`, then merges or opens a PR.

## 4. Decisions already made (do not reopen)

- Machine: Beige G3 + Rage Pro (2026-11-11; replaced B&W G3 + Rage 128 of 2026-11-10 because the Beige ROM is available).
- CPU only in software, on the HPS; no soft CPU in fabric; no HLE firmware or devices in the product.
- ARMv7 JIT early, parallel Track C (2026-11-10). A32 encodings first; basis is PearPC `cpu_jitc_aarch64` structure.
- PearPC changes carried as a patch series on a pinned submodule (not a fork branch).
- **Bare-metal core #1 is the product configuration (open decision 5, confirmed 2026-11-12 by measurement):**
  +10 % LE / +14 % BE8 over the Linux process, no tick/IRQ jitter, ~10× cheaper per-call I-cache sync. Core
  reservation via `maxcpus=1` in `MacG3.txt` (works, T1.5); CPU hotplug (`cpu1/online=0`) for development only.
- **BE8 host for the product firmware (open decision 4, decided 2026-11-12):** interpreter +3.3 % over LE, no PearPC
  changes needed. The Linux dev build stays LE; the JIT emitter supports both through one macro (see §6.1).
- JIT ABI per `docs/jit_abi.md`: `r11` = `&gCPU`, `r10` = soft-TLB base; IRQ state polled from a word
  (no Linux interrupts in the CPU path); timebase from the A9 global timer.
- Device-model reuse: PearPC `pic.cc`, `cuda.cc` etc. are **specs** for RTL and the `pearpc_legacy` test bench only.
- Guest test images are **PROM snapshots** (patch 0017), not a host re-implementation of the PROM's ELF loader.

Still open (PLAN.md §9): RAM size default; JIT FP mode default; VRAM backing.

## 5. Rules for every session

- **Never commit the ROM** (`beige.rom`, `79D68D63`) or any Apple binary. It lives only on the board in
  `/media/fat/macg3/p1/` and locally outside git.
- **Board** (`root@mister`): put every file under `/media/fat/macg3/…`, **never `/tmp`**. Phase 1b files are in
  `/media/fat/macg3/p1b/`.
- **Never run core #1 firmware or g3mem tests with the MiSTer Menu core loaded.** The Menu core zero-fills DDR
  0x24000000–0x3FFFFFFF continuously over its FPGA-to-SDRAM port, which wipes the carve-out (this caused two board
  hangs in Phase 1b). Check `/tmp/CORENAME`; use the NeXT core (DDR only at 0x1FF00000 and 0x30000000+) or the MacG3
  placeholder. Any future MacG3 test core must leave the carve-out alone.
- **Ask the user before** changing board boot config (`MiSTer.ini`, `MacG3.txt`, u-boot, kernel args),
  rebooting the board, loading a different FPGA core, or anything else hard to undo on it.
- **Quartus builds** run on the Linux box: `ssh nshearman@192.168.1.65`, Quartus 17.0 at
  `/opt/altera/17.0/quartus/bin/quartus_sh`, one compile at a time, detached with nohup (details in the
  user's global CLAUDE.md). The g3cpu cross-builds (Linaro 6.5 for Linux, Arm GNU 10.2 freestanding for the firmware
  and `g3mem.ko`) also run there.
- Don't push, merge session branches, or open PRs without the user's OK.
- Keep the user's personal details out of anything sent to external services.
- Keep the Linux build passing 11/11 test ELFs after every new patch (`sw/g3cpu/tests/check_series.sh <dir> all`).
  For anything touching the CPU core, also rebuild the firmware (`make -C sw/g3cpu/platform/baremetal PP=<tree>`),
  since the core must stay freestanding.
- Record measurements and results in a `docs/phaseN.md`, and update the Status line in `PLAN.md` at exit.

## 6. Next sessions, ready to start

The user wants **each phase run as its own session**. These are independent and can run in parallel, each in its
own worktree. Briefs are self-contained.

### 6.1 Track C J0 + J1 — ARMv7 JIT start

> Start Track C of MacG3 (read `docs/HANDOFF.md`, `PLAN.md` "Track C", `docs/jit_abi.md`, `docs/phase1b.md`, and the
> J1 interface section §7 of `docs/phase1b_plan.md`). J0 (≤ 1 week): evaluate Emu68-A964's approach of implementing
> an A64 encoder interface in A32 against PearPC `src/cpu/cpu_jitc_aarch64`, respecting licences (MPL-2.0 reusable,
> GPL-3.0 files excluded); write the result and the chosen approach in `docs/jit_j0.md`. Then J1: ARM emitter,
> dispatcher, translation cache, integer ALU/logic/rotate, branches, CR ops, interpreter fallback for the rest,
> lock-step validator adapted from `jitc_debug.cc`. Carry changes as `sw/g3cpu/patches/jit/` starting at 0100, on top
> of phase1b 0012–0017. The JIT must be freestanding like the interpreter: use only the hooks in
> `src/cpu/cpu_platform.h` (`cpu_log`, `cpu_lock`, `CpuConfig`, `cpu_platform_*`), and `platform_sync_icache(addr,
> len)` for code visibility (bare-metal: `sw/g3cpu/platform/baremetal/mmu.c`, DCCMVAU/ICIMVAU to PoU, no L2 ops; Linux:
> wrap `__clear_cache`). Code buffer: bare-metal carve-out `0x26000000` (16 MB, `G3_JIT_BASE`), Linux RWX `mmap`.
> Byte order: develop and lock-step on Linux LE, but the product is BE8 (decision 4): route every guest load/store
> through one `emit_load_be32()`/`emit_store_be32()`-style macro (REV on LE, plain on BE8), and store emitted opcodes
> through one helper, because **in BE8 instructions stay little-endian in memory while data is big-endian** (opcodes
> must be written byte-swapped; found in Phase 1b). Check bare-metal with `g3core run-tests` on the board (NeXT core
> loaded, never the Menu core). Exit: `test/` ELFs pass under the JIT on Linux and bare-metal (LE and BE8); lock-step
> clean over 10⁹ instructions.

### 6.2 Phase 2 — Verilator co-sim + Beige chipset RTL (Track H)

> Start Phase 2 of MacG3 (read `docs/HANDOFF.md`, `PLAN.md` §2–§3 and Phase 2, and the ROM boot trace in
> `docs/phase1.md`). Build `sim/`: a Verilator model of the FPGA top linked into g3cpu through the `verilator`
> BusBackend stub (interpreter CPU, shared C++ RAM model, MMIO trace log). Then write RTL in the order the Beige
> ROM touches it: Grackle (config, PICR1/2, MCCR, error regs) → ROM decode → Heathrow config/BAR, feature
> control, PIC → Cuda/VIA (ADB, PRAM, RTC) → AWACS ready/busy → NVRAM → ESCC polling → DBDMA → stubs for MESH,
> SWIM3 and Rage Pro PCI config. PearPC device models are specs only. Never commit the ROM; load it from a local
> path. The MacG3 core's DDR use must keep clear of the core #1 carve-out (`sw/g3cpu/platform/baremetal/memmap.h`:
> 0x24000000–0x37FFFFFF, mailbox 0x27F00000); never add a Menu-core-style DDR clear. Exit: in sim the ROM passes POST,
> the Toolbox searches for a boot device, OF `ok` prompt on ESCC with `auto-boot? false`, PRAM/RTC work.

### 6.3 Phase 1b leftovers (small, any session)

- **Push/merge** `claude/phase1b-baremetal-ebf146` (user, from their terminal).
- **T0.5 JTAG**: OpenOCD (or Arm DS) over the DE10-Nano's on-board USB-Blaster II, halt/resume core #1 alone while
  Linux runs. Needs the USB cable on a host. The only bare-metal debugger beyond the mailbox fault record.
- **Full 8 h soak**: `./soak.sh 210` in `/media/fat/macg3/p1b` on the board (NeXT or MacG3 placeholder core loaded).
- **Placeholder core**: `/media/fat/_Computer/MacG3.rbf` is a copy of the NeXT core; replace it with a minimal MacG3
  test core (no DDR traffic in the carve-out) or the Phase 3 core when available.
- Proposed `docs/phase1b_plan.md` / `PLAN.md` deltas are listed in `docs/phase1b.md` ("Proposed plan deltas"); not yet
  folded into the plan text.

## 7. Board state at hand-off (2026-11-12, ~15:30)

- Booted through **Computer → MacG3** with `maxcpus=1` (one CPU for Linux, core #1 held in reset). The core running is
  the NeXT-based placeholder. `g3mem.ko` is unloaded.
- Product boot files: `/media/fat/_Computer/MacG3.rbf` (NeXT copy) and `MacG3.txt` (`v=loglevel=4 maxcpus=1` +
  `scrtest` that keeps `/linux/u-boot.txt`). The `.txt` only takes effect when MacG3 is **picked in the OSD**;
  `load_core` via `/dev/MiSTer_cmd` ignores it.
- **Undo**: `echo 1 > /sys/devices/system/cpu/cpu1/online` gives Linux core #1 back without a reboot; deleting
  `MacG3.txt` (and `MacG3.rbf`) stops the single-CPU boot. Loading another core from the OSD does **not** reboot and
  does **not** restore cpu1.
- Phase 1b board files: `/media/fat/macg3/p1b/` (`g3mem.ko`, `g3core`, `le/`, `be8/` images, `img/` guest images,
  `soak.sh`, `stress_full.sh`, logs). Phase 1 files and the ROM: `/media/fat/macg3/p1/`.
- One word outside the carve-out (0x23F00000, unknown user, value `0x60024800`) was overwritten during a probe and
  restored immediately.

## 8. Known environment issues

- The desktop app's PreToolUse hook times out intermittently ("PreToolUse hook did not respond before its timeout"),
  which blocks some tool calls (wrap-up, task list, some edits). Retry, or restart the app.
- No working GitHub credentials in the app (keychain `-25308`, invalid `gh` token, SSH key not on GitHub): push from
  the user's terminal.
- The build box has no `arm-none-eabi` toolchain and downloading one was blocked; the firmware uses the Arm GNU 10.2
  `arm-none-linux-gnueabihf` toolchain freestanding, with its own AEABI runtime (`platform/baremetal/rt/`).
- The context7 MCP server failed to connect (keychain credential read failure).
- `/media/fat` on the board is mounted `sync`: writing big traces there is slow; pipe through a filter.

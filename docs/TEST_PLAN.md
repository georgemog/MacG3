# MacG3 — test plan for the open work (2026-11-14)

Covers the "To do" steps in [`STATUS_2026-11-14.md`](STATUS_2026-11-14.md) §4 (4.1–4.5). Each step lists its
tests, where they run, and the pass criterion. A step is done only when all its **gate** tests pass; the other tests are
regression checks that must not get worse.

## 0. Common rules

| Item | Rule |
|---|---|
| Hosts | **Mac** (Verilator 5.050, sim, Rage Pro model) · **build box** `nshearman@192.168.1.65` (Ubuntu 18.04; native x86 + armhf cross builds; no `make -j` during a Quartus fit) · **board** `root@mister` (DE10-Nano) |
| Board files | Only under `/media/fat/macg3/…`, never `/tmp` |
| Core #1 tests | Load the NeXT core (or the MacG3 core) first. **Never load the Menu core while core #1 runs** — it zero-fills `0x24000000–0x3FFFFFFF` (the carve-out) |
| ROM | `79D68D63` from `MacG3/sw/ROM/` on the Mac; copy to the build box/board out of tree. Never commit it, never paste its bytes into logs |
| Patch series | Always build from a clean PearPC tree at the pinned submodule `2e27a1f` with the series applied in order: `phase0 → phase1 → phase1b → phase2 → jit` |
| Regression baseline ("R-11") | `test/run_tests.sh ./ppc-testelf` → **11/11 PASS**: `test_loop test_alu test_mem test_dsi test_branch_loop test_fpu_exc test_fpu_arith test_altivec test_crlogical test_defflags test_mid_block` |
| Perf baseline ("R-MIPS") | `test_bench.elf` = **1,036,179,152** guest instructions exactly; interpreter ≥ 6.8 MIPS on the Linux build (CPU0), ≥ 7.5 LE / 7.7 BE8 bare-metal |
| Results | Record every run (date, commit, host, command, output summary) in the phase doc (`docs/phaseN.md`, `docs/jit_j1.md`, …) and a line in `.agents/progress.md` |

## 1. Step 4.1 — housekeeping and merges

### 1a. Phase 1b merge (in progress in the `merge-phase1b` session)

| ID | Test | Where | Pass |
|---|---|---|---|
| M1-1 | `git diff --check` and no conflict markers: `git grep -nE '^(<<<<<<<\|>>>>>>>\|=======)$'` | Mac | none |
| M1-2 | `PLAN.md` review: keeps the Rage Pro 5a/5b edit (`3c27f99`), Phase 1b result line, decisions 4/5 marked done | Mac | manual check |
| M1-3 | **Gate.** `sw/g3cpu/tests/check_series.sh <work> last` — series 0001–0017 + jit 0100–0109 applies with no fuzz/offset warnings | build box | applies clean; native + armhf build OK |
| M1-4 | **Gate.** R-11 on the native testelf build and the armhf build | build box, board (CPU0) | 11/11 both |
| M1-5 | `check_series.sh <work> all` (R-11 after each of 0012–0017) | build box | 11/11 at every patch |
| M1-6 | `run_images_linux.sh` — Linux build runs each `.g3gi` guest image | build box | all PASS |
| M1-7 | Bare-metal smoke: `g3core run {le,be8}/g3cpu_fw_testelf.bin` + firmware `run-tests` | board | 11/11 LE and BE8 |
| M1-8 | R-MIPS: `test_bench` Linux (CPU0) and bare-metal LE/BE8 | board | instruction count exact; MIPS within 3 % of baseline |
| M1-9 | `g3mem` module: `g3mem_drv.c` rename builds (`sw/kernel/g3mem/build.sh`), loads, `test_bench --bus_ram=g3mem` runs | build box, board | loads; MIPS ≈ malloc RAM |

### 1b. Phase 2 merge (`claude/sad-curie-c83453`, after 1a)

| ID | Test | Where | Pass |
|---|---|---|---|
| M2-1 | Merge clean; patch `phase2/0018` re-based to apply **after** phase1b 0012–0017 (it was written against phase0/1 only) | build box | applies, no fuzz |
| M2-2 | **Gate.** R-11 with the merged series, `pearpc_legacy` backend | build box | 11/11 |
| M2-3 | `cd sim && make` (Verilator lint + `libVmacg3_top.a`) | Mac | 0 warnings treated as errors, lib builds |
| M2-4 | `build_x86.sh` builds g3cpu with `--bus_backend=verilator` | Mac / build box | links |

### 1c. Rage Pro model merge (`claude/affectionate-williamson-4a8c09`)

| ID | Test | Where | Pass |
|---|---|---|---|
| M3-1 | No path clash with Phase 2's `sim/` (`sim/Makefile` vs `sim/ragepro/Makefile`) | Mac | merge clean |
| M3-2 | **Gate.** `cd sim/ragepro && make run` | Mac | 15/15 |
| M3-3 | R-11 and M2-3 still pass | build box, Mac | unchanged |

### 1d. Branch cleanup and docs

| ID | Test | Pass |
|---|---|---|
| H-1 | Before deleting each `claude/*` branch: `git branch --contains <tip> main` lists `main`, or `git cherry main <branch>` shows only `-` lines | every deleted branch fully in `main` |
| H-2 | `docs/HANDOFF.md` links all resolve (`grep -o '](.*)'` → files exist) | no dead links |

## 2. Step 4.2 — Track C: finish J1, then J2–J5

### 2a. J1 build (new: does not exist today)

| ID | Test | Where | Pass |
|---|---|---|---|
| J1-B1 | Add `--enable-cpu=jitc_armv7` path to `build_armhf.sh` (flag, e.g. `CPU=jitc_armv7`) | build box | script option exists |
| J1-B2 | **Gate.** armhf build with `jitc_armv7` compiles with `-Wall`, no new warnings in `cpu_jitc_armv7/` | build box | builds |
| J1-B3 | Configure refuses `jitc_armv7` on x86 (or builds a stub) — no silent fallback to `generic` | build box | explicit error |
| J1-B4 | Startup log/`--version` states which CPU core is linked, so later "PASS" claims are traceable | board | prints `jitc_armv7` |

### 2b. J1 unit tests (emitter)

| ID | Test | Pass |
|---|---|---|
| J1-U1 | Encoder golden tests: for each `asm*` helper in `armv7asm.h`/`jitc.cc`, emit into a buffer and compare words to `arm-linux-gnueabihf-as` output for the same instruction (imm12 rotation edge cases, MOVW/MOVT, BFI, UMULL/SMULL register constraints, branch offsets ±32 MB) | all words equal |
| J1-U2 | BE8 path: `emit_load_be32`/`emit_store_be32` and opcode storage byte-swapped in BE8 build | golden words match after swap |
| J1-U3 | Fixups: forward `Bcc`/`B`/`CBZ`-emulation resolve to the right target for short and long distances | targets correct |

### 2c. J1 per-instruction differential tests

For every op JIT-compiled in 0104–0108, run a generated test: random + edge operands (0, 1, −1, `0x7FFFFFFF`, `0x80000000`,
shift 0/31/32/63, rotate masks with MB > ME, divide by 0, `0x80000000 / −1`), each with Rc=0/1 and OE=0/1 where
valid. Compare GPRs, CR, XER (SO/OV/CA), LR, CTR after each instruction against the interpreter.

| ID | Group | Ops |
|---|---|---|
| J1-D1 | ALU basic (0104) | add/addc/adde/addi/addis/addme/addze/subf*/neg/and*/or*/xor*/nand/nor/eqv/ext*, cmp/cmpl/cmpi/cmpli |
| J1-D2 | Shifts (0105) | slw, srw, sraw, srawi, rlwinm, rlwnm, rlwimi, cntlzw |
| J1-D3 | Mul/div (0106) | mullw, mulli, mulhw, mulhwu, divw, divwu (incl. OE overflow cases) |
| J1-D4 | CR (0107) | crand…creqv (incl. crA = crB = crD), mcrf, mcrxr |
| J1-D5 | Branches (0108) | b/bl/ba/bla, bc* with every BO class, bclr/bcctr(+l), mtspr/mfspr LR, CTR, SRR0/1, SPRG0–3 |
| J1-D6 | Fallback (0109) | one op per interpreter-fallback class, incl. loads/stores that raise DSI and an op that raises program exception — **checks the missing post-call exception test found in the review** |

Pass: zero mismatches over ≥ 10⁶ random cases per group.

### 2d. J1 system tests (exit)

| ID | Test | Where | Pass |
|---|---|---|---|
| J1-S1 | **Gate.** R-11 **under the JIT**, Linux LE | board (CPU0) | 11/11 |
| J1-S2 | **Gate.** Firmware `run-tests` under the JIT, BE8 bare-metal | board (core #1) | 11/11 |
| J1-S3 | **Gate.** Lock-step validator (0103): JIT vs interpreter after every block, `test_bench` + all 11 ELFs, ≥ **10⁹** instructions total | board | 0 `MISMATCH` lines |
| J1-S4 | `test_bench` instruction count exact under the JIT; record MIPS (no target at J1) | board | count = 1,036,179,152 |
| J1-S5 | Translation-cache flush/overflow: run with a tiny cache size | board | 11/11, no crash |
| J1-S6 | 200× start/stop (`stress_full.sh`) with the JIT firmware | board | 200/200 |

### 2e. J2–J5 (gate tests only; detail when each starts)

| Stage | Gate tests |
|---|---|
| J2 | Lock-step clean on load/store-heavy tests; SMC test (code writes then executes new code, incl. `icbi` sequence); `lwarx/stwcx.` reservation test; Linux PPC (PearPC legacy) boots to shell over serial; **≥ 25 MIPS** `test_bench` |
| J3 | `test_fpu_arith`, `test_fpu_exc` + TestFloat-style vectors (add/sub/mul/div/fmadd/frsp/fctiw, all rounding modes, denormals, NaN payloads, FPSCR sticky bits) match interpreter bit-exact |
| J4 | Precise exception tests (DSI/ISI/program/alignment/decrementer mid-block); DEC/IRQ latency within N instructions; Mac OS X 10.2 / Darwin boots in `pearpc_legacy`; **24 h lock-step soak** 0 divergences |
| J5 | **≥ 60 MIPS** `test_bench` (stretch 100); no lock-step regressions; perf profile recorded per change |

## 3. Step 4.3 — Phase 2 exit (Verilator co-sim)

Pre-req: M2-1…M2-4 pass. Run on the Mac with the local ROM.

| ID | Test | Pass |
|---|---|---|
| P2-1 | Block unit benches (Verilator C++ testbench per block): Grackle config read/write + PICR1/2/MCCR; Heathrow BAR/feature/PIC mask-level-clear; Cuda/VIA shift-register handshake (TIP/TACK), PRAM read/write, RTC tick; AWACS ready/busy; NVRAM byte R/W; ESCC tx/rx polling; DBDMA one descriptor | all asserts pass |
| P2-2 | ROM run with `--bus_trace`: first 1000 MMIO accesses match the Phase 1 `null`-backend trace up to the point where the real RTL returns real values | no unexplained diff |
| P2-3 | MMIO trace diff vs DingusPPC Gossamer run on the same ROM (separate program, reference only) — write a diff script that aligns by access sequence and reports first divergence | first divergence explained or fixed |
| P2-4 | **Gate.** POST passes: no error chime / no POST failure code in trace | trace shows Toolbox start |
| P2-5 | **Gate.** Toolbox reaches boot-device search (MESH/ATA probe accesses seen) | seen in trace |
| P2-6 | **Gate.** With `nvram_ab_false.bin`: OF `ok` prompt on ESCC (stderr); type `printenv` → `auto-boot? false` | prompt + correct value |
| P2-7 | **Gate.** PRAM/RTC: set a PRAM byte and the time from OF, restart sim with saved NVRAM/PRAM, values persist; RTC advances ≈ real seconds | persists / advances |
| P2-8 | R-11 with `pearpc_legacy` still 11/11 on the merged tree | 11/11 |

## 4. Step 4.4 — Phase 5a Rage Pro model

| ID | Test | Pass |
|---|---|---|
| R-1 | `make run` unit tests (existing 15/15) | 15/15 |
| R-2 | New unit tests: 2D fill/blit at each bpp (8/15/16/24/32), all 16 ROPs vs reference formula, overlapping blit both directions, clipping edges, mono expand with fg/bg + transparency | all pass |
| R-3 | BusBackend integration: PCI config scan from `pearpc_legacy` and from the Verilator bench finds `0x1002:0x4749` rev `0x5C`, BARs sized right | both backends |
| R-4 | **Gate.** ROM's ATI driver runs against the model; framebuffer dump shows grey screen / happy Mac (PPM, compare to a reference image by eye then store hash) | image correct |
| R-5 | **Gate.** Register-read trace of the model vs DingusPPC `atirage` on the same ROM run | same values, or each difference documented as a DingusPPC error |
| R-6 | Unsupported register accesses logged, never silently ignored; count reported at end of run | log present |

## 5. Step 4.5 — later phases (entry criteria only)

| Phase | Start when | Main gate tests (detail later) |
|---|---|---|
| 3 HW bring-up | P2-4…P2-7 pass | Same POST / boot-device search / OF `ok` on real hardware over serial; Quartus timing slack ≥ 0 on all clocks |
| 4 Storage | J4 done | Mac OS 9 / 8.x boot starts from HDD image or CD (happy Mac) |
| 5 Rage Pro RTL | R-4/R-5 pass | RTL register trace and framebuffer dumps equal the model on the same input; Finder at 640×480 → 1024×768 16 bpp / 800×600 32 bpp |
| 6 Input & sound | Phase 3 | Startup chime; ADB keyboard/mouse; alert sounds |
| 1b leftovers | any time | Full **8 h** `soak.sh` (only ~1 h run so far): 100 % exact; JTAG (T0.5) attach + halt/resume core #1 |

## 6. Tests to build (do not exist yet)

1. `jitc_armv7` build path in `build_armhf.sh` (J1-B1).
2. Emitter golden-word test harness (J1-U1–U3).
3. Per-instruction random differential tester (J1-D*), reusable for J2/J3.
4. Lock-step run script with instruction budget and mismatch summary (J1-S3).
5. MMIO trace diff script vs DingusPPC (P2-3, R-5).
6. Per-block Verilator testbenches (P2-1).

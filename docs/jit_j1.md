# Track C J1 — first real ARMv7 JIT build and run (2026-11-14)

Until today no `--enable-cpu=jitc_armv7` binary had ever been built; every J1 "11/11" was the interpreter
(`docs/STATUS_2026-11-14.md`). This note records the first compile, link and run of the ARMv7 JIT
(`sw/g3cpu/patches/jit/0100–0114` on PearPC `2e27a1f`, phase0 → phase1 → phase1b → jit).

**Result:** the `jitc_armv7` armhf binary builds and links; the 11 `test/` ELFs pass under the JIT on the
DE10-Nano (Linux, CPU0). `test_bench.elf` does not finish (live-lock, see §3). J1 exit is **not** met: the
lock-step validator (0103) has still never run, there is no BE8/bare-metal JIT build, and most ops still go
through the interpreter.

**Update 2026-11-15 (§6, `jit/0115–0117`):** the lock-step validator runs (`--enable-jitc-lockstep`), the JIT
counts retired instructions and advances TB/DEC in icount mode, and `test_bench` **finishes under the JIT with
the exact count 1,036,179,152 at 2.92 MIPS** (interpreter 6.9). It was never live-locked: the JIT is 2.4×
slower than the interpreter and the 400 s kill came ~45 s before the end. Lock-step plus new J1-D
differential ELFs found four emitter/interpreter bugs (`srawi.` CR0 twice, `mcrxr` twice), none on
`test_bench`'s path; all fixed in `jit/0117`, with regression ELFs. **J1-S3 met:** lock-step clean over all of test_bench (1.04 × 10⁹ instructions, 380 M blocks) + the 11 ELFs.

## 1. Build support (J1-B1 … B4)

| ID | Status | How |
|---|---|---|
| J1-B1 | done | `CPU=jitc_armv7 sw/g3cpu/build_armhf.sh <dir>` (default `CPU=generic`); the script checks that configure picked `cpu_<CPU>` and prints `CPU core: …`. `tests/check_series.sh` now applies `jit/*` on top of the full phase1b series and, with `JIT=1` (default), also cross-builds `--enable-cpu=jitc_armv7` (compile + link) and counts warnings in `cpu_jitc_armv7/` |
| J1-B2 | done | armhf `jitc_armv7` builds with `-Wall`; no warnings from JIT-authored code (gen_*, jitc.cc, armv7asm, jitc_mmu.S). The `cpu_jitc_armv7/` directory still prints 151 `-Wunused-but-set-variable`/`-Wmaybe-uninitialized` warnings, all in interpreter functions copied from upstream PearPC (`ppc_opc_*`, `ppc_fpu.h`, `cpu/ppc_semantics_*.h`) |
| J1-B3 | done | `configure` stops on `--enable-cpu=jitc_armv7` with a non-`arm*` target (`HOST=native CPU=jitc_armv7 build_armhf.sh` on the x86 box: "needs an ARMv7 target, not x86_64-pc-linux-gnu") and on an unknown `--enable-cpu` value (was a silent fallback to the arch default) — `jit/0114` |
| J1-B4 | done | both cores log `[MacG3] CPU core: generic (interpreter)` / `jitc_armv7 (ARMv7 JIT)` from `ppc_cpu_init()` (also reaches the bare-metal log) — `jit/0114` |

## 2. Compile and runtime fixes (new patches)

| Patch | Content |
|---|---|
| `jit/0111` | The 58 compile errors. `ppc_alu.cc`: `ppc_opc_cmp*` undeclared (missing `ppc_alu.h`). `ppc_dec.cc`: FPU check used `W0`/`A64_NE` → `REG_r0`/`CC_NE`. `ppc_fpu.cc` (43) and `ppc_mmu.cc` (9): every op was already `GEN_INTERPRET*`; the unused AArch64 native sketches (`V0–V2`, `W0/W9/W17`, `A64_*`, `asmAND_val`/`asmORR_val`) are removed (VFP = J3, soft-TLB = J2). JIT-authored `-Wall` warnings fixed |
| `jit/0112` | Runtime glue. The stub table `gCPU->stubs[]` was never filled (every `asmCALL_cpu` jumped to 0); dispatcher/exception helpers in `jitc_mmu.S` were `bx lr` stubs; the interpreter fallback never stored `pc`/`npc`; full fragments were never linked (`TODO` → code ran into the next fragment). Now: dispatcher in C (`ppc_new_pc_c`: heartbeat = `ppc_cpu_poll_timer()`, stop/ext/dec delivery as in the generic loop, EA→PA with ISI, `jitcNewPC`), thin asm trampolines with no hand-computed struct offsets, unwritten helpers stop with their name, interpreter prologue stores `pc`/`npc`, and **the post-call npc check the 0109 review asked for** (fall-through ops whose helper changed npc leave the block). `rfi`, `sc`, invalid opcodes dispatch to npc |
| `jit/0113` | Emitter bugs found on the first run: CMP encoded as **ADC** (opcode 0x5, should be 0xA) and CMN as RSC (0x7 → 0xB) — every JIT compare was wrong; immediate shift by 0 encoded as LSR/ASR #32 / RRX; `bl` target included the LK bit (+1); `bc`/`bclr` not-taken path skipped one instruction (`asmBccForward` size counted the branch twice); `divw`/`divwu` emitted SDIV/UDIV, which the **Cortex-A9 does not have** (UNDEF) → interpreter |
| `jit/0114` | J1-B3/B4 (above) |

Each patch keeps the generic build at 11/11 (native, build box), see §4.

## 3. First run under the JIT (J1-S1 partial)

Board: DE10-Nano, Linux, NeXT core loaded (not the Menu core), `taskset -c 0`, binary
`/media/fat/macg3/j1/ppc-jit` (= `CPU=jitc_armv7 build_armhf.sh`, logs `[MacG3] CPU core: jitc_armv7 (ARMv7 JIT)`),
ELFs/cfgs in `/media/fat/macg3/test/`, runner `/media/fat/macg3/j1/run_jit.sh` (= `sw/g3cpu/tests/run_jit_board.sh`),
final logs in `/media/fat/macg3/j1/run3/`. Translation cache: 16 MB `mmap` (RWX) from
`cpu_jitc_armv7/cpu_platform_linux.cc`.

Progression (same ELFs, `timeout 30`):

| Build | Result |
|---|---|
| 0111 only (links) | first block runs and prints "Hello from PPC!", then every op falls into address 0 (empty stub table, stale npc) |
| + 0112 | `test_loop` runs to completion with wrong output; 5/11 pass (dsi, fpu_exc, fpu_arith, altivec, crlogical) |
| + bl LK bit, CMP/CMN, shift-0, div | `bc` skip bug left: loop/defflags/mid_block fail, alu/mem/branch_loop hang |
| + bc/bclr skip fix (= 0113) | **11/11 pass** |

Per ELF, final build:

| ELF | Under JIT |
|---|---|
| test_loop | PASS |
| test_alu | PASS |
| test_mem | PASS |
| test_dsi | PASS |
| test_branch_loop | PASS (20/20 branch tests) |
| test_fpu_exc | PASS |
| test_fpu_arith | PASS (52/52) |
| test_altivec | PASS |
| test_crlogical | PASS |
| test_defflags | PASS (18/18) |
| test_mid_block | PASS |
| test_bench (not in the 11) | **does not finish**: prints phases 1–2, then live-locks in phase 3 ("Compressing") in a loop at `0x00100750–0x001007a8` (inner counter in r10 cycles 0..3 and restarts). Interpreter finishes in ~150 s; killed after 400 s. A JIT semantic bug in some native op on that path — next step is the 0103 lock-step validator on `test_bench`, not more guessing. **2026-11-15: wrong diagnosis** — no live-lock; that loop is LZSS's match search and the JIT just needs 355 s for the whole run (§6.3) |

Caveats:
- "PASS" = the ELF's own checks and exit code 0. No lock-step comparison has run (J1-S3), so ops the tests do
  not check may still be wrong — `test_bench` shows at least one is.
- The MIPS line reads `0 guest instructions`: the JIT does not count retired instructions (`gCpuOps`), and in
  `timebase=icount` (testelf default) ptb/pdec do not advance under the JIT — TB and DEC are frozen (J2).
- Code outside RAM (the ROM window) is a fatal error in the JIT dispatcher; the JIT MMU has no `gBusRom` window.
- No BE8/bare-metal JIT build exists yet (J1-S2); the firmware still links only `cpu_generic`.

## 4. Checks (build box, `~/Development/MacG3-j1`)

- Full series phase0 → phase1 → phase1b → jit/0100–0114 applies on pristine `2e27a1f` (GNU patch; the
  offsets/fuzz in phase0/0004, jit/0100, 0106, 0107 are unchanged — not refreshed, see below).
- Native `--enable-cpu=generic` testelf 11/11 with jit patches up to 0110, 0111, 0112, 0113 and 0114 each.
- `check_series.sh last` (JIT=1): native 11/11, armhf generic testelf builds, armhf `jitc_armv7` testelf
  builds and links.
- `CPU=jitc_armv7 build_armhf.sh`: builds, reports `CPU core: jitc_armv7`; `HOST=native` with it: configure
  error (J1-B3).
- Bare-metal firmware `make -C sw/g3cpu/platform/baremetal PP=<generic armhf tree>`: LE and BE8 images build.

Not done here: refreshing phase0/0004 and jit/0100, 0106, 0107 so GNU patch applies them without
offsets/fuzz. They still apply; rewriting old patches in place would change every later patch's context and
was left for a separate, mechanical change.

## 5. Next (J1 remainder)

Superseded by §6.7 (2026-11-15). Items 1 and 2 are done (`jit/0115`, `0116`).

1. ~~Lock-step validator (0103) on `test_bench` and the 11 ELFs → find the phase-3 live-lock, then 10⁹
   instructions clean (J1-S3).~~
2. ~~Count instructions per block and advance ptb/pdec in icount mode (dispatch-time block length), so TB/DEC,
   the MIPS line and J1-S4 work.~~
3. BE8 bare-metal JIT build (firmware links `cpu_jitc_armv7`, `cpu_platform_code_alloc` → G3_JIT carve-out)
   and `run-tests` on core #1 (J1-S2).
4. J1-U1 encoder golden tests: the CMP-as-ADC bug would have been caught by them.

## 6. Lock-step, instruction count, test_bench (2026-11-15, `jit/0115–0117`)

### 6.1 Lock-step validator (`jit/0115`, J1-S3 tool)

The 0103 code (`jitc_debug.cc`: compare + `MISMATCH` lines to `gDebugLog`) was never called from anywhere and
compared against a state nobody produced. `jit/0115` replaces it with a working validator in
`cpu_jitc_armv7/jitc_lockstep.cc`, off by default:

- Build: `CPU=jitc_armv7 LOCKSTEP=1 sw/g3cpu/build_armhf.sh <dir>` (= `./configure --enable-jitc-lockstep`,
  defines `MACG3_JIT_LOCKSTEP`; the script prints `CPU core: jitc_armv7 (lock-step validator)`). Without the
  switch every hook is an empty macro. `MACG3_LOCKSTEP=0` in the environment turns it off at run time.
- A **block** is what translated code runs between two dispatcher calls (`ppc_new_pc_c`): all branches,
  exceptions, loads/stores and the page end leave through it. `jitcLockstepBlockBegin()` runs just before the
  dispatcher returns translated code: copies `PPC_CPU_State`, starts a RAM write log (hooks in
  `ppc_write_physical_*`: physical address, size, old bytes). `jitcLockstepBlockEnd(ea, n)` runs on the next
  dispatcher entry, **before any interrupt is delivered**: it saves the JIT state and the bytes the JIT
  wrote, undoes the JIT's writes, restores the saved state and re-runs **exactly the n instructions the
  dispatcher counted** (§6.2) with this core's interpreter functions (`ppc_exec_opc`, same fetch/ISI rules as
  the dispatcher), then requires interpreter pc == the JIT's exit pc and compares GPRs, FPRs, CR, FPSCR, XER,
  `xer_ca`, LR, CTR, MSR, SRR0/1, DAR, DSISR, SPRG0–3, SR0–15, reservation, VSCR, VR0–31 and every RAM byte
  either side wrote. Then it puts back the JIT's RAM and state (they are equal) and the JIT continues.
- Side effects are not replayed: a block that did I/O (`bus_read`/`bus_write`) or a host call other than print
  (`0x00333301/02/04`) is skipped and counted. print (`0x00333303`) is replayed as its guest reads only (they
  set PTE R bits in the page table; without them the replay differed from the JIT in the PTEG bytes).
- First mismatch: `[LOCKSTEP] MISMATCH in block #N: entry pc …, JIT exit to …: <reason>`, every replayed
  instruction with PPC disassembly, the guest pc range, `MISMATCH <field>: jit=… interp=…` lines (or
  `MISMATCH mem pa …`), pre-block / JIT / interpreter register state, write counts, and 128–512 A32 words from
  the native entry (decode with `objdump -D -b binary -marm`); then exit code **97**. At exit:
  `[LOCKSTEP] summary: N blocks, N checked, N skipped …, N guest instructions replayed, 0 mismatches`, and
  every 10⁸ replayed instructions a progress line.
- The oracle is this core's own interpreter functions, so a bug shared by the JIT and them is invisible to
  lock-step — and a bug in them shows up as a mismatch although the JIT is right (`mcrxr`, §6.4). The J1-D
  differential ELFs (§6.5) compare against the **generic** core as a second oracle.

### 6.2 Instruction count, icount TB/DEC (`jit/0116`, J1-S4)

`asmCALL_cpu()` — only ever used for the dispatch stubs, which never return — now emits `LDR ip,[r11,#stub];
BLX ip; .word <page offset of the guest instruction>` (`asmCALL_cpu_size` 8 → 12; `emitData32()` keeps the
word in host byte order for a future BE8 swap of instruction words). The four dispatch stubs in `jitc_mmu.S`
read it through `lr` into `gJitcExitOfs`. Translated code runs linearly from its entry to the stub that leaves
it, so the dispatcher adds `(exit − entry) / 4 + 1` to `gCpuOps`: the leaving instruction counts (as the
generic loop counts a branch or an instruction that takes an exception); the page-end exit carries 0xffc; the
exit host call counts only the instructions before it (the generic loop does not count it). A bad exit site is
fatal. In `timebase=icount` the same count advances `ptb` and `pdec`; DEC is raised at the end of the block in
which `pdec` passes 0 (up to one block late; reload value as in the generic loop). The generic loop's progress
line (`@pc (n ops)`) is printed every 2²⁰ instructions.

Counts equal the generic core on all 11 ELFs (test_loop 222, test_alu 1431, test_mem 4375, test_dsi 889,
test_branch_loop 933, test_fpu_exc 852, test_fpu_arith 1947, test_altivec 267, test_crlogical 356,
test_defflags 311, test_mid_block 58) and on test_bench (1,036,179,152). Lock-step replays the dispatcher's
count, so every checked block also checks the count.

### 6.3 test_bench was not live-locked

Lock-step on `test_bench` ran clean through phases 1–3 for 10 minutes; a progress line showed the JIT moving
through phase 3 at ~2.9 MIPS. The "live-lock" loop `0x00100750–0x001007a8` is LZSS's match search (window
position in r6, match length in r10 — r10 cycling 0..3 is normal). Run to the end:

| Build | test_bench | Instructions | Time | MIPS |
|---|---|---|---|---|
| generic interpreter (Linux, CPU0) | PASS | 1,036,179,152 | ~150 s | 6.9 |
| `jitc_armv7` + 0115–0117 | **PASS** (`=== BENCHMARK PASSED ===`) | **1,036,179,152** (exact) | 356.0 s | **2.91** |

The JIT is 2.4× **slower** than the interpreter: every load/store is an interpreter call that ends the block
(`GEN_INTERPRET_LOADSTORE` → dispatch npc), and every dispatch goes through the C dispatcher, which polls the
timer, translates the pc with a full BAT/page-table walk (`ppc_effective_to_physical`, no code TLB) and looks
up the page's entry point; there is no block chaining and no soft-TLB. In the inner match loop that is three
dispatches per 9 instructions. This is J2 work (dispatcher fast path / same-page chaining, native loads and
stores with the soft-TLB), not a J1 bug. `test_bench`'s "Phase 2/5: MD5 …" line prints blank lines instead of
hex digits under the generic interpreter too (test ELF / PROM quirk, not the JIT).

### 6.4 Bugs found and fixed (`jit/0117`)

| # | Op | Where | Bug | Effect |
|---|---|---|---|---|
| 1 | `srawi.` SH ≥ 9 | JIT | result kept in scratch alias `W17` = r12; `asmANDw_val()` loads the non-encodable lost-bits mask `(1 << SH) − 1` into r12 | CR0 from the mask: always GT (rA, CA right) |
| 2 | `srawi.` SH = 0 | JIT | SH = 0 path used `W17` as the zero for CA, then `RC_UPDATE(W17)` | CR0 always EQ |
| 3 | `mcrxr` | JIT native + interpreter function | CR field bit 3 copied from reserved XER bit 3 (`0xf0000000`) | the field's SO bit set when the guest had written XER bit 3 (generic masks `0xe0000000`) |
| 4 | `mcrxr` | interpreter function (lock-step oracle) | `aCPU.xer = ~0xf0000000` instead of `&=` | XER = 0x0fffffff after every replayed `mcrxr` (the first lock-step mismatches; the JIT was right) |

Fix for 1/2 at the root: `W17` now maps to **r2**, which no emitter helper uses as an implicit temporary (every
immediate helper — `asmADDw/SUBw/CMPw/TSTw_val/CMNw/SUBSw/ANDw_val`, `*_imm_or_reg` — uses r12). An audit of
all `ppc_alu.cc` gen functions found no other value live in r12 across such a helper and no other
`RC_UPDATE(reg)` path where `reg` does not hold the result.

Lock-step's own artifacts fixed on the way (in 0115/0116): `cpu_log()`'s `ht_vfprintf` has no `%llu`/`%p`
(the module prints with stdio); print host calls replayed as their reads (PTE R bits).

Not a JIT bug, found by the generator: the **OE=1 forms** (`addo`, `subfeo.`, …) decode as invalid opcodes in
the JIT core (and are `PPC_ALU_ERR "…o unimplemented"` in the generic core) — PearPC never implemented them.
The generator keeps OE = 0. Follow-up for J3/J4 (Mac OS rarely uses them).

### 6.5 J1-D differential ELFs (regression tests)

There is no PPC toolchain on the Mac or the build box, so `sw/g3cpu/tests/gen_jit_diff_elf.py` encodes the
instructions itself and writes a big-endian ELF (text at 0x100000, data at 0x200000): random initial
registers (edge values 0, 1, −1, 0x7fffffff, 0x80000000, …), a loop body of random **native** integer ops —
add/sub/carry/extended, mullw/mulhw/mulhwu/mulli, logical and immediate logical, slw/srw/sraw/srawi,
rlwinm/rlwnm/rlwimi, cntlzw/extsb/extsh, cmp/cmpl/cmpi/cmpli on random CR fields, the 8 CR-logical ops, mcrf,
mcrxr, mfcr/mtcrf, mtspr/mfspr XER/LR/CTR, `bc` with every BO class (incl. CTR-decrementing) and LK, and a
`b .+4` now and then to end blocks — Rc chosen at random, then a hex dump of r2–r27, CR, XER, LR, CTR
(`REGS nn xxxxxxxx`) and exit. `--only` restricts the ops, `--div` adds divw/divwu.

`sw/g3cpu/tests/mk_jit_diff_set.sh <out> <board-dir> [n]` makes the standard set: `jd_srawi`, `jd_mcrxr`
(targeted regressions for §6.4), `jd_1…n` (random, 400 ops × 300 iterations ≈ 125 k instructions each) and
`jl_101…104` (with divw/divwu: the generic core single-steps on divide by zero, so lock-step only).
`sw/g3cpu/tests/run_jit_diff.sh <generic> <jit> <jit-lockstep> <dir>` (board) passes an ELF when all three
binaries exit 0, lock-step reports 0 mismatches, the JIT's `REGS` lines equal the generic interpreter's and
the instruction counts are equal.

| Run | Result |
|---|---|
| 0116 build, first 9 ELFs | 0/9: every one a lock-step mismatch (bugs 4, 1) or a REGS/count difference |
| + mcrxr interpreter fix | 1/9 |
| + W17 → r2 | 7/9 (jd_3, jd_6: lock-step clean but REGS differ from generic) |
| + mcrxr bit 3 (found by prefix bisection: a smaller `--ops` gives a prefix of the same body) | jd 6/6 |
| standard set, 0117 without the SH = 0 fix | 34/36: the targeted `jd_srawi`, `jd_mcrxr` failed (bug 2) |
| **standard set, 0117** | **36/36** (30 random, 2 targeted, 4 with divw/divwu; ≈ 4.2 M instructions) |
| `jd_srawi`, `jd_mcrxr` on the old 0113 JIT (`j1/ppc-jit`) | REGS differ (14 and 12 values): the regressions catch the bugs |

### 6.6 Lock-step results (J1-S3)

| Run | Blocks checked | Skipped | Instructions replayed | Mismatches |
|---|---|---|---|---|
| 11 ELFs | 4251 (all) | 0 | 11,630 | 0 |
| standard differential set (36 ELFs) | 298,677 (all) | 0 | 4,192,834 | 0 |
| test_bench (full run, 0117; `BENCHMARK PASSED`, 8361 s = 0.12 MIPS) | 380,547,075 (all) | 0 | 1,036,179,152 | **0** |

J1-S3 asks for ≥ 10⁹ instructions clean over test_bench + the 11 ELFs: **met** — 1,036,191,782 instructions (test_bench 1,036,179,152 + 11 ELFs 11,630 + the exit blocks), 0 mismatches, 0 skipped blocks; plus 4.19 M in the differential set.

### 6.7 Next

1. J1-S2: BE8 bare-metal JIT build and `g3core run-tests` on core #1.
2. J2 (speed, now the real problem: 2.9 MIPS < interpreter): dispatcher fast path (code TLB / same-page
   chaining instead of a page walk per dispatch), native loads/stores with the soft-TLB, no block end after
   every load/store. Keep the lock-step build and the differential set green after each step.
3. Grow the generator for J2 (loads/stores incl. update forms, string/multiple, DSI) and J3 (FPU).
4. OE=1 forms (`…o`, `…o.`): implement in both cores or document as unsupported (Mac OS 8/9 rarely uses them).
5. J1-U1 encoder golden tests.

## 7. J1 exit (2026-11-19, `jit/0118–0119`)

### 7.1 OE=1 forms (`jit/0118`)

`addo`, `addco`, `addeo`, `addmeo`, `addzeo`, `subfo`, `subfco`, `subfeo`, `subfmeo`, `subfzeo`, `nego`, `mullwo`,
`divwo`, `divwuo` (with and without Rc) are in the JIT core's interpreter functions, same semantics as
`phase2/0021` in the generic core (result and CA from the non-OE function, then OV, SO |= OV, CR0 recomputed),
decode-table index XO + 512. The JIT runs them through the interpreter fallback (they are rare; the Beige ROM's 68k
emulator uses `addo.`). `gen_jit_diff_elf.py` sets OE=1 on one XO op in four from its own random stream
(`--no-oe` gives the pre-0118 ELFs bit for bit) and knows `divwo`/`divwuo` by name; `mk_jit_diff_set.sh` adds the
targeted `jd_oe`. Board: **37/37** differential ELFs (generic vs JIT vs lock-step); the 0117 JIT runs `jd_oe` into
`[INVALID]` opcodes.

### 7.2 J1-U encoder golden test

`sw/g3cpu/tests/jit_encoder_test.cc` calls every encoder in `armv7asm.h` (242 cases: immediates and the imm12
search, data processing with every shift and condition, movw/movt, mul/mla/umull/smull/sdiv/udiv, ldr/str/ldrb/
strb/ldrh/strh with ± offsets and register offsets, bfi/ubfx/sbfx, clz/rev/rbit/sxt*/uxt*, b/bl over the whole
±32 MB range and every condition, bx/blx, push/pop) and prints the word with the GNU assembler text of the same
instruction. `jit_encoder_test.sh <patched-tree>` compiles it with the host g++ and diffs against
`jit_encoder_golden.txt`; `--regen` (build box) rebuilds the golden file from `arm-linux-gnueabihf-as`
(`-march=armv7ve`, Linaro binutils 2.27) + objdump, so the reference words never come from the encoder under test.
Runs in `check_series.sh`. 242/242 match (box gcc and macOS clang).

### 7.3 J1-S2: JIT in the bare-metal firmware (`jit/0119`)

`make -C sw/g3cpu/platform/baremetal PP=<tree with jit/> jit` builds `out/{le,be8}/g3cpu_fw_jit.bin`
(cpu_jitc_armv7 + `jitc_mmu.S`, glue with `-DMACG3_JITC`; translation cache = the G3_JIT carve-out at
0x26000000). The Makefile now tracks header dependencies (`-MMD`). Fixes found on the way (`jit/0119`):

| Symptom on core #1 | Cause | Fix |
|---|---|---|
| does not compile with GCC 10 | `PPC_CPU_State` was `PACKED`; GCC 10 refuses to bind a packed `uint64 fpr[]` element to `uint64&` | not packed (nothing depends on the layout; `static_assert` keeps it below 4 KB) |
| core stays in BOOTING | `JITC::init` made ~33,000 small mallocs; the firmware's first-fit heap took longer than the loader's boot timeout | descriptors and client pages in one allocation each |
| prefetch abort at 0x2800986c, lr in the cache | `asmCALL` checked BL range as ±2²⁴ words; BL reaches ±2²³ (±32 MB). Firmware text is just over 32 MB below the cache | correct range (else movw/movt + blx) |
| (latent) | `asmResolveFixup` patched a byte-swapped word on BE8 | patch in instruction order |

Results (board, NeXT core, core #1, `g3core`):

| Run | LE | BE8 |
|---|---|---|
| `run-tests` (11 ELFs) | 11/11 | 11/11 |
| instruction counts | equal to the interpreter on all 11 (222, 1431, 4375, 889, 933, 852, 1947, 267, 356, 311, 58) | same |
| `test_bench` | PASS, 1,036,179,152, 159.8 s, **6.48 MIPS** | PASS, 1,036,179,152, 154.4 s, **6.71 MIPS** |

The same JIT is 2.2× faster bare-metal than as a Linux process (2.91 MIPS): no `cacheflush` syscall per
translation and no page faults. Still slower than the bare-metal interpreter (7.54/7.79): every load/store
leaves the block (J2).

**J1 exit met:** J1-S1 (11 ELFs under the JIT), J1-S2 (bare-metal LE + BE8, counts equal), J1-S3 (lock-step
≥ 10⁹ clean), J1-U (encoder golden), J1-D (37 differential ELFs), OE=1 forms.

Found, not fixed in J1: the JIT never invalidates translations on guest writes (no SMC handling at all);
fixed in J2 (`jit/0120`).

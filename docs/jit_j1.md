# Track C J1 — first real ARMv7 JIT build and run (2026-11-14)

Until today no `--enable-cpu=jitc_armv7` binary had ever been built; every J1 "11/11" was the interpreter
(`docs/STATUS_2026-11-14.md`). This note records the first compile, link and run of the ARMv7 JIT
(`sw/g3cpu/patches/jit/0100–0114` on PearPC `2e27a1f`, phase0 → phase1 → phase1b → jit).

**Result:** the `jitc_armv7` armhf binary builds and links; the 11 `test/` ELFs pass under the JIT on the
DE10-Nano (Linux, CPU0). `test_bench.elf` does not finish (live-lock, see §3). J1 exit is **not** met: the
lock-step validator (0103) has still never run, there is no BE8/bare-metal JIT build, and most ops still go
through the interpreter.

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
| test_bench (not in the 11) | **does not finish**: prints phases 1–2, then live-locks in phase 3 ("Compressing") in a loop at `0x00100750–0x001007a8` (inner counter in r10 cycles 0..3 and restarts). Interpreter finishes in ~150 s; killed after 400 s. A JIT semantic bug in some native op on that path — next step is the 0103 lock-step validator on `test_bench`, not more guessing |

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

1. Lock-step validator (0103) on `test_bench` and the 11 ELFs → find the phase-3 live-lock, then 10⁹
   instructions clean (J1-S3).
2. Count instructions per block and advance ptb/pdec in icount mode (dispatch-time block length), so TB/DEC,
   the MIPS line and J1-S4 work.
3. BE8 bare-metal JIT build (firmware links `cpu_jitc_armv7`, `cpu_platform_code_alloc` → G3_JIT carve-out)
   and `run-tests` on core #1 (J1-S2).
4. J1-U1 encoder golden tests: the CMP-as-ADC bug would have been caught by them.

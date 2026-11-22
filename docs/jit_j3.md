# Track C J3 — ARMv7 JIT floating point in VFPv3 (started 2026-11-21)

J3 translates PowerPC floating point to ARM VFPv3 instead of running every FP op through the interpreter fallback.
Patches `jit/0140–0142` (0124–0139 are J2 leftovers). FP loads and stores are unchanged: they stay with J2's
soft-TLB work in `ppc_mmu.cc`, so the two series stack.

| Patch | Content |
|---|---|
| `jit/0140` | IEEE-754 FP semantics for the JIT core's interpreter functions (`ppc_fpu_ieee.h`, `ppc_fpu.cc`): the fallback and the lock-step oracle |
| `jit/0141` | VFPv3 encoders in `armv7asm.h` (+115 J1-U golden cases from GNU as) |
| `jit/0142` | the VFP emitter (`ppc_fpu.cc`): arithmetic, fmadd family, frsp, fctiw(z), fcmpu/fcmpo, fmr/fneg/fabs/fnabs, fsel, mffs, mtfsf/mtfsfi/mtfsb0/mtfsb1, record forms; exact and fast modes |

Tests (repo, not patches): `sw/g3cpu/tests/ppc_fpu_model.py` (exact-rational reference model),
`fpu_vectors.py` (vectors), `fpu_ieee_test.{cc,sh}` (host unit test of the oracle), `gen_fpu_elf.py`
(self-checking vector ELFs and the FP benchmark ELF).

## 1. Finding: the old oracle was not IEEE

The JIT core's FP interpreter functions were PearPC's software FPU (`ppc_double` with 3 guard bits). Measured
against host IEEE arithmetic (200 k random normal operands per op and rounding mode, harness on the Mac):

| Op | Wrong results, round to nearest | XX wrong |
|---|---|---|
| fadd / fsub | 2.4 % | 4.8 % (50 % in RP/RM) |
| fmul | 6.1 % | 12 % (55 % in RP/RM) |
| fdiv | 0 | 0 (50 % in RP/RM) |
| fmadd family | 3.6 % (4.5 % RP/RM) | 9 % |
| fadds / fsubs, fmuls, fdivs, fmadds | 2–17 % | 33–65 % |
| frsp | 5.8 % | 11 % |
| fctiw | 0.7 % | XX never set |

The aligner drops shifted-out bits without a sticky bit, XX is set only when rounding moves the value, single
results are rounded twice, and PearPC never sets FPRF, FI, FX, VX or FEX, loses NaN payloads (result `0x7ff…01`),
reports VXIDI for x/0 and stops the emulator (`ppc_fatal`) on every record form, `fres`, `fsqrts`, `mcrfs`,
`mffs.`, `mtfs*.`.

VFP results cannot match that bit for bit, and Mac OS wants the hardware's answers, so `jit/0140` replaces the
oracle. **The generic core still has PearPC's FPU** (follow-up below); the differential tests therefore compare
FP against the reference model, not against the generic core.

## 2. FP semantics (exact mode) — `ppc_fpu_ieee.h`

- Results: + − × ÷ and conversions on the host VFP (`vmsr` rounding mode, flags cleared; `vmrs` flags) — the
  same instructions the JIT emits. On a non-ARM host (unit test) the same code uses C99 `fenv`.
- **fmadd family: an exact integer fused multiply-add** (53 × 53-bit product, 128-bit add with sticky bit, one
  rounding; two-word arithmetic, the A9 build has no `__int128`). The Cortex-A9 has VFPv3 without VFMA.
- Single-precision ops: the double operation in round-to-odd (toward zero, lsb |= inexact), then one rounding to
  single in the guest mode — correct for any double operands. fmadds: the exact FMA in round-to-odd, then single.
- NaNs: result = first NaN of frA, frB, frC, quieted; single ops cut the fraction to 23 bits; default NaN
  `0x7ff8000000000000`; VXSNAN for a signalling input; fnmadd/fnmsub do not negate a NaN. Invalid: VXISI,
  VXIMZ (also ∞ × 0 + NaN), VXIDI, VXZDZ, VXVC (fcmpo), VXCVI, VXSQRT. ZX for finite non-zero ÷ 0.
- FPSCR: FPRF = class of the result (the single class for single ops), FI = inexact, XX |= FI, OX/UX/ZX/VX*
  sticky, FX on any exception bit 0 → 1, VX and FEX recomputed. UX = tiny before rounding and inexact (UE = 0
  rule; ARM VFP detects tininess before rounding too — the ARM build of the unit test agrees with the model).
- VE = 1 (invalid) or ZE = 1 (zero divide) suppress the result write and leave FPRF, as on the 750. FEX with
  MSR[FE0|FE1] ≠ 0 raises the FP-enabled program exception (SRR0 = the instruction).
- fctiw/fctiwz: frD = `0xfff80000 : int32` (the 750 leaves the high word undefined; real parts and the Gekko give
  `0xfff80000`), NaN → `0x80000000`, out of range → saturated + VXCVI, FPRF unchanged. mffs: `0xfff80000 : FPSCR`.
- mtfsf/mtfsfi: FEX and VX cannot be written, no implicit FX (only from the source when field 0 is written);
  mtfsb1 of an exception bit sets FX; all recompute VX/FEX and can raise the enabled exception. mcrfs copies a
  field and clears its sticky bits.
- Record forms: CR1 = FPSCR[FX FEX VX OX].
- fsqrt(s), fres, frsqrte: IEEE square root / quotient (the estimates are exact, inside the 750's bound).

**Deviations (documented, both JIT paths and the oracle agree):** FR is not modelled (arithmetic ops clear it;
finding it needs a second operation in round-toward-zero, and no Mac OS code reads it); OE/UE = 1 do not wrap the
exponent; NI is ignored.

## 3. Register mapping and the inline code — `jit/0142`

- No FPR cache yet (as for GPRs, J2 next-step 4): operands `VLDR d0–d3, [r11, #fpr]`, result `VSTR d2`; s0 for
  conversions; r0 = guest FPSCR, r1–r3 scratch, r12 untouched (immediate helpers use it). `jit_abi.md` reserves
  d8–d15 for a later FPR cache.
- Host FPSCR per op: RMode from FPSCR[RN] (`(0x9c >> 2·RN) & 3`), flags clear, FZ = DN = 0. The RMode word is
  computed at the first FP op of a block, kept in `gCPU.x87cw` (unused by this core) and reloaded for the next
  ops until an FPSCR move may have changed RN (`checkedRounding`).
- **Exact mode (default, always under lock-step).** The inline code finishes an op only when it can produce
  exactly what the oracle would: no enable bit set; no IOC/DZC/OFC/UFC from VFP; a normal result (single ops: a
  normal single); single ops: operands representable in single (low 29 bits zero — then double op + one
  rounding is the correct single, 53 ≥ 2·24 + 2); fmadd: an exact product (then round(p + b) is the fused
  result), fmadds: an exact double sum. It sets FPRF = ±normal, FI/XX/FX from IXC, clears FR. Otherwise the
  interpreter function redoes the op from the unchanged operands (NaN, ∞, zero and denormal results, enabled
  exceptions, inexact products).
- fcmpu/fcmpo: `vcmp` + `vmrs APSR_nzcv`, FPCC + CR field inline; unordered → oracle. fsel: `vcmp #0` +
  `vmovge`. fmr/fneg/fabs/fnabs: integer ops on the high word. mffs inline. mtfsf/mtfsfi/mtfsb0/mtfsb1 inline
  with the VX/FEX recompute; FEX with MSR[FE] → oracle (raises the exception).
- **Fast mode** (`MACG3_JIT_FP=fast`, Linux build only, never under lock-step): the same VFP code without the
  checks and without FPSCR status, `vmsr` only at the first FP op of a block; fmadd = vmul + vadd (two
  roundings), single ops = double op + vcvt (double rounding possible), NaNs as VFP.

## 4. FP-mode policy (PLAN.md §9 open decision 2)

**Decision: exact mode is the default** (results §6). It keeps lock-step usable, matches the hardware on every
case the vectors check, and costs little over fast mode. Fast mode stays as an opt-in for measurements.

## 5. Validation

All on MiSTer1, Linux, `taskset -c 0`, binaries from `jit/0142` (`b-jit`, `b-ls` = `--enable-jitc-lockstep`).

| Check | Result |
|---|---|
| host unit test `fpu_ieee_test.sh` (oracle vs model, fenv path; macOS arm64 and the x86 box) | 600 k + 150 k targeted vectors, 0 failures (x86 needed a before-rounding underflow fix-up in the host path: SSE detects tininess after rounding) |
| same, cross-built for the A9 (vmsr/vmrs path, ARM tininess) | 200 k vectors, 0 failures |
| 11 ELFs under the JIT | 11/11, instruction counts = interpreter (222 … 4375) |
| 11 ELFs under lock-step | 11/11, 2660 blocks, 0 mismatches |
| `gen_fpu_elf.py` vector ELFs `fv_1…4` (3000 vectors each: specials, NaN payloads, denormals, all RN, enables, sticky bits, aliased registers, Rc) + `fs_1` (3000 fast-path vectors) under the JIT | 15 000 / 15 000 pass |
| same under lock-step | 0 mismatches (≈ 15 100 blocks, 104 k instructions per ELF) |
| same under the generic core (PearPC FPU) | fails (fs_1: 2716 / 3000 wrong; fv_*: stops on a record form) |
| J1-U encoder golden | 364 / 364 (115 VFP) |
| `check_series.sh last` (box) | series applies, native 11/11, test_bcl, J1-U 364/364, fpu_ieee_test 60 k (new step), armhf generic + JIT link, 80 `-Wall` warnings in `cpu_jitc_armv7/` (was 147: PearPC's FPU code is gone; none in J3 code) |
| `mk_patched_tree.sh` | applies (53 patches); tree identical to the development tree |
| firmware `make jit` | LE and BE8 images build |
| on top of J2 `jit/0124–0128` (branch `claude/jit-j2-leftovers-317131`) | 0140–0142 apply without fuzz; `check_series.sh last` on the merged tree rc = 0 (same results); JIT + lock-step + firmware LE/BE8 build; branch merge conflicts only in `.agents/progress.md` |

Stacked on J2 `jit/0124–0128` (`j3/r2`, same board, Linux CPU0): 11/11 under the JIT and lock-step (0 mismatches),
all five vector ELFs pass under the JIT and lock-step (0 mismatches), lock-step of the benchmark kernel
(`--bench 50000`: 100,030 blocks, 2,051,015 instructions, inline and fallback paths mixed) 0 mismatches,
`test_bench` PASSED with the exact count 1,036,179,152 at 52.84 MIPS.

Bare-metal core #1 (stacked J2+J3 firmware `make jit`, MiSTer1 with the NeXT core, CPU1 offline, g3mem;
`j3/bm.sh`): `g3core run-tests` 11/11 on LE and on BE8; the FP vector images `fs_1` and `fv_1`–`fv_4`
(about 104 k guest instructions each) end with `REGS 00 00000000` (0 failed vectors) on LE and BE8. The first LE
pass collided with another session's core #1 job (`load ... Device or resource busy`) and was rerun alone; it was a
board-sharing clash, not a test failure. The MIPS these short images print (0.03) is fixed start/stop overhead, not a
speed figure.

## 6. Speed

`gen_fpu_elf.py --bench 2000000`: 2 M iterations of a loop with 25 FP ops (all four double ops, the fmadd family,
single ops, frsp, fctiwz, fcmpu + branch, fmr/fneg/fabs), 8 `lfd` and 7 `stfd`; 82,001,016 instructions,
identical checksums in every run.

| Build | Time | MIPS |
|---|---|---|
| generic interpreter (PearPC FPU) | 31.5 s | 2.61 |
| JIT `jit/0123` (FP = interpreter fallback) | 27.2 s | 3.01 / 3.02 |
| **JIT J3, exact mode** | 15.9 / 15.1 s | **5.15 / 5.41** (1.8×) |
| JIT J3, fast mode | 9.5 s | 8.65 / 8.63 (2.9×) |

Stacked on J2 `jit/0124–0128` (FP loads/stores now inline too):

| Build | Time | MIPS |
|---|---|---|
| J2 `jit/0128` (FP = interpreter fallback) | 17.3 s | 4.75 |
| **J2 + J3, exact mode** | 6.9 s | **11.84 / 11.97** (2.5×) |
| J2 + J3, fast mode | 2.05 s | 40.02 / 40.06 (8.4×) |

With the loads/stores inline the gap between the modes is 3.4×: in exact mode 6 of the 25 FP ops still take the fallback on every iteration (the fmadd family with an inexact
product, fmadds with an inexact sum); the 15 FP loads/stores are interpreter fallbacks in the J3-only builds (inline with J2's 0125). Fast
mode is 1.6× faster than exact on this kernel, almost all of it from the fused ops; for Mac OS boot code (rare
FP, mostly conversions and compares) the difference is negligible, so exact stays the default. A faster exact
FMA (inline Dekker product + round-to-odd sum, or a direct helper call without the interpreter prologue) is the
next speed step if FP-heavy applications need it.

## 7. Follow-ups

- Faster exact fmadd when the product is inexact (now a full interpreter fallback: 6 of 25 ops in the FP
  bench, the 3.4× exact/fast gap): Dekker product inline + exact-sum check, or a direct helper call.
- Port `ppc_fpu_ieee.h` to the generic core (it still has PearPC's FPU; the 11 ELFs pass on both, the FP vectors
  only on the JIT core).
- FPR cache in d8–d15; inline FP loads/stores (J2's soft-TLB, `lfd/stfd/lfs/stfs`).
- FR, OE/UE exponent wrapping if a guest ever needs them.

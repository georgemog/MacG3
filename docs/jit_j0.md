# JIT J0 — Emitter approach evaluation

Status: **complete** (2026-11-12). Author: Claude Sonnet 4.6, session laughing-stonebraker-e953ee.

Inputs read: `docs/HANDOFF.md`, `PLAN.md` Track C section, `docs/jit_abi.md`, `docs/phase1b_plan.md` §7,
PearPC `src/cpu/cpu_jitc_aarch64/` (all files), Emu68-A964 source tree via GitHub
(github.com/raparici/Emu68-A964, commit inspected 2026-11-12).

---

## 1. The two approaches being evaluated

### 1a. PearPC `cpu_jitc_aarch64` — baseline structure

22 kLoC across 15 files. Relevant to us:

| File | Lines | Role |
|---|---|---|
| `aarch64asm.h/cc` | 386 + 1053 | Low-level A64 encoder: standalone `a64_*` functions → `uint32` opcode words |
| `jitc.h` | 702 | `NativeReg` enum (0–30, A64 reg numbers); `JITC` struct: LRU allocator state **and** C++ emitter methods `asmADDw`, `asmSUBw`, … |
| `jitc.cc` | 1347 | Translation cache: `ClientPage` pool, fragment management, `jitcEnter`, cache invalidation, `__clear_cache` |
| `jitc_debug.cc` | 1587 | Lock-step validator: runs JIT + interpreter in parallel, compares `gCPU` after every block |
| `ppc_alu.cc` | 4399 | Translator: integer ALU, rotate-mask, CR update. Calls `jitc.asmXXX()` and `jitc.getClientRegister()` |
| `ppc_mmu.cc` | 3101 | Translator: loads, stores, TLB miss sequences |
| `ppc_dec.cc` | 1205 | Translator: branches, loops, privilege checks |
| `ppc_cpu.cc` | 361 | Dispatcher entry / exit, IRQ poll, MSR change |

**Register allocator.** `JITC` holds two parallel maps: `nativeReg[31]` (which PPC logical reg is in each host reg) and `clientReg[sizeof(PPC_CPU_State)]` (which host reg holds a PPC reg). Allocation is LRU across the 24 allocatable regs X0–X15, X21–X28. Each translator function:

```cpp
// example: ppc_opc_gen_addi in ppc_alu.cc
NativeReg rD = jitc.mapClientRegisterDirty(PPC_GPR(gD));
NativeReg rA = jitc.getClientRegister(PPC_GPR(gA));
jitc.asmADDw(rD, rA, (uint32)simm);  // emits one A64 instr via emit32(a64_ADDw_imm(...))
```

The translator functions reference **host** register numbers (0–30, the A64 encoding). These pass through the allocator, the method layer and directly into the encoder.

### 1b. Emu68-A964 — A64 encoder interface implemented in A32

Emu68 (github.com/michalsc/Emu68) is a Motorola 68k JIT for AArch64. Its translator functions take a `uint32_t **ptr` stream and call global `static inline` functions:

```c
/* Emu68 translator style (stream-based, host-reg as uint8_t): */
*(*ptr)++ = add_immed(rD, rA, simm & 0xff);
```

Emu68-A964 replaces Emu68's AArch64 encoder by putting `superinc/` first on the include path. When the translator `#include`s `"A64.h"`, it picks up `superinc/A64.h` instead of the upstream A64 version. That header pulls in:

```
superinc/ARM.h          A32 encoders — static inline, same function signatures (ARM_CC_*, INSN_TO_LE)
shims/Emu68_ARM_shims.h A64 names → single A32 instructions (movw/movt, ubfx, bfi, lsl, …)
emit/Emu68_ARM_emit.h   A64 names → multi-instruction A32 sequences (EMIT_bfxil, EMIT_csel, EMIT_cbnz, …)
superinc/gaps.h         remaining A64 encoders as single A32 (b, nop, mov64, movk64, add64_immed, …)
superinc/gaps64.h       64-bit gap helpers
superinc/fp-gaps.h      VFP gap helpers
```

The register allocator (`src/armhf/RegisterAllocator.c`, MPL-2.0) maps 16 M68k logical regs onto an 8-entry LRU pool of ARM physical regs. Host register numbers are still A32 ints (0–15). The `INSN_TO_LE()` macro stores every instruction word in little-endian byte order regardless of host endianness — the same as the `emit_load_be32()`/emitter requirement in `jit_abi.md` rule 3.

**Licence of the reusable stack.** Each file in `superinc/`, `shims/`, `emit/` carries either MPL-2.0 or MIT in its header. The GPL-3.0 files (ZZ9000, uaesnd, `a3d_be_soft.c`) are entirely in `src/de10nano/` and are unrelated to the encoder stack. The encoder stack files are MPL-2.0-or-MIT, compatible with linking into GPL-2.0 PearPC code (MPL-2.0 secondary licence for GPL files).

---

## 2. Feasibility of applying the Emu68-A964 approach to PearPC jitc_aarch64

The question is: can we keep PearPC's translator functions (`ppc_alu.cc`, `ppc_mmu.cc`, `ppc_dec.cc`) unchanged and just replace the encoder layer, as Emu68-A964 replaces its encoder layer?

**Answer: not directly.** Three blocking differences:

### 2a. Calling convention mismatch

Emu68's translators call **global functions** with the stream pointer as the first argument:

```c
*(*ptr)++ = add_immed(rD, rA, val);   // global static inline, stream-based
```

PearPC's translators call **C++ methods** on the JITC object:

```cpp
jitc.asmADDw(rD, rA, val);           // method on JITC, implicit emit
jitc.asmCSELw(rD, rN, rM, cond);     // A64-only: no equivalent emit call
jitc.asmCSINcw(rD, rN, rM, cond);
```

Include-path substitution can redirect `#include "A64.h"` to an ARMv7 file, but it cannot redirect method calls on the JITC object. The emitter layer is not separated into a replaceable header; it is baked into the JITC class definition.

### 2b. Register count mismatch

The PearPC allocator tracks 24 allocatable A64 regs (X0–X15, X21–X28). `JITC::clientReg[]` is indexed by `PPC_CPU_State` offset and stores A64 reg numbers 0–30. These values flow into `jitc.asmXXX()` calls.

If we mapped A64 reg numbers to A32 reg numbers at the method boundary (e.g., X4→r4, X21→r4, … with 24-to-11 collisions), the allocator would immediately create aliasing bugs — it assumes each `NativeReg` value is a distinct physical register. The allocator must be rethought alongside the encoder, not patched separately.

### 2c. A64-only operations embedded in translators

The translator functions already call several methods with no A32 equivalent:
- `asmCSELw` / `asmCSINCw` (conditional select) → A32 needs `IT` block (Thumb) or `MOVcc` sequence
- `asmCBZw` / `asmCBNZw` (compare-and-branch) → A32 `CMP + B.cond`
- `asmLDR_D_cpu` / `asmSTR_D_cpu` (64-bit FP) → A32 `VLDR/VSTR`
- `asmUMULL` with widening multiply → A32 has `UMULL Rdhi, Rdlo, Rn, Rm` (different signature)

Fixing these inside shim headers without touching the JITC class declaration is not straightforward.

---

## 3. What can be reused from each

### From PearPC jitc_aarch64 (GPL-2.0, same repo — not a licence issue):

| Component | Reuse | Notes |
|---|---|---|
| `jitc.cc` | High (~80%) | Translation cache, `ClientPage`, fragment management, `jitcFlushIcache` → replace with `platform_sync_icache`. W^X handling dropped (not needed on Linux process or bare-metal). |
| `jitc.h` JITC struct | Medium | Keep LRU allocator structure, change `NativeReg` to 16 entries (r0–r15). Keep `ClientPage`, fragment, liveness fields. |
| `jitc_debug.cc` | High (~90%) | Lock-step validator logic stays; only the register dump loop and state comparison need A32 register names. |
| `ppc_alu.cc` | Medium (~60%) | ALU translator logic stays; call sites change to new `jitc.asmXXX()` method names; A64-only patterns (CSEL, etc.) are rewritten using A32 sequences. |
| `ppc_mmu.cc`, `ppc_dec.cc`, `ppc_cpu.cc` | Medium | Same as ppc_alu.cc. |
| `ppc_fpu.cc`, `ppc_vec.cc` | Low (J3 work) | Not needed for J1; will be ported in J3. |

### From Emu68-A964 (MPL-2.0 / MIT, attributable per file):

| File | Reuse | Licence |
|---|---|---|
| `superinc/ARM.h` | **Foundation for our `armv7asm.h`**: `INSN_TO_LE`, condition codes, all A32 `static inline` encoders (add, sub, and, orr, ldr, str, bfi, ubfx, lsl, asr, mov, movw, movt, rev, rev16, mul, umull, vldr, vstr, …) | MPL-2.0 |
| `shims/gen/*.h`, `emit/gen/*.h` | Reference for multi-instruction sequences (CSEL → conditional MOVs, CBNZ → CMP+Bcc, bfxil, etc.) | MPL-2.0 / MIT |
| `superinc/gaps.h`, `gaps64.h` | Reference for A64→A32 mapping decisions | MIT |
| `src/armhf/RegisterAllocator.c` | Reference for LRU pool with 8 regs — not copied (our allocator stays in the C++ JITC class) | MPL-2.0 |
| `src/de10nano/start_de10nano.c` | Phase 1b already handled start-up; reference only for L2 way-lock (J5) | MPL-2.0 |

GPL-3.0 files (`src/de10nano/zz9000/`, `src/de10nano/uaesnd/`, `a3d_be_soft.c`) are **excluded**.

---

## 4. Chosen approach

**Write a fresh A32 emitter for PearPC, structurally modelled on jitc_aarch64, using ARM.h as the encoder base.**

The core observation: Emu68-A964's approach ("implement the A64 encoder interface in A32") and "rewrite the PearPC emitter layer for A32" converge on the same result. The difference is implementation style. For PearPC's class-method emitter, the cleaner path is to change the emitter in place rather than via include substitution.

### 4a. File changes in the patch series (`sw/g3cpu/patches/jit/`)

**Patch 0100** — `cpu_jitc_armv7/` skeleton:

```
sw/g3cpu/pearpc/src/cpu/cpu_jitc_armv7/
  armv7asm.h      A32 encoder: INSN_TO_LE + all static-inline encoders (basis: Emu68-A964 ARM.h, MPL-2.0 attributed)
  armv7asm.cc     Encode helpers that need runtime decisions (imm12 search, etc.)
  jitc_types.h    NativeReg (r0–r15), NativeVectorReg (d0–d31); A32Cond enum
  jitc.h          JITC struct: NativeReg r0..r15; 11 allocatable regs (r0–r9, r12); methods renamed asmADDw etc.
  jitc.cc         Translation cache (from aarch64 jitc.cc, W^X dropped, jitcFlushIcache → platform_sync_icache)
  jitc_debug.cc   Lock-step validator (from aarch64 jitc_debug.cc, register names adapted)
  jitc_mmu.S      Dispatcher entry/exit stub (new, A32 ABI: saves r4–r11, sets up r10/r11, calls into jitc)
  ppc_cpu.cc      Dispatcher, IRQ/DEC poll (ported from aarch64)
  ppc_alu.cc      Integer ALU/logic/rotate, CR ops (ported; A64-only patterns rewritten)
  ppc_dec.cc      Branches, privilege checks (ported)
  ppc_exc.cc      Exception raise (ported)
  ppc_mmu.cc      Stubs for J1 (full TLB inline sequences in J2)
  ppc_opc.cc      Dispatch table: routes to translator or jit_interp fallback
  Makefile.am
```

**Patches 0101–0109**: individual translator groups (ALU, branches, CR, fallback), test ELF pass-through, lock-step harness.

### 4b. Register allocation for J1

| ARM reg | Role | Notes |
|---|---|---|
| r0–r3 | scratch / AAPCS args | Per `jit_abi.md` §1 |
| r4–r9 | block-local PPC GPR cache | 6 callee-saved regs; write-back at block exit and before helper calls |
| r10 | soft-TLB base | callee-saved, pinned per jit_abi.md |
| r11 | &gCPU | callee-saved, pinned per jit_abi.md |
| r12 (ip) | scratch / veneer | clobbered by long-range branches |
| r14 (lr) | link for helper calls | |
| d0–d7 | FP scratch | (J3) |
| d8–d15 | FPR block-local cache | (J3) |

Allocatable pool for J1: **r0–r9, r12** (11 slots). The 6 callee-saved regs r4–r9 are strongly preferred for caching hot GPRs (they survive helper calls without spill, per AAPCS).

The LRU allocator retains PearPC's design: `nativeReg[16]` and `clientReg[sizeof(PPC_CPU_State)]`, with LRU ordering on the 11 allocatable slots. Callee-saved regs are preferred at allocation time (sorted first in the LRU chain at block entry). PPC has 32 GPRs; with 6 cached at a time, most blocks need spills only for the remaining 26, which the allocator handles via `LDRw_cpu` / `STRw_cpu` on a cache miss.

### 4c. A64 → A32 mapping decisions for J1 operations

| A64 pattern in translator | A32 implementation |
|---|---|
| `csel Wd, Wn, Wm, cond` | `MOVcc Wd, Wn; MOVnc Wd, Wm` (conditional MOVs, 2 instr) |
| `csinc Wd, Wn, Wm, cond` | `MOVcc Wd, Wn; ADD{nc} Wd, Wm, #1` (2–3 instr) |
| `cset Wd, cond` | `MOVcc Wd, #1; MOVnc Wd, #0` (2 instr) |
| `cbz Wt, label` | `CMP Wt, #0; BEQ label` (2 instr) |
| `cbnz Wt, label` | `CMP Wt, #0; BNE label` (2 instr) |
| `umull Xd, Wn, Wm` | `UMULL r{dlo}, r{dhi}, Wn, Wm` — split to two host regs or spill high half to `gCPU` |
| `ubfx Wd, Wn, lsb, width` | `UBFX Wd, Wn, lsb, width` — identical in A32 |
| `bfi Wd, Wn, lsb, width` | `BFI Wd, Wn, lsb, width` — identical in A32 |
| `lslv Wd, Wn, Wm` | `LSL Wd, Wn, Wm` — A32 variable shift |
| `clz Wd, Wn` | `CLZ Wd, Wn` — identical in A32 |
| `rev Wd, Wn` | `REV Wd, Wn` — identical in A32 |
| `rev16 Wd, Wn` | `REV16 Wd, Wn` — identical in A32 |
| `asmMOV(Wd, imm32)` | `MOVW + MOVT` sequence (ARM.h `movw_immed_u16` / `movt_immed_u16`) |

For the conditional instructions (csel/csinc/cset), the A32 `IT` Thumb instruction block is not available in A32 mode; we use predicated data processing instead (`MOVCC`, `ADDNE`, etc.). These are encoded by `INSN_TO_LE(0x01a0_0000 | (cc<<28) | …)` — same bit-field pattern, just with the condition codes from `ARM.h`.

### 4d. INSN_TO_LE and BE8

Emu68-A964's `ARM.h` stores every instruction word through `INSN_TO_LE()`, which byte-swaps the encoded word when compiling on a big-endian host. This is exactly the behaviour jit_abi.md rule 3 requires: "instruction words stay LE in BE8". We adopt this macro unchanged. On the LE Linux build `INSN_TO_LE` is a no-op; on the BE8 firmware build it swaps bytes so the opcode sits in memory as the CPU's instruction fetch will see it. Data loads/stores go through `emit_load_be32()`/`emit_store_be32()` macros as specified in jit_abi.md.

### 4e. Lock-step validator adaptation

`jitc_debug.cc` already works at the `gCPU` struct level (compares `gpr[0..31]`, `cr`, `xer`, `msr`, `npc`, `pc`). Its only A64-specific part is the host register dump printed on divergence. We replace that with an A32 register dump (r0–r15, plus the JITC's cached-reg table). The replay mechanism (`gIOReadReplay`) is unchanged.

### 4f. platform_sync_icache

The A64 `jitc.cc` calls `__builtin___clear_cache` (A64 AArch64 barrier). We replace every call with `platform_sync_icache(addr, len)` from `jit_abi.md`/phase1b_plan.md §7:
- Linux build: wraps `__clear_cache` via the `cacheflush` syscall (Phase 0 baseline: 3.1 µs/KB + 2.4 µs/call).
- Bare-metal: `DCCMVAU` / `ICIMVAU` range, `DSB ISH`, `ISB` — no syscall.

Calls are batched per translation group (emit many instructions, one `platform_sync_icache` at the end), as in Phase 0 findings.

---

## 5. What we do NOT take from Emu68-A964

| Item | Reason |
|---|---|
| A64-on-A32 shim stack (`superinc/A64.h`, include substitution) | Not applicable: PearPC uses method calls on JITC, not stream-pointer functions |
| Emu68's register allocator (`RegisterAllocator.c`) | We keep PearPC's C++ JITC class allocator; the Emu68 C allocator has 8-reg pool tuned for M68k 16 regs |
| Emu68's translator functions (`src/M68k_*.c`) | Different guest ISA (68k vs PPC); no reuse |
| `src/de10nano/` platform code | Phase 1b already delivers this; Emu68's version targets BigMig, not MacG3 |
| Any GPL-3.0 file | Excluded by licence constraint |

---

## 6. J1 implementation plan

Each entry maps to one patch in `sw/g3cpu/patches/jit/`.

| Patch | Content | Exit check |
|---|---|---|
| 0100 | `cpu_jitc_armv7/` skeleton: `armv7asm.h/cc`, `jitc_types.h`, `jitc.h` stub, `Makefile.am`; Linux build compiles with 0 translator code emitted (all ops fall to interpreter) | Linux 11/11 |
| 0101 | `jitc.cc`: translation cache, dispatch loop, `jitcEnter`/exit stubs, `platform_sync_icache`, batch clear-cache | Linux 11/11 |
| 0102 | `jitc_mmu.S`: entry stub — saves r4–r11, sets r11=&gCPU, r10=tlb_base[ctx], calls dispatch C function, exit stub restores | Linux 11/11 |
| 0103 | `jitc_debug.cc`: lock-step validator with A32 register dump; `JitcDebug::enable/disable` | Linux 11/11; lock-step passes on `test_add.elf` |
| 0104 | `ppc_alu.cc`: ADD/SUB/AND/OR/XOR/NOR/NEG immediates and register forms, `addi/addis`, `ori/oris`, `xori/xoris`, `andi./andis.` | Linux 11/11; lock-step clean |
| 0105 | `ppc_alu.cc`: `rlwinm/rlwnm/rlwimi`, `slw/srw/sraw/srawi`, `cntlzw` | Linux 11/11; lock-step clean |
| 0106 | `ppc_alu.cc`: `mulhw/mulhwu/mullw/divw/divwu`; CR0 update path | Linux 11/11 |
| 0107 | `ppc_alu.cc`: CR logical ops (`crand/cror/crxor/crnor/crandc/crorc/creqv`), `mcrf`, `mcrxr` | Linux 11/11 |
| 0108 | `ppc_dec.cc`: `b/bl/bc/bclr/bcctr`, block linking, `mtctr/mflr/mtlr` | Linux 11/11; lock-step clean on branch-heavy ELFs |
| 0109 | `ppc_opc.cc`: interpreter fallback `jit_interp` for all other opcodes; `ppc_mmu.cc` load/store stubs (slow-path only) | Linux 11/11; `test_bench.elf` runs under JIT (slow, all loads/stores via helper) |

After 0109, J1 exit criterion met: test ELFs pass under the JIT on Linux LE; lock-step validator runs clean over 10⁹ instructions.

---

## 7. Risks and mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| A32 imm12 encoding misses a constant → UNDEF trap in INSN_TO_LE | Instant crash | Add static assertions and runtime checks in `armv7asm.cc`; use MOVW+MOVT fallback for asmMOV |
| CSEL expansion (2 predicated MOVs) mis-emits on flags-not-set case | Silent wrong value | Lock-step catches it; unit test each CSEL use in `ppc_alu.cc` |
| `UMULL` double-register result spills to `gCPU` → ABI mismatch | Wrong multiply result | Test all multiply ELFs in lock-step; keep interpreter fallback for `mulhw` until verified |
| Callee-save spill list at helper calls: r4–r9 in JITC but not reflected in C helper prologue | Corrupt register cache | AAPCS C helpers preserve r4–r11 for free; assertion: check that `jit_interp` does not read r4–r9 without a prior spill |
| `INSN_TO_LE` wrong on BE8 → code not fetched correctly | All instructions fault | BE8 test with `run-tests` as soon as 0100 builds; `firmware-be8` CI target from patch 0101 |
| Translation cache on bare-metal overlaps with Phase 1b carve-out | Corruption | Carve-out map has 16 MB at `0x26000000` for the JIT; asserted in `jitc.cc` init |

---

## 8. Summary

**Chosen approach:** Fresh A32 emitter at the JITC method layer (not via include substitution), keeping PearPC's translator structure and translation-cache design.

**Reuse from Emu68-A964:** `ARM.h` encoder base and sequence references (MPL-2.0/MIT, attributed per file); `INSN_TO_LE` macro for BE8 correctness.

**Reuse from PearPC jitc_aarch64:** Translation cache (jitc.cc), lock-step validator (jitc_debug.cc), translator logic (ppc_alu.cc, ppc_dec.cc, ppc_cpu.cc) — ported per-opcode with A64-only patterns rewritten as 2–3 A32 instructions.

**Why not Emu68-A964's include-substitution approach:** PearPC's translator uses C++ method calls on the JITC object, not stream-pointer global functions; include substitution cannot redirect method calls. The register count difference (24 A64 → 11 A32) requires allocator rethinking regardless, making the include-layer trick non-applicable.

**Why not start fresh from scratch:** PearPC jitc_aarch64 already has correct PPC semantics across 15 kLoC of translator code and a proven lock-step framework. Porting per-opcode against the A64 version as a reference is faster and less error-prone than writing from first principles.

**Licence provenance:**
- All `cpu_jitc_armv7/` code: GPL-2.0 (PearPC project lineage, same as `cpu_jitc_aarch64/`).
- Files adapted from Emu68-A964 `ARM.h`: MPL-2.0, `Copyright © 2019 Michal Schulz / 2026 Ruben Aparicio`. Per-file copyright notice retained.
- No GPL-3.0 material included.

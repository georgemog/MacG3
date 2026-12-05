# JIT ABI — contract between the CPU cores, the bus and the platform

Status: **Phase 1 proposal, binding for Track C (J1+)**. Defined before any JIT code exists, so that the
interpreter, the ARMv7 JIT (`cpu_jitc_armv7`), the `BusBackend` and both run configurations (Linux process for
dev/test, bare-metal core #1 for the product; `PLAN.md` §3) share one model. Numbers in brackets refer to
`docs/baseline.md` measurements.

Ground rules:

1. **No syscalls on any hot path.** Guest loads and stores, block dispatch, IRQ and timer polls are plain memory
   accesses. Syscalls are allowed only in platform code (start-up, `__clear_cache` batches on Linux).
2. **No `mmap`, `/dev/mem` or files in the CPU core or the JIT.** RAM, ROM, the IRQ word and the timer come from the
   `BusBackend` and the platform layer as pointers.
3. **Host byte order is a build parameter.** Guest RAM is always big-endian in memory. LE host: `LDR`+`REV`. BE8 host
   (Phase 1b candidate): plain `LDR`. Write every emitter path through one `emit_load_be32()`-style helper so the
   choice is made in one place.
4. **The interpreter is the reference.** Any instruction may be executed by calling its interpreter handler
   (fallback), and lock-step compares JIT and interpreter state after every block.

---

## 1. Register assignment (A32, AAPCS-compatible)

| ARM reg | Role in generated code | AAPCS class | Notes |
|---|---|---|---|
| `r0–r3` | scratch, helper args/results | caller-saved | |
| `r4–r9` | block-local cache of hot PPC GPRs | callee-saved | **survive helper calls**; written back at block exit, before interpreter fallback and before helpers that read or modify guest GPRs |
| `r10` | **soft-TLB base** for the current translation context (§3) | callee-saved | reloaded whenever MSR[IR/DR/PR] changes |
| `r11` | **`&gCPU`** (`PPC_CPU_State`) | callee-saved | all guest state addressed `[r11, #off]` |
| `r12` (ip) | scratch, veneer | caller-saved | clobbered by long branches |
| `r13` (sp) | host stack, 8-byte aligned at every helper call | | JIT frame set up by the dispatcher entry stub |
| `r14` (lr) | link for helper calls | | |
| `d0–d7` | FP scratch / args | caller-saved | |
| `d8–d15` | block-local cache of hot PPC FPRs | callee-saved | same write-back rule as `r4–r9` |
| `d16–d31` | FP scratch (VFPv3-D32) | caller-saved | |
| NZCV | CR field compare fusion / XER[CA] while live | | never live across a helper call |

Because `r4–r11` and `d8–d15` are AAPCS callee-saved, **every C helper preserves the pinned registers and the
register cache for free**. That is the main reason for this assignment.

`gCPU` offsets: generated at build time (`jitc_offsets.h` from `offsetof(PPC_CPU_State, …)` plus `static_assert`s).
They are never hand-coded: AAPCS aligns `uint64` to 8 bytes, so the layout differs from x86-32. Phase 1 kept the
struct layout unchanged and put the 750's implementation SPRs into `gCPU.hid[]` (`SPR750_*` in `ppc_cpu.h`).
All offsets used by loads must fit the 12-bit immediate (< 4096), and the struct is ~1.2 KB before `vr[]`. JIT-only
state (below) goes in a separate `JitState` block reached via `[r11, #-…]` or a second pinned base if needed. Do not
grow `gCPU`.

## 2. Guest state the JIT owns (`JitState`, next to `gCPU`)

| Field | Type | Purpose |
|---|---|---|
| `tlb_base[16]` | `TlbEntry *` | per translation context (§3); `r10 = tlb_base[ctx]` |
| `ctx` | `uint32` | current context index = MSR[IR,DR,PR,FP] packed (§5) |
| `irq_word` | `volatile uint32 *` | `== gBusIrqWord` (§6) |
| `irq_seen` | `uint32` | last level acted on (level-sensitive INT, §6) |
| `dec_deadline` | `uint64` | host timer value at which DEC underflows (§7) |
| `tb_base` | `uint64` | guest TB = (host_timer − tb_base) / ratio |
| `exit_reason` | `uint32` | set by helpers that end the block (exception, MSR change, SMC) |

## 3. Soft-TLB

One direct-mapped table per translation context. **1024 entries × 16 bytes = 16 KB**, so it fits the 32 KB L1D,
indexed by **EA bits 21:12** (low 10 bits of the page number):

```c
struct TlbEntry {          // 16 bytes, naturally aligned
    uint32 tag_r;          // EA page | flags, for loads
    uint32 tag_w;          // EA page | flags, for stores
    uint32 tag_x;          // EA page | flags, for instruction fetch (block lookup)
    int32  addend;         // host_ptr = ea + addend  (RAM or ROM only)
};
```

**Tag format** (low 12 bits of a page-aligned EA are free):

| Bits | Name | Meaning |
|---|---|---|
| 31:12 | page | EA page number |
| 0 | `TLB_INVALID` | entry empty, every compare misses |
| 1 | `TLB_IO` | page maps to MMIO or is guarded. **Never set in practice**: IO pages are not inserted at all, so the access always misses into the helper that calls `bus_read/bus_write` |
| 2 | `TLB_CODE` | (in `tag_w` only) the physical page has translated code: the store misses into the helper, which invalidates that page's translations, then stores (SMC) |
| 3 | `TLB_ROM` | (in `tag_w` only) the page is ROM: the store misses into the helper → `bus_write` (flash cycle / ignored) |
| 11:4 | reserved | 0 |

Separate R/W/X tags express PPC page protection (PP bits, BAT Vs/Vp, WIMG) without a permission check in the fast
path. A read-only page has a valid `tag_r` and `tag_w = TLB_INVALID`. The fast path compares the EA, masked down to
the page plus the alignment bits of the access, against the tag. So **misaligned accesses and flagged pages fall
out of the same single compare** into the slow path.

**Inline sequence** (`lwz rD, d(rA)`, LE host, rA cached in r4, result to r5): ~10 instructions, ≈ 7–9 cycles L1-hit [§4 byte swap]:

```asm
    add     r0, r4, #d              @ EA
    ubfx    r1, r0, #12, #10        @ index
    add     r1, r10, r1, lsl #4     @ &tlb[index]
    ldr     r2, [r1]                @ tag_r
    bic     r3, r0, #0xff0          @ keep page | low 4 bits
    bic     r3, r3, #0x00c          @ keep page | (EA & 3) -> misaligned word never matches
    cmp     r3, r2
    bne     slow_lwz_N              @ out-of-line: spill, call helper, rejoin
    ldr     r2, [r1, #12]           @ addend
    ldr     r5, [r0, r2]            @ host load
    rev     r5, r5                  @ omitted on BE8 host
```

Byte loads mask nothing below the page. Halfword loads keep bit 0. Doubleword FP loads keep bits 2:0.

**Since jit/0227 (`docs/jit_j5.md` §26) the tags are page numbers**, not page | flags: `JITC_TLB_TAG(ea) = ea >> 12`,
an empty or flagged entry is `JITC_TLB_INVALID = 0xffffffff` (no EA page can match it). `tag_x` keeps the EA page |
flags form, read only by `jitcLsFast` / `jitcLsStore_asm`, with its own invalid value `JITC_TLBX_INVALID = 0xff0`. The entry layout is `{tag_r, tag_w, addend, tag_x}` (addend at +8). The probe is one compare:

```asm
    ubfx    r1, r0, #12, #10        @ index
    add     r1, r10, r1, lsl #4     @ &tlb[index]
    ldr     r2, [r1]                @ tag_r (tag_w at +4)
    add     r3, r0, #size-1         @ only when the access may cross a page
    teq     r2, r3, lsr #12         @ (or r0, lsr #12) page of the access's last byte
    bne     slow                    @ out of line (jit/0210)
    ldr     r2, [r1, #8]            @ addend
    ldr     r5, [r0, r2]            @ host access
```

An access that crosses the page never matches: its index comes from the first byte, its tag compare from the last.
`gen_tlb_lookup` (dcbz, lmw/stmw, FP) keeps an explicit `tsteq r0, #size-1` alignment check for 2–8-byte
accesses. C code compares `JITC_TLB_TAG(ea)` (`jitcTlbHost*`, `jitcLwarx/Stwcx`, `jitcIcbiEA`, fills).

**Fill and flush:**
- Fill: only in `jit_mmu_walk()` (§4), and only for RAM (`pa < gMemorySize`) and ROM (`pa − gBusRomPA <
  gBusRomSize`). `addend = (host_base + pa_page) − ea_page`. The interpreter's PA→host rule
  (`ppc_direct_physical_memory_handle`) is the single source of truth.
- Flush everything (all contexts with translation on): `tlbia`, `mtsdr1`, any BAT write, `mtsr/mtsrin`, `tlbsync`.
  Real-mode contexts (IR=DR=0) map EA = PA and never need flushing for those.
- Flush one EA page (all contexts): `tlbie`.
- Never flushed by: `mtmsr`, `rfi` or exceptions. Those only switch `r10` (§5).
- `dcbz` takes the slow path unless both tags match (it is a 32-byte store).

## 4. C helpers (slow paths)

All are plain AAPCS C functions, called with `bl` and an 8-byte-aligned stack. They may read `gCPU` but must not
assume cached GPRs (`r4–r9`) are written back, unless the table says the JIT spills first.

| Helper | Signature | Spill first? | Semantics |
|---|---|---|---|
| `jit_mmu_walk` | `int jit_mmu_walk(uint32 ea, uint32 access /*R,W,X*/, uint32 pc)` | no | BAT, then hashed page table walk (interpreter's `ppc_effective_to_physical`). On success fills `tlb[ctx][idx]` and returns 0. On fault sets SRR0=`pc`, DAR/DSISR (or ISI), queues the exception and returns `PPC_MMU_EXC` → caller exits the block (§8). |
| `jit_load{8,16,32}` | `uint64 jit_load32(uint32 ea, uint32 pc)` | no | Value in `r0`, status in `r1` (AAPCS returns `uint64` in `r0:r1`). Handles miss → walk → RAM/ROM, MMIO → `bus_read()`, misaligned. `r1≠0` → exception queued, exit block. |
| `jit_load64` | `uint32 jit_load64(uint32 ea, uint32 pc, uint64 *out)` | no | FP doubleword; returns status. |
| `jit_store{8,16,32,64}` | `uint32 jit_store32(uint32 ea, uint32 val, uint32 pc)` | no | MMIO → `bus_write()`; `TLB_CODE` → invalidate translations for the PA page, set `exit_reason = SMC` when the current block's page is hit; ROM → `bus_write()`. Returns status. |
| `jit_store_burst` | `uint32 jit_store_burst(uint32 ea, uint32 len, uint32 pc)` | yes (`stmw`/`stswi`) | multi-word stores to MMIO pages → `bus_write_burst()` (Rage Pro aperture). |
| `bus_read` / `bus_write` | `int bus_read(uint32 pa, uint64 &data, int size)` (C++) | — | **not called from generated code directly**; only through the `jit_load/store` helpers, which own the PA, size and value convention (PPC significance, `io/bus/bus.h`). |
| `jit_raise_exception` | `void jit_raise_exception(uint32 type, uint32 flags, uint32 a, uint32 pc)` | yes | program/FP-unavailable/sc/trap: calls `ppc_exception()`, sets `exit_reason`; caller branches to the exit stub. |
| `jit_interp` | `void jit_interp(uint32 opc, uint32 pc)` | **yes, reload after** | runs the interpreter handler for one instruction (fallback for untranslated opcodes). Sets `exit_reason` if it changed control flow, MSR, or raised an exception. |
| `jit_msr_changed` | `void jit_msr_changed(void)` | yes | after `mtmsr`/`rfi`: recompute `ctx`, `r10`, check pending IRQ/DEC. Always ends the block. |
| `jit_irq` | `void jit_irq(void)` | yes | called from the poll stub (§6): raises or cancels the external exception from `*irq_word`, delivers it if MSR[EE]. |

Status codes: 0 = OK, `PPC_MMU_EXC` = guest exception queued (state already written to `gCPU`), `PPC_MMU_FATAL` =
emulator bug → dispatcher aborts with a crash dump.

**Exception path and lazy spill:** a helper that faults has written only exception state (`srr0/srr1/dar/dsisr/
msr/npc`), never GPRs. The out-of-line slow stub therefore returns to an exit stub that writes the dirty cached
registers back, then jumps to the dispatcher, which continues at `npc`. Precise exceptions need only the faulting
`pc`, which the generated code passes as a constant.

## 5. Translation context (MSR[IR/DR/PR])

```
ctx = (MSR.IR << 3) | (MSR.DR << 2) | (MSR.PR << 1) | MSR.FP        // 16 contexts
```

- Data accesses use the soft-TLB `tlb_base[ctx]`. Its tags depend on DR and PR (protection), so contexts that
  differ only in IR or FP share one table: `tlb_base[]` holds 4 distinct tables (DR × PR), 64 KB in total, of which
  only the active 16 KB is hot.
- Translated blocks are keyed by **(code physical page, ctx)**. Generated code may assume all four bits are constant:
  IR/PR for the fetch mapping and privilege checks (privileged instructions in a PR=1 block compile to a
  `jit_raise_exception` call), FP to elide the FP-unavailable check. The block lookup goes EA →
  (`tag_x` of the code TLB) → PA → hash(PA page, ctx) → host code.
- Anything that changes those bits (`mtmsr`, `rfi`, `sc`, every exception) ends the block, calls `jit_msr_changed`
  and re-dispatches. Cross-block direct links only connect blocks with the same `ctx`.
- MSR[EE] is **not** part of the key. It is tested at poll points (§6). MSR[SE/BE] (trace) disables the JIT
  (interpreter only), as does lock-step mode for a single step.

## 6. IRQ poll word

- The `BusBackend` exports `volatile uint32 *irq_word`: non-zero = external interrupt line asserted, level-sensitive
  (Heathrow PIC output). Backends never call into the CPU. `pearpc_legacy` writes the word from the PIC model,
  `mister` points it at a word the FPGA IRQ mirror writes through the ACP (coherent, so it is a cached load), and
  `verilator` updates it when the model steps.
- **Poll points:** every block exit to the dispatcher, every backward direct branch (loops), and after `mtmsr`/`rfi`
  that sets EE. Inline poll (≈ 4 instructions, one L1-hot load):

```asm
    ldr     r0, [r11, #JS_irq_word]   @ pointer
    ldr     r1, [r11, #JS_irq_seen]
    ldr     r0, [r0]
    cmp     r0, r1
    blne    irq_stub_N                @ spill, bl jit_irq, reload/exit
```

- Level semantics (as implemented in the Phase 1 interpreter): a change of `*irq_word` raises or cancels the ext
  exception; `irq_seen` is reset to 0 when the interrupt is taken, so a line still asserted after `rfi` interrupts
  again.
- Proposed `mister` layout: a 4 KB control page right after the ROM copy in the guest RAM carve-out. Word 0 =
  `{change_count[31:16], 0[15:2], nmi[1], int[0]}`, written by the FPGA. Main_MiSTer ⇄ g3cpu mailbox pages are
  separate, uncached and **little-endian** (Main's byte order).

## 7. Timebase and decrementer

- **Product / real-time mode:** guest TB/DEC come from the Cortex-A9 **global timer** (SCU private peripheral,
  64-bit up-counter at PERIPHBASE + 0x200; PERIPHBASE = 0xFFFEC000 on Cyclone V). It is clocked at PERIPHCLK =
  CPU clock / 4 = 200 MHz at 800 MHz. The Beige G3 bus is 66.8 MHz, so TB = bus/4 ≈ 16.7 MHz. g3cpu uses
  **TB = global timer / 12 = 16.667 MHz** (a 66.67 MHz bus, 0.25 % from the real board). The Old World ROM
  calibrates against the VIA timer, which runs in real time in the FPGA, so TB only has to be steady and close.
  (The earlier B&W G3 target, 100 MHz bus, would have been a /8 shift.) **Measured on the board (2026-11-11):** enabled by Linux (control = 1), 199.996 MHz, 34 ns (≈ 27 cycles)
  per 32-bit read from a Linux process through `/dev/mem` (`sw/g3cpu/bench/gtprobe.c`). It is a plain memory load bare-metal. In the Linux build it is read through a device mapping of the SCU
  page (or `clock_gettime(CLOCK_MONOTONIC_RAW)` as fallback). The A9 has no `CNTVCT`.
  - `mftb`: `(gt − tb_base) / 12` in a C helper (`mftb` is rare; 64-bit divide by a constant compiles to a
    multiply). `mttbl/mttbu` adjust `tb_base`.
  - `mtdec v`: `dec_deadline = gt_now + (v + 1) * 12`. `mfdec`: `(dec_deadline − gt_now) / 12` (helper).
  - The ratio is a build constant (`GT_PER_TB`), so another bus speed is a one-line change.
  - **Implemented in the interpreter** (patch 0011, `timebase = host`, default in the rom flavour): DEC expiry
    checked every 256 instructions in the periodic block; the per-instruction `pdec` path is parked. Platform
    hooks `bus_platform_gt_init/read`. Verified on the board with `tools/mk_tb_rom.py` (§4c of `docs/phase1.md`).
  - DEC poll at the same points as the IRQ poll: one 64-bit compare of `gt_now` against `dec_deadline`.
    Reading the global timer is the only part of the poll that touches a device page. Do it only at
    backward branches and dispatcher exits, never per block.
- **Deterministic mode** (lock-step, Verilator co-sim, regression): TB advances per retired guest instruction,
  as the Phase 1 interpreter does today (`ptb++` per instruction, TB = ptb / 10). The JIT adds the block's
  instruction count to `ptb` at block exit. Selected by config `timebase = icount | host`. Lock-step always uses
  `icount`.
- PVR `0x00080202`, HID1 PLL_CFG = 3× (200 MHz core at a 66.67 MHz bus; set `cpu_hid1` for 3.5×/4×/4.5× = 233/266/300 MHz) are what the ROM sees; nothing relies on
  them matching host speed.

## 8. Dispatcher and block exit

- Entry: `jit_enter(&gCPU)` sets up a frame, `r11 = &gCPU`, `r10 = tlb_base[ctx]`, looks up `(PA(pc), ctx)` and
  jumps. Exit stubs write back dirty registers, store `pc`, and return to the dispatcher loop, which handles
  `exit_reason` (exception delivery, MSR change, SMC invalidation, stop request) and polls IRQ/DEC.
- Direct links: patched `B` between blocks of the same `ctx` [≈ 11 vs 28 cycles per block, baseline finding 6].
  Indirect `bclr`/`bcctr` go through an inline hash on (EA, ctx) before falling back to the dispatcher.
- Code buffer: one RWX anonymous mapping (Linux) or carve-out region (bare-metal). `__clear_cache` is batched per
  translation group [≈ 2.4 µs per call + 3.1 µs/KB on Linux]. Bare-metal does the same with `DCCMVAU`/`ICIMVAU`
  plus barriers, without a syscall.

## 9. Lock-step validation

`gIOReadReplay` stays in `bus_read/bus_write` (Phase 1). The reference interpreter replays the MMIO read values the
JIT observed instead of touching devices, and skips MMIO writes. The validator compares `gCPU` (GPRs, FPRs, CR,
XER, LR, CTR, MSR, SRR0/1, pc) after every block, with timebase in `icount` mode.

## 10. What differs between the two run configurations

| | Linux process (dev/test) | Bare-metal core #1 (product) |
|---|---|---|
| RAM/ROM pointers | `bus_platform_linux.cc`: g3mem `mmap` (cacheable) or `malloc` | own page tables over the carve-out |
| Byte order | LE, `REV` | BE8 (no `REV`) or LE, decided at Phase 1b exit |
| Global timer | via SCU page mapping or `clock_gettime` | direct load |
| `__clear_cache` | `cacheflush` syscall, batched | cache maintenance instructions |
| IRQ word, soft-TLB, helpers, offsets | identical | identical |

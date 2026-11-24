# Track C J5 — faster Mac OS boot on the board (2026-11-23/24)

Goal: shorten the Mac OS boot on the real MacG3 core (bare-metal JIT on Cortex-A9 core #1). Before this work Mac OS
9.2.2 needed about 12 minutes to the Finder on MiSTer1 (JIT firmware, ~10 MIPS effective) although `test_bench` ran
at 69 MIPS. Patches `jit/0145–0156`, firmware changes in `sw/g3cpu/platform/baremetal`, tools `profdrain.c`,
`profreport.py`, `lowmem.c`.

## Results

All on MiSTer1, core `a3ab2e9a` (`p922/MacG3_cudafix.rbf`, = `_Computer/MacG3.rbf`), BE8 firmware, 128 MB guest RAM,
`--timebase host`. Time-to-Finder = seconds from `g3core run` until guest low memory shows CurApName "Finder" with
MBarHeight 20 (`tools/lowmem.c`, polled every 5 s, after having seen a non-Finder state; board script
`p922/bs/prof922.sh`).

| | before (`jit/0144`) | after (`jit/0156`) |
|---|---|---|
| `test_bench` core #1, 1,036,179,152 instr, LE / BE8 | 69.22 / 69.06 MIPS (docs/jit_real_core.md) | **105.16 / 105.70 MIPS** |
| Mac OS 9.2.2 to the Finder (USB image, SCSI 0) | 713 s (profiling build b1; product builds stall, below) | **361 s** (product build) |
| Mac OS 8.6 to the Finder, MiSTer1 (copy of MiSTer2's SD image, SCSI 0, restored before each run) | 128 s | **78 s** |
| Mac OS 8.6 to the Finder, MiSTer2 (`MacG3_hpsdisk` core, image on USB, restored before each run; `p3d/bs86/f86.sh`) | 102 s (1 of 2 runs; the other stalled, below); ~110 s in docs/jit_real_core.md | **62 s, 62 s** |
| 9.2.2 profiling builds (2 kHz sampler) | 713 s, 10.5 MIPS average | 376 s, 18.1 MIPS average |

Step by step (profiling firmware, same board and image, one run each):

| Firmware | Patches | 9.2.2 Finder | Average MIPS | Dispatches/s | Fallbacks/s | TLB flushes/s |
|---|---|---|---|---|---|---|
| b1 | jit/0144 + counters (0145) | 713 s | 10.5 | 396,000 | 968,000 | 8,560 |
| b4 | + 0146 per-context TLB, 0147 ITLB, 0148 native compares etc., ring off | 470 s | 15.7 | 266,000 | 464,000 | 1,140 |
| b7 | + 0149 branches, 0150 mtsr, 0151 J5, 0152 misaligned | 391 s | 19.8 | 209,000 | 142,000 | 631 |
| b8 | + 0153 per-page tlbie, IB 16K | 375 s | 17.7 | 136,000 | 143,000 | 418 |
| b9 | + 0154 BAT, 0155 J5 across loads/stores | 376 s | 18.1 | 136,000 | 118,000 | 364 |

**9.2.2 "before" product runs stall.** Three product-firmware runs of the old JIT (`jitrom_b1.bin` twice, the kit's
`p922/g3cpu_fw_jitrom_be8.bin` once) on the current USB image all stopped at the same disk position (DMA_CNT
`0xD707FF`/`0xD72F83`, ~550 s): MMIO jumps to ~1.1 M/s, no more disk requests, guest in the 68k emulator
(pc `68067f7c`), the signature of a slow-host polling stall like `debug_922_crash.md` §14. The b1 profiling build
passed the same point earlier that night (713 s). Every run with the new firmware (8 profiling, 1 product) reached the
Finder. The same old firmware also stalled once in two 8.6 runs on MiSTer2 (2,273 of 3,653 disk requests, ~80 s,
MMIO ~1.1 M/s, no more disk requests); the new firmware reached the Finder in both. Not investigated further (follow-up): it is old-firmware-only so far, but may be another timing race that a
faster CPU only hides.

About 110 s of the remaining boot are disk-bound (below): the same in every run from b4 on, whatever the CPU speed.

## 1. Profiler

- **Sampler** (`platform/baremetal/prof.cc`, `make jitprof` → `g3cpu_fw_jitromprof.bin`): core #1's private timer
  (PPI 29, banked, unused by Linux with CPU1 offline) interrupts at `--cfg 0x9c=HZ`; the IRQ handler records the
  interrupted host PC, the guest page being run with the running segment's page offset (r8) or "C code", guest r24
  (the 68k PC inside the Mac OS 68k emulator) and MSR into an uncached ring (PA `0x27FB0000`, 16383 entries). The
  profiling build maps the GIC distributor/CPU-interface pages read/write (`mmu.c`); the product firmware keeps them
  unmapped. The handler is built `-mgeneral-regs-only` (no VFP state touched).
- **Counters** (`jit/0145`, `jitc_prof.h`, only with `-DMACG3_JIT_PROF`): dispatches, translations, page
  destroys by reason, soft-TLB and IB-hash flushes and fills, interpreter fallbacks by opcode, exceptions by vector
  (and the instruction word of each program exception), MMU ops, bus accesses and the global-timer ticks inside them,
  MMIO by Heathrow 256-byte block. Published to PA `0x27FA1000` every 2^20 guest instructions; doorbell 5
  (`g3core doorbell 5`) prints a report to the log ring.
- **Linux side**: `tools/profdrain.c` (normal priority, 100 ms polls) writes `<prefix>.smp` / `<prefix>.cnt`;
  `tools/profreport.py <prefix> <fw.nm>` summarises (host functions from `nm -n -C` of the ELF, guest regions/pages,
  JIT segments, r24, time buckets, counter rates).

## 2. Where the 9.2.2 boot spent its time (before)

Profiling build of `jit/0144`, 713 s to the Finder, 1.43 M samples:

| Share of core #1 | Where |
|---|---|
| **18.8 %** | `jitcTlbFlush`: 8,560 soft-TLB + IB-hash flushes a second — every exception, `rfi` and `mtmsr` that changed MSR[IR/DR/PR] (7,600/s), plus `tlbie`/`mtsr`/BAT writes. Each flush wrote 32 KB and emptied the IB hash |
| **~25 %** | the C dispatcher, 396,000 calls/s (one per 20 guest instructions): `ppc_new_pc_common` 8.2, the code EA→PA walk `ppc_effective_to_physical` 6.4, `jitcIbFill` 3.5, `jitcNewPC` 3.4, `ppc_cpu_poll_timer` 2.5 (three strongly-ordered global-timer loads), asm 1.0, `jitcCodePA` 0.7 |
| **~9 %** | interpreter fallbacks: 968,000/s = **9.2 % of all guest instructions** ran through the interpreter |
| 2.2 % | MMIO over H2F (16,000 accesses/s; global-timer ticks inside `bus_read`/`bus_write`) |
| 0.4–1.8 % | the device-access ring (`bus_bm.cc`, on in every build) |
| 39 % | translated code |

Guest side: 60 % of the time in the 68k emulator (EA `0x68000000`–`0x680FFFFF`), 21 % at `0x00100000`–`0x001FFFFF`
(NanoKernel and its exception paths), the rest Toolbox/drivers. Not significant: SMC (249 page drops over the boot),
`icbi` (22/s), DBDMA snoop invalidations (88), cache evictions (3/s), translation (1,700 instructions/s).

Fallbacks by opcode (millions over the boot): addco(.) 149, cmpi 75, conditional bcctr 68, lwz 53, cmpli 50,
mtcrf 42, subfco(.) 34, mfspr 33 (mostly XER), stwu 25, cmpl 24, lwzx 18, cmp 17.5, stw 16, bcl 14, mtspr 13 (XER),
lwzu 11, mfcr 9.5, eieio 8.5, lhau 7.8. The compares, mfcr/mtcrf and OE=1 adds had **no native code at all** although
the comments in `ppc_dec.cc` said they had. The load/store fallbacks were mostly **misaligned** accesses: the 68k
emulator fetches 68k code (2-byte aligned) with lwz/lwzu/lwzx, and the inline soft-TLB compare kept the low address
bits.

Exceptions: 2,900/s program exceptions, all `twi` (`0x0fff0000/1/3`): the NanoKernel's emulator calls, legitimate.

`[r11]` traffic: every op loaded its GPRs from `gCPU` and stored its result back (no register allocation). Not
measured before the change; with J5 (0151/0155) the translation-time counters (`jit/0156`, 9.2.2 boot, b10) give
3.31 M GPR accesses in 27.5 M emitted instruction words: 0.96 M `[r11]` loads (29 %, cache fills included), 0.68 M
`[r11]` stores (21 %, write-backs included) and 1.67 M register moves (51 %). Without the cache every one of those
accesses is an `[r11]` load or store (12 % of the emitted words); with it 6 %.

## 3. Changes

| Patch | Change | Effect |
|---|---|---|
| jit/0145 | profiling counters (`MACG3_JIT_PROF`) | — |
| jit/0146 | one soft-TLB per data context (DR=0; DR=1/PR=0; DR=1/PR=1), one IB hash per MSR[IR]; exceptions/`rfi`/`mtmsr` switch tables (`jitcMmuContext`, the dispatcher reloads r10); only MMU updates flush, only the translated contexts; IB index `(ea ^ ea>>12)>>2` | TLB flushes 8,560 → ~1,100/s |
| jit/0147 | dispatcher code-translation cache (256 EA→PA pages per PR, flushed with the soft-TLB) | full code walks 396,000 → ~6,000/s |
| jit/0148 | native cmp/cmpi/cmpl/cmpli (any crfD), mfcr, mtcrf, mfxer/mtxer, addo/addco/subfo/subfco (+Rc), sync/eieio as no-ops | fallbacks 968,000 → 464,000/s; `test_bench` 69 → 98 MIPS |
| jit/0149 | native CR-conditional bcctr(l), bc with LK=1 | −80 M fallbacks |
| jit/0150 | `mtsr`/`mtsrin` of an unchanged value do not flush (85 % of them) | |
| jit/0151 | **J5**: block-local write-back GPR cache in r4–r7, r9 around the native integer ALU ops | |
| jit/0152 | misaligned integer loads/stores inside one page take the inline path | −60 M fallbacks |
| jit/0153 | `tlbie` drops one page (soft-TLB slot, ITLB slot, the page's 1024-slot IB group) instead of flushing; IB hash 16384 entries; `jitcMmuContext` early-out; `clobberAll` no longer clears the unused `clientReg[]`; TB/DEC reads without libgcc 64-bit division | IB conflict misses 109,000 → 46,000/s |
| jit/0154 | BAT writes of an unchanged value do not flush | |
| jit/0155 | J5 cache kept across the inline loads/stores (write-back before, reload after the slow path) | `test_bench` 94 → 105 MIPS |
| jit/0156 | translation-time `[r11]` counters (profiling build) | — |
| firmware | device-access ring off unless `--cfg 0xa0=1`; `bus_platform_gt_read` one strongly-ordered load (software-extended); `JITFLAGS=` for extra PearPC defines (`-DMACG3_JIT_NO_RC`); `--cfg 0xa4=1` IDE-empty experiment (no effect, kept off) | |

### J5 register cache (0151, 0155)

r4–r7 and r9 are callee-saved and touched by no emitter or helper, so they hold guest GPRs across helper calls. The
cache is managed at translation time per instruction, so no allocation or eviction ever ends up in a sequence an op
skips at run time:

- before a cached op (`rcOperands`/`rcLsOperands` in `ppc_dec.cc`: the native integer ALU ops and the `gen_ls`
  loads/stores), the GPRs it reads are loaded into cache registers (LRU; a dirty victim is stored first); a pure
  destination gets a register without a load (`rcFresh`; unmapped again if the op did not write it);
- inside the op, `asmLDRw_cpu`/`asmSTRw_cpu` of those GPRs become `mov`s (a skipped `mov` mirrors a skipped
  store);
- loads/stores: dirty registers are stored before the op (its interpreter slow path may raise DSI and leave), the
  slow path leaves the cache alone (`clobberAll` is a no-op inside it) and reloads what the interpreter wrote;
- every other op starts with `rcFlush()` (store dirty, forget), so `gCPU` is exact at every helper call, fallback,
  exit, dispatch and block end; the page end and block ends flush through `clobberAll()`.

J5 alone around the ALU ops (b7) cost `test_bench` 4 % (98 → 94 MIPS: the extra moves and the flush before every
load/store); keeping the cache across loads/stores (0155) gives 105 MIPS. On the 9.2.2 boot J5 shows no clear gain
beyond the run-to-run noise (b8 375 s, b9 376 s), because the boot is now dominated by the dispatcher (indirect
branches of the 68k emulator) and by disk I/O. `-DMACG3_JIT_NO_RC` builds without it.

## 4. What is left (after)

Profiling build of `jit/0155` (b9), 376 s to the Finder: translated code 74 %, C 26 %: dispatcher ~11 %
(136,000 calls/s: IB conflict misses 46,000/s and empty-slot misses 65,000/s, mostly after the page destroys of
`icbi` and flushes), `jitcTlbFlush` 4.8 % (mtsr changes, BAT changes: ~360 flushes/s, each clearing 2 × 16 KB of
soft-TLB and 128 KB of IB hash), `jitcDestroyClientPage` 1.9 % (each destroy clears both 128 KB IB tables), fallbacks
118,000/s (lha 8.5 M, lwz 5 M, lwbrx 4.9 M, mftb 3.3 M, lbz 3 M, stwcx./lwarx 2.6 M each, rfi 2.6 M, twi 2.2 M,
isync 2 M).

**Disk-bound phase.** From b4 on, every 9.2.2 run has a ~110 s stretch (e.g. 154–265 s in b9) in which the seam's
`DMA_CNT` does not move and the CPU runs at ~12 MIPS. Its length does not change with the CPU speed. The device ring
(`--cfg 0xa0=1`, dumped at 210 s) shows a steady stream of SCSI READ(10)s on target 0 (26.5 requests/s, median 24 ms
from selection to completion, ~1.2 MB/s), so the guest is reading the disk at the rate the HPS disk path
(`macg3_hpsdisk`/Main_MiSTer) serves it (`DMA_CNT` evidently counts something else). The IDE probe is not involved
(no IDE0 accesses at all; the IDE-empty experiment changed nothing). Faster disk service (larger requests, read-ahead
in Main_MiSTer, or serving the image from DDR) is the next big step for the boot time; the CPU side gains less now.

Next steps, in order of expected gain:
1. Disk service rate in the HPS path (~110 s of 376 s).
2. IB hash: make flushes cheap (generation tag instead of clearing 128 KB) and destroy-time invalidation per page
   instead of flushing both tables; a 2-way hash for the 68k emulator's dispatch.
3. Remaining fallbacks: lha/lhau misses (TLB conflicts, 3,900 conflicts/s), lwarx/stwcx., mftb, isync, rfi.
4. J5 for more ops (mfspr/mtspr LR/CTR/XER, rlwimi chains) and generators that use the cache register directly
   instead of moving through r2/r3.

## 5. Correctness

| Check | Result |
|---|---|
| `check_series.sh last` (box, final series 0145–0156) | native 11/11, test_bcl, test_div, test_smc, **J1-U 364/364**, fpu_ieee 60000/0, armhf generic + JIT link |
| `g3core run-tests` core #1 (MiSTer1), b4, b6, b7, b8, b9 | **11/11 LE, 11/11 BE8** each |
| `test_bench` core #1, b9 | PASSED, exact count 1,036,179,152, 105.16 / 105.70 MIPS |
| Linux process on MiSTer2 CPU0, b9 (0145–0155): 11 ELFs | 11/11 generic, 11/11 JIT, 11/11 JIT lock-step |
| differential set (`mk_jit_diff_set.sh`, `run_jit_diff.sh`), b9 | **60/60** (three-way, lock-step 0 mismatches) |
| bare-metal lock-step firmware (`jitromls`, final series) on the real core, ROM boot, `timebase=icount`, 600 s (`tests/boot_lockstep.sh`) | 116 M instructions, 32.4 M blocks checked (0.97 M skipped: I/O), **clean** |
| OF `ok` + `printenv` (ROM on the real core, LE/BE8), b4 and b6 | 6 s JIT, 11 s interpreter |
| 9.2.2 to the Finder, b4–b9 profiling builds, b9 product build | Finder every run, DSErrCode 0 |
| 8.6 to the Finder, b1 and b9 product builds, MiSTer1 and MiSTer2 | Finder (MBarHeight 20, DSErrCode 0); b1 stalled once on MiSTer2 |

Board kit (MiSTer1, `/media/fat/macg3/p922/bs/`): `prof922.sh TAG FW [HZ] [SECS]` (env `MGL`, `IMG`, `AFTER`,
`MID`, `G3X`), `lowmem`, `profdrain`, `c1/c1check.sh` (core1_check.sh for this board), `macg3_86.mgl` +
`macos86_scsi.img(.pristine)`, `final.sh`, runs `p2`–`p9`, `f86_*`, `f922_*`.

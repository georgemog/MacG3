# Track C J5 — faster Mac OS boot on the board (2026-11-23/24)

Goal: shorten the Mac OS boot on the real MacG3 core (bare-metal JIT on Cortex-A9 core #1). Before this work Mac OS
9.2.2 needed about 12 minutes to the Finder on MiSTer1 (JIT firmware, ~10 MIPS effective) although `test_bench` ran
at 69 MIPS. Patches `jit/0145–0156`, firmware changes in `sw/g3cpu/platform/baremetal`, tools `profdrain.c`,
`profreport.py`, `lowmem.c`.

> **Note (2026-12-09): the OS X menu bar / Dock times below may be stale screenshots.** They come from Main_MiSTer
> HDMI shots (`osx_mbdock.py`) taken by board scripts that picked `ls -t | head -1` a fixed 1–3 s after
> `echo screenshot`. A 1152×870 OS X desktop PNG takes more than 4 s to write, so such a script can pick the previous
> file, an older frame. The OS X boot-timing work (session "Take over OS X boot timing", `sw/g3cpu/tests/osxprof`) found
> exactly that in its own first 8 boots. Its real frames on the kit (core `0704cd22`, fw m3, MiSTer2) put the Finder
> menu bar at ~184 s and the Dock at ~196 s (190–202) after `0 bootr`, not ~152–157 s. The board scripts behind
> §15–§30's OS X rows are not in the repo, so which rows are affected is not known. Treat their absolute OS X times as
> unverified. The relative K-vs-candidate comparisons are only as good as the frames each one picked. The 8.6 / 9.2.2
> FINDER/FINDER2 times are unaffected: they come from guest low memory, not screenshots. `boot_timeline.sh`,
> `disk_measure.sh` and `wake_shot.sh` now wait for a new, complete PNG (`shot()`).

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

**Correction (2026-11-29, §8):** that stretch is not disk-bound. It is Mac OS's "did not shut down properly" alert
after Disk First Aid has finished, waiting ~100 s to close itself: no disk request at all (per-request sampler
`tools/dsamp.c`), screenshots show the alert with "Verification and repairs completed successfully". The ring dump
held the last 16,384 disk-register accesses, i.e. the Disk First Aid reads from before the stretch. `DMA_CNT` counts
DBDMA words (4 bytes) and is flat because nothing is read. Disk service is ~4 % of the boot.

Next steps, in order of expected gain:
1. ~~Disk service rate in the HPS path (~110 s of 376 s).~~ Not disk (correction above, §8).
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

## 6. Mac OS X 10.1 follow-up: jit/0160–0162 (2026-11-28)

Goal: shorten the Mac OS X 10.1 boot on MiSTer2 below the jit/0159 kit firmware (`43e2112c`, menu bar ~407 s,
Dock ~457 s). Board: MiSTer2, core `MacG3_osx1` (`4a24ac6a`), `macg3_puma2_osx1.mgl`, image restored from
`.pristine` before each run, `run_osx.sh` with a firmware override (kit firmware untouched). Times are from guest
start to the first screenshot with a menu bar / Dock (screenshots ~17–33 s apart; `osxtimes.py` skips gray
WindowServer and text frames), each checked by eye.

### Profile before (kit firmware 0159, `jitromprof_0159`, 460 s, `--cfg 0x9c=2000`)

8.53 G guest instructions. C dispatcher entries 128 M (IB hash hit inside them 108 M), interpreter fallbacks 426 M:
`mtmsr` 112 M, `isync` 101 M, `mfmsr` 28 M, `mftb` 23 M, `lwarx` 16 M, `stwcx.` 15 M, `lwz` 14 M; soft-TLB fills
132 M; 118 k IB flushes (each TC eviction of one page flushed the whole IB hash). xnu runs `isync` after every
`mtmsr`/`mtsr`, and each one fell back to the interpreter and then took the full C dispatcher.

### Changes

| Patch | Change |
|---|---|
| `jit/0160` | `isync` ends the block and leaves through the inline IB hash (`asmDispatchHash`) after checking `exception_pending` and the bus IRQ word (`gBusIrqWord` vs `gBusIrqSeen`), instead of interpreter + C dispatcher. `mtmsr` reloads r10 (the current soft-TLB) after its interpreter call. `ppc_opc_gen_reload_tlb` fixed (below). `rfi` stays on the interpreter: an `rfi`-via-hash variant hung 8.6/9.2.2 after `bye` (bisected; tested only with the broken reload, not retried). |
| `jit/0161` | Translation-cache eviction in batches: when the 16 MB TC is full, evict LRU client pages until 2,048 fragments (1 MB) are free, then one IB flush; the 5-page client-page limit also flushes once. |
| `jit/0162` | `ppc_opc_gen_interpret` reloads r10 after every interpreter fallback / slow path (an `mtsr`, `mtsrin` or `mtmsr` inside can switch the address-space context); the three ops drop their own reloads. |

**BE8 bug in jit/0159 found on the way.** `ppc_opc_gen_reload_tlb` emitted the raw word `0xe59aa000`
(`ldr r10,[r10]`), but `emit32` takes `INSN_TO_LE` words, so on the BE8 firmware it executed as
`adceq r9, r0, r5, ror #21`: r10 kept `&gJitcTlb` (a garbage soft-TLB base, every inline access missed and
refilled) and r9 (a J5 GPR cache register) could be clobbered. In 0159 it only ran after a changed `mtsr`, where the
J5 cache is empty, so it cost time but nothing visible. 0160's first version put it after every `isync`/`mtmsr`
(1.33 M TLB fills/s, OS X +300 s), and 0162 put it into load slow paths with a live r9 (9.2.2 FAULT after `bye`,
lock-step mismatch in gpr28). Fixed with `arm_ldr_imm`. **The kit firmware `43e2112c` still has the byte-swapped
reload** (harmless there as far as seen, but wrong).

### Two boot paths on the same image

OS X takes one of two paths on the pristine image, whatever the firmware: in the "fast" one the seam `DMA_CNT` is
~0x3F0000 at 206 s, in the "slow" one ~0x1C00000 (much more disk DMA early on) and the desktop comes ~117 s later.
The kit firmware hit the same times in each mode every time, so firmwares have to be compared within a mode.

| Firmware | Mode | Menu bar | Dock | Runs |
|---|---|---|---|---|
| kit `43e2112c` (0158+0159) | fast | 407 s | 457–458 s | 3 (s2base, s3base, s8base) |
| **s2f `025bf5f6` (0160+0161+0162)** | fast | **374 s** | **425 s** | 1 (s7new) |
| kit `43e2112c` | slow | 524 s | 575 s | 1 (s7base) |
| **s2f `025bf5f6`** | slow | **491 s** | **556 s** | 1 (s8new) |
| 0161 only (`55e2aec6`, correct reload) | slow | 491 s | 524 s | 1 |
| 0160 first version only (`d9bee463`, broken reload) | fast | 607 s | 673 s | 1 |
| s2c / s2d (broken reload) | slow | 705–706 s | 789–790 s | 2 |

s2f is one screenshot earlier (~33 s) to the menu bar in both modes, and 19–33 s earlier to the Dock: about 7–8 %.
With one s2f run per mode and ~17–33 s between screenshots, the true gain is somewhere around 10–60 s. (The guest
instruction counts in `info.txt` include the idle loop after the desktop and are not a speed measure.)

### Profile after (s2f, `jitromprof_s2f` `31de816f`, 460 s, fast mode)

| Counter (460 s) | 0159 kit | s2f |
|---|---|---|
| guest instructions | 8.53 G | 8.44 G |
| C dispatcher entries | 128 M | **31 M** |
| interpreter fallbacks | 426 M | **249 M** (`isync` 101 M → 0) |
| soft-TLB fills | 132 M | **87 M** |
| IB flushes | 118 k | **49 k** |
| client pages evicted | 32 k | 83 k |
| instructions translated | 6.5 M | 13.5 M |

Top fallbacks now: `mtmsr` 71 M, `mfmsr` 27 M, `mftb` 25 M, `lwarx` 16 M, `lbz` 15 M, `stwcx.` 14 M. The batch
eviction throws away hot pages too (2.6x pages evicted, 2x retranslation); a smaller batch or an LRU that also counts
IB-hash entries may help.

Next steps: translate `mtmsr`/`mfmsr` (EE/PR/IR/DR changes inline, context switch only when IR/DR/PR change), `mftb`
inline, tune the eviction batch size, retry `rfi` through the IB hash now that the reload is fixed.

### Correctness (s2f)

| Check | Result |
|---|---|
| `mk_patched_tree.sh` | 83 patches, no offset/fuzz |
| `check_series.sh last` (box) | native 11/11, bcl, div, smc, J1-U 364/364, fpu_ieee 60000/0, 79 warnings |
| `mk_synth_rom.py` checks incl. L2HWF (generic + JIT) | PASS |
| `boot_lockstep.sh` 9.2.2 (MiSTer1), `jitromls_s2f` `377e316e` | 100 M instructions, clean |
| `boot_lockstep.sh` 8.6 (MiSTer2), `jitromls_s2f` | 100 M instructions, 32.37 M blocks checked, clean |
| MiSTer2 8.6 to the Finder | 77 s (kit 72–73 s; one run) |
| MiSTer1 9.2.2 to the Finder | 486 s (kit 481–493 s) |
| MiSTer2 OS X 10.1 | menu bar + Dock, no fault, both modes |

Encoder untouched (no golden changes). Firmware be8 md5: `jitrom_s2f` `025bf5f6`, `jitromls_s2f` `377e316e`,
`jitromprof_s2f` `31de816f` (MiSTer2 `puma/`; built on the box from `claude/osx-boot-speed2-cc20db`). Not installed
as the kit firmware.

## 7. jit/0163: `mtmsr`, `mfmsr` and `mftb` inline (2026-11-29)

After s2f the top OS X fallbacks were `mtmsr` 71 M, `mfmsr` 27 M and `mftb` 25 M (460 s profile). `tlbf_msr` (MSR
context changes, `mtmsr` + `rfi`) was only 4.71 M, so at least 93 % of the `mtmsr` calls leave IR/DR/PR alone; xnu
mostly flips EE.

### Change (`jit/0163`)

| Op | Translation |
|---|---|
| `mtmsr` | Privilege check, flush the GPR cache. Inline store to `msr` when IR/DR/PR are unchanged, no SE/POW/unsupported bit is set in the new value, and either EE does not go 0→1 or no interrupt waits (`exception_pending` clear and `*gBusIrqWord == gBusIrqSeen`). Otherwise interpreter `ppc_opc_mtmsr` (context switch, r10 reload from 0162); after it, if EE=1 and an interrupt waits, the block leaves through the C dispatcher at pc+4 so the interrupt is taken right after the `mtmsr`. Ends the block either way (as before). |
| `mfmsr` | Privilege check, `ldr msr` / store to `gpr[rD]`. |
| `mftb` / `mftbu` (TBR 268/269) | Direct call to a one-word helper (`ppc_tb_read()` low/high) and store to `gpr[rD]`; other TBRs keep the interpreter. |

Interrupt check: the old path (`ppc_set_msr` then `flowEndBlock`) never looked at pending interrupts itself, they
were taken at the next C dispatcher visit. The new slow path takes them at least as early. `emitAssure` is called
before each group of fixups, because a fixup address taken before an `emit32` that moves to the next fragment
points at the wrong place.

### Results (MiSTer2, core `MacG3_osx1`, back to back new/base/base/new, 720 s each)

Base = s2f `025bf5f6` (now the kit firmware), new = `jitrom_m3` `0ecf4455`. Times read by eye from screenshots
~17–33 s apart.

| Run | Firmware | Mode (DMA_CNT at 206 s) | Menu bar | Dock |
|---|---|---|---|---|
| m3new1 | 0163 | slow (0x1C1) | 490 s | 523 s |
| m3base2 | s2f | slow (0x1C2) | 490 s | 556 s |
| m3new2 | 0163 | fast (0x040) | 374 s | 407 s |
| m3base1 | s2f | fast (0x03E) | 374 s | 424 s |

Same screenshot for the menu bar in both modes; the Dock one screenshot earlier in both (17 s fast, 33 s slow).
Within the screenshot resolution the gain is 0–33 s to the menu bar and ~17–33 s to the Dock, i.e. a few percent at
best. Two pairs only.

Profile (460 s, fast mode, `jitromprof_m3` `0662cbad`) against s2f:

| Counter (460 s) | s2f | 0163 |
|---|---|---|
| guest instructions | 8.44 G | 8.63 G (+2 %) |
| interpreter fallbacks | 249 M | **159 M** |
| `mtmsr` fallbacks (now the slow path only) | 71 M | 31 M |
| `mfmsr` / `mftb` fallbacks | 27 M / 25 M | 0 / 0 |
| C dispatcher entries | 30.9 M | 29.3 M |
| `tlbf_msr` | 4.71 M | 4.77 M |

Top fallbacks now: `mtmsr` 31 M, `lwarx` 16.5 M, `lbz` 14.6 M, `stwcx.` 14.5 M, `dcbt` 10.6 M,
`divwu` 10.3 M.

Finding: 90 M fewer fallbacks buy only ~2 % more guest instructions in the same time, so each interpreter fallback
was cheap relative to the rest of the boot; the OS X boot is not dominated by these ops. 31 M `mtmsr` still take the
slow path although only 4.8 M change the context: most are probably EE 0→1 with the bus IRQ word differing from
`gBusIrqSeen` (it is only updated in the dispatcher, so a level IRQ held while EE=0 sends every enable down the slow
path). Counting slow-path reasons is the next step before more work here.

### Correctness (0163)

| Check | Result |
|---|---|
| `mk_patched_tree.sh` | 84 patches, no offset/fuzz |
| `check_series.sh last` (box) | native 11/11, bcl, div, smc, J1-U 364/364, fpu_ieee 60000/0; warnings 213 (79 JIT), unchanged |
| `mk_synth_rom.py` checks (generic + JIT), MiSTer1 JIT synth ROM Linux process | PASS |
| `boot_lockstep.sh` 9.2.2 (MiSTer1), `jitromls_m3` `2a2a819d` | 100 M instructions, clean |
| `boot_lockstep.sh` 8.6 (MiSTer2), `jitromls_m3` | 100 M instructions, 32.36 M blocks checked, clean |
| MiSTer2 8.6 to the Finder | 72 s (s2f 77 s, kit before 72–73 s; one run) |
| MiSTer1 9.2.2 to the Finder | 486 s (s2f 486 s back to back) |
| MiSTer2 OS X 10.1 | menu bar + Dock, no fault, both modes |

Not installed as the kit firmware.
## 8. Mac OS 9.2.2 boot breakdown; Disk First Aid alert and jit/0164 (2026-11-29)

Question: is the 9.2.2 boot (MiSTer1, kit fw `025bf5f6`, core `8b78b09d`, `run_main.sh OS=922`: Finder 487 s) bound
by the disk path? **No.** Measured with a new sampler, the profiling firmware and screenshots.

### Tools

- `tools/dsamp.c` (static ARM, Linux core #0): polls the LW block server's status registers (`macg3_blk.v` DRIVES
  `[14:12]` = each drive's `blk_req`, held until the host acks; LBA, sector count, write bit) every 200 µs (`nanosleep`:
  Main_MiSTer busy-loops on the only Linux CPU and serves hps_io, so a spinning sampler would slow the path it
  measures) and logs one line per block request (time, unit, R/W, LBA, sectors, service time) and one per second
  (requests, sectors, service ms, MMIO/DMA/DMA_ERR/ATA deltas, MIPS from the mailbox, guest Ticks, CurApName,
  MBarHeight). It costs ~5–7 % of the boot time (522–546 s instead of 487 s), so time-to-Finder runs go without it.
- `tests/boot_timeline.sh`: `run_main.sh` + dsamp + a Main_MiSTer screenshot every N s.
- Profiling firmware (`make jitprof`) + `tools/profdrain` (fixed: the ring header's magic/size read 0 on MiSTer1, so
  every sample counted as lost; it now falls back to `G3_PROF_ENTRIES`).

### Where the 487 s go (dsamp run, kit fw, t from OF `ok`; Finder at 508 s in this perturbed run)

| Phase | t (s) | Disk requests | MB read | HPS service | MIPS | What |
|---|---|---|---|---|---|---|
| `bye` → Disk First Aid done | 0–141 | 9,084 | 42.0 | 14.7 s (10 %) | 21 | Welcome, extensions start, Disk First Aid verifies the volume |
| DFA alert idle | 141–245 | **0** | 0 | 0 | 11.4 | "Verification and repairs completed successfully", Done button, closes itself after ~100 s |
| Starting Up | 245–508 | 4,545 | 19.7 | 7.1 s (2.6 %) | 4–6 | extensions loading, CPU-bound in the JIT |
| **Total** | 0–508 | **13,629** | **61.8** | **21.8 s (4.2 %)** | 12.9 | |

- Requests: 13,569 reads, 60 writes, all SCSI ID 0, all data by DBDMA (`DMA_CNT` counts 4-byte DBDMA words: 15.9 M
  at the Finder = 61.8 MB); 4,549 one-sector, 1,964 eight-sector, 6,305 sixteen-sector (the drive's 8 KB buffer).
  HPS service ≈ 0.15 ms + 0.14 ms/sector (~3.5 MB/s), median 1.6 ms, p90 2.6 ms. ATA: 14 accesses (OF/ROM IDE probe).
- MMIO: 5.5 s of 598 s inside bus accesses (profiling counters `bus_ticks`).
- So a disk backend with zero latency would save at most ~22 s; the guest does not wait on interrupt latency or
  retries in a measurable way (no long service times, no timeouts, `DMA_ERR` 0).

The 9.2.2 image is never shut down: every `run_main.sh` run leaves the guest running and the next one stops it, so
every boot is a boot after an unclean stop. After a Special › Shut Down (Cuda POWER_DOWN) the next boot reached the
Finder at 336 s (dsamp time; the same run style gave 508 s dirty): **Disk First Aid costs ~170 s per boot**, ~104 s
of it the finished alert waiting.

### Starting Up profile (kit fw, 2 kHz sampler, 260–530 s)

C 65 %, JIT code 35 %. **`jitcIbFlush` 23 %**, `jitcNewPC` 7.7 %, translation (`emit32`, `asmMOV`, `rcPrepare`,
…) ~12 %, `ppc_new_pc_common` 3.7 %. Guest code at EA `0x69010000`–`0x6902e000` (extension code run once),
~4,500 translations/s, ~420 SMC page drops/s, ~1,000 IB table clears/s. Every client-page destroy outside the batch
evictions (SMC, `icbi`, DBDMA snoop) cleared the untranslated IB hash and the current context's (2 × 16K entries) and
bumped the generation, so each other context cleared its table too when it next became current.

### Fixes

| Change | Layer | What |
|---|---|---|
| `jit/0164` | JIT | A client page remembers the EA pages its code entered the IB hash through (`jitcIbFill`, up to 4; more = unknown → full flush). Destroying it drops only those EA pages' slots: one aligned group of 1024 slots per EA page, in the untranslated table and every live context whose table is current. Batch evictions (0161) still flush once. Numbered after jit-mtmsr's `jit/0163` (`ppc_alu.cc`/`ppc_dec.cc`; no overlap, both orders apply with no offset/fuzz). |
| `run_main.sh` `DFA=1` + `tests/dfa_alert.py` | board script | After `bye` (OS 8/9), every 3 s while the menu bar is not up and `DMA_CNT` has not moved for 3 s, read the frame buffer from VRAM and press Return (`g3core adb tap 0x24`) if the finished alert is on screen; once. VRAM: host PA `0x3C000000`, 640×480 RGB555 little-endian, pitch 1280, visible at +1792 (9.2.2's ATI driver; pixel-exact against a Main_MiSTer screenshot). Two crops (Done button, "completed" line) must match exact hashes. While the check runs the button is Stop and not the default, so it never matches then. ~0.9 s per check (Python start-up). |

Not done: clean Shut Down at the end of `run_main.sh` (would also skip the ~40–60 s verify); the disk path itself.

### Results (2026-11-29, core `8b78b09d`, kit `run_main.sh` `043352b3` vs the new one, fresh core load each run, no sampler)

Firmware: kit `025bf5f6` (s2f) vs **`jitrom_0164` `9347c029`** (s2f + jit/0164, box `~/Development/MacG3-disk922`,
work dir `~/w/disk922`; lock-step `jitromls_0164` `eea45840`, profiling `jitromprof_0164` `4f7f948b`).

| MiSTer1 9.2.2, `OS=922` (every boot after an unclean stop) | Finder | Runs |
|---|---|---|
| kit fw, kit `run_main.sh` | 487 s | 486, 487, 487 (02:00–02:30), 487, 487 (A legs) |
| kit fw + `DFA=1` | **380 s** | 380, 380 (alert dismissed at 141 s) |
| jit/0164, no DFA | **400 s** | 400, 400, 400, 400 |
| **jit/0164 + `DFA=1`** | **293–298 s** | 298, 293, 298 (alert dismissed at 131–132 s) |
| (kit fw, clean boot after Shut Down, with the sampler) | ~350 s | 1 (dirty with the sampler: 522 s) |

`DMA_ERR` 0 in every run. The two fixes add up: −107 s (alert) and −87 s (JIT), **487 → ~296 s (−39 %)**.

| Regression checks | Kit | jit/0164 |
|---|---|---|
| MiSTer2 8.6, `OS=86` | 73 s | **68 s** |
| MiSTer2 OS X 10.1, `OS=osx RESTORE=1 BARGS=-v` (fast path, `DMA_CNT` 0x3E39xx at 202 s) | menu bar 351–368 s, Dock 422–439 s | menu bar 351–367 s, Dock 422–439 s (same screenshots) |
| `DMA_ERR` (all runs) | 0 | 0 |
| `boot_lockstep.sh` 9.2.2 (MiSTer1), 900 s | | 100 M instructions, 32.38 M blocks, clean |
| `boot_lockstep.sh` 8.6 (MiSTer2), 900 s | | 100 M instructions, 32.36 M blocks, clean |
| `check_series.sh last` (box) | | native 11/11, bcl, div, smc, J1-U 364, fpu_ieee 60000/0, 79 JIT warnings; 84 patches, no offset/fuzz |

Profile, kit `run_main.sh` (no DFA), 2 kHz, ~558 s each: Finder 546 s (`jitromprof_s2f`-equivalent `d965a070`,
kit patches) vs **437 s** (`jitromprof_0164`).

| Counter (whole run) | s2f | s2f + jit/0164 |
|---|---|---|
| IB table clears (`ib_flush`) | 597,769 | **9,361** |
| C dispatcher entries | 61.8 M | **28.8 M** |
| IB probes that found an empty slot | 44.2 M | **5.8 M** |
| page destroys / SMC drops | 298 k / 123 k | 412 k / 170 k (more guest work done in the same time) |
| guest instructions in ~558 s | 7.15 G | 8.95 G |

Starting Up (270–420 s) with 0164: C 57 %, JIT code 43 %; `jitcIbFlush` gone; `jitcNewPC` 9.8 %, translation
(`emit32`, `rcPrepare`, `asmMOV`, …) ~15 %, `jitcDestroyClientPage` 4.9 % (the 4 KB entry-point table memset),
`platform_sync_icache` 2.7 %. Next for this phase: cheaper retranslation of SMC-dropped pages (keep the fragments of
words that were not overwritten), a smaller destroy.

OS X screenshots every ~18 s from 240 s: both runs first show the menu bar at 367–368 s and the Dock at 439 s,
so OS X neither gains nor loses at this resolution (its boot does few SMC drops). Lock-step builds never fill the IB
hash, so they check the JIT's code, not jit/0164's invalidation; the boots are what test that.

## 9. Clean Shut Down at the end of `run_main.sh`; where a clean 9.2.2 boot goes (2026-11-29)

Branch `claude/clean-shutdown-a9ccdf`. §8 left one cost: every `run_main.sh` run ended with the guest running and the
next run stopped it, so every Mac OS 8/9 boot followed an unclean stop (Disk First Aid's verify, then its alert).

### `SHUTDOWN=1` (default)

`guest_off()` in `run_main.sh`, run at the end of a run (SECS expired, MAXBOOTS), from the EXIT/INT/TERM trap, and at
the start of a run when the guest an earlier `run_main.sh` booted is still up (`/tmp/macg3_guest` = its OS and NVRAM
file, written at boot, removed after a Shut Down, Restart or stop; tmpfs, so a Linux reboot clears it):

1. ADB power key: `g3core adb down 0x7f 0x7f; sleep 0.1; g3core adb up 0x7f 0x7f`. A real ADB keyboard reports the
   power key as Talk R0 = `7F 7F` (up `FF FF`); Cuda's keyboard queue answers Talk R0 with two queued events, so two
   writes to the seam's ADB_KEY register give exactly that. `g3core adb tap 0x7f` gives `7F FF` + `FF FF`, which
   Mac OS ignores (that is why `docs/boards.md`'s earlier note did not work).
2. "Are you sure you want to shut down your computer now?" (Restart / Sleep / Cancel / **Shut Down**, the default
   button) on 8.6, 9.2.2 and OS X 10.1. It does not come at once: 9.2.2 showed it 4–45 s after the key (still busy
   with start-up items for minutes after the Finder appears), so the script presses Return every 5 s until the guest
   is off (a Return before the dialog only toggles a Finder rename), and the power key again every 60 s. OS X drops
   some power keys (one only woke a sleeping display; loginwindow missed others, while one it takes shows the dialog in
   4–6 s), but a power key pressed while OS X is already logging out opens a second dialog with no default button,
   which Return cannot answer and which stalls the Shut Down (vosxe, vosxf: 600 s timeout). So for OS X: power key
   every 120 s, Return only 10 and 15 s after each (the one earlier pass, vosxc, had keys 180 s apart).
3. `g3core powerwatch` (running from the first key) sees Cuda POWER_DOWN: core #1 stopped, chipset held in reset,
   PRAM/RTC saved. The NVRAM is **not** saved (`SDNVSAVE=1` saves it): a saved `nvram_86.bin` (128 bytes of xPRAM
   differ from the template) makes the next 8.6 boot reach the Finder at 110–111 s instead of 68 s (MiSTer2, ×3 vs
   ×1), so scripted runs keep booting from the NVRAM file they found, as before; a Shut Down chosen in the guest still
   saves it. Timeout `SDSECS` (default 180 s; OS X 600 s), then `g3core stop` (unclean, as before) and a
   `shutdown failed` line in `progress.txt`.

`SHUTDOWN=0`: the old behaviour (guest left running; the next run stops it). `DFA=1` stays as the safety net for a
boot after an unclean stop (crash, power cut, failed shutdown).

### Clean 9.2.2 boot times (MiSTer1, core `8b78b09d`, fresh core load each run, `cs/run_main.sh`)

| Firmware | Boot after | Finder | Shut Down took |
|---|---|---|---|
| kit `025bf5f6` (s2f) | unclean stop (v922c, `DFA=1`: alert dismissed at 141 s) | 385 s | 141 s |
| kit `025bf5f6` | **Shut Down** (v922d): no Disk First Aid, no alert | **329 s** | 93 s |
| f64 `59cedabd` (s2f + jit/0163 + jit/0164) | unclean stop, `DFA=1` (fw-0164-install n922b) | 293 s | — |
| **f64 `59cedabd`** | **Shut Down** (t1, t2, t3) | **248, 242, 248 s** | 32, 31, 31 s |
| f64 profiling `62bfcf62` + dsamp (p1) | Shut Down | 274 s (sampler + profiler) | 32 s |

### OS X 10.1 and 8.6 (MiSTer2, kit fw `025bf5f6`, fresh core load each run)

| Run | Boot after | Result | Shut Down took |
|---|---|---|---|
| 8.6 ×5 | Shut Down | Finder 68–73 s (template NVRAM), 110–111 s (saved NVRAM) | 15–16 s |
| OS X vosxc (keys 180 s apart) | unclean stop | `-v`: fsck "Invalid leaf record count", repaired; desktop | 235 s |
| OS X vosxe, vosxf (key every 20 s) | — | second dialog during logout, 600 s timeout, `g3core stop` | failed |
| **OS X vosxg** (key every 120 s) | unclean stop (vosxf) | desktop; Cuda POWER_DOWN | **66 s** |
| **OS X vosxh** (key every 120 s) | **Shut Down** (vosxg) | `-v`: "Checking disk", no fsck errors; Finder + Dock | **172 s** (first key dropped, second at +120 s taken) |

OS X Shut Down takes 66–172 s because loginwindow drops some power keys; the 120 s cycle is slow, not wrong. (Later
found: the "dropped" keys are display sleep, next subsection.) One
earlier probe (osxkey, kit fw) panicked ("double panic", 0x700) with the dialog up and no input: taken then for a
guest/JIT bug. (2026-12-09: it is the Cuda panic every OS X Shut Down hit after POWER_DOWN, `docs/osx_shutdown.md`;
in vosxg/vosxh powerwatch stopped core #1 before it showed.)

`DMA_ERR` 0 in every run. So with jit/0164 the clean boot is **~246 s**: −47 s against `DFA=1` (the Disk First Aid
verify, ~1,700 fewer requests), −241 s (−49 %) against the 487 s kit boot of §8. The Shut Down itself is 31–32 s after
a settled Finder, longer when it follows start-up items (93–141 s).

### OS X: display sleep eats the first power key (2026-11-30, branch `claude/osx-shutdown-6fc7d8`)

disk-cow saw OS X Shut Down fail (600 s timeout, `g3core stop`) in both `RESTORE=1` runs (r1, r2: hps_io disk) and
pass in 45–46 s in `RESTORE=cow` runs (c1–c3, c5), and took it for a disk-path effect. It is not: c4 (cow, g3disk at
nice −10) failed too. What decides it is **how long the guest has had no input** when the first power key arrives.
Those runs wiggled the mouse (`wake_shot.sh`) until ~610–620 s and started the Shut Down at 903–929 s (`SECS=900`, the
30 s powerwatch loop decides which), so the first key came 290–325 s after the last input; OS X 10.1 puts the display
to sleep after ~5 min idle (a burst of ATA requests and a heartbeat dip a few seconds before the screen goes black).

| Run (MiSTer2, kit fw, `SECS=900`) | Disk | Idle at first key | Result |
|---|---|---|---|
| c1, c2, c5 | cow | 290–294 s | clean 45–46 s |
| c3 | cow | 302 s | clean 46 s |
| c4 | cow (nice −10) | 295 s | **failed** (600 s) |
| r1, r2 | hps_io | 314, 325 s | **failed** (600 s) |
| n1 (old `guest_off`, shots every 20 s) | hps_io | ~315 s | clean but **167 s**; black at 931 s |
| n2 (old, shots every ~4.5 s) | hps_io | ~317 s | clean but **162 s** |

n2 frame by frame: desktop at 908 s, **black from 912 s** (display sleep); power key at 934 s only wakes the display
(desktop back at 948 s, **no dialog**; the Returns at 944 and 949 s do nothing); the next key at 1054 s (+120 s) opens
"Are you sure you want to shut down your computer now?" by 1066 s, Return, Cuda POWER_DOWN at 1091 s. So a power key
during display sleep is used up waking the display, and the shut down waits a whole 120 s cycle (n1, n2, and vosxh's
172 s above). r1, r2 and c4 never got the dialog in 600 s (five keys); with no frames from those runs the exact path
is unknown (likely the late key's dialog landing outside the Return window and a later key opening the default-less
second dialog), but each one starts from a key spent on a sleeping display.

**Fix (`run_main.sh` `guest_off`)**: an ADB mouse wiggle (`g3core adb mouse 8 0`, then `-8 0`: net 0, no click) at the
start and 10 s before every later power key; the first key now comes at 10 s (was 5 s). A mouse move wakes the display
and resets the idle timer, so every key reaches loginwindow awake. Harmless on 8.6/9.2.2 (pointer back where it was).

| Run (MiSTer2, kit fw, fixed `guest_off`) | Disk | Display at the wiggle | Shut Down |
|---|---|---|---|
| f1 | hps_io | asleep (black 913–926 s) | **clean, 46 s** (awake 931 s, key 940 s, dialog 949 s, off 976 s) |
| f2 | hps_io | asleep (black 913–927 s) | **clean, 52 s** |
| f3 | `RESTORE=cow` | awake (wiggle at 905 s, just before sleep) | **clean, 51 s** |

Mac OS 8.6 / 9.2.2 with the fix (rebased on main 7fb0e5a, `run_main.sh` `4bf8db3a`, kit fw `e509014c`, fresh core
load each run, `sd/b.sh`, two runs back to back so the second boot follows the first's Shut Down):

| Run | Board, OS | Finder | Shut Down | derr | DFA alert |
|---|---|---|---|---|---|
| g1 | MiSTer1 9.2.2 (`SECS=480`, `nvram_922.bin`) | 182 s | Cuda POWER_DOWN, **26 s** | 0 | none |
| g2 | MiSTer1 9.2.2 | 181 s | Cuda POWER_DOWN, **26 s** | 0 | none |
| e1 | MiSTer2 8.6 (`SECS=300`, template NVRAM) | 66 s | Cuda POWER_DOWN, **21 s** | 0 | none |
| e2 | MiSTer2 8.6 | 67 s | Cuda POWER_DOWN, **21 s** | 0 | none |

Before the fix: 9.2.2 31–32 s (f64 fw), and 21 s in the MiSTer1 run just before g1 (same fw `e509014c`, old
script); 8.6 15–16 s. The +5 s is the wiggle's head start (first power key at 10 s instead of 5 s); nothing else
changed for 8.6/9.2.2 (dialog, Returns every 5 s, power key every 60 s).

Test copies: `macg3/main/sd/` on MiSTer2 (`run.sh`: one observed run, plain screenshots from 880 s with no input;
`chain.sh`; `run_main_cow.sh` = disk-cow's `cow/run_main.sh` + this fix).

### Where the ~246 s go (p1: profiling fw, 2 kHz, dsamp; dsamp t: Finder at 274 s; profile windows 2–110 / 110–257 s)

| Phase | t (s) | Disk requests | MB | HPS service | MIPS | Core #1 |
|---|---|---|---|---|---|---|
| Welcome, early extensions | 0–120 | 4,807 | 23.2 | 7.3 s (6 %) | ~22 | (2–110 s) JIT code 70.6 %, translate 8.2 %, dispatch/IB 6.8 %, interp/slow 3.6 %, MMU/TLB 3.2 %, bus 2.7 % |
| Extension loading ("Starting Up", icons) | 120–274 | 2,354 | 8.6 | 3.0 s (2 %) | **7–8** | (110–257 s) **JIT code 43.5 %, translate 26.5 %, page destroy + icache 8.3 %, dispatch/IB 13.0 %**, interp/slow 3.2 %, MMU/TLB 3.3 % |
| **Total to the Finder** | 0–274 | **7,161** | **31.8** | **10.3 s (3.8 %)** | 14.8 | |

Disk vs CPU: the disk is busy 3.8 % of the boot; a zero-latency disk saves ≤ 10 s. The boot is CPU-bound in the JIT,
and the extension-loading half runs at a third of the first half's MIPS.

Extension loading in detail (t 110–257 s): `jitcNewPC` 9.9 %, `emit32` 5.7 %, `jitcDestroyClientPage` 4.9 %,
`rcPrepare` 4.2 %, `asmMOV` 3.9 %, `platform_sync_icache` 2.7 %, `ppc_effective_to_physical` 1.9 %,
`ppc_new_pc_common` 1.8 %; 6–8 k translations/s and 600–700 SMC page drops/s (run-once extension code at EA
`0x69010000`–`0x6903ffff` and the 68k emulator's pages at `0x68060000`–`0x680fffff`). Counters over the run: 25.4 M
dispatches (55 k/s), of which the IB hash hit 11.8 M (46 %; 7.9 M conflicts, 5.7 M empty); `tlbf_exc` 5.1 k/s +
`tlbf_msr` 5.9 k/s soft-TLB flushes, `tlb_fill` 54 k/s; program exceptions 4.4 k/s (`0x0FFFxxxx` NanoKernel calls).

Interpreter fallbacks (doorbell 5 report at the Finder + 20 s): 42.3 M of 4.64 G instructions (0.9 %, ~133 k/s).
Top opcodes: `lwbrx` 4.44 M, `stwu` 3.69 M, `stw` 3.40 M, `lbz` 2.45 M, `bc` 2.24 M, `sth` 2.18 M, `lwz` 2.02 M,
`stwcx.` 1.83 M, `lwarx` 1.82 M, `mfspr` 1.79 M, `rfi` 1.79 M, `icbi` 1.74 M, `dcbst` 1.67 M, `divwu` 1.62 M, `twi`
1.59 M, `stb` 1.35 M. Cheap at this rate (interp/slow paths 3.2–3.6 % of core #1).

### Top 3 costs left (candidates; not changed here)

1. **Translation churn in extension loading, ~35 % of core #1 there** (translate 26.5 % + destroy/icache 8.3 %):
   code that runs once is translated, its pages are dropped by SMC (data written next to code) and translated
   again. Ideas: interpret a block for its first N executions before translating it; keep the fragments of an
   SMC-dropped page whose words were not overwritten (§8 "Next"); a cheaper `jitcDestroyClientPage` (4 KB
   entry-point table memset per destroy) and a narrower icache sync.
2. **The dispatcher, ~13 %** (`jitcNewPC` 9.9 %): 55 k entries/s with a 46 % IB-hash hit rate. Ideas: a larger or
   2-way IB hash, fewer exits to the dispatcher (more `disp_link` chaining), fewer soft-TLB/IB flushes per exception
   and `rfi` (11 k/s).
3. **The first 120 s at ~22 MIPS**, 70 % in translated code (68k emulator `0x68000000` 32 %, extension code, the
   NanoKernel at `0x00100000` 12 %): guest work, so code quality: register-cache moves (`emit_rc_mov` 112 k/s of
   emitted words), and the program-exception path for NanoKernel calls (4.4 k/s, each one a soft-TLB flush). Smaller
   than 1 and 2.

## 10. jit/0165–0166: drop only translated code that changed (2026-11-29)

The 9.2.2 extension phase (Starting Up, about 112–250 s after OF `ok`) spends most of its time translating code it
already translated. Mac OS 9's 68k emulator keeps a code cache at EA 0x690xxxxx: it writes compiled PPC blocks, runs
`icbi` over them, and later patches blocks it has already run. Kit fw `59cedabd` profile, t 112–249 s:
10.1 M ops/s, 1,345 page destroys/s (icbi 750, SMC 589), 73 k guest insns translated/s at about 22 emitted ARM words
each.

### Why pages are dropped and translated again

1. `icbi` dropped the whole 4 KB ClientPage every time, even when no translated word on it had changed. Most `icbi`s
   come right after the emulator wrote a new block next to blocks already translated on the same page.
2. A store into a translated word dropped the page before the store, so a store of the same value still dropped it.
3. When one word did change, the whole page went: on average about 690 translated words for a change of a few.

### Changes

- **jit/0165**: each ClientPage keeps `code[1024]`, the guest word as it was first translated (valid where its
  `xlated` bit is set). `icbi` (new `jitcIcbi`) and the SMC check compare the range against it and drop the page only
  if a translated word differs. `JITC_SMC_CHECK` now runs after the store in all four writers, so the compare sees
  the new value. Counters `icbi_same`, `smc_same`, `xlate_re` (instructions translated on a page dropped before),
  `drop_words`.
- **jit/0166**: each translation run (`jitcNewEntrypoint` until an unreachable flow end or page end) is recorded as
  `[runStart, runEnd]`, with each entry point's run in `runOf[]` and each same-page link slot patched by `ppc_link_c`
  in `linkSlot[]` (`jitcNoteLink`). A changed word kills only the runs that cover it: their entry points are cleared,
  links into them are reset to the patch-slot branch, `xlated` is rebuilt from the live runs and the page's IB hash
  entries are dropped. Over 255 runs or 255 links on a page, it falls back to the whole-page drop. Counters
  `part_drop`, `part_words`.

### Profile after (jt3 `jitromprof` `b067bb27`, t 112–240 s)

| Counter | kit 59cedabd | 0165 only | 0165+0166 (64 runs) | 0165+0166 (255 runs) |
|---|---|---|---|---|
| guest ops/s | 10.1 M | | | **14.8 M** |
| page destroys/s | 1,345 | 714 | 93 | **32** |
| partial drops/s (words each) | | | 852 (~9) | 1,788 (~11) |
| guest insns translated/s | 73 k | | | **31 k** (27 k on dropped pages) |
| Finder in the profile run | 274 s | 259 s | 239 s | 275 s* |

\* the jt3 profile run came after boards had been slowed by unclean stops from other runs; compare the A/B below.

### Results (MiSTer1 9.2.2 clean boots, `run_main.sh` DFA=1 SHUTDOWN=1, all Cuda POWER_DOWN, `derr` 0)

Boots after another session's unclean 9.2.2 stops were 40–50 s slower with no DFA alert, so compare within a chain.

| Chain | kit 59cedabd | 0165 `c4fca32e` | 0165+0166/64 `1d754baa` | 0165+0166/255 `b4c8e730` |
|---|---|---|---|---|
| c (early) | 248 s | | 207 s | |
| c (late) | 292 s | 276, 280 s | 260 s | |
| d | 291, 291, 291, 291 s | 275 s | | **240, 244 s** |

Chain d: jt3 Finder 240–244 s vs kit 291 s (−17 %), step 1 alone 275 s.

**Confirmation A/B after the install (2026-11-29 17:24–18:47, MiSTer1, branch `claude/ab922-305d8c`).** Kit
`run_main.sh` `5f053ef2` (SHUTDOWN=1, DFA=1), `OS=922 SECS=480`, fresh core load each run, warm-up boot on `59cedabd`
first; every boot followed a clean Shut Down, ended in Cuda POWER_DOWN (26–42 s), derr 0, no DFA alert, so none was
discarded (`main/ab/time.log`):

| Round | old `59cedabd` | new `b4c8e730` | new `b4c8e730` | old `59cedabd` |
|---|---|---|---|---|
| a | 286 s | 240 s | 240 s | 291 s |
| b | 291 s | 241 s | 239 s | 291 s |

Mean 290 s vs 240 s: **`b4c8e730` is 17 % faster to the 9.2.2 Finder** (spread 2 s on the new fw, 5 s on the old).
That is the relative gain: both firmwares ran under the same conditions. The absolute times are inflated: all of
these ran under queue gate v1 (`/media/fat/macg3/qgate.sh` forked a `tr|grep|head|grep` pipeline per PID every 5 s,
up to ~4.8 s CPU per scan on the single Linux CPU that Main_MiSTer uses to serve the disk; found by nvram86-slow), and
the jt chain d numbers above probably were too. Under gate v2 (since 18:49, <1 % CPU), one clean boot each, same
script, back to back after clean Shut Downs:

| Gate v2 | `b4c8e730` | `59cedabd` |
|---|---|---|
| Finder | **201 s** | 247 s |

−46 s (−19 %), consistent with the v1 A/B. 201 s is the absolute 9.2.2 Finder time for the kit firmware (cf. 207 s in
chain c early, before the gate load).

| Other | kit | jt3 |
|---|---|---|
| MiSTer2 8.6 (n/b/b/n) | 84, 84 s | 83, 83 s |
| MiSTer2 OS X 10.1 (screenshots ~18 s) | menu bar 412–430 s, Dock 505–523 s | menu bar 430–449 s, Dock 505–524 s |
| `boot_lockstep.sh` 9.2.2 (MiSTer1) | | 100 M instructions, 32.36 M blocks, clean |
| `boot_lockstep.sh` 8.6 (MiSTer2) | | 100 M instructions, 32.36 M blocks, clean |
| `check_series.sh` (box, all three builds) | | native 11/11, bcl, div, smc, J1-U 364, fpu_ieee 60000/0, 79 warnings, synth PASS; 86 patches with no offset/fuzz |

OS X in this session was slower for both firmwares than in section 8 (menu bar ~368 s there); it shows no gain, and
the one-frame later menu bar for jt3 is within one screenshot step. Next: most remaining translation (27 k of 31 k
insns/s) is still retranslation of killed runs; a run that only had a word patched could be re-emitted from that word
on. The whole-page destroy (4 KB memset) no longer matters at 32/s.
### 8.6 saved-NVRAM slowdown = same SMC path (nvram86-slow, 2026-11-29)

The 8.6 boot from a saved NVRAM (Finder 85–90 s vs 68 s, fw 59cedabd) comes from xPRAM byte 0xB1 (NVRAM `0x13B1`,
0 in `nvram_ab_false.bin`, 0x70 after a session; 0x10 gives 166 s, 0x20 106 s, 0x40 85 s). With it set, Starting Up
runs guest-written code at EA `0x69010000`–`0x6901E000` (likely the 68k DR emulator's code cache, sized by 0xB1).
That is the region the 9.2.2 profile above churns on. Sampler (`jitromprof_0159`, 2 kHz, 229 s, template vs 0xB1 =
0x10): 79 → 6.6 MIPS, C 13 → 74 %, `smc_data` 3.4 k → 21 k/s, page create/destroy 28 → 1.1 k/s,
`xlate_insns` 4.8 k → 51 k/s, `emit_words` 94 k → 1.08 M/s, `ib_empty` 12 k → 69 k/s. A cheaper retranslation of
SMC-dropped pages would help both 9.2.2 and 8.6 with a saved NVRAM, and the 8.6 case gives a quick A/B that needs no
disk changes. To reproduce: on MiSTer2 `nv/vB1_10.bin` = saved NVRAM with `0x13B1 = 0x10`.

## 11. jit/0167: load/store slow path without the interpreter (2026-11-29)

### Where the load/store fallbacks came from

New slow-path reason counters (profiling builds; `prof.cc` prints them on doorbell 5, `profreport.py` knows the
events) split the gen_ls interpreter fallbacks of a clean 9.2.2 boot to the Finder (p1 profile, 45.2 M fallbacks in
all, ~22 M of them loads/stores):

| Reason | Count | Mostly |
|---|---|---|
| I/O (not RAM, not ROM) | ~8.9 M | lwbrx 3.8 M (Heathrow interrupt registers), lbz 2.0 M, stb 1.2 M; 7.2 M at F3xxxxxx |
| Store into a page with translated code | ~7.4 M | stwu 3.3 M, stw 2.2 M, sth 1.8 M (missed the translated words) |
| Soft-TLB slot valid for the page | ~5.5 M | lwz 4.0 M, lbzu 0.8 M: the fixup bug below |
| RAM soft-TLB miss | ~2.5 M | cold / conflict |

OS X 10.1 (460 s): lbz 10.5 M, lwz 9.3 M, divwu 6.8 M, lwbrx 3.3 M, lhz 1.5 M of 33.6 M.

### Changes

1. **Fixups across a fragment boundary.** `asmBccFixup` / `asmBFixup` / `asmCBZwFixup` took the branch address
   before `emit32()`, which may move to the next fragment and leave a jump at the old end; `asmResolveFixup` then
   patched that jump and the real branch stayed unpatched, so every run of an access on a boundary took the slow path
   with a valid TLB entry. The helpers call `emitAssure()` first.
2. **`jitcLsFast(ea, info)`** in the gen_ls slow path, before the interpreter: a store to a RAM page with translated
   code (soft-TLB `tag_x` = page | `CODE_W`, same addend as `tag_r`) or an access to an I/O page (separate 256-entry
   cache keyed by soft-TLB table, PA addend, IO_R/IO_W bits) is done in C with `ppc_read/write_physical_*` (SMC word
   check, lock-step hooks and bus accesses as the interpreter), then the slow path reloads its J5 registers. Anything
   else returns 1 and goes to the interpreter as before. Fills are where `jitcTlbFillR/W` used to give up; flushes,
   tlbie and slot remaps clear them; never under lock-step.

### Fallbacks after (p3 profile)

| | before | after |
|---|---|---|
| 9.2.2 to Finder+20 s: interpreter fallbacks | 45.2 M | 24.4 M (ls_fast_io 10.8 M, ls_fast_code 7.0 M) |
| OS X 10.1 at 460 s: interpreter fallbacks | 33.6 M | 10.7 M (left: divwu 9.3 M, bc 0.5 M) |
| OS X 10.1 at 460 s: tlb_fill | 9.29 M | 26.9 k |

### Results (MiSTer1 9.2.2 clean boots, main `run_main.sh` SHUTDOWN=1, queue gate v2, fresh core load, SECS 480)

All boots Cuda POWER_DOWN, `derr` 0, no DFA. `lowwatch` polls every 5 s, so Finder times fall in 5 s buckets
(~196–197 and ~201–202 s here); the real time sits near a bucket edge.

| Firmware | Finder (s) |
|---|---|
| kit `b4c8e730` (0165+0166) | 202, 201, 202, 201, 202, 202 (warm-up 196) |
| **0167 `8eb732fa`** | **196, 197, 197, 197** |
| F `fe3ea007`: fixup fix only | 196, 197 |
| N `6a34f700`: `jitcLsFast` returns 1 at once | 202, 202 |
| C `2681b12a`: no I/O cache fill | 196, 202 |

Order: w4 k p p k k p p k (chain c4), then k F N C C N F k (c5). 0167 is one bucket faster than the kit in every
boot: a gain of 0–10 s, most likely a few seconds. The fixup fix alone gives it; the stubbed call (N) costs it back, so
the C path and the code-page path are about neutral on the 9.2.2 boot time while halving the fallbacks.

Earlier p2/p3 board runs (2026-11-29 morning, gate v1) had 0167 4 % slower than `59cedabd`; ab922 showed gate v1
itself added ~45 s to a 9.2.2 boot (kit 290 s vs 201 s under v2), so those runs are void. The slot-eviction
explanation in the first version's notes was never confirmed.

| Other | |
|---|---|
| `check_series.sh` (box, 0167 on main) | native 11/11, bcl, div, smc, J1-U 364, fpu_ieee 60000/0, 79 warnings |
| `boot_lockstep.sh` 9.2.2 (MiSTer1, p3 = same code) | 100 M instructions, clean |
| `boot_lockstep.sh` 8.6 (MiSTer2, p3) | 100 M instructions, clean |

Not redone under gate v2: 8.6 and OS X 10.1 timings (MiSTer2). Next: divwu (9.3 M OS X fallbacks) inline.

## 12. jit/0168–0169: cheaper partial drops and cheaper translation (2026-11-29/30)

Branch `claude/jit-smc-retrans-191565`. Measured on main without `jit/0167` (§11; the A/B below is 0165–0166 +
0168–0169); the patches were then refreshed onto 0167 and the combined build checked again (end of this section). Test case: Mac OS 8.6 on MiSTer2 booted from `nv/vB1_10.bin` (saved NVRAM with
xPRAM `0x13B1` = 0x10, §10 "8.6 saved-NVRAM slowdown"): the 68k emulator's small code cache at EA `0x69010000`+ is
rewritten all through Starting Up. Board files in `macg3/main/rt/` on both boards (`rt/run_main.sh` = kit
`run_main.sh` with `NVF` overridable; `rt/bt.sh`, `rt/step86.sh`, `rt/step922.sh`, `rt/ab86.sh`, `rt/ab922.sh`).

### Results (kit `b4c8e730` vs rt5 = 0168 + 0169, jitrom `a7f58657`; ABBA ×2 after a kit warm-up, one board.lock per boot)

Every boot after a clean Shut Down, every one ended in Cuda POWER_DOWN, `derr` 0, no Disk First Aid alert, none
discarded. Warm-up (first kit boot) not counted.

| Mac OS 8.6, `nv/vB1_10.bin`, MiSTer2 (`rt/ab86.sh`) | K | K | N | N | K | K | N | N | K | mean |
|---|---|---|---|---|---|---|---|---|---|---|
| Finder (s) | (115) | 116 | 100 | 101 | 115 | 116 | 100 | 100 | 116 | kit **115.8**, new **100.3** |

**−15.5 s (−13 %)** to the Finder, spread 1 s on both. The template NVRAM boots in ~70 s, so about a third of the
0xB1 penalty is gone (45.8 → 30.3 s).

| Mac OS 9.2.2, MiSTer1 (kit `run_main.sh` `5f053ef2`, `rt/ab922.sh`) | K | K | N | N | K | K | N | N | K | mean |
|---|---|---|---|---|---|---|---|---|---|---|
| Finder (s) | (202) | 196 | 187 | 181 | 202 | 202 | 181 | 186 | 201 | kit **200.3**, new **183.8** |

**−16.5 s (−8 %)**; the kit figure matches the 201 s of §10 under the same gate.

Correctness: `check_series.sh` (box, rt5: native 11/11, bcl, div, smc incl. case 6, J1-U 364, fpu_ieee 60000/0, 79
warnings, 89 patches no fuzz); `boot_lockstep.sh` rt5 8.6 (MiSTer2) 100 M instructions, 32.35 M blocks, clean; 9.2.2
(MiSTer1) 100 M, 32.35 M blocks, clean. Earlier builds of the work (rt1, rt2, rt3) were clean on lock-step too.

### Where the time went (kit `b4c8e730`, profile fw `b067bb27`, 2 kHz, t 20–115 s after OF `ok`)

11.7 M guest ops/s, C 59 % of core #1. 4,100 partial drops/s of ~11 words each (`smc_drop` 4.1 k/s, the same number
of `icbi_same`), 65,600 guest instructions translated/s (62,500 of them on pages dropped before), 22 ARM words each.

| Cost | Share of core #1 |
|---|---|
| `jitcIbDropPage` (per partial drop: the page's 1024-slot IB group in the untranslated table and all 8 contexts) | **9.4 %** |
| `jitcPartialDrop` (`xlated` rebuilt from every run of the page) | **6.3 %** |
| translation (`emit32` 5.3, `rcPrepare` 4.0, `asmMOV` 3.7, `asmLDRw/STRw_cpu` 2.4, `platform_sync_icache` 2.6, …) | ~22 % |
| translated code of the 0x69 pages | ~14 % |

So the bookkeeping of a partial drop cost more than the retranslation, and translating the emulator's blocks cost
more than running them.

### Changes

- **jit/0168**: a partial drop clears only the IB hash slots of the dropped words (`jitcIbDropWords`: an EA's slot is
  fixed by `jitcIbIndex`, one probe per word, recorded EA page and table) and rebuilds `xlated` only over the dropped
  range. Whole-page destroys keep `jitcIbDropPage`.
- **jit/0169**: `JITC::emit32` inline in `jitc.h` (the `emitAssure(4)` call only when the fragment is nearly full),
  `rcPrepare` over the set bits of the operand mask (was all 32 GPRs), `arm_try_encode_imm12` without the rotation
  loop for values up to 0xff. Same emitted code.
- `gen_smc_elf.py` case 6: a routine of three blocks that fall through into each other (one run, plus the runs its
  taken branches start), its second and third blocks rewritten 24 times and called with every taken/not-taken
  pattern. Passes on the interpreter (check_series) and under the Linux armhf JIT (kit and new, on MiSTer2).

### Tried and dropped (by profile)

- **Cut a run at the changed block** (§10 "Next": keep the blocks before the changed word, the last kept block falling
  through into a per-word dispatch stub, relinked once translated again). No effect: dropped words/s and Finder time
  unchanged (116 vs 115 s). Counters showed why: every one of the 4,400 run kills/s was a single-block run (runs end
  in an unconditional branch; multi-block kills 0/s); the changed word was the run's first word 62 % of the time
  (mean offset 2.5 words). The emulator rewrites whole blocks, it does not patch the end of a long run.
- **Reuse dropped run slots** (so a churned page never reaches the 255-run whole-page drop). Worse: that whole-page
  drop is what frees the native code of dropped runs; without it the 16 MB translation cache filled, page evictions
  went from 9 to 288/s and translation from 66 k to 84 k instructions/s (Finder 116 s, no gain).

### Profile after (rt5 = final, profile fw `c5387f9d`, t 20–90 s; kit `b067bb27` in the same window)

| | kit | rt5 |
|---|---|---|
| guest ops/s | 12.4 M | **14.0 M** |
| C share of core #1 | 59 % | 50 % |
| `jitcIbDropPage` | 9.4 % | — (whole-page destroys only) |
| `jitcPartialDrop` (now with the IB probes) | 6.3 % | 4.9 % |
| `emit32` / `rcPrepare` / `asmMOV` | 5.3 / 4.0 / 3.7 % | — (inline) / 2.5 / 4.8 % |
| partial drops/s, translated insns/s | 4.1 k, 61 k | 4.9 k, 79 k (more of Starting Up in the same time) |
| page destroys/s, evictions/s | 32, 9 | 38, 10 |
| Finder, profile build | 126 s | **105 s** |

Left on top: `jitcPartialDrop` 4.9 % (inlined `jitcIbDropWords` included: 11 words × recorded EA pages × 9 tables of
probes per drop, an estimated ~2.5 % at L2 latency; the rest is the loops over up to 255 runs and links),
`asmMOV` 4.8 % (the rotation loop for values above 0xff), `ppc_effective_to_physical` 3.1 % (stores into code pages
through the slow path, 86 k/s: jit/0167's area), `platform_sync_icache` 3.1 %.

### Combined build on jit/0167 (installed in both kits, 2026-11-30)

0168/0169 refreshed onto 0167 (90 patches, zero offset/fuzz). Combined fw rt6 (0165–0169): jitrom **`e509014c`**,
lock-step `19f0fa40`, profile `f72bf213`. `check_series` pass; lock-step clean, 100 M each, on 9.2.2 (MiSTer1) and 8.6
(MiSTer2). Quick A/B vs kit `b4c8e730`, warm-up kit boot first, all clean Shut Down, derr 0, no DFA alert:

| | warm-up | K | N | N | K |
|---|---|---|---|---|---|
| 9.2.2, MiSTer1 | 202 | 202 | 181 | 186 | 202 |
| 8.6 `nv/vB1_10.bin`, MiSTer2 | 115 | | 100 | | 115 |

9.2.2 mean 183.5 s vs 202 s, the same as 0168–0169 alone (183.8 s): 0167 adds nothing measurable here. Installed as
`macg3/main/jitrom.bin` on both boards (docs/boards.md).

### Next

- `arm_try_encode_imm12` in O(1) (the trailing-zero count gives the rotation; only windows that wrap round bit 31
  need the loop): same results as the loop for all 2^32 values (host check). `asmMOV` is 4.8 % here. Ready as a
  patch in the session notes folder (`jit-smc-retrans_0170_imm12.patch`), not on the board yet.
- `jitcIbDropWords` probes 9 tables per word; a per-page mask of the contexts that filled IB slots for it would make
  that one or two.
- Stores into the code pages' data words (86 k/s) still take the slow store path with a full
  `ppc_effective_to_physical`: jit/0167's code-page store path should cover it.
- The rest is the 68k emulator writing new blocks (4,900 runs a second, 11 words each, executed few times): only a
  cheaper translation or interpreting a block for its first executions helps there.

## 13. jit/0170–0171 follow-ups and the remaining 8.6 0xB1 gap (2026-11-30)

Branch `claude/jit-smc-followups` (on main bbf286b). Base for comparison: kit `e509014c` (jit/0165–0169).

- **jit/0170**: `arm_try_encode_imm12` without the rotation loop (a fitting value is `imm8 << tz`, tz even; only
  windows that wrap round bit 31 still loop). Same result as the loop for all 2^32 values (host check), so the same
  emitted code.
- **jit/0171**: a client page remembers which IB tables `jitcIbFill` put its code in (`ibctx`), and
  `jitcIbDropWords` / `jitcIbDropPage` probe only those (were: the untranslated table and all 8 contexts).

Builds: rt7 = + 0170 (jitrom `93111f82`, prof `69e84496`); rt8 = + 0170 + 0171 (jitrom `c120a8c7`, lock-step
`ec554342`, prof `c2dd96d2`). `check_series` rt8 pass (92 patches, 79 warnings). `boot_lockstep.sh` rt8 clean, 100 M
each, 9.2.2 (MiSTer1) and 8.6 (MiSTer2).

### Profiles (8.6 `nv/vB1_10.bin`, MiSTer2, 2 kHz, t 20–100 s after OF `ok`)

| | kit (p6) | rt7 (p7) | rt8 (p8) |
|---|---|---|---|
| guest ops/s | 12.5 M | 13.3 M | 13.5 M |
| `asmMOV` | 7.9 % | 3.3 % | 3.4 % |
| `jitcPartialDrop` (with the IB probes) | 4.5 % | 4.6 % | 4.2 % |
| Finder, profile build | 116 s | 111 s | 111 s |

### Results (product builds, one board.lock per boot, all clean Shut Down, derr 0, no Disk First Aid alert)

The Finder time comes from `lowmem` polled every 5 s, so 95 / 100 s are neighbouring poll steps.

| Boot | kit `e509014c` | rt7 (0170) | rt8 (0170 + 0171) |
|---|---|---|---|
| 8.6 `nv/vB1_10.bin`, MiSTer2 (chains d, e; warm-up 101 not counted) | 100, 100, 100, 100 | 100, 100 | 101, 95, 95, 95 |
| 9.2.2, MiSTer1 (chain d; warm-up 182 not counted) | 182, 181 | 181, 181 | 181, 182 |

0170 alone: no measurable change on either boot (the profile build's gain is mostly the profiling counters' share
of the translator). 0170 + 0171: one poll step (≤ 5 s) earlier in 3 of 4 8.6 0xB1 boots, nothing on 9.2.2. A small
gain on the SMC-heavy boot only; both patches are cheap and emit the same code.

### What is left of the 8.6 0xB1 gap (100 s vs ~70 s with the template NVRAM)

rt8 profile, t 20–100 s, by kind (share of core #1): **translation 28 %** (emitters, `rcPrepare`, `gen_*`,
`platform_sync_icache` 3.5 %), stores into code pages through the slow path + MMU 5.8 %, SMC/partial-drop
bookkeeping 5.7 %, dispatch 4.6 %, interpreter fallbacks 1.1 %, profiling-only 2.5 %; translated code ~50 %.
77 k guest instructions are translated a second, nearly all of them again after the 68k emulator rewrote the block
(4.8 k single-block runs a second, ~11 words each). So the next cost is translating the emulator's freshly written
blocks, and there is no small fix for it: it needs either a much cheaper translator for short-lived code or
interpreting a block for its first few executions before translating it (§9). Not attempted here.

Seen on the way, not changed: `jitcDebugLogNewInstruction` and `jitcDebugLogAdd` are called for every translated
instruction although logging is off (0.5 %; an early return on `gDebugLog` would remove it).

## 14. jit/0172–0174: interpret new code on SMC-hit pages first (2026-11-30)

Branch `claude/jit-retrans-gap-ae3d3c` (work), merged through `claude/epic-proskuriakova-d2c4e9`. Base for
comparison: kit `c120a8c7` (jit/0165–0171, §13).

- **jit/0172**: `jitcDebugLogNewInstruction` / `jitcDebugLogAdd` are skipped when logging is off (§13, 0.5 %).
- **jit/0173** (profiling builds only): entries per translated run (`ClientPage::runExec`); killed runs are filed by
  entry count and by content hash (`[PROF] runkill`, `[PROF] recur`). On the 8.6 `nv/vB1_10.bin` boot to the Finder
  the words of killed runs were in runs entered once 40 %, 2–3 times 28 %, 4–7 11 %, 8–15 8 %, 16+ 13 %; only 7 % of
  retranslated runs matched a killed run's words (0.4 % at the same address), so a content-hash cache was dropped.
- **jit/0174**: on a RAM page an SMC or icbi drop has hit (`gJitcSmcPage`), the dispatcher interprets an entry with
  no translation for its first `gJitcHeatN` (default **8**) arrivals and translates it at the next
  (`ppc_jitc_interp_block`: straight on until npc or MSR changes, an instruction the dispatcher must see, the page
  end or 64 instructions; it refetches every word, so stores into the block are seen; instructions retire like a
  block's). Arrivals are counted per word in `ClientPage::heat[1024]`; a partial drop, a store into untranslated
  words and a page destroy reset the counts, so rewritten code starts cold again. Not in lock-step builds.
  Tuning: mailbox cfg word **`0xA8`** = N + 1 (`g3core run … --cfg 0xa8=9`), bit 31 = every RAM page counts as
  SMC-hit (test), N ≥ 255 interprets for ever; on the Linux build `MACG3_JIT_HEAT` takes the same value.

Development builds (box `~/w/rg*`): rg2 counted arrivals in a 4096-slot direct-mapped table; rg4 refused a slot held
by a recently seen cold entry (to stop two cold entries resetting each other) and gave most of the gain back (Finder
117 s prof vs rg2 96 s); rg5 = per-word counts in the client page; rg5b/rg6 = 0174 also retires the instructions of an
interpreted block before the testelf exit host-call (testelf-only path; the diff set's instruction counts were short
by 1–63 before).

Builds: **rg6** = 0172–0174, jitrom **`c60f9084`**, lock-step `ce361cb7`, prof `ed52b58b`. Rebuilt from the merge
branch on pristine PearPC 2e27a1f (box `~/Development/MacG3-mg`, `~/w/mg1`): `a5da5ef8` / `c6cdf2bc` / `f88572f8`,
which differ from rg6 only in the `__FILE__` strings (`/home/nshearman/w/mg1/` vs `w/rg6/`, 8 bytes); with that path
substituted all three md5s equal rg6's. `check_series.sh last` (mg1): 0 offset/fuzz, 11/11, test_bcl/div/smc PASS,
J1-U 364 cases match GNU as, fpu_ieee 60000 vectors 0 failures, 79 `-Wall` warnings (as before).
Linux JIT (mg1 armhf `jitc_armv7` testelf, MiSTer2 `jr/diffi.sh`, REGS and instruction count vs the generic core):
jitrc diff set **60/60** and the SMC ELF (`test_smc.cfg`) rc 0 with `MACG3_JIT_HEAT` unset-equivalent 0 (default
N = 8 on SMC-hit pages), `0x80000009` (interpret first on every page) and `0xffffffff` (interpret for ever).

### Results (kit `c120a8c7` vs rg6, ABBA `K K rg6 rg6 K K rg6 rg6 K`, one board.lock per boot, all clean Shut Down)

| Boot | kit `c120a8c7` | rg6 `c60f9084` |
|---|---|---|
| 8.6 `nv/vB1_10.bin`, MiSTer2 (chain f2) | 100, 101, 100, 100, 100 | **80, 80, 80, 80** |
| 9.2.2, MiSTer1 (chain f1; kit boot 1 had a Disk First Aid alert, 232 s, not counted) | 182, 182, 182, 181 | **171, 176, 171, 171** |
| Mac OS X 10.1, MiSTer2 (`osx.sh`, `-v`) | — | 906 s run, Shut Down after 51 s (the rg3 586 s Shut Down did not recur) |
| Lock-step (`jitromls`), 100 M | — | 8.6 (MiSTer2) and 9.2.2 (MiSTer1) clean |

Heat (rg2, 8.6 vB1_10 single boots): kit 101, N = 3 86, N = 8 80, N = 16 80 s; 9.2.2 N = 8 and N = 16 both 176 s.
Profile (8.6 vB1_10, prof fw, to the Finder): 116 → 96 s; translated instructions 6.40 M → 1.51 M; 1.60 M blocks /
13.3 M instructions interpreted (8.3 per block); C share 45 → 37 %.

### Interpret-all (cfg bit 31) and a harness gotcha

The rg3/rg4 "interpret-all" boots that seemed to take 120 s to OF `ok` and then freeze (`c2.sh`, `c3.sh`, and
`f2.sh`'s `f2_all_rg6`) never ran: they passed `--cfg 0x80000009` without the `OFF=` part, g3core printed
`g3core: --cfg OFF=VAL` (in `run.1.log`) and did not start core #1; 120 s is `run_main.sh`'s OF wait, and the
STOPPED state / guest pc in the log were left from the previous boot. (The rg4 collision-refusal change was a
response to that and was itself backed out in rg5.) Scripts fixed on MiSTer2 (`jr/f2.sh`, `c2.sh`, `c3.sh`;
originals `*.orig`); no repo script used the bad form.

With `--cfg 0xa8=0x80000009` bit 31 is honoured: the firmware prints `[MacG3] JIT: new code on every RAM page
interpreted 8 times first`, and the rg6 prof fw (8.6 vB1_10, MiSTer2, `jr/p6all`) shows interp_first 1.78 M blocks /
14.0 M insns and `xlate_entry` 119 k, against 1.60 M / 13.3 M and 154 k without it (rg5 prof `jr/p5`; rg6 differs
only on the testelf path). Finder 101 s prof (96 s without), product fw 79 s (`f2_all_rg6b`, 80 s without), clean
Shut Down. The difference is small because code on pages without SMC mostly runs far more than 8 times, so
interpreting its first 8 arrivals costs little; entries reached fewer than 9 times are never translated.

## 15. Mac OS X 10.1 on rg6: profile, IDE/DMA, and jit/0175 (2026-11-30)

Request: profile Mac OS X on rg6 (kit `c60f9084`, jit/0165–0174), look at CPU and IDE, and answer whether the IDE
supports DMA. Board MiSTer2, kit core and `run_main.sh` (`4bf8db3a`), `OS=osx BARGS=-v`, hps_io IDE0 (not `g3disk`).
Script `jr/oxp.sh` (board; repo copy `sw/g3cpu/tests/osx_prof.sh`): one boot under `board.lock`, `tools/dsamp` from OF `ok`, `wake_shot.sh` every ~15 s from
150 s, with `PROF=1` the 2 kHz sampler + `profdrain` + doorbell-5 reports at 60/150/300/450/560 s. Menu bar / Dock
times are **seconds after OF `ok`** (the guest reaches OF `ok` 35 s after start on this path), first screenshot
showing it (~15 s apart; `sw/g3cpu/tools/osx_mbdock.py`, checked by eye). Every run took the fast path (`DMA_CNT` ≈ 0x37xxxx at 202 s)
and ended in a clean Shut Down (41–57 s).

### Kit rg6 on OS X

| Run | Disk cache | Menu bar | Dock | Disk service (to the Dock) |
|---|---|---|---|---|
| k1 (`RESTORE=1`) | cold | 386 s | 463 s | 26.6 s (5.8 %) |
| k2, k3, k4 (no restore, after a boot) | warm | 370, 371, 372 s | 433, 434, 434 s | 21.1–21.9 s (4.8–5.0 %) |
| (disk_ddr vosxa, kit `e509014c`, `RESTORE=1`) | cold | 382 s | 462 s | 26.4 s |

rg6 changed nothing on OS X (its interpret-first only acts on SMC-hit pages; OS X has few SMC drops, 8/s). The
second boot of a restored image is ~30 s faster to the Dock, only ~5 s of it disk service, so A/B runs below use warm
boots without a restore.

### Where the time goes (p1: profiling fw `ed52b58b`, 2 kHz, dsamp; menu bar 458 s, Dock 551 s)

Phases by guest activity (dsamp t after OF `ok`; rates from `p.cnt`):

| t (s) | What | Guest ops/s | Core #1 | Bus (MMIO) | Disk |
|---|---|---|---|---|---|
| 0–3 | OF, `0 bootr -v` | 27 M | | 1.1 % | — |
| 3–20 | BootX loads the kernel + kext cache through OF: **PIO**, 10.3 k one-sector reads in 11 s | 43 M | JIT 76 %, `bm_mister_read` 5.6 % | **6.8 %** (235 k accesses/s, IDE0) | 3.7 s service (33 % of 11 s) |
| 20–120 | xnu start, kexts, `-v` text | 25–30 M | JIT 73 % | 0.7–1.5 % | 4.0 s |
| 120–300 | SystemStarter, WindowServer | 8–12 M | **C 46 %**: `jitcGetOrCreateClientPage` 7.5 % | 2.9 % (Rage Pro) | 12.2 s |
| 300–458 | loginwindow, Finder (menu bar at 458) | 8.0 M | **C 50 %: `jitcGetOrCreateClientPage` 14.3 %**, `jitcMmuContext` 3.4 % | 0.3 % | 6 s |
| 458–551 | Dock | 5.5 M | C 61 % | 0.1 % | |

Whole run to the Dock (551 s, 619 s capture): 8.14 G instructions; translated code 54.7 %, C 45.3 %.

- **Translation churn** is the late-boot cost: 35 k guest instructions translated per second (43–57 k/s after
  300 s), 222 page creates/s and as many client-page evictions (the 16 MB translation cache is full from ~120 s;
  `evict` 137 k over the run, `smc_drop` only 5 k). Emitters (`asmMOV`, `rcPrepare`, `asmLDRw_cpu`, `gen_ls`,
  `ppc_gen_opc`, …) + `platform_sync_icache` ≈ 10–12 % of core #1.
- **`jitcGetOrCreateClientPage` 10.2 % overall, 14–16 % after 300 s.** The lookup itself is one load; the time is
  `jitcTlbPurgeWrites`, inlined into page creation: every new client page scans all 17 soft-TLBs × 1024 entries
  (272 KB, far beyond L1) for write entries of the page. ~0.4 ms per create × 220–430 creates/s. Fixed by jit/0175.
- MMU / privileged ops (rates over the run): `mtsr` 6.8 k/s (2.6 k unchanged), address-space switches (`sr_change`)
  4.3 k/s, `tlbie` 119/s, MSR context switches (`tlbf_msr`) 7.8 k/s, exception table switches 1.2 k/s, soft-TLB fills
  128 k/s; `jitcMmuContext` 2.7 %, `ppc_effective_to_physical` 2.4 %, `jitcTlbInvalidatePage` 1.6 %.
- Exceptions (per second over the run): system call 0xC00 708, decrementer 0x900 298, DSI 0x300 110, external
  0x500 51, ISI 0x400 30, FP unavailable 13. Small.
- Interpreter fallbacks 564 k/s (349 M): `mtmsr` slow path 53 M, `lwarx` 16.5 M, `stwcx.` 14.6 M, `dcbt` 11.1 M,
  `divwu` 10.1 M, `icbi` 6.1 M, `mfspr` 4.2 M, `dcbst` 4.1 M, `mtsrin` 4.1 M; cheap per call (§7), `ppc_set_msr` +
  `ppc_opc_mtmsr` + `jprof_interp` ≈ 2–3 %.
- **MMIO**: 12.0 M bus accesses, 8.1 s of bus time (1.3 % of the run, 0.68 µs average). By device (doorbell
  reports): IDE0 PIO data/status in BootX (3.45 M), Rage Pro registers during WindowServer (4.4 M in 150–300 s, the
  "other" block), Heathrow interrupt controller (~0.4 M), IDE0 DBDMA channel 11 programming (~13 k per 150 s), Cuda
  VIA, BMAC. Not a cost after 300 s (0.1–0.3 %).
- Before OF `ok` (not in the profile window): **12.7 M accesses to IDE1** (`F3021xxx`, the empty channel) and 3.8 M
  to the audio-out DBDMA channel. The 8.6/9.2.2 path makes 142 IDE1 accesses and reaches OF `ok` after 8 s; the
  OS X path (`nvram_osx.bin`, Apple's OF 2.0f1 patch in nvramrc, `boot-device ide0`) takes 35 s. Below.
- Disk wait: 17.7 k requests, 100 k sectors (49 MB, 1 k writes) to the Dock; 21–22 s service warm, 26.6 s cold.

### IDE: does it use DMA?

**Yes, Mac OS X uses DMA; only the boot loader reads by PIO.**

| Phase | Mode | Evidence (k2, dsamp + seam counters) |
|---|---|---|
| BootX (3–14 s after `0 bootr`) | PIO, READ SECTORS, **1 sector per command** | 10,318 requests, all 1 sector; ~365 IDE register accesses per sector (256 data reads + task file + status polls); `DMA_CNT` does not move |
| xnu, HeathrowATA (from ~20 s) | **multiword DMA** (READ/WRITE DMA through DBDMA channel 11) | DBDMA bytes = sector bytes (48.0 MB vs 48.8 MB); ~9 IDE register accesses per request; ch-11 registers programmed; IDE0 timing register `0x25102100` after boot (DMA timing field set) |

xnu's commands (requests merged where the drive split a command at its 16-sector buffer): ~5,800 to the Dock, 887
writes; 2,210 × 16 sectors, 1,811 × 8, 471 × 32, 390 × 1, 213 × 64 — mostly 4–8 KB pages and clusters, a median
5.8 ms of guest time between requests (the guest is not waiting back-to-back on the disk).

Would IDE changes help?

- **UDMA**: no. The Heathrow ATA cell (and Darwin's HeathrowATA / Linux's pmac driver for it) only does PIO and
  multiword DMA; UDMA came with KeyLargo. And `ata.v` moves DMA data at DBDMA speed whatever mode is selected: the
  timing register is stored and ignored.
- **Larger transfers / bigger drive buffer** (`BUF_SECTORS` 16 → 64): merges ~1,540 split requests, saving their
  fixed handshake (~0.1–0.15 ms each): **~0.2 s**.
- **The limit is hps_io**: ~0.26 ms + 0.18–0.22 ms per sector on MiSTer2 (docs/disk_ddr.md), the same for IDE0 and
  SCSI, 21–27 s of service to the Dock (≤ 5–6 %, an upper bound since the guest overlaps much of it). No IDE-side
  change touches that; only a faster host path (deferred DDR path) or a warm page cache does.
- **Multi-sector PIO for BootX**: BootX reads through OF's ata-disk package, one READ SECTORS per sector; IDENTIFY
  already offers READ MULTIPLE (word 47 = 16) but OF does not use it, and OF/BootX are not ours to change. An RTL
  read-ahead (fetch the next sectors into the buffer while the guest drains the current one) could hide part of
  BootX's 3.7 s of service: **≤ 2–3.7 s**, needs an `ata.v` change and a core build.

### jit/0175: purge write entries only from the soft-TLBs that hold one

`jitcTlbFillW` (the only place a write entry is made) sets the current table's bit in a per-RAM-page mask
(`gJitcTlbWMask`, 4 bytes per page, 128 KB for 128 MB); `jitcTlbPurgeWrites` scans only the tables whose bit is set
and clears the mask. A stale bit (entry overwritten, table cleared or reused) only costs a scan. Lock-step builds
make no write entries, so their mask stays empty, as their purge found nothing before.

Build ox1 = rg6 + jit/0175 (box `~/w/ox1`, repo copy `~/Development/MacG3-ox` = main a871d46 + the patch): jitrom
**`e27ef4e0`**, lock-step `92d3a801`, prof `21a1f7b2`.

Profile after (p2, prof `21a1f7b2`, same script): menu bar **423 s** (p1 458), Dock **488 s** (p1 551).
`jitcGetOrCreateClientPage` is gone from the top; t 300–458 C 44 % (p1 50 %), guest 8.9 M ops/s (8.0 M); page
creates 454/s (317/s: more guest work done). Top C now: `jitcMmuContext` 4.1 %, `ppc_new_pc_common` 3.2 %,
`platform_sync_icache` 2.5 %, `ppc_effective_to_physical` 2.3 %, emitters.

### Results (product fw, MiSTer2, warm boots, no restore, order k2 · n1 k3 k4 n2, one board.lock per boot)

| Boot | kit `c60f9084` | ox1 `e27ef4e0` |
|---|---|---|
| OS X 10.1 menu bar (s after OF `ok`) | 370, 371, 372 | **340, 340** |
| OS X 10.1 Dock | 433, 434, 434 | **386, 386–401** (n2: Dock strip drawn at 386, icons at 401) |
| OS X disk service to 440 s | 21.1–21.9 s | 21.9–22.5 s |
| 9.2.2, MiSTer1 (K ox1 ox1 K) | 171, 172 | 171, 171 |
| 8.6 `nv/vB1_10.bin`, MiSTer2 (K ox1 ox1 K) | 80, 80 | 80, 80 |

OS X: **−31 s to the menu bar (−8 %), −33 to −48 s to the Dock (−8 to −11 %)**. Nothing measurable on 9.2.2 (its
boot creates few pages once the extensions are in).

### Correctness (ox1)

| Check | Result |
|---|---|
| `check_series.sh last` (box, `~/w/ox1/cs`) | 0 offset/fuzz, native 11/11, test_bcl/div/smc PASS, J1-U 364 cases match GNU as, fpu_ieee 60000 vectors 0 failures, 79 `-Wall` warnings (unchanged) |
| `boot_lockstep.sh` 9.2.2 (MiSTer1), `jitromls_ox1` | 100 M instructions, 32.37 M blocks checked, clean |
| `boot_lockstep.sh` 8.6 (MiSTer2), `jitromls_ox1` | 100 M instructions, 32.36 M blocks checked, clean |
| OS X / 8.6 / 9.2.2 boots | all clean Shut Down (Cuda POWER_DOWN), no fault, `derr` 0 |

Encoder untouched (no golden changes); the patch changes no emitted code. **Installed as the kit firmware on both boards (2026-11-30, `main/jr/fw_install_ox1.sh`, old fw `backup/jitrom_c60f9084.bin`).**

### Ranked list of what is left on OS X (estimates against the ~386 s ox1 Dock)

1. **OF `ok` on the OS X path: 35 s vs 8 s** on 8.6/9.2.2, with 12.7 M IDE1 accesses in between (OF polling the
   empty channel). Not the status value: one OS X boot with `--cfg 0xa4=1` (firmware turns an IDE status read of
   0 into 0x7F, an empty bus with the DD7 pull-down; e1, kit fw) still reached OF `ok` after 35 s (Dock 446 s).
   What OF waits for there is open: a device-access trace of IDE1 before `ok` (the ring firmware does not log ATA;
   a profiling capture started at core load would show the loop). Up to ~27 s per OS X boot (~7 %) if it is a
   timeout the model can satisfy.
2. **Translation-cache capacity**: 220–450 client-page evictions/s and 43–57 k instructions translated/s after
   120 s with only 8 SMC drops/s, i.e. working set > 16 MB of translations. A larger TC (e.g. a second region in the
   unused guest-RAM tail at `0x30000000` when RAM = 128 MB, which needs an executable mapping) or smaller
   translations: translation + icache sync ≈ 12–15 % of core #1 late in the boot; maybe −20 to −40 s.
3. `jitcMmuContext` + `ppc_effective_to_physical` + `jitcTlbInvalidatePage` ≈ 8 %: address-space switches 4.3 k/s
   and soft-TLB fills 128 k/s; a per-context fill cache or cheaper context lookup, −10 to −20 s.
4. Disk: hps_io service 21–22 s warm (cold +5 s); IDE changes ≤ 0.2 s (bigger buffer) or ≤ 2–4 s (BootX read-ahead
   RTL). Not worth it alone.
5. `mtmsr` slow path (53 M fallbacks), `lwarx`/`stwcx.`, `dcbt`, `divwu` fallbacks: ~2–3 %, a few seconds.

## 16. OS X path: OF `ok` 35 s → 6 s (empty IDE1 bus, 2026-11-30)

Cause (MiSTer2, OF-only boots `jr/ide1/of.sh`, kit fw `e27ef4e0`): not the nvramrc. `nvram_ab_false.bin` with only
`boot-device ide0/disk@0:3` (or `ide1/…`) reaches `ok` after 35.7 s; with `/AAPL,ROM` 5.6 s; `nvram_osx.bin` with
`use-nvramrc? false` 35.7 s. Profiling fw: ~455 k reads/s of IDE1 `+0x30` from OF primitive `xb@` (`ff80af58`). OF
code (virtual `ff800000` = guest phys `0x400000`, bl-threaded) disassembled from a RAM dump: the ROM's heathrow-ata
FCode, per bus, `probe-bus` = `0 set-drive-select reset-ata-bus` (device control 0x0E, 30 ms, 0x02, 30 ms), then,
only when the boot path starts with `ide`, `identify-bus`: `7530 set-timeout begin` error = 1, sector count = 1,
sector number ≤ 1, (drive/head & 0x0F) = 0 `… or timeout? until`. Only the 30 000 ms timeout gives "no device", so an
empty bus costs 30 s (a real Beige G3 has its CD-ROM on ide1). After the loop: cylinder 0x14/0xEB → ATAPI, else ATA,
and a `disk` node is made; no further I/O. `probe-bus` runs before nvramrc (an nvramrc patch of ide1's
`identify-bus` literal had no effect). `--cfg 0xa4=1` (status 0x7F) cannot help: status is not tested.

Fix (firmware, `bus_bm.cc` `ide1_snoop`): after a device control write with SRST to IDE1, error / sector count /
sector number read 1 until the next task-file write (device-like reset signature); `--cfg 0xac=1` turns it off.
Drivers that select a unit, write test patterns or issue a command write the task file first and still see an empty
bus. fw `id1` (box `~/w/id1`, ox1 tree + fix): jitrom `87572361`, ls `e8a3be4f`, prof `a8616549`.

| OF-only, `nvram_osx.bin` | OF `ok` |
|---|---|
| id1 | **5.88 s** |
| id1 `--cfg 0xac=1` | 36.04 s |

| OF-only, `nvram_ab_false.bin` (8.6/9.2.2 path) | 5.64 s (kit 5.63 s) |

Boots (kit = ox1 `e27ef4e0`):

| Check | Kit | id1 |
|---|---|---|
| 8.6 vB1_10, MiSTer2: Finder | 80 s | 80 s |
| 9.2.2, MiSTer1: Finder | 171 s | 171, 171 s |
| OS X 10.1 (MiSTer2, warm, `-v`): OF `ok` after start | 35 s | 6 s |
| OS X: menu bar / Dock, s after OF `ok` (clean pair kc2 / id1c) | 341 / 403 | 339 / 401 |

So a full OS X boot is ~30 s shorter and nothing after `ok` changes (xnu does not see an IDE1 device). Earlier
pairs (id1a 340/402, kc 339/401, id1b 404/451) ran while 257 MB of RAM dumps filled MiSTer2's `/tmp` (id1b also
followed kc's unclean shutdown, i.e. an fsck boot); kept out of the table. check_series: 0 offset/fuzz, 11/11,
bcl/div/smc, J1-U 364, fpu_ieee 0 failures, 79 warnings. Lock-step `jitromls` id1 `e8a3be4f`: 9.2.2 (MiSTer1) and 8.6
(MiSTer2) 100 M instructions clean.

Tools: `jr/ide1/of.sh` (board, OF-only boot to `ok` then `g3core stop`; `PROF=1` adds the 2 kHz sampler and
doorbell-5 reports every 4 s). The ATA register reads of a whole boot can be seen per guest PC in the profiling
firmware's `[PROF] ls pc` lines.

## 17. jit/0176–0177: translation cache capacity and address-space switches (2026-12-01)

Profile p2 (prof build of the jit/0175 kit, OS X 10.1 boot, MiSTer2) ranked two JIT costs that grow with OS X's
working set:

- **Translation cache bytes.** `evict` ≈ `page_destroy` (≈ 130 k by 560 s after OF `ok`): fragments run out, not
  client pages. Translation is ~24 ARM words (97 B) per PPC instruction, so 16 MB holds ~170 k guest instructions.
- **Context misses.** ~135 `tlb_flush`/s (300–450 s). Each miss reuses a JitcAs slot and cleared both soft-TLBs
  (2 × 1024 entries), the ITLB and the 16384-entry IB hash in full. The host-PC histogram puts the IB clear loop
  (`jitcMmuContext`+0x1e0) at ~2.6 % of all samples, `jitcTlbClear` 0.76 %.

**jit/0176** (32 MB TC, 2048 client pages). B/BL reach ±32 MB, and fragment links and patched block links are plain
B, so one TC can be at most 32 MB. The old 16 MB at 0x26000000 sits inside the firmware carve-out with no room to
grow, so the TC moves to **0x38000000–0x39FFFFFF**, above the 256 MB guest RAM maximum (RAM ends at 0x38000000). No
RTL or HPS user maps that range: Rage Pro VRAM is 0x3C000000, and g3core/g3disk stay below 0x38000000. The old
16 MB goes to the heap (27 → 43 MB, `fw.ld` and `memmap.h`) for 2048 client pages (~26 MB). JITC_EVICT_FRAGS 4096 (2 MB,
still 1/16 of the TC). The firmware prints `heap: N KB free` after the CPU line (prof build: 13700 KB). On Linux the TC
is still an anonymous RWX mmap; nothing there touches 0x38000000.

**jit/0177** (reset a reused context from a log of its fills). Each context logs the soft-TLB slots (256 per table)
and IB-hash slots (512) filled while it was current, saturating at cap+1. A reused context then invalidates only the
logged slots (and drops their IOC entries), and falls back to the full clear when a log ran over. The same reset
serves `jitcIbFlush` and the IB-generation mismatch path. Prof builds count the resets of each kind (`[PROF] as_reset
ib log N all N tlb log N all N`).

Builds (box `~/w/tc`, rebased on main 1e64648 = kit id1): **tc1** = 0176: jitrom `cc5dfbdc`, ls `32ba5b9e`, prof
`40bb8c41`. **tc2** = 0176 + 0177: jitrom **`2aac6100`**, ls `c8b7f923`, prof `c8f17cc8`. check_series last: 0
offset/fuzz, 11/11, bcl/div/smc, J1-U 364, fpu_ieee 0 failures, 79 warnings. Lock-step tc2: 9.2.2 (MiSTer1) and 8.6
(MiSTer2) 100 M clean. Linux JIT (tc2 armhf testelf, MiSTer2 `jr/diffi.sh`): jitrc diff set 60/60 and SMC ELF rc 0
at `MACG3_JIT_HEAT` 0, 0x80000009 and 0xffffffff. MiSTer2 hung (no ping) at 07:13, right after the 0x80000009 run;
the 0xffffffff run later passed under `ulimit -v 300 MB` with MemAvailable logged per cfg, and the board stayed up.
MiSTer2 also hung at 00:59 and ~02:30 that night, not in our runs, so the cause is open.

Profile, tc2 vs p2 (cumulative at 560 s after OF `ok`):

| Counter | kit 0175 (p2) | tc2 |
|---|---|---|
| page_create | 130228 | 33802 |
| evict | 129427 | **32546** (−75 %, none after 450 s) |
| tlb_flush (context misses) | 46466 | 39268 |
| as_reset from the log (IB / TLB) | — | 29486 of 40259 / 63650 of 78536 |

A/B (kit = id1 `87572361`, warm, no restore, one board.lock per boot, all clean Shut Down):

| Boot | kit | tc2 |
|---|---|---|
| OS X 10.1, MiSTer2 (`jr/oxp.sh`, `-v`): menu bar, s after OF `ok` (15 s shots) | 318–333, 318–333 | **258–273, 258–273** |
| OS X: Dock | 378–393, 379–394 | **289–303, 288–303** |
| OS X: guest Shut Down after the power key | 41, 41 s | 36, 36 s |
| 9.2.2, MiSTer1: Finder | 176 (first boot after a power cycle), 171 s | 172, 171 s |
| 8.6 vB1_10, MiSTer2 (after power cycle, no lock-step): Finder | 80, 79 s | 80, 80 s |

So OS X reaches the Dock ~90 s sooner (−23 %) and the menu bar ~60 s sooner. 9.2.2 and 8.6 are unchanged.

**Lock-step jam.** After its 100 M summary, the lock-step firmware leaves the mailbox at `state RUNNING` with a frozen
heartbeat (161 on MiSTer1, 162 on MiSTer2) and ignores `g3core stop`. run_main.sh a3acdd70 refuses to boot while it
says RUNNING, so every later boot failed until a power cycle (MiSTer1 03:27). `boot_lockstep.sh` now retries the stop
for 20 s before every core load and at the end, and exits 98 with `$TAG/stop_failed.txt`. The board `jr/lsc.sh` stops
the chain when it sees that file, which caught MiSTer2 at 08:45 before any boot ran into it. The firmware fix (state
EXITED after the summary, or answering stop) landed as jit/0178, §18.

## 18. jit/0178: lock-step firmware parks on `g3core stop` (2026-12-01)

Symptom (MiSTer1 03:27, MiSTer2 08:45): after a bare-metal lock-step run (`boot_lockstep.sh`, `jitromls_*.bin`) the
mailbox said `state RUNNING heartbeat 161/162`, `g3core stop` "did not take", and `run_main.sh` (a3acdd70) /
`boot_lockstep.sh` refused every boot until a power cycle.

Cause: the firmware never hung. A diagnostic lock-step build with dispatcher/bus breadcrumbs in the mailbox self-test
words (MiSTer1 `jr/lsfix/d1`) kept dispatching to the end; the heartbeat moves ~4 per 20 s, so 160-162 is just where it
stands after the 900 s window (every older `ls922_*` run ended the same way). The JIT calls `cpu_platform_poll`
(heartbeat, doorbell) every 2^20 retired instructions: ~25 ms at full speed, ~5 s in lock-step (~0.19 M instructions/s).
`g3core stop` waits 200 ms, then holds core #1 in reset (dmesg `did not park ... resetting core #1`), and the mailbox
keeps the last state the firmware wrote, RUNNING. The guards read only that word. Earlier lock-step runs did the same
forced reset; nothing checked the state after it until 2026-12-01.

Fix: with `MACG3_JIT_LOCKSTEP` on bare metal the poll runs every 2^12 instructions (~20 ms in lock-step). Product,
profiling and Linux lock-step builds keep 2^20: the standard firmware is byte-identical (be8 `ae8f5b2b`, le
`a9e1b534` with and without the patch, same box paths). Lock-step be8 `398cc3c4` (le `9f9c1cf8`).

`run_main.sh`: when the state still reads RUNNING after its `g3core stop`, it compares the heartbeat over 2 s and reads
MPUMODRST (`g3core info`): heartbeat moving = refuse (exit 1, as before); frozen + core #1 held in reset = stale state
from a forced stop, boot anyway; frozen and not in reset = "core #1 jammed (heartbeat frozen)", exit 2.

MiSTer1 (`jr/lsfix/t1.sh`, under `board.lock`): new lock-step fw 600 s on 9.2.2 = 100 M instructions clean, parked
STOPPED, no `did not park` in dmesg, same rate (112 M in 600 s); kit `run_main.sh` 9.2.2 boot straight after (OF ok
8 s, guest Shut Down at the end); old `jitromls_id1` 150 s left the stale RUNNING and the new `run_main.sh` booted
through it.
Follow-ups (done 2026-12-02, g3fix): `do_stop` in `sw/kernel/g3mem/g3core.c` writes STOPPED to the mailbox once core
#1 is held in reset if the state still reads RUNNING/PAUSED (forced reset, or a run this module load did not start;
BOOTING, FAULT and EXITED are left alone; the ioctl's `state` still reports what it saw before the reset). The
`g3core` tool's `stop` does the same after the ioctl, so the new tool fixes it with the kit's older `g3mem.ko` too.
`boot_lockstep.sh` in the repo was already the newest board version (= MiSTer1; MiSTer2 has the ec5043a one, which
skips the start check unless the MacG3 core is loaded); its `stopped()` now does run_main's check: heartbeat frozen
over 2 s + held in reset = stopped, frozen and not in reset = jammed (exit 98); FW optional, default
`main/jitromls_tc2ls.bin`; KIT default the main kit (`macg3_main_922.mgl`). MiSTer1 test (`main/jr/g3fix/test.out`):
`jitromls_id1` forced resets with kit tool+module (stale RUNNING, script counts it stopped, rc 0), new tool (STOPPED),
new module + kit tool (STOPPED); tc2ls parks normally (STOPPED, no `did not park`).

## 19. jit/0179–0189: dispatcher, block links out of the page, IB hash (2026-12-02)

HANDOFF §6.00 "JIT speed, next round", items 1 (dispatcher / block chaining) and 4 (small fixes). Branch
`claude/gallant-ramanujan-263eff`, base main 2caf21f (kit fw tc2 `2aac6100`). Box tree `~/Development/MacG3-jc`,
builds `~/w/jc/j<N>` (`build_jc.sh`: jitrom, lock-step, prof, armhf testelf). Board runs from
`/media/fat/macg3/jc/` (copies of the kit files, `sw/g3cpu/tests/jc/{setup,step,ab,ls,diffi}.sh`; A side
`jc/fw/jitrom_K.bin` = copy of kit `2aac6100`, NET=0, 8.6 from `nv/vB1_10.bin` as in §12–§17, no RESTORE).

### What the profiles said (tc2 prof `c8f17cc8`, 2 kHz, t 5 s to the Finder; OS X `jr/ox/tc2p`)

| | 9.2.2 | 8.6 vB1_10 | OS X 10.1 |
|---|---|---|---|
| C dispatcher entries | 77 k/s | 41 k/s | 45 k/s |
| … target already in the IB hash (limit, interrupts, MSR changes, same-page jumps at the limit) | 46 % | 73 % | 40 % |
| … IB conflict / empty | 23 % / 31 % | 24 % / 2 % | 6 % / 52 % |
| dispatcher C (`ppc_new_pc_common`, `jitcIbFill`, `jitcNewPC`, `jitcMmuContext`, poll, `ppc_link_c`, …) | ~9.5 % | ~7 % | ~6 % |

- `jitcNewPC`'s ~10 % in §9 included the translator (inlined into it); since rg6/tc2 the dispatcher itself is what is left.
- jit/0179 (prof only) counts every IB-hash exit by kind. 9.2.2 to the Finder (3.88 G instructions): direct exits out
  of the page + page end **180 M hits**, blr **163 M**, bctr 21 M, isync 1.5 M; 8.6: 100 M / 89 M / 14 M. About **one
  hash probe per 11 guest instructions**, nearly all hits; the same-page jumps are patched B links already (jit/0121).
- 9.2.2's empties: a changed BAT ~90 times a second (IBAT and DBAT alike, 18,547 each) dropped every context
  (`as_hit` 0, `tlb_flush` 66/s): every IB hash refilled through the C dispatcher.
- `ppc_link_c` 0.6–0.7 %: it walked the target page's fragment list before seeing that the slot was linked already
  (every link-limit return of a linked jump).
- Item 4 as listed: `arm_try_encode_imm12` O(1), the `jitcIbDropWords` context mask and the debug-log early return
  were already in main (jit/0170, 0171 `ibctx`, 0172). Code-page data stores (§12's 86 k/s) go through jit/0167's
  `jitcLsFast` (8.6: `ls_fast_code` 48.7 k/s, no EA→PA walk): nothing left to do there.

### Changes

| Patch | What |
|---|---|
| 0179 | prof builds: IB-hash exits by kind (`[PROF] exit <kind> hit/slow/link`), changed BATs (`[PROF] bat_changed`) |
| 0180 | `dcba`/`dcbf`/`dcbst`/`dcbt`/`dcbtst` emit no code (their interpreter functions are no-ops) |
| 0181 | `divwu`/`divw` (OE = 0) call a C helper with r0/r1 instead of a whole interpreter fallback |
| 0182 | `ppc_read/write_effective_word` first try the current soft-TLB (lwarx/stwcx. and the other fallbacks) |
| 0183 | `mtmsr` with POW inline (cleared as `ppc_set_msr` does; same interrupt check as EE 0 → 1) |
| 0184 | dispatcher: a target in the current IB hash is returned without the code EA→PA, `jitcNewPC`, `jitcIbFill`; `ppc_link_c` walks fragments only when the slot changes |
| 0185 | a changed DBAT drops only the data soft-TLBs (contexts and IB hashes stay) |
| 0186 | IB hash two-way (8192 sets × 2, same 128 KB): inline probe + 2 instructions |
| 0187 | linked exits count down `jit_link_budget` (one load and compare less on every linked jump and hash exit) |
| 0188 | **direct exits out of the page and the page end link through a cache in the site**: literals {EA, IB tag, code}; per-table IB tags change whenever a table may lose an entry, so the cache is as valid as the hash with no unlink bookkeeping; refreshed by data stores on a hash hit |
| 0189 | a changed IBAT drops only the IB/code-TLB entries of its old and new block |

Not done: a return-address stack for `blr`. After an unconditional `bl` the run ends, so the return point is translated
later and its native address is not known at the call; a RAS would need the same probe-and-refresh as the hash, with
a push on every call, for no fewer instructions. blr stays on the (now two-way) hash: 98–99 % hits.

### Builds

`~/w/jc/j6` = jit/0179–0189 on main 2caf21f: jitrom **`afa94aca`**, lock-step `c0b22faa`, prof `bcf753f6` (armhf testelf
built alongside). Intermediate product builds for the 8.6 bisect: j2 (to 0184) `d61f8546`, j3 (to 0186) `fc193aa1`,
j4 (to 0187), j5 (to 0188) `4e46b3b7`. `check_series.sh last` (to 0186; the later patches touch only the JIT): 0
offset/fuzz, 11/11, bcl/div/smc PASS, J1-U 364, fpu_ieee 60000/0, 79 `-Wall` warnings (as before).

### Profiles after (prof `bcf753f6`, same windows and day as the tc2 ones above)

| | 9.2.2 tc2 | 9.2.2 j6 | 8.6 tc2 | 8.6 j6 |
|---|---|---|---|---|
| C dispatcher entries | 77.2 k/s | **53.3 k/s** | 41.1 k/s | **31.3 k/s** |
| … IB conflicts | 17.7 k/s | **2.3 k/s** | 9.9 k/s | **1.2 k/s** |
| … IB empty | 23.9 k/s | 15.8 k/s | 0.9 k/s | 1.2 k/s |
| dispatcher C (the functions listed above) | 9.3 % | **3.8 %** (+ `jitcTlbInvalidatePage` 1.2 %, was 0.5 %) | ~7.5 % | **3.1 %** |
| C share of core #1 | 28.7 % | 24.9 % | 34.0 % | 22.3 % |
| direct exits out of the page through the link cache | — | **95 %** (169 M of 178 M) | — | **97 %** (115 M of 118 M) |
| interpreter fallbacks | 87 k/s | 75 k/s | 52 k/s | 40 k/s |
| soft-TLB fills | 66 k/s | — | 55 k/s | 23 k/s |

- 9.2.2's remaining empties: it changes an IBAT ~75 times a second; 0189 keeps the entries outside the two blocks
  (empties 2.1 M → 1.4 M to the Finder vs j5), the rest are in the toggled block.
- `jitcTlbInvalidatePage` doubled because the contexts now survive (before, the BAT flushes left most of them unused,
  so tlbie skipped them): 205 tlbie/s × 8 contexts × a 1024-slot group scan. A per-context page filter would cut it.
- Profiling builds are not good boot timers for 8.6 and OS X: the 8.6 j6 prof boot reached the Finder at 114 s (tc2
  prof 91 s, j1 97 s) and OS X j6 prof at menu bar 395 / Dock 442 s (tc2 and j1 prof 323 / 368 s), while the product
  builds below are faster than the kit. Not understood (the profile shows a different, longer early phase with more
  spinning); the product A/B is the measure.

### Results (product fw, same board and day, one board.lock per boot, NET=0, no RESTORE, kit core `5da5003c`)

A = `jc/fw/jitrom_K.bin` (kit tc2 `2aac6100`), B = j6 `afa94aca`. Every boot ended in a clean Shut Down (Cuda
POWER_DOWN), no Disk First Aid alert.

| Mac OS 9.2.2, MiSTer1, Finder (s) | K | j6 | j6 | K | K | j6 | j6 | K | mean |
|---|---|---|---|---|---|---|---|---|---|
| `jc/r/922_ab6_*` | 171 | 167 | 167 | 171 | 171 | 166 | 166 | 171 | K **171.0**, j6 **166.5** |

**−4.5 s (−2.6 %)**. Guest Shut Down 20–26 s with j6 (26 s every kit boot).

| Mac OS 8.6 `nv/vB1_10.bin`, MiSTer2, Finder (s) | K | j6 | j2 | j4 | K | j5 | j3 | j6 | K | j2 |
|---|---|---|---|---|---|---|---|---|---|---|
| `jc/r/86_ab6_0K`, `86_bis_*` | 85 | 75 | 79 | 75 | 80 | 75 | 75 | 74 | 80 | 80 |

Kit **81.7** (85, 80, 80), j6 **74.5** (75, 74): **−7 s (−9 %)**, flat at 75 from j3 on (j2 = to 0184: 79–80;
j3 adds 0185–0186, the two-way hash). The kit's 66–90 s spread did not show up today (80–85 s).

| Mac OS X 10.1, MiSTer2 (`-v`, 15 s shots, s after OF `ok`) | K | j6 | j6 | K |
|---|---|---|---|---|
| menu bar | 257 | 230 | 227 | 257 |
| Dock | 287 | 260 | 257 | 287 |

**−28.5 s to the menu bar and to the Dock (−10 %)** (shots every 15 s, so ±15 s per boot; both pairs agree).
Guest Shut Down 36 s on both.

### Correctness

| Check | Result |
|---|---|
| `boot_lockstep.sh` j5 9.2.2 (MiSTer1) | 100 M instructions, 32.37 M blocks, clean |
| `boot_lockstep.sh` j6 9.2.2 (MiSTer1) / 8.6 (MiSTer2) | 100 M, 32.35 M / 32.37 M blocks, clean; parked STOPPED |
| Linux armhf JIT j6 (`jc/diffi.sh`, MiSTer2): jitrc diff set, REGS + instruction count vs the generic core | **60/60** at `MACG3_JIT_HEAT` 0 and 0x80000009; SMC ELF rc 0 at both |
| `check_series.sh last` (to 0186) | pass, 79 warnings |
| all A/B and profile boots (22 product, 9 prof) | clean Shut Down, no fault |

Lock-step builds keep the old exits (no IB hash, no link cache, no tag_w), so they check 0180–0183, 0185, 0187 and
0189's code paths but not the link cache or the two-way probe; those are covered by the Linux JIT diff set (which
runs them, hash and link cache included, with exact instruction counts) and the boots.

### Next

- 9.2.2's IBAT toggling (~75/s, the IB empties left) and tlbie's 8-context group scan (1.2 %): a per-context filter
  of the EA pages each context has IB entries for would make both cheaper.
- blr (~0.8–1 M/s) and bctr stay on the hash; HANDOFF item 2 (OS X context misses) and 3 (68k emulator retranslation)
  are the larger costs now. Translated code is 75–78 % of core #1.
- Why the profiling builds boot 8.6 and OS X slower with j6 than with tc2 (product builds are faster) is open.

## 20. jit/0190–0198: address-space contexts, BATs, tlbie, interpret-first threshold (2026-12-03)

HANDOFF §6.00 "JIT speed, next round", round 2: OS X context cost (item 2), tlbie, 9.2.2's IBAT toggles, the 68k
emulator's short-lived code (item 3). Branch `claude/jit-speed2`, base main 5eea18b (kit fw j6 `afa94aca`, core
`48501ecf`). Box tree `~/Development/MacG3-js`, builds `~/w/js/<v>` (`build_js.sh` = §19's `build_jc.sh` with the
paths changed). Board folder `/media/fat/macg3/js/` on both boards (`sw/g3cpu/tests/js/`: §19's jc scripts; `step.sh`
now passes `KIT=/media/fat/macg3/js`, since `run_main.sh` runs from `$KIT`; `HEAT=n` / `ab.sh` `K@n` set the
interpret-first threshold through mailbox cfg 0xA8). A side `js/fw/jitrom_K.bin` = copy of kit `afa94aca`, same
folder, script and core for both sides, `DISK=ddr` (run_main default), NET=0, 8.6 from `nv/vB1_10.bin` as in §12–§19.

### What the profiles said (j6 prof `bcf753f6` of §19, and jit/0190's counters)

j6, OS X 10.1 to t = 440 s after OF `ok` (Dock ~442 s in the prof build): C 26.5 % of core #1; `jitcTlbInvalidatePage`
2.6 %, `ppc_new_pc_common` 2.4 %, `ppc_effective_to_physical` 1.4 %, `jitcMmuContext` 0.9 %, `jitcIbFill` 0.6 %,
`jitcIbClear` 0.4 %; 25.6 k IB-hash empties a second against 67 context misses a second. 9.2.2 to the Finder:
`jitcIbatChanged` 1.7 %, `jitcTlbInvalidatePage` 1.2 %, 15.8 k IB empties/s. 8.6 vB1_10 to the Finder: translation
~3.5 % and SMC handling ~2 % of core #1 (§13's 28 % went with jit/0172–0174).

jit/0190 (prof builds only) adds: for each IB miss of the dispatcher, whether another live context holds the EA with
the same segment register; for each context miss, whether its SR set was seen before and how many SRs the closest
cached context shares; tlbie scans and the scans that dropped something; each changed BAT word with its value.
Prof d1 (`1bf34136`):

- **9.2.2**: only 3–4 SR sets. The NanoKernel turns **IBAT0/1 and DBAT0/1 off (0/0) and back on to the same values**
  (I/D BAT0 `ffc0007f`/`ffc00043` = the ROM at FFC00000, I/D BAT1 `6800001f`/`fff00003` = the 68k emulator at
  68000000) 1,689 times to the Finder (~16/s), 8 BAT words each way. Each write dropped the 68k emulator's and the
  ROM's IB entries (most of the IB empties) and reset every context's soft-TLBs (80,470 log resets).
- **OS X** (450 s): 38.6 k context misses, **94 % of them SR sets seen before** (evicted; 1,024+ distinct sets).
  The closest cached context shared **15 of 16 SRs in 66 %** of the misses, 12 in 18 %: xnu runs the kernel with its
  own SR0–3, SR7 shared, the current process's segments in SR4–15 and the copy-in window in SR14. **56 % of the
  14.6 M IB empties were EAs another live context held with the same SR** (the kernel's code in segment 0, refilled
  for every kernel context). tlbie: 551 k IB group scans, 10 % with an entry to drop.

### Changes

| Patch | What |
|---|---|
| 0190 | prof builds: context-miss classes, IB misses another context could serve, tlbie scans/hits, BAT values (`[PROF] ctx …`, `[PROF] batv …`, `[PROF] ctx retarget`) |
| 0191 | tlbie scans the IB group and bumps the IB tag only in contexts whose **EA page filter** has the page (set by `jitcIbFill`, cleared with the table; bumped even with no hit: a link cache may hold an entry a fill pushed out) |
| 0192 | **the BATs are part of a context's key** (16 SRs + 8 IBAT + 8 DBAT words): a BAT write leaves the context as mtsr does; turning BATs back on finds the old context intact. Replaces 0185/0189's per-write drops |
| 0193 | **16 contexts** (was 8; ~1.3 MB of the 13.7 MB free heap); the jit/0175 write-entry mask has one bit per context |
| 0194 | a context miss **retargets the LRU victim**: with equal BATs only the entries of segments whose SR differs are dropped (soft-TLBs, I/O entries, code TLB, IB hash, from the fill logs; per-table segment masks skip segments with no fill) |
| 0195 | interpret-first threshold (jit/0174) **8 → 32** |
| 0196 | **TC eviction drops the evicted pages' own IB entries** instead of `jitcIbFlush` (which reset every context's IB hash at its next use) |
| 0197 | EA page filter 4096 → 16384 bits |
| 0198 | the filter keeps a bit per **eighth of the page**: tlbie and evict drops scan only those 128-slot (1 KB) pieces of the page's 1024-slot group (set bits 6–8 = EA bits 9–11 ^ 21–23, `jitcIbEighth`) |

Not done: a VSID-tagged second-level fill cache for `ppc_effective_to_physical` (OS X: 48 k soft-TLB fills/s, 93 %
of them cold in the context, not conflicts; the walk + PTE reads are ~1.5 % of core #1); a cheap first-pass
translator for the 68k emulator's code (0195's threshold took the measurable part, below).

### Builds

`~/w/js/<v>` on main 5eea18b: d1 = 0190 (prof `1bf34136`); t2 = 0190–0194 (jitrom `53ea9d41`, ls `c839e611`, prof
`481fcdfa`); t3 = + 0195 (`76592e45`); t4 = + 0196 (`cdad998d`); t5 = + 0197 (`c4f070ec`); **t6 = 0190–0198: jitrom
`885d553e`, ls `11314a7a`, prof `291165ea`** (armhf testelf alongside). The prof-only `jprof_as_sr` copied 0192's
32-word key into the report's 16-word buffer (host prefetch abort in `prof_report` at the OS X 60 s doorbell, t2
prof); fixed in 0192 (product and lock-step builds never had that code).

### Interpret-first threshold (kit fw `afa94aca`, heat through mailbox cfg 0xA8, one board.lock per boot)

| Mac OS 8.6 vB1_10, MiSTer2, Finder (s) | 8 | 32 | 64 | 8 | 32 | 64 | 16 | 128 | 16 | 128 |
|---|---|---|---|---|---|---|---|---|---|---|
| `js/r/86_heat_*`, `86_heat2_*` | 77 | 72 | 72 | 77 | 71 | 72 | 77 | 77 | 78 | 77 |

9.2.2 (MiSTer1, kit fw): heat 32 162, 162 s vs 161 s at 8: no effect. jit/0195 sets 32.

The 16/128 runs came ~1 h after the 8/32/64 ones. Re-check after the user installed the Internet tools on the 8.6
disk (16:14, which changes the boot): kit K@32 77/77 s vs K 76/77 s (`86_heat3`), i.e. no gain from the threshold on
that disk; K/t6 on it (`86_ab7`, `86_ab8`, MiSTer2 hung once in between and was power-cycled): K 77, t6 77, t6 77, K 77 s.
The 8.6 result below (−5 s) is for the disk before the install; with the Internet tools installed t6 and the kit
reach the Finder at the same time.

### Profiles after (prof builds; OS X to t = 440 s after OF `ok`, counters at the 450 s doorbell; 9.2.2 to the Finder)

| OS X 10.1 (MiSTer2) | j6 + 0190 (d1) | t3 (to 0195) | t4 (+ 0196) | t6 (to 0198) |
|---|---|---|---|---|
| context misses (`tlb_flush`) | 38,609 | 17,739 | 17,395 | **16,099** (16,055 retargets) |
| IB empties | 14.60 M | 7.93 M | 5.25 M | **4.98 M** |
| … of them held by another context, same SR | 56 % | 61 % | 72 % | 72 % |
| global IB flushes / context IB resets (`ibgen`) | 353 / 925 | 340 / 4,843 | 0 / 0 | **0 / 0** |
| C dispatcher entries | 25.6 M | 19.2 M | 16.7 M | **16.2 M** |
| tlbie IB scans (hits) | 551 k (53 k) | 387 k (104 k) | 789 k (130 k) | 564 k (111 k) |
| guest instructions by 450 s | 10.22 G | 10.45 G | 10.76 G | **11.08 G** |
| C share of core #1, t < 440 s | 26.5 % (j6) | 24.3 % | — | **21.6 %** |

OS X t6, C functions (t < 440 s): `jitcTlbInvalidatePage` 2.0 % (j6 2.6 %), `ppc_new_pc_common` 1.3 % (2.4 %),
`ppc_effective_to_physical` 1.1 % (1.4 %), `jitcMmuContext` 0.8 % (0.9 %), `jitcIbClear` gone (0.4 %), `jprof_ib_miss`
1.2 % (jit/0190's own cost, prof builds only). The empties left are mostly the first use of the kernel's code in each
kernel context (tables are per context); each costs one C dispatcher round trip (~0.9 % of core #1 in all).
tlbie: xnu's kernel code and user text share EA bits 12–27, so a tlbie of a user page still drops the kernel's
entries of that EA page in every kernel context (architecturally it must ignore the segment).

| Mac OS 9.2.2 to the Finder (MiSTer1) | d1 | t2 (to 0194) | t6 |
|---|---|---|---|
| IB empties | 1.41 M | 0.30 M | **0.13 M** |
| soft-TLB log resets (BAT writes) | 80,470 | 10 | 10 |
| tlbie IB scans | 130,561 | 8,820 | 4,864 |
| C dispatcher entries | 10.43 M | 9.27 M | 9.91 M (+ heat 32's interpreted blocks) |
| `jitcIbatChanged` / `jitcTlbInvalidatePage` | 1.2 % / 1.1 % | — | — |
| C share of core #1 | 24.6 % | 22.1 % | 22.8 % |

### Results (product fw, same folder/script/core both sides, one board.lock per boot, DISK=ddr, NET=0, no RESTORE)

A = `js/fw/jitrom_K.bin` (kit j6 `afa94aca`), B = t6 `885d553e` (t2/t5 where marked). Every boot ended in a clean
guest Shut Down (Cuda POWER_DOWN).

| Mac OS 9.2.2, MiSTer1, Finder (s) | t6 | K | K | t6 | t6 | K | mean |
|---|---|---|---|---|---|---|---|
| `js/r/922_ab6_*` | 155 | 162 | 161 | 156 | 155 | 162 | K **161.7**, t6 **155.3** |

**−6.3 s (−3.9 %).** Same day, same board: K 167/162 vs t2 157/154 (`922_ab2`), K 163 vs t5 156/156 (`922_ab5`).

| Mac OS 8.6 `nv/vB1_10.bin`, MiSTer2, Finder (s) | K | t6 | K | t6 | K | t6 | mean |
|---|---|---|---|---|---|---|---|
| `js/r/86_ab6_*` | 77 | 72 | 77 | 72 | 77 | 72 | K **77.0**, t6 **72.0** |

**−5 s (−6.5 %)**, all of it jit/0195 (kit fw at heat 32: 72/71 s, above).

| Mac OS X 10.1, MiSTer2 (`-v`, ~15 s shots, s after OF `ok`, `osx_mbdock.py`) | K | t6 | t6 | K |
|---|---|---|---|---|
| menu bar | 236 | 222 | 220 | 237 |
| Dock | 268 | 254 | 252 | 269 |
| guest Shut Down after the power key (s) | 98 | 37 | 36 | 36 |

**−15.5 s to the menu bar and to the Dock (−5.8 %)** (shots every ~15 s; both pairs agree). The kit's 98 s Shut Down
was a one-off (36 s on the second K boot).

### Correctness

| Check | Result |
|---|---|
| `check_series.sh last` (0190–0198) | 0 offset/fuzz, 11/11, bcl/div/smc PASS, J1-U 364, fpu_ieee 60000/0, 81 `-Wall` warnings (the 2 above §19's 79 are in 0187/0188's `asmDispatchRel`/encoder, not this series) |
| `boot_lockstep.sh` t2 (0190–0194) 9.2.2 / 8.6 | 100 M instructions, 32.35 M / 32.36 M blocks, clean |
| `boot_lockstep.sh` t6 9.2.2 (MiSTer1) | 100 M, 32.35 M blocks, clean, parked STOPPED |
| `boot_lockstep.sh` t6 8.6 (MiSTer2) | first run stopped at block 22.74 M (73 M instructions), as did the kit's j6 lock-step fw `c0b22faa` at the same block (below); **re-run 100 M, 32.35 M blocks, clean**; t2 on the same disk also 100 M clean |
| Linux armhf JIT t2 and t6 (`js/diffi.sh`, MiSTer2) | jitrc diff set **60/60** at `MACG3_JIT_HEAT` 0 and 0x80000009; SMC ELF rc 0 at both |
| A/B and profile boots (9.2.2 ×17, 8.6 ×16, OS X ×11) | clean Shut Down, no fault (the one t2 prof fault was the prof-only report bug, fixed in 0192) |

**8.6 lock-step mismatch (pre-existing, intermittent).** Between the t2 lock-step (clean, 13:58) and the t6 one
(16:21) the user installed Apple's Internet tools on the 8.6 disk (`macos86_scsi.img`), which changes the boot. With
that disk the t6 run and the kit's j6 lock-step firmware stopped at the same ROM block, while t2 (16:41) and a second
t6 run (16:57) ran 100 M clean; it depends on timing. The stop (`ff80b5e8`, IR = DR = 1, 73 M instructions in): the
interpreter took an ISI (SRR1 0x40000000, no PTE) fetching the block, while the JIT's dispatcher still had a code
translation for page `ff80b000`. Likely cause, not checked: the 750's `tlbie` invalidates a whole TLB congruence
class (EA bits 12–17; Mac OS flushes its TLB with a 64-page `tlbie` loop), while the JIT's `tlbie` drops only the
exact EA page from the soft-TLBs, code TLBs and IB hashes, so a translation can outlive its PTE. Follow-up: §21.

### Next

- tlbie congruence-class semantics (the intermittent 8.6 lock-step stop above): drop the class from the soft-TLBs and code TLBs
  (16 + 4 slots a context), and IB entries of the class, without a 128 KB scan per tlbie.
- OS X: the per-context first fills of shared kernel code (72 % of the IB empties left, ~0.9 %), tlbie's kernel-entry
  drops for user pages (2.0 %), and a VSID-tagged second-level fill cache for `ppc_effective_to_physical` (~1 %).
- 9.2.2: IB conflicts (0.65 M to the Finder) now outnumber empties (0.13 M).

## 21. jit/0199: tlbie drops the TLB congruence class; tlbie cost on OS X (2026-12-04)

HANDOFF §6.00 follow-up of §20: the 8.6 lock-step stop at ROM `ff80b5e8` (suspected tlbie congruence-class
semantics) and tlbie's 2.0 % of core #1 on OS X. Branch `claude/jit-tlbie-class` on main `ca090e1`. Box tree
`~/Development/MacG3-tc`, builds `~/w/tc/<v>` (`build_tc.sh`, §20's `build_js.sh` with the paths changed; `TESTELF=1`
adds the armhf JIT testelf). Board folder `/media/fat/macg3/js/` (§20), A = `js/fw/jitrom_t6.bin` (kit `885d553e`).

### The 750's tlbie

The 750's (and 7400's) TLBs are 2-way, 64 sets indexed by EA bits 12–17; `tlbie` invalidates the whole set, whatever
the rest of the EA. jit/0153–0198 dropped only the exact EA page (bits 12–27, any segment) from the soft-TLBs (1024
slots, EA bits 12–21), code TLBs (256 a PR, EA bits 12–19) and IB hashes (16384 entries; a page's entries sit in one
1024-slot group, spread over 8 eighths), so a translation of another page of the set could outlive its PTE.

**The 8.6 stop is not shown to be this.** A diagnostic lock-step build (`jitromls_dg2.bin`, not in the series:
on every tlbie it logs the code-TLB entries of the set, other than the page, whose page-table PA no longer matches)
ran 100 M clean on 8.6 (MiSTer2) and 9.2.2 (MiSTer1), 1,290 tlbies each, **0** such entries; the stop did not recur
in any run since §20 (dg, dg2 ×2, c1/c2/c4 ×N, all 100 M clean). It stays intermittent and unexplained; another
candidate: a PTE removed **without** a tlbie, which a 750 would not notice either (its TLB keeps the entry) but the
lock-step interpreter (a pure page-table walk, no TLB) does, i.e. a lock-step artefact.

### jit/0199

- tlbie drops the set's **16 slots of each soft-TLB, 4 of each code TLB** and the I/O entries of the set, in each
  context that **filled something of the set since its last tlbie** (a 64-bit mask per context, set by
  `jitcTlbNoteFill` and the new `jitcItlbNoteFill` from `ppc_code_pa`).
- IB entries: each context **lists per set the EA pages (with PA) it filled IB entries for** through the page table
  (not IBATs; 16 a set, a full list drops its oldest page's entries). tlbie drops the IB entries of its own EA page;
  the other listed pages of the set, **including the same page offset in other segments**, are walked in the page
  table again (read only; one walk per SR and page for all contexts) and keep their entries while they translate to
  the same PA (a 750 would load the same translation again).
- The lists replace jit/0191–0198's EA page filter + IB group scan in tlbie (the filter stays for the eighths of a
  page drop), and the IB tag (link caches, jit/0188) moves only when entries went. `jitcIbFill` skips the list
  search while it fills the page it listed last.
- Prof builds: `[PROF] ctx tlbie class walks … drops …, class list evictions …, TLB class drops …`.

Steps measured on the way: c1 = class semantics with exact-page IB scan kept; c2 = list-based IB handling; c3 = + the
per-context set mask; c4 = + the last-page shortcut (= jit/0199).

### OS X 10.1 profile (MiSTer2, prof builds, t < 440 s after OF `ok`, counters at the 450 s doorbell, same morning)

| | t6 (kit) | c2 | c3 | **c4** |
|---|---|---|---|---|
| C share of core #1 | 21.14 % | 20.64 % | 20.39 % | **20.43 %** |
| `jitcTlbInvalidatePage` | 2.03 % | 0.89 % | 0.58 % | **0.58 %** |
| `jitcAsIbDropPage` (new) | — | 0.35 % | 0.35 % | 0.34 % |
| `jitcIbFill` | 0.31 % | 0.56 % | 0.59 % | 0.54 % |
| tlbies | 72.4 k | 72.3 k | 72.4 k | 72.4 k |
| tlbie IB scans (with a hit) / exact-page drops | 563 k (111 k) | 93 k | 92 k | 91 k |
| class walks / pages dropped by them | — | 1.12 M / 131 | 1.14 M / 1,389 | 1.15 M / 131 |
| class list evictions | — | 12.9 k | 14.1 k | 15.2 k |
| contexts with set slots dropped | 16 a tlbie | 16 | 5.5 | 5.5 |
| IB empties | 4.87 M | 4.71 M | 4.79 M | 4.79 M |

t6 spent its tlbie time on scans that found nothing (80 %, same-offset kernel pages: xnu's kernel code and user text
share EA bits 12–27) and on the cache misses of 16 contexts; c2's per-tlbie cost (~54 µs) was the set slots of all
16 contexts, which c3's mask cut to the ~5.5 that had filled the set.

### Builds

`~/w/tc/<v>`: c2 jitrom `9bf8f920` / ls `85546715` / prof `c708c6ea`; c3 `153fce1d` / `01ca9e0b` / `0ba9ff93`;
**c4 = jit/0199: jitrom `fda60a55`, ls `4bd8e53e`, prof `2b63d5ab`** (armhf testelf `~/w/tc/c4t`, `js/linux/ppc-c4`).
The committed patch differs from the c4 build in comment and commit text only.

### Results (product fw, `js/` folder, one board.lock per boot, DISK=ddr, NET=0; A = t6 `885d553e`, the kit)

| Mac OS 9.2.2, MiSTer1, Finder (s, 5 s polls) | t6 | c4 | c4 | t6 | t6 | c4 | mean |
|---|---|---|---|---|---|---|---|
| `js/r/922_c4_*` | 150 | 155 | 154 | 149 | 154 | 150 | t6 **151.0**, c4 **153.0** |

No measurable change (pairs split both ways, spread ±3 s; 9.2.2 does ~1,300 tlbies per 100 M instructions).

| Mac OS X 10.1, MiSTer2 (`-v`, shots every ~15 s, s after OF `ok`, `osx_mbdock.py`) | t6 | c4 | c4 | t6 | t6 | c4 |
|---|---|---|---|---|---|---|
| menu bar | 219 | 219 | 204 | 219 | 219 | 203 |
| Dock | 235 | 235 | 235 | 235 | 235 | 235 |
| guest Shut Down after the power key (s) | 36 | 36 | 36 | 36 | 36 | 36 |

Not slower: the Dock lands in the same 15 s shot in all six boots; c4 reached the menu bar one shot earlier in 2 of 3.
The profile's −0.7 points of C (≈ −1 % of core #1's time) is below the shots' resolution.

### Correctness

| Check | Result |
|---|---|
| `check_series.sh last` (c2, c3, c4) | 11/11, bcl/div/smc PASS, J1-U 364, fpu_ieee 60000/0, 81 `-Wall` warnings (unchanged) |
| `boot_lockstep.sh` 9.2.2 (MiSTer1): c1, c2, c4; dg2 | 100 M instructions, clean (each) |
| `boot_lockstep.sh` 8.6 (MiSTer2): c4 ×2; dg, dg2 | 100 M instructions, clean (each) |
| Linux armhf JIT (`js/diffi.sh`, MiSTer2) c2 and c4: heat 0 and 0x80000009 | 60/60, SMC ELF rc 0 |
| A/B and profile boots (9.2.2 ×6, OS X ×10) | clean Shut Down, no fault |

Test scripts: `run_main.sh FINDEREND=n` (OS 8/9 runs end n s after the Finder, 5 s polls), `js/step.sh` uses 20
(8.6 ~2 min, 9.2.2 ~3.3 min a boot) and ends OS X at 330 s (Dock ~235–270 s); `boot_lockstep.sh STOPAT=n` ends once the
firmware logs n × 100 M clean (`js/ls.sh`: 1; ~10 min instead of 15). `g3core log` drains the firmware's log, so
`boot_lockstep.sh` appends every read to `fwlog.txt`.

**Installed 2026-12-04 (user OK):** `main/jitrom.bin` = c4 `fda60a55` on both boards (backup
`main/jitrom_885d553e.bin`), `main/jitromls_c4.bin` the lock-step default (`jr/boot_lockstep.sh`, with STOPAT and the
log-append fix; old copy `jr/boot_lockstep_077806cb.sh`). The kit `run_main.sh` (MMIDLE) was left as it was.

### Not done

- A per-slot valid bitmap for the soft-TLBs/code TLBs (tlbie would touch only valid slots of the set, ~2 lines
  instead of 40 per context).
- The class walks: 1.1 M walks (16 a tlbie after the shared memo) dropped ~0.1 % of the pages; a cheaper check
  (e.g. a page-table write watch) could skip most of them.
- §20's list: per-context first fills of shared kernel code, VSID-tagged fill cache.
## 22. jit/0210–0215: code density, CR flags, the GPR cache across branches (2026-12-04)

HANDOFF §6.00 "JIT speed", round 3: the 68k emulator's short-lived code (item 3), code generation (item 5), and why 8.6
on its current disk (Internet tools installed, `nv/vB1_10.bin`) gained nothing from round 2. Branch
`claude/funny-boyd-46667d`, base main ca090e1 (kit fw t6 `885d553e`, core `48501ecf`). Box tree `~/Development/MacG3-s3`,
builds `~/w/s3/<v>` (`build_s3.sh` = §20's `build_js.sh`, paths changed). Board folder **`/media/fat/macg3/s3/`** on both
boards (not `j3/`: MiSTer1 has an unrelated one); scripts `sw/g3cpu/tests/s3/` = §20's js scripts plus: `step.sh` OS
**`86t`** (8.6 with the kit's NVRAM template instead of vB1_10), a **FINDER2** time (s after OF `ok`, `lowmem` every 0.5 s
as in `docs/main_mister.md`; run_main's FINDER is a 5 s tick), and profiling boots **dump the 32 MB translation cache**
(`memdump 38000000 2000000` → `tc_finder.bin`) at the Finder doorbell. A side `s3/fw/jitrom_K.bin` = kit t6, same folder,
script and core both sides, DISK=ddr, NET=0, MMIDLE=20 (kit default). Patch numbers from 0210 (the JIT tlbie session
keeps 0199–0209).

### Measuring translated code: `tools/tcprof.py`

The profiler samples the host PC; with the TC dumped at the same moment each JIT-code sample can be decoded to the ARM
word it hit. `tcprof.py <prefix> <tc.bin>` classifies them (guest GPR / CR / XER / LR / CTR / other CPU-state loads and
stores off r11, soft-TLB, guest memory, literals, branches, ALU), `--dis N` prints the hottest windows. A sequence-level
pass (the working script, not committed) attributes samples to the known emitted sequences (CR insert, hash exit,
interpreter fallback, inline load/store, link budget, the profiling counters).

t6 prof (`291165ea`), 9.2.2 to the Finder (MiSTer1, t 5–195 s), share of core #1:

| | t6 |
|---|---|
| translated code | 76 % |
| … profiling builds' own in-code counters (run entries, exit kinds) | **~13 %** |
| … CR field inserts + `bc` CR reload/tst + other CR/XER loads/stores | ~7 % |
| … other guest GPR loads/stores (J5 cache misses, flushes) | ~9 % |
| … IB-hash exits (blr, bctr, xpage slow probe) | ~7 % |
| … interpreter-fallback code (mostly load/store slow paths after soft-TLB conflicts) | ~6 % |

- The profiling builds' counters are ~13 % of core #1 by themselves: why prof boots reach the Finder later than product
  builds (§19's open question).
- Samples spread evenly over rarely-run words (slow paths, the interpreter prologue), as code fetched from L2/DDR does:
  translated code is bound by I-cache and L2 misses, so its size matters as much as its instruction count. Each inline
  load/store carried ~25 words of slow path between its fast path and the next instruction, each conditional branch its
  whole taken exit (48 words for a branch out of the page with §19's link cache), each compare an 11-word CR insert.
- 9.2.2's soft-TLB is direct-mapped on EA bits 12–21, so RAM at 0x00xxxxxx, the 68k emulator at 0x68xxxxxx and the DR
  emulator's code cache at 0x69xxxxxx alias: 1.9 M conflicts to the Finder, each a load/store through the interpreter.
  Not changed here (the tlbie session's 0199 works on the same slots); follow-up.

### Short-lived code and the 8.6 question (targets 1 and 3)

t6 prof, 8.6 vB1_10 (MiSTer2, Finder 88 s prof, t 5–85 s): JIT code 70 %; guest time in the 68k emulator (0x68000000)
62 %, the DR emulator's code cache (0x69010000–0x6901E000, §12) 14 %. Short-lived code costs **~11 % of core #1**:
translation 3.9 %, SMC bookkeeping 1.5 %, interpret-first ~5–6 % (2.89 M blocks / 24 M instructions to the Finder,
mostly inside `ppc_new_pc_common`'s interpreter loop). The 9.2.2 boot spends ~2 % on it.

Why 8.6 gained nothing from round 2: the boot is CPU-bound (the prof build, ~13 % slower, reaches the Finder ~11 s later;
no wall-clock wait, no single spin; disk service 0.57 s for 3,441 requests), but round 2's work (contexts, BATs, tlbie)
is 9.2.2 and OS X work, and the interpret-first threshold that gave the old disk −5 s is flat on the new one (heat 8/32
77/77 s, §20). Its time is in translated 68k-emulator code, which this round's code-generation changes speed up (below).
A cheaper first-pass translator for the DR emulator's blocks is still worth ~half of the 11 %; not attempted.

### Changes

| Patch | What |
|---|---|
| 0210 | **load/store slow paths out of line**: gen_ls records the slow path (`JITC::ColdStub`) and the run's translation emits all of them after its last exit (`coldFlush`); the fast path falls through, the slow path branches back. A patched miss branch in a fragment the translation already left is synced on its own (`jitcFlushFixup`) |
| 0211 | CR field insert in 8 words (mov #2 / movlt #8 / movgt #4, SO, bfi), was 11 |
| 0212 | bc / bclr / bcctr (CR only, no LK) right after a compare of the same field branch on the host flags (no cpu->cr reload + tst); the field is still stored |
| 0213 | bc / bclr / bcctr without LK write the J5 GPR cache back and **keep it** (was: flushed and forgotten, the ops after a not-taken branch reloaded their operands) |
| 0214 | **conditional branches take their exit out of line**: b<taken> to a cold stub with the exit (link cache / linkable jump / hash exit); the not-taken path falls through |
| 0215 | interpreter fallbacks through a C helper (`jitcInterp`): 14 words per site, were 23 |

Not done: keeping guest registers in host registers across blocks of a linked chain (needs a register convention at
block entries and every exit, the dispatcher and the link cache); fully lazy CR (0212 covers the common cmp + bc pair);
native lwarx / stwcx. (~1.7 M each to the 9.2.2 Finder, value-based reservation; ~1 %); a 2-way or hashed soft-TLB.

**Mistake caught on the board**: the first 0210 builds (a1–a5) hung the 9.2.2 ROM boot before OF `ok` while the Linux
JIT diff set passed 60/60 at both heats. `jitcFlushAdd` syncs a finished piece of the translation as soon as it moves to
a fragment more than 1 KB away, so a miss branch patched later by `coldFlush` kept its unpatched word (a branch to
itself) in the I-cache. The Linux tests' runs stay within one fragment, and the lock-step build ran clean too (a5 8.6,
100 M); only a product boot showed it. Fixed in 0210 (`jitcFlushFixup`).

### Builds

`~/w/s3/<v>` on main ca090e1: b0 = no change (t6 rebuilt, path strings differ); a1 = 0210 (first version), a3 = to 0212,
a4 = to 0213, a5 = to 0214 (all with the I-cache bug, do not use); a6 = 0210–0214 fixed (jitrom `7dbd849e`, ls `6cbdf29d`,
prof `66327315`); **a7 = 0210–0215: jitrom `c6dd742d`, lock-step `d2c7c966`, prof `f8071a78`** (armhf testelf alongside).
Board copies `s3/fw/jitrom{,ls,prof}_a7.bin`.

### Profile after (a6 prof `66327315`, 9.2.2 to the Finder, MiSTer1, t 5–125 s)

| share of core #1 | t6 prof | a6 prof |
|---|---|---|
| CR field inserts | 4.3 % | **0.4 %** |
| other guest GPR loads/stores | 9.4 % | **3.6 %** |
| IB-hash exits | 6.6 % | 8.6 % (same work, smaller total) |
| interpreter-fallback code | ~6 % | ~7 % |
| prof Finder (run_main FINDER, 5 s ticks) | 191 s | 171 s |
| guest instructions to the Finder | 3.72 G | 3.57 G |

The emitted words per translated instruction are about the same (29.1 vs 28.6 in the prof builds): 0210 and 0214 move
code, they do not remove it. What changes is how much of it sits in the lines the hot path fetches.

### Results (product fw, same folder/script/core both sides, one board.lock per boot, DISK=ddr, NET=0, MMIDLE=20)

A = `s3/fw/jitrom_K.bin` (kit t6 `885d553e`), B = a7 `c6dd742d` (a6 `7dbd849e` alongside). FINDER2 = s after OF `ok`,
0.5 s `lowmem` poll. Every boot ended in a clean guest Shut Down (Cuda POWER_DOWN).

| Mac OS 9.2.2, MiSTer1, FINDER2 (s) | chain c6 `a6 K K a6 a6 K` | chain d7 `K a7 a7 K` (+ c7 `a7`) | mean |
|---|---|---|---|
| kit t6 | 142.5, 142.3, 142.1 | 142.7, 142.8 | **142.5** |
| a6 (0210–0214) | 123.6, 122.8, 122.8 | | 123.1 |
| a7 (0210–0215) | | 121.1, 121.2 (121.5) | **121.3** |

**−21.2 s (−14.9 %).** run_main's FINDER (from the boot start, 5 s ticks): kit 154–156, a7 133–135 s.

| Mac OS 8.6 `nv/vB1_10.bin` (Internet tools installed), MiSTer2, FINDER2 (s) | chain c6b `K a6 a6 K K a6` | chain d7 `K a7 a7 K` (+ c6, c7) | mean |
|---|---|---|---|
| kit t6 | 63.2, 63.2, 63.0 | 63.4, 63.4 | **63.2** |
| a6 | 56.4, 56.5, 56.2 (57.1) | | 56.6 |
| a7 | | 56.0, 56.2 (56.1) | **56.1** |

**−7.1 s (−11.3 %)**: the disk that gained nothing from round 2 gains now. FINDER: kit 76–78, a7 66–67 s.

| Mac OS X 10.1, MiSTer2 (`-v`, ~15 s shots, s after OF `ok`, `osx_mbdock.py`, checked by eye) | K | a7 | a7 | K |
|---|---|---|---|---|
| menu bar | 218 | 187 | 172 | 219 |
| Dock | 234 | 201 | 203 | 235 |
| guest Shut Down after the power key (s) | 36 | 36 | 31 | 36 |

**Menu bar −39 s (218.5 → 179.5), Dock −33 s (234.5 → 202)** (shots every ~15 s, so ±15 s per boot; both pairs agree).

### Correctness

| Check | Result |
|---|---|
| `check_series.sh last` (0210–0215, box `~/w/s3/cs7`) | 0 offset/fuzz, 11/11, bcl/div/smc PASS, J1-U 364, fpu_ieee 60000/0, 81 `-Wall` warnings (as before) |
| Linux armhf JIT a7 (`s3/diffi.sh`, MiSTer2): jitrc diff set, REGS + instruction count vs the generic core | **60/60** at `MACG3_JIT_HEAT` 0 and 0x80000009; SMC ELF rc 0 at both (a4, a6 likewise) |
| `boot_lockstep.sh` a7 9.2.2 (MiSTer1) | 100 M instructions, 32.35 M blocks, clean |
| `boot_lockstep.sh` a7 8.6 (MiSTer2) | 100 M instructions, 32.35 M blocks, clean |
| A/B and profile boots with a6/a7 (9.2.2 ×9, 8.6 ×9, OS X ×2) | clean Shut Down, no fault |

Lock-step builds run 0210–0215 too (the cold stubs, the fused branches and `jitcInterp` are in all builds), but they
did not show 0210's I-cache bug (a5 8.6 lock-step 100 M clean while a5 product hung): only product boots check the
cross-fragment sync. Any later change to fixups or the cold list needs a product 9.2.2 boot before anything else.

### On top of jit/0199 (a8, the install candidate)

The tlbie session's jit/0199 (§21) became the kit (c4 `fda60a55`) while this round ran. 0210–0215 rebased onto it with
hunk offsets only: **a8 = 0190–0199 + 0210–0215, jitrom `54ea3df3`, lock-step `d29b8473`, prof `31376b74`**.
`check_series.sh last` pass (0 offset/fuzz, 11/11, bcl/div/smc, J1-U 364, fpu_ieee 0 failures, 81 warnings); Linux JIT diff
60/60 + SMC at both heats; `boot_lockstep.sh` 100 M clean on 9.2.2 (MiSTer1) and 8.6 (MiSTer2); all boots clean Shut Down.

| FINDER2 (s after OF `ok`), chain e8 `a8 c4 c4 a8` | a8 | c4 | c4 | a8 |
|---|---|---|---|---|
| 9.2.2, MiSTer1 | 122.0 | 143.2 | 143.1 | 121.7 |
| 8.6 vB1_10, MiSTer2 | 56.6 | 63.3 | 63.8 | 55.9 |

9.2.2 **−21.3 s (−14.9 %)**, 8.6 **−7.3 s (−11.5 %)**; OS X a8 menu bar 171 s, Dock 201 s (one boot; kit 218.5/234.5 s above).

**Installed on both boards 2026-12-04 (user OK)** under board.lock, md5s checked first: `main/jitrom.bin` = a8 `54ea3df3`
(backup `main/jitrom_fda60a55.bin` = c4), `main/jitromls_a8.bin` `d29b8473`, `jr/boot_lockstep.sh` default → `jitromls_a8.bin`
(repo `sw/g3cpu/tests/boot_lockstep.sh` md5 `4b217dbd`; old board copy `jr/boot_lockstep.sh.c4`).

### Profile of a8 (prof `31376b74`, 2026-12-04; 9.2.2 MiSTer1 to the Finder t 5–158 s, OS X MiSTer2 t 5–440 s)

Prof Finder 161 s FINDER2 (9.2.2). Prof-only cost: in-code counters 13.1 % + `jprof_*` 4.0 % of core #1 (9.2.2), so the
product shares below are ~1.2× these.

| share of core #1 (prof build) | 9.2.2 | OS X |
|---|---|---|
| IB-hash exits (JIT code) | 8.4 % | — |
| dispatcher + contexts (`ppc_new_pc_common` incl. interpret-first, `jitcIbFill`, `jitcMmuContext`, …) | 5.4 % | 3.6 % |
| `jitcLsFast` + physical/bus accesses (I/O and stores into code pages) | 4.4 % | 2.0 % |
| EA → PA walk + soft-TLB fill (`ppc_effective_to_physical`, `jitcTlbFill*`, `ppc_*_effective_*`) | 4.1 % | 3.2 % |
| interpreter ops, exceptions, `jitcInterp` | 3.6 % | 2.1 % |
| translation | 2.9 % | 3.4 % |
| SMC bookkeeping of code-page stores (`jitcSmcStore`, `jitcCodeChanged`, drops) | 1.5 % | 0.2 % |

Inline load/store slow paths by reason (`[PROF] ls`, to the Finder / to 450 s):

| | 9.2.2 | OS X |
|---|---|---|
| RAM miss, slot held by another page (conflict) → interpreter | 1.52 M | 3.68 M |
| RAM miss, empty slot → interpreter | 0.71 M | 4.12 M |
| store into a page with translated code → `jitcLsFast` (`fcode`) | **16.7 M** | 1.8 M |
| I/O → `jitcLsFast` (`fio`) | 8.7 M | 19.2 M |
| all soft-TLB fills (`tlb_fill`; most from interpreter-run code and the dispatcher, not the inline path) | 9.6 M | 25.7 M |

So the inline path's RAM misses are fewer than §22's first estimate assumed: 2.2 M on 9.2.2 (~15 k/s), 7.8 M on OS X
(~18 k/s, mostly empty slots after context switches, which a hashed index does not help). A cheap refill in
`jitcLsFast` saves their interpreter part; with the walk itself still needed, the gain is ~1.5–2.5 % per OS, not 4–5 %.
The 9.2.2 68k emulator's **stores into code pages** (16.7 M, ~110 k/s) are the bigger C cost on that boot: each is a C
call, a physical write and the SMC check (~2.5–3 %).

### Next (ranked, revised after the a8 profile; product share of core #1, 9.2.2 unless noted)

1. **IB-hash exits, ~10 %** (8.4 % prof; ~1 M blr/bctr a second): the budget check, the table-pointer load and the
   `current_code_base` store are fixed costs of every exit; trimming them is worth ~2–4 %. A return-address stack was
   rejected in §19 (no fewer instructions than the probe).
2. **Stores into code pages on 9.2.2, ~3 %**: 16.7 M to the Finder through `jitcLsFast` + `ppc_write_physical_*` +
   `jitcSmcStore`. An inline path for stores to words of a code page that hold no translated code (per-word translated
   bitmap, `cp->xlated`) would keep most of them out of C.
3. **Soft-TLB miss path, ~1.5–2.5 % on 9.2.2 and OS X**: `jitcLsFast` refills a RAM miss itself (EA → PA walk, fill,
   access; no interpreter); a hashed index (EA bits 12–21 ^ higher bits, +1 instruction per access) only for 9.2.2's
   conflicts (1.5 M; OS X's misses are mostly empty slots).
4. **Short-lived 68k-emulator code, ~11 % on 8.6 vB1_10 (~2 % on 9.2.2)**: translation 3.9 %, SMC bookkeeping 1.5 %,
   interpret-first ~5–6 %. A cheap first-pass translator for the DR emulator's freshly written blocks could take about
   half. Larger job.
5. Small items, ~1–4 % each: the `current_code_base` load that bl/bcl use to compute LR (the most sampled CPU-state
   access, 3.8 % of JIT samples); native lwarx/stwcx. (~1.7 M fallbacks each to the 9.2.2 Finder, ~1 %).
6. Long term: guest registers in host registers across linked blocks (GPR traffic is 3.4 % now, but it would also
   shorten every block entry and exit); needs a register convention for the dispatcher, the link cache and all exits.

Rule from this round: any change to fixups or the cold-code list needs a product 9.2.2 boot before anything else (the
Linux diff set and lock-step builds did not catch 0210's I-cache bug).

## 23. jit/0216–0218: hash exits, code-page stores, soft-TLB misses (2026-12-04)

HANDOFF "JIT speed, round 4", items 1–3 of §22 "Next". Branch `claude/jit-speed4-05f64c`, base main bc44276 (kit fw a8
`54ea3df3`). Box tree `~/Development/MacG3-s4`, builds `~/w/s4/<v>` (`build_s4.sh` = §22's `build_s3.sh`, paths
changed). Board folder **`/media/fat/macg3/s4/`** on both boards, scripts `sw/g3cpu/tests/s4/` = §22's s3 scripts plus
`wq.sh` (waits, with a timeout, for a `chain.log` line, then runs the next script: a `pgrep -f` watcher matched its own
`sh -c` command line and queued a duplicate chain, killed before it took board.lock) and `ls.sh` with `STOPAT=1`.

### Changes

| Patch | What |
|---|---|
| 0216 | **the link budget in r8, the IB hash table off r11.** r8 held the page offset the running segment was entered at; it now holds that offset **+ 4 × the link budget left**. A segment from r8's entry to pc leaves 4 × budget' = r8 − (pc + 4), the target's segment starts with r8 = target + 4 × budget': one `subs` per exit and an `add` for the target, no load or store of `jit_link_budget` (jit/0187). The dispatcher sets r8 = entry + 4 × `jit_link_limit` (`gJitcSeg`, was `gJitcEntryOfs`) and counts limit + (exit − r8) / 4 + 1, the same count; `ppc_link_asm` stores r8 for `ppc_link_c`. `PPC_CPU_State.jit_link_budget` became `jit_ib_hash` (copy of `gJitcIbHash`, set in `jitcAsSelect`): the table pointer is one load off r11 (was movw/movt/ldr). Hash exit 23 → 19 words (+ the stub call), `asmDispatchRel` 42 → 38, `asmJumpRel` 12 → 9; a hash hit runs 3 instructions, a load and a store fewer |
| 0217 | **stores into code pages in asm.** `gJitcLineMap`: a bit per 32-byte line of guest RAM, set while the line, or the next line's first word (a misaligned store may reach it), holds a translated word (`ClientPage::xlated`) or one counted for interpret-first (heat ≠ 0). Set when a word is translated or first counted, recomputed for the words a partial drop or a data store's heat reset cleared, cleared with the page; a stale bit only sends a store the old way. A store's gen_ls slow path calls `jitcLsStore_asm` (jitc_mmu.S): tag_x names the page of the store's last byte with `JITC_TLBX_CODE_W`, the page still is a code page and the line bit is clear → it stores rS itself (swapped as gen_ls does, rA = EA for update forms; no SMC check or heat reset needed); else `jitcLsFast` as before |
| 0218 | **`jitcLsFast` translates soft-TLB misses itself**: `ppc_effective_to_physical(PPC_MMU_NO_EXC)` (on success the interpreter's walk and R/C update, on failure nothing), `jitcTlbFillR/W`, then the physical access as `ppc_*_effective_*` do; a refused access returns 1 and the interpreter op raises the DSI. Page-crossing accesses still go to the interpreter. A fill that resolves a context after mtsr leaves r10 on the null table for the rest of the block (its accesses keep missing into `jitcLsFast`; correct, as before) |

Builds (`~/w/s4/<v>`, board copies `s4/fw/jitrom{,ls,prof}_<v>.bin`): b1 = 0216 (jitrom `797630c2`, ls `29b01eb4`);
b2 = 0216–0217 (jitrom `b357f314`); **b3 = 0216–0218: jitrom `9ccb9028`, lock-step `9566c5d1`, prof `97246e9a`**.

### Correctness

| Check | Result |
|---|---|
| `check_series.sh last` (box `~/w/s4/cs`) | 0 offset/fuzz, 11/11, bcl/div/smc PASS, J1-U 364, fpu_ieee 60000/0, 81 `-Wall` warnings (as before) |
| Linux armhf JIT b1, b2, b3 (`s4/diffi.sh`, MiSTer2) | **60/60** at `MACG3_JIT_HEAT` 0 and 0x80000009, SMC ELF rc 0 at both, each build |
| Product 9.2.2 boot b1 first (0216 changes every exit's code) | clean, FINDER2 119.1 s, Shut Down |
| `boot_lockstep.sh` b3 9.2.2 (MiSTer1) | 100 M instructions, 32.35 M blocks, clean |
| `boot_lockstep.sh` b3 8.6 (MiSTer2) | 100 M instructions, 32.35 M blocks, clean |
| all A/B boots (9.2.2 ×13, 8.6 ×4, OS X ×4) | clean guest Shut Down (Cuda POWER_DOWN) |

Lock-step builds never take 0217's asm stores (no tag_x under lock-step) but do take 0218's miss path.

### Results (product fw, same folder/script/core both sides, one board.lock per boot, DISK=ddr, NET=0, MMIDLE=20)

K = `s4/fw/jitrom_K.bin` = kit a8 `54ea3df3`. FINDER2 = s after OF `ok` (0.5 s `lowmem` poll).

| Mac OS 9.2.2, MiSTer1, FINDER2 (s) | chain y1 `K b3 b3 K` | chain y2 `b3 K K b3 b1 b2 b2 b1` (+ x1 `b1`) | mean |
|---|---|---|---|
| kit a8 | 123.1, 122.8 | 121.6, 122.2 | **122.4** |
| b1 (0216) | | 119.0, 119.1 (119.1) | 119.1 |
| b2 (0216–0217) | | 118.2, 118.4 | 118.3 |
| b3 (0216–0218) | 117.7, 118.3 | 117.8, 118.3 | **118.0** |

**−4.4 s (−3.6 %)**: 0216 −3.3 s, 0217 −0.8 s, 0218 −0.3 s (within the spread). run_main FINDER: kit 133–135, b3 128–129 s.

| Mac OS 8.6 `nv/vB1_10.bin`, MiSTer2, FINDER2 (s), chain y1 `K b3 b3 K` | K | b3 | b3 | K |
|---|---|---|---|---|
| | 55.5 | 55.4 | 55.4 | 56.0 |

8.6: −0.35 s, about the spread (its time is the 68k emulator's short-lived code, §22 item 4).

| Mac OS X 10.1, MiSTer2 (`-v`, shots every ~15 s from 155 s after OF `ok`, `osx_mbdock.py`) | K | b3 | b3 | K |
|---|---|---|---|---|
| menu bar | 170 | 173 | 173 | 172 |
| Dock | 186 | 189 | 188 | 202 |

OS X: menu bar and Dock in the same shot on both sides (the second and third shot of every boot); no difference the
15 s shots resolve.

### Profile counters (prof builds, 9.2.2 MiSTer1, at the Finder doorbell)

| `[PROF]` | a8 prof `31376b74` (`s3/r/922_q8_0pa8`) | b3 prof `97246e9a` (`s4/r/922_p1_0pb3`) |
|---|---|---|
| prof FINDER2 | 161.0 s | **152.3 s** |
| `ls_fast_code` (stores into code pages, C or asm) | 16.75 M | 16.67 M |
| `smc_data` (of those, through `jitcSmcStore`, no translated word hit) | 17.19 M | **3.46 M** |
| `interp` (interpreter ops run from translated code) | 17.30 M | **14.61 M** |
| `interp op 32` (lwz) / `op 36` (stw) / `op 34` (lbz) | 1.05 M / 0.31 M / 0.16 M | 8 k / – / 13 k |
| `dispatch`, `ib_hit`, `tlb_fill` | 9.74 M, 9.00 M, 9.64 M | 9.74 M, 9.01 M, 9.63 M |

0217 keeps ~13.7 M of the 16.7 M code-page stores out of C (the rest hit lines with translated or counted words);
0218 takes the soft-TLB misses' interpreter ops (−2.7 M); the dispatch counts are unchanged, as expected: 0216 changes
what each exit costs, not how many there are.

### Next (unchanged order, §22)

The hash exits are still one per ~11 guest instructions; what is left of their fixed cost is the probe itself and the
`current_code_base` store. Item 4 (short-lived 68k code, ~11 % on 8.6) is now the largest known item; then item 5
(`current_code_base` load for bl/bcl LR, native lwarx/stwcx.), 3's hashed soft-TLB index for 9.2.2's conflicts (not
done here), and 6.

## 24. jit/0219–0223: interpreter fallbacks, interpret-first, the page EA as a constant (2026-12-04)

Round 5 (user: "Do items 1, 2 & 3", from the list after §23): 1 the 68k emulator's short-lived code on 8.6, 2 the
interpreter fallbacks, 3 the `current_code_base` load for LR. Branch `claude/jit-speed5`, base main a9063a1 (kit fw b3
`9ccb9028`). Same box tree and board folder as §23 (`~/w/s4/<v>`, `/media/fat/macg3/s4/`, `fw/jitrom_K.bin` = kit b3);
`s4/diffi2.sh` runs both diffi heats. Prof diagnostic build d1 = b3 + 0219.

### What the profiles showed (d1 prof, to the Finder)

- 9.2.2: 14.6 M interpreter fallbacks. 1.48 M are `twi 31, r31, n` (program exception 0x700: the 68k emulator's
  always-taken trap into the nanokernel), whose handler runs `mfspr` PVR (0.92 M) and SPR 0 (0.63 M, the 601's MQ; with
  `mtspr` 0, 0.63 M), `lwarx`/`stwcx.` (1.6 M each) and `rfi` (1.6 M). Plus combined CTR+CR `bc` (`bdnzf` etc., 2.2 M)
  and `icbi` (1.7 M).
- 8.6 vB1_10: dispatch 6.5 %, interpreter 4.4 %, translation ~3 %, MMU walks 3 % (interpreted byte/half accesses walked
  the page table every time), and **`jitcLinesRecalc` 1.3 %: jit/0217 recomputed the line bits on every data store into a
  code page** (8.6's interpret-first pages); 6.5 M fallbacks (`icbi` 1.5 M, `stwcx.` 1.3 M, `lwarx` 1.3 M, `bc` 0.5 M).

### Changes

| Patch | What |
|---|---|
| 0219 | profiling builds count interpreted `mfspr`/`mtspr` by SPR (`gJpSpr`, `prof.cc` prints the top 8) |
| 0220 | `bc` with CTR and CR conditions natively (LR, CTR − 1, past the branch when the CTR test fails, then the CR test and cold exit as the CR-only case); `twi`: TO = 0 nothing, an always-true TO calls the program-exception stub directly (`PPC_EXC_PROGRAM_TRAP`, SRR0 = the twi), other TOs compare and branch to that call |
| 0221 | `jitcSmcStore` resets heat and recomputes the line bits only when a word in the range had a count (fixes 0217's 8.6 cost); `ppc_read/write_effective_half/_byte` use the soft-TLB host address like the word accesses (jit/0182); after interpreted blocks the dispatcher polls the DEC deadline / IRQ word every 64 interpreted instructions instead of every block (pending exceptions still checked each block) |
| 0222 | `mfspr`/`mtspr` SPR 0 and VRSAVE (vrsave, no privilege check, as the interpreter's fall-through), `mfspr` PVR and SDR1 inline; `icbi` through `jitcIcbiEA` (PA from tag_r, else the NO_EXC walk) and the direct exit's link cache to pc + 4; `lwarx`/`stwcx.` through C helpers on the soft-TLB host address (aligned word, tag_r / tag_w), interpreter otherwise; the block no longer ends after them |
| 0223 | **the page's EA as a constant**: `ClientPage::xlateEA` = the EA page of the page's first translation; LR for bl/bcl/blrl/bctrl, the direct exits out of the page (`asmDispatchRel`, two words shorter) and isync's next pc are immediates (`JITC::asmCcbAdd`). `jitcNewPC` drops a page entered at another EA page than its code was made for and marks it in `gJitcMultiEA` (per page, kept); such pages are translated with the loads. Every way into a page's code (IB hash, link caches, patched links) is filled by `jitcNewPC` for an EA |

Item 1 scope: the interpreter and dispatcher costs of the short-lived code (0221, 0222's fallbacks), not a first-pass
translator (left for later, §24 Next).

Builds: b4 = to 0220 (jitrom `ea39c599`), b5 = to 0222, b6 = to 0223 (jitrom `787adc17`); **c1 = 0219–0223 final
(0223 with a cast that removed a new sign-compare warning): jitrom `e8a6a9fc`, lock-step `7957c15a`, prof `681f138d`**,
byte-identical to b6 except 8 bytes of build-path strings. Board copies `s4/fw/jitrom{,ls,prof}_<v>.bin`.

### Correctness

| Check | Result |
|---|---|
| `check_series.sh last` (c1, box `~/w/s4/cs6`) | 0 offset/fuzz, 11/11, bcl/div/smc PASS, J1-U 364, fpu_ieee 60000/0, 81 warnings |
| Linux JIT diff set + SMC (`diffi2.sh`) b4, b5, b6 | 60/60 and SMC rc 0 at heat 0 and 0x80000009, each |
| product 9.2.2 boots first: b4, then b6 | clean (FINDER2 116.5, 112.0 s) |
| `boot_lockstep.sh` b6 9.2.2 (MiSTer1) / 8.6 (MiSTer2) | 100 M instructions, 32.30 M blocks, clean / clean |
| all boots (9.2.2 ×12, 8.6 ×10, OS X ×5 incl. prof) | clean guest Shut Down |

### Results (product fw, same folder/script/core both sides, one board.lock per boot, DISK=ddr, NET=0, MMIDLE=20)

K = `s4/fw/jitrom_K.bin` = kit b3 `9ccb9028`; c1's code = b6 (`787adc17`, used for the runs). FINDER2 = s after OF `ok`.

| FINDER2 (s), chain y5 `K b6 b6 K b6 K K b6` | K | b6 | mean K → b6 |
|---|---|---|---|
| Mac OS 9.2.2, MiSTer1 | 118.2, 117.6, 117.3, 118.2 | 111.8, 111.7, 111.8, 111.9 | **117.8 → 111.8 s (−6.0 s, −5.1 %)** |
| Mac OS 8.6 vB1_10, MiSTer2 | 55.4, 55.7, 55.4, 55.4 | 52.6, 52.4, 52.7, 52.4 | **55.5 → 52.5 s (−2.95 s, −5.3 %)** |

Single boots on the way: 9.2.2 b4 (to 0220) 116.5 s, b6 112.0 s; 8.6 b6 52.2 s.

| Mac OS X 10.1, MiSTer2, chain y5 `K b6 b6 K` (shots every ~15 s from 155 s, checked by eye) | K | b6 | b6 | K |
|---|---|---|---|---|
| menu bar | 170 | 156 | 155 | 172 |
| Dock | 186 | 172 | 171 | 188 |

OS X: one shot (~15 s) earlier on both b6 boots: at 154–156 s the kit's screen is still empty, b6's shows the Finder
menu bar.

### Profile counters (prof builds, to the Finder)

| `[PROF]` | 9.2.2 d1 (= b3 + 0219) | 9.2.2 b6 | 8.6 d1 | 8.6 b6 |
|---|---|---|---|---|
| prof FINDER2 | 152.3 s (b3) | **146.0 s** | 68.6 s | **64.8 s** |
| `interp` (interpreter ops from translated code) | 14.6 M | **3.7 M** | 6.49 M | **1.40 M** |
| `dispatch` | 9.74 M | **6.06 M** | 4.14 M | **2.29 M** |
| `interp_first` blocks / instructions | 3.57 M / 32.1 M | | 3.01 M / 25.2 M | 2.89 M / 24.1 M |

What is left among the fallbacks: `rfi` (1.6 M in 9.2.2, on the C dispatcher since jit/0160), `stswx`/`lswx`, complex
`bclr`, `mtmsr`. The prof sampler's guest page offset (`prof.cc`: r8 & 0xffc) is no longer the segment entry since
jit/0216 (r8 = entry + 4 × budget); page attribution (`current_code_base`) is unaffected.

### Next

1. Short-lived 68k-emulator code on 8.6 (still interpret-first 2.9 M blocks / 24 M instructions, translation ~3 %, the
   dispatcher ~4 %): a first-pass translator, or cheaper re-entry from one interpreted block to the next.
2. `rfi` through the IB hash (1.6 M on 9.2.2; jit/0160's hang needs understanding first).
3. Translated code is ~75 % of core #1 on 9.2.2 now: guest registers across linked blocks (§22 item 6) and code density.

## 25. jit/0224–0226: rfi through the IB hash, the TB divide, interpret-first re-entry (2026-12-05)

Round 6 (§24 "Next" items 1 and 2). Branch `claude/jit-speed6-9c611b`, base main 679d004 (kit fw c1 `e8a6a9fc`). Box tree
`~/Development/MacG3-s6`, builds `~/w/s6/<v>` (`build_s6.sh` = §23's `build_s4.sh`, paths changed). Board folder
**`/media/fat/macg3/s6/`** on both boards, scripts `sw/g3cpu/tests/s6/` (= s4's, paths changed), `fw/jitrom_K.bin` = kit c1.

### Item 2: rfi and jit/0160's hang

jit/0160 (2026-11-28) first sent `rfi` through the IB hash and hung 8.6 and 9.2.2 right after `bye`; the rfi part was
dropped, "cause not found". That variant (git 477192c) ran the interpreter's rfi, loaded npc, checked only
`exception_pending` and jumped to the hash. It differed from today's in three ways: (1) the r10 reload was still
jit/0159's byte-swapped word (fixed later in 0160), so after every rfi r10 pointed at `gJitcTlb` itself and inline
accesses read 16 KB of firmware globals as soft-TLB entries; (2) no bus-IRQ-word check (added to isync only later);
(3) no context resolve after an mtsr.

Diagnostic **e1x** = e1 (0224 below) with jit/0159's swapped reload put back: **no hang**, 9.2.2 Finder 167.5 s (+56 s:
r10 on `&gJitcTlb`, every inline access misses and refills). So the reload alone does not reproduce the hang with
today's layout. Whether a false soft-TLB hit happens depends on the runtime values of the globals after `gJitcTlb`, which
differ between builds; that remains the most likely cause, **not proven**. 0224 has none of the three differences, and
every boot with it (9.2.2 ×12 product + prof, 8.6 ×18, OS X ×2, lock-step 100 M on both) was clean.

### Item 1: measured first (c1 prof, 8.6 vB1_10, to the Finder)

| share of core #1 (prof build) | c1 |
|---|---|
| dispatcher per interpreted block: `jitcMmuContext`, IB probe (always misses), ITLB, 2× `jitcCodePA`, `jitcInterpFirst` → `jitcGetOrCreateClientPage` | ~2.5 % |
| the interpreter loop itself (inlined in `ppc_new_pc_common`) + `ppc_exec_opc` + op functions | ~3 % |
| translation | ~3 % |
| `ppc_tb_read` (68k emulator / NanoKernel `mftb`): jit/0153's 16-bit digit division ~1000 of 1216 samples | 1.1 % |

The cheaper of the two options was re-entry (0226); a first-pass translator was not attempted.

### Changes

| Patch | What |
|---|---|
| 0224 | **rfi leaves through the IB hash**: `jitcRfi` (C) runs the interpreter's rfi (privilege → program exception) and `jitcMmuContext`, returns npc; then isync's `ppc_opc_gen_leave_r0` path (r10 reload, `exception_pending` and bus-IRQ-word checks → dispatcher, else the hash; exit kind = isync in prof counts) |
| 0225 | `ppc_tb_read` / `ppc_dec_read` divide the global-timer ticks by 12 as `(x >> 2) * 0xAAAAAAAAAAAAAAAB >> 65` (four `umull`; host-checked against x / 12 on 10^8 values). The multipliers pass through an empty asm: with plain constants GCC turned them into ~120 shifts/adds (build e2, no gain) |
| 0226 | **interpret-first re-entry**: `ppc_jitc_interp_block` reports whether the mapping still holds (MSR unchanged, last op a branch or not a block-ending mapping op); the next block in the same EA page goes straight to `jitcInterpFirst` with the same PA page (after the usual poll and pending-exception check). One call site again (e2 had two and lost the inlining). Prof builds count these (`[PROF] interp_first ... fast`) |

Builds (`~/w/s6/<v>`, board copies `s6/fw/jitrom{,ls,prof}_<v>.bin`): e1 = 0224 (jitrom `dcda1d91`); e1x = e1 + swapped
reload (diagnostic, `b123b75b`); e2 = 0224–0226 first versions (`9b2250db`); f1 = 0224–0225 (`fc386321`);
**e3 = 0224–0226: jitrom `658bad01`, lock-step `adf2d9eb`, prof `2d728325`** (testelf build e3t).

### Correctness

| Check | Result |
|---|---|
| `check_series.sh last` (box `~/w/s6/cs`) | 0 offset/fuzz, 11/11, bcl/div/smc PASS, J1-U 364, fpu_ieee 60000/0, 81 warnings |
| Linux JIT diff set + SMC (`diffi2.sh`) e2, e3 | 60/60 and SMC rc 0 at heat 0 and 0x80000009, each |
| product 9.2.2 boots first: e1, e2, e3 | clean (FINDER2 111.8, 112.5, 111.6 s) |
| `boot_lockstep.sh` e3 9.2.2 (MiSTer1) / 8.6 (MiSTer2) | 100 M instructions, 32.29 M blocks, clean / clean |
| all boots (9.2.2 ×22, 8.6 ×26, OS X ×4) | clean guest Shut Down |

### Results (product fw, same folder/script/core, one board.lock per boot, DISK=ddr, NET=0, MMIDLE=20)

| FINDER2 (s) | chain y1 `K e3 e3 K e3 K K e3` | chain b1 `K e1 f1 e3 e3 f1 e1 K` | mean |
|---|---|---|---|
| 9.2.2 kit c1 | 111.7, 112.1, 112.3, 112.3 | 112.2, 112.1 | **112.12** |
| 9.2.2 e1 (0224) / f1 (0224–0225) | | 111.8, 111.9 / 111.8, 111.5 | 111.85 / 111.65 |
| 9.2.2 e3 (0224–0226) | 112.0, 112.1, 112.5, 112.4 | 111.8, 111.7 | **112.08** |
| 8.6 vB1_10 kit c1 | 52.2, 52.3, 52.7, 52.4 | 52.3, 52.1 | **52.33** |
| 8.6 e1 / f1 | | 52.3, 52.3 / 52.3, 52.3 | 52.3 / 52.3 |
| 8.6 e3 | 52.5, 52.5, 52.6, 52.5 | 52.3, 52.3 | **52.45** |

**9.2.2 and 8.6: no change** the boots resolve (±0.3 s spread; the two chains disagree in sign).

| Mac OS X 10.1, MiSTer2, chain y1 `K e3 e3 K` (shots every ~15 s from ~153 s, `osx_mbdock.py`, checked by eye) | K | e3 | e3 | K |
|---|---|---|---|---|
| menu bar | 153 | 155 | 154 | 154 |
| Dock | 184 | 171 | 170 | 185 |

OS X: **Dock one shot (~14 s) earlier on both e3 boots** (at ~170 s the kit's screen has the menu bar only, e3's the
whole Dock); menu bar in the same shot.

### Profile counters (prof builds, to the Finder)

| `[PROF]` | 9.2.2 c1 | 9.2.2 e3 | 8.6 c1 | 8.6 e3 |
|---|---|---|---|---|
| prof FINDER2 | 146.9 s | 145.8 s | 65.6 s | 65.3 s |
| `dispatch` | 6.22 M | **4.59 M** | 2.29 M | 2.17 M |
| `interp` (fallbacks) | 3.79 M | **2.15 M** (rfi 1.62 M → 0) | 1.40 M | 1.16 M |
| interpret-first blocks / of them `fast` (0226) | 3.63 M / – | 3.58 M / 1.74 M | 2.89 M / – | 3.06 M / 1.46 M |

Why the work removed does not show: the dispatcher's IB-hit path (jit/0184) was already cheap, so an rfi through the
hash saves little per call; `ppc_tb_read` is now mostly the global-timer device read (0225 cut its division from ~1000 to
~350 samples, 1.06 → ~0.7–0.9 %); 0226 removes the lookups for half the interpreted blocks but the interpreter loop
(~2.3 % of core #1 on 8.6) stays. OS X, which runs isync/rfi-heavy kernel paths, is where the dispatcher count matters.

### Interpret-first heat on 8.6 (e3, `HEAT=n`, chain h1 `2 4 16 8 16 4 2 8`)

| heat | 2 | 4 | 8 (default) | 16 |
|---|---|---|---|---|
| FINDER2 (s) | 58.0, 56.7 | 55.3, 55.1 | 52.3, 52.4 | 52.7, 52.2 |

The default 8 stays (cheaper interpretation does not move the optimum; §20 found 8 = 32 on this disk).

### Next

1. 8.6's short-lived code: the interpreter loop (~2.3 %) and translation (~3 %) are what is left; only a first-pass
   translator that is much cheaper than today's translation would change the wall clock.
2. Translated code is ~75 % of core #1 (9.2.2): guest registers across linked blocks, code density (§22 item 6).
3. `ppc_tb_read`: the global-timer read per `mftb` (a cached TB between dispatches would need care with monotonicity).

## 26. jit/0227–0229: profile of the flat 9.2.2 / 8.6 boots, shorter emitted templates (2026-12-05)

Round 7: 9.2.2 and 8.6 have been flat since round 5 (c1); round 6 (e3, §25) only moved OS X. Branch
`claude/jit-speed7-efe894`, base main 98658be (kit fw e3 `658bad01`). Box tree `~/Development/MacG3-s7` (subsets
`MacG3-s7a` = to 0227, `MacG3-s7b` = to 0228), builds `~/w/s7/<v>` (`build_s7.sh` = §25's `build_s6.sh`, `R=` settable).
Board folder **`/media/fat/macg3/s7/`** on both boards, scripts `sw/g3cpu/tests/s7/` (= s6's, paths changed),
`fw/jitrom_K.bin` = kit e3.

### Where the boot time goes now (e3 prof captures of §25, to the Finder)

Source: §25's prof boots (`s6/r/922_p1_1pe3` MiSTer1, `s6/r/86_x4_1pe3` MiSTer2: 2 kHz host-PC samples + the 32 MB
translation cache dumped at the Finder), host functions from `~/w/s6/e3/fw/jitromprof.nm`; translated-code samples
attributed to emitted sequences by the new `tools/tcseq.py`.

**The boots are CPU-bound, with a fixed guest workload.** Guest instructions to the Finder: 9.2.2 c1 prof 3.97 G in
146.9 s, e3 prof 3.83 G in 145.8 s; 8.6 e3 1.96 G in 65.3 s. If the guest were waiting (disk, Ticks, an idle loop) a
faster JIT would run more instructions to the same point; the count stays put while time and count fall together. The
68k-PC histogram (r24 in the samples) has no dominant wait loop either: per 10 s window the hottest 16-byte bucket is
4–16 % of the samples, outside the emulator (r24 = 0) most of the time, and the windows change from one to the next.
Disk wait does not show: core #1 never idles (bare metal), and no loop eats a window.

Guest side: 9.2.2 51 % 68k emulator (0x68xxxxxx), 25 % DR emulator code cache (0x69xxxxxx), 10 % NanoKernel / low
RAM (0x001xxxxx, 1.47 M program exceptions from the emulator's `twi`); 8.6 65 % / 13 % / ~6 %.

Core #1, share of the product-equivalent time (the prof builds' in-code counters, 18.4 % / 16.7 % of the samples, and
the prof-only C, 4.1 % / 4.0 %, taken out):

| bucket | 9.2.2 | 8.6 |
|---|---|---|
| translated code: the guest ops themselves (ALU, compares, CR, GPR loads/stores of r11) | 37.1 % | 36.8 % |
| … inline loads/stores (`gen_ls`: soft-TLB probe, 10 words for a word access) | **13.3 %** | **12.3 %** |
| … direct exits out of the page (jit/0188 link cache) | **10.4 %** | **9.2 %** |
| … same-page branches (`asmJumpRel`) | **5.5 %** | **3.6 %** |
| … IB-hash exits (blr, bctr; blr ~4/5 of them) | 7.5 % | 7.0 % |
| C: load/store slow paths, soft-TLB fills (`jitcLsFast`, `jitcLsStore_asm`, `ppc_effective_to_physical`, fills) | 7.2 % | 7.9 % |
| C: dispatcher + interpret-first (`ppc_new_pc_common` with the inlined interpreter loop, `jitcInterpFirst`, IB fills) | 6.9 % | 8.1 % |
| C: translation (`JITC::*`, `gen_*`, I-cache sync) | 3.8 % | 4.2 % |
| C: interpreter ops (fallbacks, interpret-first) | 2.7 % | 4.1 % |
| C: MMIO / bus | 1.9 % | 2.1 % |
| C: timer, exceptions, MSR | 1.3 % | 1.7 % |
| C: SMC | 1.1 % | 1.8 % |
| C: other | 1.2 % | 1.0 % |

(Hash-exit and guest-op rows corrected after the round: the first `tcseq.py` missed the exit's leading
`ldr r0, [fp, #lr|ctr]`, the single hottest word of the template.)

Counts behind the biggest ones (9.2.2 to the Finder): 173 M linked direct exits, 164 M blr + 21 M bctr hash hits
(one block exit per ~10 guest instructions), 5.7 M soft-TLB fills (1.8 M of them conflicts), 16.5 M stores into
pages with translated code (the DR emulator writing its own code cache at 0x69xxxxxx with sth/stwu/stw: they take
`jitcLsStore_asm`), 3.6 M interpret-first blocks.

What was looked at and not taken:

- **blr**: a return-address stack or a per-site cache needs the same tag/EA validation as the hash probe (~16 words
  either way); the probe's own loads were not where the samples sit. No gain without direct cross-page links, which
  need per-context unlinking (the tag check exists to avoid that).
- **Stores into code pages** (~1.5–2 %): already asm (jit/0217); an inline line-map check would cost every store.
- **Soft-TLB conflicts** (1.8 M): a hashed index costs a word in every inline access, more than the fills cost.
- No single bucket outside translated code is over 8 %. The emitted templates are the lever: they are what the
  hot 68k-emulator paths are made of, and the code is bound by I-cache / L2 misses (§22), so words removed from
  the hot templates count twice. 0227–0229 take words out of the three biggest fixed templates.

### Changes

| patch | what | words saved |
|---|---|---|
| jit/0227 | Soft-TLB tags are page numbers (`JITC_TLB_TAG(ea) = ea >> 12`; invalid = `0xffffffff`, `tag_x` invalid = `0xff0`). The inline probe compares with one `teq r2, rX, lsr #12` (plus `add r3, rX, #size-1` for 2- and 4-byte accesses: the last byte's page, so a page-crossing access misses) instead of masking the EA and comparing; `gen_tlb_lookup` the same (`tsteq` keeps the alignment check for 2–8-byte accesses). C users (`jitcTlbHost*`, `jitcLwarx/Stwcx`, `jitcIcbiEA`, the code-page `tag_w` drop, conflict counts) compare page numbers. | 2 per inline load/store (word access 10 → 8) |
| jit/0228 | A forward same-page branch (`target >= pc + 4`) does not check the link budget: `add r8, r8, #delta` (or `movw r1; add r8, r8, r1` for delta > 1020) keeps r8 = entry + 4 × budget consistent, then the patchable `b`, then the link stub. Backward branches (loops) keep the full `asmJumpRel` with the budget test, so a guest loop still returns to the dispatcher. `JITC::jumpRelSize()` sizes the conditional-branch skip. Lock-step builds keep the old form (`jitcJumpFwd` is false under `MACG3_JIT_LOCKSTEP`) so block boundaries stay comparable. | 36 → 20–28 bytes per forward branch, 4 instructions fewer on the taken path |
| jit/0229 | When the page's EA is a constant (`ccbConst`, jit/0223), a direct exit's link-cache entry is validated by the target tag alone: the cache literal's EA load and compare go, the tag compare becomes unconditional, and a fresh literal's tag starts at 1 (never handed out by `gJitcIbTagClock`) so an unfilled entry misses. | 4 per cross-page direct exit |

Builds (box `~/w/s7/<v>`, `build_s7.sh`): g1 = 0227 (jitrom `dab938eb`), g2 = 0227–0228 (`a5577943`), **g3 = 0227–0229
(jitrom `2c6f85ff`, ls `fb40f96b`, prof `3d5acfe2`)**.

### Correctness

- `check_series.sh last` on g3: patches apply with no offset/fuzz, 11/11, test_bcl / test_div / test_smc pass, J1-U 364
  cases, fpu_ieee 60000 vectors 0 failures, 81 `-Wall` warnings (same as e3).
- Lock-step (`boot_lockstep.sh`, ls fw `fb40f96b`): **9.2.2 100 M instructions, 32.29 M blocks checked, clean**
  (`s7/r/ls922_g3`, MiSTer1); **8.6 100 M, 32.29 M blocks, clean** (`s7/r/ls86_g3`, MiSTer2). Lock-step builds keep
  the old forward-branch form (0228), so 0228's own code is covered by the product boots and the Linux diff set only.
- Linux JIT diff set g3: 60/60 + SMC (REGS 00) at heat 0 and 0x80000009 (`s7/r/diffi2_g3.out`, MiSTer2).
- Every product boot (9.2.2 × 12, 8.6 × 12, OS X × 4, prof × 2) ended in a clean guest Shut Down (Cuda POWER_DOWN).

### Results (product fw, same folder/script/core both sides, one board.lock per boot, DISK=ddr, NET=0, MMIDLE=20)

Paired chain y1 `K g3 g3 K g3 K K g3`, K = kit e3 `658bad01`, FINDER2 = s after OF `ok`:

| OS (board) | K | g3 | mean K → g3 |
|---|---|---|---|
| 9.2.2 (MiSTer1) | 112.1 / 111.7 / 111.8 / 112.4 | 106.6 / 106.1 / 106.4 / 106.4 | **112.0 → 106.4 s (−5.6 s, −5.0 %)** |
| 8.6 vB1_10 (MiSTer2) | 52.2 / 52.4 / 52.4 / 52.2 | 49.9 / 50.5 / 50.6 / 50.2 | **52.3 → 50.3 s (−2.0 s, −3.8 %)** |
| OS X 10.1 (MiSTer2, `K g3 g3 K`) | menu bar 157 / 153, Dock 173 / 169 | menu bar 156 / 154, Dock 171 / 170 | same (shots 15 s apart); Shut Down 36 s all four |

The ranges do not overlap (9.2.2: K 111.7–112.4, g3 106.1–106.6; 8.6: K 52.2–52.4, g3 49.9–50.6). Single g3 boots
before the chain: 9.2.2 107.5 s, 8.6 50.8 s.

Per patch (single unpaired boots; K and g3 are the chain means): 9.2.2 K 112.0 → g1 (0227) 109.5 / 112.4 → g2 (+0228)
109.0 → g3 (+0229) 106.4 s; 8.6 K 52.3 → g1 51.5 / 51.4 → g2 51.1 → g3 50.3 s. On 8.6 each patch gives a share
(~−0.9 / −0.3 / −0.8 s). On 9.2.2 the two g1 singles disagree by 3 s (one equals K), so the split there is not known;
0229 looks largest (g2 → g3 −2.6 s). A paired bisect (K g1 g2 g3 × 2) would cost ~1 h per board; not run.

Linux JIT diff set (`diffi2.sh g3`, MiSTer2): **60/60 + SMC at heat 0 and at 0x80000009**.

### Profile of g3 (prof fw `3d5acfe2`, to FINDER2; e3 = §25's captures)

Prof boots `s7/r/922_p1_0pg3` (MiSTer1, prof FINDER2 139.7 s; e3 145.8 s) and `s7/r/86_p1_0pg3` (MiSTer2, 62.7 s;
e3 65.3 s). Same method as above (`tcseq.py` with the 0227/0228 layouts and the hash-exit fix, prof counters and
prof-only C taken out; "prof s" = share × prof time, the change in prof seconds):

| bucket | 9.2.2 e3 | 9.2.2 g3 | prof s | 8.6 e3 | 8.6 g3 | prof s |
|---|---|---|---|---|---|---|
| translated code: guest ops | 37.1 % | **42.1 %** | +3.7 | 36.8 % | **38.4 %** | +0.3 |
| … inline loads/stores | 13.3 % | 9.3 % | −5.0 | 12.3 % | 9.5 % | −1.5 |
| … direct exits out of the page | 10.4 % | **9.9 %** | −1.0 | 9.2 % | **8.7 %** | −0.4 |
| … IB-hash exits | 7.5 % | **8.1 %** | +0.3 | 7.0 % | **7.4 %** | +0.1 |
| … same-page branches | 5.5 % | 3.3 % | −2.6 | 3.6 % | 3.3 % | −0.2 |
| C: load/store slow paths, soft-TLB fills | 7.2 % | **7.3 %** | −0.2 | 7.9 % | **8.2 %** | 0.0 |
| C: dispatcher + interpret-first | 6.9 % | **7.3 %** | +0.2 | 8.1 % | **8.7 %** | +0.1 |
| C: translation | 3.8 % | 3.8 % | −0.1 | 4.2 % | 4.3 % | 0.0 |
| C: interpreter ops | 2.7 % | 3.0 % | +0.1 | 4.1 % | 4.4 % | +0.1 |
| C: MMIO / bus | 1.9 % | 2.0 % | +0.1 | 2.1 % | 2.1 % | 0.0 |
| C: timer, exceptions, MSR | 1.3 % | 1.3 % | 0.0 | 1.7 % | 1.6 % | 0.0 |
| C: SMC | 1.1 % | 1.2 % | 0.0 | 1.8 % | 1.9 % | 0.0 |
| C: other | 1.2 % | 1.3 % | 0.0 | 1.0 % | 1.3 % | +0.1 |

The three templates lost what was planned (ld/st −5.0, branches −2.6, exits −1.0 prof s on 9.2.2). Part of the
guest-op rise is sampling skid: 0227's sequences end exactly at the access, so the load-use stall now lands on the
next guest op (samples on the first word after an inline load/store 0.63 → 0.97 % of all); the ld/st + guest-op sum
still falls (57.0 → 55.8 prof s).

**Where the exits' time sits.** Per-position samples over all copies of each template (`tcseq`-style alignment):

- Direct exits out of the page: the hottest word by far is the first one (`movw r0, #ea`, 2.9 % of all samples on
  9.2.2, ~3.8 % product-equivalent, more than the budget check, link-cache check and `ldr pc` together). 2.7 of the
  2.9 % come from exits reached by an unconditional `b` from far away (the hottest one 13 KB back): a patched same-page jump
  into a block whose first guest instruction is the cross-page `b`, i.e. a branch to a branch (the 68k emulator's
  glue). The cost is the I-cache line fill of the far exit, not the exit's work.
- IB-hash exits: likewise the first word (`ldr r0, [fp, #lr]`, 2.1 % of all, ~2.7 % product). Nearly all of it
  (2.06 %) is exits reached by a **conditional** branch ~90 words back: a conditional return (`beqlr`, `bnelr`, CR
  bit tested from memory) whose exit is laid out after the fall-through code, so every taken return is a far taken
  branch into a cold line.
- C side: `ppc_new_pc_common` 3.5 % of all (dispatcher), `ppc_effective_to_physical` 1.2 %, `jitcLsFast` 1.0 %,
  `jitcLsStore_asm` 0.9 %, TLB fills 0.7 %, `ppc_read/write_physical_word` 0.75 %. 11.4 M soft-TLB fills over the
  whole prof run (530 per M guest instructions).

### Next (ranked; estimates are 9.2.2 FINDER2 from 106.4 s, then 8.6 from 50.3 s)

1. **Thread branches to branches** (direct exits, ~3.4 % product on 9.2.2 in the entry word alone). When a same-page
   jump or fall-through targets a block whose first guest instruction is an unconditional direct branch to another
   page (`b`/`ba`, no LK), emit that cross-page direct exit at the source instead of jumping to the one-instruction
   block (same page, so the page's SMC drop already covers the guest word read at translate time). The far line fill
   goes; the exit body is duplicated per source (~20 words). Measure first: a translate-time count of such targets
   and of sites. **Estimate −1.5 to −2.5 s (9.2.2), −0.5 to −1 s (8.6).**
2. **Conditional returns in line** (hash exits, ~2.7 % product on 9.2.2 in the entry word). For `bclr` with a
   condition, emit the hash exit right after the test, skipped with the inverted condition, instead of after the
   fall-through code. The taken return then falls through into a line already being fetched; the not-taken path
   pays a short forward skip (predicted). Needs a prof counter of the taken ratio per site first (if most are not
   taken, put a near cold exit instead). **Estimate −1 to −2 s (9.2.2), −0.5 s (8.6).**
3. **A second-level soft-TLB in C** (C load/store slow + fills 7.3 % / 8.2 % product). A per-context 4 K-entry
   EA page → PA/rights cache that `jitcLsFast` / the fills consult before `ppc_effective_to_physical` (the 1.8 M
   first-level conflicts and the refills after context switches hit it). **Estimate −0.5 to −1.5 s (9.2.2), −0.5 s
   (8.6).**

Not ranked yet: the dispatcher (`ppc_new_pc_common`, 4.5 % product) needs a per-reason count (budget expiry, hash
miss, interpret-first, exceptions) before choosing; the guest ops themselves (42 %) only move with a bigger register
allocator change (CR field and the hot GPRs in host registers across blocks), a round of its own.

## 27. jit/0230: conditional returns in line; branch threading and a C second-level soft-TLB measured and dropped (2026-12-06)

Round 8: work §26's Next list from the round 7 kit firmware g3 (`2c6f85ff`, jit/0227–0229). Branch
`claude/jit-speed8-914739`, base main cd2480d. Box tree `~/Development/MacG3-s8` (subset `MacG3-s8a`), builds
`~/w/s8/<v>` (`build_s8.sh` = §26's `build_s7.sh` with s8 paths, `R=` settable), patch history `~/w/s8/pp` (git, the
series to 0229 as one commit plus the round's commits). Board folder **`/media/fat/macg3/s8/`** on both boards, scripts
`sw/g3cpu/tests/s8/` (= s6's, which keep `FINDEREND`: OS 8/9 boots end 20 s after the Finder; `run_main.sh` from s6),
`fw/jitrom_K.bin` = kit g3.

### What the Next items turned out to be (prof counters first)

Prof builds of the candidates counted what each item could touch (9.2.2 to the Finder, 8.6 in brackets):

| §26 item | counted | outcome |
|---|---|---|
| 1. thread a same-page jump through a block whose first instruction is a `b` out of the page | 11.1 k sites, **1.16 M executions** (6.7 k, 0.61 M) against 177 M linked direct exits (104 M); 2.3 k extra whole-page drops (2.1 k) | dropped: no measurable effect possible |
| 2. conditional returns in line | conditional `bclr` (CR test, no LK) 131 M executions, **95 % taken** (66 M, 94 %); 4.4 M at never-taken sites. Conditional `bcctr` 30 M, 24 % taken | **jit/0230** |
| 3. second-level soft-TLB in C | 6.3 M first-level misses asked it, 2.0 M hits; 2.2 M victims saved, 1.6 k generation bumps (h7 prof) | built, measured slower, dropped |

Item 1: §26 read the hot far exit (2.9 % of all samples on its first word) as a jump into a one-instruction `b` block.
The translate-time check (the target word is `b`, no AA/LK, out of the page) finds few such sites and few executions,
so the hot exits are reached some other way (the next step is a prof count of link exits by how their block was entered:
IB hash, link cache, same-page link, fall-through). Item 2: jit/0214 put every conditional branch's taken exit in the
run's cold code; right for the bc's that mostly fall through, wrong for the conditional returns, which nearly always
return (the 68k emulator's `beqlr`/`bnelr` in its opcode handlers: the busiest conditional returns, at 0x6806xxxx with
3.6–15 M executions each, are all ≥ 99.9 % taken).

### Changes

| patch | what |
|---|---|
| jit/0230 | `bclr` with a CR condition and no LK: the IB-hash exit follows the test in line again (`b<not taken>` over it), not in the cold code (jit/0214). The taken path falls through into the exit; the not-taken path (5 %) takes a short forward branch. `bcctr` keeps the cold exit (76 % not taken). Prof builds count each conditional `bclr`/`bcctr` site's executions and taken exits (`gJpCbl`, 4096 sites; `prof.cc` prints executions by taken tenth and the 8 busiest sites). Active under lock-step too. |

Not kept (their patches are in the session-notes folder `jit-speed8-dropped/`, not in the series):

- *Branch threading* (first numbered jit/0230): `asmJumpRel` read the target word; for a `b` out of the page it moved r8
  as if the jump and the `b` ran and emitted `asmDispatchRel` with `pc` = target (budget check, dispatcher count and
  link cache of the exit at the target); the word was kept xlated and marked per page (`ClientPage::thr`) so that a
  change dropped the whole page. Its first build died at boot (`asmJumpRel thread size 340/164`): `asmDispatchRel`
  calls `emitAssure(asmDispatchRel_size)`, more than it emits on a constant-EA page (`dispatchRelSize()`), so a
  fragment switch could land inside a sequence whose size a caller had fixed. The same mismatch is latent in main
  wherever a `bc` emits its exit in line (the cold list full); not seen to fire.
- *Second-level soft-TLB* (jit/0231 in builds h5–h7): 4096 entries {table, EA page, PA page, r/w} indexed by EA bits
  12–23, filled with the entries a first-level fill pushes out, consulted by `jitcLsFast` (and in h6/h7 by
  `ppc_read/write_effective_*`) before `ppc_effective_to_physical`, refilled through `jitcTlbFillR/W`; any first-level
  invalidation bumped a generation, tlbie cleared its congruence class. 32 % of the misses hit, yet the boots were
  0.3–0.5 s slower (table below): the 64 KB table and a victim store on every fill cost more than the ~2 M walks saved.

Builds (`~/w/s8/<v>`): h4 = threading + 0230, h5 = h4 + second level (jitcLsFast only), h7 = 0230 + second level
(both paths), **h8 = jit/0230 (jitrom `b2d8dba4`, ls `96a26dc3`, prof `e30ec39f`)**; the final tree rebuilt into `h8`
gives the same three md5s.

### Results (product fw, same folder/script/core both sides, one board.lock per boot, DISK=ddr, NET=0, MMIDLE=20)

Paired chain a4 `K h8 h7 K h7 h8 K h8 h7 K`, K = kit g3 `2c6f85ff`, FINDER2 = s after OF `ok`:

| OS (board) | K | h8 (0230) | h7 (0230 + second level) | K → h8 |
|---|---|---|---|---|
| 9.2.2 (MiSTer1) | 107.4 / 107.0 / 107.2 / 107.0 | 103.9 / 104.3 / 103.7 | 104.5 / 104.8 / 104.1 | **107.15 → 103.97 s (−3.2 s, −3.0 %)** |
| 8.6 vB1_10 (MiSTer2) | 50.8 / 50.8 / 50.0 / 50.9 | 49.7 / 49.5 / 49.6 | 49.8 / 49.9 / 50.1 | **50.63 → 49.60 s (−1.0 s, −2.0 %)** |

Earlier singles (chain a3 `K h4 h5 K`): 9.2.2 K 107.1 / 107.2, h4 103.2, h5 103.3; 8.6 K 50.8 / 50.9, h4 49.4, h5 49.4.
The K boots run ~0.7 s (9.2.2) and ~0.3 s (8.6) slower than round 7's g3 chain (106.4 / 50.3 s): different day,
folder and run_main copy; the comparison is within this round's chains only. All boots ended in a clean guest Shut Down.

OS X 10.1 (MiSTer2, `S=330`, shots every ~15 s from 150 s): a5 `K h7 h7 K` and a6 `h8 K h8`: menu bar in the first shot
(153–156 s) and the Dock by the second (169–171 s) in every boot, shot sizes identical K vs h7/h8; guest Shut Down
36–37 s in all seven. No change visible at this resolution (round 7: same).

### Correctness

- `check_series.sh last` on the final tree (0227–0230): no offset/fuzz, 11/11, test_bcl / test_div / test_smc pass, J1-U
  364 cases, fpu_ieee 60000 vectors 0 failures, 81 `-Wall` warnings (same as g3).
- Lock-step (`s8/ls.sh`, STOPAT=1): **h8 9.2.2 100 M instructions, 32.30 M blocks checked, clean** (`s8/r/ls922_h8`,
  MiSTer1); **h8 8.6 100 M, 32.31 M blocks, clean** (`s8/r/ls86_h8`, MiSTer2); h7 9.2.2 and 8.6 also 100 M clean
  (32.29 M blocks each). 0230's in-line exit is also
  the lock-step builds' code, so it is covered directly.
- Linux JIT diff set (`diffi2.sh`): h8 and h5 **60/60 + SMC (REGS 00) at heat 0 and 0x80000009** (MiSTer2).
- Every product and prof boot of h4–h8 (9.2.2 × 14, 8.6 × 14, OS X × 4) ended in a clean guest Shut Down (Cuda
  POWER_DOWN). Only the first threading build (h1) failed (the FATAL above).

### Profile counters of h8 (prof fw `e30ec39f`, to the Finder)

Prof boots `s8/r/922_a7_0ph8` (MiSTer1, prof FINDER2 140.2 s) and `s8/r/86_a7_0ph8` (MiSTer2, 63.6 s). The prof
FINDER2 is not comparable with g3's (139.7 / 62.7 s): this build adds two 5-word counters at every conditional
`bclr`/`bcctr` site, executed ~160 M times on 9.2.2. Counts (9.2.2, 8.6):

| counter | 9.2.2 | 8.6 |
|---|---|---|
| linked direct exits out of the page (link-cache hits) | 176.7 M | 100.4 M |
| blr hash hits / slow | 166.4 M / 0.66 M | 92.1 M / 0.32 M |
| bctr hash hits / slow | 21.8 M / 1.33 M | 15.6 M / 1.19 M |
| conditional bclr executions / taken | 131.9 M / 125.4 M | 65.7 M / 63.8 M |
| dispatcher entries | 4.66 M | 2.17 M |
| interpreter fallbacks | 2.18 M | 1.16 M |
| soft-TLB fills | 5.77 M | 3.59 M |

No sample-level breakdown was made this round (the §26 bucket table needs the round 7 scratch scripts); the counts
above match §26's, minus the cold conditional returns.

### Next (ranked; 9.2.2 FINDER2 from 104.0 s, 8.6 from 49.6 s)

1. **Find what reaches the hot far direct exits.** §26's 2.9 % on a direct exit's first word is not branch-to-branch
   (item 1 above). Prof count of link-cache hits by how their block was entered (IB hash, link cache, same-page link,
   fall-through) and by run length, then a layout or a link fix for the biggest class. Estimate unknown until measured.
2. **Conditional bcctr** (30 M on 9.2.2, 24 % taken overall but per site mostly all-or-nothing: 17 M at never-taken
   sites, ~6 M at always-taken ones). A per-site layout needs the site's direction: translate in line when the first
   N executions (interpret-first, jit/0174) took it. Same mechanism could flip the rarely-taken conditional returns
   (4.5 M executions at never-taken sites). Estimate −0.3 to −0.8 s.
3. **The emitAssure size mismatch** (`asmDispatchRel` assures `asmDispatchRel_size`, emits `dispatchRelSize()`):
   harmless today only because in-line `bc` exits are rare; fix before anything else emits a sized sequence around it.
4. Dispatcher (4.7 M entries, ~4.5 % product in §26) still needs the per-reason split (budget, hash miss by kind is
   above: bctr slow 1.3 M is the biggest miss class); the guest ops (42 %) need the register-allocator round.

## 28. jit/0231–0233: 4 KB translation cache fragments (what reached the hot far exits), the asmDispatchRel assure size (2026-12-06)

Round 9: work §27's Next list from round 8's h8 (`b2d8dba4`, jit/0230). h8 was installed on both boards during this
round (round 8's session, `main/jitrom.bin` = `b2d8dba4`, backup `jitrom_2c6f85ff.bin`), so the paired baseline K = h8
= the kit; the round 7 kit g3 (`2c6f85ff`) is kept as `s9/fw/jitrom_g3.bin` for one cumulative chain. Branch
`claude/jit-speed9-137658`, base 7be13ac/bbb034c. Box tree `~/Development/MacG3-s9`, builds `~/w/s9/<v>`
(`build_s9.sh` = `build_s8.sh` with s9 paths), patch history `~/w/s9/pp` (git, base = the series to 0230). Board
folder **`/media/fat/macg3/s9/`** on both boards, scripts `sw/g3cpu/tests/s9/` (= s8's; `setup.sh` also copies
`memdump`; OS X runs end at **S = 240 s** instead of 620: the Dock lands at ~170 s and the rest was idle desktop).
h8 rebuilt in `~/w/s9` differs from `b2d8dba4` only in four path-string bytes (`s8` → `s9`).

### What reaches the hot far direct exits (§27 item 1)

§26 saw the hottest word of a direct exit (its first, 2.9 % of all samples) reached by an unconditional `b` from far
away; round 8 showed it is not a jump into a one-instruction `b` block. It is the **translation cache's fragment
switch**. The cache is cut into `FRAGMENT_SIZE` = **512-byte** fragments; `emitAssure(size)` moves a translation to a
new fragment when fewer than `size` + 4 bytes are left, and writes a `b` from the old fragment's end to the new one,
unless the new one happens to be the adjacent fragment. A direct exit assures `asmDispatchRel_size` = 176 bytes (prof
builds 236), a third of a fragment, so about a third of the exits started a new fragment, and fragments come off a
LIFO free list shared by every page being translated, so the new one is rarely adjacent. Every execution of such an
exit then takes a taken `b` into a line (and often a page) that is not in the I-cache / I-TLB.

jit/0231 (prof builds only) counts it: the far `b` lands on a 7-word counter (`push {r1, r2}`, `++gJpFrag[k]`, `pop`)
at the new fragment's base, k by the size the emitAssure asked for. Prof i1 (= h8 + 0231), to the Finder:

| | 9.2.2 | 8.6 |
|---|---|---|
| far fragment switches executed (assure ≤ 8 / ≤ 64 / ≤ 160 / more bytes) | **352.3 M** (92.8 / 62.9 / 25.4 / 171.2 M) | **216.9 M** (49.2 / 49.6 / 19.2 / 98.7 M) |
| for comparison: linked direct exits | 170.6 M | 98.8 M |
| far switches emitted / adjacent continuations (no `b`) | 152 k / 119 k | 75 k / 78 k |
| samples on the first word after a landing (tc dump, `tools/fsw.py`) | **7.17 % of all** | **5.98 % of all** |
| samples on the far `b` words | 0.58 % | 0.56 % |

The "≤ 8" class is `emit32`'s own `emitAssure(4)` in the middle of straight-line code; "more" is the direct exits
(and `bc` exits in line). 7.17 % of the samples is ~9.7 % of the product-equivalent time (the prof counters taken
out), more than any single template.

### Changes

| patch | what |
|---|---|
| jit/0231 | Prof builds: `gJpFrag[12]`, executed far switches by assure size (the 7-word counter at the landing, flags and registers kept), far switches emitted, adjacent continuations; `prof.cc` prints `[PROF] frag ...`. `jitcEmitNextFragment` takes the assure size. Product and lock-step code unchanged. |
| jit/0232 | `FRAGMENT_SIZE` 512 → **4096** (`#ifndef`, so a build can override it). The eviction batch `JITC_EVICT_FRAGS` is now `(2 MB) / FRAGMENT_SIZE`, still 2 MB (it was a fragment count: 4096 × 4 KB would have been half the cache). |
| jit/0233 | `asmDispatchRel` assures `dispatchRelSize()` (what it emits) instead of `asmDispatchRel_size` (16 bytes more on a constant-EA page): a caller that had assured its own sized sequence around it (a `bc` exit in line) could get the fragment switch inside that sequence (§27 item 3, round 8's first threading build died of it). Correctness only; no speed claim. |

Builds (`~/w/s9/<v>`): i1 = 0231 (prof `abfceabc`), i2 = 0231–0232 (jitrom `8a525a3c`), **i3 = 0231–0233 (jitrom
`d345895f`, ls `61da71a9`, prof `942384d5`)**; i3t = i3 with the armhf testelf (same patches; fw md5s differ only by
the build path).

Prof effect (prof FINDER2 s; prof builds are not product timings):

| | 9.2.2 i1 → i2 / i3 | 8.6 i1 → i2 / i3 |
|---|---|---|
| prof FINDER2 | 146.9 → 123.6 / 123.8 s | 67.3 → 57.6 / 58.3 s |
| far switches executed | 352.3 → 32.0 / 34.7 M | 216.9 → 28.3 / 29.7 M |
| samples on the landing's first word | 7.17 → 0.99 % | 5.98 → (n/a) |
| evicted pages | 1101 → 1016 / 1046 | 231 → 269 / 270 |
| translated words | 32.1 → 30.7 / 30.7 M | |

Fewer, larger fragments cost no measurable translation cache pressure (2.26 k client pages at the Finder; evictions
flat on 9.2.2, +17 % on 8.6 with no time cost). Cost per far switch from the product chains: ~26 ns (9.2.2: 8.25 s for
~317 M fewer), ~17 ns (8.6).

### Correctness

- `check_series.sh last` on 0227–0233: no offset/fuzz, 11/11, test_bcl / test_div / test_smc pass, J1-U 364 cases,
  fpu_ieee 60000 vectors 0 failures, **81 `-Wall` warnings (same as h8)**.
- Lock-step (`s9/ls.sh`, ls fw `61da71a9`): **9.2.2 100 M instructions, 32.29 M blocks checked, clean**
  (`s9/r/ls922_i3`, MiSTer1); **8.6 100 M, 32.29 M blocks, clean** (`s9/r/ls86_i3`, MiSTer2). Lock-step builds use the
  same fragment size, so 0232/0233 are covered directly.
- Linux JIT diff set (`diffi2.sh i3`, MiSTer2): **60/60 + SMC (REGS 00) at heat 0 and 0x80000009**.
- Every product and prof boot this round (9.2.2 × 21, 8.6 × 21, OS X × 6) ended in a clean guest Shut Down (Cuda
  POWER_DOWN).

### Results (product fw, same folder/script/core both sides, one board.lock per boot, DISK=ddr, NET=0, MMIDLE=20)

Paired chain c1 `K i3 i3 K i3 K K i3`, K = kit h8 `b2d8dba4`, FINDER2 = s after OF `ok`:

| OS (board) | K (h8) | i3 | mean K → i3 |
|---|---|---|---|
| 9.2.2 (MiSTer1) | 104.6 / 103.8 / 105.2 / 104.0 | 96.1 / 95.7 / 96.5 / 96.3 | **104.40 → 96.15 s (−8.25 s, −7.9 %)** |
| 8.6 vB1_10 (MiSTer2) | 49.7 / 49.7 / 49.6 / 49.8 | 45.9 / 46.5 / 46.6 / 46.8 | **49.70 → 46.45 s (−3.25 s, −6.5 %)** |

Ranges disjoint (9.2.2 K 103.8–105.2, i3 95.7–96.5; 8.6 K 49.6–49.8, i3 45.9–46.8). Singles before the chain: i2
96.0 / 45.8 s, i3 97.4 / 46.6 s (0233 is not expected to change the time; the i2/i3 singles are within one chain's
spread of each other).

Cumulative, chain c4 `g3 i3 i3 g3 i3 g3 g3 i3`, g3 = round 7's kit `2c6f85ff` (jit/0227–0229):

| OS (board) | g3 | i3 | mean g3 → i3 |
|---|---|---|---|
| 9.2.2 (MiSTer1) | 107.4 / 106.7 / 107.5 / 107.3 | 95.8 / 95.8 / 95.7 / 95.7 | **107.23 → 95.75 s (−11.48 s, −10.7 %)** |
| 8.6 vB1_10 (MiSTer2) | 50.1 / 51.0 / 50.9 / 50.1 | 45.8 / 46.5 / 46.5 / 46.6 | **50.53 → 46.35 s (−4.18 s, −8.3 %)** |

OS X 10.1 (MiSTer2, chain c2b `K i3 i3 K`, S = 240, shots every ~15 s from ~154 s): K's first shot (154 s) has the menu
bar only, the Dock by the second (170 s); **both i3 boots have the Dock in the first shot (157 s)**: the Dock comes
earlier by somewhere between a few s and ~15 s (shot spacing). **Guest Shut Down K 36 / 36 s, i3 31 / 31 s.** Rounds 7 and 8 showed no
OS X change at this resolution. (Chain c2 at S = 620, stopped after two boots for the shorter cap: K Shut Down 36 s, i3 31 s, both clean;
the i3 boot's `step.sh` end line was lost because `step.sh` was replaced while it ran, `run_main.out` has the
Cuda POWER_DOWN.)

### Profile of i2 (prof fw `3c07e221`, 9.2.2 to FINDER2; i3 differs only by 0233)

Prof boot `s9/r/922_b2_0pi2` (MiSTer1, prof FINDER2 123.6 s). Product-equivalent shares (`tcseq.py` for translated
code, host functions from `jitromprof.nm`; the in-code counters, 20.4 %, and the prof-only C, 4.4 %, taken out):

| bucket | 9.2.2 |
|---|---|
| translated code: guest ops and the rest | 35.1 % |
| … inline loads/stores | 9.3 % |
| … direct exits out of the page | 7.7 % |
| … IB-hash exits | 6.0 % |
| … same-page branches | 3.6 % |
| … GPR loads / stores / CR stores off r11 | 3.1 / 2.5 / 1.9 % |
| … of which far fragment switches left (landing word + `b`) | 1.5 % |
| C: load/store slow paths, soft-TLB fills (`ppc_effective_to_physical`, `jitcLsFast`, `jitcLsStore_asm`, fills, physical r/w) | 6.8 % |
| C: dispatcher (`ppc_new_pc_common`) + interpret-first | 4.8 + 0.7 % |
| C: MMIO / bus | 1.8 % |

The direct exits no longer have a hot first word: their samples are spread over the template (no word above 0.45 % of
all).

### Item outcomes

| §27 item | outcome |
|---|---|
| 1. what reaches the hot far direct exits | fragment switches; **jit/0232** (above) |
| 2. conditional bcctr per-site layout | dropped at step 2: round 8's counters give ~6 M executions at always-taken bcctr sites and ~4.5 M at never-taken conditional-return sites; at this round's ~26 ns per far taken branch that is ~0.3 s (< 1 %) |
| 3. emitAssure / asmDispatchRel size mismatch | **jit/0233** |
| 4. dispatcher per-reason split | not reached (the round stop rule fired on item 1's gain); stays in Next |

### Next (ranked; 9.2.2 FINDER2 from 96.2 s, 8.6 from 46.4 s)

1. **The far fragment switches left** (34.7 M on 9.2.2, 29.7 M on 8.6, ~1.5 % product): allocate a page's next fragment
   next to its current one when that one is free (a free bitmap instead of the LIFO list), or 8 KB fragments if the
   cache holds (2.26 k pages × 8 KB would be over half the cache: measure evictions). Upper bound ~0.9 s (9.2.2), ~0.5
   s (8.6). **Estimate −0.4 to −0.8 s, −0.2 to −0.4 s.**
2. **Dispatcher per-reason split** (4.8 % product, 4.47 M entries on 9.2.2): bctr hash slow paths are the biggest known
   class (1.30 M), then blr (0.64 M), program exceptions (1.48 M `twi` from the 68k emulator, guest work) and budget
   expiries (not counted yet). Count first; estimate unknown.
3. **C load/store slow paths and soft-TLB fills** (6.8 %): 5.66 M fills (1.8 M conflicts) on 9.2.2; round 8's
   second-level table was slower. Look at the fill path itself (`ppc_effective_to_physical` 1.9 % product) before
   another table. Estimate −0.5 to −1 s.
4. The guest ops (35 %) only move with a register allocator across blocks (CR field and the hot GPRs in host
   registers): a redesign round, write it up as a proposal before starting.

### Campaign stop rule (skill `jit-speed-round`)

Not fired. Two rounds in a row under 1 % on both OSes: no (round 8 −3.0 / −2.0 %, round 9 −7.9 / −6.5 %). Largest
addressable core #1 bucket under 3 % with no item ≥ 1 %: no (inline loads/stores 9.3 %, direct exits 7.7 %, C
load/store 6.8 %, dispatcher 4.8 %; item 3 estimated ~0.5–1 %). Time outside core #1: no (the prof FINDER2 follows the
product time, core #1 never idles). Only redesigns left: no (items 1–3 are local changes).

## 29. jit/0234–0236: far fragment switches and the dispatcher measured and dropped, the page-table walk off gMemory (2026-12-06)

Round 10: work §28's Next list from the kit i3 (`d345895f`, jit/0231–0233, installed on both boards; K = i3 in every
chain). Branch `claude/jit-speed10-6334c0`, base main 8c3c117. Box tree `~/Development/MacG3-s10` (its `pearpc` copied
from `MacG3-s9`: an `rsync --delete` of the worktree, whose `pearpc` submodule is empty, wipes it), builds
`~/w/s10/<v>` (`build_s10.sh`), patch history `~/w/s10/pp` (git, base = the series to 0233; branch `frag-dropped` holds
the dropped item 1 patches). Board folder **`/media/fat/macg3/s10/`** on both boards, scripts `sw/g3cpu/tests/s10/`
(= s9's; `setup.sh` takes `run_main.sh` from s9; `boot_lockstep.sh` copied from the repo). MiSTer2 was in use for a
user OS X session from 16:20 to 16:41; the 8.6 runs waited for it.

### Item outcomes

| §28 item | counted (9.2.2 to the Finder; 8.6 in brackets) | outcome |
|---|---|---|
| 1. far fragment switches left | 33.9 M executed: the adjacent fragment allocated but the gap ≥ 20 bytes 1.75 M, the adjacent fragment free but another one taken 0.19 M, **the adjacent fragment owned by another page 32.0 M** (23.8 k of 26.3 k far sites) | dropped at step 2 |
| 2. dispatcher per-reason split | 4.46 M entries (2.29 M) | dropped at step 2 (below) |
| 3. C load/store slow paths + soft-TLB fill | 5.6 M walks (3.6 M), ~300 ns each, 1.4 % of all samples + 0.7 % in `ppc_read/write_physical_word` | **jit/0235 + jit/0236**: real on 9.2.2, flat on 8.6 |
| 4. register allocator across blocks | — | proposal only (below) |

Item 1 (prof build j1, a per-reason counter at each far switch's landing, patches in the session notes
`jit-speed10-dropped/`): a doubly linked free list that hands a page the fragment after its current one when that one is
free, and runs on into it whatever the gap, removes only reasons 0 and 1: ~1.9 M executions × ~26 ns (§28's cost per
far switch) = **0.05 s**. The rest are pages translated at different times: a page that grows takes a fragment long
after its neighbour went to another page. 8 KB fragments would roughly halve the 32 M (~0.45 s, 0.5 %) at the price of
twice the per-page minimum (2.26 k pages × 8 KB = 18 MB of the 32 MB cache). Both under the 1 % bound; dropped.

Item 2 (jit/0234, prof only: dispatcher entries by reason, `[PROF] dispr`):

| | 9.2.2 | 8.6 |
|---|---|---|
| dispatcher entries (`ppc_new_pc_common`) | 4.46 M | 2.29 M |
| … segment ends that used up the link budget | 0.20 M | 0.17 M |
| … other segment ends (hash-exit misses, exits through the stubs) | 3.68 M | 1.83 M |
| … of them program exceptions (`twi` from the 68k emulator) | 1.46 M | 0.20 M |
| … same-page links (`ppc_link_c`) | 0.58 M | 0.29 M |
| answered by the C IB-hash probe (mostly the way back from interpreted blocks) | 3.54 M | 1.86 M |
| `jitcNewPC` lookups (IB conflict / empty misses) | 0.92 M (0.59 / 0.12 M) | 0.43 M (0.25 / 0.08 M) |
| interpret-first blocks (instructions) | 3.54 M (31.8 M) | 3.26 M (27.3 M) |
| ext / dec interrupts taken | 64 k | 34 k |

By samples (i3 prof, 9.2.2), `ppc_new_pc_common` is 3.6 % of all: 43 % of it the inlined interpret-first loop
(`ppc_jitc_interp_block`), 9 % prof-only (`jprof_dispatch`), 48 % the dispatch itself (~470 ns an entry, mostly cache
misses on state it touches once per entry). No single reason has a ≥ 1 % fix: program exceptions in translated code still
need the MSR context switch (≤ 1.46 M × ~0.6 µs = 0.9 s if all of it went), the IB hash is already 14 bits 2-way
(jit/0153, 0186; doubling it halves ~0.6 M conflicts, ~0.6 s at best, against more D-cache misses on every hash exit),
budget expiries are 0.2 M, and the interpreted blocks are the heat policy (jit/0195; heat 8 vs 32 was flat).

### Changes

| patch | what |
|---|---|
| jit/0234 | Prof builds: `gJpDispR[8]`, dispatcher entries by reason (table above); `prof.cc` prints `[PROF] dispr`. Product and lock-step code unchanged. |
| jit/0235 | `ppc_effective_to_physical`: when both PTEGs are in RAM (always, for Mac OS), scan them off `gMemory` with one compare per PTE (V, VSID, H and API are the whole first word; same matches in the same order, same exceptions), and write R/C back only when a bit changes (it rewrote the second PTE word on every walk). The walk had gone through `ppc_read_physical_word` for every PTE word. |
| jit/0236 | `PPC_CPU_State.bat_segs`: bit s = a valid DBAT (16 + s: IBAT) can match an EA in segment s, recomputed by `ppc_bat_segs_update` at every BAT setter (`mtspr` helper, `ppc_cpu_map_framebuffer`, state restore); the walk skips the BAT loops for other segments. In the state struct, so lock-step's state copies carry it. |

Builds (`~/w/s10/<v>`): j3 = 0234 (prof `5c08950e`), j4 = 0234–0235 (jitrom `223be814`, ls `2c6f6e2f`, prof
`32b3f5a2`), **j5 = 0234–0236 (jitrom `343e0c41`, ls `3afd8313`, prof `174e1edb`)**; j4t / j5 testelf = the same with
the armhf testelf.

Prof effect (9.2.2, share of all samples, i3 → j4 → j5): `ppc_read_physical_word` 0.38 → 0 %,
`ppc_write_physical_word` 0.33 → 0.22 → 0.22 %, `ppc_effective_to_physical` 1.38 → 1.38 → 1.33 %. What is left of the
walk is memory latency: the PTEG line (hashed, a miss nearly every time) and the first touch of the state it reads.

### Correctness

- `check_series.sh last` on 0227–0236: no offset/fuzz, 11/11, test_bcl / test_div / test_smc pass, J1-U 364 cases,
  fpu_ieee 60000 vectors 0 failures, **81 `-Wall` warnings (same as i3)**; also on 0227–0235 (j4).
- Linux JIT diff set (`diffi2.sh`, MiSTer2): **j4 and j5 60/60 + SMC (REGS 00) at heat 0 and 0x80000009**.
- Lock-step (`s10/ls.sh`, ls fw `3afd8313`): **j5 9.2.2 100 M instructions, 32.29 M blocks checked, clean**
  (`s10/r/ls922_j5`, MiSTer1); **j5 8.6 100 M, 32.29 M blocks, clean** (`s10/r/ls86_j5`, MiSTer2). The walk and
  `bat_segs` are shared by the lock-step build, so 0235/0236 are covered directly.
- Every product and prof boot this round (9.2.2 × 31, 8.6 × 21, OS X × 4) ended in a clean guest Shut
  Down (Cuda POWER_DOWN).

### Results (product fw, same folder/script/core both sides, one board.lock per boot, DISK=ddr, NET=0, MMIDLE=20)

Paired chains, K = kit i3 `d345895f`, FINDER2 = s after OF `ok`:

| chain | OS (board) | K | candidate | mean K → candidate |
|---|---|---|---|---|
| c1 `K j4 j4 K j4 K K j4` | 9.2.2 (MiSTer1) | 95.3 / 95.9 / 95.5 / 95.9 | j4 95.3 / 94.9 / 95.0 / 95.2 | 95.65 → 95.10 s (−0.55 s, −0.58 %), ranges touch at 95.3: **flat** |
| c1 | 8.6 vB1_10 (MiSTer2) | 46.5 / 46.6 / 45.8 / 46.7 | j4 45.4 / 46.3 / 46.2 / 46.2 | 46.40 → 46.03 s (−0.8 %), overlap: **flat** |
| c2 `K j5 j5 K j5 K K j5` | 9.2.2 (MiSTer1) | 95.8 / 95.8 / 95.6 / 95.8 | j5 94.9 / 94.8 / 94.9 / 95.0 | **95.75 → 94.90 s (−0.85 s, −0.89 %), disjoint: real** |
| c2 | 8.6 vB1_10 (MiSTer2) | 46.4 / 45.8 / 46.6 / 45.8 | j5 46.1 / 47.4 / 45.5 / 46.2 | 46.15 → 46.30 s (+0.3 %), overlap: **flat** |

The K boots ran ~0.6 s faster on 9.2.2 than round 9's c1 i3 boots (96.15 s): other day's folder and chain; comparisons
are within a chain only. 8.6 is flat in both chains: fewer walks (3.6 M) and a kit spread (45.8–46.7) wider than the
expected ~0.3 s.

Attribution, chain a1 `j4 j5 j5 j4 j5 j4 j4 j5` (9.2.2, MiSTer1): j4 95.6 / 95.1 / 95.0 / 95.4 (95.28), j5 94.8 / 95.0 /
94.9 / 95.1 (94.95): jit/0236 on its own −0.33 s (−0.35 %), ranges overlapping; jit/0235 on its own (c1) −0.55 s, ranges
touching. Neither is separable from the noise alone; together (c2) they are. Both stay: they cut the same function's
cost (0235 the `ppc_read/write_physical_word` calls, 0.5 % of all samples; 0236 the BAT loops), and j5 was faster than
j4 in each of a1's four pairs.

OS X 10.1 (MiSTer2, chain c3 `K j5 j5 K`, S = 240, shots every ~15 s from ~156 s): menu bar and Dock in the first
shot (156–157 s) of all four boots, shot sizes the same K vs j5; guest Shut Down 31 s in all four, clean. No change
visible at this resolution.

### Profile (prof, 9.2.2 to the Finder; product-equivalent shares)

Prof boots `s10/r/922_p0_0pi3` (i3, prof FINDER2 123.3 s) and `s10/r/922_g2_1pj5` (j5, 122.4 s); in-code counters
(20 %) and prof-only C (`jprof_ls`, `jprof_ls_finish`, `jprof_ib_miss`, 4.4 %) taken out:

| bucket | i3 | j5 |
|---|---|---|
| translated code: guest ops and the rest | 35.1 % | 32.9 % |
| … inline loads/stores | 9.0 % | 12.0 % |
| … direct exits out of the page | 7.6 % | 7.6 % |
| … IB-hash exits | 6.1 % | 6.1 % |
| … same-page branches | 3.6 % | 3.6 % |
| … GPR loads / stores / CR stores off r11 | 3.3 / 2.5 / 1.8 % | 3.1 / 2.5 / 1.9 % |
| C: load/store slow paths + soft-TLB fills (`ppc_effective_to_physical`, `jitcLsFast`, `jitcLsStore_asm`, fills, physical r/w) | 6.8 % | 5.8 % |
| C: dispatcher (`ppc_new_pc_common`, with the inlined interpret-first loop) + `jitcInterpFirst` | 4.7 + 0.6 % | 4.9 + 0.6 % |

The templates did not change between i3 and j5: the 2-point move between "rest" and "inline loads/stores" is `tcseq.py`
labelling noise between two translation-cache dumps, so read ±2 points on those two rows. 8.6 (i3, prof 57.6 s) has the
same shape; its dispatcher is larger (6.2 %: 3.26 M interpreted blocks against 2.29 M dispatches).
### Proposal: guest registers in host registers across blocks (§28 item 4; written up, not started)

What it would remove. The GPR cache of jit/0151 keeps guest GPRs in r4–r7, r9 only inside a run of native integer
ALU ops: every other op (load/store, branch, CR logic, helper call, fallback) starts with `rcFlush()`, and every block
starts empty. So most operands are still an `ldr`/`str` off r11 (`gCPU`), and every CR result a store. In i3's 9.2.2
profile: GPR loads 3.3 %, GPR stores 2.5 %, CR stores 1.8 % product-equivalent (7.6 %), plus part of the 35 % "guest
ops and the rest"; the inline load/store template (9.0 %) reloads its base GPR the same way.

Shape. A static map of a few guest registers to fixed ARM registers for all translated code: the CR (or the 68k
emulator's busiest fields) and 3–4 GPRs chosen from a count of operand loads/stores by register (the 68k emulator's
register file on 8/9; OS X may want another set, so a per-boot choice at most). Static, not per block: direct links,
link-cache exits and IB-hash exits jump between blocks translated at different times, so every block must agree where
each mapped register lives.

What has to change:
1. Registers. r8 (budget), r10 (soft-TLB), r11 (`gCPU`) are pinned, r0–r3, r12 are template scratch, r4–r7, r9 are the
   jit/0151 cache (callee-saved, so C helpers already preserve them). The static map would take most of r4–r7, r9,
   leaving the block-local cache one or two slots (or none).
2. Memory exactness at every way out to C instead of in the templates: the stub table (`ppc_new_pc_asm`,
   `ppc_new_pc_rel_asm`, program / FPU exceptions, `ppc_link_asm`), the gen_ls slow path (`jitcLsFast`,
   `jitcLsStore_asm`: ~25 M calls to the 9.2.2 Finder), the interpreter fallbacks (`jitcInterp`, 2.1 M), the prof
   counters, `ppc_jitc_retire_partial`. Each stores the mapped registers before C (C reads `gCPU->gpr[]` / `cr`) and
   reloads them after (C may write them: interpreter ops, exceptions, the dispatcher's interpret-first blocks), the
   dispatcher on its way back (`.Ljump` in `jitc_mmu.S`).
3. Templates: every `asmLDRw_cpu` / `asmSTRw_cpu` of a mapped GPR or the CR becomes a register move or disappears;
   `rcFlush()` stops storing the mapped ones; templates that read the CR from memory (CR logic, `mfcr`, conditional
   branches) read the register.
4. Lock-step compares `gCPU` at block ends: segment exits leave through the stubs, which store first.
5. Exceptions raised from C inside a template (DSI from the slow path, program exceptions) already go through the
   stubs or the slow-path call, so they see stored values.

Estimate. The removable part is the mapped registers' share of the 7.6 %: with 4 GPRs + CR perhaps half, ~3–4 %, less
a store and a load per mapped register on ~30 M C calls to the 9.2.2 Finder (~0.5–1 %) and less what the jit/0151
cache already saves. Net **~2–3 % on 9.2.2**, 8.6 unknown until counted; a change to most templates, all stubs and the
slow paths. First step if wanted: a prof count of GPR / CR operand loads and stores by register (executed), on 9.2.2,
8.6 and OS X, to see whether a small fixed set covers most of them.

### Next (ranked; 9.2.2 FINDER2 from ~94.9 s, 8.6 from ~46.2 s)

Every local item left is estimated under 1 % on its own:

1. **Stores into pages with translated code** (16.5 M to the 9.2.2 Finder, 8.6 M on 8.6): each leaves the inline
   template for `jitcLsStore_asm` (0.9 % of all samples) or `jitcLsFast`; the ones `jitcLsStore_asm` finishes itself
   hit a line with no translated word (split not counted yet). Checking the line map (`gJitcLineMap`) in the inline store template would keep them in line, at a few words
   per store template. Count first: the stores whose line bit is clear, and the call overhead each. Estimate
   −0.3 to −0.8 s on 9.2.2.
2. **Interpret-first cost** (31.8 M instructions in 3.54 M blocks on 9.2.2, 27.3 M / 3.26 M on 8.6; ~100 ns an
   instruction with the dispatcher round trip; the larger share on 8.6): a tighter interpreter loop (no per-instruction
   `pc` / `npc` / `current_opc` stores where the op does not read them) or a per-OS heat. Estimate −0.3 to −0.8 s on 8.6.
3. Far fragment switches between pages (32 M, ≤ 0.9 s if all went): keep a page's next fragment free for it (an extent
   per page) or 8 KB fragments; ≤ 0.4 s realistically.
4. IB-hash conflicts (0.59 M on 9.2.2): 15 bits instead of 14, ≤ 0.6 s minus the extra D-cache misses.
5. Program exceptions without the C dispatcher (1.46 M on 9.2.2, 0.2 M on 8.6), ≤ 0.5 s.
6. The register allocator across blocks: the proposal above, ~2–3 % on 9.2.2 for a large change.

### Campaign stop rule (skill `jit-speed-round`)

Not fired, but close:
- Two rounds in a row under 1 % on both OSes: round 10 is under 1 % on both (9.2.2 −0.89 %, 8.6 flat); round 9 was
  −7.9 / −6.5 %. **One more round under 1 % on both fires it.**
- Largest addressable bucket under 3 % with no item ≥ 1 %: half true. No Next item is estimated at ≥ 1 % (above), but
  the large buckets are still there (inline loads/stores ~9–12 %, direct exits 7.6 %, hash exits 6.1 %, C ld/st 5.8 %,
  dispatcher 4.9 %): their templates have been through rounds 2–9 and the ideas left for them are the items above.
- Time outside core #1: no (prof FINDER2 follows the product time; core #1 never idles before the Finder).
- Only redesigns left: not yet (items 1–5 are local), but each is estimated < 1 %, and the one larger idea is the
  register-allocator redesign (~2–3 %, under the rule's ~5 %).

## 30. jit/0237: stores into code pages in the cold stub tried twice, slower; every other item under its bound; the campaign stop rule fires (2026-12-07)

Round 11: work §29's Next list from the kit j5 (`343e0c41`, jit/0234–0236, installed on both boards; K = j5 in every
chain). Branch `claude/jit-speed11-b7e2`, base main 13435bb. Box tree `~/Development/MacG3-s11` (`cp -a` of
`MacG3-s10`, so `pearpc` is there), builds `~/w/s11/<v>` (`build_s11.sh`), patch history `~/w/s11/pp` (git clone of
s10's, base = the series to 0236; branch `k1-0237` holds attempt 1). Board folder **`/media/fat/macg3/s11/`** on both
boards, scripts `sw/g3cpu/tests/s11/` (= s10's; `setup.sh` takes `run_main.sh` from s10, `boot_lockstep.sh` from
`main/jr`). The hires session ran its own core on MiSTer2 between this round's boots; `run_main.sh` loads the s11 MGL
(kit rbf `MacG3_c833ec0`) at every boot, so every boot here ran the kit core.

### Item outcomes

| §29 item | counted (9.2.2 to the Finder; 8.6 in brackets) | outcome |
|---|---|---|
| 1. stores into pages with translated code | 16.52 M stores finished by `jitcLsStore_asm` (line bit clear) (9.11 M); `jitcLsStore_asm` 0.94 % of prof samples (1.05 %) | **two attempts (jit/0237 k1, k2), both slower: dropped** |
| 2. interpret-first cost | interpret-first ≈ 4 % of prof samples (≈ 7 % on 8.6): handlers `ppc_opc_*` 2.7 % (4.0 %), the loop inlined in `ppc_new_pc_common` ~1.6 % (~2.3 %), `jitcInterpFirst` 0.5 % (0.7 %) | dropped at step 2: the loop is ~35 ARM instructions an instruction, of which the `pc` / `npc` / `pc_ofs` / `current_opc` stores are 4, and every handler reads `current_opc` and may read `pc` / `npc` (exceptions, branches); removable ≤ ~0.2 s (9.2.2), ≤ ~0.3 s (8.6) |
| 3. far fragment switches between pages | 32.0 M (§29) | dropped at step 2: 8 KB fragments ≤ ~0.45 s (0.5 %), at twice the per-page minimum |
| 4. IB hash 15 bits | 0.59 M conflicts (0.25 M) (§29) | dropped at step 2: ≤ 0.6 s (0.6 %) before the extra D-cache misses |
| 5. program exceptions without the C dispatcher | 1.46 M (0.20 M) (§29) | dropped at step 2: ≤ 1.46 M × ~0.6 µs = 0.9 s (0.9 %) if all of it went; 8.6 ≤ 0.12 s |
| 6. register allocator across blocks | — | proposal (§29), not started: needs the user's OK |

### Item 1: what was tried

The 9.2.2 boot sends 16.5 M stores into lines of code pages that hold no translated word through the store's cold stub
(jit/0210), a `bl jitcLsStore_asm` (jit/0217), and its `push {r4, r5}`, tag / page / line checks, info-word decode,
`rS` load, store, `pop`, return, `cmp r0` / `beq`, reload, `b` back. Bound at step 2: `jitcLsStore_asm` alone is
0.94 % of all prof samples, ~1.2 % product-equivalent with the call sequence: ≥ 1 %, so implemented.

| build | jit/0237 variant | jitrom / ls / prof |
|---|---|---|
| k1 | the checks and the store emitted in every store's cold stub (~25 words a store); anything else `bl jitcLsFast` directly | `5ba634cf` / `cb50a434` / `c2c81e51` |
| k2 | an 8-word stub: `add r3, r0, #size-1; bl jitcStoreCodeHost; beq slow; ldr rS; [rev]; str; [str rA]; b reload`, with the checks in one shared stackless helper `jitcStoreCodeHost` (`jitc_mmu.S`) | `3ea2d683` / `fa7f3029` / `c7c8890a` |

Prof (9.2.2 to the Finder, same counters, j5 → k1 → k2): `jitcLsStore_asm` 0.94 % → 0 → 0 (`jitcStoreCodeHost` 0.57 %
in k2), translated code 72.7 → 73.1 → 72.8 %, `emit_words` 30.57 → 36.76 → 33.02 M (+20 %, +8 %), translation cache
evictions 1043 → 1246 → 1130, page creates 2252 → 2436 → 2321. 8.6: `emit_words` k1 20.9 M, k2 19.1 M.

The C time went, and the product boot got slower in both chains, on both OSes (below). What the stub change adds is
code in the translation cache: every store site's cold stub grows (k1 +~20 words, k2 +~6), the cache fills sooner
(evictions +8–20 %), and the cold stubs sit after each run inside the same 4 KB fragments as the hot code, so the hot
set spreads over more I-cache lines and pages. One shared routine that stays in the I-cache was cheaper than per-site
code, the same lesson as §26 (shorter templates). A variant with no stub growth (a leaner `jitcLsStore_asm` without
the `push`/`pop`) saves at most a few cycles of the ~0.9 %: under the bound.

jit/0237 is not in the series (`sw/g3cpu/patches/jit` ends at 0236, as the kit): both versions are in the session
notes `jit-speed11-dropped/` and on the box in `~/w/s11/dropped/` and `~/w/s11/pp` (branch `k1-0237`, `master` = k2).

Same-day prof boots (MiSTer1, 9.2.2 to the Finder, prof FINDER2 / time in translated code / time in C):

| prof build | FINDER2 | translated code | C | notes |
|---|---|---|---|---|
| pK (j5 prof `174e1edb`) | 122.0 s | 88.77 s | 33.23 s | `jitcLsStore_asm` 1.23 s |
| pk1 | 123.4 s | 90.18 s (+1.41) | 33.22 s | `jitcLsStore_asm` −1.23 s, `JITC::coldFlush` +0.23 s, `platform_sync_icache` +0.10 s, small rises elsewhere |
| pk2 | 123.3 s | 89.74 s (+0.97) | 33.56 s | `jitcStoreCodeHost` 0.70 s in place of `jitcLsStore_asm` |

So the store path itself got cheaper in C, and translated code got slower by more than that: ~16 M executions of the
per-site stub take longer than the shared call did, plus the spread of the hot code. Neither build is kept.

### Correctness (both builds; neither is kept)

- `check_series.sh last` on 0227–0237, k1 and k2 versions (`~/w/s11/cs.log`, `cs2.log`): no offset/fuzz, 11/11, test_bcl /
  test_div / test_smc pass, J1-U 364 cases, fpu_ieee 60000 vectors 0 failures, **81 `-Wall` warnings (same as j5)**.
- Linux JIT diff set (`s11/diffi2.sh`, MiSTer2): **k1 and k2 60/60 + SMC (REGS 00) at heat 0 and 0x80000009**.
- Lock-step (`s11/ls.sh`, ls fw `cb50a434`): **k1 9.2.2 100 M instructions, 32.29 M blocks checked, clean**
  (`s11/r/ls922_k1`). Under lock-step `tag_x` is never set, so this covers the stubs' fall-through to `jitcLsFast`, not
  the new store; the diff set and the boots cover that.
- Every boot this round (9.2.2 × 21 on MiSTer1, 8.6 × 20 on MiSTer2) ended in a clean guest Shut Down (Cuda
  POWER_DOWN), AXI errors 0, core #1 STOPPED.

### Results (product fw, same folder/script/core both sides, one board.lock per boot, DISK=ddr, NET=0, MMIDLE=20)

Paired chains, K = kit j5 `343e0c41`, FINDER2 = s after OF `ok`:

| chain | OS (board) | K | candidate | mean K → candidate |
|---|---|---|---|---|
| c1 `K k1 k1 K k1 K K k1` | 9.2.2 (MiSTer1) | 94.6 / 94.8 / 94.7 / 95.0 | k1 95.3 / 95.6 / 95.7 / 95.6 | 94.78 → 95.55 s (**+0.77 s, +0.81 %, disjoint: slower**) |
| c1 | 8.6 vB1_10 (MiSTer2) | 45.9 / 46.3 / 46.1 / 46.1 | k1 46.1 / 46.6 / 46.7 / 46.7 | 46.10 → 46.53 s (+0.43 s, +0.9 %, touching at 46.1: slower / flat) |
| c2 `K k2 k2 K k2 K K k2` | 9.2.2 (MiSTer1) | 94.7 / 94.9 / 94.7 / 95.2 | k2 95.5 / 95.7 / 95.5 / 95.6 | 94.88 → 95.58 s (**+0.70 s, +0.74 %, disjoint: slower**) |
| c2 | 8.6 vB1_10 (MiSTer2) | 46.1 / 45.5 / 46.5 / 46.4 | k2 47.0 / 46.8 / 46.9 / 46.6 | 46.13 → 46.83 s (**+0.70 s, +1.5 %, disjoint: slower**) |

Gate boots (first after a core load, not in the chains): k1 9.2.2 96.8 s, 8.6 47.6 s; k2 9.2.2 95.3 s, 8.6 46.7 s.
`run_main`'s 5-s-poll FINDER line reads 60–62 s for k1/k2 boots on 8.6 against 55–57 s for K: the same ~0.5 s,
crossing a poll tick. No OS X chain: no candidate passed step 4.

Round result: **no gain on either OS** (the only implemented item is slower on both); K = j5 stays the best build.

### Next (ranked; 9.2.2 FINDER2 ~94.8 s, 8.6 ~46.1 s, kit j5)

No local item left is estimated at ≥ 1 % on either OS:

1. The register allocator across blocks (§29 proposal): ~2–3 % on 9.2.2 for a change to most templates, all stubs
   and the slow paths. First step if wanted: a prof count of GPR / CR operand loads and stores by register.
2. An op-specialised interpreter for interpret-first blocks (the 20 or so ops that make up most of the 25–32 M
   interpreted instructions, decoded once, in one loop): interpret-first is ~4 % of 9.2.2 and ~7–9 % of 8.6; halving
   it would be ~2 % / ~4 %, but it is a second interpreter to keep exact (lock-step does not cover it: it never
   interprets first). A redesign in the rule's sense.
3. The items dropped above at their bounds (8 KB fragments ≤ 0.5 %, IB hash 15 bits ≤ 0.6 %, program exceptions
   ≤ 0.9 %), if a later change moves their counts.

### Campaign stop rule (skill `jit-speed-round`): **fires**

- Two consecutive rounds under 1 % on both 9.2.2 and 8.6: round 10 −0.89 % / flat, **round 11 no gain on either OS**
  (the one implemented item is +0.7–0.8 % slower on 9.2.2 and +0.9–1.5 % on 8.6). **Fired.**
- No Next item estimated at ≥ 1 %: true for every local item (above). The large buckets remain (inline loads/stores,
  direct and hash exits, interpret-first), but what is left for them are redesigns.
- Only redesigns left: yes. The register allocator (~2–3 %) and an op-specialised interpreter (~2 % / ~4 %) are each
  under the rule's ~5 % and are written up here and in §29 instead of started.

Recommendation: stop the JIT speed campaign at kit j5. Rounds 9–11 took the 9.2.2 Finder from 107.2 to ~94.8 s and
8.6 from 50.5 to ~46.1 s, all of it in rounds 9–10; the next step is a redesign, best started only if boot time becomes the project's main
goal again. What a redesign would need is in §29 (register allocator: a static map of 3–4 guest GPRs + CR to
r4–r7/r9, stores/reloads at every way out to C, template rewrites, lock-step at block ends) and item 2 above (an
interpreter for the hot ops with its own exactness tests, since lock-step never sees interpret-first blocks).

**Decision (2026-12-07, user): campaign stopped.** Kit stays at j5 `343e0c41`. No more JIT speed rounds; a
redesign (register allocator, op-specialised interpreter) only on a new, explicit user request.

## 31. jit/0238–0241: the GPR cache off, guest CR, XER and three GPRs in host registers across blocks (2026-12-07)

On a new explicit user request after §30's stop ("Work on Register allocator across blocks", §29 item 6). Branch
`claude/jit-regmap-b7e2` (from main 4958a00), same box tree / board folders / scripts as §30 (`~/w/s11`,
`/media/fat/macg3/s11`, `sw/g3cpu/tests/s11`); `build_s11.sh` now passes `JITFLAGS` to the firmware make. K = kit
j5 `343e0c41` throughout.

### Step 1: which guest state the translated code loads and stores

Every `ldr`/`str rX, [r11, #ofs]` in the translation-cache dump at the Finder, weighted by the prof samples on it
and the word after it (sampling skid), summed by `PPC_CPU_State` field (scratch `r11reg.py`, pK 9.2.2 and pk1 8.6
dumps). Shares of all r11 load/store samples:

| field | 9.2.2 | 8.6 |
|---|---|---|
| CR | 14.4 % | 18.4 % |
| XER | 7.3 % | 7.6 % |
| `current_code_base` (cross-page exits) | 6.9 % | 6.6 % |
| guest r29 / r24 / r4 | 5.6 / 5.6 / 5.2 % | 6.1 / 5.3 / 5.5 % |
| r27 / r3 / LR | 5.0 / 4.4 / 4.9 % | 4.6 / 5.2 / 4.6 % |
| IB-hash exit loads (`jit_ib_hash`, `jit_ib_tag`) | 8.3 % | 7.6 % |

The same set leads on both OSes (the 68k emulator's registers), so one static map fits both.

### Side finding: the jit/0151 GPR cache is a net loss (n0)

n0 = j5 built with `-DMACG3_JIT_NO_RC` (jitrom `1c1eaf65`, ls `9295011f`). The block-local cache loads operands into
r4–r7/r9, moves them to the template registers and back, and writes them back at every non-ALU op; runs between
memory ops are short, so that costs more than the loads it saves.

| chain | OS | K | n0 | mean |
|---|---|---|---|---|
| c3 `K n0 n0 K n0 K K n0` | 9.2.2 (MiSTer1) | 94.8 / 95.0 / 94.8 / 95.0 | 90.4 / 90.2 / 90.5 / 90.5 | **94.90 → 90.40 s (−4.50 s, −4.7 %), disjoint** |
| c3 | 8.6 (MiSTer2) | 45.6 / 46.1 / 45.7 / 46.4 | 44.6 / 44.2 / 44.2 / 44.1 | **45.95 → 44.28 s (−3.6 %), disjoint** |

n0's code (cache off) is what jit/0238 builds too (the map takes the cache's registers). The cache switch alone as a
patch is `sw/g3cpu/patches/jit-pending/0240` (`MACG3_JIT_RC` opt-in), not in the series: with 0238 it is redundant.

### Changes

| patch | what |
|---|---|
| jit/0238 | `jitc_map.h`: r4 = XER, r5–r7 = guest r29, r24, r4, r9 = CR in all translated code (the GPR cache is off with it). `asmLDRw_cpu` / `asmSTRw_cpu` turn accesses to them into moves. Memory is made exact at every way out to C: `exit_site` and `ppc_link_asm` store the five, `.Ljump` loads them, helper calls go through `jitcCallMap` (`stubs[PPC_STUB_MAPCALL]`: store, call r12, load), the load/store slow path stores a mapped rS and loads a mapped rD / rA, `divw`/`mftb`/prof helpers are called directly. Offsets for the asm side in `jitc_map.h` with a `static_assert` (`jitc_common.h`'s `cr`/`xer` leave out the padding before `fpr[]`: m1 stored CR into `fpr[31]` and failed the diff set 29/60). |
| jit/0239 | `asmSrc_cpu`: the mapped register itself as a source. `gen_cr_insert` reads XER and inserts into CR in place (5 → 2 instructions after every compare and Rc = 1 op), the conditional branch tests CR in place, `gen_ls` computes the EA from a mapped rA/rB, stores a mapped rS and loads a mapped rD directly. |
| jit/0241 | `asmDst_cpu` / `asmPut_cpu`: addi, addis, ori, the compares, add, subf, and, or (mr), xor and rlwinm read and write mapped registers in place. |

Builds (`~/w/s11/<v>`): m2 = 0238 (jitrom `ed0dce2f`), **m3 = 0238–0239 (jitrom `103f71ab`, ls `b0929ead`, prof
`321241e0`)**, m4 = 0238–0241 (jitrom `7e912880`, ls `db9b22c6`, prof `ab5d4307`). jit/0241 is not in the series
(attribution below): it is in `sw/g3cpu/patches/jit-pending/` with 0240.

### Correctness (m3 = the series 0234–0239)

- `check_series.sh last` on 0227–0239 (`~/w/s11/cs4.log`): no offset/fuzz, 11/11, test_bcl / test_div / test_smc
  pass, J1-U 364 cases, fpu_ieee 60000 vectors 0 failures, **81 `-Wall` warnings (same as j5)**. Also with 0241
  (`cs3.log`): same.
- Linux JIT diff set (`s11/diffi2.sh`, MiSTer2): **m2, m3, m4 60/60 + SMC (REGS 00) at heat 0 and 0x80000009**; the
  cache-off testelf (`-DMACG3_JIT_NO_MAP -DMACG3_JIT_NO_RC`) and the map-off one (`-DMACG3_JIT_NO_MAP`) too. m1
  (wrong asm offsets) 31/60 and 18/60: the diff set caught it.
- Lock-step (`s11/ls.sh`): **m3 9.2.2 100 M instructions, 32.29 M blocks, clean** (ls `b0929ead`); **m3 8.6 100 M,
  32.29 M blocks, clean**; also clean: n0, m2 and m4 on 9.2.2. The lock-step build carries the map, the stub
  stores / `.Ljump` loads and the trampoline, so the state compared at every block end is the stored one.
- Every boot of this work (9.2.2 and 8.6 chains, gates, prof boots, OS X) ended in a clean guest Shut Down (Cuda
  POWER_DOWN), AXI errors 0, core #1 STOPPED.

### Results (product fw, same folder/script/core both sides, one board.lock per boot, DISK=ddr, NET=0, MMIDLE=20)

| chain | OS (board) | A | B | mean A → B |
|---|---|---|---|---|
| c4 `n0 m2 m2 n0 …` | 8.6 | n0 44.1 / 44.1 / 44.1 / 44.2 | m2 44.3 / 44.2 / 44.3 / 44.3 | 44.13 → 44.28 s (+0.3 %): the map with moves alone, flat |
| c5 `n0 m3 m3 n0 …` | 9.2.2 | n0 90.4 / 90.4 / 90.4 / 90.4 | m3 88.3 / 89.4 / 88.5 / 88.0 | **90.40 → 88.55 s (−2.0 %), disjoint** |
| c5 | 8.6 | n0 44.2 / 44.1 / 44.1 / 44.2 | m3 43.0 / 43.2 / 43.1 / 43.1 | **44.15 → 43.10 s (−2.4 %), disjoint** |
| c6 `n0 m4 m4 n0 …` | 9.2.2 | n0 90.7 / 90.2 / 90.4 / 90.7 | m4 88.3 / 88.6 / 88.0 / 88.4 | 90.50 → 88.33 s (−2.4 %), disjoint |
| c6 | 8.6 | n0 44.1 / 44.2 / 44.1 / 44.0 | m4 43.0 / 43.2 / 43.1 / 43.0 | 44.10 → 43.08 s (−2.3 %), disjoint |
| c9 `m3 m4 m4 m3 …` | 9.2.2 | m3 88.5 / 88.2 / 88.4 / 88.4 | m4 88.1 / 88.0 / 88.0 / 88.1 | 88.38 → 88.05 s (−0.37 %): under the 0.5 % bar, **0241 dropped** (8.6 flat: c5 vs c6) |
| c7 `K m3 m3 K …` | 8.6 (MiSTer2) | K 46.1 / 46.1 / 46.1 / 46.1 | m3 43.0 / 43.0 / 42.9 / 42.9 | **46.10 → 42.95 s (−3.15 s, −6.8 %), disjoint** |
| c10 `K m3 m3 K …` | 9.2.2 (MiSTer1) | K 95.0 / 94.7 / 94.8 / 94.5 | m3 88.2 / 88.5 / 88.7 / 88.3 | **94.75 → 88.43 s (−6.33 s, −6.7 %), disjoint** |

Gate boots (first after a core load): m3 9.2.2 88.8 s, m3 8.6 43.1 s, m4 8.6 43.0 s. OS X 10.1 (MiSTer2, chain
c8 `K m3 m3 K`, S = 240): menu bar and Dock in the first shot of all four boots (152–155 s, `osx_mbdock.py`), shot
sizes the same K vs m3, guest Shut Down 31 s in all four, clean. 91 boots in all (MiSTer1 42, MiSTer2 49), every
one a clean Shut Down.

Where the gain comes from (same-day prof, 8.6 to the Finder, n0 → m4): r11 load/store weight (`r11reg.py`) 25.7 k →
15.6 k (−39 %), translated code 68.4 → 66.8 % of samples, prof FINDER2 55.0 → 54.0 s. The map with moves alone (m2)
was flat: a load off r11 hits the L1, and the map adds five stores and loads at every dispatcher exit and helper
call. What pays is reading the registers in place (0239): the CR insert after every compare (5 → 2 instructions),
the CR test of every conditional branch, and every load/store's EA and data.

### Next

- What is left of the r11 traffic is unmapped: guest r3, r27, LR, r5–r7, r1, r0 and the exits' `current_code_base`,
  `jit_ib_hash`, `jit_ib_tag`. All five free callee-saved host registers are used (r8 budget, r10 soft-TLB, r11
  `gCPU`, r12/lr are scratch / call), so a larger map needs one of those freed: not a local change.
- Swapping XER (r4) for guest r3 is the one cheap variant left (r3 5.2–6.8 % of the remaining traffic vs XER's
  ~5.5 %), ≤ 0.5 %.
- jit/0241 (ALU templates in place) and jit/0240 (cache off alone) are in `sw/g3cpu/patches/jit-pending/`.

Recommendation: candidate **m3 jitrom `103f71ab`** (lock-step `b0929ead`) for merge and install: 9.2.2 FINDER2
−6.7 %, 8.6 −6.8 % vs the kit j5 in one chain each, every gate passed.

## 32. jit/0242–0252: what the JIT still interprets on Mac OS X 10.1; FP I/O, SPRs, strings, tlbie, AltiVec in NEON (2026-12-09)

Request (via the coordinator): review which PowerPC instructions the JIT still interprets during an OS X 10.1 boot
and cut that number down; user goal added during the work: **≥ 99 % of guest instructions run as translated code**,
FPGA help allowed. Branch `claude/jit-speed12-osxinterp` (from main bf434c0), box `~/w/s12` (patched tree
`~/w/s12/pp`, branch `s12`; `build_s12.sh`), board folders `/media/fat/macg3/s12` (scripts `sw/g3cpu/tests/s12`,
the kit's `run_main.sh` 6b16019b, core 0704cd22 on both sides). K = kit m3 `103f71ab`; k0 = m3 rebuilt here (12 path
bytes differ, prof `1c53aec9`). "Interpreted" = interpreter fallbacks from translated code (`[PROF] interp`) +
interpret-first instructions (`interp_first insns`); share = of `[PROF] ops`.

### Step 1: measured (prof builds, k0)

| Boot | Guest instructions | Fallbacks | Interpret-first | JIT share |
|---|---|---|---|---|
| OS X 10.1 `-v`, OF `ok` → 250 s (Dock at 212 s prof, 155 s product) | 7.60 G | 33.2 M (0.44 %) | 0.22 M (0.003 %) | **99.56 %** |
| OS X window 60–150 s (kext loading, `-v` console) | 1.86 G | 20.2 M (1.09 %) | 0.07 M | 98.9 % |
| Mac OS 9.2.2 to the Finder | 4.08 G | 2.13 M (0.05 %) | 32.2 M (0.79 %) | **99.16 %** |
| Mac OS 8.6 vB1_10 to the Finder | 2.04 G | 0.90 M (0.04 %) | 23.9 M (1.17 %) | **98.78 %** |

§15's figure (349 M of 8.14 G, 4.3 %) is from rg6 (2026-11-30); jit/0160–0239 had already removed most of it.
The guest CPU is a **7400 (G4)**: `g3core run` defaults to `--pvr 0x000c0201`, so OS X uses AltiVec.

OS X fallbacks to 250 s by opcode (k0): `stfd` 7.19 M, `lfd` 7.11 M, `mtmsr` slow path 3.32 M, `mtsr` 2.91 M (0.84 M
unchanged values), AltiVec arithmetic (op 4) 2.79 M, `mfspr` 1.98 M (HID0 0.34 M, 1023 0.33 M, THRM1–3 0.28 M each,
DEC 0.27 M), `lvx` 1.89 M, `stvx` 1.66 M, `lswx` 0.71 M, `mfsr` 0.55 M, `mtspr` 0.45 M (HID0 0.34 M, DEC 0.11 M),
`fsub` 0.39 M (fp_finish exact-mode slow cases), `sc` 0.39 M, `lvsl`/`lvewx` 0.2 M each.

Core #1 to the Dock (prof, 2 kHz): translated code 65 %, C 35 %; the interpreter side (op functions,
`jitcInterp`, `jprof_interp`, `ppc_set_msr`) **2.3 %**, MMIO 9.2 %, MMU 6.1 %, dispatch 5.6 %, translation 3.7 %.
All fallbacks together are a ~2 % bound on OS X; on 9.2.2 / 8.6 they are smaller still.

### Changes

| Patch | What |
|---|---|
| 0242 | lfd/stfd inline at word alignment (the soft-TLB test asked for 8-byte alignment; both words in the page). Harmless, but not the cause of the lfd/stfd fallbacks (b1 profile unchanged) |
| 0243 | `mfspr` HID0/HID1/THRM3 (loads), 1014/1015/1023 (0), THRM1/THRM2 and DEC (helpers, `asmCALLpure`); `mtspr` HID0 (ICFI/DCFI/BHTCLR cleared), THRM1–3, DEC (`ppc_dec_write`); `mfsr` inline; `mtsr` compares with the SR first and skips the interpreter call when equal (privilege check in front) |
| 0244 | `lvx`/`lvxl`/`stvx`/`stvxl` inline through the soft-TLB (size-16 lookup, MSR[VEC] test, 4 word copies; the block goes on) |
| 0245 | prof builds only: the FP load/store slow path goes through `jprof_ls` (`[PROF] ls op 48–55`) |
| 0246 | **lfd/stfd slow path in C before the interpreter** (`jitcFlsFast`: walk with `PPC_MMU_NO_EXC`, fill, `ppc_read/write_physical_dword`, as the interpreter op; else the interpreter raises the DSI). 0245 showed the 14 M were **I/O**: `empty/io` 5.6 M lfd + 6.4 M stfd, the Rage Pro framebuffer (BAR0 0x82xxxxxx): the `-v` console and the Dock drawn with FP-register copies. Integer I/O already had this path (`jitcLsFast`, jit/0167/0218) |
| 0247 | **AltiVec subset in NEON** (big-endian hosts = the BE8 firmware; there `vr[]` holds guest byte order, so `VLD1.8` gives guest byte i in lane i and `VLD1.16/.32` guest element i in lane i): `vperm` (VTBL), `vsel` (VBSL), `vsldoi` (VEXT), `vmhaddshs` (VMULL/VSHR/VADDW/VQMOVN), `vaddu{b,h,w}m`, `vsubu{b,h,w}m`, `vrl`/`vsl`/`vsr`/`vsra` {b,h,w} (VSHL by masked lane counts; rotate = two shifts + OR), `vand/vandc/vor/vnor/vxor`, `vmaxub/vminub`, `vmrgh/vmrgl` {b,h,w} (VZIP), `vsplt` {b,h,w}, `vspltis` {b,h,w}, `vpkuhum/vpkuwum` (VMOVN), `vpkshus` (VQMOVUN), `lvsl/lvsr`. Saturating ops clear FPSCR.QC and OR it into VSCR[SAT]. MSR[VEC] once per block (clear: the interpreter op raises the exception). Other AltiVec ops and LE hosts (Linux testelf): the interpreter. NEON encoders added to `armv7asm.h`, all 45 forms checked word for word against GNU as. Prof builds key AltiVec fallbacks by decoder index (`op 4`/`op 5` = Rc set) |
| 0248 | `lswi`/`lswx`/`stswi`/`stswx` through a C helper (`jitcLsw`): both pages of the string mapped first (soft-TLB, else walk without exception + fill), then the interpreter's register loop; I/O, DSI or a code page: the interpreter op as before (user request "do the lswx helper next") |
| 0249 | AltiVec element loads/stores `lve{b,h,w}x`/`stve{b,h,w}x` and the `lvx`/`stvx` soft-TLB misses in C (`jitcVls`, interpreter lanes `VECT_*`, MSR[VEC] checked) before the interpreter |
| 0250 | **tlbie class check from the remembered PTE slot**: each listed IB page (jit/0199 class lists) keeps the PTE slot its last check found; a later tlbie of its class keeps the page when that slot (inside the PTE group the current SDR1/SR hash to) still holds a valid PTE for it with the same RPN, else the page-table walk decides as before. Class walks per OS X exec 7,140 → 27 |
| 0251 | **tlbie clears only the soft-TLB slots filled since**: per context, MSR[PR] and congruence class a 16-bit mask of the slots filled since the class last went (set by `jitcTlbNoteFill`, the only fill path); a 64-bit class mask lets tlbie skip the 256-entry I/O cache scan. Sampled host PCs in `jitcTlbInvalidatePage` (v4): one third was the class clear (16 slots × 2 tables per context, a cache line each), one eighth the I/O cache scan |
| 0252 | **Second AltiVec batch in NEON**: vector compares `vcmpequ{b,h,w}`, `vcmpgt{u,s}{b,h,w}` (VCEQ/VCGT; Rc forms set CR6 from an AND/OR reduction with the interpreter's values 0x90/0x60/0x50), `vaddu{b,h,w}s`, `vadds{b,h,w}s`, `vsubu{b,h,w}s`, `vsubs{b,h}s` (VQADD/VQSUB), `vmax`/`vmin` {u,s}{b,h,w}, `vavg` {u,s}{b,h,w} (VRHADD), `vupkhs`/`vupkls` {b,h} (VMOVL), `vpkuhus`/`vpkuwus`/`vpkshss`/`vpkswss`/`vpkswus` (VQMOVN/VQMOVUN), `vmule`/`vmulo` {ub,uh,sb,sh} (VSHRN/VMOVN + VMULL), `vsum4ubs`/`vsum4sbs`/`vsum4shs` (VPADDL + VQADD), `vsum2sws` (64-bit sums, VQMOVN.S64), `vmladduhm` (VMLA), `vmsumubm`/`vmsumuhm`/`vmsumshm` (VMULL, VPADDL, VPADD), `mfvscr`/`mtvscr`. 38 new encoders, all equal to GNU as. Left interpreted: float ops (NEON flushes denormals and returns the default NaN), and `vsubsws`/`vsumsws`, where the interpreter itself is wrong (below) |

Builds (`~/w/s12/<v>`): b1 = 0242–0244 (jitrom `f7cbf84f`), **b3 = 0242–0246 (jitrom `edc0e72a`, ls `0153a6a4`, prof
`532e978e`)**, **v1 = 0242–0247 (jitrom `e293fa05`, ls `93f1e38f`, prof `be70ab84`, testelf-flavour JIT fw `384e4a20`)**.
**v4 = 0242–0250 (jitrom `545a37ac`, ls `619b24a4`, prof `2fb17ead`)**, v5 = 0242–0251 (jitrom `6b28025e`, ls `82659ec9`,
prof `3bae05e4`), **v7 = 0242–0252 (jitrom `b020ecd6`, ls `b265bfd1`, prof `8404f28b`)**; every build 0 firmware warnings.
`platform/baremetal/prof.cc` prints the top 64 fallback keys (was 32).

**Interpreter bugs found by the vector tests** (not changed here, follow-up): the interpreter's `vsumsws` adds vB
word 3 zero-extended (`(sint64)VECT_W(...)`, `VECT_W` unsigned), so a negative word saturates to 0x7fffffff;
`vsubsws` computes vA + (−vB), wrong for vB = INT_MIN (no saturation, or a spurious one); the vector compares with
Rc also set CR6 bits 6 and 4 ("some true"/"some false"), which the architecture leaves 0. The JIT matches the
interpreter where it translates (the compares) and leaves the other two to it, so lock-step and the diff tests
stay exact; fixing them changes guest-visible results and should be its own change, in both interpreters.

### AltiVec check (BE8, `sw/g3cpu/tests/gen_vec_elf.py`)

The Linux diff set runs on an LE host, where jit/0247 is off, so the vector templates are checked on the board:
`gen_vec_elf.py` writes a PPC ELF that sets MSR[VEC], loads v0–v31 from a random table, runs a random loop of the
jit/0247 ops mixed with interpreted ones (`vaddsbs`, `vaddubs`, `vavgub`, `vmaxsh`, `vsum2sws`), lvsl/lvsr on moving
GPRs and table reloads, then prints v0–v31 and VSCR (132 words). Reference: the generic interpreter (`nat-testelf`);
images by `tools/mk_guest_image.sh`; board: `g3core run <fw_jit> --flavour testelf --image jv_N.g3gi`
(`s12/vt/vt.sh`).

| Seeds jv_1–jv_7 (jv_7: only vperm/vsldoi/vsel/vmhaddshs/vpkshus/vrl*) | result | MIPS (jv_1) |
|---|---|---|
| b3 testelf JIT (AltiVec interpreted) vs generic | 7/7 identical | 4.1 |
| v1 testelf JIT (jit/0247) vs generic | **7/7 identical** (all vector registers and VSCR[SAT]) | **12.7** |

jit/0249 added `--mem` (element and quadword loads/stores on two tables 4 MB apart, the same soft-TLB slot: images
jm_1–6), jit/0248 the string ops in `gen_jit_diff_elf.py --mem2 --only` (js_1–6), jit/0252 `--v2` (the batch-2 ops,
the compares half the time with Rc; CR printed after VSCR as `REGS 132`: j2_1–7, plus one image per op, jo_1–65,
`--only <op> --ops 120 --iters 200`). Existing seeds give byte-identical ELFs. All on MiSTer2, references from the
generic interpreter:

| Set | v3 (0242–0249) | v6 (first 0252) | **v7** |
|---|---|---|---|
| jv (batch 1) | 7/7 | 7/7 | **7/7** |
| jm (vector loads/stores) | 6/6 | 6/6 | **6/6** |
| js (string ops) | 6/6 | 6/6 | **6/6** |
| j2 (batch 2 + Rc) | 7/7 (interpreted) | 6/7 | **7/7** |
| jo (one per op) | | 64/65 (`vsumsws`: the interpreter bug above; dropped from 0252) | **65/65** |

Speed of the vector loop itself (BE8 testelf firmware, 20,000 iterations, `jb_1` = the `--v2` mix, `jb_2` = the
batch-1 mix; MIPS of the whole program):

| image | b3 (no vector JIT) | v3 (0247) | **v7 (0247 + 0252)** |
|---|---|---|---|
| jb_1 (batch 2 mix) | 4.2 | 5.8 | **31.0** |
| jb_2 (batch 1 mix + vaddsbs/vaddubs/vavgub/vmaxsh/vsum2sws) | 5.8 | 27.4 | **50.7** |

### Correctness

| Check | b3 (0242–0246) | v1 (0242–0247) |
|---|---|---|
| `check_series.sh last` (box `~/w/s12/cs`, `cs2`) | 0 offset/fuzz, 11/11, bcl/div/smc PASS, J1-U 364, fpu_ieee 60000/0, **81 warnings (= kit)** | same |
| Linux JIT diff set + SMC (`s12/diffi2.sh`, MiSTer2) | 60/60 + SMC at heat 0 and 0x80000009 (b1, b3) | 60/60 + SMC, both heats |
| AltiVec board diff (`gen_vec_elf.py`, 7 seeds) | 7/7 (AltiVec interpreted) | **7/7** |
| `boot_lockstep.sh` 9.2.2 (MiSTer1) | 100 M instructions, 32.29 M blocks, clean | 100 M, 32.29 M blocks, clean |
| `boot_lockstep.sh` 8.6 (MiSTer2) | 100 M, 32.29 M blocks, clean | 100 M, clean |
| product gate boots | 9.2.2 88.3 s, 8.6 (b1 44.2 s), OS X: clean Shut Down | 9.2.2 88.3 s, 8.6 43.7 s, OS X: clean Shut Down |

| Check | v4 (0242–0250) | v5 (0242–0251) | **v7 (0242–0252)** |
|---|---|---|---|
| `check_series.sh last` | pass, 81 warnings (cs5) | pass, 11/11, fpu_ieee 60000/0, 81 warnings (cs6) | **pass, 11/11, fpu_ieee 60000/0, 81 warnings (cs7)** |
| Linux JIT diff set + SMC (`diffi2.sh`) | 60/60 + SMC, both heats | 60/60 + SMC, both heats | **60/60 + SMC, both heats** |
| board vector / string tests | jv 7/7 (v3), js 6/6, jm 6/6 | (no vector change) | **jv 7/7, jm 6/6, js 6/6, j2 7/7, jo 65/65** |
| `boot_lockstep.sh` 9.2.2 (MiSTer1) | 100 M, clean | 100 M, clean | **100 M, 32.31 M blocks, clean** |
| `boot_lockstep.sh` 8.6 (MiSTer2) | 100 M, clean | | **100 M, 32.31 M blocks, clean** |
| product gates | 9.2.2 88.4, OS X clean | 9.2.2 88.3, 8.6 43.5, OS X clean | in the chains below |

Lock-step builds have no IB hash fills (`jitcIbFill` is empty under `MACG3_JIT_LOCKSTEP`), so jit/0250's class lists
are not exercised by lock-step; 0250/0251 are covered by the boots, the diff set (SMC test) and the boot-speed
session's fork/exec loops.

Every boot of this work ended in a clean guest Shut Down (Cuda POWER_DOWN).

### Results (product fw, same folder/script/core both sides, one board.lock per boot, DISK=ddr, NET=0)

| chain | OS (board) | K | b3 | mean K → b3 |
|---|---|---|---|---|
| c1 `K b3 b3 K b3 K K b3` | 9.2.2 FINDER2 (MiSTer1) | 88.1 / 88.0 / 88.5 / 88.3 | 88.6 / 88.2 / 88.3 / 88.3 | 88.23 → 88.35 s: **flat** |
| c1 | 8.6 FINDER2 (MiSTer2) | 43.2 / 43.0 / 43.3 / 43.1 | 43.2 / 43.2 / 43.2 / 43.1 | 43.15 → 43.18 s: **flat** |
| c2 `K b3 b3 K` | OS X 10.1 G4 (MiSTer2), shots every ~15 s from ~155 s | menu bar 156 / 154, **Dock 171 / 170** | menu bar 156 / 156, **Dock 156 / 156** | Dock fully drawn one shot (≤ 15 s) earlier on both b3 boots (also the b3 gate boot, 154 s); at 156 s the kit's Dock strip is still empty; Shut Down 31 s all |

| chain | OS (board) | K | candidate | mean K → candidate |
|---|---|---|---|---|
| c5 `K v4 v4 K v4 K K v4` | 9.2.2 (MiSTer1) | 88.5 / 88.0 / 87.9 / 88.2 | 88.3 / 88.2 / 88.3 / 88.4 | 88.15 → 88.30 s: flat |
| c6 same | 8.6 (MiSTer2) | 43.1 / 43.2 / 43.1 / 43.1 | 43.1 / 43.3 / 43.2 / 43.1 | 43.13 → 43.18 s: flat |
| c4 `K v4 v4 K` | OS X G4 | Dock 171 / 169 | Dock 168 / 154 | v4 same or one shot earlier |
| **c9 `K v7 v7 K v7 K K v7`** | **9.2.2 (MiSTer1)** | 87.9 / 87.8 / 88.1 / 88.3 | 87.8 / 88.1 / 87.8 / 87.8 | **88.03 → 87.88 s (−0.17 %): flat, not slower** |
| **c8 same** | **8.6 (MiSTer2)** | 43.2 / 43.2 / 43.1 / 43.2 | 43.2 / 43.1 / 43.1 / 43.8 | 43.18 → 43.30 s: flat (ranges overlap, +0.3 % < 1 %); the 43.8 boot reached the Finder at 55 s after boot start like the kit boots |
| **c10 same** | **8.6 (MiSTer2)** | 43.2 / 43.3 / 43.2 / 43.4 | 43.2 / 43.3 / 43.2 / 42.5 | 43.28 → 43.05 s: flat; **c8 + c10 (8 boots each): 43.23 → 43.18 s, not slower** |
| **c7 `K v7 v7 K`** | **OS X 10.1 G4 (MiSTer2)** | menu bar 157 / 156, Dock 172 / 171 | menu bar 155 / 155, **Dock 155 / 155** | **Dock fully drawn at the first shot on both v7 boots, ≥ 16 s before the kit's**; Shut Down 31 s all |

As expected from step 1: the fallbacks were ≤ 2 % of core #1, and only OS X's Dock drawing (FP copies to the
framebuffer, 0246) moves. AltiVec (0247) is not a boot item: 2.3 M instructions, ~0.25 % of core #1 to the Dock.
G3 mode (`PVR=0x00080202`) chain c3 `K v1 v1 K`: menu bar 154–155, Dock 169–170 s on all four boots, Dock strip
bare at 154 s on all: **no visible OS X difference under G3** (the Dock gain on G4 comes with the AltiVec / FP-I/O
paths). The boot-speed session's 10-boot A/B on the kit firmware: OS X as a 750 reaches the Dock in 166.5 s vs
172.7 s as a 7400 (settled 181.9 vs 196.0 s), and its branch defaults OS X to G3.

### Profile after (prof, OS X to 250 s)

| | k0 (kit) | b1 (0242–0244) | b3 (0242–0246) | v1 (0242–0247) |
|---|---|---|---|---|
| fallbacks | 33.2 M (0.44 %) | 24.7 M (0.30 %) | 10.6 M (0.12 %) | **8.1 M (0.10 %)** |
| interpret-first instructions | 0.22 M | 0.17 M | 0.09 M | 0.09 M |
| **JIT share** | 99.56 % | 99.70 % | 99.88 % | **99.90 %** |
| interpreter-side C, share of core #1 to the Dock | 2.28 % | | 1.50 % | **1.25 %** |

Later builds, same capture (OS X to 250 s, prof, 2 kHz):

| | v1 | v4 (0248–0250) | v5 (0251) | **v7 (0252)** |
|---|---|---|---|---|
| fallbacks to 250 s | 8.14 M | 7.24 M | 7.16 M | **7.14 M (726 per M instructions)** |
| `jitcTlbInvalidatePage` share of core #1 | 1.00 % | 0.93 % | **0.51 %** | 0.50 % |
| `jitcAsIbDropPage` + `jitcIbDropGroup` | 0.88 % | 0.86 % | 0.86 % | 0.86 % |
| AltiVec arithmetic still interpreted | 3.9 k | ~4 k (vmaxsh, mfvscr, mtvscr) | | ~0 (none in the top 64) |

The boot-speed session's exec-loop check of 0250 (G3, one boot each, 30 s loops): fork 48.2 → 45.0 ms (−6.6 %), exec
59.9 → 56.5 ms (−5.7 %), `sh -c true` 240.0 → 236.2 ms (−1.6 %, within noise); class walks per exec 7,140 → 27.
What is left of a tlbie: the own page's IB entries in every context that lists it (92 k scans to 250 s, each the
page's filled eighths of a 1024-slot group, already filtered per page) and the PTE re-checks (one guest cache line per
listed class page).

What is left on OS X (v1): `mtmsr` slow path 3.2 M (IR/DR/PR change or EE 0→1 with an interrupt waiting: kept,
§7), `mtsr` with a new value 1.8 M (context switch in C anyway), `lswx` 0.69 M, `sc` 0.36 M (the system call
exception), `fsub` 0.34 M (fp_finish exact-mode cases), `mfspr` 0.21 M, `stvx`/`lvewx`/`stvewx` slow paths
~0.4 M, AltiVec arithmetic outside jit/0247 3.9 k.

### The 99 % goal

| Boot | JIT share before | after (v1) |
|---|---|---|
| OS X 10.1 to the Dock | 99.56 % | **99.90 %** (v7: 99.93 %) |
| Mac OS 9.2.2 to the Finder | 99.16 % | 99.17 % (fallbacks 0.05 %, interpret-first 0.79 %) |
| Mac OS 8.6 to the Finder | 98.78 % | 98.8 % |

8.6 is the one boot under 99 %, and its interpreted share is interpret-first (jit/0172–0174: the 68k emulator's
short-lived code on pages with SMC hits runs `HEAT` times in the interpreter before it is translated). Translating
it sooner reaches the goal but costs time (8.6, b3, chain h1):

| HEAT | FINDER2 (s) | interpret-first (prof) | JIT share |
|---|---|---|---|
| 8 (default) | 43.6, 43.8 | 1.17 % | 98.78 % |
| 6 | 44.2, 45.4 | 0.57 % | **99.39 %** |

So the 99 % figure on 8.6 is a trade against speed (+2.5 %); the default stays 8. A cheaper first-pass translator
(§24/§25 Next) would be the way to move both.

### G3 or G4

`g3core run --pvr N` sets the guest CPU (default 7400 `0x000c0201`; a real Beige G3 is a 750, `0x00080202`;
`run_main.sh G3X="--pvr 0x00080202"`, `s12/step.sh PVR=`). One OS X prof boot as a 750 (b1): boots normally, menu
bar 189 / Dock 208 s (G4 191 / 209 s), no AltiVec, fallbacks 22.0 M vs 24.7 M to 250 s. jit/0243 and 0246 apply
under both; jit/0244/0247 only on a G4 guest, where they help AltiVec-heavy applications (the vector test: 12.7 vs
4.1 MIPS) rather than the boot.

### FPGA

No FPGA function would help the interpretation itself: what is left is privileged context work, exceptions and
rare ops. The FPGA-side lever found here is the framebuffer: VRAM is DDR3 at host PA `0x3C000000`, but every guest
VRAM access goes core #1 → H2F → card → f2sdram (to 250 s ~25 M bus accesses, ~7 % of core #1 on the `-v` boot;
1–2.5 % on a boot without `-v`, OS X boot-speed session). Mapping the VRAM part of BAR0 straight to DDR in the
soft-TLB needs ordering against the 2D engine, the aperture endian modes and cache coherency with scanout:
handed to the OS X boot-speed session (`claude/osx-boot-speed`), which ranks it behind its fork/exec work.

### Next

- Done in this round: `lswx` (0248), the vector load/store slow paths (0249), the tlbie walks and class clears
  (0250, 0251), the integer AltiVec ops incl. compares and `vsum2sws` (0252).
- The interpreter's `vsumsws`, `vsubsws` and vector-compare CR6 bugs (above): fix in both interpreters, then let
  0252 translate the two ops; a guest-visible change, so its own patch and test.
- AltiVec floats (`vaddfp`, `vmaddfp`, `vrefp`, `vcfsx`/`vctsxs` …): only with a NEON path that matches the
  interpreter's denormal / NaN results (or VSCR[NJ] = 1 only), for G4 applications; not a boot item.
- tlbie: per-context IB drop of the own page (~0.6 % of core #1 on the OS X boot) — a per-page list of the filled
  IB slots would replace the eighth scans; ≤ 0.5 %.
- 8.6's interpret-first: a first-pass translator (redesign) if 99 % there is to come without the time cost.
## 33. Process creation on Mac OS X 10.1: three JIT changes measured, none kept (2026-12-10)

Request (via the coordinator, OS X boot-speed session 2): cut what the JIT costs per fork / exec on Mac OS X 10.1
(target 3 of `docs/osx_boot_timing.md` "Speed-up work 2"). Branch `claude/osx-boot-speed2-b351ae` (from main c4cbcab),
box `~/w/ob2` (patched tree `~/w/ob2/pp`, branch `ob2` on top of s12's 0252; `build_ob2.sh`), board folders
`/media/fat/macg3/ob2` (OS X runs, MiSTer2) and `/media/fat/macg3/ob2g` (copy of the s12 gate harness, both boards).
K = kit v7 `b020ecd6`.

### Step 1: measured (v7 prof, 2 kHz, idle OS X desktop, 30 s perl loops, G3 PVR)

| | fork loop | exec loop (`system("/usr/bin/true")`) |
|---|---:|---:|
| guest kernel / guest user / JIT C | 60 / 8 / 33 % | 63 / 8 / 29 % |
| guest instructions per second | 16.8 M | 17.3 M (boot window: 31.9 M) |
| `jitcTlbInvalidatePage` | 6.4 % | 5.3 % |
| `ppc_new_pc_common` + `jitcIbFill` + walk | 4.3 % | 4.1 % |
| `jitcCallMap` | 1.8 % | 1.7 % |
| `jitcMmuContext` + `memcmp` | 2.8 % | 2.3 % |
| `jitcLwarx` + `jitcStwcx` | 1.8 % | 1.8 % |

Per fork (counters): ~80 tlbie, ~1,400 soft-TLB fills, ~700 IB misses, ~5,000 interpreter fallbacks (BAT `mfspr`,
`mtsr`, `mtmsr`: cheap, `jitcInterp` ~1 %), ~75 system calls, ~64 DSI. Inside `jitcTlbInvalidatePage` (host PC →
source line): ~45 % in `jitcPteSame` (the jit/0250 re-check reads the guest PTE of every listed class page in every
context: the kernel's segments are in all 16 contexts, so the same PTE was read up to 16 times per tlbie), 13 % in
the class-list walk itself. Inside `jitcMmuContext`: a quarter in `jitcAsRetarget`'s scan of all 512 code-TLB
entries; `memcmp` (a byte loop in the firmware libc) compares the 128-byte keys in `jitcAsResolve`.

### Changes tried (not in the series: jit/ stays at 0252; patches in the shared notes folder, `osx-boot-speed2-dropped/`)

| Change | What |
|---|---|
| A (o1) | tlbie: the result of a class-page check (PA, PTE slot) goes into a 64-entry direct-mapped memo stamped with the tlbie; other contexts' entries for the same (segment register, EA page) take it from there (the page table does not change during a tlbie). Replaces the 16-entry linear walk memo |
| B (o1) | `jitcAsResolve` compares a 32-bit key hash first, then word by word (also the retarget BAT test and `jitcSrCheck`); `jitcAsRetarget` scans the code TLB only when a changed segment had code-TLB fills (per-context mask set in `jitcItlbNoteFill`, the only fill path) |
| C (o2 = A+B+C, o3 = C alone) | lwarx / stwcx.: helpers that touch only the reservation, called with `asmCALLpure` (no `jitcCallMap` store/reload of the five mapped words); lwarx copies the reservation to rD (a register move when mapped), stwcx. returns stored / held bits and the translated code merges CR0 into the mapped CR (r9) exactly as `jitcStwcx` did (SO from XER only when a reservation was held). Builds without the map keep the old path |

Builds (`~/w/ob2/<v>`): o1 = A+B (jitrom `31cb1724`, ls `3afd89f2`, prof `865166db`), o2 = A+B+C (jitrom `a78ef365`,
ls `4c8ade78`, prof `86eecc3e`), o3 = C alone on 0252 (jitrom `3e811578`, ls `240d1e7e`, prof `5c30ea77`); 0 firmware
warnings each.

### Correctness

All three are correct; none is faster where it matters.

| Check | o1 | o2 | o3 |
|---|---|---|---|
| `check_series.sh last` | pass: 11/11, bcl/div/smc, J1-U 364, fpu_ieee 60000/0, 81 warnings (= kit) | pass, 81 | pass, 81 |
| Linux JIT diff set + SMC (`ob2g/diffi2.sh`, MiSTer2) | | 60/60 + SMC, both heats | 60/60 + SMC, both heats |
| `boot_lockstep.sh` 9.2.2 (MiSTer1) | 100 M, clean | 100 M, clean | 100 M, clean |
| `boot_lockstep.sh` 8.6 (MiSTer2) | | 100 M, clean | 100 M, clean |

Lock-step builds translate lwarx/stwcx. through the new path too (JITC_MAP is on), so C is compared against the
interpreter there.

### Results (product fw, folder `ob2g` both sides, one board.lock per boot)

| chain | OS (board) | v7 (K) | candidate | mean |
|---|---|---|---|---|
| g1 `v7 o1 o1 v7 o1 v7 v7 o1` | 9.2.2 FINDER2 (MiSTer1) | 88.0 / 87.8 / 87.9 / 87.9 | 88.0 / 88.0 / 87.8 / 88.3 | 87.90 → 88.03: flat |
| g3 same, o2 | 9.2.2 | 88.1 / 87.8 / 88.2 / 88.2 | 88.4 / 88.1 / 88.3 / 88.3 | 88.08 → 88.28 (+0.2 %) |
| g5 same, o3 | 9.2.2 | 88.6 / 88.1 / 88.2 / 88.0 | 88.3 / 88.4 / 88.3 / 88.1 | 88.23 → 88.28: flat |
| g4 same, o1 | 8.6 FINDER2 (MiSTer2) | 43.2 / 43.1 / 43.2 / 43.2 | 43.3 / 43.3 / 43.2 / 43.3 | 43.18 → 43.28 (+0.2 %) |
| g2 same, o2 | 8.6 | 43.1 / 43.1 / 43.1 / 43.1 | 43.4 / 43.3 / 43.2 / 43.4 | 43.10 → 43.33 (+0.5 %) |
| g6 same, o3 | 8.6 | 43.2 / 43.2 / 43.3 / 43.2 | 43.5 / 43.4 / 43.3 / 43.3 | 43.23 → 43.38 (+0.35 %) |

OS X 10.1 (MiSTer2, G3 PVR, 28 boots, `docs/osx_boot_timing.md` "Speed-up work 2"): fork K 34.7 / o1 35.3 / o2 34.2 /
o3 35.0 ms, exec 44.6 / 44.1 / 43.9 / 44.1 ms, `sh -c` 180.5 / 178.9 / 177.1 / 181.0 ms; boot phases within noise.
o2's 1.4–1.8 % on the loops did not repeat with o3, which has the same lwarx/stwcx. code.

**Verdict:** within the < 1 % flat rule on Mac OS 9 but consistently a little slower on 8.6, and no measurable OS X
gain: not kept. The C time they removed in the prof firmware (tlbie PTE re-reads, byte-loop key compares, the
retarget scan, the map store/reload around the lock helpers) was real but each piece is ~1–3 % of the fork loop
and below the product firmware's run-to-run spread.

### Next (process creation)

- Only structural changes look big enough: IB-hash / soft-TLB entries shared by contexts with the same segment
  register (kernel segments, shared libraries), so a new or re-targeted context does not refill the kernel's ~700
  IB entries per fork through `ppc_new_pc_common`; or a cheaper IB-miss path that copies another context's entry.
- Fewer contexts switched per fork: the 16 `mtsr` on each return to user each leave the context (`jitcSrChanged`);
  resolving once per batch would cut `jitcMmuContext` work.


## 34. Round 13, the redesign items: operand traffic measured, r3 for XER flat, interpret-first, lazy CR and traces (2026-12-11)

On the user's explicit reopening of the campaign for the redesign items of `docs/jit_speed_options.md`
(`docs/jit_speed_redesign_prompt.md`). Branch `claude/jit-speed13-621c6d` (from main da6867f), box tree
`~/Development/MacG3-s13`, builds `~/w/s13/<v>` (`build_s13.sh` = s12's), patched tree `~/w/s13/pp` (branch `s13`),
board folders `/media/fat/macg3/s13` on both boards, scripts `sw/g3cpu/tests/s13`. K = kit v7 `b020ecd6` (lock-step
`b265bfd1`) throughout, core `4a08388b` on both boards. Same-day kit numbers are higher than §31–33's (9.2.2 K ≈ 94 s,
8.6 K ≈ 44.8 s): the boards now boot through the MacG3 Main and the 8.6 kit disk carries the ATI Graphics Accelerator
(`docs/ati_86.md`); only paired numbers in one chain count, as always.

### Changes

| patch | what | product code |
|---|---|---|
| jit/0253 | operand-traffic counters (`-DMACG3_JIT_OPCNT` profiling builds): per-block / per-cold-stub execution counters, r11 access records from `emit32`, exits to C; `tools/opcnt.py`, `tests/s13/opdump.sh` | none |
| jit/0254 | interpret-first prof counters: dispatcher and interpret-loop ticks, interpreted-first opcode histogram (`[PROF] ift`, `ifop`) | none |
| jit/0255 | guest r3 in r4 instead of XER (`JITC_MAP_GD`) — flat, **in `patches/jit-pending/`** | (not in the series) |
| jit/0256 | op-specialised interpret-first loop: 57 inline forms, handler called directly for the rest, soft-TLB words at any in-page alignment, `tag_x` stores into code pages; `MACG3_JIT_IFCHECK` / `MACG3_JIT_IFTEST` test modes, `MACG3_JIT_NO_IFAST` = old loop | yes |
| jit/0257 | lazy-CR bound counters (OPCNT builds) | none |


### Phase 0: operand traffic of the translated code (jit/0253, prof only)

`-DMACG3_JIT_OPCNT` on top of the profiling build: every translated block, every rest of a block after an
instruction that can leave it, and every cold stub gets an execution counter (7 words, `push {r1, r2}`, ++word,
`pop`, flags kept), and `emit32` decodes each word it writes into a record of the guest-state accesses off r11 (field,
load/store, template). Records live in the free 128 MB above guest RAM (128 MB guest RAM boots only) and are never
freed, so dead code keeps its counts; `tests/s13/opdump.sh` dumps them after the doorbell-5 report and
`tools/opcnt.py` multiplies. Accesses inside exit sequences (`asmJumpRel`, `asmDispatchHash`, `asmDispatchRel`,
`asmCALL_cpu`) are tagged and left out of the operand table (only some of their paths run: a patched link skips
them); accesses the static map turns into register uses are tagged too. Exits to C are counted in `jitc_mmu.S`.

Getting the counts right took five builds (o0, o1, o3, o4, o5): a 1-instruction `b .` spin at PA `001d3df8` runs 800 M times per
9.2.2 boot, which showed that exit sequences must be left out; jit/0230's in-line conditional returns continue the
block (`flowContinue`) and conditional `bcctr` queues its taken exit for the cold code, so a new counter opens after
any instruction that emitted or queued an exit. **Check** against independent counters (o5, kit + 0253): conditional
`bclr` executions vs jit/0230's in-line site counters +0.9 % (9.2.2) / +1.8 % (8.6), `bcctr` −2.1 % / −4.1 %;
translated + interpreted-first instructions vs the firmware's own instruction count `ops` +2.4 % on both. So the
prompt's "within 1 %" holds for conditional `bclr` on 9.2.2 only; the remaining few percent are mid-block leaves the
counters do not split (exceptions, DSI), small against the shares below. Every OPCNT prof boot reached FINDER2 and
shut down cleanly.

**Table (o5 = kit + jit/0253, prof boots to the Finder; shares of all operand loads and stores off r11, exit
sequences left out).** 9.2.2: 4.35 G r11 word accesses per boot, 3.76 G translated instructions; 8.6: 2.76 G and
1.93 G.

| # | 9.2.2 | share | 8.6 | share |
|---:|---|---:|---|---:|
| 1 | LR | 9.8 % | r3 | 11.2 % |
| 2 | r3 | 9.5 % | LR | 8.6 % |
| 3 | r27 | 8.6 % | r5 | 7.6 % |
| 4 | r6 | 5.7 % | r27 | 6.8 % |
| 5 | r8 | 5.3 % | r14 | 6.2 % |
| 6 | r1 | 4.9 % | CTR | 5.1 % |
| 7 | r5 | 4.7 % | r10 | 4.9 % |
| 8 | r0 | 4.7 % | r6 | 4.7 % |
| 9 | r14 | 4.4 % | r7 | 4.5 % |
| 10 | CTR | 4.2 % | r11 | 4.3 % |
| 11 | XER CA (`xer_ca`) | 4.1 % | XER CA | 4.3 % |
| 12 | r7 | 3.6 % | r0 | 3.9 % |
| 13 | r10 | 3.5 % | r31 | 3.5 % |
| 14 | r11 | 3.3 % | r1 | 3.2 % |
| 15 | r9 | 2.9 % | r8 | 3.2 % |
| 16 | r31 | 2.7 % | r20 | 2.1 % |
| | top 4 / top 6 | 33.6 / 43.8 % | | 34.1 / 45.5 % |

Uses of the mapped words (what they would add back off r11, same denominator): CR 17.9 / 18.1 %, XER 10.7 / 10.6 %
(nearly all reads: SO for every compare and Rc = 1 op), r4 11.9 / 11.6 %, r29 11.4 / 9.4 %, r24 10.7 / 8.0 %.
Templates by r11 traffic (9.2.2): lwz 12.4 %, addi 7.2 %, mtspr 6.2 %, xor 6.1 %, stw 5.3 %, stwu 5.0 %, rlwimi
4.3 %, bclr 4.1 %. Ways out to C per boot (`jitc_mmu.S`): 9.2.2 13.2 M (helper calls through `jitcCallMap` 8.6 M,
`ppc_new_pc_asm` 2.5 M, program exceptions 1.5 M, `ppc_link_asm` 0.6 M), 8.6 8.0 M (5.9 / 1.6 / 0.2 / 0.3 M).

Where the time is (kit prof `8404f28b`, 2 kHz): 9.2.2 prof FINDER2 122.5 s, 72.6 % of samples in the translation
cache; 8.6 56.5 s, 63.7 %. Core #1 is still mostly running translated code, so the work went on.

### Phase 1: guest r3 in r4 instead of XER (jit/0255, tried, flat)

jit/0255 maps guest r3 to r4 (`JITC_MAP_GD`; `MACG3_JIT_MAP_XER` = the old map). Phase 0 had already said it would
be close: r3 is 9.5 % (9.2.2) / 11.2 % (8.6) of the remaining traffic, XER's uses would be 10.7 % / 10.6 %, and no
unmapped register beats XER on both OSes (LR 9.8 / 8.6 %). Build x2 = 0253 + 0254 + 0255 (jitrom `29635312`, ls
`78c37909`); gates: check_series 11/11, 81 warnings; diffi2 60/60 + SMC both heats; gate boots clean.

| chain c6 `K x2 x2 K x2 K K x2` | K | x2 | mean |
|---|---|---|---|
| 9.2.2 (MiSTer1) | 96.6 / 94.2 / 94.4 / 94.4 | 93.9 / 94.1 / 94.3 / 94.6 | 94.90 → 94.23 s (−0.68 s, −0.71 %), ranges overlap: flat |
| 8.6 (MiSTer2) | 44.8 / 44.7 / 44.9 / 44.9 | 44.7 / 45.2 / 44.5 / 44.9 | 44.83 → 44.83 s: flat |

16/16 clean Shut Down. jit/0255 is in `patches/jit-pending/` (the series keeps the gap).

### Phase 2: op-specialised interpret-first loop (jit/0254 prof, jit/0256, accepted)

**Measured first** (jit/0254, prof only: global-timer ticks in the dispatcher and in `ppc_jitc_interp_block`, and the
interpreted-first instructions by opcode). i0 = kit + 0253 + 0254, 8.6: 27.2 M interpreted-first instructions in
3.26 M blocks, **6.5 s inside the interpret loop** (47.6 ticks of 5 ns = 0.24 µs per instruction) of a 57.7 s prof
FINDER2, 12.3 s in the dispatcher in all. Op mix: addi 4.5 M, lwz 2.8, stwu 2.6, addco 2.3, bc 2.3, b 2.2, rlwinm
1.3, lwzu 1.3, add 1.1, rlwimi 1.0, addc 0.85, subfco 0.84 M …

**Attempt 1** (i3): each word decoded once into a `JitcIfOp` in a 16 K-slot table by PA (validated against the RAM
word at each fetch), 57 forms in line (integer, carry incl. the OE forms, loads/stores on the soft-TLB hit, mtcrf,
mfspr LR/CTR, b, bc), the rest through the handler found once (`ppc_opc_lookup`) with current_opc / pc / pc_ofs /
npc set as before. Gates passed (below), but chain c20 was flat on 9.2.2 (94.23 → 94.65 s, overlap) and **slower on
8.6** (44.83 → 45.15 s, +0.7 %, disjoint). Prof, ticks per interpreted instruction inside the loop (8.6): old loop
47.6, i3 47.5, no table (i4) 48.1, 1 K-slot table (i5) 51.2. Decode and dispatch were never the cost, and the 320 KB
table crowded the caches the translated code uses.

**What the time was.** The new counters showed 2.7–2.8 M of the 27 M interpreted ops per 8.6 boot missing the
soft-TLB fast path and walking the MMU in their handler. Not stores into code pages (attempt 2, i6, gave interpreted
stores the `tag_x` / line-map path of jit/0167 / jit/0217: misses unchanged): `ppc_read/write_effective_word`'s fast
path wants 4-byte alignment, and the 68k emulator's longword accesses at 2-byte alignment walked the BATs every time.
Translated code already does unaligned in-page words on the A9 (SCTLR.A is clear).

**Final jit/0256 (i7):** no decode table (decode at fetch), the 57 inline forms, word accesses at any alignment
inside the page on the host path, the `tag_x` path for stores into code pages. Misses 2.78 M → 85 k (8.6), ticks
per interpreted instruction 47.6 → 43.0 (8.6), 49.3 → 44.8 (9.2.2). Interpret-first time is down ~10 %, not halved:
what remains is the per-instruction work and the per-block dispatcher, not the decode.

Builds: i7 jitrom `fc867422`, ls `6686803d`, prof `c53681e6`, testelf `ppc-i7`; check build ic7 (`-DMACG3_JIT_IFCHECK`)
`b9c4127b`. The series files (0253, 0254, 0256, 0257) give the same tree as the i7 build (`git diff` empty).

**Exactness** (lock-step never sees interpret-first blocks):

- Random-state unit test (`MACG3_JIT_IFTEST`, Linux testelf `tests/s13/iftest.sh`, MiSTer2): 37 non-memory ops ×
  20 000 random states (edge-heavy operands; every field random: registers, immediates, SH/MB/ME, BO/BI, Rc, LK,
  AA; CR, XER SO/OV/CA, CTR 0/1/2/random, LR): **740 000 cases, 0 failures**. (Run from the bare-metal firmware's
  init it stalled the loader, which wants an answer within a fraction of a second: Linux only.)
- Boot check (`MACG3_JIT_IFCHECK`: every inline op also runs in its handler from the same state; registers, CR,
  XER, CA, LR, CTR, next pc and the stored bytes compared, the handler's result kept): final code ic7 **125.6 M (9.2.2, 4 boots) and 119.1 M (8.6, 5 boots)**; the
  earlier versions (ic3/ic4/ic6, same inline arithmetic) 97.7 M (9.2.2) and 22.0 M (8.6) more, **0 mismatches** in all.
- Linux diff set: i7 60/60 + SMC at heat 0 and 0x80000009 (every RAM page interpreted first).

| chain c28 `K i7 i7 K i7 K K i7` | K | i7 | mean |
|---|---|---|---|
| 9.2.2 (MiSTer1) | 93.6 / 94.3 / 94.3 / 94.5 | 92.8 / 92.9 / 93.1 / 93.2 | **94.18 → 93.00 s (−1.18 s, −1.25 %), disjoint** |
| 8.6 (MiSTer2) | 44.9 / 45.0 / 45.0 / 45.0 | 44.1 / 44.4 / 44.1 / 43.5 | **44.98 → 44.03 s (−0.95 s, −2.1 %), disjoint** |

16/16 clean Shut Down. A real gain on both OSes; short of the prompt's targets (interpret-first time halved, −4 % on
8.6).

### Phase 3: register allocator across blocks (not started: bound under 1 %)

The prompt's gate is met (top 4–6 unmapped registers carry ≥ 30 %: 33.6–45.5 %), but the skill's measure-first
bound is not. The cost of r11 traffic was measured in §31: removing 39 % of the n0-era r11 traffic, in place, gave
−2.0 % (9.2.2) / −2.4 % (8.6), about 0.05–0.06 % per point of that traffic. Today's traffic is ~61 % of n0's, so one
point of the table above is worth ~0.03–0.04 %:

- one more mapped register (LR or r3, ~10 %): ≈ 0.3–0.4 %, and r4–r7/r9 are taken, so a host register must be freed
  first;
- four more (top 4, 34 %): ≈ 1.0–1.3 % before costs. The host has no four spare callee-saved registers: r8 (link
  budget) is on every same-page jump and exit, r10 (soft-TLB base) in every inline load/store (9–12 % of the time;
  one extra load each costs about what the four registers save), r11 is `gCPU`, r0–r3/r12/lr are the templates'
  scratch and the call registers. Each mapped register also adds a store and a load at each of the 13.2 M ways out to
  C per 9.2.2 boot.

So the target (−2 to −3 % on 9.2.2) is out of reach by this route; a real allocator would need fewer scratch
registers in every template first. A direct measurement was tried and failed: d1 (kit, every guest LR and r3 access
off r11 emitted twice) breaks fixed-size sequences (jit/0230's in-line `bclr` skips a precomputed byte count over
its LR load), so its boots never reached the Finder (MiSTer1 firmware FAULT); it was not a candidate and not timed.

### Phase 4: lazy CR (measured, dropped)

jit/0257 (OPCNT builds only): for every whole CR field an instruction writes, an entry, and a second one when the
field is written again before any read with no branch in between (`ppc_is_cr_field_dead_at`, the in-block liveness
of `ppc_liveness`). Result (o6 = kit + 0253, 0254, the first 0256 and 0257, OPCNT; translated code = the kit's):

| | 9.2.2 | 8.6 |
|---|---:|---:|
| CR field writes per boot | 267.7 M | 199.5 M |
| overwritten before any read | 0.3 M (0.1 %) | 0.2 M (0.1 %) |
| share of translated instructions | 0.01 % | 0.01 % |

Almost every compare or Rc = 1 result is read by the branch right after it, and fields are not overwritten inside a
block before that. Removing the 0.1 % saves ~5 words each: the bound is ~0.01 % of the boot, far under 1 %: dropped.
(The CR stores themselves are cheap since jit/0239: CR lives in r9 and `gen_cr_insert` writes it in place.)

### Phase 5: longer translation units (redesign item 5), proposal only

Not implemented. This is the design the user can fund or not.

**What the exits cost today.** A translation unit is a *run*: one guest page, straight on from an entry to the
first unconditional branch or the page end (jit/0165). Everything that leaves the run is an exit:

| exit (kit prof boots, `[PROF] exit`) | 9.2.2 per boot | 8.6 per boot | code per exit |
|---|---:|---:|---|
| cross-page direct exit (`b`/`bc` to another page), link-cache hit (jit/0188) | 205.5 M | 107.5 M | ~10 words: `movw r1`, budget `subs`/`ble`, `ldr r3, [pc]` tag, `ldr r1, [r11, #jit_ib_tag]`, `cmp`, `bne`, `ldr pc` |
| … link-cache miss → IB hash | 2.9 M | 1.7 M | + the hash probe |
| `blr` (IB hash, jit/0216 2-way probe) | 187.7 M | 97.0 M | ~12 words: `ldr r0, [r11, #lr]`, `ldr ip, [r11, #jit_ib_hash]`, index, 2 tag compares, `ldr pc` |
| `bctr` | 22.6 M | 16.2 M | the same |
| same-page jump (patched `B`, jit/0121) | — | — | 4–6 words (budget `subs`/`ble`, `B`) |

The §29 profile puts direct exits out of the page at 7.6 % and IB-hash exits at 6.1 % of core #1 (product
equivalent, 9.2.2), same-page branches at 3.6 %. Each executed exit also ends a host basic block (a taken branch,
an indirect `ldr pc` the A9 predicts poorly).

**Design.**

1. *Traces across `b` / `bl`.* At translation, when the run ends in an unconditional `b` or `bl` to a target whose
   page has the same context key (jit/0159 address-space context) and is mapped by the same kind of translation
   (BAT or the same segment register), translation continues at the target instead of emitting an exit. A trace is
   capped (4 guest pages, 256 instructions, or the first `rfi`/`sc`/`isync`/`mtmsr`/`mtsr`). `bl` stores LR as today
   (an immediate, jit/0223) and continues in the callee. The trace has one entry (its first EA) in the IB hash; its
   later pages get no entry points of their own (entries there translate their own runs, as today).
2. *ClientPage and fragments.* Translated code stays in the first page's fragments (its `ClientPage` owns the
   trace). Each other page the trace covers gets a *foreign reference*: `{trace owner page, word range}` in a small
   per-page list (like `ibea[]`, jit/0164). The xlated bit map (jit/0143) and `code[]` copies (jit/0165) are set in
   the page the words belong to, so SMC detection keeps working per page.
3. *Invalidation.* An SMC store, `icbi` or DBDMA write that changes a translated word of page P already drops the
   runs over it (jitcPartialDrop). With traces it must also drop every trace whose foreign reference covers that
   word: walk P's foreign list, drop the trace in its owner page (its IB-hash entries — `jitcIbDropGroup` by owner
   page and run — its patched links via `linkSlot[]`, and the link caches, by a tag bump as jit/0188 does). A page
   destroy, eviction or context change drops the traces that reference the page in the same way. `tlbie` of a covered
   EA page: drop the traces whose foreign pages it hits (the class list of jit/0199 gives the page). Lock-step
   (`MACG3_JIT_LOCKSTEP`) builds keep runs (no traces), as jit/0228's forward jumps do, so the validator still sees
   every block end.
4. *Return prediction at `blr`.* A 16-entry return stack in `PPC_CPU_State` (off r11): a traced `bl` pushes
   `{return EA, host address of the code after the call, trace generation}`; a `blr` pops one entry and, if the
   guest LR equals the predicted EA and the generation word still matches the owner page's generation (bumped on any
   drop of that page's code), branches to the host address; otherwise it takes today's hash exit. Interrupts and
   `rfi` don't touch the stack; the generation check makes a stale prediction a miss, never a wrong jump.
   Emu68 uses a 32-deep stack the same way (comparison paper).
5. *Loops in the unit.* A backward `bc` to an earlier word of the same trace becomes an in-trace branch with the
   budget check (jit/0121), as same-page jumps are now.

**What it would remove (estimates).**

- Cross-page direct exits that become in-trace jumps: the traced `b`/`bl` part of the 205 M link-cache exits. The
  68k emulator's dispatch (`blr` into the handler table, `b` to the handler) is the bulk on 9.2.2; with a trace per
  handler the `b` leg disappears. If ~60 % of the link-cache exits are traced, ~5 of the ~10 words each → about
  60 % × 7.6 % × 0.5 ≈ **2.3 %** on 9.2.2, a little less on 8.6 (its code changes more: shorter-lived traces).
- `blr` hash exits replaced by a predicted return: hit rate needs measuring (a prof counter at the hash exit of
  `blr` comparing LR with the last `bl`'s return EA, jit/0253-style). With ~80 % hits and ~12 → ~5 words:
  80 % × 6.1 % × 0.6 ≈ **2.9 %**.
- Costs: more translated words (a trace duplicates a callee per caller; emit_words +10–30 %, more evictions — the
  jit/0237 store-stub lesson says code growth can eat a gain), invalidation work on SMC pages (8.6's 68k emulator
  rewrites code: 29 k SMC drops per boot), and the generation check.
- Net estimate: **2–4 %** on 9.2.2, **1–3 %** on 8.6, OS X unknown (more `bctr`, more contexts).

**Cost estimate.** ClientPage foreign lists and trace drops (jitc.cc), trace translation (jitcNewEntrypoint
loop, the `b`/`bl` templates in ppc_alu.cc), the return stack (gen_bl, gen_bclr, `PPC_CPU_State`), lock-step
fallback, OPCNT/prof counters for return hit rate and trace size, and the SMC/context tests (diffi set + a new
SMC-across-pages ELF). About 3–5 sessions to a measured candidate, with the usual risk that the invalidation side
(68k emulator code rewriting on 8.6, OS X context switches) costs more than the exits it saves. Measure first: the
`blr` return-prediction hit rate and the share of link-cache exits that are `b`/`bl` with a same-context target —
both are prof counters, a day's work, and they decide whether to go on.

### Correctness of the final candidate i7 (all six gates)

| gate | result |
|---|---|
| 1 `check_series.sh last` over the round's series (0253, 0254, 0256, 0257; `~/w/s13/cs3`) | 11/11, test_bcl / test_div / test_smc pass, J1-U 364 cases, **81 `-Wall` warnings (= kit)** |
| 2 Linux JIT diff set + SMC (`s13/diffi2.sh i7`, MiSTer2) | **60/60 + SMC (REGS 00) at heat 0 and 0x80000009** |
| 3 gate boots (product i7) | 9.2.2 FINDER2 92.5 s, 8.6 44.1 s, both Cuda POWER_DOWN, AXI 0, core #1 stopped |
| 4 FPU | fpu_ieee 60000 vectors, 0 failures (no FPU code changed) |
| 5 lock-step (`s13/ls.sh`, `jitromls_i7` `6686803d`) | **9.2.2 100 M instructions, 32.32 M blocks, clean; 8.6 100 M, 32.30 M blocks, clean** (lock-step builds keep the old interpret-first-free path; jit/0256 has its own exactness tests above) |
| 6 Mac OS X 10.1 (MiSTer2, chain c29 `K i7 i7 K`, S = 240) | menu bar and Dock first seen K 172 / 157 s, i7 153 / 156 s (shots every ~15 s from 150 s, `osx_mbdock.py`); guest Shut Down 31–32 s in all four, AXI 0 |

Every boot of the round ended in a clean guest Shut Down except the failed d1 measurement build (not a candidate).

### Results summary

| item | status | 9.2.2 | 8.6 |
|---|---|---|---|
| Phase 0 operand-traffic profile (jit/0253) | done (prof only) | top 6 unmapped = 43.8 % of r11 traffic | 45.5 % |
| Phase 1 r3 for XER in r4 (jit/0255) | tried, flat; in jit-pending | −0.71 %, overlap | 0.0 % |
| Phase 2 op-specialised interpret-first (jit/0254 prof, jit/0256) | **accepted** | **−1.25 %, disjoint** | **−2.1 %, disjoint** |
| Phase 3 register allocator | not started: bound ~0.3–1 % before the cost of freeing host registers | | |
| Phase 4 lazy CR (jit/0257 prof) | measured, dropped: 0.1 % of CR writes dead | 0.01 % of insns | 0.01 % |
| Phase 5 longer translation units | proposal below | est. 2–4 % | est. 1–3 % |

Cumulative over the kit = the c28 chain (the only product change is jit/0256): **9.2.2 −1.18 s (−1.25 %), 8.6
−0.95 s (−2.1 %), OS X within the kit's range.** The round target (≥ 5 % on 9.2.2 or 8.6) was not reached. With one
accepted product patch there is nothing to attribute between patches.

### Profile after (i7 prof, 8.6 / 9.2.2 to the Finder)

Interpret-first: 8.6 24.2 M instructions in 2.90 M blocks, 1.04 G ticks = 5.2 s in the loop (was 6.5 s), soft-TLB
misses 85 k (were 2.78 M); 9.2.2 32.0 M in 3.56 M blocks, 7.2 s (was ~7.8 s). The dispatcher around the
interpreted blocks (the C IB probe, `jitcInterpFirst`, the poll) is now about half of the interpret-first cost:
8.6 dispatcher 10.4 s of which 5.2 s in the loop. Translated code is unchanged (no template touched).

### Next (re-ranked, estimates)

1. **Phase 5 traces** (proposal above): 2–4 % 9.2.2, 1–3 % 8.6; measure first (return-prediction hit rate, share of
   link-cache exits that are `b`/`bl` to a same-context page), a day, then decide.
2. **Interpreted blocks without the dispatcher round trip**: chain to the next interpret-first block of the same page
   in `ppc_jitc_interp_block` while the mapping holds (jit/0226 already keeps `ifEa`/`ifPa`), so the C IB probe and
   poll run every N blocks, not every block: ~5 s of dispatcher per 8.6 prof boot is the bucket; maybe 1–2 % on 8.6.
3. Cheaper first-pass translator (options item 2), unchanged: ~1 % 8.6.
4. Register allocator, lazy CR: dropped at their bounds (above); r3/XER swap flat.

## 35. Round 14: Phase 5 traces across b/bl (2026-12-11)

On the user's ask "do the long-trace proposal (Phase 5)" (§34's proposal; campaign stop rule waived as for round 13).
Branch `claude/jit-speed14-ed9e48` (from main f43ea54), box tree `~/Development/MacG3-s14`, builds `~/w/s14/<v>`
(`build_s14.sh`), patch git `~/w/s14/pp` (branch `s14`), board folders `/media/fat/macg3/s14` on both boards,
scripts `sw/g3cpu/tests/s14` (`take.sh` stops the idle launcher guest, `restore.sh` reloads the kit core).
**K = the installed kit i7 `fc867422`** (round 13, lock-step `6686803d`) on both boards, core `4a08388b`.

### Changes

| patch | what | product code |
|---|---|---|
| jit/0258 | Phase 5 bound counters (`-DMACG3_JIT_TRPROF` prof builds): a C call (`jprof_tr`) at every hash exit, direct exit and call, modelling a 16-entry return stack and a trace builder; `[PROF] trx`, `trret`, `trlen` | none |
| jit/0259 | **traces across `b`/`bl`** where source and target are fetched the same way (real mode, or the same IBAT): the run goes on translating in the target page; foreign references per page; invalidation; key check | yes |
| jit/0260 | same-page jumps in a trace's other pages as direct branches — **measured, dropped**, in `patches/jit-pending/` | (not in the series) |
| jit/0261 | traces go on after block-ending instructions in other pages and across page ends — **measured, dropped**, in `patches/jit-pending/` | (not in the series) |

### Step 1: measured first (jit/0258, t0/t1 prof boots to the Finder)

| | 9.2.2 | 8.6 |
|---|---:|---:|
| direct exits out of the page: `b` / `bl` / `bc` taken / page end | 144.3 / 21.9 / 7.9 / 1.2 M | 66.7 / 16.1 / 3.5 / 0.7 M |
| … of them in a trace (same mapping, inside 4 pages / 256 words) | **166.6 M of 175.3 M (95 %)** | **82.1 M of 87.0 M (94 %)** |
| … by mapping: real mode / IBAT / segment | 6.4 / 137.8 / 23.0 M | 0.5 / 65.7 / 15.8 M |
| `blr` pops of a 16-entry return stack: empty / hit / miss | 132.6 / 24.4 / 7.7 M | 62.4 / 16.6 / 2.7 M |
| trace length (model) | 8.7 words | 8.5 words |

The return stack predicts few `blr`s: most are the 68k emulator's conditional `bclr` dispatch (131.7 M / 61.1 M, LR
from `mtlr`, never pushed). At ~14 ns saved per hit that is 0.34 s (0.37 %) on 9.2.2 and 0.23 s (0.53 %) on 8.6:
**stage a (return stack) measured, dropped** (bound < 1 % on both). Traces: at §29's ~34 ns per direct exit and
half to three quarters of it saved, 2.8–4.2 s (3.0–4.5 %) on 9.2.2 and 1.4–2.1 s (3.2–4.8 %) on 8.6. Real mode and
IBAT carry 86 % / 81 % of the in-trace jumps, so the first version traces only there: a BAT or MSR[IR] change already
leaves the JIT's address-space context (jit/0192), so no `tlbie` or `mtsr` invalidation is needed.

### Stage b: jit/0259

- **Translation.** A run whose page has a constant EA (jit/0223) and is fetched through real mode or an IBAT may
  become a trace: at an unconditional `b`/`bl` to another page fetched the same way (same BAT words), RAM or ROM, not
  an SMC-hit page, not a word the trace already has, with fewer than 4 pages and 256 words, `JITC::traceJump` emits
  the jump and the loop goes on at the target (`flowTrace`). The jump is 4–6 words, no load and no branch:
  `add|sub r8, r8, #(target − pc − 4)` (the budget segment moves, as jit/0228's forward jumps; a trace runs forward,
  every loop passes a checked jump or an exit), `movw/movt r3, #page ; str r3, [r11, #current_code_base]`.
  `bl` stores LR as before. In the other pages: no entry points, same-page jumps are direct exits with their link
  cache (a patched link's slot would sit in the owner's code), a block-ending instruction ends the trace with an exit.
  Cold stubs keep their page's EA (`ColdStub::ccb`). Lock-step builds never trace.
- **Foreign references.** Each other page gets a `JitcTrRef {owner, owner gen, run, words}` (pool of 16 K, lists per
  page) and its words are marked translated there (`xlated`, `code[]`, the jit/0217 line map), so stores, `icbi` and
  DMA see them as before.
- **Invalidation.** A changed word under a live reference drops the owner's run (`jitcKillRun`, the partial-drop
  path refactored into `jitcKillRuns`); destroying or evicting a page drops every trace with words in it and bumps
  its `gen` (its own traces' references die); `jitcNewPC` drops a page's traces when the page is entered under another
  mapping (`trKey`, BAT words); a page whose links would overflow drops its traces first (a trace must be droppable
  with every link into it).
- **Profiling** (`[PROF] trace`): 9.2.2 10.6 k traces, 152.6 M trace jumps per boot, 1,114 runs killed through a
  foreign page, 4 key kills, no refusals; 8.6 9.2 k, 69.7 M, 666, 6.

### Stage c: jit/0260, jit/0261 (measured, dropped)

With traces, 50–80 M direct exits per boot remain where the page's own code had patched links (same-page jumps inside
a trace's other pages). jit/0260 made them direct branches when the target word is in the trace (budget-checked) or
comes later (forward fix-up); jit/0261 went on after block-ending instructions and across page ends. Measured (px4):
0.25 M / 2.75 M direct branches run, 0 forward fix-ups resolved, link exits unchanged: bound < 0.1 %, dropped. Two
findings for whoever goes on: (1) **x2's forward fix-ups could resolve to code of an earlier piece of the trace**,
which together with trace jumps closes a loop with no budget check: a 9.2.2 prof boot hung (guest running, never
interrupted); fixed by resolving only to code made after the jump. (2) Treating a same-page `b` in a foreign page as
a trace jump (x5) made both OSes jump to garbage (`code outside RAM and ROM: ea 6db6db6c`); not debugged.

### Correctness of the final candidate x1 (= kit + jit/0258 + jit/0259; jitrom `6586c653`, ls `be1d710b`, prof `3d98fa5e`)

| gate | result |
|---|---|
| 1 `check_series.sh last` (0253–0259; cs1, cs3 with the new SMC ELF) | 11/11, test_bcl / test_div / test_smc pass, J1-U 364, **81 warnings (= kit)** |
| 2 diffi2 (MiSTer2, testelf ppc-x1) | **60/60 + SMC at heat 0 and 0x80000009** |
| new SMC ELF (`gen_smc_elf.py` cases 7–9: a 3-page trace through IBAT0 with its 2nd/3rd-page words rewritten; IBAT0 moved between two copies = context change; a loop and a forward branch in a trace's 2nd page) | REGS 00 on kit i7, x1, x4 testelfs at both heats and on the generic core (check_series); a mutant x1 (foreign words not marked) fails case 7 three times at heat 0, so the case reaches traces |
| 3 gate boots | 9.2.2 FINDER2 87.4 s, 8.6 41.8 s, clean Shut Down |
| 4 FPU | fpu_ieee 60000 vectors, 0 failures |
| 5 lock-step (`s14/ls.sh`, `be1d710b`; no traces in lock-step builds) | **9.2.2 100 M instructions, 32.30 M blocks, clean; 8.6 100 M, 32.30 M blocks, clean** |
| 6 OS X 10.1 (MiSTer2, chain o1 `K x1 x1 K`, S = 240) | menu bar first shot in all four (K 156 / 156, x1 154 / 155 s); Dock K 156 / 156, x1 168 / 155 s (one shot later in one boot; shots every ~15 s; round 13's K was 157–172); guest Shut Down 31 s in all four, AXI 0 |

The test ELFs of the diff set run page-mapped (the PROM loader), so traces reach them only through cases 7–9.
Return-prediction debug mode: not built (stage a dropped before implementation).

### Results (product fw, same folder/script/core both sides, one board.lock per boot, DISK=ddr, NET=0, MMIDLE=20)

| chain c1 `K x1 x1 K x1 K K x1` | K | x1 | mean |
|---|---|---|---|
| 9.2.2 (MiSTer1) | 92.4 / 92.3 / 92.6 / 92.5 | 87.6 / 87.7 / 87.5 / 87.4 | **92.45 → 87.55 s (−4.90 s, −5.3 %), disjoint** |
| 8.6 (MiSTer2) | 43.8 / 43.7 / 43.8 / 43.8 | 41.8 / 41.9 / 41.7 / 42.6 | **43.78 → 42.00 s (−1.78 s, −4.1 %), disjoint** |

16/16 clean Shut Down (POWER_DOWN, AXI 0). With one product patch there is nothing to attribute between patches.

| item | status | 9.2.2 | 8.6 |
|---|---|---|---|
| bound counters (jit/0258) | done (prof only) | 95 % of direct exits traceable | 94 % |
| stage a: return stack at `blr` | measured, dropped | bound 0.37 % | 0.53 % |
| stage b: traces across `b`/`bl` (jit/0259) | **accepted** | **−5.3 %** | **−4.1 %** |
| stage c: in-trace branches (jit/0260/0261) | measured, dropped; jit-pending | < 0.1 % | < 0.1 % |

### Speedometer 4.02 (after install, user's ask; `docs/speedometer.md` §8)

Paired `K x1 x1 K`, one Run All Tests per boot: CPU −0.6 % (9.2.2, overlap) / −0.4 % (8.6), Disk +5.5 % / +2.0 %, Math
flat, **Benchmark Mix −3.9 % / −2.4 %, from KWhetstones −8.4 % / −4.9 %**. A workload x1 makes slower; the likely cause
is the same-page jumps inside traced callees (Next 1), unmeasured.

### Profile after (x1 prof)

9.2.2 prof FINDER2 117.9 s (kit prof 122.5 s in §34): trace jumps 152.6 M, direct link exits 77.6 M (t0: 172.7 M),
`blr` hash exits 187.4 M, `bctr` 22.4 M. 8.6 prof 54.6 s (kit 56.5 s): 69.7 M trace jumps, 49.7 M link exits.

### Next (re-ranked, estimates)

1. **The link exits traces left** (50–80 M per boot, ~1.5 s on 9.2.2 at ~27 cycles each): same-page jumps in a
   trace's other pages. Also the likely cause of Speedometer's KWhetstones −5 to −8 % (a traced math routine's
   loops). A cheap first step: no trace jump into a page whose code at the target has a backward same-page branch
   before the next exit (or profile the KWhetstone loop first). A same-page `b` there as a trace jump (x5) faulted; find why (a lock-step-like check of trace
   pieces against the interpreter would catch it), or patch such jumps to the page's own code with the slot
   registered in the target page and unlinked when the owner run dies. Maybe 1–1.5 % on 9.2.2.
2. **Segment-mapped traces** (14 % / 19 % of the in-trace jumps, more on OS X): need `tlbie` class drops of foreign
   pages and the SR value in the key. ~0.5–1 %.
3. Interpreted blocks without the dispatcher round trip (§34 Next 2): 1–2 % on 8.6.
4. Return stack: dropped at its bound unless the 68k emulator's dispatch is handled another way.

## 36. Round 15: segment-mapped traces, the link exits traces leave, KWhetstones (2026-12-12)

On the coordinator's ask (round 15: §35 Next 1 and 2, plus the Speedometer KWhetstones loss of §35). Branch
`claude/jit-speed15-8a62a9` (from main 6d43787), box tree `~/Development/MacG3-s15`, builds `~/w/s15/<v>`
(`build_s15.sh`), patch git `~/w/s15/pp` (branch `s15`), board folders `/media/fat/macg3/s15` on both boards, scripts
`sw/g3cpu/tests/s15` (`sync.sh` exports the patches and updates the box tree, `ls2.sh` lock-step with `STOPAT`/`LST`).
**K = the installed kit x1 `6586c653`** on both boards, core `4a08388b`.

### Changes

| patch | what | product code | outcome |
|---|---|---|---|
| jit/0262 | `-DMACG3_JIT_LS_TRACE`: lock-step builds trace too, so lock-step replays every trace (entry to exit, across its pages) in the interpreter; `-DMACG3_JIT_LS_SKIP=n`: check only from n retired instructions on | none (lock-step builds only) | **kept** (test tooling) |
| jit/0263 | traces across `b`/`bl` in **segment-mapped** code (below) | yes | **rejected**: 9.2.2 3–5 s slower, 8.6 flat |
| jit/0264 | prof counters: same-page exits run in a trace's other pages, by `b`/`bc` and direction | none | measurement only |
| jit/0265 | no trace jump into code that loops back inside its page before it leaves (64-word look-ahead) | yes | boots flat; KWhetstones see Speedometer below |
| jit/0266 | a same-page `b` in a trace's other page goes on at its target (round 14's x5 redone on x1) | yes | flat, not kept |
| jit/0267 | prof counters: every direct exit at a `b` a trace did not take, by the reason `traceJump` said no | none | measurement only |

The experimental series (0263–0267 and the switches `MACG3_JIT_NO_SEGTRACE` / `MACG3_JIT_NO_SAMEPG`) is kept in
`patches/jit-pending/` for whoever comes back to it.

### jit/0263: how segment-mapped traces stay correct

A trace that jumps into a page fetched through the page table bakes the target EA page's PA into the code. It is
valid only while the target EA still translates to that PA, in the mode the trace was made in:

- **Guard at every segment-mapped trace jump** (5 words + a cold exit): `ldr r1, [r11, #jit_trsr]; ldr r1, [r1,
  #4*seg]; movw/movt r2, #value; cmp; bne cold`. `gCPU->jit_trsr` points at one of three 16-word tables: MSR[IR] off
  (all ~0), IR on with PR 0 (the SRs), PR 1 (the SRs | 0x80000000, the T bit, never set in a traced value); ~0 for a
  T or N segment. The tables change only with the SRs (`jitcSrChanged`, `jitcSrCheck`, `jitcTlbFlush`, state loads),
  the pointer with MSR[IR|PR] (one store per exception or `rfi`). A failed guard takes the direct exit the `b`/`bl`
  had without the trace.
- **`tlbie`**: segment-mapped parts are listed by congruence class (EA bits 12–17), 512 per class; a `tlbie` drops
  the parts of its own EA page and re-walks the others of the class with their SR (as jit/0199 does for the IB hash),
  dropping those whose PA changed. **`tlbia`/SDR1** (`jitcTlbFlush`) drop them all.
- **IBATs**: no part is made where an IBAT matches, or inside an IBAT block seen before; a new IBAT block makes the
  parts it covers go (`jitcTrSegBats`, scanned only for a block not seen before: the 9.2.2 NanoKernel toggles IBAT0/1
  ~16 times a second).
- **In the run itself**: no trace jump after a `tlbie`, `tlbia`, `mtsr`, `mtsrin`, `mtmsr` or SDR1/BAT `mtspr` in the
  same run (`trBarrier`), as the run's later code would carry the old mapping.
- **SMC**: unchanged from jit/0259 (foreign references mark the words translated in their own page).
- **Protection**: the target's PTE is checked with the current key (the guard holds MSR[PR]); R is set as a fetch
  would.

Problems found and fixed on the way (each a regression in a single-boot check, debugged from prof samples):
the 16 K trace-reference pool ran dry (a full GC per `traceJump`, 6.7 % of samples; now 64 K and a GC cooldown);
`jit_trsr` recomputed at every exception (0.65 %; now the table pointer); class lists of 64 full (21 M refusals on
8.6; now 512); an MSR-free guard could not accept the PP=00 (supervisor-only) PTEs Mac OS uses (23–28 M refusals;
now the three tables).

### Correctness

| gate | result |
|---|---|
| 1 `check_series.sh last` (0262–0266, cs1) | 11/11, test_bcl / test_div / test_smc pass, J1-U 364, **81 warnings (= kit)** |
| 2 diffi2 (MiSTer2, testelf y4 = 0262–0266) | **60/60 + SMC at heat 0 and 0x80000009** (the test ELFs run page-mapped, so segment traces ran in them) |
| 3 boots | every chain boot of every build reached FINDER2 with a clean Shut Down (MiSTer1 incident below) |
| 4 FPU | fpu_ieee 60000 vectors, 0 failures (cs1) |
| 5 lock-step | LS-trace without skip (y1t, y3t): 100 M clean on both OSes, but the first 100 M instructions are ROM start-up (same 32.29 M blocks as without traces). With `LS_SKIP` = 2 G (y4s, 0262–0266): **9.2.2 100 M checked, 19.34 M blocks, clean** |
| 6 OS X | not run: no candidate was faster on 9.2.2/8.6 |

**MiSTer1 incident.** In chain q10 the board's Linux became nearly unreachable during the 5th boot (a K boot, the
kit firmware); after power cycles the display kept a frozen "Starting Up" frame, which turned out to be the KVM
(fixed by rebooting it). The kit was reloaded (md5 checked), 9.2.2 ran Disk First Aid and reached the Finder. Cause
of the hang unknown (no log survived); it happened under the kit firmware.

### Round 14's x5 fault: localized

x5 (round 14: x4 = 0258–0261 plus "a same-page `b` in a foreign page is a trace jump") as an LS-trace lock-step build
stops at block #935,597 in the 8.6 ROM start-up (entry `fff03050`): the JIT ran **3,560 instructions without the
dispatcher**, more than any acyclic trace can hold, so a native loop with no budget check. The same window with jit/0266
on the x1 base (no 0260/0261) runs clean for 100 M instructions. The fault needs x4's in-trace direct branches and
forward fix-ups (0260/0261), whose word→host map lets a jump reach code emitted earlier in the trace; trace jumps
alone only ever continue emission forward (§35's budget argument).

### What the link exits are (jit/0264, jit/0267)

Round 14 took the 50–80 M direct exits left as same-page jumps inside traces' other pages. Counted, they are not:

| per boot to the Finder, prof | 9.2.2 | 8.6 |
|---|---:|---:|
| same-page exits in traces' other pages: `b` / `bc` | 0.2 M / 8.9–10.2 M | 0.14 M / 4.0–5.1 M |
| `b` exits refused, x1 rules (`py9n` with segment traces, no loop rule): run not traceable / other mapping / not code | 11.5 / 0.7 / 1.1 M | 8.4 / 1.3 / 0.4 M |
| … page-mapped targets (before jit/0263) | 23–28 M | 21–24 M |

### Results

| build (single boots, not paired) | 9.2.2 FINDER2 | 8.6 FINDER2 | traces made / link exits (9.2.2 prof) |
|---|---|---|---|
| K (x1) | 87.3–87.7 | 41.9–42.6 | 10.4 k / 77.7 M |
| y9 (0263 + 0265 + 0266) | 90.3 | 42.3 | 62.8 k / 68.2 M |
| y9n (0263 + 0266, no loop rule) | 92.2 / 92.1 | 42.7 / 42.1 | 86.4 k / 51.8 M |
| yB (0266 only) | 87.2 | 41.9 / 42.1 | – |

Segment traces cut 9.2.2's direct exits by a third (77.7 → 51.8 M, trace jumps 152.5 → 184.7 M) and still made the
boot slower: prof seconds px1 → py9n, translator +~3.9 s (`asmMOV`, icache sync, `gen_ls`, `traceJump`, emit…: 86 k
traces made instead of 10 k, 24.6 k killed through a foreign page instead of 1.1 k, as page-mapped system and
extension code is loaded and rewritten during the boot), JIT code +0.9 s. Two implementations slower on 9.2.2 and flat
on 8.6: **jit/0263 rejected** (item rule). jit/0266 alone is flat: not kept.

| chain c2 `K yC yC K yC K K yC` (yC = kit traces + jit/0265) | K | yC | mean |
|---|---|---|---|
| 9.2.2 (MiSTer1) | 87.1 / 87.8 / 87.3 / 87.2 | 86.9 / 87.2 / 87.1 / 87.0 | 87.35 → 87.05 s (−0.30 s, −0.34 %), overlap: **flat** |
| 8.6 (MiSTer2) | 43.8 / 42.2 / 41.6 / 42.2 | 42.6 / 41.8 / 42.5 / 41.7 | 42.45 → 42.15 s, overlap: **flat** |

16/16 clean Shut Down (+ 2 prof boots).

### Speedometer 4.02 (KWhetstones)

`K yC yC K` per board, one Run All Tests per boot (`sw/g3cpu/tests/speedo/session15.sh`, same driving as
`docs/speedometer.md` §8), all eight sessions ended in a clean guest Shut Down.

| | KWhetstones/s K | yC | Benchmark Mix K | yC | FPU K | yC |
|---|---|---|---|---|---|---|
| 9.2.2 (MiSTer1) | 15,911 / 15,475 | 14,834 / 16,058 | 11.951 / 11.804 | 11.548 / 11.944 | 3.011 / 3.020 | 2.909 / 2.984 |
| 8.6 (MiSTer2) | 16,119 / 15,421 | 15,573 / 16,231 | 12.132 / 11.887 | 11.918 / 12.135 | 3.054 / 2.991 | 3.044 / 3.043 |

jit/0265 does not change KWhetstones: the two sides overlap on both OSes. One run of the same build varies by up to
8 % here (8.6 K 16,119 vs 15,421; 9.2.2 yC 14,834 vs 16,058), so two runs a side cannot resolve a 5 % effect. The
round 13 kit's 16,926 / 16,909 (§35, 9.2.2) are still above every x1 run (14,834–16,058), so the x1 loss looks real,
but its cause is **not found**: the loop look-ahead (the cheap fix §35 suggested) is not it. **jit/0265 not kept**
(boots flat, no Speedometer effect).

### Round result

No product change: the final series adds only jit/0262 (lock-step tooling, product code unchanged; `check_series` cs2
over 0253–0262: 11/11, bcl/div/smc, fpu 60000/0, 81 warnings = kit). The kit stays x1 `6586c653`. Both boards are
back on the kit (core `4a08388b`, jitrom `6586c653`, md5 checked) and idle at the Finder.

| item | status | 9.2.2 | 8.6 |
|---|---|---|---|
| segment-mapped traces (jit/0263) | measured, **rejected** (two attempts slower) | +3–5 s (single boots) | flat |
| link exits left (x5 → jit/0266) | x5 fault localized to 0260/0261; 0266 flat, not kept | 87.2 vs 87.3 | 41.9 / 42.1 vs 42.0 |
| loop look-ahead (jit/0265) | flat on boots, no KWhetstones effect, not kept | −0.34 %, overlap | overlap |
| KWhetstones loss of x1 | **cause not found** | | |
| LS-trace lock-step (jit/0262) | kept (tooling) | | |

### Next (re-ranked)

1. **KWhetstones under the profiler**: a prof-build Speedometer session (`session15.sh` with a `jitromprof`, profdrain
   over the Benchmark Mix) on x1 and i7, to see where the loop's time goes. Take 4+ runs a side (8 % per-run spread).
2. **Translation volume is the cost of longer traces.** Any further trace work (segment-mapped or longer) has to
   bound duplication and re-translation: e.g. trace only into pages translated N times without a drop, or share a
   callee's translation instead of copying it into each caller. Without that, the segment-mapped design above (correct
   under lock-step, diffi and boots) costs more than the exits it saves on 9.2.2.
3. The direct exits left (9.2.2 ~78 M, 8.6 ~49 M) split as above: non-traceable runs 8–12 M, conditional same-page
   exits in foreign pages 4–10 M, page-mapped targets 21–28 M (needs item 2).
4. Interpreted blocks without the dispatcher round trip (§34 Next 2): 1–2 % on 8.6.

## 37. Round 16: measured first (icbi, interpreter runs, small DBATs), round 18 inputs, new test tools (2026-12-13)

Round 16 of `docs/ptolemy_plan.md`, on the coordinator's ask. Branch `claude/jit-speed16-4b6290` (from main 3fd5c76), box
tree `~/Development/MacG3-s16`, builds `~/w/s16/<v>` (`build_s16.sh`), board folders `/media/fat/macg3/s16` on both
boards, scripts `sw/g3cpu/tests/s16`. **K = the installed kit x1 `6586c653`**, core `4a08388b`. No product change was
timed: every speed item stopped at its measured bound.

### Changes

| patch / file | what | product code |
|---|---|---|
| jit/0269 | prof counters (`[PROF] r16 ...`): `icbi` from translated code by what it finds (same PA page as the last `icbi`, no client page, no translated word in the page, none in the line) and global-timer ticks in `jitcIcbiEA`; ticks in the interpreter op of every call-out; call-out run lengths (a run goes on while the next call-out is ≤8 words further in the same page), by supervisor / ROM; changed DBAT upper words by block size; context misses that a key without DBATs ≤512 KB would have hit; soft-TLB fills by EA segment. OPCNT builds (jit/0253) no longer trace (with traces the OPCNT 8.6 boot stopped after Open Firmware) | none (`jitcIcbiEA` restructured, same behaviour) |
| jit/0270 | **range-gated lock-step**: checking starts at the first block entered in [lo, hi) (bare metal: mailbox cfg `0xB0`/`0xB4`, `0xB8` = only blocks entered in the range; Linux: `MACG3_LS_RANGE=lo-hi`, `MACG3_LS_RANGE_ONLY=1`); **comparator self-test** (cfg `0xBC` / `MACG3_LS_CORRUPT=field@n`: the n-th checked block's JIT result gets gpr5, cr, xer SO, fpr1, msr, lr or a written byte changed); **the replay walks every access** (`gJitcLsReplay` turns jit/0182's soft-TLB shortcut off while the interpreter replays) | none (lock-step builds only) |
| `tests/gen_journal_elf.py`, `journal.golden`, `journal_check.sh` | **bare-metal journal test** (below) | – |
| `tests/ls_selftest.sh` | runs the self-test for all 7 fields plus a clean control | – |
| `tests/boot_lockstep.sh` | `G3X` passes extra `g3core run` args (the range cfg words); kit default x1 | – |
| `patches/jit-pending/0273-x5-...` | round 14's x5 (same-page `b` in a trace's other page as a trace jump) rebuilt on 0260/0261 for the range proof | test only |

Builds: p1 prof `b204626a` (0269), o2 OPCNT prof `a6877990`, q2 = 0269 + 0270: product `53b3b68c`, lock-step
`4c2516aa`, prof `3b1896b1`; Linux testelfs JIT `877e5ab0`, lock-step `5c756693` (first 0270) / tels2 (final), generic
`5760b830`.

### 16.0 measurements (prof boots to the Finder; OS X to the 150 s report ≈ Dock)

| | 9.2.2 (MiSTer1) | 8.6 (MiSTer2) | OS X 10.1 (MiSTer2) |
|---|---:|---:|---:|
| prof FINDER2 / product kit | 119.9 s / ~87.3 s | 56.7 s / ~42.0 s | Dock ~150 s (prof) |
| `icbi` from translated code | 1.70 M | 1.45 M | 4.44 M |
| … same PA page as the last `icbi` | 1.65 M (97 %) | 1.32 M (91 %) | 4.41 M (99 %) |
| … no client page / no translated word in the page / not RAM / no PA | 0.76 / 0.39 / 0.01 / 0 M (**69 %**) | 0.13 / 0.69 / 0.01 / 0.09 M (**63 %**) | 4.43 / 0.01 / 0 / 0 M (**99.8 %**) |
| … translated page, not this line / this line (the real check) | 0.50 M / 35 k | 0.51 M / 18 k | 4 k / 0.6 k |
| `jitcIcbiEA` C time (global timer) | 0.25 s (146 ns per call) | 0.18 s (121 ns) | 0.40 s (89 ns) |
| + the block exit after each `icbi` (link cache, ~40 ns, estimated) | ~0.07 s | ~0.06 s | ~0.18 s |
| **bound for 16.1** (all `icbi` cost; inline would remove the no-code ones) | ~0.37 % (filterable ~0.25 %) | ~0.55 % (filterable ~0.35 %) | ~0.4 % |
| interpreter call-outs | 1.39 M | 0.82 M | 5.12 M |
| … in runs of ≥2 / runs / exits a batch would save | 0.48 M / 0.14 M / **0.35 M** | 0.08 M / 0.01 M / **0.07 M** | 1.75 M / 0.48 M / **1.27 M** |
| … runs in supervisor state (of runs ≥2) | 97 % | 59 % | 99.9 % |
| interpreter op time of all call-outs | 0.81 s | 0.43 s | 4.1 s (mtmsr 2.8 M, mtsr 1.2 M, sc 0.24 M) |
| **bound for 16.2** (saved exits × ~150 ns) | ~0.06 % | ~0.03 % | ~0.13 % |
| DBAT upper writes that changed: ≤512 KB / larger / invalid | 0 / 4031 / 4035 | 0 / 9 / 7 | **1** / 10 / 9 |
| context misses / saved by small DBATs out of the key | 6 / 0 | 4 / 0 | 5758 / **0** |

**16.1 `icbi` inline: not built.** The whole cost of every `icbi` is under 0.6 % on each OS, and an inline filter
removes only the calls on pages with no code (63–69 % on Mac OS 9 / 8.6; same-page calls with code still need the
queue and the `isync` exit): ~0.25 % on 9.2.2 (bar 0.5 %), ~0.35 % on 8.6 (bar 1 %). OS X has the most `icbi`s (all on
pages without code: `sync_cache` over new data pages), but they cost ~0.6 s of a ~170 s boot.

**16.2 interpreter runs: not built.** Clusters exist (OS X's 16 `mtsr` per return to user show as runs of 9–16), but
batching saves only the call-out overhead of the 2nd..nth call-out, ≤0.13 % on any OS. The interpreter work itself
(OS X 4.1 s, mostly `mtmsr`/`mtsr`, which switch contexts) is not touched by batching.

**16.3 small DBATs out of the context key: not built.** Mac OS X 10.1 wrote a ≤512 KB DBAT once in the boot; none of its
5758 context misses would have hit with small DBATs left out of the key. XNU's copy-window DBATs (Ptolemy's ~10,000 a
second) are a later-XNU behaviour. 9.2.2's 16 k DBAT changes are the NanoKernel's large blocks, already absorbed by the
jit/0192 key (6 context misses).

### Round 18 go/no-go inputs (`arm_mmu_design.md` §6 step 1, without the abort timing)

OPCNT boots (jit/0253 with traces off, 128 MB guest RAM, to the Finder) and the prof boots above:

| | 9.2.2 | 8.6 | OS X 10.1 (to Dock) |
|---|---:|---:|---:|
| translated guest instructions | 3.68 G | 1.94 G | – (256 MB guest, OPCNT needs ≤128 MB) |
| guest loads / stores executed | 615 M / 259 M (24 %) | 353 M / 171 M (27 %) | – |
| … per second of the product boot | ~10 M/s | ~12.5 M/s | – |
| loads/stores that took the slow path (OPCNT `ls_slow`) | 28.1 M | 15.8 M | – |
| soft-TLB fills / of which replaced another page (conflict) | 1.98 M / 1.48 M (75 %) | 0.75 M / 0.64 M (84 %) | 2.61 M / 1.30 M (50 %) |
| exits to C (OPCNT: dispatcher, program exceptions, links, helper calls) | 13.3 M (new_pc 2.57, program 1.49, link 0.54, calls 8.73) | 7.78 M (1.65, 0.19, 0.26, 5.68) | – |
| stores into code pages (SMC data + same + drops + jitcLsFast code stores) | 20.0 M | 12.3 M | 2.0 M |
| I/O accesses through jitcLsFast | 9.0 M | 6.7 M | 9.9 M |
| soft-TLB fills by EA segment (read; real mode) | 0: 889 k, 6: 392 k, 15: 229 k, 1–3: 70 k; real 11 k | 0: 279 k, 6: 139 k, 15: 96 k; real 145 | 0: 1.73 M, 8: 81 k, 7: 60 k, 14: 13 k, 4: 12 k, 15: 10 k; real 15 k |

**OS X 10.1 address-space switching** (coordinator's ask for item 13, from the existing prof counters, OS X to the
150 s report):

| counter | value | reading |
|---|---:|---|
| `mtsr`/`mtsrin` (all interpreted) / writing the value already there | 1.17 M / 1 | every `mtsr` changes an SR |
| context resolves (SR + BAT key lookups) / found in the 16 contexts / missed | 306.7 k / 301.0 k / 5.8 k | ~2,000 SR-set switches a second; 98 % hit a cached context |
| distinct SR sets (misses of a set never seen) / misses of a set seen before but evicted | 701 / 5,057 | more live sets than the 16 contexts; 5,714 misses were retargets (15 of 16 SRs equal) |
| MSR writes changing IR, DR or PR (`ppc_set_msr`, from `mtmsr` and `rfi`) | 3.30 M | |
| exceptions taken from translated state (each followed by an `rfi`) | 0.35 M | |

Even if exception entry and `rfi` each account for 0.35 M of the 3.30 M IR/DR/PR-changing MSR writes, ≥2.6 M (≥94 %)
of the 2.78 M interpreted `mtmsr` switch translation or privilege, so an inline fast path for EE/RI-only `mtmsr` would rarely apply; item 13 would have to make the context
switch itself cheap. The exact split needs a counter in `ppc_opc_mtmsr` (follow-up, new prof build).

**Segments never filled in any of the three boots: 9, 12, 13** (5 had a handful on 9.2.2) — candidates for the reserved
host-window segment of `arm_mmu_design.md` §3.2, for the boots only (applications may map anything).

**Go/no-go arithmetic so far.** The inline soft-TLB probe is 9–12 % of core #1 (§29); a plain `LDR` + `REV` would
remove most of it: ≤6–8 % gross. Against it:
- fills × abort cost: a whole shadow table has no conflict misses, so roughly the compulsory fills, 0.5 M (9.2.2) and
  0.1 M (8.6). At 1 µs an abort that is 0.6 % / 0.3 %.
- exits × TTBR switch: 13.3 M (9.2.2) / 7.8 M (8.6) exits to C, plus 28 M / 16 M slow-path helper calls, if each needs
  a switch pair. At ~0.1 µs a pair that is up to 4.7 % / 5.6 %, which would cancel the gain. It becomes ~0.5 % on both
  (4.6 M / 2.1 M dispatcher, program-exception and link exits) if helpers run in a host window mapped in both tables,
  so that they need no switch.
- stores into code pages (12–20 M) keep the slow path in Phase A (loads only); they make Phase B hard.

So round 18's first step must time both the A9 data abort and the TTBR0 switch (with `ISB`), and the design must keep
helper calls from switching tables; with that, the bar of ≥3 % looks reachable on 9.2.2 and 8.6 but not certain.

### 16.4 test tools

**Range-gated lock-step, proven on round 15's x5 fault** (x5t = s16 + 0271/0272 = pending 0260/0261 + 0273, built with
`MACG3_JIT_LS_TRACE`; 8.6 on MiSTer2):

| run | result |
|---|---|
| full lock-step | MISMATCH at block #960,439, entry `fff03050`, "bad instruction count" (the 3,560-instruction loop of §36), after 69,293 checked blocks |
| range `fff03000–fff03100`, from the first entry on | same fault, block #956,264 (the range is entered at the very start of the ROM, so nearly everything is checked) |
| range `fff03000–fff03100`, only blocks entered in it | **same fault after 14 checked blocks** |

**Comparator self-test** (`ls_selftest.sh`, Linux lock-step testelf on MiSTer2, journal ELF, n = 30): gpr5, cr, xer,
fpr1, msr, lr and a written byte are each reported by name (`MISMATCH gpr5: jit=6800006d interp=6800006c` …); the
control run without corruption ends clean (3,350 blocks, 0 mismatches).

**Bare-metal journal test** (`gen_journal_elf.py`, after Ptolemy's `sys*.S`): the testelf runs in supervisor state with
page-mapped text and data; the test puts its exception handlers in physical page 0 through DBAT2 and keeps a 4 KB
journal at PA `0x01800000` (DBAT3 for the test, real mode for the handlers). Cases: `sc` and a trap; DSI on a segment
with no PTEs (DAR, DSISR); ISI; one VSID in two SRs (stores through one EA, loads through the other) and `mtsrin`; `rfi`
into a real-mode routine and back; user state (`mfmsr` there is a program exception, `sc` back); FP unavailable and
re-run; DEC with EE on; 12 `icbi`/`isync` rewrites of a routine and its neighbour; DBAT1 and IBAT1 moved between two
blocks. 81 entries. Results on MiSTer2: generic core **PASS**, JIT heat 0 **PASS**, JIT every-page-interpret-first
(`0x80000009`) **PASS**, JIT lock-step **PASS** (after the fix below). It runs in under a second and becomes a gate
before round 18 (its shadow mode must print the same journal).

**Lock-step blind spot found and fixed.** The first lock-step run of the journal stopped with "RAM writes differ" on a
page-table byte: the JIT's soft-TLB fill set a PTE's R bit at the page's first touch, and the replay reused the filled
soft-TLB (jit/0182's `jitcTlbHost` shortcut) and never walked, so it never set R. Mac OS boots rarely meet it (their PTEs
mostly carry R already). jit/0270 makes the replay walk every access. With it: journal clean, **8.6 lock-step 100 M
instructions, 32.29 M blocks, clean** and **9.2.2 100 M, 32.29 M blocks, clean** (q2).

### Correctness (tooling only, no product change)

| gate | result |
|---|---|
| 1 `check_series.sh last` (cs1, 0269 + 0270) | 11/11, test_bcl / test_div / test_smc pass, J1-U 364, **81 warnings (= kit)** |
| 4 FPU | fpu_ieee 60000 vectors, 0 failures (cs1) |
| 2 diffi2 (MiSTer2, JIT testelf of 0269 + 0270) | **60/60 + SMC at heat 0 and 0x80000009** |
| 3 boots | every prof boot reached the Finder (OS X the Dock) with a clean Shut Down, except the first OPCNT build (traces on), which stopped after Open Firmware: fixed in 0269 |
| 5 lock-step (q2 ls `4c2516aa`) | 8.6: 100 M, 32.29 M blocks, clean; 9.2.2: 100 M, 32.29 M blocks (952,709 skipped), clean |
| journal | PASS in all four modes |

Gate 6 (OS X `K x x K`) applies to product changes; there are none this round.

### Round result

| item | status | why |
|---|---|---|
| 16.0 measurement build | done (jit/0269) | table above |
| 16.1 `icbi` inline | **not built** | bound ~0.25 % (9.2.2), ~0.35 % (8.6), ~0.4 % OS X: below the bars |
| 16.2 interpreter runs | **not built** | saved exits ≤0.13 % on any OS |
| 16.3 small DBATs out of the key | **not built** | 10.1 writes one small DBAT per boot; 0 context misses saved |
| 16.4 range-gated lock-step | **kept** (jit/0270) | finds x5 after 14 checked blocks |
| 16.4 comparator proof | **kept** | 7/7 fields reported |
| 16.4 journal tests | **kept** | 4/4 modes; found and fixed a lock-step blind spot |
| 16.4 Unicorn lab | not started | time; optional in the plan |

The kit stays x1 `6586c653`.

### Next

1. Round 17 (floating point / KWhetstones) as planned.
2. Round 18 step 1: time the A9 data abort and the TTBR0 switch + `ISB` on the board, and decide how helper calls
   avoid a table switch (host window mapped in both tables); then apply the arithmetic above. Reserved segment
   candidates: 9, 12, 13.
3. The Unicorn random-program lab, if wanted, on top of the journal test.

## 38. Round 17: floating point — `lfs`/`stfs` in-line, the FP op sequence measured (2026-12-14/15)

Round 17 of `docs/ptolemy_plan.md`, on the coordinator's ask. Branch `claude/jit-speed17-fp` (from main d64fd61), box
tree `~/Development/MacG3-s17`, builds `~/w/s17/<v>` (`build_s17.sh`), board folders `/media/fat/macg3/s17` on both
boards, scripts `sw/g3cpu/tests/s17` and `sw/g3cpu/tests/speedo/session17.sh` / `chain17.sh`. **K = the installed
kit x1 `6586c653`**, core `2b948b7c`. Boards shared with round 16b (jit-speed16b), one `board.lock` per boot.

### Changes

| patch / file | what | product code |
|---|---|---|
| jit/0280 | `lfs`/`stfs` in-line (below); `-DMACG3_JIT_NO_FLS_INLINE` turns it off | yes |
| jit/0281 | prof counters of the FP slow paths by reason (`[PROF] r17 fpslow`, `prof.cc`) | none |
| jit/0282 | an FP result of ±0 with no VFP flag stays in-line (FPRF +zero/−zero, FR = FI = 0); `-DMACG3_JIT_NO_FPZERO` | yes |
| jit/0283 | `lswi`/`lswx`/`stswi`/`stswx` C fast path copies whole words when the access stays in one page; `-DMACG3_JIT_NO_LSW_WORDS` | yes |
| jit/0284 | the ±0 code of jit/0282 out of line (in the slow-path area, back-branch to the FPSCR store); `-DMACG3_JIT_ZERO_INLINE` = jit/0282's layout | yes |
| `bench/fpseq.c` | A9 microbenchmark of the JIT's per-instruction FP sequence and the round 17 variants | – |
| `tests/gen_fpu_elf.py --ls N` | FP-heavy `lfs`/`stfs` ELF (every rounding pattern, ±0, denormals, out of range, inf, NaN, all four RN modes, update and indexed forms), checksum compared generic / JIT / lock-step | – |
| `tests/s17/fptest.sh` | runs the FP ELFs (lfs/stfs, 3000 vectors, bench) with a testelf at heat 0 and 0x80000009 | – |
| `tests/speedo/session17.sh`, `chain17.sh` | Speedometer sessions with `FW=` any firmware, `PROF=1` (profdrain, doorbell-5 reports around Run All Tests, TC dump) | – |

Builds: f1 (0280) product `f5aa6593`, ls `9fa86af2`, prof `0b11ff7f`; f1nt (0280 + `MACG3_JIT_NO_TRACE`) product
`b7a8ea28`; f2 (0280 + 0281) prof `bfa1a792`; f3 (0280–0282) `5140a879`; f4 (0280–0283) `ff292ef9`; f5 (f4 with
`NO_FPZERO` = 0280 + 0283) `42437e11`; **f6 (0280–0284, the candidate) product `895b2ae2`, ls `311a857f`, prof
`0d61bf31`**.

### Step 1: the x1 KWhetstones loss

Prof Speedometer sessions (i7 prof `c53681e6` vs x1 prof `3d98fa5e`, one Run All Tests each, profdrain over the run):

| 8.6 (MiSTer2), prof builds | Mix KWhetstones | FPU KWhetstones |
|---|---|---|
| i7 a / b | 15,127 / 14,611 | 15,803 / 15,714 |
| x1 a / b | 15,559 / 14,977 | 15,323 / 15,279 |

The FPU window's KWhetstones are 2.9 % lower on x1 in both pairs; the Mix's are not. But the FP test segments of the
profile (two Speedometer tests of ~2 s and ~1.5 s, the same guest pages on both builds) run at the same MIPS (27.6 i7,
28.3 x1) with the same split of samples (C helpers, JIT pages) within ±1 point. The prof builds do not show where a
3 % difference could come from. Product chains with a traces-off build (f1nt) test whether traces are the cause
(Results).

What the profile did show: **~45 % of the FP tests' time is `lfs`/`stfs`** (9.2.2 and 8.6 alike):
`ppc_fpu_pack_double` 13–16 %, `jitc_lfs_helper` 11–13 %, `jitcCallMap` 8–12 %, `jitc_stfs_helper` 4–6 %,
`ppc_fpu_pack_single` 3–6 % of the segment's samples, plus the helper call and return in the JIT code. jit/0142 left
`lfs`/`stfs` as helper calls that convert with PearPC's software unpack/pack.

### jit/0280: `lfs`/`stfs` in-line

Integer code, bit for bit the interpreter's result (`ppc_opc_lfs` / `ppc_opc_stfs`):
- `lfs`: a normal single → the exact double: sign, exponent + 896, fraction << 29. ±0 → ±0. Denormal, inf, NaN →
  the helper.
- `stfs`: a double with exponent 897..1150 and FPSCR[RN] = nearest → `ppc_fpu_pack_single`'s result: fraction cut to
  23 bits and rounded on the 3 bits below it only (PearPC drops the sticky bits): up when guard + 3 + lsb ≥ 8; a
  carry runs into the exponent (254 → 255 = inf, as the interpreter). ±0 → ±0. Any other value or RN → the helper.

A Python model of both paths matched the interpreter on 2 M random values wherever the in-line path gives a result.

### Items 2–4: the FP op sequence, measured first

`bench/fpseq.c` on the A9 (HPS Linux, core 0, min of 7, 8 dependent add/mul per iteration):

| variant | ns per FP op | vs today |
|---|---:|---:|
| A today (jit/0142 exact: FPSCR load, RMode, `vmsr`, 2 `vldr`, op, `vmrs`, class/flag checks, FPRF/FI/XX, `vstr`) | 57.3 | 100 % |
| B no per-op RMode/`vmsr` (item 4) | 51.5 | 90 % |
| C B + operands in `d8`–`d15` (items 2 + 4) | 43.4 | 76 % |
| D lazy FPSCR, FPRs in memory (item 3) | 21.2 | 37 % |
| F lazy FI/XX, FPRF eager, FPR cache | 19.4 | 34 % |
| E op alone (floor) | 11.6 | 20 % |
| G exact FI from error terms (TwoSum / Dekker) instead of flags | 80.6 | 141 % |

So lazy FPSCR is the lever per op (×2.7), the FPR cache and hoisting are 10–15 % each. But the op sequence is a tiny
part of real time: samples within ±20 words of any VFP instruction are **~0 % of the 9.2.2 and 8.6 boots and of the
whole Speedometer run, 0.1–1.3 % of the FP test segments**. Bound for items 2–4 together ≤ ~1 % of the FP tests,
≪ 0.5 % of boots: **measured, not built** (step 2 rule). The FP tests' remaining time after jit/0280 is integer code,
`jitcLsw` (string loads, ~10 % of the second FP test) and interpreted single ops (`fsubs`/`fmuls` slow paths,
~310 k per run; jit/0281 counts why).

### Correctness (jit/0280 = f1; the candidate f6 = 0280–0284 again in full)

| gate | result |
|---|---|
| `check_series.sh last` (cs1, 0269 + 0270 + 0280) | 11/11, test_bcl / test_div / test_smc, J1-U 364, fpu_ieee 60000/0, **81 warnings (= kit)** |
| FP ELFs (lfs/stfs `--ls 1024`, 3000 vectors, bench) | JIT f1 == kit JIT at heat 0 and 0x80000009; lfs/stfs == generic core; vectors 0 failures |
| FP ELFs under lock-step (f1ls) | lfs/stfs 4,123 blocks, vectors 15,118, bench 40,030 blocks: **0 mismatches** |
| diffi2 (MiSTer2) | **60/60 + SMC at heat 0 and 0x80000009** |
| lock-step (`jitromls_f1` 9fa86af2) | **9.2.2 100 M, 32.29 M blocks clean; 8.6 100 M, 32.30 M blocks clean** |
| boots | every Speedometer session reached the Finder and ended in a clean guest Shut Down |
| OS X 10.1 (MiSTer2, chain `K f6 f6 K`) | menu bar / Dock K 171/171, 156/172 s; f6 156/172, 154/171 s (shots ~15 s apart); guest Shut Down 31 s in all four, clean |

### Results

Speedometer 4.02, product builds, one Run All Tests per boot (`speedo/session17.sh`), 9.2.2 MiSTer1, 8.6 MiSTer2
640×480, every session ended in a clean guest Shut Down (Cuda POWER_DOWN, AXI 0). FPU average = the FPU Benchmarks
window (KWhetstones + two timed tests). Math (Performance window) was flat in every comparison (482.9–485 on 8.6,
467–475 on 9.2.2).

**K vs jit/0280 (f1), chains `K f1 nt nt f1 K` + `f1 K K f1` (8.6) and `K f1 nt nt f1 K` (9.2.2):**

| 8.6 | K | f1 (0280) | Δ means |
|---|---|---|---|
| Mix KWhetstones | 16,105 / 16,076 / 15,556 | 17,459 / 17,634 / 17,107 | **+9.3 %**, disjoint |
| FPU KWhetstones | 16,818 / 16,556 / 16,281 | 18,157 / 18,465 / 18,072 | **+10.1 %**, disjoint |
| FPU average | 3.076 / 3.041 / 3.019 | 4.592 / 4.621 / 4.589 | **+51 %**, disjoint |
| FPU tests 2 / 3 (s) | 0.209–0.212 / 0.110–0.111 | 0.115 / 0.069 | −45 % / −37 % |
| nt (0280, no traces) | | Mix 17,543 / 17,274, FPU avg 4.627 / 4.590 | = f1 |

| 9.2.2 | K | f1 (0280) | Δ means |
|---|---|---|---|
| Mix KWhetstones | 16,117 / 15,728 | 15,970 / 17,771 | overlap (flat) |
| FPU KWhetstones | 16,984 / 16,026 | 17,670 / 17,383 | **+5.3 %**, disjoint |
| FPU average | 3.032 / 2.954 | 4.481 / 4.463 | **+49 %**, disjoint |
| nt (0280, no traces) | | Mix 17,582 / 17,807, FPU avg 4.495 / 4.402 | Mix within f1's range |

**FINDER2 (boots not slower), chains `K f1 f1 K f1 K K f1`:**

| | K | f1 | Δ |
|---|---|---|---|
| 8.6 | 42.7 / 43.0 / 43.1 / 43.1 (42.98) | 43.1 / 42.7 / 42.4 / 43.1 (42.83) | −0.15 s, overlap: flat |
| 9.2.2 | 88.8 / 88.9 / 88.7 / 88.9 (88.83) | 89.2 / 89.3 / 88.7 / 89.3 (89.13) | +0.30 s (+0.34 %), overlap: flat |

**jit/0280 vs + 0282 + 0283 (f4), chains `f1 f4 f4 f1 f4 f1`:**

| | f1 | f4 | Δ |
|---|---|---|---|
| 9.2.2 FPU average | 4.395 / 4.428 / 4.445 | 4.654 / 4.628 / 4.597 | **+4.5 %**, disjoint |
| 9.2.2 FPU test 3 (s) | 0.072 / 0.071 / 0.072 | 0.063 / 0.063 / 0.064 | −12 % |
| 9.2.2 Mix KWhetstones | 17,376 / 16,736 / 16,610 | 15,013 / 16,428 / 17,026 | overlap |
| 8.6 FPU average | 4.557 (+ 4.592 / 4.621 / 4.589 earlier) | 4.779 / 4.794 | +4 % |
| 8.6 Mix KWhetstones | 17,472 (+ 17,459 / 17,634 / 17,107 earlier) | 16,585 / 16,997 | **−3.5 %**, disjoint: attribution below |

**Which of 0282 / 0283 (8.6, chain `f4 f1 f3 f5 f5 f3 f5 f3`, then `f1 f6 f6 f1 f6 f1`):**

| 8.6 | runs | Mix KWhetstones | FPU average | FPU test 3 (s) | Dhrystones |
|---|---|---|---|---|---|
| f1 (0280) | 8 | 17,036–17,634 | 4.557–4.621 | 0.069–0.070 | 93.4–95.5 k |
| f3 (0280 + 0282) | 3 | 16,900 / 17,176 / 17,367 | 4.681 / 4.684 / 4.713 (+2.2 %) | 0.064 | 93.0–94.7 k |
| f5 (0280 + 0283) | 3 | 17,589 / 17,206 / 17,172 | 4.656 / 4.631 / 4.655 (+1.3 %) | 0.066–0.067 | 95.5–97.9 k |
| f4 (0280–0283) | 3 | 16,585 / 16,997 / 17,008 | 4.779 / 4.794 / 4.780 | 0.061–0.062 | 96.8–98.2 k |
| f6 (0280–0284) | 3 | 16,911 / 17,095 / 16,821 | 4.775 / 4.781 / 4.795 (+4.3 %) | 0.060–0.061 | 96.7–98.5 k (+3.1 %) |

In the last chain alone (same hour): f1 Mix 17,036 / 17,217 / 17,079 vs f6 16,911 / 17,095 / 16,821 (−1.0 %,
ranges overlap: **flat**); FPU average +4.3 % and Dhrystones +3.1 %, both disjoint. Each of 0282 and 0283 adds a
little FPU speed (0282 the ±0 results, 0283 the third FPU test's string copies), 0283 also Dhrystone (its string
copies). The Mix KWhetstones dip with both patches did not go away with jit/0284 (moving the ±0 code out of line); it
stays inside f1's spread in the paired chain and is recorded as flat. 9.2.2 (`f1 f4 f4 f1 f4 f1`): FPU average
4.395 / 4.428 / 4.445 → 4.654 / 4.628 / 4.597 (+4.5 %, disjoint), Mix KWhetstones overlap.

### Round result

| item | status | numbers |
|---|---|---|
| 1 x1 KWhetstones loss | **not found** | prof profiles of i7 and x1 equal (MIPS, split); product traces-off runs inside the noise; 9.2.2 Mix KWhetstones spreads ~11 % run to run, 8.6 ~3 % |
| — `lfs`/`stfs` in-line (jit/0280) | **accepted** | FPU average +49–51 %, FPU KWhetstones +5–10 %, Mix KWhetstones +9 % (8.6) / flat (9.2.2); boots flat |
| — ±0 results in-line (jit/0282 + 0284) | **accepted** | FPU average +2 % (8.6) |
| — `lsw` word copy (jit/0283) | **accepted** | FPU average +1.3 %, Dhrystones +3 % (8.6) |
| 2 FPR cache | **measured, not built** | FP op sequences ≤1.3 % of the FP tests, ~0 % of boots |
| 3 lazy FPSCR | **measured, not built** | same bound; microbench ×2.7 per op |
| 4 set-up hoisting | **measured, not built** | same bound; −10 % per op |
| 5 directed rounding | **not needed** | no RN ≠ nearest seen |

Candidate **f6** (jit/0280–0284; 0281 is prof only): against the kit, 8.6 FPU average 3.05 → ~4.78 (+57 %, f6 measured), 9.2.2
2.99 → ~4.63 (+55 %, measured with f4 = f6 without 0284's code layout); boots flat (f1); OS X within range; all gates. Not installed, merged or pushed.

### Next

1. Single-precision ops on double operands in-line with round-to-odd (213 k interpreter slow paths per Run All
   Tests; jit/0281 counts) and `fmadd` with an inexact product (97 k; needs an exact fused path): a few % of the FP
   tests.
2. The Mix KWhetstones dip with 0282 + 0283 on 8.6 (−1 to −3 %, inside the noise): a prof session of f6 vs f1 over
   the Benchmark Mix would show if it is real.
3. Round 18 step 1 as in §37 Next 2.

### MiSTer1 incident (12:28)

MiSTer1 stopped answering at 12:28 and needed a power cycle (13:10). The r17 jobs before it ended clean (lock-step
12:02–12:16; Speedometer job done 12:28:31 with a clean guest Shut Down). The next lock holder (round 16b's
`922_c1_1x1`) stopped in `run_main.sh`'s `load_core` + wait, before its first bridge access; its firmware never ran.
The r17 prof session's `profdrain` (polling the prof ring in HPS DDR every 100 ms) was still running then, because
the Mac killed it only after "job done": likeliest trigger with a MacG3 → MacG3 reload (16b's probe: MiSTer_MacG3
re-execs in ~1 s and `/tmp/CORENAME` never changes, so `run_main`'s wait cannot see the reload). `session17.sh` now
kills `profdrain` before the guest Shut Down.

## 39. Round 16 follow-up: `icbi` inline (jit/0274) and call-out runs (jit/0275) built and timed (2026-12-14)

On the coordinator's ask, after round 16 (§37) stopped 16.1–16.3 at their bounds: build 16.1 and 16.2 anyway, each
separately switchable, run the full gates, and time them `K x x K` on 9.2.2, 8.6 and OS X. Branch
`claude/jit-speed16b`, box tree `~/Development/MacG3-s16b`, builds `~/w/s16b`, board folders `/media/fat/macg3/s16b`,
scripts `sw/g3cpu/tests/s16b`. **K = kit x1 `6586c653`** (pinned copy `s16b/fw/jitrom_K.bin`; round 17's f6
replaced `main/jitrom.bin` at 01:57 on 12-15, after the 9.2.2 chain and without touching any arm). Numbered
0274/0275 because round 17 owns 0280–0289.

### Changes

| patch | what | switch |
|---|---|---|
| jit/0274 (16.1) | `icbi` from translated code checks inline: soft-TLB hit → host → PA; nothing to do if PA is outside RAM, the page has no `ClientPage`, or the 32-byte line has no `xlated` bit; a `tag_w` hit (no code on the page, jit/0217) also does nothing. Otherwise it calls `jitcIcbiEA`, which now returns whether code was dropped: if not, the block **goes on** (flowContinue); if so, it exits through `asmDispatchRel(pc+4)` | cfg `0xC0` bit 0 (`JITC_OPT_ICBI`); Linux `MACG3_JIT_OPTOFF` |
| jit/0275 (16.2) | 2–16 adjacent interpreter call-outs in one page (`mtsr`, `mtsrin`, `mfsrin`, `tlbie`, `tlbsync`, `tlbia`) become one call to `jitcInterpRun` with a deduplicated `{n, (opc, func)…}` table; it stops early if npc leaves the run. Prof: `[PROF] r16 batch runs/insns` | cfg `0xC0` bit 1 (`JITC_OPT_RUNS`) |
| `platform/baremetal` | mailbox `G3MB_CFG_JIT_OPTOFF 0x0C0` read into weak `gJitcOptOff`; boot line `[MacG3] JIT: changes off %08x` | – |
| `tests/s16b` | copies of the s16 scripts; `ab.sh` arms `xi` (0xC0=2: `icbi` only) and `xr` (0xC0=1: runs only); journal scripts log to `/media/fat`, not `/tmp` | – |

Builds (x1 = 0270 + 0274 + 0275): product `d39bd650`, lock-step `0276317a`, prof `158fe6fc`; rebuilt byte-identical
after the renumber.

### Gates (x1)

| gate | result |
|---|---|
| check_series (cs1) | 11/11 + bcl/div/smc, J1-U 364, 81 warnings (= kit) |
| fpu_ieee | 60000 vectors, 0 failures |
| diffi2 (Linux JIT testelf) | **60/60 + SMC** at heat 0 and 0x80000009 |
| journal (`journal_check.sh`, ELF regenerates `33ae8164`) | PASS, 81 entries, in jit_h0, jit_hall, jit_off (0xC0=3) and lock-step |
| comparator self-test | 7/7 fields reported; clean control 3203 blocks |
| lock-step 100 M | 9.2.2 32.28 M blocks clean; 8.6 32.28 M blocks clean |
| boots | every timed boot below reached the Finder / Dock and ended in a clean Cuda POWER_DOWN (44 boots) |

### What the switches do (prof x1, to the Finder)

| | 9.2.2 | 8.6 |
|---|---:|---:|
| `icbi` reaching C, kit (§37) | 1.70 M | 1.45 M |
| `icbi` reaching C, x1 | 0.79 M | 0.15 M |
| batched runs / insns | 39.7 k / 79 k | 1 / 2 |

The filter removes 54 % (9.2.2) and 90 % (8.6) of the C calls, as §37 predicted; 16.2 has almost nothing to batch on
Mac OS 9.

### Timing

**9.2.2, MiSTer1, chain c4** (16 boots `K x1 xi xr K xr xi x1 K x1 xi xr K xr xi x1`, FINDER2 s after OF ok):

| arm | boots | mean | vs K |
|---|---|---:|---:|
| K | 91.9 (cold first boot) 88.9 89.1 89.1 | 89.75 (89.03 without the first) | – |
| x1 | 88.6 89.4 88.9 88.5 | 88.85 | −0.2 % |
| xi | 88.9 88.7 89.1 88.6 | 88.83 | −0.2 % |
| xr | 88.8 88.8 89.1 89.0 | 88.92 | −0.1 % |

**8.6, MiSTer2, chain c1** (16 boots):

| arm | boots | mean | vs K |
|---|---|---:|---:|
| K | 41.9 42.1 42.1 42.1 | 42.05 | – |
| x1 | 42.3 42.3 42.3 42.1 | 42.25 | +0.5 % |
| xi | 42.2 42.4 42.2 42.3 | 42.28 | +0.5 % |
| xr | 42.6 41.8 41.9 41.9 | 42.05 | 0 |

**OS X 10.1, MiSTer2, chains o2 + o3** (`MacOSPuma2_prof.img`, net on; 12 good boots plus o2 boot 10, lost when the
Mac's ssh to the `mister2` name hung; the rig now uses the IP with a connect timeout). Per boot, after the Dock: 200
fork / exec / `sh -c` loops in the guest, then TextEdit launched twice (`open -a`, timed until its CPU time stops
for 2 s). Dock = guest "seen Dock" moved to the board clock through a 1-s-resolution guest date, so ±1–2 s.

| arm | boots | Dock after bootr (s) | fork ms | exec ms | `sh -c` ms | TextEdit cold s | TextEdit warm s |
|---|---:|---|---|---|---|---|---|
| K | 4 | 179.0 179.4 183.6 169.7 | 36.7 37.3 37.1 46.1 | 45.0 46.1 47.1 43.7 | 204 233 216 184 | 17.97 18.26 17.03 | 16.57 16.94 15.80 |
| x1 | 3 | 179.6 180.1 179.2 | 35.2 36.2 35.2 | 46.2 44.6 44.4 | 203 204 180 | 17.73 17.35 | 16.71 (boot 9's ran into the shutdown) |
| xi | 3 | 181.9 179.2 178.2 | 36.1 36.3 37.0 | 46.4 46.2 46.8 | 211 200 207 | 17.72 17.54 17.49 | 16.58 16.50 17.45 |
| xr | 3 | 178.3 177.5 177.3 | 35.5 35.8 37.2 | 46.1 46.5 45.9 | 216 221 238 | 18.15 19.26 17.00 | 16.93 17.21 16.82 |

(K's first boot ran the loops only; the app step started with boot 2.)

Means vs K: TextEdit cold K 17.75, x1 17.54 (−1.2 %), xi 17.58 (−1.0 %), xr 18.14 (+2.2 %); warm K 16.44, x1 16.71,
xi 16.84, xr 16.99. Every range overlaps K's except x1's fork loop (35.2–36.2 vs K 36.7–46.1, ~1.5 ms), which is not a
bar measure.

### Result

| item | status | why |
|---|---|---|
| 16.1 `icbi` inline (jit/0274) | **kept in the series** (user: "Keep the patches"), **not installed** | correct on every gate; cuts the C calls 54–90 %, but no arm clears the bar (9.2.2 −0.2 %, 8.6 +0.5 %, OS X overlapping) |
| 16.2 call-out runs (jit/0275) | **kept in the series**, not installed | same; Mac OS 9 has almost no runs to batch, OS X shows nothing |
| 16.3 small DBATs | **n/a, not built** | §37: one small-DBAT write per 10.1 boot, 0 context misses to save |

Both stay in `patches/jit` and can be turned off (cfg 0xC0 / `MACG3_JIT_OPTOFF`). The kit is not changed by this
round (it is now round 17's f6 `895b2ae2`). **Re-measure both on top of rounds 17 and 18**: once round 18 makes
loads and stores cheaper, the `icbi` exits and call-outs are a larger share of a boot.

### Follow-up (2026-12-15): f6 + 0274/0275 ("f7") gated and timed

Built from main b1dc988: round 17's kit f6 (`895b2ae2`, x1 + jit/0280–0284) with jit/0274 and jit/0275 on by default.
Product `c0173a31`, lock-step `8bd56c07`, prof `ce989c0a`; Linux test ELF `fb742de1`, lock-step test ELF `3d0917a9`.

| gate | result |
|---|---|
| check_series | 11/11 + bcl / div / smc |
| J1-U encoder, FPU oracle | 364 cases match; 60000 vectors, 0 failures; 81 warnings (= kit) |
| diffi + SMC (heat 0, 0x80000009) | 60/60, SMC rc 0, both heats |
| journal ELF tests (heat 0, all-heat, OPTOFF=3, lock-step) | 4 PASS; comparator self-test 0 failed |
| lock-step 100 M | 9.2.2 clean (32.29 M blocks), 8.6 clean |
| clean boots | 12 × 9.2.2, 12 × 8.6, 4 × OS X 10.1: all POWER_DOWN |

Timing, paired `f6 f7 f7 f6 ×3` (s16b/ab.sh, FINDER2 s after OF ok):

| OS | f6 | f7 | f7 vs f6 |
|---|---|---|---|
| 9.2.2 (MiSTer1) | 88.6 88.5 88.5 88.6 88.4 88.2 = **88.47** | 88.8 88.9 88.7 88.9 89.4 89.1 = **88.97** | **+0.56 %, ranges disjoint (slower)** |
| 8.6 (MiSTer2) | 42.0 41.9 42.8 41.9 42.2 42.1 = **42.15** | 42.4 42.4 42.3 42.3 42.2 42.3 = **42.32** | +0.4 %, overlapping |

OS X 10.1 (MiSTer2, chain o4 `f6 f7 f7 f6`, rig as above): Dock after bootr f6 179.5 / 175.2, f7 182.2 / 182.3 s
(±1–2 s; K spread 169.7–183.6 earlier, so noise); TextEdit cold f6 17.27 / 17.35, f7 17.33 / 17.61 s; warm f6 16.03 /
15.70, f7 16.49 / 16.23 s; fork / exec / `sh -c` loops the same (34.6–36.1 / 43.9–46.9 / 205–214 ms).

**Result: f7 is correct but not faster.** On top of f6 the pair costs ~0.5 s on 9.2.2 (disjoint ranges) and is
flat-to-worse on 8.6 and OS X, so it fails the bar. **Not installed**; the kit stays f6 `895b2ae2`. Both patches stay
in `patches/jit` (switchable by cfg 0xC0); re-time once round 18 lands, as above.

**Off by default (2026-12-16, user: "Do step 1, 2 & 3").** Because f7 was 0.56 % slower than f6 on 9.2.2, jit/0274
and jit/0275 moved from `patches/jit` to `patches/jit-pending`; the default series ends at jit/0284 again, the same series
as f6 (`895b2ae2`). jit/0280–0284 apply without them (f6 was built that way). To try them again, move
both back into `patches/jit` (they apply on top of 0270, before 0280).

## 40. Round 18 step 1: shadow page tables go/no-go — A9 abort and TTBR0 switch timed (2026-12-15)

Round 18 of `docs/ptolemy_plan.md` ("Round 18 onwards"), step 1 of `arm_mmu_design.md` §6: time the A9 data abort and
the TTBR0 switch on the board, then apply §37's arithmetic. Branch `claude/jit-speed18-mmu` (from main 9155d5d).
(§39 is round 16b's section on `claude/jit-speed16b`.) No product change.

### Tool

`platform/baremetal/selftest.cc` test 5 (`g3core run g3cpu_fw_selftest.bin --flavour selftest --cfg 0x88=5`, log with
`g3core log`, then `g3core stop`): installs its own vector table (VBAR, restored afterwards) whose data-abort handler
either skips the faulting load or writes the 1 MB section for DFAR into the L1 table (`dsb; isb`) and retries it.
Everything else is in the firmware's own tables: a second L1 table (copy of the first, plus an `nG` section) for the
switches. Global-timer ticks (5 ns), 100,000 iterations, min of 7, L1/L2 warm. Build `~/w/s18/st` (f6 tree + this
file), `g3cpu_fw_selftest.bin` `b819ed50`, board copy `/media/fat/macg3/s18/st18.bin`, logs `s18/r/`.

### Results (Cortex-A9 800 MHz; MiSTer2 once, MiSTer1 twice: identical to 0.01 ns)

| case | ns |
|---|---:|
| load, mapped, warm (loop baseline) | 6.25 |
| **data abort round trip** (handler counts, skips the load, `subs pc, lr`) | **87.5** (~70 cycles) |
| map by store + `dsb; isb`, load (walk), unmap (`str 0; dsb; TLBIMVAA; dsb; isb`), no fault | 138.75 |
| fault, handler maps the section, retry, unmap | 256.25 |
| ⇒ fault + fill + retry over a plain walk | **~120–140** |
| 2 × `isb` | 28.75 |
| **TTBR0 pair** (`mcr TTBR0; isb` × 2, same ASID) | **52.5** |
| TTBR0 pair + one load through each table | 60.0 |
| TTBR0 + CONTEXTIDR (ASID) pair, `isb` after each write | 168.75 |
| **TTBR0 + ASID pair, one `isb` per switch** | **117.5** |

All 1.4 M faults were counted by the handler (7 × 100,000 per faulting case).

### Go/no-go arithmetic (§37 counts; product boots 9.2.2 ~87 s, 8.6 ~42 s)

| term | 9.2.2 | 8.6 |
|---|---:|---:|
| gross: inline soft-TLB probe → `LDR` + `REV` (§29/§37 estimate, all ld/st) | ≤6–8 % | ≤6–8 % |
| **Phase A (loads only)**: loads are 70 % / 67 % of ld/st | 4.2–5.6 % | 4.0–5.4 % |
| fills × ~140 ns (compulsory 0.5 M / 0.1 M … today's 1.98 M / 0.75 M) | −0.08 … −0.32 % | −0.03 … −0.25 % |
| exits × pair (dispatcher + program + links 4.6 M / 2.1 M; 52.5 … 117.5 ns) | −0.28 … −0.62 % | −0.26 … −0.59 % |
| **net, helpers and slow paths in the host window (no switch)** | **+3.3 … +5.2 %** | **+3.2 … +5.1 %** |
| exits if every helper call and slow path also switches (41.4 M / 23.6 M) | −2.5 … −5.6 % | −2.9 … −6.6 % |
| net with switching helpers | ≈ −1 … +3 % | ≈ −2.6 … +2.5 % |

OS X 10.1: ~2,000 SR-set switches a second (§37) × 117.5 ns ≈ 0.02 %; 5.8 k context misses per boot are negligible
with generation-based flushes. The abort and switch costs do not decide OS X; its interpreted `mtmsr`/`mtsr` do.

### Verdict: narrow GO, with conditions

The ≥3 % bar is met on both 9.2.2 and 8.6 only if:
1. helper calls and the load/store slow paths run with the shadow table live (the host window mapped in both tables,
   `arm_mmu_design.md` §3.2), so only dispatcher, program-exception and link exits switch;
2. the switch keeps one ASID change per direction with one `isb` (117.5 ns pair) or, better, no ASID change at all
   (52.5 ns): host entries global, shadow entries `nG`;
3. the gross figure holds. It is §29's estimate, not a measurement: the low end (3.2–3.3 %) has no margin.

So the first build step must produce a measured number early: **18.2's real-mode shadow** (static, no abort handler)
gives the `LDR` + `REV` load path for DR = 0 code, a direct check of condition 3 on the code it covers. 18.1 (host
window + table switch, no guest change, gate: flat) is the prerequisite. Stop the shadow-table work if 18.1 costs more
than ~0.6 % or if 18.2's per-load saving, scaled to all loads, points below 3 %.

### Next

1. 18.1: host window (reserved segment 9, 12 or 13, §37) + second TTBR switched at JIT entry/exit only; helpers in the
   window. Gate: flat on 9.2.2 / 8.6 (and the §37 exit counts × 52.5–117.5 ns as the expected cost).
2. 18.2: real-mode shadow (DR = 0), loads only; measure the per-load saving.
3. Item 13 (`mtmsr`/`mtsr` inline) for OS X stays separate (`jit_speed_options.md`).

### 18.1: TTBR0 switch at every JIT exit and re-entry (jit/0285), timed

jit/0285 (`jitc_mmu.S` macro `ttbr_to`): the five exit stubs to C (`ppc_new_pc_asm`, `_rel`, program, no-FPU,
`ppc_link_asm`) write the host table to TTBR0 + `isb`; `.Ljump` writes the shadow table before `bx r0`. Helper calls
(`jitcCallMap`, `jitcLsStore_asm`, direct `blx`) do not switch. `platform/baremetal/mmu.c` builds the shadow L1 as a
copy of the host table at `G3_PT_BASE + 0x8000` (`gJitcTtbrHost` / `gJitcTtbrShadow`), so nothing changes in what is
mapped: this measures the switch cost alone. Window = the carve-out where it already is (segments 2–3), no relink.
`MACG3_JIT_NO_SHADOW` builds without it; Linux builds never have it. g1: product `a4f3f214`, ls `cf80a96f`, prof
`b904c6c2` (`~/w/s18/g1`, `build_s18.sh`).

Gates: check_series cs1 11/11 + bcl/div/smc, J1-U 364, fpu 60000/0, 81 warnings (= kit); smoke boots 9.2.2 and 8.6
clean; all 16 chain boots clean (Cuda POWER_DOWN, AXI 0). (Linux diffi does not run 0285's code; lock-step and OS X
not run: g1 is a cost probe, not a candidate.)

Chain `K g1 g1 K g1 K K g1`, K = kit f6 `895b2ae2`, FINDER2 s after OF ok:

| OS | K mean (range) | g1 mean (range) | Δ |
|---|---|---|---|
| 9.2.2 (MiSTer1) | 88.80 (88.5–89.2) | 89.38 (89.1–89.7) | **+0.58 s, +0.65 %** (ranges touch) |
| 8.6 (MiSTer2) | 42.08 (41.7–42.4) | 42.25 (41.8–42.7) | +0.18 s, +0.4 %: flat |

9.2.2's 4.6 M dispatcher / program / link exits (§37) at +0.58 s is **~125 ns per switch pair**, over twice the
selftest's 52.5 ns: in a real boot each switch also costs the refills after it (micro-TLB, branch predictor), which the
tight loop hides. The cost sits at the top of step 1's range (0.28–0.62 %), right at the stop line of ~0.6 %.

Revised Phase A net with the measured switch cost: 9.2.2 4.2–5.6 % − 0.08–0.32 % (fills) − 0.65 % = **+3.2 … +4.9 %**;
8.6 (switch flat, take 0.4 %) +3.3 … +4.9 %. Still at or above the 3 % bar at the low end only if the §29 gross holds.
Ways to cut the switch: drop it for exits that go straight back into translated code (link and `new_pc` hits that
return to a block without touching guest-EA host data), or need no TTBR at all for real-mode code (guest RAM at EA
0–256 MB lies in segments 0–0x0F where the host maps nothing but Linux RAM, which core #1 never touches: a real-mode
shadow can live in the host table itself).

### 18.2 measured first: how much time runs translated with DR = 0

From round 16's prof boots (`s16/r/922_n1_0pp1`, `86_m1_0pp1`, 2 kHz samples, each with the guest MSR), samples from
OF ok to FINDER2:

| | 9.2.2 (119.9 s, 239,800 samples) | 8.6 (56.7 s, 113,400) |
|---|---:|---:|
| translated code, DR = 1 | 59.1 % | 63.6 % |
| translated code, **DR = 0** | **11.3 %** | **2.1 %** |
| C, DR = 1 / DR = 0 | 27.5 % / 2.1 % | 33.5 % / 0.7 % |
| top DR = 0 pages | `001d3000` 6.6 %, `001cc000` 1.4 %, `001cd000`–`001df000` ~3 % | `000d0000` 1.1 %, rest ≤0.3 % |

(Translated DR = 0 code is all IR = 0 too.) Scaling §29's inline-probe share (9–12 % of all time, ~15 % of translated
time) to the DR = 0 part and taking about half of it back with a guarded direct load: **18.2's bound is ~0.8 % on
9.2.2 and ~0.15 % on 8.6.** So 18.2 can check the per-load saving only on 9.2.2, on about a ninth of the time, and
the code is shared between contexts (one translation per physical page), so a real-mode direct load still needs a
run-time guard (DR = 0 and EA below the RAM size), which eats part of the saving. Real-mode loads need no table switch
(guest RAM at EA 0–256 MB falls in VA the host table leaves unmapped), so 18.2 would not need jit/0285.

### 18.2 built, not timed (jit/0286)

jit/0286: loads translated with MSR[DR] = 0 skip the soft-TLB probe and read guest RAM through a host-table window
(`G3_RAM_VA_REAL`), guarded at run time by `(MSR & DR) | (EA of the last byte >> log2 RAM)`; jit/0285's switch off by
default (`MACG3_JIT_SHADOW_TTBR`). g2 product `89121559` built; the user went straight to 18.3, so g2 was never timed.

### 18.3: Phase A, translated loads through shadow page tables (jit/0287–0289) — dropped

**Design (jit/0287), a change to `arm_mmu_design.md` §3.1/3.2.** TTBCR.N = 3: TTBR0 translates VA below
0x20000000 (where the host maps only Linux RAM, which core #1 never touches) and TTBR1 is the host table. A shadow L1
is then 2 KB (512 entries), needs no host window, and TTBR0 + CONTEXTIDR always hold the current soft-TLB's shadow,
in C code too: no switch at JIT entry or exit (18.1's 0.65 % gone). One shadow per soft-TLB table (34): 0 = DR = 0
(static 1 MB sections, EA = PA over guest RAM), 1 = empty, 2 + 2n + PR = `gJitcAs[n].tlb[PR]`; ASID = index + 1;
shadow pages 4 KB, nG, privileged read-only, XN. Load template `lsrs r2, r0, #29; bne slow; ldr t, [r0, r2]`
(r2 = 0). A shadow miss is a data abort: `start.S` `vec_dabt` calls the weak `jitcShadowAbort(pc, DFAR, DFSR)`,
which fills from the guest MMU walk and retries the load, or resumes at the `bne` target (the old slow path: I/O,
ROM, DSI stay precise). Stores keep the soft-TLB path.

**Bugs found on the way.** g3 (`86870297`) host-faulted at JIT start on both boards: the handler read the `bne`
with a data load and BE8 code is little-endian in memory (fix: `bswap`). g4 (`1cd7d325`) host-faulted later at
fragment starts (pc `0x39798000`, `0x38d2e000`): `emitAssure` split the `bne` and the `ldr` across 4 KB code
fragments, so the handler did not recognise the load (fix: `emitAssure` before the pair).

**Results** (one boot each per build, `s18/r/*_sm*`; all clean: Cuda POWER_DOWN, AXI 0; check_series cs3/cs5/cs6
11/11 + bcl/div/smc, J1-U 364, fpu 60000/0, 81 warnings = kit). FINDER2 s after OF ok, K = kit f6 `895b2ae2`:

| build | change | 9.2.2 | 8.6 |
|---|---|---|---|
| K (same chains) | — | 88.5–88.8 | 41.7–42.2 |
| g5 `0c82ea73` | 0287 as designed | 159.2 (×1.8) | 90.7 (×2.15) |
| g6 `e6b96bf0` | EA ≥ 0x20000000 keeps the inline soft-TLB probe | 93.9 (+6.1 %) | 44.0 (+5.5 %) |
| g7 `d8c9557a` | + shadow pages independent of soft-TLB slots (0289) | 92.8 (+4.6 %) | 43.7 (+3.6 %) |

**g5: the high EAs.** Prof boot (`s18/r/922_pf_0pg5` vs `922_pf_1pK`, FINDER2 243.8 vs 119.9 s): soft-TLB fills
252.6 M vs 3.33 M. 9.2.2's hot code and much of its data are at EA 0x68xxxxxx / 0x69xxxxxx; every such load took
the slow path, which translates and refills each time (C 58.8 % vs 29.8 %: `jprof_ls` 13.0, `jitcTlbFillR` 10.5,
`jitcLsFast` 7.3, `ppc_effective_to_physical` 6.9 %). g6's template: `lsrs r2, r0, #29; beq 1f; ubfx; add;
ldr tag; [add r3]; teq; ldreq addend; 1: bne slow; ldr t, [r0, r2]` (low EAs: r2 = 0, Z set, the `bne` falls
through, so the handler's "bne right before the load" rule holds).

**g6: aborts.** Prof (`922_pf6_0pg6`, `86_pf6_*`): the whole loss is in translated-code time (9.2.2 +4.6 s,
8.6 +1.3 s), C flat, soft-TLB fills = kit. The abort handler runs with IRQs masked, so its samples land on the
retried load. Aborts 1.52 M (9.2.2) / 0.49 M (8.6): with the mirror rule a shadow page went whenever its soft-TLB
slot was refilled, including by a high-EA page with the same index, and came back through an abort.

**Measured first for g7** (jit/0288, prof-only counters, `*_cnt_0pg7c`, whole run): loads through the template
9.2.2 955 M, 31 % at EA ≥ 0x20000000 (low 663 M); 8.6 458 M, 38 % high (low 284 M). Bound with aborts gone (low
load −3 cycles, high load +1.5, ASID switch pair ~125 ns): ~1.0 % (9.2.2), ~1.1 % (8.6) to FINDER2, at the bar.

**g7 (jit/0289).** A shadow page now stays when its slot is refilled; it goes on a tlbie (its congruence class,
EA bits 12–17, in every shadow, from per-class lists of 32 pages, oldest out when full), a context reset or
retarget of segments 0–1, a write fill with another mapping, or a fill of a non-RAM page. Aborts **−73 %**
(9.2.2 1.52 M → 0.41 M, 8.6 0.49 M → 0.10 M), but FINDER2 moved only ~1 s (93.9 → 92.8 s): an abort costs about
1 µs, not the 2.7 µs g6's profile suggested. So **~3–4 s of the remaining 4–5 % on 9.2.2 is the shadow hit path
itself**, not aborts.

Where the hit path loses is measured by jit/0290 (`-DMACG3_PMU`, measurement only: A9 PMU totals of data
micro-TLB refills, data main-TLB and micro-TLB miss stall cycles, D-cache stall cycles, load/store and renamed
instructions), g7 + PMU (`g7p` `4565fa4b`) against the same tree built with the shadow off (`kp` `8d19b265`: kit load
path), one boot each, whole run (`s18/r/*_pmu_*`; FINDER2 9.2.2 93.2 vs 89.4 s, 8.6 43.8 vs 41.9 s, all clean):

| A9 PMU, whole run | 9.2.2 g7p | 9.2.2 kp | Δ | 8.6 g7p | 8.6 kp | Δ |
|---|---:|---:|---:|---:|---:|---:|
| cycles | 169.1 s | 162.8 s | **+6.26 s** | 98.7 s | 97.7 s | **+0.95 s** |
| data micro-TLB refills (0x05) | 119.3 M | 24.6 M | +94.7 M | 35.4 M | 9.1 M | +26.3 M |
| data main-TLB miss stall cycles (0x83) | 333 M | 49 M | +0.36 s | 134 M | 9 M | +0.16 s |
| data micro-TLB miss stall cycles (0x85) | 231 M | 23 M | +0.26 s | 68 M | 7 M | +0.08 s |
| D-cache dependent stall cycles (0x61) | 11.61 G | 11.75 G | −0.18 s | 4.66 G | 4.90 G | −0.29 s |
| load/store instructions (0x72) | 19.54 G | 20.22 G | −3.3 % | 10.79 G | 11.22 G | −3.8 % |
| instructions renamed (0x68) | 97.5 G | 98.0 G | −0.5 % | 76.7 G | 78.2 G | −1.9 % |

**The data TLB is not the main cost.** The shadow's 4 KB pages do multiply data micro-TLB refills by ~5 and main-TLB
miss stalls by ~7–14, but together that is 0.6 s of 9.2.2's 6.3 s (0.24 of 8.6's 0.95 s). g7 runs 3–4 % fewer
loads/stores and fewer instructions, with less D-cache stall, as designed. The rest is in costs these events do not
show: the 0.41 M aborts (~0.4 s at ~1 µs), 4.5 M TTBR0/CONTEXTIDR switches with three `isb` each (~0.5 s at §40's
~125 ns a pair, more with refills), and TLB maintenance (`dsb`; `TLBIMVA`) on 0.44 M drops; instruction-side
main-TLB / I-cache stalls and branch mispredicts after the context writes were not counted (the A9 has six event
counters; a second set, 0x82 / 0x84 / 0x60 / 0x10 / 0x0B, would place them).

**Verdict: dropped.** Three implementations, all slower than the kit; the measured-first bound was at the 1 % bar
even before the remaining loss. jit/0285–0290 and the platform pieces (`mmu.c` TTBCR.N = 3 and the 0286 window,
`memmap.h`, `start.S` `vec_dabt`: `patches/jit-pending/0285-0290-platform-shadow.diff`) are in `jit-pending/`; the
default series ends at jit/0284 (kit f6). What would be needed to make shadow tables pay: no
per-context switch on the hot path (one ASID change per context switch is 4.5 M a 9.2.2 boot), no aborts in steady
state, and coverage of all EAs (the host out of the low 2 GB, TTBR0 over 2 GB), so no load pays a second test; larger
pages would cut the data-TLB part (0.6 s). A redesign, not a round item.

**OS X 10.1 check (user's ask, 2026-12-16).** OS X switches address spaces most, so g7 (`d8c9557a`) was also run
against the kit (K, f6 `895b2ae2`) on MiSTer2 in one chain `K g7 g7 K g7 K K g7`, round 16b's rig
(`MacOSPuma2_prof.img`, kit core, net on; guest stamps from the BootStamp startup item, then guest loops over ssh:
30 s of `fork`, `exec /usr/bin/true`, `sh -c true`, and a cold and a warm TextEdit launch). Boot times are seconds
after `0 bootr`. Cell: mean [min–max], n = 4 per side. All 8 boots ended in a clean guest Shut Down (152–157 s,
Cuda POWER_DOWN).

| OS X 10.1, MiSTer2 | K | g7 | Δ |
|---|---:|---:|---:|
| kernel start (`kern.boottime`) | 21.3 [20.7–21.7] | 19.3 [18.6–19.5] | −2.1 s (disjoint) |
| auto-login (wtmp) | 152.6 [149.7–156.6] | 155.0 [152.6–158.4] | +2.4 s (overlap) |
| Dock / SystemUIServer seen by ps | 180.0 [178.5–182.9] | 182.9 [180.2–186.5] | +2.9 s, +1.6 % (overlap) |
| guest settled | 197.6 [190.7–201.7] | 204.0 [199.6–211.5] | +6.4 s (overlap) |
| `fork` | 38.2 [35.0–46.0] ms | 38.7 [38.3–39.3] ms | flat (K 35–36 ms but for one boot) |
| `exec` | 45.2 [44.6–45.9] ms | 49.0 [48.3–49.8] ms | **+8.4 % (disjoint)** |
| `sh -c` | 213.8 [201.3–240.0] ms | 242.0 [236.2–247.9] ms | +13 % (one K boot overlaps) |
| TextEdit cold launch | 17.20 [16.84–17.98] s | 18.17 [18.02–18.34] s | **+5.6 % (disjoint)** |
| TextEdit warm launch | 16.12 [15.15–17.03] s | 17.41 [17.21–17.64] s | **+8.0 % (disjoint)** |

**g7 is slower on OS X too**, by more than on the classic OSes where it matters most: process creation and app
launch, the MMU-heavy work, lose 6–13 %; boot to the Dock is +1.6 % (within noise). Only the part before the
kernel starts (Open Firmware / BootX, little address-space switching) is faster, by 2 s. This confirms the drop.
Rig and logs: Mac scratchpad `ox18/runs/s18x_<i><arm>/` (guest.txt, t0.txt, progress.txt) and `abx_x.log`; board
`/media/fat/macg3/s16b/ox/s18x_*`; boot phases by `tests/osxprof/analyse.py <rundir> --split 99`.

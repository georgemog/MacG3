# Track C J2 — ARMv7 JIT speed (started 2026-11-19)

J2 gate (PLAN.md Track C): **≥ 25 MIPS on `test_bench.elf`**. Start: the J1 JIT ran it at 2.91 MIPS as a Linux
process and 6.48 / 6.71 MIPS (LE / BE8) bare-metal on core #1, below the interpreter (6.9 Linux, 7.54 / 7.79
bare-metal), because every load/store ended the block and every branch went through the C dispatcher (timer poll,
full BAT/page-table walk, page lookup). Patches `jit/0120–`; J1 results in `docs/jit_j1.md` §7.

## Results

`test_bench.elf`, exact count 1,036,179,152 in every run, `BENCHMARK PASSED`. Linux: NeXT core, CPU0,
`taskset -c 0`, `timebase=icount`. Bare-metal: core #1, `g3core run … --image test_bench.g3gi`.

| Step | Patch | Linux JIT | core #1 LE | core #1 BE8 |
|---|---|---|---|---|
| J1 exit | `jit/0119` | 2.91 | 6.48 | 6.71 |
| SMC invalidation (correctness, no speed change expected) | `jit/0120` | — | — | — |
| same-page linking, loads/stores stay in the block | `jit/0121` | 11.19 | 23.85 | 25.88 |
| inline soft-TLB loads/stores | `jit/0122` | **27.89** | **66.86** | **66.94** |
| J2 leftovers (re-measured base, see below) | `jit/0123` | 48.6 / 55.9 / 56.0 | 66.67 / 66.18 | 66.50 / 66.54 |
| TLB for lmw/stmw, brx, ux, dcbz, FP ld/st; exact I-cache sync; IB hash; ROM | `jit/0124–0128` | **58.8 / 58.6 / 58.7** | 66.14 / 66.18 | 66.32 / 66.72 |

Gate: **met** — 66.9 MIPS bare-metal in both byte orders after `jit/0122` (2.7× the gate, above the J5 target of
60; `jit/0121` alone gave 25.88 BE8 / 23.85 LE). The bare-metal JIT is
2.1–2.3× faster than the Linux process for the same code (no `cacheflush` syscall per translation, no page
faults, `/dev/g3mem` vs carve-out RAM).

Checks after each patch: 11 ELFs generic / JIT / lock-step (Linux), 37/37 differential ELFs, `g3core run-tests`
11/11 LE and BE8, `check_series.sh last` on the build box (native 11/11, J1-U 242/242, armhf generic + JIT link,
147 warnings). Lock-step on `test_bench` with 0121 (20-minute slice on the shared board): 2.0 × 10⁸ instructions,
46.5 M blocks checked, 0 mismatches.

## jit/0120 — self-modifying code

The J1 JIT never invalidated translations. Translations are keyed by physical page; `gJitcCodePage[]` (one byte
per guest RAM page) is set while a page has translated code, and every guest RAM write
(`ppc_write_physical_*`, `ppc_dma_write`) that hits such a page drops the page's translations
(`jitcInvalidatePA`). All stores are interpreter load/store fallbacks today; freed fragments are reused only when
the dispatcher translates, so a store into the running page is safe. The inline soft-TLB stores (next step) must
take the slow path for these pages (`TLB_CODE`, `docs/jit_abi.md` §3).

## jit/0121 — linking, loads/stores in the block

- Load/store fallbacks continue in the block when the op did not change npc (no DSI/alignment exception), like
  every other fallback. After a store into the running page the stale translation may run on until the next
  dispatch; PPC only guarantees new code after `icbi` + `isync`, and both now leave through the dispatcher.
- `JITC::asmJumpRel()`: a direct `b`/`bc` to another instruction of the same page (14 words, fixed size so `bc`'s
  skip stays static). It counts the segment just run, `(pc + 4 − r8) / 4`, into `gCPU->jit_linked_ops`, where the
  pinned **r8** holds the page offset the running segment entered at (set by the dispatcher and by each link),
  compares with `jit_link_limit` and, below the limit, takes a patchable `B`. The first time the `B` points at the
  slow path: `PPC_STUB_LINK` → `ppc_link_c()` dispatches and patches the `B` to the target's native code when the
  dispatcher went to exactly that target and the site is still in a live fragment of the target's client page.
  Not patched under lock-step.
- Counting stays exact: the dispatcher adds `jit_linked_ops` to the exit-site count of the last segment
  (`gJitcEntryOfs` is now stored from r8 by every exit stub); the exit host call counts from `gJitcEntryOfs`,
  which `ppc_opc_gen_special` stores from r8. `jit_link_limit` = 4096 instructions (IRQ word, DEC, stop doorbell,
  progress line at least that often), or the instructions left before DEC passes 0 in `timebase=icount`.
- Links stay within one physical page, which keeps them valid for the life of the page's translations (destroying
  the page frees the patched code with it). An EA→PA remap of the running code page is not seen until the next
  dispatch (≤ 4096 instructions).

## jit/0122 — inline soft-TLB loads and stores

- `gJitcTlb`: 1024 direct-mapped entries `{tag_r, tag_w, addend, pad}` (16 KB), index EA bits 21:12, base pinned
  in **r10** (loaded in `ppc_start_jitc_asm`). One table for all MSR contexts instead of the four of
  `docs/jit_abi.md` §3: it is flushed when IR/DR/PR change. Invalid tag = `0xff0`: the compare value is
  `EA & ~0xff0 & ~(0xf & ~(size − 1))`, which never has bits 4–11 set, so an invalid entry never matches and a
  misaligned access (low bits set) misses.
- Fill: the interpreter's `ppc_read/write_effective_{byte,half,word}` after a successful translation, RAM pages
  only (`addend = host(pa_page) − ea_page`; a slot holds one mapping, so filling R with a different addend drops
  W and vice versa). `tag_w` is never set for pages with translated code and is purged when a page gets
  translated (SMC stays on the slow path), and never under lock-step (its RAM write log is in
  `ppc_write_physical_*`; loads are fast under lock-step too).
- Flush (`ppc_mmu_tlb_invalidate`): tlbie, tlbia, SDR1 as before, plus mtsr/mtsrin and BAT writes (were missing);
  `ppc_set_msr` and exceptions only when MSR[IR/DR/PR] change (Mac OS toggles EE often).
- Ops: lwz/lwzu/lwzx, lbz/lbzu/lbzx, lhz/lhzu/lhzx, lha/lhax, stw/stwu/stwx, stb/stbu/stbx, sth/sthu/sthx
  (~14 A32 instructions on a hit; REV/REV16 only on an LE host). Miss, misaligned, MMIO, code pages: interpreter
  fallback, which fills the TLB. Not yet: lmw/stmw, string ops, FP loads/stores, lwarx/stwcx., byte-reversed forms.
- Tests: `gen_jit_diff_elf.py --mem` adds D/X/update-form loads and stores on DATA+0x300 (some misaligned);
  `mk_jit_diff_set.sh` makes `jm_201…210`, which `run_jit_diff.sh` runs three-way: **47/47**. Lock-step on
  `test_bench` (15-minute slice): 1.0 × 10⁸ instructions, 22.8 M blocks, 0 mismatches. `check_series.sh last`:
  native 11/11, J1-U 249/249, armhf generic + JIT link, 147 warnings.

## jit/0124–0128 — J2 leftovers (2026-11-21/22)

Linux numbers above: interleaved A/B runs of the 0123 and 0128 binaries on the same board state (CPU0,
`taskset -c 0`; MacQuadra800 core on the FPGA, which shares the DDR). Absolute Linux MIPS on this board move by
±10 % with what the FPGA core and the other CPU do (0123 measured 50.5 earlier the same night, 27.9 on 2026-11-19
with the board shared), so only interleaved pairs are compared. 0123 is bimodal (48.6 or ~56), 0128 is 58.6–58.8 in
every run. Core #1 (NeXT placeholder core, cpu1 offline; the "0123" firmware is the one built at 0122, 0123 only
changed the interpreter's bcl): unchanged within noise, as expected, since test_bench runs 99.97 % same-page
links and bare-metal I-cache syncs are cheap. The 0124–0128 gains are for Linux and for code test_bench does not
have (lmw/stmw, FP, byte-reversed, indirect branches, ROM).

- **0124** soft-TLB inline for lmw/stmw (one lookup, whole range in the page, unrolled copy), l/st{w,h}brx (swap
  inverted: none on an LE host), the X-form update forms (lwzux … sthux), lhau, dcbz (tag_w, eight zero stores),
  and TLB fills in `ppc_read/write_effective_dword`. `gen_tlb_lookup()` is shared.
- **0125** FP loads/stores, address and TLB path only: MSR[FP] tested inline (clear → interpreter → FP
  unavailable); lfd/stfd move two words (8-aligned only, else the slow path); lfs/stfs call
  `jitc_lfs_helper`/`jitc_stfs_helper`, which convert exactly as `ppc_opc_lfs/stfs` (PearPC soft-FPU
  pack/unpack, FPSCR not written) at the host address. J3 may replace the helpers' bodies.
- **0126** I-cache sync of the bytes a translation wrote (pieces < 1 KB apart merged) instead of every 512-byte
  fragment of the page per new entry point, and `ppc_link_c()` patches/syncs a slot only when the B changes. The
  second one was the real Linux cost: a linked site comes back to `ppc_link_c()` every time it hits
  `jit_link_limit` (4096 instructions), so test_bench made **253,073 `cacheflush` syscalls (1.12 MB), now 200
  (108 KB)**; 75 translations, 253,058 dispatches, 0 SMC invalidations (temporary counters, not in the patch).
- **0127** indirect-branch hash `gJitcIbHash` (2048 × {EA, native}, index EA[12:2]) probed inline by
  blr/blrl, the CR-conditional blr, bctr/bctrl, b/bc to another page or absolute, the bc/bclr/bcctr interpreter
  fallbacks and the page-end fallthrough (`JITC::asmDispatchHash`, fixed 33 words; `asmDispatchRel`). Same
  counting as the same-page links (segment into `jit_linked_ops`, only below `jit_link_limit`), on a hit it sets
  r8 and `current_code_base`. Filled by the dispatcher, never under lock-step; flushed with the soft-TLB (every
  MMU-context event) and on every client-page destroy. This is the "cross-page direct branch" item too: a direct
  branch out of the page cannot be patched (the EA→PA mapping of the target may change), so it goes through the
  hash. test_bench barely uses it (99.97 % of its blocks are same-page links); Mac OS code will.
- **0128** ROM under the JIT: client pages for the ROM window (after the RAM pages, room for 8 MB), ROM reads in
  `ppc_read_physical_*`/`ppc_direct_physical_memory_handle` (as the generic core), R-only TLB entries for ROM
  pages; and the 750 boot behaviour the JIT core never got from phase1/0006–0007: exception prefix (MSR[IP]
  vectors at 0xfff00000, MSR[ME] kept, LE ← ILE), the 750 SPRs (HID0 self-clear, HID1 read-only, IABR/DABR, L2CR,
  ICTC, THRM, MMCR/PMC/SIA, SPR 944–951/959), illegal host-call opcodes and `ppc_cpu_reset_750()` in the rom
  flavour. Lock-step replays ROM code. Bare-metal `g3cpu_fw_jitrom.bin` (`make … jit`).

Tests (0128 build, Linux, board CPU0): 11/11 ELFs generic / JIT / lock-step; differential set **57/57** (the 47
before plus `jm_301…310`, `gen_jit_diff_elf.py --mem2`: every new op, lmw/stmw across a page, a checksum line of
the data and f0..f31; `run_jit_diff.sh` accepts the 31st REGS line). ROM (`beige.rom`, null bus, `timebase=icount`,
60 s): the first 20,000 bus accesses of the JIT and of the JIT lock-step build are identical to the interpreter's;
lock-step ran the ROM for 60 s with 0 mismatches.
Bare-metal (core #1): `g3core run-tests` with the 0128 firmware **11/11 LE, 11/11 BE8**; `g3cpu_fw_jitrom.bin`
(`--flavour rom --bus-trace 1000`, null bus, icount) gives the same first 1000 bus accesses as the Linux
interpreter in both byte orders (the interpreter firmware's own trace overruns the g3core log ring, a known
issue, so it is compared through the Linux run as in Phase 1b T6.1).
**Full lock-step `test_bench`** with jit/0100–0128 (Linux, CPU0, 2026-11-22 03:08–03:55): 1,036,179,152
instructions, 244,379,434 blocks, all checked, 0 skipped, **0 mismatches**, `BENCHMARK PASSED`.
`check_series.sh last` on the box: native 11/11, test_bcl, J1-U 249/249, armhf generic + JIT link, 147 warnings
(unchanged). `mk_patched_tree.sh` applies all 55 patches.

## Pitfalls found

- Build box: `rsync -a` from the Mac keeps the Mac's mtimes, so incremental `make` in a box tree skipped edited
  sources (an "SMC" binary without the SMC code). The box script now syncs with `rsync -rlD --checksum` (changed
  files get a fresh mtime). `check_series.sh` always builds from scratch.
- The firmware Makefile had no header dependencies; objects built before a `PPC_CPU_State` change were reused
  (now `-MMD`).

## Next

1. Register caching (the allocator is still stubs: every op loads and stores its GPRs through `[r11]`). This is
   now the main per-instruction cost on both platforms.
2. The rest of the Linux gap (58.7 vs 66.5 MIPS) is the memory system: guest RAM and the translation cache sit in
   4 KB pages on Linux, 1 MB sections bare-metal. Linux stays the dev/lock-step target; the product is core #1.
3. lwarx/stwcx. and the string ops (lswi/lswx/stswi/stswx) still go through the interpreter.
4. ROM boot on the `mister` bus (MacG3.rbf) under the JIT to OF `ok`, then Mac OS boot disks under the JIT.

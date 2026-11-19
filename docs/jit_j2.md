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

## Pitfalls found

- Build box: `rsync -a` from the Mac keeps the Mac's mtimes, so incremental `make` in a box tree skipped edited
  sources (an "SMC" binary without the SMC code). The box script now syncs with `rsync -rlD --checksum` (changed
  files get a fresh mtime). `check_series.sh` always builds from scratch.
- The firmware Makefile had no header dependencies; objects built before a `PPC_CPU_State` change were reused
  (now `-MMD`).

## Next

1. Soft-TLB for the remaining memory ops (lmw/stmw, FP loads/stores, byte-reversed) and the Linux gap (27.9 vs
   66.9 MIPS bare-metal: `cacheflush` syscalls per translation, see 3).
2. Inline indirect-branch hash for `blr`/`bctr` and cross-page direct branches (EA | MSR[IR] → native, sets
   `current_code_base`), flushed on any client-page destroy and on MMU changes.
3. Batched `__clear_cache`: flush only the bytes written by a translation (today every fragment of the page, per
   new entry point; one `cacheflush` syscall each on Linux).
4. Register caching (the allocator is still stubs: every op loads and stores its GPRs through `[r11]`).
5. Full lock-step run of `test_bench` with the J2 patches (2+ h on the shared board).

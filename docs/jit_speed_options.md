# JIT speed options after the Emu68 comparison (2026-12-11)

These are the speed improvements still open for `cpu_jitc_armv7`. They draw on the Emu68-A964 comparison
(`docs/Emu68 and the MacG3 PowerPC JIT a comparison.md`) and on the ranked Next lists in `docs/jit_j5.md` §29–33.

Baseline: about 88 s for Mac OS 9.2.2 to the Finder and about 43 s for 8.6, the latest figures in the comparison paper.
For reference, §30 measured kit j5 at ~94.8 s and ~46.1 s, and §31's static register map recommended m3 at −6.7 % from
there. The JIT speed campaign was stopped on 2026-12-07 by user decision, so anything below is a new
request, and most of it is a redesign.

## What does not apply

- **The "emitter approach" is already in place.** Emu68 maps each opcode in a table to an emitter that writes ARM code,
  with no intermediate representation. MacG3 works the same way: the table in `ppc_dec.cc` maps each opcode to a
  `ppc_opc_gen_*` function in `ppc_alu.cc` and its neighbours. There is nothing to adopt.
- **Running guest memory 1:1 on the A9's own MMU** (Emu68's biggest structural win) does not carry over as it is.
  AmigaOS has no MMU, so Emu68 maps its memory once and never changes the map. Mac OS and OS X need the full PowerPC
  MMU: BATs, segment registers, the hashed page table and 16 contexts. Using the A9 MMU here would mean **shadow page
  tables**, which is a major redesign rather than an impossibility (item 9).
- **The A64-to-A32 shim** is a way to port code, not to speed it up. Shimmed A64 is usually longer than the
  hand-written A32 templates.

## Ranked list

Gains are estimates from `jit_j5.md` unless marked as measured. "8.6" and "9.2.2" are Finder boot times.

| # | Improvement | Emu68 equivalent | Est. gain | Cost | Source |
|---|---|---|---|---|---|
| 1 | **Op-specialised interpreter for interpret-first blocks** (≈20 hot ops, decoded once, one tight loop) | none (translate-only) | ~2 % 9.2.2, ~4 % 8.6 | Redesign: a second interpreter to keep exact; lock-step never sees interpret-first blocks, so it needs its own exactness tests | §30 Next 2 |
| 2 | **Cheaper first-pass translator** for SMC-hit pages (translate at once, no interpret-first) | translate every block | ~1 % 8.6, would also lift JIT share to ≥99 % | Redesign; HEAT 6 instead of 8 measured +2.5 % slower, so it only pays if the translator itself gets cheaper | §32 |
| 3 | **Register allocator across blocks** (guest GPRs and CR in host registers, beyond today's XER/CR/r29/r24/r4 map) | dynamic LRU over r0–r8 | ~2–3 % 9.2.2 | Most templates, all stubs and slow paths; stores/reloads at every exit to C. All callee-saved host registers are in use (r8 budget, r10 soft-TLB, r11 `gCPU`), so one must be freed. First step: profile count of GPR/CR loads and stores by register | §29, §30 Next 1, §31 |
| 3a | Cheap variant of 3: swap XER (r4) for guest r3 in the static map | — | ≤0.5 % | Local change | §31 Next |
| 4 | **Lazy CR** (CR fields written only where a later op reads them, not after every compare or Rc=1 op) | lazy CCR | not measured; probably ≤1–2 % | Medium: liveness already exists (`ppc_liveness.h`) but CR is visible at every exit and exception | comparison paper |
| 5 | **Longer translation units** (traces across `b`/`bl`, return-address prediction at `blr`, cross-page runs) | traces with inlined BSR, 32-deep return stack, loops closed in the unit | not measured; direct exits 7.6 %, hash exits 6.1 % of time are the bucket | Redesign of the page-keyed cache and SMC invalidation (runs may not cross pages today because invalidation is per page) | comparison paper; §29 buckets |
| 6 | **VRAM mapped straight to DDR in the soft-TLB** (skip H2F → card → f2sdram on guest framebuffer access) | — | ~1–2.5 % OS X boot, ~7 % with `-v` | Ordering against the 2D engine, aperture endian modes, cache coherency with scanout. Handed to the OS X boot-speed session (`claude/osx-boot-speed`) | §32 FPGA |
| 7 | **Shared IB-hash / soft-TLB entries across contexts** with the same segment register (kernel, shared libraries) | n/a (one address space) | OS X process creation only; not a boot item | Structural | §33 |
| 8 | Fewer context resolves per fork (resolve the 16 `mtsr` on return to user once per batch) | n/a | OS X fork/exec | Medium | §33 |
| 9 | **Shadow page tables on the A9 MMU** (guest loads and stores become plain `LDR`/`STR`, with no soft-TLB probe) | 1:1 map on the A9 MMU | Not measured; est. 5–10 % net, less on OS X (soft-TLB loads and stores are 9–12 % of core #1, §29) | Largest redesign on the list. Blockers: (a) the guest can use all 4 GB of addresses, which collide with the JIT's own code, cache, tables and `gCPU`, so translated code needs its own TTBR with a switch at every exit to C, or a remapped window (no longer 1:1); (b) ARMv7 short descriptors have no hardware R/C bits, so pages start write-protected and fault on first touch; (c) `mtsr`/BAT changes rebuild or switch tables (16 `mtsr` per OS X return to user); (d) PPC Ks/Kp/PP/N vs ARM AP plus domains (DACR switch on `MSR[PR]` changes); (e) precise guest DSI from data aborts needs host-PC → guest-state tables; (f) MMIO and VRAM pages fault, costing more than today's direct soft-TLB route. Guest page-table edits are fine: PPC requires `tlbie`/`sync`, which the JIT already hooks | comparison paper; this list |

### Measured in round 13 (2026-12-11, `jit_j5.md` §34)

The user reopened the campaign for items 1, 3, 3a, 4 and 5 (`docs/jit_speed_redesign_prompt.md`). Measured
results replace the estimates above for those items; K = kit v7 `b020ecd6`, paired chains, 4 boots a side.

| # | Item | Result | 9.2.2 | 8.6 |
|---|---|---|---|---|
| 3 (step 1) | Operand-traffic profile (jit/0253, prof only) | top unmapped: LR 9.8 / r3 9.5 / r27 8.6 % (9.2.2), r3 11.2 / LR 8.6 / r5 7.6 % (8.6) of the remaining r11 traffic; top 6 ≈ 44–46 %; 13.2 M / 8.0 M exits to C per boot | | |
| 3a | r3 instead of XER in r4 (jit/0255) | **tried, flat** (XER's uses 10.7 % ≈ r3's 9.5–11.2 %); in `jit-pending` | −0.71 %, overlap | 0.0 % |
| 1 | Op-specialised interpret-first loop (jit/0256) | **accepted.** The decode table of the first try was no faster and cost cache; the time was 2.8 M per-boot MMU walks for unaligned longwords. Interpret-first time −10 %, not halved | **−1.25 %** (94.18 → 93.00 s) | **−2.1 %** (44.98 → 44.03 s) |
| 3 | Register allocator across blocks | **not started**: at §31's measured slope one more mapped register is worth ~0.3–0.4 %, four ~1 % before the cost of freeing host registers (r8, r10 are on the hottest paths) | | |
| 4 | Lazy CR | **measured, dropped**: 0.1 % of CR field writes are overwritten before a read (0.01 % of instructions) | | |
| 5 | Longer translation units | **proposal** in §34: est. 2–4 % 9.2.2, 1–3 % 8.6 (done in round 14, below) | | |

The candidate i7 (kit + jit/0256, jitrom `fc867422`, lock-step `6686803d`) passed all gates (check_series 81
warnings, diffi 60/60 + SMC, lock-step 100 M clean on 9.2.2 and 8.6, OS X within the kit's range). Cumulative:
9.2.2 −1.25 %, 8.6 −2.1 %, short of the 5 % hoped for.

### Measured in round 14 (2026-12-11/12, `jit_j5.md` §35)

Item 5 implemented on the user's ask; K = kit i7 `fc867422`, paired chain c1, 4 boots a side.

| # | Item | Result | 9.2.2 | 8.6 |
|---|---|---|---|---|
| 5 (measure) | Bound counters (jit/0258, prof) | 95 % / 94 % of direct exits are `b`/`bl`/page-end to a page mapped the same way; 86 % / 81 % of those via real mode or IBAT | | |
| 5a | Return stack at `blr` | **measured, dropped**: 76 % hits on a non-empty stack, but most `blr`s are the 68k emulator's conditional `bclr` dispatch (empty stack) | bound 0.37 % | 0.53 % |
| 5b | Traces across `b`/`bl`, real mode + IBAT (jit/0259) | **accepted**, all six gates | **−5.3 %** (92.45 → 87.55 s) | **−4.1 %** (43.78 → 42.00 s) |
| 5c | In-trace branches (jit/0260/0261) | **measured, dropped** (< 0.1 %), `jit-pending` | | |

Candidate x1 = kit + jit/0258 + jit/0259: jitrom `6586c653`, lock-step `be1d710b`. OS X within the kit's range.
Left over: ~50–80 M link exits per boot in traces' other pages (~1–1.5 % on 9.2.2) and segment-mapped traces (~0.5–1 %).

### From the Ptolemy comparison (2026-12-13, `docs/ptolemy_comparison.md`)

Ptolemy's Epicycle (PowerPC → ARM64 in a Hypervisor.framework vCPU) ships the shadow-page-table design of item 9.
None of these is measured on MacG3.

| # | Item | Ptolemy mechanism | Est. gain | First step |
|---|---|---|---|---|
| 9 (ref) | Lessons for shadow page tables | SR slots switched by TTBR0 alone; `tlbie` of a page no table maps is a no-op (per-segment page bitmap); invalidate by VA, not fresh ASIDs; generations, not `memset`, on flush; EA re-decoded from the faulting host instruction and state rebuilt from the host PC; C bit via read-only mapping; protection DSI unmaps at once | as item 9 | Read `epicycle/hvf.c` before step 1 of `arm_mmu_design.md` |
| 10 | **`icbi` inline**: nothing on the previous `icbi`'s page or on a physical page with no translated code; else queue, and leave translated code only at `isync` with a non-empty queue | `jit.c` case 982, `cm[]` byte map | ≪1 % 9.2.2 / 8.6; more on OS X (6.1 M `icbi` per 10.1 boot, §15) | Count `icbi`s on the previous page or on pages with no `xlated` bit, and the cost of a `jitcIcbiEA` call |
| 11 | Small DBATs (≤512 KB) out of the context key, handled page by page | `bat_tied_ok` | OS X only, if 10.1 moves its copy-window DBATs (Ptolemy: XNU ~10,000 times a second) | Count DBAT0/1 writes and the context switches they cause on a 10.1 boot |
| 12 | Interpreter runs: after a call-out, stay in the interpreter until >8 translatable instructions in a row (max 256) | `interp_batch` | ≤1 % | Histogram of consecutive interpreter call-out run lengths per block |

**Measured in round 16 (2026-12-13, `jit_j5.md` §37): items 10–12 not built.** `icbi`: 1.70 M (9.2.2), 1.45 M (8.6),
4.44 M (OS X to Dock), 63–99.8 % on pages with no code, whole cost ~0.4–0.55 % of a boot, filterable part ~0.25 % /
~0.35 % / ~0.4 %. Interpreter runs: batching saves 0.07–1.27 M call-outs, ≤0.13 %. Small DBATs: 10.1 writes one per
boot, 0 context misses saved. Round 18 inputs (ld/st counts, fills, exits, segments) are in §37.

**Built anyway in the round 16 follow-up (2026-12-14, `jit_j5.md` §39):** item 10 = jit/0274, item 12 = jit/0275,
both in the series, switchable (cfg 0xC0), not installed: 9.2.2 −0.2 %, 8.6 +0.5 %, OS X boot and TextEdit launch
within noise. **Rounds 17 and 18 re-time both on top** (`K x x K`, 0xC0=0 vs 3) before deciding to install or drop them.

### OS X items (2026-12-13)

Round 16 (`jit_j5.md` §37) found items 10–12 too small on OS X 10.1 as well (`icbi` ~0.3 %, no small-DBAT moves).
What OS X spends its time on instead:

| # | Item | Est. gain | First step |
|---|---|---|---|
| 13 | **`mtmsr` and `mtsr`/`mtsrin` translated inline** instead of interpreter call-outs: the common cases (`mtmsr` toggling EE/RI only; `mtsr` to a value whose context is already cached) done in the template, everything else still calls out | OS X only; 2.8 M `mtmsr` + 1.2 M `mtsr` per 10.1 boot (round 16 prof). **Round 16 update:** ≥94 % of `mtmsr` change IR/DR/PR, so an EE/RI-only fast path rarely applies; every `mtsr` changes an SR, and 98 % of the 306.7 k context resolves already hit a cached context. Only the call-out overhead is left to save: est. now <1 % | Split the call-out time by case: `mtmsr` that only changes EE/RI vs one that changes IR/DR/PR; `mtsr` hitting a cached context vs a resolve |
| 6 (OS X) | VRAM straight to DDR (above) | 1–2.5 % OS X boot | Owned by the OS X boot-speed work |
| 7, 8 (OS X) | Shared entries across contexts; one context resolve per return to user (above) | OS X fork/exec and app launch | Count context resolves per second on an app-launch workload, not just the boot |
| 9 (OS X) | Shadow page tables with **SR slots** (up to 8 SR sets, each with its own roots and ASIDs, switched by a TTBR0 write) so that OS X's 16-`mtsr` return to user does not rebuild or flush tables | Decides whether item 9 helps OS X at all (est. less than the 5–10 % on Mac OS 9 without it) | Round 16: the 10.1 boot uses 701 distinct SR sets, ~2 k context resolves/s, 5,057 misses of evicted sets. With 8 slots many switches would rebuild tables: size the slot count from the working set before committing |

OS X boot time is mostly guest CPU work (kextd, kernel threads, the startup panel; 2026-12-10), so JIT items move it
less than they move Mac OS 9. Measure OS X items on an app-launch or Xbench-style workload as well as the boot.

Not speed, but worth adding to verification: random programs against Unicorn's 750 model with ddmin (catches PearPC
bugs lock-step cannot), bare-metal tests with byte-exact journals, and lock-step gated by a pc range.

### Measured in round 17 (2026-12-14, `jit_j5.md` §38): floating point

Application speed (Speedometer), not boot time. A9 microbenchmark (`bench/fpseq.c`) of one JIT FP op: 57 ns today;
no per-op `vmsr` −10 %, + FPR cache −24 %, lazy FPSCR −63/−66 %, op alone −80 %. But FP op sequences are ~0 % of the
boots and ≤1.3 % of Speedometer's FP tests: the FP tests spent their time in `lfs`/`stfs` helpers and interpreter
slow paths instead.

| item | status | Speedometer | boots |
|---|---|---|---|
| `lfs`/`stfs` in-line (jit/0280) | **accepted** (all gates) | 8.6 FPU avg 3.05 → 4.60 (+51 %), Mix KWhetstones +9.3 %, FPU KWhetstones +10 %; 9.2.2 FPU avg +49 %, FPU KWhetstones +5 %, Mix KWhetstones in noise | flat (8.6 42.98 → 42.83 s, 9.2.2 88.83 → 89.13 s, ranges overlap) |
| FP results ±0 in-line (jit/0282, out of line in jit/0284) | **accepted** | 8.6 FPU avg +2.2 % on top of 0280 | — |
| `lswi`/`stswi` word copy (jit/0283) | **accepted** | 8.6 FPU avg +1.3 %, Dhrystones +3 %; 0282 + 0283 together FPU avg +4.3–4.5 % on both OSes, Mix KWhetstones −1 % (inside the noise) | — |
| FPR cache in `d8`–`d15` (plan item 2) | **measured, not built**: FP op sequences ≤1.3 % of the FP tests, ~0 % of boots | — | — |
| lazy FPSCR (plan item 3) | **measured, not built**: same bound | — | — |
| FPSCR → VFP set-up once per block (plan item 4) | **measured, not built**: same bound (and the per-op `vmsr` is what clears the inexact flag for exact FI) | — | — |
| directed-rounding fast paths (plan item 5) | **not built**: no non-nearest rounding seen (stfs RN≠0 only on helper path) | — | — |
| x1 KWhetstones loss (round 14) | **not found**: prof builds show the same FP-test MIPS and profile on i7 and x1; product traces-off runs inside the noise (9.2.2 Mix KWhetstones spreads ~11 % run to run) | | |
| next: single ops on double operands via round-to-odd in-line | 213 k interpreter slow paths per Run All Tests; fmadd with an inexact product 97 k | est. a few % of the FP tests | none |

### Small local items (each ≤1 %, dropped at their bounds)

- Line-map check in the inline store template, so stores into code pages that hit untranslated lines stay inline:
  −0.3 to −0.8 s on 9.2.2.
- 8 KB fragments, or a free extent per page, for far fragment switches: ≤0.4–0.5 %.
- IB hash at 15 bits instead of 14: ≤0.6 %, minus the extra D-cache misses.
- Program exceptions without the C dispatcher: ≤0.5–0.9 %.
- Per-context IB drop of a single page on `tlbie`: ≤0.5 % (OS X).
- The remaining interpreter call-outs (about 59 opcode classes still use `ppc_opc_gen_interpret`). The hot ones
  already got emitters in 0163–0252, so what is left is about 1–2 % in total.

## Ceiling

Items 1–5 combined are probably under 10 %, which is about 4 s off 8.6 and 9 s off 9.2.2. Each is weeks of work and
needs lock-step and FPU-oracle re-validation. Item 6 is the cheapest worthwhile one for OS X, and another session
already owns it.

## Suggested order if the campaign is reopened

1. Profile count of GPR/CR operand traffic by register (zero-risk, decides item 3).
2. Item 3a (≤0.5 %, local) as a warm-up on the same code.
3. Item 1 on 8.6, where interpret-first is 7–9 % of the boot.
4. Item 3 only if step 1 shows the traffic is concentrated in a few guest registers.
5. Items 4 and 5 last; both touch exits, exceptions and SMC invalidation.

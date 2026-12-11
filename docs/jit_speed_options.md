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
- **Running guest memory 1:1 on the A9's own MMU** (Emu68's biggest structural win) is not possible here. Mac OS and
  OS X need the full PowerPC MMU: BATs, segment registers, the hashed page table and 16 contexts.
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

# Prompt: MacG3 ARMv7 JIT speed redesign (for Claude Opus)

Copy everything below the line into a new Claude Code session opened at the MacG3 repository root.

---

## Role and goal

You are implementing the speed work in `docs/jit_speed_options.md` for the MacG3 MiSTer core's PowerPC JIT
(`cpu_jitc_armv7`, PearPC fork, patch series `sw/g3cpu/patches/jit/`, last patch `0252`).

The goal is shorter guest boot times on the DE10-Nano boards with **no correctness regression**. The measure is FINDER2
seconds after Open Firmware "ok": Mac OS 9.2.2 on MiSTer1 and Mac OS 8.6 vB1_10 on MiSTer2. Mac OS X 10.1 is a
secondary check and must not get slower.

**Authorization.** The JIT speed campaign was stopped on 2026-12-07 because only redesigns were left. The user has now
explicitly reopened it for the redesign items listed here. The `jit-speed-round` skill's campaign stop rule ("only
redesigns left → recommend stop") is therefore waived for these items. Every other rule in that skill still applies:
measurement, gates, item and round stop rules, and the red flags.

Merging to main, installing on the boards and pushing each still need the user's explicit OK. Ask, and don't assume.

## Read first (in this order)

1. `docs/jit_speed_options.md`: the item list, estimates and suggested order.
2. `docs/Emu68 and the MacG3 PowerPC JIT a comparison.md`: how Emu68 does lazy flags, traces and register allocation.
   Its reference clone is not in the repo; clone https://github.com/raparici/Emu68-A964 into your scratchpad if you
   need the source (MPL-2.0: keep its notices in any derived code, as `armv7asm.h` does).
3. `.claude/skills/jit-speed-round/SKILL.md`: invoke it with the Skill tool and follow its loop for every item.
4. `docs/jit_j5.md` §29–§33 (the register-allocator proposal is in §29, the static map in §31, interpret-first in
   §30/§32, process creation in §33).
5. `docs/boards.md` (board rules, `board.lock`, kit row), `HANDOFF.md`, and the last 40 lines of `.agents/progress.md`.
6. Source: `sw/g3cpu/patched/src/cpu/cpu_jitc_armv7/`, including `jitc.cc`, `jitc.h`, `ppc_dec.cc`, `ppc_alu.cc`,
   `ppc_mmu.cc`, `jitc_mmu.S`, `armv7asm.h` and `jitc_lockstep.cc`, plus `cpu/ppc_liveness.h`.

If `.codegraph/` exists, use Explore subagents for code exploration rather than `codegraph_explore` in the main
session (user's CLAUDE.md).

## Baseline and environment

- **Kit firmware:** `macg3/main/jitrom.bin` `b020ecd6` (v7 = m3 + jit/0242–0252). Its lock-step build is
  `main/jitromls_v7.bin` `b265bfd1`. Check that this is still the "Kit firmware" row of `docs/boards.md` before
  starting; if the row has changed, use the new kit and say so.
- **Branch:** `claude/jit-speed<N>-<suffix>` from main, where N is the last `jit-speedN` in `.agents/progress.md`
  plus 1. Copy the latest `sw/g3cpu/tests/sN/` (`step.sh`, `diffi.sh`, `diffi2.sh`) to a new `sM/`, plus `run_main.sh`.
- **Patches:** one numbered `jit/NNNN` patch per change, starting at `0253`, kept to the item.
- **Builds:** firmware is built with `sw/g3cpu/build_armhf.sh` and `sw/g3cpu/platform/baremetal`. Produce the
  product, lock-step (ls) and profiling (prof) builds and record each md5.
- **FPGA:** no FPGA change is expected. If one turns out to be needed, the Quartus box is
  `ssh nshearman@192.168.1.65` (one full compile at a time; see the user's CLAUDE.md).
- **Logging:** append a line to `.agents/progress.md` at every decision, result or correction.

## Work items, in order

Do them in this order. Each is one item in the skill's loop (profile → measure first → implement → A/B → gates). Each
item's stop rule applies on its own: if one is dropped or flat, record the numbers and move on.

### Phase 0: operand-traffic profile (no product change)

Add prof-only counters of guest GPR, CR, XER, LR and CTR loads and stores through `r11` (`[r11,#ofs]`), by register
and by template, plus counts of every exit to C. Run prof boots of 9.2.2 and 8.6 to FINDER2.

- **Success:** a table of the top 16 guest registers by load+store count per OS, as a share of all `r11` traffic, and
  the number of exits to C per boot. This table decides whether Phase 3 goes ahead.
- **Test:** the prof boot reaches FINDER2 with a clean Shut Down, and the counters sum to the total template count
  within 1 %.

### Phase 1: swap XER for guest r3 in the static map (item 3a)

§31 put XER in `r4` and guest r29/r24/r4 in `r5`–`r7`. Phase 0 or §31 numbers will show whether guest r3 beats XER
for `r4` (§31: r3 is 5.2–6.8 % of the remaining traffic, XER about 5.5 %). If they do, swap them. If they don't, try
the best-ranked register Phase 0 finds.

- **Success:** a real gain under the skill's rule (ranges disjoint and ≥0.5 % on 9.2.2 or ≥1 % on 8.6), with the
  other OS flat or better. An expected flat result is recorded as "tried, flat" with the numbers.
- **Test:** the correctness gates below.

### Phase 2: op-specialised interpreter for interpret-first blocks (item 1)

Interpret-first is 4 % of 9.2.2 and 7–9 % of 8.6 (§30). New entry points on pages with a self-modifying-code hit run
`HEAT` times in the PearPC interpreter before they are translated.

Write a small interpreter for those blocks:
- It covers the ~20 ops that make up most interpreted instructions; a prof count tells you which.
- Each block is decoded once into a compact form; an unknown op falls back to the existing interpreter.
- One tight loop, with no per-instruction `pc`/`npc`/`current_opc` stores unless the op reads them.

- **Success:** interpret-first time at least halved in the prof breakdown, and a real gain on 8.6 (target about −4 %),
  with 9.2.2 flat or better.
- **Test:** the correctness gates below, plus an **exactness test**, because lock-step never sees interpret-first
  blocks. Add a test mode that runs each specialised op in both the new loop and the PearPC interpreter from the same
  state and compares GPRs, CR, XER, CTR, LR, memory writes and exceptions. It must run clean for ≥100 M interpreted
  instructions on the 9.2.2 and 8.6 boots. Also add random-state unit tests for each op, including the edge cases of
  each op's carry, overflow, signed/unsigned compare and rotate/mask fields.

### Phase 3: register allocator across blocks (item 3), only if Phase 0 supports it

Go ahead only if the Phase 0 table shows the top 4–6 unmapped guest registers carry ≥30 % of the remaining `r11`
traffic. Otherwise record "not started: traffic too spread" with the table.

Free one callee-saved host register first. All of them are in use today (r8 link budget, r10 soft-TLB base, r11
`gCPU`). One option is to keep the budget in memory or in `r12` between exits; measure the cost of whatever you pick.
Then extend the static map, or move to a per-block allocator. Every way out to C, the dispatcher, exceptions, the slow
paths and the FPU and AltiVec helpers must store mapped registers back first and reload them after. Lock-step compares
state at block ends.

- **Success:** a real gain on 9.2.2 (target −2 to −3 %), with 8.6 flat or better.
- **Test:** the correctness gates below, plus a lock-step run with a debug mode that **poisons** the host copies of
  mapped registers at every exit to C. Any template that reads a stale mapped register must then diverge, and the run
  must still be clean.

### Phase 4: lazy CR (item 4)

Write a CR field only where something reads it: `bc`, `mfcr`, CR-logical ops, `mcrf`, exits, exceptions and the end
of the unit. Drop it when the next producer overwrites the same field. Use `ppc_liveness.h` for in-block liveness. At
every exit and on every exception, the full CR must be materialised.

- **Measure first:** a prof count of CR field writes that are overwritten before any read. Stop if the bound is
  under 1 %.
- **Success:** a real gain on at least one OS, with the other flat or better.
- **Test:** the correctness gates below. Also run a lock-step variant that compares CR after every instruction rather
  than only at block ends, for ≥10 M instructions per OS (slow is fine).

### Phase 5: longer translation units (item 5), proposal only

Do not implement this. Traces across `b`/`bl`, `blr` return prediction and cross-page runs would change the
page-keyed cache and per-page self-modifying-code invalidation.

Write a design section in `docs/jit_j5.md` covering:
- what changes in `ClientPage` and the fragments
- how invalidation would work when a trace spans pages
- how the return stack is checked
- the measured share of direct exits (7.6 %) and hash exits (6.1 %) that the design would remove
- a gain estimate and a cost estimate

- **Success:** the user can decide from that section alone whether to fund it.

### Out of scope

- VRAM straight to DDR: owned by the OS X boot-speed session.
- Context sharing for OS X forks (items 7–8).
- The A64-to-A32 shim.
- Shadow page tables on the A9 MMU (item 9 in `jit_speed_options.md`). They are possible but the largest redesign
  (4 GB address collision, no hardware R/C bits, context churn, precise DSI from aborts) and need their own proposal.
- The small local items (≤1 % each) in `jit_speed_options.md`. You may pick one up only if a phase's profile shows its
  count has grown past the 1 % bound.

## Correctness gates (every candidate before any timing, and again on the final set)

1. `sw/g3cpu/tests/check_series.sh` over the round's patches: passes, with no more warnings than the kit has.
2. `sM/diffi.sh` and `sM/diffi2.sh`: 60/60 plus the self-modifying-code test, at both heats.
3. One product boot each of 9.2.2 and 8.6 to FINDER2 with a clean Shut Down (Cuda POWER_DOWN, AXI 0, core #1 STOPPED).
4. FPU: inline VFP results still match the IEEE oracle (the existing oracle path must not get more mismatches than the
   kit).
5. Release gate on the final candidate: lock-step (`sw/g3cpu/tests/boot_lockstep.sh` with the candidate's `jitromls`)
   runs 100 M blocks clean on both 9.2.2 and 8.6.
6. OS X 10.1 on MiSTer2: menu bar, Dock and Shut Down times within the kit's range in a `K x x K` chain, with a clean
   Shut Down.

A gate failure is a bug. Debug it with superpowers:systematic-debugging, then fix it or drop the patch. A candidate
that failed a gate is never timed. A lock-step stop counts as pre-existing only if the kit stops in the same place, and
you must show that.

## Measurement (from the skill, restated)

- Paired, interleaved chain `K x x K x K K x`, at least 4 boots per side per OS, with the same core rbf, script and
  folder. Settings: DISK=ddr NET=0 MMIDLE=20, one `board.lock` per boot, heat 32 unless the item is about heat.
- A gain is **real** only if the candidate and kit ranges are disjoint AND the mean delta is ≥0.5 % on 9.2.2 or ≥1 % on
  8.6. Anything else is flat.
- Only compare numbers within one chain. Report each side's mean, min–max and n, and the delta in seconds and %.

## Overall success criteria

The work is done when all of these hold:

1. Phases 0–4 are each either **accepted** (real gain, all gates passed) or **dropped** (with its measure-first bound
   or flat A/B numbers recorded).
2. The final candidate passes all six correctness gates.
3. The final candidate's cumulative gain over the kit, in one chain, is reported for 9.2.2, 8.6 and OS X. The target is
   ≥5 % on 9.2.2 or 8.6 (about 4–5 s off 88 s and 2 s off 43 s); falling short is fine as long as it is reported
   honestly.
4. For two or more accepted patches, there is an attribution run (single-patch builds in one chain, or prof counters
   before and after), and every kept patch shows its own gain.
5. The Phase 5 proposal is written.
6. The write-up is done:
   - a new `docs/jit_j5.md` section (Changes, Correctness, Results tables, Profile after, a re-ranked Next)
   - `docs/jit_speed_options.md` updated with measured results in place of estimates
   - a HANDOFF item and progress lines
   - everything committed on the branch

Finish by asking the user: "Merge and install <candidate name + md5>?" Do not merge, install or push before they
answer.

## Stop and ask the user if

- Phase 0 shows the time is no longer mostly in core #1's translated code (for example disk, MMIO or guest waits).
- Two phases in a row are dropped or flat. Report and ask whether to continue.
- A change would alter guest-visible behaviour, such as an interpreter bug fix that shows up in the exactness test.
  That needs its own patch, and the user decides.
- Board time or usage is about to run out. Commit work in progress and write the state to `.agents/progress.md` first.

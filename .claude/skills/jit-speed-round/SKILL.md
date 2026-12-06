---
name: jit-speed-round
description: Use when starting or continuing a JIT speed round for the MacG3 MiSTer core (jit-speedN branch, "next JIT optimisation", "round N", working down the ranked Next list in docs/jit_j5.md), when deciding whether a JIT patch is a real gain or noise, or when deciding whether JIT speed work should stop.
argument-hint: "[round number] [kit name+md5] [jit_j5 section]"
---

# JIT speed round

One round = work the ranked Next list against the installed kit firmware, one measured item at a time, until a stop
rule fires. Goal: faster guest boots with no correctness regression.

## Setup

Arguments: `$ARGUMENTS` (round number, kit, jit_j5 section). For each one missing, derive it:
- Round number: last `jit-speedN` in `.agents/progress.md` + 1.
- Kit: "Kit firmware" row of `docs/boards.md` (name + `main/jitrom.bin` md5).
- Work list: the "Next" of the last section of `docs/jit_j5.md`.

Read first: last two sections of `docs/jit_j5.md`, `docs/boards.md` (board rules, `board.lock`), last 40 lines of
`.agents/progress.md`, `HANDOFF.md`. Branch `claude/jit-speed<N>-<suffix>` from main. Copy the latest
`sw/g3cpu/tests/sN/` (step.sh, diffi.sh, diffi2.sh) to a new `sM/`, plus `run_main.sh`. Append a progress.md line at
every decision, result or correction.

Merging, installing on the boards and pushing each need the user's explicit OK.

## Measurement rules (every step)

| Rule | Value |
|---|---|
| Primary metric | FINDER2 s after "OF ok": 9.2.2 on MiSTer1, 8.6 vB1_10 on MiSTer2, product fw |
| Secondary | OS X menu bar / Dock / Shut Down s (MiSTer2); prof-build counters |
| Conditions | same folder, script, core rbf both sides; DISK=ddr NET=0 MMIDLE=20; one board.lock per boot; heat 32 unless the item is about heat |
| Design | paired interleaved chain `K x x K x K K x` (K = kit, x = candidate), >= 4 boots per side per OS |
| Noise floor | kit spread in one chain ~0.6 s (9.2.2), ~0.5 s (8.6) |
| "Real" gain | candidate and kit ranges disjoint AND mean delta >= 0.5 % (9.2.2) / >= 1 % (8.6); else "flat" |
| Report | per side: mean, min-max, n; delta in s and % |

Comparisons are valid only inside one chain: numbers from another chain or another day are context, never evidence.

## The loop (per Next item)

| Step | Do | Success | Test |
|---|---|---|---|
| 1 Profile / re-rank | prof build of current best on 9.2.2 + 8.6 to FINDER2; bucket core #1 with `sw/g3cpu/tools/tcseq.py` (product-equivalent %, prof-only counters removed); re-rank Next | every item has a bucket share and s estimate per OS; top item's bucket >= 2 % | prof boot reaches FINDER2 + clean Shut Down; shares sum ~100 % |
| 2 Measure first | prof-only counter of exactly the case the item removes | count x cost per event = upper bound >= 1 % of 9.2.2 or 8.6; else mark "measured, dropped" with numbers, next item | counts plausible vs known totals (exits, blr hits to the Finder) |
| 3 Implement | one numbered patch `jit/NNNN`, smallest change that removes the cost; build product, ls, prof on the box | builds; md5s recorded; diff limited to the item | correctness gates below, all pass before any timing |
| 4 A/B | paired chains, 9.2.2 MiSTer1 + 8.6 MiSTer2 in parallel, then OS X `K x x K` | real gain on >= 1 OS, other flat or better; OS X within kit range, Shut Down clean | measurement rules |
| 5 Attribution (>= 2 accepted patches) | single-patch builds in one chain, or prof counters before/after | each patch shows its own gain or a stated reason to stay | dead weight removed |
| 6 Release gates | lock-step (`boot_lockstep.sh`, candidate's jitromls) | 100 M blocks clean on 9.2.2 AND 8.6; all chain boots clean; check_series + diffi re-run on final set | an intermittent stop the kit also shows = pre-existing: record, HANDOFF item, don't block |
| 7 Write up | new jit_j5.md section (Changes, Correctness, Results tables, Profile after, Next re-ranked with estimates); HANDOFF item; progress line; commit on branch | user can decide from the section alone | end by asking "Merge and install <candidate>?" |

**Correctness gates (step 3, again in step 6):**
1. `sw/g3cpu/tests/check_series.sh` over the round's patches: pass, warnings not above the kit's count.
2. `sM/diffi.sh` + `diffi2.sh`: 60/60 + SMC, both heats.
3. One product boot each of 9.2.2 and 8.6 to FINDER2, clean Shut Down (Cuda POWER_DOWN, AXI 0, core #1 STOPPED).

A gate failure is a bug: debug it systematically (superpowers:systematic-debugging), fix or drop the patch. A
candidate that failed a gate is not timed.

Step 4 flat or slower: keep the patch only if the next item needs it (say so), otherwise revert and record "tried,
flat" with the numbers.

## Stop rules

**Item** - stop when any:
- step 2 bound < 1 %
- two implementation attempts flat in step 4
- gate failure not fixed in one focused debugging pass (park in HANDOFF with evidence)

**Round** - go to steps 6-7 when any:
- candidate holds >= 3 % cumulative gain on 9.2.2 or 8.6
- three items in a row dropped or flat
- Next list exhausted
- board time or usage about to run out (commit WIP, write state to progress.md first)

**Campaign** - recommend to the user that JIT speed work stop when any:
- two consecutive rounds each < 1 % on both 9.2.2 and 8.6
- largest addressable core #1 bucket < 3 % product-equivalent and no Next item estimated >= 1 %
- profile shows remaining time outside core #1 (disk, MMIO, guest wait): JIT no longer the bottleneck
- every remaining idea needs a redesign (register allocation across blocks, new translator tier) estimated < ~5 %:
  write it up as a proposal instead of starting it

When the campaign rule fires, say so plainly with the numbers, and list what a redesign would need.

## Red flags

| Thought | Reality |
|---|---|
| "Faster than last round's kit number" | Different chain. Only paired K/x in one chain counts. |
| "Mean is 0.3 s better, ranges overlap a bit" | Flat. Record it as flat. |
| "Gates passed on the previous patch, this one is tiny" | Every timed candidate passes all three gates. |
| "Lock-step stop is probably pre-existing" | Pre-existing only if the kit stops at the same place. Show it. |
| "Gain is clear, I'll install it" | Install, merge and push wait for the user's OK. |
| "Only one compile, run two to save time" | One full Cyclone V compile at a time on the build box. |

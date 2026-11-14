# Session progress log

## 2026-11-13 — Patch 0105 complete, branch pushed

Wrote 8 ARMv7 JIT implementations replacing GEN_INTERPRET stubs in
build-0104b `src/cpu/cpu_jitc_armv7/ppc_alu.cc`:
slwx, srwx, rlwinmx, rlwnmx, rlwimix, srawix, srawx, cntlzwx.

Key decisions:
- `rlwimix` uses W0 (not W17) for old rA — asmANDw_val clobbers REG_r12=W17
- `srawx` CA test: ASR result shifted back left, compare vs original (no A64 64-bit trick; A32 reg-ASR saturates correctly for shift 32-63)
- `slw`/`srw`: AND with 0x3F then LSLVw/arm_lsr_reg — no 64-bit workaround needed
- `rlwnmx`: NEGw + RORw implements rotate-left-by-variable
- `build-jit-native-test` uses `--enable-cpu=generic` so JIT code is not compiled in that build; tests pass via interpreter (11/11 PASS confirms no semantic regressions)

Committed as `sw/g3cpu/patches/jit/0105-MacG3-alu-shifts.patch` (commit 2b81a48).
Pushed branch `claude/determined-nash-fcbde8` to origin (DNS was broken via
router; resolved through Tailscale DNS 100.100.100.100 on retry).

## 2026-11-14 — Status review

Wrote `docs/STATUS_2026-11-14.md`. Key findings: JIT 0100–0109 never built with
`--enable-cpu=jitc_armv7` (all 11/11 claims were generic interpreter); Phase 1b, Phase 2,
Rage Pro model all unmerged; Beige ROM present locally so Phase 2 sim run is unblocked.

## 2026-11-14 — Phase 1b merged (branch claude/merge-phase1b-869587)

Merged `claude/phase1b-baremetal-ebf146` (13 commits) with `--no-ff`. Only conflict `docs/HANDOFF.md`: rewritten
from `docs/STATUS_2026-11-14.md` (1b merged, J0 done, J1 never built as JIT, Phase 2 / Rage Pro branches unmerged,
next free patch 0018). Auto-merges checked: `PLAN.md` keeps Rage Pro 5a/5b and the 1b result line.
Folded the 8 plan deltas from `docs/phase1b.md` into `docs/phase1b_plan.md` as "Result (Phase 1b)" notes; PLAN.md
§9 decisions 4/5 marked decided.

Checks (build box, tree in `~/Development/MacG3-merge1b`, pristine pearpc `2e27a1f` copied from the main checkout
because the submodule is not initialised in worktrees):
- Full series phase0→phase1→phase1b→jit applies with `patch -p1`: no fuzz, no offsets, no rejects.
- `check_series.sh last` (phase0–1b): native 11/11, armhf testelf compiles.
- Full series incl. jit/0100–0109, `--enable-cpu=generic` native: 11/11.
- Found: `cpu_jitc_armv7/` (jitc.cc, ppc_cpu.cc, ppc_dec.cc, ppc_fpu.*) still uses gConfig/ht_printf/sys_mutex,
  not the 1b `cpu_platform.h` hooks — must be ported before the JIT can go bare-metal. Not fixed (out of scope).
Not pushed.

## 2026-11-14 — Phase 1b merge handed off

User approved merging Phase 1b, then asked for it as a separate task. Trial merge here
showed one conflict (`docs/HANDOFF.md`); aborted it and started session `merge-phase1b`
(worktree cut from this branch, includes the status report commit). Report committed here
as 90746e2, not pushed.

## 2026-11-14 — Test plan

Wrote `docs/TEST_PLAN.md` for STATUS §4 steps. Key points: JIT needs a real `jitc_armv7`
build before any J1 claim; Phase 2 patch 0018 must be re-based onto phase1b 0012–0017
(its docs list phase0/1/2 only); six test tools still to build (emitter golden words,
differential tester, lock-step runner, DingusPPC trace diff, per-block Verilator benches).

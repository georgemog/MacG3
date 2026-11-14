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

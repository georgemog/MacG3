# HANDOFF — continue MacG3 on another Mac / Claude account (2026-11-15)

Paste this whole document as your first message in Claude. It is self-contained. The project's own map is
`docs/HANDOFF.md` in the repo; this page only covers moving to a fresh machine or account.

## Your task

Set up a working MacG3 checkout on this machine, confirm access to the build box and the MiSTer board, then
continue with the next steps in `docs/HANDOFF.md` §6 (summarised under "Status" below). Do not redo finished work.

## Before you start — check you actually have access

Each item is independently checkable. If one fails, **stop and ask the user** — don't improvise substitutes.

1. **GitHub:** `git clone https://github.com/georgemog/MacG3.git` (private repo). `git log --oneline -1` on `main`
   should show `13d0488` or later ("J1-S3: lock-step clean over all of test_bench …").
2. **PearPC submodule:** `git submodule update --init sw/g3cpu/pearpc` → pinned at `2e27a1f`. Never modify it;
   all changes are patches in `sw/g3cpu/patches/`.
3. **Apple ROM (not in git, never commit it):** `79D68D63 - Power Mac G3 desktop.ROM`, 4 MB. On the old Mac it is
   at `MacG3/sw/ROM/` (untracked). Copy it by hand to the same place. On the board it is
   `/media/fat/macg3/p1/beige.rom`.
4. **Build box:** `ssh nshearman@192.168.1.65 true` with key auth (BatchMode). Needs this machine's SSH public key
   in the box's `~/.ssh/authorized_keys` (the old Mac used `~/.ssh/id_ed25519`). Hostname `quartus`;
   `quartus.local` and other usernames do **not** work. Same LAN or Tailscale needed.
5. **MiSTer board:** `ssh root@mister true` (DE10-Nano). Same key question as above.
6. **Verilator 5.x on the Mac** (`brew install verilator`) for the Phase 2 sim; autotools for `build_x86.sh`.
7. **Pushing:** on the old Mac pushes worked over HTTPS from the terminal; in the Claude app `gh` was not
   authenticated. Expect to push from your terminal unless you set up credentials.

## Background — what the project is

- MiSTer (DE10-Nano) core of a **Power Mac G3 Beige ("Gossamer")** with onboard **ATI Rage Pro**. Only the
  PowerPC CPU is emulated (PearPC, in software on the HPS Cortex-A9); every device is FPGA RTL. No HLE firmware.
- Product config: g3cpu runs **bare-metal on A9 core #1** (BE8); Linux + Main_MiSTer keep core #0
  (`maxcpus=1`). The Linux-process build (LE) is the dev/CI/lock-step target.
- Patch series, applied in this order on PearPC `2e27a1f`: `phase0/0001–0004` → `phase1/0005–0011` →
  `phase1b/0012–0017` → `phase2/0018–0020` → `jit/0100–0117`. Next free: phase **0021**, jit **0118**.
- Build: `sw/g3cpu/build_armhf.sh <dir>` (`CPU=jitc_armv7` for the JIT, `LOCKSTEP=1` for lock-step);
  `sw/g3cpu/tests/check_series.sh <dir> last` = apply all, native 11/11, armhf generic + JIT builds.
  Phase 2 sim: `cd sim && make && make tb`, then `PEARPC=<pristine pearpc> sw/g3cpu/build_x86.sh <dir>`.

Wrong theories already disproved — don't re-derive them:
- "`test_bench` live-locks under the JIT" — false. It was slow (2.92 MIPS) and an earlier run was killed at
  400 s. It finishes with the exact count.
- "J1 complete" in old commit messages/logs (2026-11-13) — those 11/11 results were `--enable-cpu=generic`
  builds. The first real JIT build was 2026-11-14.
- "Phase 2 sim needs the ROM, which is missing" — the ROM was there; earlier runs failed because they used the
  default `pearpc_legacy` backend. Pass `--bus-backend=verilator --rom-file=<path>`.

## Status (2026-11-15, `main` = `13d0488`)

Done and verified:

| Item | Evidence |
|---|---|
| Phase 0/1/1b | Interpreter 6.83 MIPS Linux; bare-metal 7.54 LE / 7.79 BE8; 11/11 ELFs both byte orders (`docs/phase1b.md`) |
| JIT J1 (partial) | `jitc_armv7` builds; 11/11 ELFs + `test_bench` pass under JIT; `test_bench` exact count **1,036,179,152** at 2.92 MIPS; lock-step clean over all of it (380,547,075 blocks, 0 mismatches) = J1-S3 met; 36/36 differential ELFs (`docs/jit_j1.md`) |
| Phase 2 (partial) | ROM in Verilator sim: POST pass, OF `ok` on ESCC, `printenv` shows `auto-boot? false`; 42/42 block bench; PRAM/RTC at sim level (`docs/phase2.md`) |
| Combined series check | 2026-11-14 on the build box: all patches apply, native 11/11, both armhf builds link |

Remaining (detail and briefs in `docs/HANDOFF.md` §6, tests in `docs/TEST_PLAN.md`):

| Next | What |
|---|---|
| J1-S2 | Build the JIT into the bare-metal BE8 firmware; pass `g3core run-tests` on core #1 |
| J2 | JIT is **slower** than the interpreter (2.92 vs 6.9 MIPS): block linking, inline load/store + soft-TLB, `lwarx/stwcx.`, SMC invalidation → gate ≥ 25 MIPS |
| Phase 2 P2-5 | After OF `bye`, Mac OS start code takes a DSI at EA 0 in the 68k emulator (`fff11aa8`, `lwz r21,-4(r19)`), so the boot-device search is never reached (`docs/phase2.md` §6) |
| Phase 2 P2-3 | MMIO trace diff vs DingusPPC — building DingusPPC locally needs the user's OK |
| Rage Pro model | Branch `claude/affectionate-williamson-4a8c09` (`sim/ragepro/`, 15/15 unit checks) — not on `main`; BusBackend integration + ROM driver run still to do |
| Housekeeping | Delete merged `claude/*` branches; refresh patches GNU patch applies with offsets/fuzz (phase0/0004, jit/0100, 0106, 0107) |

## Gotchas

- **Never load the MiSTer Menu core while core #1 firmware or g3mem tests run.** It silently zero-fills DDR
  0x24000000–0x3FFFFFFF (the carve-out) and hung the board twice. Check `/tmp/CORENAME`; use the NeXT core.
- **Board files only under `/media/fat/macg3/…`, never `/tmp`.** `/media/fat` is mounted `sync`: don't write
  big traces there.
- Ask the user before changing board boot config (`MiSTer.ini`, `MacG3.txt`, u-boot), rebooting, or loading a
  different core.
- The build box reported 4 cores / ~4 GB (not 6/7). No g3cpu `make -j` while a Quartus fit runs. Quartus 17.0 at
  `/opt/altera/17.0/quartus/bin/quartus_sh`.
- The repo has a **local branch named `origin`** on the old Mac; if yours does too, write
  `refs/remotes/origin/main` in git commands.
- In Claude worktrees the pearpc submodule is empty: `git -C <main checkout>/sw/g3cpu/pearpc archive 2e27a1f`.
- macOS BSD `patch` reports no fuzz where GNU `patch` (build box) does; check on the build box.
- DingusPPC is GPL-3.0: reference only, never linked or copied into GPL-2.0 PearPC code.
- Claude memory does not travel. The old Mac had three project memories, all repeated above: target
  architecture (Beige G3 + Rage Pro, CPU-only emulation, no HLE, ROM never committed), board files in
  `/media/fat/macg3`, and the Menu-core carve-out wipe.
- Session log: append an entry to `.agents/progress.md` when you decide, change or finish something.

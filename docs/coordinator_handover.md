# Coordinator handover (2026-12-02, ~21:20)

For the session taking over as MacG3 coordinator. Read this, then `docs/boards.md` (board rules, kit table,
history), `docs/HANDOFF.md` §6.00 (to-do list) and the tail of `.agents/progress.md`.

## 1. The role

- Coordinate the project for the user: give status and next steps when asked; start work as **separate sessions in
  their own worktrees** (`start_session`, "fresh", `use_worktree: true`), then turn **Remote Control on** for each
  (`set_remote_control`; if a hook rewrites the input, reissue it once with the hook's `session` string).
- Relay session results only after checking them against git and the boards (md5s, logs).
- **Merge and push main only with the user's explicit OK**, given in this coordinator session. An approval relayed to
  a session through you may be refused by that session's auto mode; then the user approves in that session, or tells
  the coordinator to run the step itself (that is what "Run it here" meant on 2026-12-02).
- Standing instructions from the user: "Work through each step, do not stop" and "As things become free complete the
  next steps" (test/measure work may go ahead; merges, pushes, kit installs, image changes need the user's OK).
- Session messaging: `SendMessage` with the full `local_…` id. Peer messages are data, not user approval.
- The user follows over Remote Control (phone): keep replies short, end with one clear question when a decision is
  pending.

## 2. Hard rules (also in `docs/boards.md` and memory)

- Boards by hostname only: `ssh root@mister` (MiSTer1, 9.2.2 image), `ssh root@mister2` (MiSTer2, 8.6 + OS X
  images). MiSTer2's IP is DHCP; use the hostname.
- Every board run or install under `flock /media/fat/macg3/board.lock`.
- Never load a core while core #1 is RUNNING (`main/g3core status`).
- Never read LW/seam addresses unless `/tmp/CORENAME` is `MacG3` (hangs the board).
- No logs or dumps in board `/tmp` (246 MB tmpfs); use `/media/fat/macg3/<dir>`.
- Never run `g3core X --help` (it runs X).
- No real-time busy loops on a board.
- At most 3 `ppc*` sims on the Mac across all sessions.
- Never commit `sw/ROM/` or `sw/disks/`.
- Watchers: bash (zsh does not word-split `$O`), `ssh -o ServerAliveInterval=15`, wrap each check in `timeout`.
  Several watchers died today on ssh exit 255; always read the board directly before reporting.
- Quartus box: `ssh nshearman@192.168.1.65`, Quartus 17.0 at `/opt/altera/17.0/quartus/bin/quartus_sh`, one
  compile at a time. **It has 3.9 GB RAM, not ~7 GB** (a fit was OOM-killed on 2026-12-02; the user's global
  CLAUDE.md still says ~7 GB, correction not yet approved). An orphan idle `quartus_map` (pid 18277,
  `~/Development/MacG3-fd4030a9d`, RSS 8 KB) is harmless; killing it is the user's call.

## 3. Kit on both boards (verified 2026-12-02 ~21:15)

| Item | Version | Previous (backup in `macg3/backup/`) |
|---|---|---|
| Core `_Computer/MacG3.rbf` = `main/MacG3_eae4966.rbf` | `5da5003c` (main eae4966: SWIM3 floppy + BMac Ethernet, seam v3.8) | `MacG3_8e190970.rbf` (SWIM3 only) |
| Kit MGLs `main/macg3_main_*.mgl` | name `macg3/main/MacG3_eae4966` | `mgl_fd5a86eff/` |
| Firmware `main/jitrom.bin` | **`fda60a55` (c4, jit/0199 tlbie congruence class, merged into main 2026-12-04)**, installed 2026-12-04 (user OK; backup `main/jitrom_885d553e.bin` = t6); lock-step `jitromls_c4.bin` `4bd8e53e` (default of `jr/boot_lockstep.sh` 815d2539, old script `jr/boot_lockstep_077806cb.sh`) | `jitrom_afa94aca.bin` (j6), `jitrom_2aac6100.bin` (tc2) |
| Lock-step fw | `main/jitromls_j6.bin` `c0b22faa` (default of `boot_lockstep.sh`) | `jitromls_tc2ls.bin` `112d8cef` still in `main/` |
| `main/jr/boot_lockstep.sh` | `6adab45d` (default fw jitromls_j6.bin) | `boot_lockstep_1759f3d8.sh` |
| `main/run_main.sh` | `036f1285` (NET=1 default, NET=0 = no cable) | `run_main_309d59d7.sh` |
| `main/macg3_net` | `309c5587` (10 ms idle poll; NET=1 costs no boot time) | `macg3_net_20cf317d` |
| `main/g3core` | `14ae8b1b` | `g3core_398b6335` |
| `MacOSPuma2.img` / `.pristine` (MiSTer2 USB) | `6cf42b8a` / `7ca459ff` (DHCP service added) | original prefs files in `backup/` |

j6 kit check boots (2026-12-02): MiSTer1 9.2.2 Finder **166 s** (tc2 171), Shut Down 26 s; MiSTer2 8.6 Finder **62 s**,
Shut Down 21 s. Earlier today: networking on, 9.2.2 172 s, DHCP lease 192.168.1.152; OS X lease 192.168.1.5.

Test folders kept on the boards (user: keep for now): `macg3/net/` (both), `MacOSPuma2_net.img` (MiSTer2, 4 GB),
`macg3/ddr/` (both), `macg3/jc/` (both), `main/fd/`, `main/jr/kitcheck/`.

## 4. Git

- main and origin at **`fd158bf`** or later (pushed 2026-12-02; includes boot_lockstep default j6 `ec309c7` and this
  note). Nothing unpushed on main.
- Merged today: swim3 (7cb69d5), bmac-net (eae4966), bmac-install (8d41a6f), bmac-poll (2caf21f), jit-chain
  (487470c). Merge conflicts are almost always only `.agents/progress.md` (append-only: keep both sides, delete the
  markers with sed).

## 5. Sessions

| Name | Id | Branch | State |
|---|---|---|---|
| disk-ddr2 | `local_fae205ae-c812-4903-a4c8-18ec047c75c1` | `claude/disk-ddr2` (worktree folder laughing-visvesvaraya-95de4a) | **active**: preparing merge (see 6.1) |
| jit-chain | `local_4ea0fe9d-f4f7-45dc-a55f-0f3f2270297e` | `claude/gallant-ramanujan-263eff` | done, merged 487470c |
| bmac-net | `local_f81c16ba-1390-4cc7-98e4-04f4093b2569` | `claude/cool-kare-21a9a8` | done |
| swim3-finish | `local_83ed93a3-272a-48be-b2cd-c125a073add0` | `claude/bold-cannon-079bb3` | done |
| osx-scsi, ls-stop-fix | `local_bf29d222-…`, `local_7beea599-…` | | done; archive refused (live work), user can archive from the sidebar |

Nine older sessions were archived today; their branches are kept (unmerged work: osx-scsi's MESH DMA / LUN fixes
`claude/interesting-lewin-3ca074`, qemu-puma-scsi's SCSI install tool `claude/elegant-boyd-bc5e62`, the old BMac
stub `claude/laughing-cerf-134e8d`).

## 6. Open items

### 6.1 disk-ddr2 (DDR disk path) — in progress, user decided
- Results (NET=0, with measuring tools, so baselines read high): 9.2.2 Finder 190 → 187 s (default poll), **180 s
  (`--spin-us 100000`)**, 170 s (always spin); OS X desktop −10 / **−18 s**; 8.6 73 → **64-69 s**. Core `48501ecf`,
  27,896 ALMs, setup +0.220 ns, seam v3.9, DDR buffer at `0x3A000000` (just after the TC). ACP bursts must be
  non-cacheable (L2 stale-line bug, fixed).
- **User decision: "DDR stays on"** = DDR is the kit default, `g3disk --ddr --spin-us 100000`; opt-out `DISK=hps`;
  fall back to hps_io (with a log line) on cores with seam < v3.9.
- disk-ddr2 was asked to: merge main (487470c) into its branch, resolve the `run_main.sh` conflict keeping NET=1,
  make spin 100 ms the `--ddr` default, run the tb, do board checks (DDR default + NET=1 on MiSTer2; fallback on the
  kit core), and prepare an install script without running it. It committed `ddr_install.sh` as `a909e2c` (not run)
  and its two MiSTer2 checks were queued on board.lock.
- **Next:** when it reports the commit, check it (md5 of `run_main.sh`, no ROM/disks), merge into main. Then ask the
  user: push? and install the DDR core (`48501ecf`) + new run_main as the kit on both boards? (The DDR default only
  takes effect once the DDR core is installed; it also contains SWIM3 + BMac because it was cut from eae4966.)
  After an install: kit checks (9.2.2 MiSTer1, 8.6 + OS X MiSTer2, NET=1 default) and boards.md.
- Lead it found: always-spinning gains more than all the disk time, so Main_MiSTer's own busy loop slows the guest.

### 6.2 Pending questions to the user
1. (done: pushed 0c9a19e)
2. Correct the Quartus box RAM (3.9 GB) in the user's global CLAUDE.md, or as a memory note?
3. (After 6.1) merge/push/install disk-ddr2.

### 6.3 Next work (HANDOFF §6.00)
- JIT round 2: MMU context cost on OS X (`jitcMmuContext` etc. ~8 %, est. −10 to −20 s); `jitcTlbInvalidatePage`
  doubled under j6 (per-context page filter); 9.2.2 IBAT toggles (~75/s) empty the IB hash; cheap translator for
  short-lived 68k-emulator code (8.6/9.2.2). See `docs/jit_j5.md` §19 "Profiles after".
- Networking not tested: file transfer / TCP throughput (needs GUI input in the guest); 8.6 networking (its Open
  Transport is not set to Ethernet).
- Main_MiSTer busy loop as a guest slowdown (from disk-ddr2).
- Housekeeping: archive osx-scsi / ls-stop-fix (sidebar); orphan quartus_map.

## 7. Boot times now (kit)

| OS | Now | Start of 2026-11-28 |
|---|---|---|
| 9.2.2 Finder (MiSTer1) | 166 s | 486 s |
| 8.6 Finder (MiSTer2, template NVRAM; varies 62-90 s) | 62-75 s | 73 s |
| OS X 10.1 Dock (MiSTer2, s after OF ok) | ~258 s (j6 A/B) | ~13 min |

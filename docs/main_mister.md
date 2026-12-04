# Main_MiSTer's busy loop and MacG3 guest speed (2026-12-03/04)

Question (coordinator, after `docs/disk_ddr.md` phase 2): Main_MiSTer spins 77–89 % of the only Linux CPU (core #0,
`maxcpus=1`) even with the disk idle, and an always-spinning `g3disk` that pushed it down to 13 % made the 9.2.2
Finder 20 s sooner. How much does Main_MiSTer's loop cost the guest on core #1, why, and what can be done?

**Short answer.** On today's kit (core `MacG3_bbb1504.rbf`, fw t6, `DISK=ddr` spin 100 ms, `NET=1`) Main_MiSTer
costs the 9.2.2 boot about **6–7 s (~4 %)**, OS X ~12 s on the menu bar, 8.6 nothing measurable. The mechanism is
memory-system interference on the shared PL310 L2 / DDR, not CPU time: a core-#0 load that stays in L1 costs
~nothing, one that streams 512 KB costs +31 s. An `LD_PRELOAD` shim for the **stock** Main_MiSTer binary
(`tools/mmprobe/mmidle.so`, v2) lets its input `poll()` sleep 20 ms while the MacG3 core is loaded and keeps it
flat out for 200 ms after each image seek. Result: **9.2.2 Finder −6.5 s** (5 paired runs: 149.3–150.2 →
142.9–143.8 s after OF `ok`), **OS X menu bar ~−12 s** (median 282 → 270 s), 8.6 unchanged (64 s), hps_io floppy /
disk unchanged (67 s), Main_MiSTer 37 % → 1–7 % of the Linux CPU. **Installed 2026-12-04 on both boards** (user
OK): kit `run_main.sh` `e9582234` with `MMIDLE=20` by default (`MMIDLE=0` = off) + `main/mmidle.so` `b0547a75`
(`docs/boards.md` §1a). Check boots after the install: 9.2.2 MiSTer1 FINDER 150 s, 8.6 MiSTer2 64 s, clean Shut
Downs, Main_MiSTer left with the shim and without the lock fd. The earlier
−20 s from always-spin was mostly `g3disk` request latency, not Main_MiSTer.

## 1. What Main_MiSTer does on the MacG3 core

- The boards run **stock** release binaries: MiSTer1 `$VER:260907` (md5 `803d2a76`, upstream `f8dc68e` "Release
  20260907"), MiSTer2 `$VER:261026` (`531f328b`). Started by `/etc/inittab` (`::sysinit:/media/fat/MiSTer &`); a
  core load forks/execs itself with `<rbf> <mgl>` and keeps its environment.
- `main.cpp`: pins itself to CPU 1 (`sched_setaffinity`; with `maxcpus=1` only CPU 0 exists, so it shares CPU 0 with
  everything), then `scheduler_run()`: two libco coroutines alternate forever, **no sleep anywhere**:
  `user_io_poll(); frame_timer(); input_poll(0); video_poll();` and `HandleUI(); OsdUpdate();`.
- `input_poll()` → `input_test()` calls `poll(pool, NUMDEV + 3 = 33, timeout)` on its 30 evdev slots + inotify +
  `/dev/MiSTer_cmd` + the LED monitor, `timeout = 0` on a core (25 ms only on the Menu core with the fb up). This is
  the only place the loop could block.
- `user_io_poll()` for an 8-bit-type core: SD status per hps_io slot (`UIO_GET_SDSTAT`) over the GPO/GPI SPI
  (`0xFF706010/14`, FPGA manager, uncached L4), keyboard/mouse/joystick forwarding, RTC, Mac SCSI family hooks.
  Image I/O (hps_io disk, floppy) is one SD request per loop pass, each with an `fseeko64` (`FileSeek`).
- Measured (`tools/mmprobe/mmprobe pmu`, `perf_event_open` works on both kernels, user + kernel counted), disk idle:

| per second | MiSTer1 (5.15) | MiSTer2 (6.18) |
|---|---|---|
| cycles | 794 M (= the whole 800 MHz CPU) | 797 M |
| instructions (A9 event 0x68) | 336 M (IPC 0.42) | 325 M |
| L1D refills / accesses | 1.35 M / 134 M | 0.73 M / 126 M |
| **L1I refills** | **7.5 M** | **13 M** |
| DMB/strongly-ordered stall cycles (0x86) | 45 M (6 %) | 18 M |
| `utime`/`stime` split | 56 % / 44 % (syscalls: the 33-fd `poll`, reads, ioctls) | |

  The loop's code (user + kernel paths of one pass) does not fit the 32 KB L1I: ~9–14 M line fills per second go to
  the shared 512 KB PL310 L2 and from there partly to DDR. For comparison, synthetic loads on core #0 at the same time
  (each sharing the CPU with Main_MiSTer): register spin 0.5 M L1I refills/s, GPI register poll 2.7 M reads/s,
  512 KB stream 12 M L1D refills/s.

## 2. A/B: what costs the guest (9.2.2, MiSTer1)

`tools/mmprobe/mmab.sh TAG MODE`: one kit boot (`run_main.sh`, OS=922, DISK=ddr, NET=1, write-through disk), MODE
applied from OF `ok` until the Finder, Main_MiSTer always resumed / restored to the stock one after. Interleaved runs,
under `board.lock` each. "FINDER" = `run_main.sh`'s lowwatch (s after boot start, polled every 5 s, so 5 s ticks);
"FINDER2" = `mmab.sh`'s own `lowmem` watcher (s after OF `ok`, 0.5 s), added for the last chain.

Exploration (2026-12-03 afternoon/evening, FINDER):

| MODE | core #0 during the boot | 9.2.2 FINDER (s) |
|---|---|---|
| `a` stock (control) | Main_MiSTer 37 %, g3disk spin the rest, 0 % idle | **156 ×11, 155** |
| `stop` Main_MiSTer SIGSTOPped | Main_MiSTer 0 %, 36 % idle | 149, 154, 154, 150, 149 |
| `ldalu` stopped + register-only spin | 100 % busy, no memory traffic | 151, 150 |
| `ldmem512` stopped + 512 KB stream (one word per line) | 100 % busy, L2 thrash | **187, 187** |
| `thr10_40` SIGSTOP 40 ms / run 10 ms | | 154 (stock), 150 (with shim) |
| `l2fe_00` PL310: CPU0 allocates in way 0 only | | **184, 174** |
| shim v1 `idle2` / `idle10` | Main_MiSTer 7 % / 1.8 %, 34–36 % idle | 154 ×4 / 153, 154 |
| shim v1 `idle20` / `idle50` | | 148, 149 ×4 / 149, 149 |
| shim v2 `idle20` | | 153, 153, 154 |

Final paired A/B (chain7, 2026-12-03 22:46–23:37, stock and v2 `idle20` alternating, 0.5 s watcher):

| run | stock FINDER2 / FINDER | v2 idle20 FINDER2 / FINDER |
|---|---|---|
| 1 | 149.6 / 161 | 143.4 / 155 |
| 2 | 150.0 / 160 | 143.0 / 154 |
| 3 | 149.9 / 161 | 143.8 / 154 |
| 4 | 150.2 / 162 | 142.9 / 154 |
| 5 | 149.3 / 161 | 143.3 / 154 |
| **mean** | **149.8** | **143.3 (−6.5 s, −4.3 %)** |

Reading:
- The paired result is clean: every shim run is 5.5–7.3 s ahead of every stock run, spread < 1 s within each group.
- The stock control drifted from 156 s (afternoon) to 160–162 s (night) on the same kit; the cause is not known
  (board temperature, DDR refresh, disk image state are candidates). Only compare runs from the same chain; the v1 vs
  v2 difference in the exploration table (148–149 vs 153–154) is that drift, not the shim version.
- **Removing Main_MiSTer saves ~5–7 s** (stop / stop + ALU spin 149–154 vs 156). Keeping core #0 100 % busy with a
  loop that touches no memory costs nothing extra (ALU 150/151): **CPU time on core #0 is not what slows the guest.**
- **Core #0 memory traffic is what slows it**: the same busy core streaming 512 KB through the L2 costs +31 s.
  Main_MiSTer sits in between (code fetches missing L1, hitting L2/DDR at ~9–14 M lines/s).
- **Restricting Linux to one L2 way makes it worse** (+18–28 s): Main_MiSTer's and Linux's lines then miss in the L2
  and go to DDR, and DDR bandwidth/latency is what the guest shares. An L2 partition that starves core #0 is the
  wrong lever; less core-#0 traffic is the right one.
- The shim gets all of the `stop` gain: with a 20 ms sleep Main_MiSTer runs ~50 passes/s, a few % of the CPU.
- Earlier "always-spin g3disk = −20 s" (`docs/disk_ddr.md` phase 2) was measured against spin 3 ms; most of it was
  `g3disk` answering requests at once, which spin 100 ms (the kit default since) already gets.

## 3. Other OSes (MiSTer2)

| | stock | shim |
|---|---|---|
| 8.6 Finder (FINDER, s) | 64, 65, 64, 64, 64, 64, 64 | v1 10 ms 64, 64, 64; v2 20 ms 64 ×5 |
| OS X 10.1 menu bar (s after OF `ok`, screenshots every 5 s, `osx_mbdock.py`) | 280, ≥278 (black frames), 280, 292, 284, 283: median **282** | v1 10 ms 270, 272, 261, 269; v2 20 ms 265\*, 276: median **270** |
| OS X Dock | 333 (one run; the others black) | 289, 290, 291, 293\*, 324 |
| fd kit (hps_io disk + floppy) 8.6 Finder | 67 | v1 2 ms **82**, v2 20 ms **67** |

\* run with the fd kit's `MacG3_swim3.rbf` (same RTL line plus SWIM3), the others with `MacG3_bbb1504.rbf`.

- 8.6 boots mostly from caches/ROM paths that the extra L2 traffic does not hit; no effect either way.
- OS X: ~12 s on the menu bar. The Dock is mostly unmeasured: Main_MiSTer screenshots after the menu bar come out
  black (cause unknown); the measured shim Docks (289–293 s) are well under the one stock Dock (333 s), but one
  stock sample is not a result.
- v1 (no seek hold) slowed the hps_io path by 15 s; v2's 200 ms hold after each `fseeko64` brings it back to stock
  (Main_MiSTer 50–100 % CPU while the image is being read, back to ~2 % after).

## 4. The shim: `tools/mmprobe/mmidle.so` (v2)

`LD_PRELOAD` library for the stock binary (no Main_MiSTer rebuild; the board's Main_MiSTer is not ours to change).
Build: `make -C sw/g3cpu/tools/mmprobe` with the linaro 6.5 cross compiler (box `~/mmbuild`).
- Wraps `poll()`: only the 33-descriptor call (`MMIDLE_NFDS`) with `timeout == 0`, only while `/tmp/CORENAME` is
  `MacG3` (`MMIDLE_CORE`, read at most once a second), only if the previous call returned no events and no image
  seek happened in the last `MMIDLE_HOLD_MS` (200): then `timeout = MMIDLE_MS` (default 20).
- Wraps `fseeko64`: every image seek (hps_io disk/floppy service) sets the hold, so image I/O runs at full speed.
- Input (keyboard, mouse, joystick, OSD keys, `/dev/MiSTer_cmd`, hotplug via inotify) wakes the loop at once: those
  are exactly the 33 descriptors. No added input latency.
- Everything else the loop does (SD status polls, OSD drawing, RTC, video) runs every ≤20 ms instead of continuously.
- Other cores, the Menu core, other `poll()` calls: unchanged. The core-load re-exec keeps the environment (checked
  in every run), so the preload survives `load_core`.
- `run_main.sh MMIDLE=<ms>` (default 20 since 2026-12-04, `0` = off): before the core load, with core #1 stopped, restarts the running
  Main_MiSTer with the same arguments under `LD_PRELOAD=$MMIDLE_SO` (default `./mmidle.so` in the kit folder), fds
  3–9 closed (never holds `board.lock`), waits for it to open `/dev/MiSTer_cmd`, falls back to the stock one if it
  does not start; keeps an already-shimmed Main_MiSTer. Tested on MiSTer1 (2026-12-03 23:37, `mmidle2.so`): Finder
  at 149 s, clean Shut Down. The shimmed Main_MiSTer stays after the script; restart Main_MiSTer for stock.
- Tools: `mmprobe` (PMU counters for a pid, synthetic core-#0 loads, SIGSTOP throttle), `mmab.sh` (A/B boot),
  `mmwrap.sh MS CMD` (run CMD under the shim, stock again after), `mmstock.sh` (restart the stock Main_MiSTer if a
  preload is found and core #1 is stopped).

## 5. Function checks with the shim

- Core loads via `/dev/MiSTer_cmd` (every run), screenshots via `/dev/MiSTer_cmd` (OS X runs), clean Shut Downs,
  network (`macg3_net`), DDR disk: normal in every shim run.
- OSD + keyboard + floppy: `fd/fdtest.sh MODE=osdswap` (8.6, MiSTer2): STEP1–3 (OSD insert, guest mount, OSD eject)
  PASS under v1 and v2; STEP4 (swap) failed with the stock Main_MiSTer too. Cause (2026-12-04): those runs used
  `fdtest.sh`'s default core `fd/MacG3_swim3` (`5587a268`, the 11-30 test core without the `5a86eff` swap fix), not
  the shim. On the kit core (`48501ecf`) with the installed shim: **7/7 PASS** (2026-12-04 08:01, guest noticed the
  swap by itself), both images `fsck_hfs` OK. `fdtest.sh` now defaults to the kit MGL's core (docs/swim3.md §6).
- hps_io disk/floppy image path: fd kit boot 67 s with v2 (= stock).

## 6. Mistakes made on the way (and the fixes in the scripts)

- `mmab.sh` restarted Main_MiSTer from inside `flock board.lock`: the new Main_MiSTer inherited the lock fd and held
  `board.lock` ~13 min (MiSTer1 board time 18:46–19:02) until killed; now fds 3–9 are closed before `setsid` and a
  check logs `WARNING` if Main_MiSTer holds the lock.
- A `run_main.sh` started while Main_MiSTer was being restarted blocked forever in `open(/dev/MiSTer_cmd)` on the
  old FIFO (the new Main_MiSTer recreates it): that run (c1_stop_1) is invalid; `mmab.sh` marks a run INVALID when
  `run_main.sh` never loaded the core.
- A check line made `mmstart` return 1, so one run (c2_idle2_2) aborted and left the shimmed Main_MiSTer running;
  the next two runs (c1_thr10_40_1, c2_l2fe_00_2) ran with the shim (listed as such above); `mmstock.sh` restored the
  stock one; `mmab.sh` now starts every run from the stock Main_MiSTer and logs which one ran.
- The "which Main_MiSTer ran" line was first written after the restore (always 0 preloads); moved before it.
- 5 s FINDER ticks hid the v1/v2 question for a while; the 0.5 s watcher plus strict pairing settled it.

## 7. Options and recommendation

1. **Shim (`mmidle.so` v2, `MMIDLE=20`)**, done here: −6.5 s on 9.2.2, ~−12 s OS X menu bar, 0 on 8.6, hps_io
   unchanged, ~90 % of the Linux CPU freed (room for g3disk, macg3_net, scripts). **Recommended.** Install = copy
   `mmidle.so` to `macg3/main` and default `MMIDLE=20` in the kit's `run_main.sh`: **done 2026-12-04, both boards**.
2. **Main_MiSTer patch**: same idea inside Main_MiSTer (e.g. when only one CPU is online, or a `MiSTer.ini` option,
   give the input `poll()` a small timeout, no timeout while hps_io requests are pending). Same effect without a
   preload, useful upstream; needs a Main_MiSTer build (upstream uses gcc 10 `arm-none-linux-gnueabihf`; the box's
   linaro 6.5 is too old).
3. **PL310 lockdown by master**: tested (Linux → 1 way): much worse. Do not starve core #0 in the L2.
4. **UIO interrupts for g3disk/macg3_net**: does not touch Main_MiSTer's cost; would cut g3disk's spins (L1-resident,
   cheap for the guest per the ALU result) and save Linux CPU. Low value for guest speed (the kernel has no UIO
   either).
5. Keep other core-#0 memory traffic off during timed guest runs: a 512 KB stream costs +20 %; big copies
   (`RESTORE=1` dd, image checks, Python frame-buffer readers) during a timed boot distort it.

Follow-ups: an OS X Dock timer that does not depend on Main_MiSTer
screenshots (VRAM reader); the stock-control drift (156 → 161 s within a day).

# Disk data path through DDR: phase 1 measurement (2026-11-30)

Backlog item `docs/HANDOFF.md` §6.00 "Disk data path through DDR". Branch `claude/disk-ddr-27a512`. Question: how
much of a boot is the `hps_io` sector transfer (Main_MiSTer moves each 512 B sector as 256 16-bit words), and so
how much would a DDR buffer + f2sdram data path save? Measured before any RTL.

## Method

- Kit core, kit fw `e509014c`, kit `run_main.sh` `4bf8db3a` (`SHUTDOWN=1`, clean Shut Down before every boot),
  fresh core load each run.
- `dd/m.sh` (`sw/g3cpu/tests/disk_measure.sh`): `run_main.sh` + `tools/dsamp.c` (200 µs poll, from OF `ok`) +
  Main_MiSTer's `utime`/`stime` and `/proc/stat` every 5 s + a screenshot every 15–30 s.
  `sw/g3cpu/tools/dreq_stats.py DIR END_S` sums `d.req` up to the Finder / Dock and fits svc = a + b·sectors.
- dsamp polls the drives' `blk_req` (LW block server status), so it sees `hps_io` requests too. Service time =
  `blk_req` up → host ack, ± one 200 µs poll. dsamp costs ~7 % of the boot (9.2.2 Finder 197–198 s with it,
  ~183 s without).
- MiSTer1: `OS=922` ×2 (SCSI ID 0, `hps_io`). MiSTer2: `OS=osx RESTORE=1 BARGS=-v` ×1 (IDE0, `hps_io`), so the
  path measured is the kit's normal one, not `g3disk`.

## Results (times from OF `ok`)

| | 9.2.2 v922a | 9.2.2 v922b | OS X 10.1 vosxa |
|---|---|---|---|
| End point | Finder 189 s | Finder 188 s | menu bar 382 s, **Dock 462 s** (shots 15 s apart) |
| Requests (writes) | 7,467 (58) | 7,436 (58) | 17,906 (1,003) |
| Sectors / MB | 66,031 / 33.8 | 64,699 / 33.1 | 101,346 / 51.9 |
| Sectors / request | 8.8 | 8.7 | 5.7 (10,900 one-sector requests, 10,491 of them in the first 60 s) |
| Request mix | 3.5 k ×16, 2.9 k ×1, 0.36 k ×8 | same | 10.9 k ×1, 4.6 k ×16, 1.9 k ×8 |
| Median service ×1 / ×8 / ×16 | 0.31 / 1.17 / 2.18 ms | 0.31 / 1.19 / 2.18 ms | 0.28 / 1.50 / 2.70 ms |
| Fit (ms) | 0.31 + 0.133·n | 0.52 + 0.132·n (a few slow ×8) | 0.26 + 0.215·n |
| **Total service** | **11.1 s (5.9 %)** | **12.4 s (6.6 %)** | **26.4 s (5.7 %)** |
| of which per-sector (fit b·sectors) | 8.8 s | 8.5 s | 21.8 s |
| Main_MiSTer CPU, whole boot | 80 % of wall | 80 % | 79 % |
| Main_MiSTer CPU, disk idle / disk > 15 % busy | 89 % / 84 % | | 85 % / 74 % |

Older clean 9.2.2 boots with dsamp (fw `59cedabd`, Finder 274–346 s): 10.3–10.7 k requests, 51–53 MB, 15–16 s
service. The current boot reads ~35 % less before the Finder (it stops earlier), so the 21.8 s of `docs/jit_j5.md`
§8 (a dirty boot with Disk First Aid) is now **~11–12 s**.

### What the numbers say

- Per-sector cost is ~0.13 ms on SCSI (3.8 MB/s) and ~0.21 ms on IDE0 (2.4 MB/s). The fixed part is 0.26–0.31 ms
  per request, about half of it the 200 µs poll quantisation, so ~0.1–0.15 ms of real request latency.
- A DDR data path removes the per-sector part (copying 8 KB into a DDR buffer and pulling it over f2sdram takes
  ~10–20 µs) and keeps the fixed part, because the request/ack handshake stays on the slow link. **Upper bound,
  assuming the guest waits on every request: ~8.5 s of 9.2.2's ~183 s (~4.7 %) and ~21 s of OS X's ~460 s to the
  Dock (~4.7 %).** disk-cow's result fits a blocking guest: `g3disk` (LW path, about twice the per-sector cost)
  made OS X ~30 s slower.
- **It would not free the Linux CPU.** Main_MiSTer uses 85–89 % of the only Linux CPU when the disk is idle and
  74–84 % while it serves sectors; its main loop spins either way. The CPU cost of `RESTORE=cow` is `g3disk`
  competing with that loop, not the transfer itself.
- `g3disk`'s LW path is slow for a related reason: `serve()` moves the data as single 32-bit strongly-ordered LW
  stores (`win[k] = buf32[k]`), so the existing LW DATA window is not a quick win either.
- An extra RTL cost: the core's only `DDRAM_*` (f2sdram) port is already taken by `macg3_fpga` (guest memory /
  video). A DDR disk path needs an arbiter on that port or a second f2sdram port in `sys/`, so it competes with guest
  memory bandwidth and timing in `clk_sys`.

## Recommendation: no-go for now (defer)

Gain ≤ ~5 % on both OSes (≤ 8.5 s on 9.2.2, ≤ 21 s on OS X), as an upper bound. Cost: days (RTL in
`macg3_hpsdisk`/`macg3_blk`, a DDR arbiter or second port, a buffer protocol, a Main_MiSTer-side or `g3disk` helper,
a core build, board A/B). It also takes no load off the Linux CPU. The JIT work still finds bigger wins per day
(jit/0168–0169: −8 % on 9.2.2, −13 % on 8.6).

The user deferred it (2026-11-30). IDE0's higher per-sector cost, the one cheaper lead, was checked the same day
(last section): it is page-cache misses, not the core.

If the DDR path is wanted anyway, measure the guest-blocking assumption first. A Finder-time A/B with an
artificially slowed `hps_io` (e.g. `g3disk` with a known per-sector delay) turns the upper bound into a real number.

## IDE0 vs SCSI per-sector cost (2026-11-30, follow-up)

The fits above give IDE0 0.215 ms/sector against SCSI 0.133 ms. `macg3_hpsdisk` routes every unit through the same
`sd_*` handshake, so a gap would have to come from Main_MiSTer, the board, or the guest's request pattern. Three more
MiSTer2 runs, with `disk_measure.sh` now also logging the USB disk's sectors read (`/proc/diskstats`):

| MiSTer2 run (to 462 s; 8.6 to the Finder) | USB read during boot | Requests / MB | Service | Fit (ms) | Median ×1 / ×2 / ×8 / ×16 (ms) | p90 ×16 |
|---|---|---|---|---|---|---|
| vosxa OS X, `RESTORE=1` (above) | — | 17.9 k / 51.9 | 26.4 s | 0.26 + 0.215·n | 0.28 / 2.08 / 1.50 / 2.49 | 5.24 |
| vosxb OS X, `RESTORE=1` (cold cache) | **94 MB** | 16.1 k / 44.3 | 23.6 s | 0.26 + 0.224·n | 0.28 / 2.17 / 1.52 / 2.59 | 5.88 |
| vosxc OS X, no restore, right after vosxb (warm) | **3 MB** | 16.4 k / 44.8 | **18.6 s** | 0.16 + 0.183·n | 0.28 / 0.61 / 1.43 / 2.31 | 2.98 |
| m86s 8.6, SCSI (same board) | 0 | 2.8 k / 11.8 | 5.0 s | 0.37 + 0.174·n | 0.32 / 0.59 / 1.14 / 2.21 | 4.60 |
| (MiSTer1 v922a 9.2.2, SCSI, warm) | — | 7.5 k / 33.8 | 11.1 s | 0.31 + 0.133·n | 0.31 / 0.30 / 1.17 / 2.18 | 3.24 |

- **The units cost the same.** A 16-sector request takes a median of 2.2–2.3 ms on IDE0 (warm), SCSI on MiSTer2 and
  SCSI on MiSTer1. The higher OS X fit came from a slow tail (p90 ≈ 5–6 ms, two-sector reads ~2 ms) of
  **page-cache misses**: the image is 4 GB on a USB disk, Linux has ~490 MB of RAM, and the `RESTORE=1` copy just
  filled the cache with other parts of the image. The cold boot read 94 MB from USB to serve 44 MB (readahead).
- Warm vs cold costs OS X **5 s of service (23.6 → 18.6 s, −21 %)**. Scripted `RESTORE=1` and `RESTORE=cow` runs, and a
  user's first boot after power-on, are all cold. 9.2.2 boots in a row stay warm.
- The fits for the MiSTer2 runs (0.17–0.22 ms/sector) are also above MiSTer1's (0.13) even when warm. The tail
  (p90) is longer there: kernel 6.18 and one Linux CPU shared by Main_MiSTer, qgate and the sampler. The medians
  agree.
- So there is no IDE-specific fix. The only lever found is warming the cache: a prefetch of the boot's ~45 MB working
  set (LBA list from a `d.req`) started at core load, while OF and BootX run. Upper bound ~5 s of OS X's ~460 s
  (~1 %), less if the prefetch competes with Main_MiSTer for the one CPU. Not worth doing on its own.
- vosxb/vosxc have no Dock times: their Main_MiSTer screenshots came out black (scaler output, not the guest).

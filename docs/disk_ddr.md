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

# Phase 2: design (2026-12-02, branch `claude/happy-kowalevski-30aec9`)

The user asked for the DDR path after all (2026-12-02). Design written before the code.

## Port: the existing F2H/ACP master, not a new f2sdram port

- The core already has an FPGA→HPS master into DDR: `macg3_acp.v` on the F2H bridge, through the A9 ACP. The DBDMA
  engine and the IRQ mirror use it (single beats, one transaction at a time; coherent: AxCACHE 1111, AxUSER 00001).
  The block engine's bursts use **AxCACHE 0000** (non-cacheable, non-bufferable), see "Ordering and coherency".
- `DDRAM_*` (the one f2sdram port in `sys/`) stays with the Rage Pro VRAM, untouched: no arbiter in front of
  `ragepro_vram.v` (an earlier change to its read handling broke 9.2.2 on the board) and no second f2sdram port in
  `sys/` (sysmem/f2sdram config, more ALMs).
- `macg3_acp` gets a third client, the block engine, with **8-beat INCR bursts** (32 B, one cache line, 32 B
  aligned, so never across a 4 KB page). Priority: the IRQ mirror first; DBDMA and the engine alternate (one DBDMA
  access, one burst) when both wait, so DBDMA (audio, the drives' own DMA) waits at most one burst and a busy DBDMA
  cannot starve the engine (the bench's back-to-back DBDMA agent did with a fixed DBDMA > engine priority). Read data is taken at one beat per two clocks
  (`rready` low on the second one: the drive buffers have one 16-bit write port).
- Bandwidth: a 16-sector request is 256 bursts. At ~0.3–0.5 µs per burst through the ACP that is ~80–130 µs, or
  ~5–8 µs per sector, against ~130–210 µs per sector over `hps_io`.

## Helper: `g3disk --ddr`, not Main_MiSTer

- Main_MiSTer is not ours to change (the kit uses the stock binary; `docs/boards.md`). The request/ack handshake stays
  on a slow link, but it is the LW block server's (`macg3_blk`, LW 0x18000), which `g3disk` already speaks. Only the
  data moves: `g3disk` no longer copies the sectors through the LW data window (single strongly-ordered 32-bit LW
  stores, ~2× slower than `hps_io`) but through the DDR buffer, and the core moves them between the buffer and the
  drive's sector buffer.
- **Fallback**: a unit is served by `g3disk` only while its LW CFG present bit is set (unchanged). Without `g3disk`
  (or after it exits: CFG = 0, DDRBASE = 0) every unit is on `hps_io` as before. A `g3disk` without `--ddr`, or a
  core without the DDR registers, uses the LW data window as before (`g3disk` checks DDRBASE reads back).

## DDR buffer

- **Host PA 0x3A000000, 64 KB** (`G3_DISKBUF_BASE` in `memmap.h`): the first free range after the carve-out
  (`G3_CARVE_END` = 0x3A000000, end of the JIT cache 0x38000000–0x39FFFFFF), below the Rage Pro VRAM
  (0x3C000000–0x3C5FFFFF). The 0x30000000–0x3BFFFFFF range is only used by other cores, never together with MacG3
  (`memmap.h` header). Guest RAM (0x28000000, up to 256 MB = up to 0x37FFFFFF), the ROM copy, mailbox and JIT cache are
  all below it. Linux never maps it (mem=511M); the firmware's page tables stop at `G3_CARVE_END`.
- Layout: unit u's slot at base + u × 0x2000 (8 KB = 16 sectors, the drives' request limit), units 0–2. Raw disk bytes
  in order (byte 0 at the lowest address), so `g3disk` can copy sectors in as read from the image. The engine
  turns LE beat `{b3,b2,b1,b0}` into buffer words `{b0,b1}`, `{b2,b3}` (as the LW data window does).

## Registers (macg3_blk, seam v3.9 = 0x00030009)

- `0x806C DDRBASE` (rw): bits 31:16 = host PA of the buffer (64 KB aligned), bit 0 = enable. Reset 0 (bridge reset).
  A core without it reads 0 there, which is how `g3disk` tells.
- `0x8070 DDRSTAT` (ro): [15:0] engine copies, [31:16] AXI error responses (both since reset, wrap).
- `ACK` (unit +0x10) with **bit 1 set** = "the read data is in my DDR slot": the engine copies `n` sectors from the slot
  into the drive buffer, then gives the one-clock `blk_ack`. Any other ACK write acks at once (old behaviour).
- **Write requests** with DDRBASE enabled: the engine copies the drive buffer into the slot as soon as the request
  arrives, and only then shows the request in `PENDING` (and REQ bit 31). `g3disk` reads the sectors from the slot,
  writes them to the image, then writes a plain ACK.
- `PENDING` hides a unit while its engine copy runs, so `g3disk` never serves a request twice.
- One engine, shared by the three units (requests are served one at a time anyway). It has priority over the LW data
  window for the drive-buffer port; a data window access while it runs reads 0 / is dropped (a `g3disk --ddr` never
  touches the window).

## Ordering and coherency

- `g3disk` maps the buffer through `/dev/mem`: outside Linux memory that is always a strongly-ordered (uncached)
  mapping on ARM (`docs/baseline.md` §2; ~59 MB/s writes, ~29 MB/s reads, so 8 KB in ~140 µs / ~280 µs). It reads the
  image into a cached bounce buffer, copies it into the slot, then `dsb sy` before the LW ACK store: the slot stores
  have reached DDR before the core can see the ACK.
- **The engine's ACP bursts must not be cacheable.** First board check (2026-12-02, rbf be31557c, AxCACHE 1111 as the
  DBDMA path): `--ata-read` against `dd` differed in scattered bytes, 32-byte-line granular, from the second request
  on. A cacheable ACP read allocates the line in the PL310 L2; the CPU's uncached stores for the next request go past
  the PL310 without updating or invalidating that line, so the next engine read hits stale data (and a cacheable
  engine write could leave a dirty line to be written back later). Fixed with AxCACHE 0000 for engine bursts
  (non-cacheable, non-bufferable: the write response comes from the memory side), so both sides are uncached and
  nothing of the buffer is ever held in L1/L2. `tb_acp_mem` counts a cacheable burst as a protocol error.
- Write requests: the engine's last write response (`bvalid`) comes back before the request shows in `PENDING`, so
  the data is in DDR before `g3disk` can see it. `g3disk` reads it uncached after reading `PENDING` (LW read → `dsb`).
- The drive buffer is only touched by the engine between the request and the ack; the drive waits for `blk_ack`.

## Failure behaviour

- `g3disk` not running / not started with `--ddr` / old core: old paths, as above.
- `g3disk` killed with SIGKILL: CFG stays set, the unit's requests wait forever (as today with the LW server).
  `run_main.sh` keeps the "no guest without its g3disk" rule of `RESTORE=cow`.
- AXI error response: counted in DDRSTAT; the copy still completes and acks (the data may be wrong). `g3disk`
  prints DDRSTAT errors in its stats line.
- Chipset reset during a copy: the engine finishes its bursts (AXI must complete) and only acks if the request is
  still there.

## Board use

`run_main.sh` gets `DISK=ddr`: `g3disk -w --ddr` serves the OS's unit (osx: IDE0, 86/922: SCSI ID 0) from the image
itself, write-through (after the `RESTORE=1` copy when asked). `KIT=<dir>` runs the script from another folder (this
work: `/media/fat/macg3/ddr/`), so the kit itself is not touched.

## Phase 2 results (2026-12-02)

Core: rbf **48501ecf** (branch `claude/disk-ddr2`, = main eae4966 + this work): **27,896 ALMs** (main 27,669),
emu setup **+0.220 ns**, hold +0.253 ns (worst hold +0.192, HDMI). A first fit (be31557c, cacheable engine bursts) was
timing-clean too but wrong on the board (above). A third fit with per-unit service counters failed timing on two seeds
(-0.748 / -0.160 ns, on existing MESH → DBDMA paths): the counters were dropped, the tested RTL is the final RTL.
`tb_blk` 17520/17520 (fails on the old RTL: no DDRBASE/engine; fails on cacheable engine bursts).

Board check without a guest (MiSTer1): `g3disk -a macos922.img --ddr` + `g3disk --ata-read` (PIO through H2F) =
`dd` of the image for 1, 17, 200, 256-sector ranges; 730 engine copies, 0 AXI errors; DDRBASE back to 0 at exit.

### A/B method

Same board, same day, both sides from `/media/fat/macg3/ddr/` with the same `run_main.sh` (kit version + `DISK=`/`KIT=`),
NET=0, no restore (warm image, write-through), SHUTDOWN=1, fresh core load per run, `dd/m.sh` (dsamp + CPU + shots):
A = kit core eae4966 (rbf 5da5003c) on `hps_io`; B = rbf 48501ecf + `g3disk -w --ddr` (nice -10). Times from boot start
(OF `ok` is ~5–6 s later). dsamp's 200 µs poll misses most B requests (they finish faster), so B service time is from
`g3disk --log` (its own part: PENDING seen → ACK).

### Results

| | A (hps_io) | B, g3disk default (spin 3 ms after a request) | B, `--spin-us 100000` | B, always spinning |
|---|---|---|---|---|
| 9.2.2 Finder (MiSTer1) | 190, 190, 190, 190 s | 187, 187, 188, 186 s (**−3 s, −1.6 %**) | 181, 180 s (**−9.5 s, −5 %**) | 171, 170 s (−20 s, −10 %) |
| OS X 10.1 first desktop shot (MiSTer2, 15 s shots) | 240–256 s ×3 | 231–247 s ×2 (~−10 s) | 221–239 s ×2 (~−18 s, −7 %) | — |
| 8.6 Finder (MiSTer2) | 72, 72, 72, 72 s | 73, 73, 68, 73 s (none) | 69, 64 s (−3…−8 s) | — |
| Main_MiSTer / g3disk CPU (9.2.2) | 77 % / — | 55 % / 24 % | 36 % / 46 % | 13 % / 71 % |
| Linux idle | 0 % | 0 % | 0 % | 0 % |

- All runs: clean Shut Down (Cuda POWER_DOWN), derr 0, 0 AXI errors (9.2.2: 11,642 engine copies per boot, 127 write
  requests; OS X ~21,200 copies, ~1,030 writes / 15,000 sectors). Host `fsck_hfs -n` of `macos922.img` after the
  write-through runs: OK. `MacOSPuma2.img` after the B runs: the same three messages as its untouched `.pristine`
  ("Incorrect number of extended attributes / Access Control Lists (1 vs 0)", "Volume header needs minor repair": the
  modern `fsck_hfs` on a 10.1 volume, which has neither), nothing else.
- Service: A spends 12.1–12.7 s (9.2.2), 11.5 s (OS X to the desktop), 4.3 s (8.6) in disk service (dsamp, fit
  0.30 ms + 0.15 ms/sector). On B, `g3disk`'s own part is 259 µs per 16-sector read and 64 µs per one-sector read
  (page-cache `pread` + uncached copy into the slot), 1.65–2.06 s per 9.2.2 boot; the engine copy adds ~85 µs per
  16 sectors.
- **The data path is no longer the limit; `g3disk`'s wake-up is.** With the default polling (100 µs nanosleep when idle,
  spin 3 ms after a request) the request often waits for `g3disk` to be scheduled, on a Linux CPU with 0 % idle
  (Main_MiSTer busy-loops). Spinning longer after a request gets most of the gain (9.2.2 −9.5 s at 100 ms) at the cost
  of Main_MiSTer CPU (77 → 36 %); always spinning starves Main_MiSTer to 13 % (OSD/input would lag).
- **Always-spin gains more than the whole disk service (−20 s vs ~12 s).** Taking CPU away from Main_MiSTer speeds the
  guest up by itself: Main_MiSTer's busy loop costs the guest time beyond the disk transfer (bus/DDR/L2 contention with
  core #1, or interference with the firmware's LW/H2F accesses). Not separated here; worth its own measurement
  (follow-up).
- The Linux CPU is not freed: Main_MiSTer drops from 77 % to 36–55 %, `g3disk` takes the difference.
- OS X screenshots go black after login (guest video mode change; phase 1 saw the same), so the OS X end point is the
  first blue-desktop shot after the "Mac OS X" startup panel, ±8 s; the startup panel itself appears 12 s earlier on B
  (116–117 s vs 128–129 s) and 7–8 s earlier again with spin 100 ms.

### Decision (user, 2026-12-02)

Merged with the DDR path **off by default** (`run_main.sh` keeps `hps_io`; `DISK=ddr` opts in), and **`--spin-us 100000`
is `g3disk --ddr`'s default** (an explicit `--spin-us` still wins). The kit core is not changed by the merge.

### Recommendation

`DISK=ddr` works and is correct on all three OSes. The gain depends on `g3disk`'s polling more than on the data path:
−1.6 % (9.2.2) with the default, −5 % (9.2.2) / −7 % (OS X) with `--spin-us 100000`. To make it the kit default, set
`--spin-us 100000` for `DISK=ddr` (or an interrupt-driven wake-up: a UIO interrupt from the core when a request arrives
would remove the polling and most of the CPU cost, at the price of a kernel-side piece). Main_MiSTer's own effect on
guest speed (always-spin: −20 s) is a separate, possibly bigger lead.

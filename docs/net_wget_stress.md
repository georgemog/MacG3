# OS X network stress test (wget, 100 MB) and the PIC DMA race

2026-12-18, MiSTer2, Mac OS X 10.1 (Puma prof image `MacOSPuma2_prof.img`),
kit core 2b948b7c (main RTL before the fix), macg3_net on eth0.
Same method as the Amiga A2065 test: repeated 100 MB `wget` pulls of
`100MB.bin` (md5 2f282b84e7e608d5852449ed940bfc51) from the tool server
(192.168.1.80), each checked by md5, with board/guest health watched.

## Tooling

- **wget 1.8.2** (GNU, 2002, last release that builds unmodified on 10.1's
  gcc 2.95 / cc) built in the guest from source fetched over the guest
  network: `configure --prefix=/Users/Shared/wg/inst` 833 s, `make` 1099 s,
  binary 198,636 bytes. Needs the 10.1 Developer Tools (installed from the CD
  image via Developer.mpkg).
- `stress.sh` (guest): `wget -O file --progress=dot:mega --tries=1
  --timeout=60`, wall time, `openssl md5`, `netstat -s -p tcp` before/after.
- `stream.sh` (guest): `wget -q -O - | openssl md5`: same pull with no disk
  writes, to separate network from g3disk/IDE.
- Board, read-only: `stalldet.py` (5 ms poll of the BMac host window at LW
  0xFF223000, RX_PUT/RX_GET/STATE, logs rx stalls > 100 ms), `bmpoll.py`
  (1 ms), `pcap.py` (AF_PACKET eth0 capture), macg3_net 60 s stats.
  Scripts and evidence: side-session-notes `wget-net/`.

## Results before the fix (kit core 2b948b7c)

| Test | Rate | md5 | Notes |
|---|---|---|---|
| Amiga A2065 reference | ~505 KB/s | 15/15 OK | 75 min continuous, zero variance |
| OS X wget to disk (ts100, ts100b) | 769-833 KB/s | 12/12 OK | runs 1-6 of each chain |
| OS X stream, no disk (st100) | 930-1066 KiB/s | 5/5 OK | runs 1-5 |
| curl, 640 MB ISO | 931 KiB/s | OK | |
| After the trip (see below) | 17-41 KB/s | OK | ping 0.1-1 s |

Healthy OS X is 1.6-2x the Amiga figure. While healthy: no wget retries, ring
full <= 106 frames over a run, core drop 9; but 71,893 TCP out-of-order
packets (~15 %) and eth0 `rx_dropped` 1746 (kernel side, before macg3_net).
With disk writes g3disk takes ~73 % of the Linux CPU.

**Every chain tripped:** ts100 and ts100b at run 7, st100 in run 6 (no disk
involved), at ~414k, 460k and 514k rx frames since boot. After the trip
throughput falls to 20-40 KB/s and stays there until the guest restarts.

## Diagnosis

- pcap: tool server sends a 32 KB window, guest is silent, ACKs come in
  bursts with gaps of 0.48/0.98/1.48/1.98 s (500 ms quantised).
- BMac poll: RX_PUT advances (core has frames), RX_GET stops (guest rx
  DBDMA not taking them) and resumes only on x.122 / x.622 s ticks: the
  OS X BMacEnet 500 ms watchdog servicing rx. So the rx DMA interrupt is gone.
- Cause, `rtl/heathrow_pic.v`: DBDMA interrupts are one-clock pulses
  (`dma2_set`) that set a latched level `dma2_lvl`, ORed into the source
  lines. In native mode (OS X, IntMode 0) an event latches on a rising edge
  only. The driver's IntClear2 write clears the event and the level bit.
  If a new rx pulse lands in the same clock as that write, the set wins:
  level stays 1, the event is cleared, no rising edge ever follows, and the
  rx DMA interrupt is dead until reset. A one-clock window per interrupt
  matches a random trip after ~0.5M frames.
- Same code path for every DBDMA source (group 1: MESH, floppy, IDE, ESCC,
  audio). In Mac OS mode the race also drops the event but heals on the
  next falling edge / NanoKernel clear-all.

## Fix (branch claude/pic-dma-race, c450c26)

Each `dma1_set` / `dma2_set` pulse is ORed into the new-event term, so a
DMA completion is an event in its own right: it survives a coincident
IntClear and still requests when the level is already high.
`sim/tb/pic/tb_pic_race.v` (iverilog): both groups, both modes, the
coincident clear+pulse case, plus a 20,000-step random pulse/clear run
checking that no pulse is left unrequested. Fixed RTL: PASS. Old RTL: fails
the coincident case in both modes and ~16k random steps.

Core build (box `MacG3-picrace`): md5 924dd139, 29,981 ALMs, setup slack
+0.392 ns, hold +0.233 ns. Tested on MiSTer2 from its own folder
(`/media/fat/macg3/picrace/picrace.mgl`, IDE 0 = MGL `index="1"`); kit
core untouched.

## Results after the fix (core 924dd139, one boot, 15:03-15:59)

| Test | Runs | Rate | md5 |
|---|---|---|---|
| Stream, no disk (fix_st) | 15 | 1125-1190 KiB/s (one run 664) | 15/15 OK |
| wget to disk (fix_ts) | 10 | 758-862 KB/s | 10/10 OK |
| wget random 100 MB from the Mac (fix_rand) | 3 | 771-806 KB/s | 3/3 OK |

- 2.13M rx frames in one boot (old core tripped by 0.41-0.51M): stalldet
  0 rx stalls > 100 ms over the whole chain.
- macg3_net: tx 599,011, rx 2,128,957, ring full 14, core drop 0.
- Guest TCP: 0 retransmit timeouts, 0 data packets retransmitted.
- Stream rate is ~10 % up on the healthy pre-fix runs (930-1066 KiB/s):
  some interrupts were probably already being lost and healed by the next
  pulse before the latch-up.
- vs Amiga A2065 (~505 KB/s): 2.3x streaming, 1.6x writing to disk.

## Still open

- ~10 % of TCP segments arrive out of order (213,309 of 2,092,453) with no
  retransmit timeouts and only +1,339 eth0 `rx_dropped` on the board over
  the chain: segments are lost somewhere between the wire and the guest
  and recovered by fast retransmit. **Does not reproduce on kit core
  47b41a0f (2026-12-21, below).**
- An idle OS X guest stopped all network traffic ~25 min after the last
  test (display black, CPU heartbeat running): Energy Saver system sleep
  (confirmed 2026-12-21, below).
- Mac OS mode: the same race also dropped events there but healed on the
  next falling edge / clear-all; the fix covers it; Mac OS 8.6 boots on the combined core (see below).

## iperf (core 924dd139)

iperf 1.7.0 (2003) built in the guest (`make` 455 s, a `_warn` duplicate
symbol warning only); peer is iperf 2.2.1 on the Mac (192.168.1.28).

| Test | Result |
|---|---|
| TCP guest -> Mac, 30 s | 14.8 Mbit/s |
| TCP Mac -> guest, 30 s | 13.4 Mbit/s |
| UDP Mac -> guest 10 Mbit/s, 15 s | 10.4 Mbit/s received, 0.84 % lost |
| UDP 20 Mbit/s | 4.5 Mbit/s received, 79 % lost |
| UDP 40 Mbit/s | 5.5 Mbit/s received, 87 % lost |

The UDP loss above 10 Mbit/s is in the guest, not the network path:
macg3_net passed every frame of the 20 Mbit/s run to the core (rx +26,315,
ring full +0) and OS X counts the loss as "dropped due to full socket
buffers". The iperf 1.7 receiver is CPU-bound, and delivered throughput
falls under overload (receive livelock), as expected on a 2001 stack. (The
iperf 2 client's server report is garbled against a 1.7 server; the
figures are from the guest side.)

## Test incident

The planned Mac OS 8.6 smoke test of the fixed core did not run. At
16:13 `picrace86.mgl` was loaded while `stalldet.py` (5 ms `/dev/mem`
poll of the LW bridge) was still running: the kill had hit the nohup
wrapper's PID, and the script's "core changed" guard can't fire when the
new core is also MacG3. MiSTer2 hung (no ARP) and the user power-cycled it.
Bridge access during a core load is a known hang. Kill samplers by name
and confirm with `ps` before any load.

## Same race in two more latches: VIA IFR and MESH int_stat

A coordinator review (user: "Interrupt race fixes") found the same
lost-set pattern in two more interrupt latches. Both are fixed on this
branch (84e4b58):

- **cuda_via IFR.** T1 (ifr[6]), T2 (ifr[5]) and Cuda SR (ifr[2]) flags
  set on a via_tick were dropped when the same clock carried an ack: an IFR
  write, a T1CL/T2CL read, a T1LH write or an SR access. The bus
  assignment came later in the always block. All IFR sets and acks of a
  clock are now merged once: `ifr <= ((ifr & ~ack) | set) & ~arm`. A timer
  re-arm write (T1CH, T2CH) still clears unconditionally, because the new
  count makes an expiry of the old count stale.
- **mesh int_stat.** An InterruptStatus ack write overrode a
  CMD_DONE/EXCEPTION, and the exc bits, that the engine raised in the same
  clock: selection timeout or OK, phase mismatch, completion. The ack now
  keeps those sets. Sequence writes keep command-wins: a new command or
  ResetMesh supersedes the previous one, and the driver issues it only
  after the previous CMD_DONE.
- **Reviewed and unchanged:**
  - SWIM3 `intr` and BMac `stat` already merge as `(clr ? 0 : x) | set`.
  - ATA/ATAPI `intrq`: the status-read clear precedes the done sets in
    the block; the other clears are command start and SRST.
  - DBDMA `ok` guard: a step that collides with a CPU control write is
    redone on the next pick, not dropped.

Testbenches (iverilog, `sim/tb/pic/`; Verilator lint clean):

| Testbench | New RTL | Old RTL |
|---|---|---|
| tb_pic_race | PASS | fails coincident case, both modes |
| tb_via_ifr_race | PASS | 6/6 same-clock cases fail |
| tb_mesh_int_race | PASS | 2/2 same-clock cases fail |

### Combined core (pic2, PIC + VIA + MESH)

Box build: md5 8646d031, 29,981 ALMs. clk_sys setup +0.546 ns, worst
setup +0.394 ns (HDMI PLL), worst hold +0.155 ns (clk_sys). All above
+0.2 ns, so no seed sweep.

The MiSTer2 tests use scripted `run_main.sh` sessions started the same
way as the launcher (`/media/fat/macg3/picrace/run/ab.sh`). The board's
OSD setting 0x1550 forces "Mac OS: X", so an MGL alone can't boot 8/9.

| Test | Result |
|---|---|
| Mac OS 8.6, SCSI 0 (MESH) | Finder in 47 s (kit core: 42-48 s) |
| Mac OS 9.2.2 (MiSTer1, user OK) | Finder in 94 s (kit core: 97-107 s), with the 9.2.2 CD mounted from the SCSI CD-ROM (MESH); `macos922.img` with the launcher's own settings. MiSTer2's only 9.2.2 image (`old/macos922_osd.img`) hangs at "Starting Up" on the kit core 2b948b7c too (guest mmio flat): the image is at fault, not the core |
| OS X 10.1, IDE 0 + Developer Tools ISO as SCSI CD (ID 3, MESH) | Dock |
| 3 md5 passes over every file on the SCSI CD (1184 files, 224 MB), in parallel with the wget streams | identical lists in all passes; g3disk cd 86,929 req / 1.32M sectors |
| 8 x 100 MB wget streams, in parallel with the CD passes | 8/8 md5 OK, 432-656 KiB/s (CPU shared with the CD md5) |
| Network over the boot | 637k rx frames, past the old trip point; ring full 5, core drop 0, 0 retransmit timeouts |

MiSTer1 was left at Menu with board.lock free (the coordinator asked for Menu).
The pic2 9.2.2 session was stopped hard at the Finder, as a core load
does, so the next 9.2.2 boot there may run a disk check.

## Merged and installed (2026-12-19)

User "Merge and install" (no push): claude/pic-dma-race merged into main
(876b0a5). Core 8646d031 is now the kit core on both boards:
`_Computer/MacG3.rbf` (old 2b948b7c kept as `MacG3.rbf.2b948b7c`) and
`main/MacG3_8646d031.rbf` for the kit MGLs (details in `docs/boards.md`).
Launcher auto-boot check on the kit path: MiSTer1 9.2.2 Finder in 95 s,
MiSTer2 OS X 10.1 to the Dock; both shut down clean and left at Menu.

## Loose ends (2026-12-21, kit core 47b41a0f, branch claude/loose-ends-55535e)

MiSTer2, private folder `macg3/le_osx` under board.lock, kit firmware and
kit run_main.sh flow (`sw/g3cpu/tests/osxprof/runner/le_run.sh`). Guest
disk: a throwaway copy of `MacOSPuma2_prof.img` on the SD card, its rc hook
patched in place to run a polling runner (`osxprof/runner/README.md`; the
old guest ssh key is no longer on the Mac). `macg3_net` from this branch
(adds `sock drop`: frames the AF_PACKET socket drops on a full receive
buffer, which no eth0 counter shows).

### TCP out-of-order: not reproduced

Where a frame could be lost or reordered on the RX path:

- **Core BMac rx** (`rtl/bmac.v`): a 4-slot ring served strictly in order
  (`rx_get`); a posted frame waits until the guest's rx DBDMA takes it, and
  the only drop (RxMACEnable off / RXRST) is counted in RX_DROP. It cannot
  reorder or drop silently.
- **macg3_net**: one thread, frames written in socket order; ring full
  (core ring at 4) is counted. New: socket drops.
- **Linux**: eth0 `rx_dropped`, and the packet socket's receive buffer
  (`rmem_default` 180 KB, ~70 full frames; not set by macg3_net).

| Test (guest counters from `netstat -s -p tcp`) | Segments in | Out-of-order | Dup packets | Board |
|---|---|---|---|---|
| curl 100 MB -> openssl md5, 161 s | 72,772 | 0 | 0 | ring full 4 over the boot's three pulls, sock drop 0 |
| wget 1.8.2 stream 100 MB -> md5, 92 s (1.09 MB/s, the 12-19 st100 rate) | 76,060 | 0 | 0 | sock drop 0 |
| wget 100 MB to disk, 151 s | 74,059 | 0 | 0 | sock drop 0 |
| wget stream with a 1 ms `/dev/mem` sampler on the BMac window (`bmpoll_le.py`), 92 s | 75,566 | 0 | 0 | sock drop 0 |
| UDP bursts from the Mac, 40 x 1400 B back-to-back: 12,000 at 4.5 Mbit/s, 24,000 at ~13 Mbit/s | all reached macg3_net | - | - | ring full 0, sock drop 0 / 1, eth0 drops flat; the guest answered ~every datagram (ICMP unreachable) |

All md5s matched; guest `Ierrs` 0; `netstat -m` no denied requests. So on
the current core and firmware the RX path loses nothing at full TCP
rate. The 12-19 figure came from core 924dd139 (before the VIA IFR / MESH
race fixes of 8646d031) with several board-side samplers running
(stalldet 5 ms, bmpoll 1 ms, an AF_PACKET pcap) and g3disk at ~73 % CPU;
the likeliest loss point then is the packet socket, which nothing counted.
One 1 ms sampler alone does not cause it now. No fix: if it comes back,
`sock drop` in the macg3_net stats line says whether it is the socket
(then `--rcvbuf` raises SO_RCVBUFFORCE for a test).

### OS X idle sleep vs Shut Down

- Kit disk `MacOSPuma2.img` (RESTORE=cow), left idle: the guest goes to
  system sleep ~20 min after boot (stops answering ping, DBDMA counter
  frozen, CPU heartbeat on). One ADB mouse wiggle (`g3core adb mouse 8 0`,
  then -8 0) wakes it (ping back in 15 s). It slept again 5 min later.
- run_main's `guest_off` (TERM) on the sleeping guest: wiggle, power key,
  Return -> clean Shut Down (Cuda POWER_DOWN) in 32 s. So a ~25 min idle
  and system sleep do not reproduce the 15 h case of 12-19.
- 3 h idle (s7, prof copy, runner stopped): the guest went to sleep at
  ~2000 s uptime (ping down, DBDMA counter frozen, `ring full` climbing
  as broadcast frames queue) and stayed asleep 2.7 h. `guest_off` (TERM
  at 11845 s): clean Shut Down (Cuda POWER_DOWN) in 31 s. So 3 h of
  system sleep does not reproduce the 15 h case either; `guest_off`
  needs no change. Still open: only a run of 15 h+ can test it further.
- The 152-153 s prof Shut Down earlier was the test runner: it traps
  HUP/TERM, so OS X waits for its kill timeout. With the runner stopped
  (s7) the prof image shuts down in 31 s, like the kit image.

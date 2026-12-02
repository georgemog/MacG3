# Phase 3: Hardware bring-up on MiSTer

Started 2026-11-19 on `claude/phase3-bringup-5bd60c` (cut from `main` 86c1f49). First time the Phase 2 chipset RTL
runs in the FPGA, with the PearPC interpreter on bare-metal core #1 talking to it over the HPS bridges instead of
Verilator.

PLAN.md Phase 3 exit: **same POST / boot-device search / OF prompt on real hardware, over serial; Quartus timing
slack ≥ 0 on all clocks** (TEST_PLAN §4 row "3 HW bring-up").

## 1. Milestones

| Id | Milestone | Exit check |
|---|---|---|
| **M3-1** | MiSTer core skeleton in `fpga/`: Template_MiSTer `sys/` (upstream `e901a9f`, 2026-11-03), `MacG3.qpf/.qsf/.sdc`, `MacG3.sv` (`emu`), `macg3_top` on a 66.67 MHz `clk_sys`; H2F AXI slave → `macg3_top` CPU bus; LW-H2F seam register block; F2H → ACP master for the DBDMA port and the IRQ-word mirror; AWACS → `AUDIO_L/R`; ESCC ch A → 115200 8N1 `UART_TXD/RXD` (HPS UART1, `/dev/ttyS1`) plus a console FIFO on the LW bridge | Quartus 17.0 compile on the build box, no errors; ALMs and worst slack recorded from `output_files/MacG3.fit.summary` / `.sta.rpt` (slack ≥ 0 on all clocks) |
| **M3-2** | `mister` BusBackend in the bare-metal firmware (`platform/baremetal/bus_bm.cc`): guest MMIO PA ≥ `0xC4000000` → H2F at `PA − 0x04000000`, sized strongly-ordered accesses, LE value lanes (BE8 swaps); IRQ from the ACP-mirrored word at `G3_CTRL_BASE` (or polled LW status as fallback); seam set-up (RAM/ROM windows, DMA enable); NVRAM image preloaded through MMIO | firmware builds LE + BE8; `g3core` CLI starts the ROM flavour with `bus=mister`; seam ID read back |
| **M3-3** | Board smoke test: core loads, LW ID/version reads from Linux (`devmem`), H2F MMIO from core #1 (Grackle CONFIG regs, machine ID `0xBF3D`), DMA/ACP write lands in the carve-out | values as in the Verilator run |
| **M3-4** | First light: Beige ROM on core #1 + fabric: POST (MMIO trace vs. the Verilator trace, first N accesses), chime on MiSTer audio out, OF `ok` on `/dev/ttyS1` with `auto-boot? false`, `printenv` | trace diff explained; console log; chime heard (user) |
| **M3-5** | Boot-device search after `bye` on hardware (MESH scan + ATA probes, as P2-5) | trace shows the repeating search |
| **M3-6** | Replace `/media/fat/_Computer/MacG3.rbf` (NeXT copy) with this core; keep `MacG3.txt` (`maxcpus=1`) | product boot from the OSD runs the firmware against the new core |
| later | ~~H2F latency (Phase 0 carry-over)~~, ~~Linux-process `mister` backend~~ (both done 2026-11-21, §4), ACP throughput, Main_MiSTer launcher, ~~ADB from MiSTer input~~ (§7), Rage Pro + VRAM (Phase 5) | — |

Not in Phase 3: SDRAM-board VRAM controller and arbitration (comes with the Rage Pro RTL, Phase 5), JIT switch-in
(J4).

## 2. Design

```
 core #1 (g3cpu fw, mister backend)                 FPGA (clk_sys 66.67 MHz, one clock domain)
   MMIO  ldr/str SO 0xC0000000+(PA-0xC4000000) ──H2F AXI 32b──▶ macg3_h2f ──cpu_*──▶ macg3_top
   seam  ldr/str SO 0xFF200000              ──LW AXI 32b───▶ macg3_seam (regs, console FIFO, counters)
   IRQ   ldr (WB cached) G3_CTRL_BASE  ◀──ACP (coherent)── macg3_acp ◀── irq_out (mirror on change)
   guest RAM/ROM in carve-out          ◀──ACP (coherent)── macg3_acp ◀── dma_* (DBDMA engine)
 Linux core #0: /dev/ttyS1 ◀── UART 115200 ◀── ESCC ch A;  g3core CLI ── LW seam (devmem) 
```

- **Address map (H2F).** The H2F window is 960 MB (`0xC0000000–0xFBFFFFFF`, 30-bit offset). Guest MMIO above
  `0xC4000000` maps 1:1 at `PA − 0x04000000`: MacIO `0xF3000000` → `0xEF000000`, Grackle `0xFEC00000/0xFEE00000`
  → `0xFAC00000/0xFAE00000`, machine ID `0xFF000004` → `0xFB000004`. The fabric adds `0xC4000000` back and hands
  `macg3_top` the guest PA. PCI memory below `0xC4000000` (Rage Pro aperture, Phase 5) reads all-ones for now.
- **Byte lanes.** AXI lanes are little-endian. Contract: the value of a 1/2/4-byte access is the little-endian
  integer in the lanes of that access (`wdata >> 8*addr[1:0]`). LE firmware stores the value as is; BE8 firmware
  byte-reverses half-words/words (`rev16`/`rev`), the same rule as the LE mailbox. `macg3_top` keeps its
  right-justified, PPC-significance value convention from the sim.
- **Timeout.** No `cpu_ack` within 64 clocks → read data `0xFFFFFFFF`, `OKAY` response, counted in a seam
  register (the sim's master-abort). The A9 never sees `SLVERR` (an external abort would kill core #1).
- **DMA (ACP).** F2H 32-bit, single beats, `AxCACHE=1111`, `AxUSER=00001`, address `0x80000000 | host PA` (ACP
  window, ID-mapper page 0). Guest PA < `RAM_SIZE` → `RAM_BASE + PA`; ROM window (`PA ≥ 0x100000000 − ROM_SIZE`)
  → `ROM_BASE + …`, read only; anything else: reads `0xFFFFFFFF`, writes dropped, counted. Guest RAM is big-endian
  in memory, so `dma_be[3]`/`dma_wdata[31:24]` go to lane 0. DMA and the IRQ mirror are **off after reset** and
  only enabled by the firmware after it has written the windows: the core never touches the carve-out (HANDOFF §5)
  unless g3cpu runs.
- **IRQ.** On every change of `irq_out` (and every ~1 ms while enabled) the ACP master writes `irq ? 1 : 0` to
  `IRQ_ADDR` (default `G3_CTRL_BASE`); the interpreter's existing 64-instruction poll of `*gBusIrqWord` reads it
  from its cache. Fallback mode: `gBusIrqWord` points at the seam STATUS register (one SO load per poll).
- **Console.** ESCC ch A TX → 2 KB FIFO → 115200 8N1 on `UART_TXD`, which MiSTer's `sys_top` wires to the HPS
  UART1 (`/dev/ttyS1` on Linux). `escc_tx_ready` (new `macg3_top` port, `1` in the sim) is the FIFO's not-full,
  so RR0 "Tx empty" back-pressures the ROM instead of dropping characters. A second copy goes into a 1 KB FIFO on
  the seam (drops when full) for `g3core console`. RX: `UART_RXD` or seam writes → ESCC RX byte.
- **Clocks.** One PLL: 66.67 MHz `clk_sys` (Cuda VIA divider, AWACS sample periods and MESH delays assume
  66.82 MHz: 0.23 % slow, the guest calibrates against TB) and 25 MHz video (640×480 status screen). All three
  bridges are clocked from `clk_sys`, so there is no CDC in the seam.

### Seam register block (LW-H2F `0xFF200000`, LE words)

| Off | Name | |
|---|---|---|
| 0x00 | ID | `0x4D473353` (`'S3GM'` LE bytes "S3GM") |
| 0x04 | VERSION | `0x00030008` (2026-12-02: BMac window LW 0x20000–0x2FFFF; `0x00030007` 2026-12-02: SWIM3 floppy registers 0x84–0x90; `0x00030006` 2026-11-25: PRAM window 0x7C/0x80; `0x00030005` 2026-11-24: POWER 0x78, STATUS bits 3/4; `0x00030004` 2026-11-23: ATA_CNT 0x74; `0x00030003` 2026-11-22: ADB + block server; `0x00030002` 2026-11-21; `0x00030001` before: no 0x50–0x5C) |
| 0x08 | CTRL | bit0 chipset reset, bit1 DMA enable, bit2 IRQ mirror enable |
| 0x0C | STATUS | bit0 `irq_out`, bit1 ESCC RX ready, bit2 UART TX FIFO empty, bit3 power-down, bit4 restart (v3.5, = POWER) |
| 0x10/0x14 | RAM_BASE / RAM_SIZE | host PA / bytes of guest RAM (defaults `0x28000000` / 64 MB) |
| 0x18/0x1C | ROM_BASE / ROM_SIZE | host PA / bytes of the ROM copy (`0x27000000` / 4 MB) |
| 0x20 | IRQ_ADDR | host PA of the IRQ word (`0x27800000`) |
| 0x24 | MMIO_CNT | H2F accesses |
| 0x28 | MMIO_TMO | H2F accesses without `cpu_ack` |
| 0x2C | DMA_CNT | DBDMA accesses |
| 0x30 | DMA_ERR | DBDMA accesses outside RAM/ROM, AXI error responses (since v3.2 not writes into the ROM window: 0x5C) |
| 0x34 | AUDIO_CNT | AWACS frames |
| 0x38 | IRQ_WR | IRQ mirror writes |
| 0x3C | LAST_PA | last H2F guest PA |
| 0x40 | CON_TX | read: bit8 valid, [7:0] next console byte (pops) |
| 0x44 | CON_RX | write: byte to the ESCC ch A receiver; read: bit0 = can accept |
| 0x48 | CYCLES | free-running `clk_sys` counter |
| 0x4C | SCRATCH | read/write |
| 0x50 | IRQ | bit0 `irq_out`, all other bits 0: pollable directly as the IRQ word (firmware `--irq-poll`, Linux `mister_irq=seam`) |
| 0x54 | DMA_ERR_PA | guest PA of the first DMA_ERR access since the counters were cleared |
| 0x58 | DMA_ERR_INFO | bit31 valid, bit8 write, [3:0] byte enables of that access |
| 0x5C | DMA_ROMWR | DBDMA writes into the ROM window (dropped, as on real hardware; not errors) |
| 0x60 | UART_RX | bytes received on `UART_RXD` (valid stop bit) |
| 0x64 | UART_OVR | bytes dropped because the 63-byte UART RX FIFO was full |
| 0x68 | ESCC_RX | bytes taken by the ESCC ch A receiver (UART + CON_RX) |
| 0x6C/0x70 | ADB_KEY / ADB_MOUSE | v3.3, see the block-device register map below |
| 0x74 | ATA_CNT | v3.4: H2F accesses (reads + writes, counted as issued, like MMIO_CNT) with guest PA in IDE0 `0xF3020000`–`0xF3020FFF` (Heathrow +0x20000, fixed decode on the default BAR; IDE1 +0x21000 not counted) |
| 0x78 | POWER | v3.5, read-only: bit0 Cuda `POWER_DOWN` (pseudo 0x0A) received, bit1 Cuda `RESTART_SYSTEM` (0x11) received. Sticky in `cuda_via` until the chipset reset (CTRL bit0; the firmware pulses it at start-up); seam writes do not clear it. Host: `g3core power` / `g3core powerwatch` (docs/boards.md §5a) |
| 0x7C | PRAM_ADDR | v3.6: [8:0] Cuda backdoor address: 0x000–0x0FF PRAM, 0x100–0x103 RTC (big-endian seconds since 1904, local time) |
| 0x80 | PRAM_DATA | v3.6: read [7:0] at PRAM_ADDR / write [7:0] to it, then PRAM_ADDR += 1. Writes are dropped while the chipset is in reset. Cuda PRAM + RTC are battery-backed (not cleared by the chipset reset, only by FPGA configuration); host: `g3core pram save\|load FILE` (260-byte image, same as the sim's `--bus-pram-file`), `g3core rtc get\|set`. (Mac OS xPRAM is in the Heathrow NVRAM on this machine: `g3core nvram save`) |

Any write to a counter (0x24–0x38, 0x5C–0x68, 0x74) clears all counters and re-arms the DMA_ERR latch.

## 3. Board procedure (shared board)

Lock first (`flock /tmp/macg3-board.lock`), files under `/media/fat/macg3/p3/`, never the Menu core. The core is
loaded with `load_core` (no `MacG3.txt` effect) or from the OSD (with `maxcpus=1`). Core #1 is used through the
1b loader (`/dev/g3core`, `g3core` CLI); with the hotplug path `cpu1/online=0` first.

## 4. Results

### M3-1 compile log

| Run | Result |
|---|---|
| 1 | Synthesis error: `nvram.v` init loop > 5000 iterations; the 8 KB array also sat in an async-reset block (would be 64 K registers). Fixed: `VERILOG_CONSTANT_LOOP_LIMIT 10000`, NVRAM memory port without reset (block RAM). |
| 2 | Synthesis OK (22.5 k registers, 474 kbit block RAM, 34 DSP), **fit failed: 5241 LABs needed, 4191 available**. By entity (LUTs): `cuda_via` **38 521**, `grackle` **10 557**, `dbdma` 3 172, `ascal` 2 929, `audio_out` 1 526, OSDs 1 758, seam/ACP/H2F/UART ≈ 1 100, rest small. The sim RTL does whole Cuda commands in one clock: `WRITE_PRAM`/`WRITE_MCU_MEM` copied up to 28 bytes into the 256-byte PRAM in a loop (28 write ports), the I2C write likewise; Grackle wrote up to 4 config bytes at computed 8-bit offsets (4 write ports with full decode). |
| fix | `cuda_via.v`: PRAM and I2C writes go through a one-byte-per-clock write engine (done within 32 clocks, long before the reply leaves); `grackle.v`: the lane loops iterate over the four byte lanes of the dword (constant low address bits). Sim bench 158/158 after both; real ROM in the Verilator sim still reaches OF `ok` + `printenv`. Synthesis: chipset 54 125 → 11 344 LUTs (`cuda_via` 4 704, `grackle` 1 590, `dbdma` 3 170). |
| 3 | **M3-1 met** (2026-11-19 18:40): full compile successful, 0 errors. **16 070 / 41 910 ALMs (38 %)**, 22 976 registers, 71 / 553 M10K (8 % of bits), 34 DSP, 3 / 6 PLLs. Worst slack (slow 1100 mV 85 °C): setup `clk_sys` **+1.108 ns** at 66.67 MHz, HDMI PLL +0.692, `h2f_user0_clk` +3.318, `clk_vid` +27.98; hold ≥ +0.246 ns on all clocks. `output_files/MacG3.rbf` 2.73 MB. |

### M3-2 / M3-3 / M3-4: first light (2026-11-19, `sw/g3cpu/tests/p3_smoke.sh`)

Board: core loaded with `load_core` (previous core `MacPPC7300` restored afterwards), `maxcpus=1` boot, BE8 ROM
firmware on core #1 (`g3core run g3cpu_fw_rom_be8.bin --flavour rom --rom beige.rom --bus mister --ram-size
0x8000000 --nvram nvram_ab_false.bin --timebase host --bus-trace 1500 --wait --timeout 90`).

| Check | Result |
|---|---|
| LW seam from Linux (`devmem`) | ID `4d473353`, version `00030001`, CYCLES counting, SCRATCH write/read back: the LW-H2F bridge works without touching the L3 remap register |
| H2F MMIO from core #1 | 2 582 381 accesses in 90 s, **0 timeouts** |
| MMIO trace vs Verilator | the 1 494 traced accesses (access 7 on; the first 6 lost to a log-ring overrun) are **identical** to the Verilator run's (address, size, data, PC), Grackle set-up → Cuda sync |
| DBDMA over ACP | 103 880 DMA accesses, AWACS **51 928 frames** = the sim's startup-chime frame count; 7 DMA accesses outside RAM/ROM (open: which channel) |
| IRQ mirror | 90 054 ACP writes (≈ 1 ms refresh + edges); interrupts reached the guest (OF runs on them) |
| Console | `/dev/ttyS1` 115200: `Open Firmware, 2.0f1` banner, `ok`, `0 >` prompt |
| Speed | 478 M instructions in 90 s = **5.31 MIPS** (interpreter, MMIO over H2F; 7.8 MIPS without I/O) |
| Chime on the MiSTer audio out | frames reached `AUDIO_L/R`; **heard by the user 2026-11-21** (MiSTer2, v3.2 core, `p3b_chime.sh`) |

### M3-5: `bye` on hardware (`sw/g3cpu/tests/p3_bye.sh`)

`ok` 7 s after start; `bye` typed over `/dev/ttyS1` is echoed and accepted. Seam `LAST_PA` sampled every 3 s for
180 s afterwards: NVRAM xPRAM block (`F3073xxx`, the Toolbox reads xPRAM), MESH (`F3010xxx`: SCSI Manager bus
scan), Cuda/VIA (`F3016/7xxx`), PIC (`F30000xx`); 3.7 M MMIO accesses in the window, guest still running at the
end. ATA (`F302xxxx`) was not caught by the coarse sampling: **partial**. Completed 2026-11-21 with the per-page MMIO
counters of the Linux-process backend: ATA probes on both channels (§4, "Linux-process `mister` backend").

### M3-6: product core

`/media/fat/_Computer/MacG3.rbf` is now this core (md5 `35636d8f…`); the NeXT copy is kept as
`/media/fat/macg3/p3/MacG3_placeholder_NeXT.rbf`; `MacG3.txt` (`maxcpus=1`) unchanged. The core leaves the carve-out
alone until the firmware enables DMA (CTRL = 0 after reset). Not yet done: a boot from the OSD (it reboots the
board, needs the user), and nothing starts the firmware automatically (Main_MiSTer launcher, later).

### Linux-process `mister` backend (2026-11-21, `phase2/0025`)

`src/io/bus/bus_mister.cc` (was a stub) drives the core from a Linux process with the same host layout and bridge
contract as the firmware's backend, so the RTL sees the same transactions on both paths:

- one g3mem region, `insmod g3mem.ko phys=0x27000000 size=0x9000000`, write-back cacheable: ROM copy at +0
  (`0x27000000` = `G3_ROM_BASE`), IRQ word at +8 MB (`0x27800000` = `G3_CTRL_BASE`, written by the IRQ mirror over
  the ACP), guest RAM at +16 MB (`0x28000000` = `G3_RAM_BASE`, `memory_size`, default 128 MB);
- guest MMIO PA ≥ `0xC4000000` → `/dev/mem` at PA − `0x04000000` (strongly ordered, mapped lazily per MB), plain
  sized LE loads/stores (the lane contract of §2 needs no swap on an LE host); 8-byte and misaligned accesses split
  as in `bus_bm.cc`; PCI memory below `0xC4000000` reads all-ones;
- seam: ID check, reset pulse, RAM/ROM/IRQ windows, then DMA + IRQ mirror on; at exit and on SIGINT/SIGTERM/SIGHUP
  CTRL = reset (chipset held, DMA and mirror off), so the core leaves DDR alone when g3cpu is not running;
- `--mister-nvram-file=<8 KB>` preloads the Heathrow NVRAM (not written back); `--mister-console=1` (default)
  copies the seam console FIFO to stdout and stdin to ESCC ch A RX from a helper thread; `--mister-stats=1` prints
  the seam counters and the MMIO accesses per MacIO 4 KB page at exit.

Run (`sw/g3cpu/tests/p3b_run.sh`, files in `/media/fat/macg3/p3b/`; build `build_armhf.sh <dir> rom`):

```sh
insmod ./g3mem.ko phys=0x27000000 size=0x9000000
taskset -c 0 ./ppc --headless --bus-backend=mister --rom-file=../p1/beige.rom \
    --mister-nvram-file=nvram_ab_false.bin [--bus-trace=N]
```

Results on MiSTer1 (both CPUs online, Main_MiSTer on CPU1, g3cpu pinned to CPU0, interpreter):

| Check | Result |
|---|---|
| POST → OF | `Open Firmware, 2.0f1` banner, ` ok`, `0 >` on `/dev/ttyS1` **and** on the seam console; `printenv` typed in: full table, `auto-boot? false`, `input-device`/`output-device ttya` (log below) |
| MMIO trace | first 6000 accesses traced; the 1494 traced in the bare-metal first-light run (accesses 7–1500) are **identical** (address, size, data, PC) — hence identical to the Verilator run |
| DBDMA / chime | 103 880 DMA accesses, **51 928 AWACS frames** (= sim chime), 7 DMA accesses outside RAM/ROM: the same three numbers as bare metal |
| H2F | ~2.0 M MMIO in 30 s, **0 timeouts** to the prompt |
| Speed | 120.6 M instructions in 30 s = **4.0 MIPS** (bare-metal BE8: 5.31; the Linux interpreter is 10–14 % slower than bare metal without I/O, the rest is tick/scheduler noise on CPU0) |
| `bye` (M3-5) | 150 s run, `bye` typed after `ok`; MMIO per window: MESH `F3010xxx` 845 163 (SCSI bus scan), **ATA IDE0 `F3020xxx` 142, IDE1 `F3021xxx` 142** (the probes of both channels), xPRAM `F3073xxx` 1 772, OF NVRAM block `F3078–F307F` ~6 900, Cuda/VIA `F3016/7xxx` 282 k, PIC `F3000xxx` 772 k, DBDMA `F3008xxx` 1.79 M; 3 H2F timeouts (master aborts, as the sim's) — **M3-5 met** |

```
Open Firmware, 2.0f1
To continue booting the MacOS type:
BYE<return>
To continue booting from the default boot device type:
BOOT<return>
For Open Firmware serial I/O type:
TTYA IO<return>
 ok
0 > printenv
VARIABLE            CURRENT             DEFAULT
little-endian?      false               false
real-mode?          false               false
auto-boot?          false               true
diag-switch?        false               false
...
boot-device         /AAPL,ROM           /AAPL,ROM
input-device        ttya                kbd
output-device       ttya                screen
boot-command        boot                boot
 ok
0 >
```

(ttyS1 capture; the line editor's escape sequences around the typed `printenv` removed.) The seam console copy also
carries PearPC's `@pc (N ops)` progress lines, which go to stdout.

### Bridge latency (2026-11-21, `sw/g3cpu/bench/p3lat.c`)

Phase 0 carry-over. Linux on CPU0 (`taskset -c 0 ./p3lat`), both bridges through `/dev/mem` = strongly-ordered
memory (the type the firmware uses), best batch of 1000 out of 200 000; clk_sys from the seam CYCLES counter over the
same batch (the two CYCLES reads add a small bias). Chipset out of reset, DMA/mirror off.

| Access | ns | clk_sys (15 ns) |
|---|---|---|
| LW-H2F read (seam ID / SCRATCH) | **332** | 22.2 |
| LW-H2F write, back-to-back | 340 | 22.7 |
| LW-H2F write + `dmb` / + `dsb` | 340 / 355 | 22.8 / 23.7 |
| LW-H2F write + read | 663 | 44.3 |
| H2F read16 machine ID `FF000004` (→ `macg3_top`) | **205** | 13.7 |
| H2F read32 Grackle CONFIG_ADDR | 207 | 13.9 |
| H2F write32 CONFIG_ADDR, back-to-back | **230** | 15.4 |
| H2F write32 + `dsb` | 249 | 16.7 |
| H2F write32 + read32 | 433 | 28.9 |
| H2F read8 ESCC RR0 `F3013020` | 220 | 14.7 |
| H2F read32 unmapped `C8000000` (64-clock timeout) | 1 200 | 80.1 |

Reading: (1) a strongly-ordered store is **not posted** from the CPU's side: back-to-back stores cost the same as a
load (the A9 waits for the B response; `macg3_h2f` answers B only after `cpu_ack`), so there is no cheap write
path through SO memory; a Device-type mapping (posted) is the experiment for the JIT (J4). (2) H2F is ~205 ns per
access, of which the fabric (`macg3_h2f` + chipset decode, a few clocks) is a small part: it is the HPS L3
interconnect + bridge round trip. ~165 A9 cycles per guest MMIO. (3) The LW bridge is **slower** (332 ns) than the
H2F bridge — it sits behind the L4/L3 slave path — so the IRQ word over the ACP (a cached load) is the right
design, and the seam-STATUS fallback would cost 332 ns per 64-instruction poll. (4) A master abort costs 1.2 µs
(64 clocks of timeout + the round trip). MMIO_CNT matched the access count exactly (1 400 003), 0 timeouts outside
the abort test.

Same numbers on the merged core: see "Merged core on the board" below.

### Merged core on the board (2026-11-21)

Fresh Quartus 17.0 compile of this branch (= `main` RTL after the 2026-11-20 merges) on the box: **16 115 / 41 910
ALMs (38 %)**, 22 947 registers, 71 M10K, 34 DSP; worst setup slack (slow 1100 mV 85 °C) `clk_sys` **+1.243 ns**,
HDMI PLL +0.602, `h2f_user0_clk` +3.294, `clk_vid` +28.95; hold ≥ **+0.237 ns** on all clocks; 0 errors, 89
warnings — the same numbers as the 2026-11-20 re-fit. RBF md5 `d9221a7a…`, on the board as
`/media/fat/macg3/p3b/MacG3.rbf` (not installed as the product core). First time this core ran:

| Run | Result |
|---|---|
| `p3lat` | identical to the pre-merge core within 0.5 ns (H2F 204.7 / 230.1 ns, LW 332.1 / 339.5 ns) |
| Linux process, `printenv` | OF `ok` + full `printenv` on ttyS1; **6000-access MMIO trace byte-identical** to the pre-merge core's; DMA 103 880 / audio 51 928 / DMA errors 7; 0 timeouts |
| Linux process, `bye`, 120 s | MESH 550 k, ATA IDE0/IDE1 142/142, xPRAM 1 293, 3 timeouts: same picture as pre-merge |
| Bare-metal BE8 firmware on core #1 (`sw/g3cpu/tests/p3b_bm.sh`, cpu1 hot-unplugged and given back) | `ok` 7 s after start, `printenv` typed over ttyS1 works, **5.31 MIPS**, DMA/audio/errors as above, 0 timeouts |

Typing note: a burst written to `/dev/ttyS1` loses characters (the UART RX has no flow control and `rtl/escc.v`
holds one received byte — a real Z85C30 has a 3-byte FIFO — while OF echoes each key with a ~10-byte line-editor
sequence at 115200); one character per 100 ms works.
The seam CON_RX path (Linux backend console) is paced by its "can accept" bit and does not lose characters.

### Fixes 2026-11-21 (seam v3.2, final core md5 `eba3c566…`, `/media/fat/macg3/p3b/MacG3_v32b.rbf`)

Final fit: **16 370 ALMs (39 %)**, 71 M10K, setup clk_sys **+1.102 ns**, HDMI PLL +0.283 ns, hold ≥ +0.248 ns,
0 errors (first v3.2 fit without the RX counters/`ramstyle`: 16 172 ALMs, clk_sys +0.894 ns).
- **7 DMA errors found**: the POST chime's DBDMA command list lives in ROM (`FFE00020…`); the engine writes each
  descriptor's status word back (`FFE0002C`, stride 16, 7 descriptors), which is dropped, as on real hardware. Found with
  the new sim aid `MACG3_SIM_DMA_LOG=1`. `macg3_acp` now counts ROM-window writes in DMA_ROMWR (0x5C), not DMA_ERR;
  0x54/0x58 latch the first real error. Board: DMA_ERR 0, DMA_ROMWR 7 (Linux and bare metal).
- **IRQ fallback fixed**: new seam IRQ register (0x50, bit0 only). Firmware `--irq-poll` and Linux `--mister-irq=seam`
  poll it: OF `ok` + `printenv` work with 0 mirror writes; 5.17 MIPS bare metal (ACP mode 5.32).
- **UART RX FIFO** (63 bytes, `ramstyle = "logic"`) in `macg3_uart`, plus seam counters UART_RX (0x60), UART_OVR
  (0x64), ESCC_RX (0x68). Verilator bench: 70 back-to-back bytes with a slow consumer arrive in order; with a very slow
  consumer 63 are kept and the overruns are counted.
- **Pasted input: the hardware path is lossless; the remaining loss is in OF.** Burst of 70 bytes into `/dev/ttyS1`
  (bare-metal firmware): UART_RX 70, UART_OVR 0, ESCC_RX 70. The same burst with the Linux backend and a filtered bus
  trace (`sw/g3cpu/tests/p3b_esctrace.sh`): the guest reads the ESCC data register (`F3013030`) 69 times inside the
  window, **every byte correct and in order** (`31 20 32 20 2b 20 2e …`), in a tight loop at `ff80c314/c320`
  (RR0 then data). OF's line editor then shows only some of them; the seam CON_RX path (flow-controlled) shows the
  same. So OF consumes the typeahead but drops it in software. The likely cause is speed: the interpreter runs at about
  5 MIPS, roughly 1/50 of a real 750, so handling one key takes milliseconds instead of microseconds. The Verilator
  sim, whose console output is not paced, keeps the whole line. Paced typing (100 ms per character) works;
  re-check with the JIT. No RTL change is needed for this.

### Boards without `g3mem.ko` (2026-11-21)

`--mister-ram=devmem[:<PA>]` maps the same region (default `0x27000000`) through `/dev/mem`: uncached, for a kernel
the module was not built for (MiSTer2 runs 6.18.38, `g3mem.ko` is built for 5.15.1). It requires `--mister-irq=seam`
(ACP writes can sit in the L2, where uncached loads do not look). Checked on MiSTer1: OF `ok`, 51 928 chime frames,
0 DMA errors, 0 timeouts. `sw/g3cpu/tests/p3b_chime.sh` loads `_Computer/MacG3.rbf` and runs the ROM this way;
installed on MiSTer2 (`/media/fat/_Computer/MacG3.rbf` = `eba3c566…`, files in `/media/fat/macg3/p3b/`) for the
chime check by ear. **Result 2026-11-21: the user heard the startup chime** (run: 51 928 frames, OF `ok` on ttyS1,
0 DMA errors, 0 timeouts).

## 5. Open items

- ~~7 DBDMA accesses outside guest RAM/ROM~~: chime descriptor status write-backs into ROM (2026-11-21, above).
- ~~Chime by ear~~: heard by the user on MiSTer2, 2026-11-21 (51 928 frames, OF `ok`, 0 DMA errors).
- Log ring overrun at start with `--bus-trace` (first 6 accesses lost): drain faster or trace into a RAM buffer.
- ~~Firmware IRQ fallback mode broken~~: fixed with the seam IRQ register (2026-11-21, above).
- ACP / F2H DMA throughput (only counted so far), Device-type (posted) H2F mapping for the JIT MMIO path.
- Pasted OF input over ttyS1 still loses characters inside OF (the hardware path delivers every byte, see the fixes
  above): re-check under the JIT. `rtl/escc.v` keeps a one-byte receiver (Z85C30: 3); not the cause here.
- ~~Product core~~: 2026-11-21 (user asked) MiSTer1 `/media/fat/_Computer/MacG3.rbf` = the v3.2 core `eba3c566…`
  (same file as `macg3/p3b/MacG3_v32b.rbf`); the pre-merge core is kept as
  `macg3/p3/MacG3_product_premerge_35636d8f.rbf`. `MacG3.txt` unchanged. MiSTer2 has the same core.
- Main_MiSTer launcher. ~~ADB from MiSTer input~~: section 7 (2026-11-23).
- Merged to `main` 2026-11-20 with the boot-disk and Rage Pro tracks: `macg3_fpga.v` ties off the new `disk_*`/`scsi_*`/`cd_*`
  block-device ports and the `pci_*` target port (`RAGEPRO_PRESENT=0`: no Rage Pro on the board yet); `files.qip` adds
  `ata.v`/`scsi_disk.v`. Re-fit after the merge (2026-11-20): **16 115 ALMs (38 %)**, setup `clk_sys` +1.243 ns, HDMI PLL +0.602,
  hold ≥ +0.237 ns, 0 errors; the tied-off ATA/SCSI/CD models are mostly pruned. ~~Serving disk images from the HPS~~:
  section 6 (hps_io + g3disk, 2026-11-22).
- Boot blocker on MiSTer2 (section 6): bare-metal interpreter reads 3 653 sectors of 8.6 (sim: 3 826), then idles in
  the NanoKernel nap loop with nothing pending; JIT ROM firmware and the JIT Linux build do not run the ROM against the
  real core (ROM/devmem as MMIO). Both are CPU-side next steps.

## 6. Disk images from the HPS (2026-11-22, seam v3.3)

`rtl/ata.v` (IDE0), `rtl/scsi_disk.v` (MESH ID 0) and the CD-ROM (MESH ID 3) each have a block-device port: the
drive raises `blk_req` with LBA / sector count / direction, the host moves up to 16 × 512 bytes through the drive's
sector buffer (16-bit words, `{byte 2i, byte 2i+1}`) and pulses `blk_ack`. In the sim `sim_top.cpp` is that host; on
the board until now the ports were tied off.

### Choice: Main_MiSTer through `hps_io`, with a Linux helper as a per-unit override

```
 Main_MiSTer (OSD / MGL mount) ── hps_io sd_* (WIDE, 512 B, VDNUM 3) ──▶ macg3_hpsdisk ─┐
 core #0 Linux: g3disk ── LW 0xFF210000..0xFF21FFFF ──▶ macg3_seam ──▶ macg3_blk ───────┤ per unit: LW if its
                                                                                        │ CFG present bit is set
                         ata.v (unit 0) ◀── scsi_disk.v ID 0 (unit 1) ◀── CD ID 3 (unit 2) ◀┘
 core #1 / Linux CPU ── H2F MMIO ──▶ ATA task file / MESH registers, DBDMA via ACP (unchanged)
```

- **Main_MiSTer (`hps_io`)** is the normal path: OSD slots `S0` SCSI HDD (ID 0), `S1` ATA HDD (IDE0), `S2` CD-ROM
  (ID 3), `SC` = remembered in `config/MacG3.s<N>` and re-mounted at the next core load; an MGL file (`<rbf>` +
  `<file type="s" index="N" path=…/>`) mounts from a script (`load_core x.mgl` on `/dev/MiSTer_cmd`). Main_MiSTer
  already runs and already serves sectors for every other MiSTer core, so it needs no extra process on core #0
  (MiSTer2 has one Linux CPU, and Main_MiSTer used 97 % of it in `top` during these runs). The drives' port was
  `sd_*`-shaped from the start, so the adapter (`fpga/rtl/macg3_hpsdisk.v`) is small: `sd_rd/sd_wr` + LBA + count − 1
  held until `sd_ack` rises, data while it is high, `blk_ack` when it falls; byte swap (Main_MiSTer sends the first
  byte in bits 7:0). `img_mounted` sets present / size (bytes / 512) / write protect (SCSI, `img_readonly`).
- **`g3disk` (LW block server, `fpga/rtl/macg3_blk.v`)** stays as the scripted / test host: `g3disk -s img` sets a
  unit's LW CFG present bit and that unit is then served by the helper instead of `hps_io` (clear it and the `hps_io`
  mount is back). Useful for ssh-driven runs that pick images per test, writes kept in memory, a per-request log.
- Not chosen: sectors from the core #1 firmware — it has no SD card or file system (Linux owns them), 0.6–4 GB images
  do not fit the 1 GB DDR, and every sector would cost guest CPU time on core #1.

First design (2026-11-22 morning) was the helper only; the user pointed at the existing Main_MiSTer framework and the
`hps_io` host was added as the primary path, the helper kept as the override.

Drive sector buffers: the unpruned models did not fit (first fit: 184 523 combinational nodes for 83 820): each
4096 × 16 buffer had a port-A read address, a separate port-A write address and port B, which Quartus cannot map to
an M10K, so it built 3 × 64 Kbit from logic. Port A now uses one address (a write takes the port for that clock; the
skipped read shows as `a_qaddr` bit 12 and the readers, which already compared `a_qaddr`, wait a clock).

### Register map (LW offsets from `0xFF200000`; seam VERSION `0x00030003`; `0x00030004` adds ATA_CNT 0x74, table above)

| Off | Name | |
|---|---|---|
| 0x6C | ADB_KEY | write `[7:0]` ADB key code (bit 7 = released) → Cuda (`adb_kbd_*`) |
| 0x70 | ADB_MOUSE | write `[7:0]` dx, `[15:8]` dy (signed, + = down), bit 16 button → Cuda (`adb_mouse_*`) |
| 0x10000 + u·0x2000 | DATA(u) | 2048 LE words: bytes 4k..4k+3 of unit u's 8 KB buffer, byte 4k in lane 0; INCR bursts allowed |
| 0x18000 + u·0x20 | CFG | bit 0 present, bit 1 write protect (unit 1) |
| +0x04 | SIZE | 512-byte sectors (the CD too: the drive divides by 4) |
| +0x08 | REQ | bit 31 pending, bit 8 write, `[4:0]` sectors (1–16) |
| +0x0C | LBA | 512-byte LBA |
| +0x10 | ACK | any write: one-clock `blk_ack` (ignored with nothing pending) |
| +0x14 | NREQ | requests acked since reset |
| 0x18060 | BLK_ID | `0x424C4B31` |
| 0x18064 | PENDING | `[2:0]` pending per unit, `[10:8]` write per unit |

Units: 0 = ATA IDE0, 1 = SCSI disk ID 0, 2 = CD-ROM ID 3. Configuration is on the bridge reset, so it survives the
chipset reset (seam CTRL bit 0) the CPU host does at start; start `g3disk` before the CPU so the ROM finds the drives.
Seam registers now decode only in LW `0x00000–0x0FFFF` (they still alias inside it).

Software: `sw/g3cpu/tools/g3disk` (`g3disk -s macos922.img [-a ata.img] [-c cd.iso] [--wp] [-w] [--log F]`; writes
are kept in memory unless `-w`); `g3core adb tap|down|up CODE…`, `g3core adb mouse DX DY [BTN]`.
Bench: `make -C sim tb_blk` (seam + `macg3_blk` + three stand-in drives through LW AXI transactions: config,
single/burst fill and drain on each unit, byte order, ACK rules, ADB strobes; 6751 checks).

### Board results (2026-11-22, core `38aca2ed…` = `MacG3_hpsdisk.rbf`, MiSTer2)

Fit: **20 346 / 41 910 ALMs (49 %)**, 27 146 registers, 95 RAM blocks (was 16 370 ALMs / 71 M10K with the drives
pruned); setup `clk_sys` **+0.683 ns**, HDMI PLL +0.372, `h2f_user0_clk` +3.886; hold ≥ +0.206 ns; 0 errors. Getting
there took three RTL fixes in the now-unpruned drives: one address per sector-buffer port (above), the host port in
new-data read-during-write form + `ramstyle "M10K, no_rw_check"` (Quartus 17 otherwise built 222 k registers and the
box's 3.9 GB ran out), and the ATA CHS→LBA multiply + range check pipelined over three clocks (it was −5.78 ns);
an ATA command now starts 5 clocks after its command-register write, BSY meanwhile.

MiSTer2 has no `g3mem.ko` (kernel 6.18) and one Linux CPU (`maxcpus=1`), so the CPU ran as a Linux process with
`--mister-ram=devmem` (guest RAM uncached, strongly ordered). Core loaded with `load_core macg3_86ata.mgl` (MGL
`<file type="s" index="0|1">`: Mac OS 8.6 image on SCSI ID 0 and IDE0); `g3disk --status` showed both drives present
with the image's exact size (1 300 128 sectors).

| Check | Result |
|---|---|
| Sectors through Main_MiSTer / hps_io (`g3disk --ata-read`, IDE0 PIO from Linux, no guest CPU) | 256 × 1-sector requests in 0.057 s (~4 500 req/s), 128 at the end of the image, read past the end → IDNF (error 10); **byte-identical to the file** |
| Sectors through the LW helper (`g3disk -a img`, same probe) | 256 in 0.120 s, byte-identical; the unit returns to hps_io when the helper exits |
| ROM → OF → `bye`, interpreter (`ppc-gen`, phase2/0027) | chime (51 928 frames, 0 DMA errors), OF `ok` in 18 s, `bye`, Toolbox and the NanoKernel 68k emulator start |
| Same, ARMv7 JIT Linux build (jit/0100–0142) | no OF output: 931 620 bus timeouts on ROM-range PAs and 198.7 M accesses below `0xC4000000`, so the JIT Linux build does not treat the devmem ROM/RAM as memory. **JIT + `mister_ram=devmem` gap**, not disks |
| Interpreter before phase2/0027 | SIGBUS right after `bye`: misaligned host loads on the strongly-ordered RAM (68k emulator); then a `memmove` at a page end. Fixed in phase2/0027 (byte-wise misaligned physical accesses, byte copies in the page-crossing and dma paths) |
| Interpreter with phase2/0027, host or icount timebase | **first blocker**: no SCSI request; after ~2 min the guest livelocks in the ROM Time Manager (68k PC `ffc3476c`, r24): it reprograms VIA T2 (`$1D4`+`$1000`/`$1200`), finds the time left ≤ 0, adds one `$B30` quantum and loops; each pass of the emulated loop takes longer in real VIA time than the quantum, so it never catches up. The sim never sees this (RTL time advances with the CPU there; the same image makes 610 SCSI requests within 100 s of `bye`) |

So the board reads sectors from an SD image through both hosts. On MiSTer2 the boot stops before the disk because the
guest CPU (interpreter, uncached RAM, half of one A9 at Main_MiSTer's side) is too slow for the free-running VIA timer.
Next: the intended setup, the bare-metal JIT on core #1 with cached g3mem RAM (MiSTer1), and the JIT + devmem gap if
MiSTer2 is to run the JIT as a Linux process.

### Bare-metal core #1 on MiSTer2 (2026-11-23)

MiSTer2 got the core #1 kit (`/media/fat/macg3/core1/`: `g3mem.ko` for 6.18.38, firmware, docs/boards.md on
`claude/mister2-core1-65f434`). `sw/g3cpu/tests/p3d_bm.sh` (core loaded with `macg3_86.mgl`, cpu1 by hotplug, cached
g3mem guest RAM 128 MB, `be8/g3cpu_fw_rom.bin` = interpreter; the JIT ROM firmware prints nothing against the real core,
the same gap as the JIT Linux build above):

| Run | Result |
|---|---|
| `bm86` (Mac OS 8.6 on SCSI ID 0 via **hps_io**) | OF `ok` 7 s, `bye` 9 s, **3 544 SCSI requests** (≈ 1 300 in the first 90 s), 0 DMA errors; "Welcome to Mac OS" resources in guest RAM; then disk idle |
| `bm86l` (same, sectors via **g3disk**, per-request log) | **3 653 requests** (160 writes); the first 18 identical to the sim (DDM, partition map, boot blocks, MDB read + write), then catalog-node order varies (timing), same files; ends with the write burst W 1130715, 98, 2156, 2739, 98, 2161 that the sim also issues |
| `bm86v` (hps_io again) | **3 653 requests**, same stop |
| sim, same image (`--timebase=icount`) | 3 826 requests (3 588 R + 238 W); after that write burst it reads on (LBA 1129494, …) for ~270 more requests, then stops (the documented 8.6 sim stop) |

**First blocker on the board**: after the file-system write burst the guest sits in the NanoKernel idle loop
(`pc 0009ec50`: HID0 doze/nap, DEC reload, MSR EE|POW, `b .`; snapshot via `g3core doorbell 5`) with nothing pending:
SCSI idle (MESH int mask 0, DBDMA ch 0 stopped), PIC events 0, VIA IER `0xA4` (T2 + SR) with no enabled flag set,
`irq_out` 0. The same stop through either disk host, so not the disk path. The boot task waits for an event that is
never re-armed; prime suspect is the guest CPU speed against real-time devices (interpreter ≈ 5 MIPS, a real 750 is
≈ 60× faster; the VIA, Cuda and the Time Manager run in real time on the board, in CPU time in the sim), as in the
MiSTer2 Linux-process livelock. Next: the JIT ROM firmware against the real core (J4 area: ROM/devmem handling on the
`mister` bus), then the same run; or stretch device time in the sim (latency/clock scaling) to reproduce the stop there.

Board notes: after a long uptime MiSTer2's Main_MiSTer was SCHED_FIFO 48 (fresh boot: SCHED_OTHER); RT throttling
then left 50 ms/s for everything else (sector service exactly 1 s/request, ppc 2–5 % CPU). A SCHED_FIFO busy-poll above
it (my probe, `chrt -f 50`) made the board drop off the network until a power cycle. Never busy-poll at RT priority on
these boards. Copying images to the SD: 0.2–0.4 MB/s (exFAT `sync` mount, ssh or socat), so a 4 GB image is hours;
use a card reader.

## 7. Input: MiSTer keyboard and mouse → ADB (2026-11-23)

`fpga/rtl/macg3_ps2adb.v` turns hps_io's `ps2_key[10:0]` / `ps2_mouse[24:0]` (passed from `fpga/MacG3.sv` into
`macg3_fpga`) into the Cuda ADB event ports of `macg3_top` (`adb_kbd_code/stb`, `adb_mouse_dx/dy/btn/stb`), and merges
them with the seam events (`G3SEAM_ADB_KEY` 0x6C / `G3SEAM_ADB_MOUSE` 0x70, `g3core adb`), which keep working unchanged.
Ported from the translator on `claude/recursing-cartwright-2b336e` (not merged; its seam/SCSI parts are superseded),
with these fixes: hps_io bit 9 is **pressed** (the old code took it as break, so every key came out inverted); the
mouse used the sign bit as "negate the byte" (a negative PS/2 X came out positive) and is now 9-bit two's complement
with saturation to ±127/−128 and overflow saturating towards the sign; left Ctrl went to Option and left Alt to
Command (left/right disagreed).

- **Keys** (PS/2 set 2 → ADB, checked against `sim/sim_top.cpp`'s map, e.g. Return 0x24, Tab 0x30, Space 0x31,
  Esc 0x35): letters, digits, punctuation, ISO key (0x0A), F1–F12, keypad (Num Lock = Clear 0x47), arrows,
  Home/End/PgUp/PgDn, Insert = Help (0x72), Delete = forward delete (0x75), PrtScr/Scroll Lock/Pause = F13/F14/F15.
  Modifiers: Ctrl = Control (0x36), Alt = Option (0x3A), Win/GUI and Menu = Command (0x37), Caps Lock 0x39; the
  right Shift/Alt/Ctrl send the ADB right codes 0x7B/0x7C/0x7D, which `rtl/cuda_via.v` folds to the left ones
  (handler 2). Bit 7 of the code = released. Unmapped scan codes send nothing.
- **Mouse**: +dx = right, **+dy = down** (PS/2 Y negated), as the seam path and `cuda_via.v`; left or right button =
  the ADB button; middle button and wheel ignored. Cuda accumulates the deltas and reports at most ±63 per Talk R0.
- **Merge**: Cuda takes one keyboard and one mouse event per clock. A seam strobe passes straight through; a PS/2
  event waits in a one-entry slot and goes out on the next clock without a seam strobe of its kind. While the slot is
  full and blocked, the next hps_io toggle is not taken (its edge stays pending), so neither source loses events.
  After reset the translator samples hps_io's toggles (which survive a core reset) without emitting an event.
  Reset: `bridge_rst_n` (MiSTer reset), not the chipset reset.
- **Bench** `make -C sim tb_ps2adb` (`sim/tb/tb_ps2adb.cpp` + `tb_ps2adb_top.v`: `macg3_seam` + `macg3_ps2adb` as in
  `macg3_fpga.v`): 32 keys make/break incl. E0 keys, E0 vs plain same scan (KP 8 / Up), unmapped codes, one strobe per
  toggle, 18 mouse cases (sign, saturation, overflow, buttons), seam writes through LW AXI3, PS/2 events at 12 phases
  of a seam key + mouse write (slot/strobe collisions hit), two PS/2 events one clock apart around a seam strobe (the
  blocked-toggle path), a 60-event interleaved stream: **95/95**. Dropping the blocking condition makes it fail.
- **Fit** (Quartus 17.0, box `~/Development/MacG3-ps2adb`): **23 983 ALMs (57 %)** (main 23 794: +189), setup `clk_sys` **+1.369 ns** (main +0.821), HDMI PLL +0.514, hold ≥ +0.224 ns, 0 errors.
- Not tried on a board yet (MiSTer1/2 busy). The OSD keeps the keyboard while it is open (hps_io sends nothing then).

Known open issue (not changed here): in the sim, 9.2.2's Finder takes ADB keys and the mouse button but not mouse
motion (`docs/debug_922_crash.md` §13). The shared Cuda path was read for this task: Talk R0 answers
`{~btn, dy[6:0]}`, `{1, dx[6:0]}` with the deltas clamped to −64…63 and the remainder kept, which is the standard
handler-1/2 ADB mouse format, and the button travels in the same reply that carries the motion, so the bytes do
reach the guest. Two things in `rtl/cuda_via.v` worth a look in that follow-up: the mouse's Talk R3 / Listen R3
accept only handlers 1 and 2 (a 9.2.2 driver asking for handler 4, extended mouse, is refused silently, as on real
hardware), and `ms_srq` doubles as the SRQ-enable bit and the autopoll gate. Neither was changed; the PS/2 path feeds
the same ports as the sim, so it inherits whatever the cause is.


### 7.1 Mouse at the 9.2.2 Finder on the board (2026-11-24)

Symptom on MiSTer1 (KVM USB mouse via Main_MiSTer): the pointer moved during boot but stuck at the Finder; clicks
were erratic (spurious presses, a Control Strip menu held open); the keyboard worked. Two separate faults:

1. **`macg3_ps2adb.v` read the hps_io mouse word in the wrong byte order.** hps_io (`sys/hps_io.sv`, cmd 4) stores
   the PS/2 packet bytes in order: byte 1 (status) → `ps2_mouse[7:0]`, X → `[15:8]`, Y → `[23:16]`. The translator
   took `[7:0]` as X, `[15:8]` as Y and `[23:16]` as the status byte. So horizontal hand motion moved the Mac pointer
   vertically (negated), the status byte (`0x08` | signs | buttons) became dx, and Y bits 0/1 acted as the button
   (spurious clicks; MBState stuck at "down"). The bench encoded the same wrong layout, so it passed. Fixed in RTL and
   in the bench's `mev()`; three new checks build literal hps_io words by hand (L + X+5/up 3, Y-sign down 2, X-sign
   left 7 + R): `tb_ps2adb` **98/98**.
2. **No cursor update at the Finder: the Rage Pro VBL interrupt was off.** Live checks (new board tools
   `sw/g3cpu/tools/crsrmem.c`, `vblwatch.c`; guest RAM via `/dev/mem` at `0x28000000`, card registers through the
   H2F window `0xC27FFCxx`, byte-swapped):
   - Seam-injected ADB motion (`devmem 0xFF200070`) changed `MBState` but not `MTemp`/`RawMouse`/`Mouse`, so Cuda's
     Talk R0 reaches the guest. The ADB device table (`ADBBase` `0x6dd50`) has the mouse at address 3 with the ROM
     service routine `ffc093c2`; that routine only adds the deltas into its cursor-device record (+$70/$74, pending
     flag +$84) and handles the button at once. The record held large summed deltas with +$84 = `FF`: never consumed.
   - The consumer is `JCrsrTask` (`0x8EE` → `ffc098c8`), which runs from the main screen's VBL interrupt.
     `CRTC_INT_CNTL` read `0x14`: VBLANK/VLINE status pending, **both enables (bits 1, 3) clear**. Heathrow `IntMask1`
     had source 22 enabled; nothing reached it.
   - Writing `CRTC_INT_CNTL` = 6 from Linux (enable + ack) made the guest's handler run at once (register back to 2
     after each ack), the queued deltas were applied, and the pointer then followed the mouse (user-confirmed; at
     that point the PS/2 byte-order bug still made vertical motion far too sensitive).
   - Earlier at the Toolbox stage the board read `0x17` (enabled), so the guest turns VBL off somewhere later in the
     boot. The sim's 9.2.2 Finder runs had the same stuck pointer: the model card raises no interrupt unless
     `MACG3_RAGEPRO_IRQ=1`, so its motion failure (`docs/debug_922_crash.md` §13) is this, not Cuda.
   - **Who turns it off** (firmware ring 3, `bus_bm.cc`, `g3core --cfg 0xa0=1`: Rage Pro control register and PCI
     config writes, and every MMIO access slower than 5 ms, with guest pc/r24; read with
     `memdump 27FF0000 FA10 f`). At the Finder: a guest write to a draw-engine register (`0x827FFD80`) takes
     62.9 ms = the H2F timeout (the card's 16-entry command FIFO was full behind a long, slow 2D operation); the
     next access, the VBL handler's `CRTC_INT_CNTL` read, completes 19.6 ms later — when the card finishes the
     abandoned write — and returns **0**; the handler writes back what it read, `CRTC_INT_CNTL` = 0. Cause in
     `rtl/macg3_top.v`: when the master gave up (cpu_re/we dropped), `req_busy` cleared while `px_req` was still
     out at the card; the next access overwrote `px_addr`/`px_we` (never sent to the card) and was completed by the
     old access's `pci_ack` with its data (0 for a write). `MMIO_TMO` showed 150+ such timeouts per boot.
   - **Fix**: `macg3_top` starts no access while a PCI request is outstanding and swallows the ack of one the master
     abandoned (`px_orphan`); `macg3_h2f` gives the PCI memory window a ~1 s timeout (other ranges keep ~63 ms, which
     ROM-range writes and the guest's NULL-handle writes near `0xFFFFFExx` cost each), so the guest waits for the
     card as a real PCI bus would. Bench `make -C sim tb_pcix` (`sim/tb/tb_pcix.v`: `macg3_top` + a slow fake card;
     abandoned write then read, abandoned twice then idle): **13/13**, the old RTL fails 4. `make tb` 292/292,
     `tb_ragepro` PASS, `tb_blk` 6815/6815.
   - Left open: the RTL 2D engine is slow (one VRAM word at a time, one-word caches); register reads still wait for
     the engine to go idle (`B_WAITQ`), unlike a mach64. With the fix that costs guest time, not correctness.
   - **Board result** (2026-11-24, MiSTer1, core RTL 9ce9779, fit 24,081 ALMs, clk_sys setup +1.398 ns, HDMI PLL
     +0.417 ns, hold ≥ +0.188 ns, rbf md5 `ec620926…` as `/media/fat/macg3/p922/MacG3_mouse2.rbf` +
     `macg3_mouse2.mgl`; firmware `bs/jitrom_ring3d.bin` with the ring on; `run922m.sh`, env `MGL`, `FW`, `G3X`):
     9.2.2 reaches the Finder with the VBL interrupt still enabled, no H2F timeout at the old break point, and the
     **user confirms pointer motion, clicks and window dragging at the Finder** (desktop usable) through the KVM's USB
     mouse.
     Note: Main_MiSTer does not reprogram the FPGA when an MGL names the rbf that is already loaded; give each build
     its own rbf file name.

### 7.2 Rage Pro under load: direct registers, 2D word path (2026-11-24)

The "left open" items of §7.1, done in `rtl/ragepro.v` / `rtl/ragepro_2d.v` (design and sim numbers:
`docs/phase5.md` "2D word path and direct registers"; sim 9.2.2 with the RTL card now reaches the Finder,
`docs/debug_922_crash.md` §13.3). Block-0 registers (CRTC, cursor, DAC, CLOCK/BUS/MEM_CNTL, GP_IO, GEN_TEST) no
longer wait for the engine; fills, blits and tiled blits go a VRAM word at a time with burst reads.

**Board** (MiSTer1, `run922m.sh`, `FW=bs/jitrom_ring3d.bin`, `G3X="--cfg 0xa0=1"`, 9.2.2 from USB; Finder at
640×480 15 bpp with the tiled desktop picture). Window drags scripted from Linux (`p922/rp2d/wdrag.sh`): seam ADB
mouse writes (`0xFF200070`) steered by `crsrmem` (note: it prints `Mouse=(h,v)`), 6 cycles of press on the
"untitled" title bar → drag 176 px down / 150 px right → drop → drag back = 12 drags. Ring 3 (slow MMIO > 5 ms)
snapshots before and after:

| Core | rbf | MMIO_TMO during drags | card accesses > 5 ms during drags | at start-up |
|---|---|---|---|---|
| mouse fix only (old engine) | `MacG3_mouse2.rbf` | flat (0x98) | 9, max **31.4 ms** (DST_Y_X, pc 0x899514) | — |
| word path, plain blits (fit 1, 24,763 ALMs) | `MacG3_rp2d.rbf` `cfb3ac88…` | flat (0x98) | 13, max 18.6 ms | 83–134 ms (SRC_OFF_PITCH writes behind tiled desktop blits) |
| + tiled sources (fit 2, 25,099 ALMs, clk_sys +1.042 ns, HDMI +0.556, hold ≥ +0.244) | `MacG3_rp2d2.rbf` `6a9efb01…` | flat (0x98) | **0** | max 19.1 ms |

The 0x98 timeouts are all non-PCI (the guest's NULL-handle writes near `0xFFFFFExx`, 62.9 ms each, §7.1), none
during the drags. Screens (VRAM dumps) after the drags: desktop picture, icons and window intact. Not tested:
32 bpp (the scanout already saturates the VRAM port there) and text-heavy screens (host-data expansion is still
pixel by pixel).

Follow-ups (same day): fast pixel path (patterns, text) and scanout pipelining (`docs/phase5.md`). The first
pipelined core (`MacG3_rp2d3.rbf`, writes also taken while reads were open) stalled 9.2.2 near the Finder on
MiSTer1 in 2 of 2 runs (Ticks frozen, VBL pending, disk idle, guest polling the ESCC; grey desktop, empty menu
bar; NK log clean); no sim run reproduced it. A run with the scripted drags during the boot was invalid anyway: after
a core reload `vblwatch` shows the previous run's `app=Finder` from guest RAM, so wait for the boot before
trusting it. Bisect on the board: overlap off (`MacG3_rp2d4.rbf`, 25,100 ALMs) → Finder; scanout-only overlap
(`MacG3_rp2d5.rbf` `a8accfb1…`, 25,070 ALMs, clk_sys +1.371 ns, HDMI +0.448, hold ≥ +0.246) → Finder, and with it
the 12 drags: MMIO_TMO flat (0x98), **0** card accesses over 5 ms, start-up max 19.1 ms, screen intact. This is the
committed RTL; the fit-2 core (no follow-ups) also reached the Finder again in a control run.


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
| later | H2F/ACP latency + throughput numbers (Phase 0 carry-over), Linux-process `mister` backend (dev path through `/dev/mem` + g3mem), Main_MiSTer launcher, ADB from MiSTer input, Rage Pro + VRAM (Phase 5) | — |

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
| 0x04 | VERSION | `0x00030001` |
| 0x08 | CTRL | bit0 chipset reset, bit1 DMA enable, bit2 IRQ mirror enable |
| 0x0C | STATUS | bit0 `irq_out`, bit1 ESCC RX ready, bit2 UART TX FIFO empty |
| 0x10/0x14 | RAM_BASE / RAM_SIZE | host PA / bytes of guest RAM (defaults `0x28000000` / 64 MB) |
| 0x18/0x1C | ROM_BASE / ROM_SIZE | host PA / bytes of the ROM copy (`0x27000000` / 4 MB) |
| 0x20 | IRQ_ADDR | host PA of the IRQ word (`0x27800000`) |
| 0x24 | MMIO_CNT | H2F accesses |
| 0x28 | MMIO_TMO | H2F accesses without `cpu_ack` |
| 0x2C | DMA_CNT | DBDMA accesses |
| 0x30 | DMA_ERR | DBDMA accesses outside RAM/ROM, AXI error responses |
| 0x34 | AUDIO_CNT | AWACS frames |
| 0x38 | IRQ_WR | IRQ mirror writes |
| 0x3C | LAST_PA | last H2F guest PA |
| 0x40 | CON_TX | read: bit8 valid, [7:0] next console byte (pops) |
| 0x44 | CON_RX | write: byte to the ESCC ch A receiver; read: bit0 = can accept |
| 0x48 | CYCLES | free-running `clk_sys` counter |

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
| Chime on the MiSTer audio out | frames reached `AUDIO_L/R`; not yet confirmed by ear (user) |

### M3-5: `bye` on hardware (`sw/g3cpu/tests/p3_bye.sh`)

`ok` 7 s after start; `bye` typed over `/dev/ttyS1` is echoed and accepted. Seam `LAST_PA` sampled every 3 s for
180 s afterwards: NVRAM xPRAM block (`F3073xxx`, the Toolbox reads xPRAM), MESH (`F3010xxx`: SCSI Manager bus
scan), Cuda/VIA (`F3016/7xxx`), PIC (`F30000xx`); 3.7 M MMIO accesses in the window, guest still running at the
end. ATA (`F302xxxx`) was not caught by the coarse sampling: **partial** — the sim's boot-device search is
consistent with this, a counted/trace check (per-block MMIO counters or a late trace window) is still to do.

### M3-6: product core

`/media/fat/_Computer/MacG3.rbf` is now this core (md5 `35636d8f…`); the NeXT copy is kept as
`/media/fat/macg3/p3/MacG3_placeholder_NeXT.rbf`; `MacG3.txt` (`maxcpus=1`) unchanged. The core leaves the carve-out
alone until the firmware enables DMA (CTRL = 0 after reset). Not yet done: a boot from the OSD (it reboots the
board, needs the user), and nothing starts the firmware automatically (Main_MiSTer launcher, later).

## 5. Open items

- 7 DBDMA accesses outside guest RAM/ROM in the first-light run: find the channel/address (seam could latch the first bad PA).
- Chime by ear on the MiSTer audio out (user).
- M3-5 evidence for the ATA probes (add per-window MMIO counters or a trace that starts after N accesses).
- Log ring overrun at start with `--bus-trace` (first 6 accesses lost): drain faster or trace into a RAM buffer.
- H2F/LW/ACP latency and throughput numbers (Phase 0 carry-over): 5.31 MIPS with ~29 k MMIO/s during POST vs 7.8 MIPS without I/O.
- Linux-process `mister` backend (dev path via `/dev/mem` + g3mem), Main_MiSTer launcher, ADB from MiSTer input.
- Merged to `main` 2026-11-20 with the boot-disk and Rage Pro tracks: `macg3_fpga.v` ties off the new `disk_*`/`scsi_*`/`cd_*`
  block-device ports and the `pci_*` target port (`RAGEPRO_PRESENT=0`: no Rage Pro on the board yet); `files.qip` adds
  `ata.v`/`scsi_disk.v`. Re-fit after the merge (2026-11-20): **16 115 ALMs (38 %)**, setup `clk_sys` +1.243 ns, HDMI PLL +0.602,
  hold ≥ +0.237 ns, 0 errors; the tied-off ATA/SCSI/CD models are mostly pruned. Not loaded on the board. Serving disk
  images from the HPS is open.

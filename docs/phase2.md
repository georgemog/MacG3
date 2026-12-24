# Phase 2: Co-sim + core chipset RTL

RTL and sim harness first written on `claude/sad-curie-c83453` (2026-11-12/13, Cuda fixes 2026-11-14).
Merged onto `claude/sleepy-hugle-ce5d83` (cut from `main` `86b0b9d`) on 2026-11-14, rebased onto Phase 1b, and run
end to end against the real Beige G3 ROM (`79D68D63`) for the first time.

## Summary

| Item | Result |
|---|---|
| Patch series | phase0 → phase1 → phase1b (0012–0017) → **phase2 (0018–0021)** → jit (0100–0110) applies on pristine PearPC `2e27a1f` with GNU patch, no rejects; phase2 patches apply with no fuzz/offset; with 0021, box `check_series.sh last` (2026-11-18, tree = 4405136): native generic 11/11, armhf generic + jitc_armv7 link, 151 jit warnings (pre-existing: phase0/0004 offset 4, jit/0100 offsets + fuzz 1 in `configure.ac`, jit/0106/0107 offsets) |
| M2-2 (R-11, `pearpc_legacy`, full series) | **11/11** native on the build box, armhf testelf compiles; bare-metal firmware (LE + BE8) builds |
| M2-3 `cd sim && make` | Verilator 5.050 (macOS): `libVmacg3_top.a`, `libsimtop.a`, no warnings with the project flags |
| M2-4 `build_x86.sh` | builds `ppc` with the live `verilator` backend from a pristine tree on macOS (arm64) |
| P2-1 block bench | `cd sim && make tb`: **234/234** checks (42 before 2026-11-16, 71 before the DBDMA engine, 96 before ADB, 121 before the legacy SCC cell, 158 before the boot disks) |
| Real ROM end to end | POST → Cuda/I2C/SPD → memory config → startup chime (DBDMA → AWACS, 51928 frames) → Open Firmware 2.0f1 → `ok` on ESCC; `printenv` shows `auto-boot? false` |
| Real ROM after `bye` (2026-11-16) | NanoKernel → 68k emulator → Toolbox → SCSI bus scan on MESH (IDs 6..0, selection timeouts), ATA probes on both channels, repeated (no boot disk); xPRAM read/initialised in NVRAM |
| Boot disk (2026-11-20, §9) | SCSI disk at ID 0 on MESH (`rtl/scsi_disk.v`) backed by a raw image: the user's Mac OS 8 disk boots past the search — ROM reads the partition map and the SCSI driver (PIO), the driver reads the HFS boot blocks (LBA 96, 2 blocks) **through DBDMA channel 0**, then the MDB, catalog and the System file; also an ATA disk on IDE0 (`rtl/ata.v`, DBDMA channel 11). Host ADB input: event script / stdin / raw terminal |
| Gates | P2-3 **done** (§8), P2-4 **pass**, P2-5 **pass** (§6), P2-6 **pass**, P2-7 **pass** (guest: xPRAM in NVRAM, RTC via Cuda one-second packets) |

## 1. Reproduce

Prerequisites: Verilator 5.x (`brew install verilator`), autotools, the ROM (user-supplied, never committed), a pristine
PearPC `2e27a1f` (in a worktree the submodule is empty: `git -C <main>/sw/g3cpu/pearpc archive 2e27a1f | tar -x -C <dir>`).

```sh
cd sim && make && make tb                    # Verilated model + sim_top lib; P2-1 bench (158 checks)
PEARPC=<pristine pearpc> sw/g3cpu/build_x86.sh <build dir>
                                             # applies phase0, phase1, phase1b, phase2; configures
                                             # --enable-cpu=generic --enable-ui=none --enable-macg3=rom
                                             # with -DMACG3_VERILATOR; links libsimtop/libVmacg3_top
cp sw/g3cpu/tools/nvram_ab_false.bin <scratch>/nvram.bin    # written back at exit, use a copy
MACG3_SIM_TRACE=<scratch>/run.trace \
MACG3_SIM_CONSOLE_IN='printenv\n' MACG3_SIM_CONSOLE_EXIT=1 \
<build dir>/ppc --headless --timebase=icount --bus-backend=verilator \
    --rom-file=<rom> --bus-nvram-file=<scratch>/nvram.bin --bus-pram-file=<scratch>/pram.bin
```

- `--bus-backend=verilator` is required (the default is `pearpc_legacy`); `--timebase=icount` makes runs
  deterministic (TB = instructions / 10, bus clock = 4 × TB).
- The ESCC channel A output goes to stderr. `sim/tools/trace_console.py <trace>` extracts it from the trace.
- Linux box M2-2: `sw/g3cpu/tests/check_series.sh <work> last` (now applies phase2 and jit after phase1b; `JIT=0`
  skips jit/).

### Sim debug aids (environment, all off by default)

| Variable | Effect |
|---|---|
| `MACG3_SIM_TRACE=<file>` | every MMIO access `R/W<size> <pa> <data> pc=<pc>`; identical consecutive accesses folded (`xN`); lower-case `r`/`w` = no ack (master abort); IRQ changes as `## IRQ` |
| `MACG3_SIM_TRACE_DISK=<n>` | start the trace only at the nth disk block request (late boot debugging) |
| `MACG3_SIM_TRACE_MAX=<n>` | line limit (default 500000) |
| `MACG3_SIM_PCLOG=1` / `=2` | adds `## PC` lines when the PC moves to another 64 KB region (sampled every 64 instructions); `2` also logs r1 |
| `MACG3_SIM_RAMDUMP=<file>` | on a clean stop, write guest RAM to the file (GPRs are always printed on a clean stop) |
| `MACG3_SIM_CONSOLE_IN=<text>` | typed into ESCC ch A after the first `> ` prompt (`\n` = CR) |
| `MACG3_SIM_CONSOLE_EXIT=1` | stop cleanly when the script is done and the prompt is back |
| `MACG3_SIM_SCSI=<image>` | raw disk image (512-byte sectors, Apple partition map) as the SCSI disk at ID 0 on MESH (§9) |
| `MACG3_SIM_SCSI_RO=1` | the SCSI disk reports write protect (MODE SENSE WP, writes → DATA PROTECT) |
| `MACG3_SIM_CDROM=<.iso>` | CD image as the SCSI CD-ROM at ID 3 on MESH (2048-byte blocks, read only) (§9) |
| `MACG3_SIM_DISK=<image>` | raw disk image as the ATA disk (master) on IDE0 (§9) |
| `MACG3_SIM_DISK_WRITE=1` | guest writes go to the image files; default: kept in memory, files never changed |
| `MACG3_SIM_DISK_LOG=1` | every block request on stderr (`[sim] scsi R lba 96 count 2 pc=…`); always noted in the trace as `## DISK` |
| `MACG3_SIM_ADB=<file>` / `-` | ADB event script (or stdin, read without blocking, for piping events in live): `wait <ms>`, `wait_console <text>`, `down/up/tap <code>`, `type <text>`, `mouse <dx> <dy> [btn]`, `button <0/1>` (`sim/sim_top.cpp` "ADB input") |
| `MACG3_SIM_ADB_TTY=1` | stdin as a raw terminal: each key typed goes to the ADB keyboard (US layout, Shift added; ^C still stops) |
| `MACG3_SIM_WATCH=<pa>[,<pa>…]` | log every change of the 32-bit guest RAM word at each address (checked every 64 instructions) with pc and r24 (68k PC); trace `## WATCH` |
| SIGINT / SIGTERM | stop cleanly: NVRAM and PRAM/RTC images are saved |

`sim/tools/trace_cuda.py` decodes Cuda packets from a trace; `sim/tools/romdis.py` disassembles ROM code (capstone);
`sim/tools/trace_diff.py` compares two MMIO traces (ours vs DingusPPC, P2-3, §8).
`sw/g3cpu/tools/nvram_gen.py` builds/edits/lists the Old World OF NVRAM block (`--list` to inspect a saved image).

## 2. Architecture

```
g3cpu (PearPC generic CPU, ROM + RAM as host memory)
  └─ BusBackend "verilator" (0018, -DMACG3_VERILATOR)
       ├─ read/write  → sim_top_read/write (one access, ~4 bus clocks)
       └─ poll_irq    ← CPU core every 64 instructions: advance 4 × ΔTB bus clocks, mirror irq_out
sim/sim_top.cpp  → Vmacg3_top (rtl/macg3_top.v)
  ├─ request strobe: cpu_re/cpu_we held until ack → one-clock req_re/req_we (one side effect per access)
  ├─ grackle          CONFIG_ADDR/DATA, dev 0 MPC106, dev 0x10 Heathrow (BAR0 → heathrow_bar), dev 0x12 Rage Pro (off)
  ├─ machine ID       0xFF000004 (16 bit) = 0xBF3D
  └─ heathrow_top     512 KB at BAR0
        ├─ +0x10–0x2C PIC (LE regs), +0x34 ID, +0x38 FCR, +0x3C aux
        ├─ +0x08000 dbdma (16 channels, engine → memory master)   +0x10000 mesh (+ scsi_disk at ID 0, DBDMA ch 0, IRQ 12)
        ├─ +0x12000/+0x13000 escc (legacy + MacRISC)   +0x14000 awacs (DBDMA ch 8 sink, paced at the sample rate)   +0x15000 swim3 (floppy, DBDMA ch 1, docs/swim3.md)
        ├─ +0x16000 cuda_via (VIA + Cuda MCU model, PRAM/RTC backdoor port, ADB keyboard 2 + mouse 3, autopoll)
        ├─ +0x60000 nvram (8 KB, one byte per 16)
        ├─ +0x20000 ata (one ATA disk, DBDMA ch 11, IRQ 13)
        ├─ +0x11000 bmac (Ethernet: DBDMA ch 2 tx / ch 3 rx <-> host frame slots, IRQ 42; §12, §13)
        └─ other cells (ATA 1 +0x21000): ack, read 0
```

ROM and RAM never go through the model for the CPU. The DBDMA engine reaches them through the `dma_*` master port
of `macg3_top`: word accesses with byte enables, `dma_req` held until a one-clock `dma_ack`; `sim_top.cpp` serves
it on every clock from PearPC's `gMemory`/`gBusRom` (ROM writes dropped), the board will serve it through F2H → ACP.
DMA interrupts are one-clock pulses latched in the PIC (group 1 bits 0–9, group 2 bits 0/1) until IntClear.
`MACG3_SIM_WAV=<file>` records the AWACS output as a WAV.

Disks: `ata.v` and `scsi_disk.v` each have a sector buffer (16 × 512 bytes) and a block-device port on `macg3_top`
(`disk_*` for ATA, `scsi_*` for SCSI): the drive raises `req` with `write`, `lba`, `cnt` (1–16 sectors) and holds it
until a one-clock `ack`; the host fills (read) or drains (write) the buffer one 16-bit word per clock through
`buf_addr/buf_wdata/buf_we/buf_rdata` (word = bytes 2i, 2i+1). `sim_top.cpp` serves both ports from raw image files;
on the board the HPS will (MiSTer `sd_*` style). `present`/`size` (sectors) come from the host.

## 3. Changes in this session (divergences found with the real ROM)

| Block | Problem seen in the trace | Fix |
|---|---|---|
| 0018 | Linked `sim_top` into every build (armhf/native/bare metal need the Verilated lib); `bus_nvram_file` never registered (config exception); model only clocked on MMIO, so VIA/Cuda time stood still; Linux-only bus platform file broke the macOS build | real backend only with `-DMACG3_VERILATOR`; `init_config` registers `bus_nvram_file`/`bus_pram_file`; CPU calls `gBus->poll_irq()` every 64 instructions in that build; `__linux__` guards |
| 0019 | `mcrxr unimplemented` (PearPC) at the first OF use — the ROM has 6 `mcrxr` sites | implemented |
| 0020 | `unknown mtspr: 31:29` (SPR 959, 604 SDA) after `bye` | write ignored, read 0 |
| macg3_top | `we`/`re` held ~3 clocks until the chained registered acks returned → every side effect 3× (each console char printed 3 times, FIFOs) | one-clock request strobe |
| macg3_top | `ff000004` (Gossamer system ID, bus speed) master-aborted → ROM read bus code 7 | machine ID register 0xBF3D (SWIM3, burst ROM, PCI PRSNT pulled up, PID 1, 66.82 MHz) |
| Grackle | Heathrow modelled at dev 1 with device ID 0x0017 (Paddington); OF probes dev 0x10 → all ones; memory-controller regs 0x80–0xA0 not stored (MBER read back `ffffffff`); only exact CONFIG_ADDR/DATA addresses and 32-bit accesses decoded | 256-byte MPC106 register file with read-only IDs, Heathrow at dev 0x10 ID 0x0010 with 512 KB BAR sizing, Rage Pro behind a parameter (off), sub-word CONFIG_DATA access |
| Heathrow | PIC group 2 at 0x30 (it is at 0x10), +0x34 treated as mask2 (it is the ID register), big-endian bit order; MESH at +0x18000 (it is +0x10000); unmodelled cells (BMac SROM bit-bang at +0x11190) master-aborted with 32-clock timeouts each | PIC rewritten (LE registers, IntMode bit 31 mirrored), ID 0xF0701070 (cpu_id F0, MB 70, mon 10, FP 70), decode fixed, unmodelled cells ack with 0 |
| Cuda/VIA | TIP treated as active high, TREQ never released after BYTEACK returned high → ROM sync routine at `fff052dc` timed out 4× (15000-read polls); "startup exchange" hack on IER write; timers ran at bus clock; no I2C (ROM sizes RAM via SPD over Cuda) | rewritten from the protocol: TIP/BYTEACK/TREQ per Linux `via-cuda.c`, SR interrupts after 48/56/69 VIA clocks, TREQ 10 VIA clocks after a packet, pseudo commands, open-ended PRAM/I2C reads, error packets, ADB timeouts, VIA T1/T2 at 783 kHz, RTC, I2C devices: SPD (DIMM1 128 MB at 0x57, slots 0x56/0x55 empty), Athens clock chip 0x28, Whisper ID EEPROM 0x53; backdoor port for PRAM/RTC save/restore |
| ESCC | no register pointer, no RX; legacy +0x12000 window unmodelled | one Z85C30 cell behind both windows: legacy (+0x12000: B/A control +0/+2, B/A data +4/+6, enhanced +8/+A; +0x60 up falls through) and MacRISC (+0x13000, register = offset bits 7:4, LocalTalk regs +0x80..+0xB0); shared register pointer (+"point high"), WR2/WR9 shared, WR9 channel/hardware resets, RR0 `44` idle, RR1 `07`, RR2 (ch B status-modified vector), RR3, RR8, RR12/13/15 and the Z85C30 read aliases; Rx/Tx interrupts per WR1 + MIE on PIC sources 15 (A) / 16 (B); one-byte RX buffer fed by the sim (console input) |
| 0021 (2026-11-16) | After `bye` the 68k emulator's first `addo.` (`7f400415` at `fff660ec`) took an illegal-instruction program exception: PearPC had no OE=1 XO-form ops (stubs, not in the decode table) → 68k bus error with A7 = 0, endless recursion (§6) | addo/addco/addeo/addmeo/addzeo, subfo/subfco/subfeo/subfmeo/subfzeo, nego, mullwo, divwo, divwuo: XER[OV], SO, CR0 after XER |
| Heathrow PIC (2026-11-16) | NanoKernel acks with `0x80000000` to IntClear1/2 and dispatches on IntLevels & IntMask (`fff168d4`); our PIC ignored bit 31 and re-latched events while a line was high → CPU interrupt never dropped (2.5 M PIC accesses, Toolbox stalled) | events latch on transitions (rising; both edges in Mac OS mode, IntMode = mask1[31]); IntClear1 bit 31 in Mac OS mode clears all events; levels = raw lines (DingusPPC MacIoBase as reference) |
| P2-3 diff fixes (2026-11-16) | AWACS status read 0 (ref `00314000`) → POST skipped codec init, the TDA7433 I2C writes (`22 8a …`) and the chime DMA start; DBDMA channels decoded at a 0x200 stride with plain registers; 1-byte read of Heathrow ID `+0x35` returned the whole word; Cuda never sent one-second packets | `awacs.v`: Screamer status `00314000`, codec ctrl reads back, busy bit 24; `cuda_via.v`: TDA7433 at I2C 0x45, one-second packets (modes 1/2/3, first/missed/every 4th second carries the time), response state cleared when the host ends a read; `dbdma.v`: 32 channels × 0x100, LE control with mask, status RUN/PAUSE/WAKE/S (ACTIVE never: no engine); `heathrow_top.v`: `size` port, ID sub-word lanes |
| DBDMA engine (2026-11-16) | Audio-out channel RUN but never ACTIVE (no engine): POST skipped the startup chime that the ref plays for ~78 k status polls (§8) | `dbdma.v` rewritten: 16 channels, shared round-robin sequencer, descriptor fetch/decode, OUTPUT/INPUT (one aligned word per step, unaligned buffers), STORE/LOAD_QUAD, NOP, STOP, i/b/w conditions, xferStatus/resCount write-back, WAKE/PAUSE/FLUSH, DEAD on bad commands, interrupts; memory master port up to `macg3_top`; PIC DMA interrupt latches; `awacs.v` takes channel 8 one frame per sample period (rate from sound control) and outputs `audio_l/r`; `sim_top.cpp` serves the master, WAV capture |
| ADB (2026-11-16) | No ADB devices: every Talk timed out (`00 82`), the ref answers keyboard and mouse (`00 80 2f 40 02`, `00 80 3f 60 01`) and the Toolbox runs its address-resolution loop on them (§8) | `cuda_via.v`: keyboard at 2 (handler 2, 16-event queue, R0 key events, R2 modifiers/LEDs, SRQ with pending events) and one-button mouse at 3 (handler 1, R0 7-bit deltas with carry-over), Talk/Listen R3 address and handler changes (0, 0xFE, 1/2), SendReset; autopoll every `poll_rate` ms sends `[0, C0, Talk R0, data]` before one-second packets; input ports `adb_kbd_*`/`adb_mouse_*` up to `macg3_top`, `sim_top_adb_key()`/`sim_top_adb_mouse()` |
| MESH (2026-11-16) | SCSI Manager resets MESH, arbitrates and polls the interrupt register; the stub read 0 forever → `extb` (SCSI bus) init waited for ever at 68k `ffc1dc24` | `rtl/mesh.v` replaces `mesh_stub.v`: empty bus — MESH ID 4, ResetMesh/Arbitrate/BusFree/(Dis)Reselect → CMD_DONE, Select → selection timeout after 4096 clocks, phase commands → phase mismatch, W1C interrupt, IRQ to PIC source 12 |
| NVRAM image | `nvram_gen.py` wrote a NewWorld CHRP "common" partition at offset 0; Old World OF reads a 0x1275 block at 0x1800 | generator rewritten for the Old World block (flags, ints, string heap, checksum); `nvram_ab_false.bin` = defaults + `auto-boot? false`, `input-device`/`output-device` `ttya` |

## 4. Boot flow seen with the real ROM

| Step | Trace evidence |
|---|---|
| Grackle/Heathrow setup | `W4 fec00000 a8000080` … PICR1/2, `W4 fec00000 10800080 / W4 fee00000 000000f3` (Heathrow BAR) |
| Machine ID | `R2 ff000004 0000bf3d pc=fff040e8` |
| VIA init, Cuda sync | `W1 f3016400 30` (DDRB), sync routine `fff052dc…fff053c4` returns success on first pass |
| Cuda I2C | `22 51` (Athens read) → `01 00 22 00`; `22 50 03 e2` (Athens write); `26 01`; `25 ae 02 af` → `01 00 25 04 0c 0a 01` (SPD bytes 2–5: SDRAM, 12 rows, 10 cols, 1 bank); `25 ac 02 ad`, `25 aa 02 ab` → `02 05 01 25` (slots 2/3 empty) |
| Memory controller | MSAR/MEAR bank 0 = 0x00–0x7F (128 MB), `W4 fee00000 01000000` to MBER (bank 0 enabled, read back) |
| NVRAM | OF block read from `f3078000` (NVRAM 0x1800, `0x12 0x75` signature) |
| PCI probe | dev 0x10 Heathrow ID read, BAR sized, then OF reads Whisper personality ID over Cuda I2C (`25 a6 00 a7`) and talks to ADB (timeouts `00 82 xx`) |
| Console | ESCC ch A: banner and `ok` (§5) |

Wall time from start to the `ok` prompt plus `printenv` on this Mac (Apple Silicon, interpreter + Verilator,
`--timebase=icount`): about 3 s.

## 5. Exit criteria (PLAN.md Phase 2, TEST_PLAN §3)

| Gate | Status | Evidence |
|---|---|---|
| P2-1 block benches | **pass** | `make tb`: 158 checks, 0 failed (SCC: legacy decode of both channels, odd-byte alias, legacy↔MacRISC shared registers and pointer, RR9/RR11/RR5 aliases, point high, legacy hole and +0x80 fall-through, enhanced and LocalTalk registers, Tx IP via legacy data port → RR3/RR2 vector → PIC 15 → irq_out, reset Tx IP, Rx IP with status low/high vectors, RR8 receive, ch B Tx IP on PIC 16, WR9 hardware reset; ADB: keyboard/mouse Talk R3, absent address timeout, key events one and two per Talk, right Shift as 38, R2 modifiers and LEDs, Listen R3 handler and address moves, SendReset, mouse deltas, clamp + carry-over, button, autopoll key and mouse packets, none when stopped; DBDMA engine: register model, OUTPUT_MORE/LAST to the AWACS paced at 22050 Hz with write-back and the PIC level-8 interrupt + IntClear, WAKE refetch, NOP branch with BT in xferStatus, STORE/LOAD_QUAD, wait on S0, invalid command → DEAD, input channel without a device stays ACTIVE and aborts with an interrupt; AWACS Screamer status + codec ctrl read-back, TDA7433 I2C write/read, DBDMA ch 8 CommandPtr/RUN/clear, Heathrow ID sub-word reads, Cuda one-second mode 3 full + tick packets and off; PIC Mac OS mode: IntMode mirror, clear-all, levels, both-edge events; MESH: ID, reset, arbitrate, selection timeout, IRQ 12, interrupt/exception clear; Grackle IDs/BAR/MBER/sub-word, machine + Heathrow ID, NVRAM, ESCC RR0/RR1/pointer, VIA T1/T2/IFR/IER, VIA → PIC → irq_out and clear, Cuda sync, SET/GET_REAL_TIME, RTC +1 s after 66.8 M bus clocks, WRITE/READ_PRAM, bad command → `02 02`, ADB → `00 82`, SPD, absent DIMM → `02 05`, PRAM image save) |
| P2-2 first MMIO vs Phase 1 | done by inspection | same Grackle/Heathrow/VIA sequence as the Phase 1 `null` trace up to the first Cuda poll; from there real values replace the all-ones reads |
| P2-3 trace diff vs DingusPPC | **done** (2026-11-16) | §8: POST → OF `ok`: 5980 of the first 6000 folded MMIO accesses identical after the fixes found by the diff (5053 before); after `bye` both run the same boot-device search (MESH scan + ATA probes); remaining differences listed in §8 |
| P2-4 POST passes | **pass** | the ROM runs POST, sizes RAM over Cuda/SPD, programs Grackle banks, plays the startup chime through audio-out DBDMA (51928 frames at 22050 Hz from the ROM command list, since the DBDMA engine) and hands over to Open Firmware, which prints its banner; no error path taken |
| P2-5 boot-device search | **pass** (2026-11-16) | after `bye`: SCSI Manager scans the MESH bus (dest ID 6 → 0: Arbitrate, Select, selection timeout, `W1 f3010030 00000002 pc=ffece9d4`), the ATA driver probes both channels (`W1 f3020060 a0`, status reads `f3020160/0040/0050/0020` at `ffee2114…`, same on `f3021xxx`), SWIM3 touched; the search repeats (no boot disk): 6300 selections and 6309 ATA accesses per channel in 200 s wall. See §6 |
| P2-6 OF `ok` on ESCC, `printenv` | **pass** | console below |
| P2-7 PRAM/RTC | **pass** (guest software) | PRAM: Old World Mac OS keeps xPRAM in the NVRAM chip at 0x1300 (`f3073000`), not in Cuda. First boot with a blank xPRAM: the Toolbox reads it (68k at `680890a0`), finds no `NuMc`, writes the defaults (265 writes, `… cc 0a cc 0a … 00 02 63 00`, `4e 75 4d 63` at xPRAM 0x0C); next boot with the saved NVRAM: 570 reads, 2 writes (kept). RTC: the Toolbox enables Cuda one-second mode 3 (`1b 03`) and now receives `01 00 03 <rtc>` then tick packets `03` (31 in a 150 s run, e.g. `01 00 03 ba 00 00 02`); the P2-3 diff (§8) found the model never sent them. It sends no GET_REAL_TIME / READ_PRAM. Earlier RTL/sim evidence:
| P2-8 R-11 `pearpc_legacy` | **pass** | 11/11 (= M2-2) |

P2-6 console (ESCC channel A, escape sequences removed; from the final run of this session):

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
fcode-debug?        false               false
oem-banner?         false               false
oem-logo?           false               false
use-nvramrc?        false               false
real-base           -1                  -1
real-size           100000              100000
virt-base           -1                  -1
virt-size           100000              100000
load-base           4000                4000
pci-probe-list      -1                  -1
screen-#columns     64                  64
screen-#rows        28                  28
selftest-#megs      0                   0
boot-device         /AAPL,ROM           /AAPL,ROM
boot-file
diag-device         fd:diags            fd:diags
diag-file
input-device        ttya                kbd
output-device       ttya                screen
oem-banner
oem-logo
nvramrc
boot-command        boot                boot
 ok
0 >
```

`dev /memory .properties` in the same setup: `reg 00000000 08000000`, `available 00000000 00400000 00500000 07B00000`.

## 6. P2-5 diagnosis (resolved 2026-11-16)

Before: after `bye` the 68k emulator took a DSI at EA 0, then the Toolbox recursed with A7 = 0 and no MESH/ATA
access. Found with a scratch-build exception logger + per-instruction trace after the first DSI (not committed):

| Step | Finding |
|---|---|
| RAM layout | not the cause. SDR1 `07f80007` (512 KB HTAB at `07f80000`), NanoKernel KDP at `07f7e000`, page list at `07f5e000`: 0x7F5E identity pages (`…021`), segment 0 PMDT covers all RAM below the KDP. Only 3 PTEs valid at the first DSI: the NanoKernel fills the HTAB lazily |
| DSI at EA 0 | normal: the 68k emulator loads the 68k reset vectors (`00000000 ffc0002a`, written by the start code) from logical 0; the NanoKernel's DSI path (`fff11080`, `fff11c0c`) emulates the load with DR on, takes the nested DSI, inserts the PTE (`fff12118…`), retries, returns. A7 = 0 is the 68k reset SSP, also normal |
| real fault | the next emulated 68k instruction runs `addo. r26,r0,r0` (`7f400415`, `fff660ec`): illegal instruction in PearPC → 68k bus error → recursion. Fixed by **0021** |
| then | Toolbox runs, enables VIA in the PIC in Mac OS mode; the NanoKernel acks with bit 31 to IntClear and reads IntLevels, our PIC kept the event latched → interrupt livelock. Fixed in **heathrow_pic.v** |
| then | SCSI Manager waits for MESH command-complete interrupts that the stub never gave. Fixed with **rtl/mesh.v** (empty bus) |
| now | boot-device search on MESH and ATA, repeating without a disk (§5) |

Seen but harmless: the Toolbox's first Cuda transaction after `bye` is an empty resync (TIP low/high, no bytes);
our model answers `02 03` (error, packet too short) and the Toolbox carries on. ATA status registers read 0
(no drive modelled; the ATA cells only ack).

## 7. What's left before Phase 3

- ~~A boot disk~~ done 2026-11-20 (§9): SCSI disk on MESH and ATA disk on IDE0 with their DBDMA streams; host
  keyboard/mouse into ADB from a script, stdin or a raw terminal in the sim. On the board the HPS still has to
  serve the two block-device ports and feed `adb_*` (Phase 3).
- No display yet: past the System file the boot can only be followed through disk requests and the trace.
- Sound to the MiSTer audio output (Phase 3; `audio_l/r/stb` are on `macg3_top`).
- Rage Pro (`RAGEPRO_PRESENT`) once the Phase 5a model is integrated; OF currently sees no display.

## 8. P2-3: MMIO trace diff against DingusPPC (2026-11-16)

Reference: DingusPPC `d0fb7118` (Alpha 1.04c), built locally with the user's OK (scratchpad, not in the repo), with a
local logging change in `cpu/ppc/ppcmmu.cpp` (`DPPC_MMIO_TRACE=<file>`: one line per MMIO read/write in our trace
format, physical address = region start + offset; the diff is kept in the session notes folder as
`dingusppc-mmio-trace.diff`). Run as
`dingusppc -m pmg3dt -b <rom> -r --deterministic --rambank1_size=128 --pci_GPU= --serial_backend=stdio` with our
`nvram_ab_false.bin` wrapped in its NVRAM file header (`DINGUSPPCNVRAM\0` + LE size 8192); `bye` piped on stdin.
Compared with `sim/tools/trace_diff.py ours ref --poll-fold [--ignore f3013]` (consecutive repeats and poll cycles
of period ≤ 4 folded, pc not compared).

| Window | Result |
|---|---|
| reset → OF `ok` | first 6000 folded accesses: 5053 identical with the P2-5 model, 5980 after the fixes below, **5981** with the DBDMA engine |
| after `bye` | same flow on both: NanoKernel PIC setup, Cuda traffic, xPRAM, SCSI bus scan on MESH (selections with timeouts, ref 2968 in ~120 s), ATA probes on both channels; 1786 of the first 4000 folded accesses line up, the rest is the same interrupt-driven Cuda/PIC sequence shifted in time and ADB traffic (below) |

Found and fixed (model gaps):

- AWACS status: ref `00314000` (Screamer rev 3, Crystal, valid data), ours 0. POST (`fff042e0`) only initialises
  sound when it sees the codec: codec control writes, then I2C writes to the TDA7433 at 0x45 (`22 8a 00 19`, …),
  then audio-out DBDMA starts on a ROM command list (`W4 f300880c 2000e0ff`, `W4 f3008800 008000f0`).
- TDA7433 audio processor on I2C 0x45 (absent before: the writes would have failed with `02 05`).
- DBDMA: channel stride 0x100 (was 0x200), little-endian control with write mask, status = RUN/PAUSE/WAKE/S.
- Heathrow ID register sub-word reads (`R1 f3000035` must return `70`, returned `f0701070`).
- Cuda one-second packets: ref sends `01 00 03 <rtc>` after the Toolbox's `1b 03`; ours sent nothing (guest RTC).
- ADB (fixed, same day): ref has a keyboard (2) and mouse (3), ours had none (`00 82` timeouts). With the ADB
  devices in `cuda_via.v` the first 200 ADB responses after reset (OF's SendReset + keyboard Talk R3, the Toolbox's
  SendReset, Talk R3 to addresses 0..F, then its Listen R3 `0f fe` / `02 fe` address-resolution loop on both
  devices) are identical to the ref apart from the random address bits in Talk R3 (`42`/`4f` vs `40`). Neither run
  has input, so no autopoll packets on either side.
- Legacy SCC cell `+0x12000` (fixed 2026-11-17): ref RR0 reads `44`, ours read 0 (window not modelled). After
  `bye` the Toolbox reads channel B RR0 at `fff11a10`, hardware-resets the SCC (`09 c0`) and polls RR0 at `68084080`:
  with 0 that loop left after 2 reads, with `44` it now runs to its timeout as on the ref (ours 5029 reads, ref 2714;
  the count is timing). `escc.v` is now one Z85C30 cell behind both windows; the console RR0 also reads `44` like
  the ref (was `2c`). OF-window diff unchanged at 5981/6000; ATA probes after `bye` unchanged.
- Audio-out DBDMA (fixed with the DBDMA engine, same day): ref reports ACTIVE (`00840000`) while POST plays the
  startup chime from the ROM command list (`ffe00020`: six OUTPUT_MORE of 0x8000 bytes and one OUTPUT_LAST of 0x2b60
  from `ffe000a0`, then STOP; 207712 bytes = 51928 frames, 2.35 s at 22050 Hz); ours had no engine, so POST moved
  on at once. Now: 51928 frames played (`MACG3_SIM_WAV`), the channel ACTIVE for the whole chime, then `00800000`;
  the diff to OF `ok` is **5981/6000** (the chime polls fold the same on both). Ours polls the status 21.9 M times
  (ref ~78 k) because the icount timebase makes the poll loop cheap in guest time; the chime costs ~100 s of wall time
  in the sim.

Remaining differences (understood, not fixed):

- Cuda handshake detail: during the POST sync, ORB/SR values differ (ours TREQ negated `38`, ref `00`/`30`; SR
  leftovers `02`/`40` vs `41`/`00`); the first Toolbox transaction after `bye` gets `02 03` from ours, nothing visible
  from ref. Both complete the handshake.
- Athens read `22 51`: ref `41` (marked as a guessed ID in DingusPPC's source), ours `00`.
- NVRAM bytes `0x1252/0x1253` written by POST (`fff06b34`): RTC-derived (ref deterministic date 2001, ours `BA000000`).
- Whisper ID EEPROM read: ref streams more bytes (`… 02 00 … ff …`) after the ones ours returns.

## 9. Boot disk (2026-11-19/20)

### Which disk path

Both are modelled; the one that boots the user's image is **MESH SCSI**.

- DingusPPC `d0fb7118` (`pmg3dt`, reference only) puts its hard disk on IDE0 (`hdd_config Ide0:0`) and can also put
  one on MESH (`--hdd_img2`, SCSI ID 0). ATA was modelled first as the simpler interface (task-file registers, PIO,
  multiword DMA; no SCSI phases): with a blank 32 MB APM/HFS+ image on IDE0 the ROM (DingusPPC and ours alike)
  probes the reset signature, sends IDENTIFY, INITIALIZE DEVICE PARAMETERS (16 heads × 32), PIO READ SECTORS of
  block 0 in CHS mode — and stops: an Old World ROM loads an ATA disk's driver from a driver-map entry of type
  0x701 (`Apple_Driver_ATA`/`_ATAPI`), and an image without one is not bootable over ATA. The data register is
  byte-transparent (`R2 f3020000 00004552` for "ER").
- The user's image (`boot.vhd`, a fresh Mac OS 8 install made by the MacPPC7300 core on MiSTer1, raw, 1.5 GB) is
  SCSI-formatted: one driver, `Apple_Driver43` (type 1). Over ATA it stops after block 0 (ours and DingusPPC). The
  Beige G3 has the same MESH cell as the 7300, so the image boots unchanged from a SCSI disk on MESH.
- DingusPPC with the image on MESH ID 0 (`--hdd_img2`): INQUIRY, READ(10) of blocks 0–3 and the driver (64, 19
  blocks) by PIO through the MESH FIFO, then the driver's reads with DMA (sequence `86`, DBDMA channel 0): partition
  map again, the HFS boot blocks (96, 2 blocks), MDB, catalog, one MDB write (`2a`, sequence `85`) — and nothing more
  within 300 s.

### Models

- `rtl/ata.v`: IDE0 at +0x20000 (IDE1 still unmodelled), master only, PIC 13, DBDMA channel 11 (DMA interrupt 2).
  READ/WRITE SECTORS and MULTIPLE, READ/WRITE DMA, IDENTIFY, INITIALIZE DEVICE PARAMETERS, SET FEATURES/MULTIPLE,
  READ VERIFY, power and flush commands; CHS and LBA28; IDNF/ABRT errors; SRST; timing register +0x200.
- `rtl/scsi_disk.v` behind `rtl/mesh.v` (ID 0): selection with/without ATN (MESSAGE OUT taken and ignored), INQUIRY,
  READ/WRITE(6/10), READ CAPACITY, MODE SENSE/SELECT, REQUEST SENSE, CHECK CONDITION; status 00/02, COMMAND COMPLETE.
  MESH: 16-byte FIFO, live count register, PIO and DMA DataIn/DataOut, Status/MessageIn into the FIFO, ACK held after
  MessageIn, BusFree releases the target (or phase mismatch while it is still connected), bus status from the target.
  Other IDs keep the selection timeout.
- `sim/sim_top.cpp`: two drive units, copy-on-write overlay by default; ADB event script / stdin / raw terminal.
- No CPU patch changes.

### Run with the user's image

```sh
MACG3_SIM_SCSI=<main>/sw/disks/macos8_boot.vhd MACG3_SIM_DISK_LOG=1 MACG3_SIM_CONSOLE_IN='bye\n' \
<build>/ppc --headless --timebase=icount --bus-backend=verilator --rom-file=<rom> \
    --bus-nvram-file=nvram.bin --bus-pram-file=pram.bin          # nvram.bin = copy of nvram_ab_false.bin
```

(`sw/disks/` is gitignored; never commit an image.) After `bye` the block requests are, in order (mapped to files
with the HFS catalog):

| Requests | What | How |
|---|---|---|
| LBA 0, 1, 1, 2, 3 | driver descriptor map, partition map | ROM, READ(10) + PIO DataIn (same as DingusPPC) |
| 64 ×16, 80 ×3 | `Apple_Driver43` (19 blocks) | ROM, PIO |
| 1, 2, 3, 4 | partition map | SCSI driver, DMA |
| **96 ×2** | **HFS boot blocks** | driver: `W1 f3010000 00`, `f3010010 04` (count 0x400), `W1 f3010030 86` (DMA DataIn), DBDMA ch 0 `CommandPtr`, RUN |
| 98, 115, 2136, … | MDB, extents/catalog B-trees | DMA |
| W 98 | MDB write-back (WRITE(10), DMA out) | kept in memory |
| 267686 … | `System Folder:System` resource fork (runs of 16-block reads) | DMA |

DingusPPC stops after the first MDB write; ours goes on into the System file. In a 25-minute wall-clock run
(trace on) there were 74 reads (305 sectors) and 2 MDB writes; the Toolbox then set up the ADB devices (handler
changes on the mouse, keyboard flush), enabled the Cuda one-second packets and sat in a 68k loop at
`680661xx/680a51xx/680b37xx` with only Cuda interrupt traffic — 8 guest seconds after the RTC packets started, so
the run looked slow rather than stuck. It is a **System Error 102 (`dsOldSystem`)**, the same thing a real Beige G3
does with this disk:

- The stop registers put the 68k PC (r24 in the Mac OS 68k emulator) at `ffc0346e`: the ROM's system-error alert,
  drawing with QuickDraw, then `tst.b MBState ($172); bne` waiting for a click on Restart. Same registers on every
  run (deterministic).
- A RAM dump (`MACG3_SIM_RAMDUMP`) has `DSErrCode` ($AF0) = `0x0066` = 102.
- The System file is Mac OS 8.0 (`vers` 1/2 "8.0", made on the 7300 core). Its `boot` 3 resource checks
  `GetResource('vers',1) >= 8.00`, then `btst #2,$0B20`: set → `SysError(102)`. Low memory $100–$2800 is filled with
  `FF` by the 68k start code (`ffc00600`) and nothing in the ROM clears bit 2 of $0B20 (`MACG3_SIM_WATCH=0xB20`
  shows all its changes: bits 7/1/0 only). DingusPPC has the same value at the same point (`$0B20 = 7D FF EC 80`,
  read with its debugger), so this is ROM behaviour, not a model difference; DingusPPC just stops earlier.
- Forum reports agree that retail Mac OS 8.0 does not boot a Beige G3: it needs the G3-specific 8.0 disc, 8.1
  (with the enabler) or a standard 8.5/8.6/9.x CD.

So the disk path works as far as this image allows. Next image to use: Mac OS 8.5/8.6 or 9.x (the 7300 core runs up
to 9.1), installed on MiSTer1 the same way; it then boots here from MESH unchanged. The OF-window diff against
DingusPPC is unchanged at **5981/6000** (with the disk attached). Bench: 234/234 (ATA 44 checks, SCSI/MESH 28, ADB
script 4).

### SCSI CD-ROM and Mac OS 8.6 (2026-11-20)

- `scsi_disk.v` `IS_CD`: INQUIRY type 5 removable, 2048-byte blocks (MODE SELECT block descriptor switches 512/2048),
  READ TOC (formats 0/1, LBA/MSF), SET CD SPEED, write protect; Apple vendor MODE SENSE page 0x30
  (`APPLE COMPUTER, INC`) on both targets, which the Apple drivers ask for. `mesh.v` muxes the disk (ID 0) and the
  CD-ROM (ID 3); `cd_*` block port; `MACG3_SIM_CDROM`. DingusPPC with the 8.5 CD on MESH ID 3: ROM reads block 0 and
  the CD driver (READ(10), 2048-byte blocks), the driver sends TUR, READ CAPACITY, READ(6), INQUIRY, MODE SENSE
  page 0x30 (which DingusPPC does not have) and stops.
- Ours with the user's `Mac-OS-8.5.iso`: ROM loads the CD driver, the driver reads the partition map, patch
  partition, HFS volume and catalog, then one block of the System file — zeros — and ejects the disc
  (START STOP UNIT, LoEj). **The ISO is damaged**: its last 161 MB are zeros (incomplete download from mac-attic),
  and the System file lies there. `Mac-OS-8.6.iso` is a bare HFS volume (no partition map; 82 MB of zeros = free
  space, no file touches them) with an intact Mac OS 8.6 System Folder; the 1999 Legacy Recovery CD is a 7.6.1
  data disc.
- `sim/tools/mk_boot_disk.py` wraps a bare HFS volume into a bootable SCSI disk image, taking the partition-map
  layout and driver (`Apple_Driver43`) from another disk image (the user's `boot.vhd`); no Apple data in the repo.
  `--strip-xboo`: the 8.6 CD System carries an `xboo` resource and its `boot` 3 raises SysError 118
  (`dsUnBootableSystem`) unless the boot volume is hardware-locked (VCB attribute bit 7); the Apple hard-disk driver
  never asks MODE SENSE, so `MACG3_SIM_SCSI_RO` does not help, and renaming the resource type does.
- Mac OS 8.6 from MESH (`macos86_scsi.img`, `--strip-xboo`): ROM → driver → boot blocks (DMA) → System (≈130
  requests), `Mac OS ROM`, Extensions (AppleScriptLib, Text Encoding Converter) — 218 block requests — then the
  **Mac OS 8.6 NanoKernel enters its debugger**: native code jumps to `0x30800` (once straight from the 68k emulator
  at `6806d9d8`, once by the NanoKernel's `rfi` at `000a3cdc`), an address that now holds device-tree data, i.e. a
  stale native routine pointer; illegal instruction → "Nanokernel debugger", whose output goes to an SCC it
  expects at physical `0x74000000`/logical `FF000000` (master aborts), so its crash dump is not visible. Found with
  a scratch exception logger + jump ring buffer in the CPU core (not committed) and `MACG3_SIM_TRACE_DISK`.
  Open: why the pointer is stale — suspects are the missing display (no Rage Pro, OF has no display node) and
  CPU-core gaps in PearPC's generic interpreter (it never ran classic Mac OS).

### Mac OS 9.2.2 (2026-11-20)

The user's `macos922.vhd` (a qemu-img *dynamic* VHD; `qemu-img convert -f vpc -O raw` → `macos922.img`, 4 GB
sparse) is a Drive Setup disk with both `Apple_Driver43` (SCSI) and `Apple_Driver_ATA` partitions and an HFS+
volume in an HFS wrapper, so it boots over either path; both were run side by side (`MACG3_SIM_SCSI` /
`MACG3_SIM_DISK`), with the same result each time:

1. ~2330 (SCSI) / ~2400 (ATA, more, smaller requests) block requests: System, `Mac OS ROM`, the whole Extensions
   folder (OpenGL, QuickDraw 3D, Security, Open Transport, …) and Text Encodings — the ATA path's reads all go
   through DBDMA channel 11. Then PearPC halted: `unknown mtspr: 16:29` (SPR 944, MMCR2 on the 7400). Fixed by
   **`phase2/0022`** (writes to SPR 944–951 ignored; reads already returned 0).
2. ~3000 requests, then `*** FATAL: [CPU/FPU] fnmadd.`: none of PearPC's floating-point record forms (Rc=1) wrote
   CR1 (all were fatal stubs) and `fres` was missing. Fixed by **`phase2/0023`** (CR1 = FPSCR[FX,FEX,VX,OX]; `fres`
   = rounded single reciprocal). Box `check_series.sh last` with 0022+0023: 11/11, armhf generic + jitc_armv7
   link, 151 JIT warnings (unchanged).
3. ~3040 requests (last: System, `Preferences:System Preferences`), then no disk I/O: the CPU polls SCC channel A
   (RR0, RR1) for ever — the replacement NanoKernel's debugger waiting for serial input. Its log in RAM
   (`sim/tools/nklog.py <ramdump>`) ends with **"Blue task terminated - no exception handler registered - srr1/0
   0002d072 6806d3a4"**: at `6806d3a4` (ROM `fff6d3a4`) the 68k emulator executes `twnei r3,0` when its
   "exception in progress" flag (r25 bit 0x800) is already set, i.e. a 68k exception while handling another one;
   the replacement NanoKernel (v0227, "ROM vers 40f2") terminates the blue task. Open: which 68k exception comes
   first. Candidates: an access the model or PearPC turns into a bus error (no display/Rage Pro, unmodelled cells),
   or another CPU-core gap.

Narrowing the 9.2.2 stop (scratch CPU instrumentation, not committed):

- Just before the fatal trap the 68k emulator runs `moveq #n,d0; $FE06` glue (68k PC `2367a6`, `2368b6`, …), i.e.
  calls into the kernel. The call with selector 2 returns −1 (r3) to `6806d9c0`; the emulator then raises a 68k
  Line-F exception (vector 0x2C, which points into ROM, `ffc03052`) and dispatches through its opcode table.
- At that hand-back the emulator's registers are wrong: **r28 = 00232c90, r29 = 001ba000, r31 = ffffffe4** (its
  own values are a `68xxxxxx` dispatch base in r29 and `68fff000` in r31). Earlier −1 returns (selector 0x14) came
  back with them intact. With r29 pointing into the kernel, the dispatch jumps to `001a7780` (kernel heap code) in
  user mode; that code takes bogus DSIs, then the kernel's crash entry (`mfspr r1,SPRG0` at `001ac12c`) traps as
  privileged → the nested exception → "Blue task terminated".
- The kernel's return path (`001a9320–9378`) restores only r0, r6–r13; r14–r31 are saved/restored by
  `001a87cc`/`001a883c` (plain `stw`/`lwz` to the task context) on the scheduler path, so the bad values came from
  a path that changed r28–r31 without saving them — which on real hardware does not happen, or the failing call
  (selector 2) takes a path that real hardware never takes. Checked and correct in PearPC: exception entry MSR
  (IP/ME/ILE kept), `rfi`, `sc`, trap SRR0/SRR1, `dcbt`/`dcbtst`/`dcbz`, PVR (`00080202`, 750).
- Kernel call 2 is the code that logs "Protecting the nanokernel: ffffffe4 00043fe4" (it loads kernel values into
  r29/r31 at `0019d810/818` and fails out without restoring them). Virtual memory is not the cause: with ⌘ held at
  boot (`MACG3_SIM_ADB`, KeyMap `$178` = `00008000`) VMInit is skipped and the same call fails the same way.
- Next (see `docs/handover_boot_disk.md` §4): why that call computes the range `ffffffe4..00043fe4`; identify kernel call 2 of the `$FE06` interface and why it fails here (it may depend on hardware the
  kernel probes or on a CPU-core gap), e.g. by logging the kernel's dispatch for that call.

## 10. Divide by zero (phase2/0026, jit/0129, 2026-11-22)

With the Rage Pro RTL backing the card (`MACG3_RAGEPRO_IMPL=both`), the 9.2.2 boot executed a `divw` with a zero
divisor and PearPC's generic core entered its single-step debugger (`ppc_alu.cc:312`: `divwx`/`divwux` called
`SINGLESTEP` on `rB == 0`). The concrete semantics (`ppc_concrete_sem.h` `div_s`/`div_u`) would then have divided
anyway — SIGFPE on an x86 host for `/0` and for `0x80000000 / -1`, `__aeabi_idiv`'s own values on ARM. A 750 does
not trap: the PEM leaves rD undefined, OE=1 sets XER[OV] and XER[SO], and the Rc form sets CR0 from whatever went
into rD (with SO from XER).

Values chosen (identical in the generic core and the JIT core's interpreter functions):

| Instruction | Case | rD | XER (OE=1 only) | CR0 (Rc=1) |
|---|---|---|---|---|
| `divw[o][.]` | `rB = 0`, or `rA = 0x80000000, rB = -1` | `0xffffffff` if rA < 0, else `0` | OV = 1, SO = 1 | from rD; SO = XER[SO] |
| `divwu[o][.]` | `rB = 0` | `0` | OV = 1, SO = 1 | from rD; SO = XER[SO] |
| all | otherwise | quotient (truncated) | OV = 0, SO kept | from rD |
| OE=0 forms | any | as above | unchanged | as above |

Source: **Dolphin**, the Gekko emulator — the Gekko is a 750CXe derivative, so this is the most 750-specific
published choice (`Source/Core/Core/PowerPC/Interpreter/Interpreter_Integer.cpp`, `Interpreter::divwx`: "if (a < 0)
… UINT32_MAX; else … 0" for both overflow cases; `Interpreter::divwux`: 0). phase2/0021's `divwo`/`divwuo` already
used these values, so the OE=0 and OE=1 forms now agree. For comparison, DingusPPC (`cpu/ppc/ppcopcodes.cpp`,
`ppc_divw`/`ppc_divwu`) gives 0 for both `divw` cases ("tested on G4") and 601-specific values (rA < 0 ? 1 : −1;
`0x80000000`; `divwu` −1) — the result is implementation-specific, and the 750 user's manual only says
"undefined". Guest code that divides by zero ignores the result anyway; what matters for MacG3 is that the
generic core, the JIT and lock-step all agree and nothing traps.

- **phase2/0026**: `div_s`/`div_u` in `ppc_concrete_sem.h` return these values (covers `divw`, `divw.`, `divwu`,
  `divwu.` through the shared semantics); `ppc_opc_divwx`/`divwux` no longer call `SINGLESTEP`.
- **jit/0129**: the JIT emits `divwx`/`divwux` as interpreter calls (`GEN_INTERPRET`, no SDIV/UDIV on the
  Cortex-A9); those `cpu_jitc_armv7/ppc_alu.cc` functions had the same `SINGLESTEP` and left rD unchanged on `/0`,
  and gave `0x80000000` for `0x80000000 / -1`. Now as the generic core. Lock-step compares the JIT against those
  same interpreter functions, so it could not see the difference; the self-checking test does.
- **Test**: `sw/g3cpu/tests/gen_div_elf.py` — divw/divwu × OE × Rc × 17 operand pairs × starting XER (clear,
  SO|OV|CA), 272 cases, each checking rD, the whole XER and the whole CR against the table; exit code = failed
  checks. `test_div` in `check_series.sh` (native generic), `jd_div` in the J1-D set (`mk_jit_diff_set.sh`).
- `run_jit_diff.sh` now runs the `jl_*` (`--div`) ELFs three-way as well (generic, JIT, lock-step);
  `JL_LOCKSTEP_ONLY=1` restores the old JIT + lock-step-only check for pre-0026 binaries.

| Check (2026-11-22) | Result |
|---|---|
| Box `check_series.sh … last` (phase0 → jit/0142 incl. 0026, 0129) | native 11/11, `test_bcl` PASS, **`test_div` PASS**, J1-U 364/364, FP vectors 60 000/0 failures, armhf generic + `jitc_armv7` link, 80 JIT warnings (none in the changed functions); rc 0 |
| `mk_patched_tree.sh` | applies (60 patches) |
| MiSTer1 Linux (cpu0, no core change), `run_jit_diff.sh` generic / JIT / lock-step | **59/59** (30 `jd_<s>`, `jd_bcl/srawi/mcrxr/oe`, new **`jd_div`**, 20 `jm_`, 4 `jl_`); `jd_div` + `jl_101–104` also 5/5 three-way |
| 11 test ELFs on the board, generic / JIT / lock-step | 11/11 each |
| `jd_div` with the pre-fix board binaries (`ls/ppc-gen`, `ls/ppc-jitp`) | generic: "division by zero", single-step, SIGFPE (rc 136); JIT: exit 83 (83 failed checks) — the test catches both |

## 11. AWACS FRAME_COUNT and DBDMA accesses to device registers (2026-11-28)

Mac OS 9.2.2's sound-out DBDMA program (channel 8) starts with `LOAD_QUAD` key 6 (KEY_SYSTEM) from PA `F3014050` =
AWACS `+0x50`, result into the descriptor's `cmdDep`, then `OUTPUT_LAST` buffers, `STORE_QUAD`, `STOP`. Real Heathrow
(and DingusPPC's `xfer_quad`) serve a DBDMA address inside their own BAR from the device register. Since `8a9ce29`
(Mac OS X AppleMesh) `heathrow_top` does that for every channel and every command: any memory-master access whose
address is in the Heathrow window goes to the register bus, arbitrated with the CPU. Before that the read went to RAM
(the ACP answered `FFFFFFFF` and counted `DMA_ERR`, 9 per 9.2.2 boot on the standard core `83b86f07`).

`awacs.v` now has **`FRAME_COUNT` at `+0x50`** (DingusPPC `AWAC_FRAME_COUNT`): 32 bits, little-endian like the other
AWACS registers (the CPU and a DBDMA quad see it byte-swapped), read/write; it counts each sample frame the output DMA
delivers to the codec (`audio_stb`). DingusPPC only stores the written value and never advances it; Apple's register
name and the driver's use (sampled at each program start) say it is a running frame counter, so it counts here.
Nothing else in the sound path changed (`+0x30` clip count and `+0x40` byte swap still read 0).

Bench (`make -C sim tb`, 339 checks): CPU write/read-back of `FRAME_COUNT`; a channel-8 program `LOAD_QUAD` key 6 from
`F3014050` → `cmdDep` = 100, `OUTPUT_LAST` 4 frames, `LOAD_QUAD` → 104, `STORE_QUAD` key 6 → `FRAME_COUNT` = 7, and no
DBDMA access outside RAM/ROM/registers (`sim_top_dma_bad()`, now counted with or without `MACG3_SIM_DMA_LOG`). Main
before this change fails 4 checks (reads 0); the pre-`8a9ce29` RTL fails them with `cmdDep` `FFFFFFFF` and 3 accesses
sent out, the board symptom. Sim 9.2.2 lock-step (IMPL=both, lat 24 busy 20, SCSI, `bye`, Return at 9 092): Finder at
17 894 reads / 108 writes, VRAM 347 compares 0 differ, exit frames identical, 420 known `GUI_STAT` poll mismatches;
the only out-of-map DBDMA accesses are the 7 POST chime descriptor write-backs into ROM (`ffe000xc`), which the board's
`macg3_acp` counts as ROM-window writes, not `DMA_ERR`. Board: `docs/boards.md` §1a.

## 12. BMac Ethernet with no cable (2026-11-30)

The Beige G3's on-board 10BASE-T port is a BMac cell in Heathrow at `+0x11000`, OF node `/pci/mac-io/bmac`
(`compatible bmac`, `cell-id B0`, `reg` 11000/8200/8300, **`AAPL,interrupts` 2A 20 21** = PIC 42 for the cell, 32/33
for the transmit/receive DBDMA channels 2 and 3, `local-mac-address` read by OF from the serial EEPROM). Until now the
cell read 0. What that did, from Apple's `BMacEnet` driver (AppleBMacEthernet-1.3, APSL, read for reference) and
Linux `bmac.c` (read for reference):

- No PHY answers the bit-banged MII (`MIFCSR` data-in 0 fails the "floating" test), so the driver takes the link from
  `XCVRIF` bit 8, where **0 means link up**: Mac OS X brought `en0` up at "10 Mb/s" with station address
  `00:00:00:00:00:00` (the EEPROM read 0; the verbose boot prints `BMacEnet: Ethernet address 00:00:00:00:00:00`).
- Transmit DBDMA channel 2 had no device, so its `OUTPUT_LAST` descriptors stayed ACTIVE: the watchdog restarted the
  transmitter every second and no frame was ever freed.

`rtl/bmac.v` models the port with nothing plugged in. Registers are 16-bit little-endian, one every 0x10 bytes,
128 × 16 bits of block RAM that read back what was written, except: `CHIPID` (0x170) = `00B0`; `XCVRIF` (0x160)
bit 8 = 1 (link fail); `MIFCSR` (0x180) data-in = 1 (MDIO pulled up, no PHY); `SROMCSR` (0x190) bit 2 = EEPROM data
out (93C46-style read: start bit, opcode `10`, six address bits, dummy 0, 16 data bits; words 10–12 = station
address **00:05:02:4D:47:33** with each byte bit-reversed, as both drivers decode it; OF reads words 12, 11, 10 with
word accesses); `STAT` (0x200) clears on read; `INTDISABLE` (0x210) resets to `FFFF`; `TXRST` (0x420) bit 0 reads
0. DBDMA channel 2 gets a sink (always ready, bytes dropped), and when it has been quiet for 1024 clocks after its
last byte `STAT` bit 8 (FrameSent) is set, after the descriptor's trailing `LOAD_QUAD` of `STAT` (which reads and
clears it). The cell's interrupt (`STAT & ~INTDISABLE`) is PIC source 42 (group 2 bit 10). Receive channel 3 gets no
data, so its `INPUT` descriptors stay ACTIVE: nothing is ever received. OF's own driver (`" enet" open-dev`) sends a
frame and sees FrameSent, then polls receive for ever (as a real G3 with no cable would for a net boot).

Bench (`make -C sim tb`, 369 checks): chip ID by halfword/word/byte, read-back and byte merge, `+0x800` mirror,
`TXRST`, no-PHY `MIFCSR`, link-down `XCVRIF`, the drivers' EEPROM sequence → station address, a BMacEnet-style
transmit (`OUTPUT_LAST` 60 bytes, `LOAD_QUAD` key 6 of `STAT`, `STOP`) completing with write-back, the tx DMA
interrupt on PIC 32, FrameSent → PIC 42 → `irq_out`, clear by `STAT` read + IntClear2, masked FrameSent, and a receive
descriptor that stays ACTIVE with no write-back or PIC 33. Sim boot (generic CPU, OF `ok`, `bye`, 8.6 from SCSI):
OF's probe reads the EEPROM (217 BMac accesses), Mac OS 8.6 makes none up to where the run was stopped (1.07 G
instructions, after the System/extension loading); no hang.

**Does it help? Measured 2026-11-30/12-01 on the boards: no measurable gain; not merged.**

- Before building: Mac OS X 10.1's `Network` startup item runs `ipconfig waitall`; in the verbose boot it returns
  within one screenshot step, and the whole block from "Configuring network" to "Starting system log" (configd,
  BMacEnet attach, `ipconfig waitall`, SharedIP + IPFirewall kextloads) is 29–39 s of guest clock either way. The
  profile of an earlier boot (`jr/ox/p2`, doorbell reports) shows where the dead cell did cost: 269 k accesses to
  BMac `+0x500` (tx counters) and 45 k to the tx DBDMA channel before 150 s — BMacEnet's `_sendDummyPacket` at enable
  busy-polls the never-completing frame for its 1 s KDB timeout — then ~2 restarts of the transmitter per second
  from the watchdog. Expected gain: ~1 s plus noise.
- Board A/B, MiSTer2, kit fw `e27ef4e0`, `run_main.sh OS=osx BARGS=-v`, warm image (restored to pristine by another
  session just before), screenshots every ~11 s from 90 s after OF `ok` (`kit/bmac/oxb.sh`), interleaved:

  | Run | Core | Menu bar | Dock | "Initializing network" → "Starting system log" (guest clock) |
  |---|---|---|---|---|
  | a1w | standard `MacG3_0a009f2` | 301 s | 356 s | 30 s |
  | b1 | `MacG3_bmac1` (b44ff1de) | 301 s | 344 s | 29 s |
  | a2 | standard | 301 s | 345 s | 30 s |
  | b2 | `MacG3_bmac1` | 301 s | 344 s | 29 s |

  (a1, the cold first boot after the restore, 309 / 364 s, standard core.) Equal within the screenshot step.
  With the stub the verbose boot prints `BMacEnet: Ethernet address 00:05:02:4d:47:33`; every run ended in a clean
  Shut Down (41 s), `DMA_ERR` 0. `ifconfig` / Network preferences were not checked (needs GUI input).
- Mac OS 9.2.2 (MiSTer1, `m922c`): Finder 171 s (kit 171 s), clean Shut Down 26 s, `DMA_ERR` 0, no alert. Mac OS 8.6
  (MiSTer2, `m86b`): Finder 66 s, clean Shut Down 21 s, no alert. Whether Open Transport touches the cell on 8.6/9.2.2
  was not measured on the board (the 8.6 sim run made no BMac access after `bye`).
- Fit (box `~/Development/MacG3-bmac`, main 33aa18b + bmac, seed 1): 26,202 ALMs (63 %), worst setup slack
  +0.420 ns (HDMI PLL), emu clock +0.711 ns. rbf `b44ff1de` on both boards as `macg3/main/kit/bmac/MacG3_bmac1.rbf`
  (MGLs `kit/bmac/macg3_bmac_{osx,86,922}.mgl`); the standard core is unchanged.

## 13. BMac with a frame path to the host (2026-12-02, branch `claude/cool-kare-21a9a8`)

The stub of §12 became a working network port: frames the guest sends land in block-RAM slots that a host (the
board's `macg3_net` daemon, or the bench) reads through a window, and frames the host posts are received by the guest.
The hardware contract was taken from Apple's `BMacEnet` (AppleBMacEthernet-1.3) and Linux `bmac.c` (both read for
reference; nothing copied):

- **Transmit** (DBDMA 2): BMacEnet's entry is `OUTPUT_LAST` (wait if false, WaitSelect = S5) + `LOAD_QUAD` of STAT
  (key 6), Linux's `OUTPUT_LAST | INTR_ALWAYS | WAIT_IFCLR` with `wait_sel 0x00200020`: the BMac drives S5 of the
  channel, 1 = the frame has been taken. The model sets S5 when no bytes are pending in its holding register, so the
  wait never holds for long. `dbdma.v` now flags the unit that ends an `OUTPUT_LAST` (`dev_last`): that commits the
  frame to a slot (`TXLEN`, `TX_PUT`), if `TXCFG` bit 0 (TxMACEnable) is set and the host is attached, else it is
  dropped (counted). With both slots waiting for the host `tx_ready` is low and the channel stalls. TxFrameSent is set
  1024 clocks after the frame, as before.
- **Receive** (DBDMA 3): BMacEnet's entries are `INPUT_MORE` (interrupt if true, branch if true, cmdDep = next entry)
  + `INPUT_LAST` (interrupt always), with BranchSelect = InterruptSelect = S6; Linux uses one `INPUT_LAST |
  INTR_ALWAYS` of 1520 bytes. The chip writes the frame, 4 FCS bytes (both drivers set RXCFG `0x100`; the model writes
  zeros), then a 2-byte status, big-endian, `[13:0]` = frame + FCS bytes, bit 15 abort; the descriptor holding the
  last byte completes early (resCount = the rest). S6 is 1 from the end of a frame to the first byte of the next, so
  BMacEnet's first segment branches over the second when the frame fits. `dbdma.v`: `dev_eof`/`dev_rcnt` (the device
  has only n bytes left; the unit is clipped and the input descriptor ends after it). Linux: `nb = RX_BUFLEN -
  resCount - 2 - 4`; BMacEnet: size from the status word.
- **Link**: the Beige G3's BMac has its own 10BASE-T transceiver (no MII PHY; MIFCSR data-in stays 1), so both drivers
  take the link from XCVRIF bit 8 (0 = up), now driven by the host's CTRL bit 0.
- **Station address**: the SROM words 10–12 come from the host's MAC register (default 00:05:02:4D:47:33), so each
  board can have its own.
- **Bench race found**: the engine can pick a channel again on the clock its own `dev_stb` is in flight, before the
  device has consumed the unit, and re-read the same data (the first word of a frame came out twice). `bmac.v` holds
  `rx_ready`/`tx_ready` low while its strobe is high.

Host window (LW `0x20000`–`0x2FFFF` on the board, seam v3.8 routes it with `bk_sel`; `sim_top_net_rd/wr` in the sim;
map in the `bmac.v` header and `seam.h` `G3NET_*`): rx slots 0–3 at `+0x0000`, tx slots 0–1 at `+0x2000` (byte 4k of
a slot in lane 0 of word k), registers at `+0x3000`: ID `424D4E31`, CTRL (link, attached), MAC, TX_PUT/TX_GET,
TXLEN0/1, RX_PUT/RX_GET, RXLEN0–3, the guest's RXCFG/TXCFG/MADD/hash (for filtering), counters. The host side is on
the bridge reset, so a chipset reset never leaves a host access unanswered and the ring indices survive it.

Bench (`make -C sim tb`, 404 checks, 35 new): host ID/MAC/link, SROM from the host MAC, the guest's RXCFG/MADD/hash
seen by the host; transmit with BMacEnet's wait on S5 (frame 1), two segments at odd addresses (frame 2), a third
frame stalled until the host frees a slot, a frame dropped with TxMACEnable clear; receive with Linux's descriptor
(data, FCS zeros, status `0040`, resCount 1454, xferStatus `8440`, PIC 33, RxFrameReceived → PIC 42), BMacEnet's
two-segment entries (a 50-byte frame in the first segment with BT + S6 and the second skipped, a 200-byte frame across
both, status 204), and a frame dropped with RxMACEnable clear.

Board side: `sw/g3cpu/tools/macg3_net` (static armhf) bridges the window to `eth0` with a raw packet socket: a NIC
unicast filter for the guest MAC (default 02:47:33 + eth0's last three bytes, written before the boot with
`--set-mac`), all multicast; it delivers unicast to the guest, broadcast, all multicast while the guest has any hash
bit set (Apple 1.3 and Linux number the hash bits differently), everything in promiscuous mode, and drops the guest's
own frames when it asks (RXCFG `0x200`). It polls TX_PUT (50 µs for 20 ms after a frame, else 1 ms) and only touches
the bridge while `/tmp/CORENAME` is MacG3. No tap and no bridge on eth0, so ssh is never at risk; the price is that the
guest cannot talk to the MiSTer itself (a packet socket sends to the wire, not to the local stack). `run_main.sh
NET=1` starts it.

**Board, 2026-12-02 (MiSTer1, Mac OS 9.2.2, `run_main.sh NET=1` from `/media/fat/macg3/net`, kit untouched).**
Fit 3 (`4e35720`, rbf `ee3846ea`): 26,917 ALMs (64 %), 133 RAM blocks, worst setup slack +0.554 ns (emu clock),
HDMI +0.756, hold +0.252. (Fit 1 failed by 2.4 ns: frame length → stream word count → `rx_eof` → the DBDMA channel
pick in one clock; the geometry is now latched at frame start and the channel flags registered.)

- Mac OS 9.2.2's driver (not BMacEnet): rx descriptors `INPUT_MORE | INTR_ALWAYS` of 0x600 bytes per buffer, no
  Branch/Interrupt/WaitSelect, RXCFG `0B01`, INTDISABLE `FCFF`; MADD = the SROM address. Open Transport starts DHCP
  ~200 s after boot (~25 s after the Finder).
- Runs 1–4 (fit 2): DISCOVERs reached the router, its OFFER came back in 5 ms and was DMAed into the guest's buffers
  (frame + FCS zeros + status, as designed), but the guest never REQUESTed and fell back to 169.254.x: byte 0 of every
  received frame had been OR'ed with a stale byte (dst `02:47:33:..` arrived as `42:47:33:..`), the last stream word's
  filler bytes left in the OR-merged rx fifo. Fixed in fit 3, with a bench check (back-to-back unicast frames with a
  real header) that fails without the fix. Finding it: `memdump` takes a host PA; guest RAM is at `28000000`
  (`memdump 0 …` is Linux's RAM, whose socket buffers hold copies of the same frames).
- Runs 5–7 (fit 3): DISCOVER → OFFER → REQUEST → ACK, ARP probes, lease 192.168.1.152 (router 192.168.1.1);
  ping from a Mac on the LAN: 20/20 (3.9–196 ms, avg 20.7), 1472-byte pings 10/10, 200 × 1000 bytes at 50/s
  0 % loss (avg 5.3 ms). Finder 177–178 s (kit 171 s on 2026-12-01, other boards' noise is ±5 s: an A/B is still to
  do), DERR 0, clean Shut Down every run, eth0 and ssh unaffected (raw socket, no tap/bridge).

**Fit 4 = main `7cb69d5` (SWIM3) + BMac (`4e49e90`, rbf `5da5003c`)**: 27,669 ALMs (66 %), 166 RAM blocks, emu setup
+0.410 ns, HDMI +0.431, emu hold +0.255. SWIM3 took seam `0x00030007`, so the BMac window is seam v3.8.

- **Mac OS X 10.1 (MiSTer2)**: the stock `MacOSPuma2.img` has **no network service** (`/private/var/db/SystemConfiguration/
  preferences.xml`: `NetworkServices` and `ServiceOrder` empty, installed when the port was dead), so `configd` never
  starts DHCP: BMacEnet attaches, sends its 64-byte dummy frame at enable, link up, then silence (run 8). A test copy
  `MacOSPuma2_net.img` (pristine + a "Built-in Ethernet" / DHCP service, written on a Mac through `hdiutil`), booted
  with `run_main.sh IMGOVR=…` and its own MGL: DHCP at 179 s, lease 192.168.1.5, ping 20/20, 1472-byte pings 10/10,
  200 × 1000 B at 50/s no loss; clean Shut Down. The standard image needs the same prefs change (or Network
  preferences opened once in the guest) for OS X networking.
- **Mac OS 8.6 (MiSTer2)**: no frames at all (its Open Transport is not set to Ethernet); networking not tested there.
  A/B, empty floppy drive, no RESTORE, same MGL contents: net core NET=1 Finder 73 s, kit `fd5a86eff` 73 s, net core
  NET=0 83 s (the board's spread: the kit core gave 89–90 s in other runs today); all clean Shut Downs, DERR 0. No
  measurable cost.
- Not yet tested: a file transfer / TCP throughput (needs GUI input in the guest), 8.6 with OT on Ethernet.

**Cost of `NET=1` and the daemon's polling (2026-12-02, MiSTer1, 9.2.2 kit eae4966, no RESTORE, `net/ab1/`).** ABBA ×2:
NET=1 (macg3_net `20cf317d`: 1 ms idle poll, 50 µs spin for 20 ms after *any* frame) Finder 182/183/182/182 s, Shut
Down 36–37 s; NET=0 171 ×4, 26 s. The Linux CPU is 0 % idle throughout (Main_MiSTer busy-loops serving the guest
disk over hps_io), so every daemon wake-up is taken from the disk path. Splitting it: daemon on eth1 (polling, no
link, no traffic) 176/177 s, 26 s; `--poll-us 10000 --spin-us 0` 171/171 s, 26 s, DHCP + ping fine. So the guest's own
networking costs nothing; the polling did. macg3_net `309c5587` (branch `claude/bmac-poll`): 10 ms idle poll, spin
only after the guest transmits (wire frames wake it through ppoll anyway): Finder 172/171 s, Shut Down 26 s, ping
20/20, 1472-byte 10/10, 200 × 1000 B at 50/s 0 % loss (avg 8.2 ms).

## 14. DBDMA channel pick registered (2026-12-23, branch `claude/dbdma-pick-split`)

Every core build from 2026-12-09 to 2026-12-23 needed a fitter-seed hunt (12-09 seed 6 of 8, 12-19 seed 5 of 5, 12-23
seed 9 of 10 at +0.011 ns), always on the same clk_sys cone: MESH / SWIM3 `dma_ready` (and DBDMA `stat[1]`) →
channel eligibility → round-robin `pick_c` → `m_addr <= cptr[pick_c]` / `d_addr[pick_c]`, all in `E_PICK` in one clock.
The devices drive `dma_ready = !dma_stb && ...` combinationally from the engine's own registered strobe, so the cone
started at a DBDMA register, went through the device and back through the 16-way pick and the 16:1 muxes.

**Change (`rtl/dbdma.v`):** `E_PICK` only registers the winner (`e_c`, `rr`, `touched`) and goes to a new state
**`E_GO`**, which does the per-channel muxes by the registered `e_c` (`w_*` copies, `m_addr` from `cptr` / `d_addr`,
flush write-back). Input data (`E_XWR` writes `p_din` without re-checking ready) is now taken in `E_GO` together with a
fresh `dev_ready[e_c]` check in the same clock: `p_din`, `p_ni`, `p_eof`, `p_off`, `p_rem` are muxed by `e_c`; if the
device is no longer ready the step is dropped back to `E_PICK`. Output units keep their existing ready check at
`E_XRD`'s `m_ack`. A CPU write to the channel's control / CommandPtr during the pick clock (`touched`) drops the step in
`E_GO` instead of running it to a discarded commit (a pending flush stays pending). Cost: one clock per DMA step.

**Sim:** `make -C sim tb` 474/474 (AWACS ch 8, ATA ch 11, MESH ch 0 incl. the AppleMesh-style program, ATAPI ch 12,
BMac ch 2/3, SWIM3 ch 1).

**Timing** (box `~/Development/MacG3-dbpick`, full compile seed 9, fitter-only 1/2/5; script
`sw/g3cpu/tests/dbpick/box_build.sh`):

| Seed | worst setup (HDMI) | clk_sys setup | hold | ALMs | rbf |
|------|-------------------:|--------------:|-----:|-----:|-----|
| 9 | +0.567 | +0.787 | +0.185 | 30,120 | `142fa5c3` (board-tested) |
| 1 | +0.790 | +1.668 | +0.170 | 30,156 | `8a553e48` |
| 2 | +0.386 | +1.514 | +0.204 | 30,096 | `5ace327f` |
| 5 | +0.333 | +1.288 | +0.248 | 30,098 | `f60ebd9a` |

Before (same RTL otherwise, 10 seeds): clk_sys −0.544 … +0.011. No DBDMA path in any seed's worst 30 now; seed 9's
worst clk_sys paths are grackle `h[*]` → heathrow (+0.787), the overall worst are HDMI OSD / ascal. +~360 ALMs.

**Boards** (core `142fa5c3`, private folders `macg3/dbpick`, scripts `sw/g3cpu/tests/dbpick/t.sh` (run_main boot, cow
overlay, screenshot, clean Shut Down, configs restored) and `f.sh` (private copy of the kit `fd/fdtest.sh`)):
MiSTer1 9.2.2 FINDER 98 s; 8.6 (`cdb/macos86_scsi.img`) FINDER 42 s with the SCSI CD mounted; 9.2.2 + floppy: FDTEST
inserted after the Finder (the ROM ejects a non-boot floppy at startup) mounts, the Finder writes Desktop DB/DF and
TheVolumeSettingsFolder, `fsck_hfs -n` OK (the scripted duplicate did not run: type-select picked the OSD-mounted 9.2.2
CD). MiSTer2 OS X 10.1 Finder + Dock, volume icon, Developer Tools CD over SCSI. Every run clean Shut Down (21-31 s),
AXI errors 0, MiSTer.ini / `config/MacG3.s0-s3` / `MacG3.CFG` md5 = before. Sound not checked by ear (9.2.2 runs its
ch 8/9 sound programs at startup and reaches the Finder; OS X loads the audio driver).

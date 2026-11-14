# Phase 2: Co-sim + core chipset RTL

RTL and sim harness first written on `claude/sad-curie-c83453` (2026-11-12/13, Cuda fixes 2026-11-14).
Merged onto `claude/sleepy-hugle-ce5d83` (cut from `main` `86b0b9d`) on 2026-11-14, rebased onto Phase 1b, and run
end to end against the real Beige G3 ROM (`79D68D63`) for the first time.

## Summary

| Item | Result |
|---|---|
| Patch series | phase0 → phase1 → phase1b (0012–0017) → **phase2 (0018–0020)** → jit (0100–0110) applies on pristine PearPC `2e27a1f` with GNU patch, no rejects; phase2 patches apply with no fuzz/offset (pre-existing: phase0/0004 offset 4, jit/0100 offsets + fuzz 1 in `configure.ac`, jit/0106/0107 offsets) |
| M2-2 (R-11, `pearpc_legacy`, full series) | **11/11** native on the build box, armhf testelf compiles; bare-metal firmware (LE + BE8) builds |
| M2-3 `cd sim && make` | Verilator 5.050 (macOS): `libVmacg3_top.a`, `libsimtop.a`, no warnings with the project flags |
| M2-4 `build_x86.sh` | builds `ppc` with the live `verilator` backend from a pristine tree on macOS (arm64) |
| P2-1 block bench | `cd sim && make tb`: **42/42** checks |
| Real ROM end to end | POST → Cuda/I2C/SPD → memory config → Open Firmware 2.0f1 → `ok` on ESCC; `printenv` shows `auto-boot? false` |
| Gates | P2-4 **pass**, P2-5 **not reached** (diagnosis §6), P2-6 **pass**, P2-7 **pass at RTL/sim level**, not yet exercised by guest software |

## 1. Reproduce

Prerequisites: Verilator 5.x (`brew install verilator`), autotools, the ROM (user-supplied, never committed), a pristine
PearPC `2e27a1f` (in a worktree the submodule is empty: `git -C <main>/sw/g3cpu/pearpc archive 2e27a1f | tar -x -C <dir>`).

```sh
cd sim && make && make tb                    # Verilated model + sim_top lib; P2-1 bench (42 checks)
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
| `MACG3_SIM_TRACE_MAX=<n>` | line limit (default 500000) |
| `MACG3_SIM_PCLOG=1` / `=2` | adds `## PC` lines when the PC moves to another 64 KB region (sampled every 64 instructions); `2` also logs r1 |
| `MACG3_SIM_RAMDUMP=<file>` | on a clean stop, write guest RAM to the file (GPRs are always printed on a clean stop) |
| `MACG3_SIM_CONSOLE_IN=<text>` | typed into ESCC ch A after the first `> ` prompt (`\n` = CR) |
| `MACG3_SIM_CONSOLE_EXIT=1` | stop cleanly when the script is done and the prompt is back |
| SIGINT / SIGTERM | stop cleanly: NVRAM and PRAM/RTC images are saved |

`sim/tools/trace_cuda.py` decodes Cuda packets from a trace; `sim/tools/romdis.py` disassembles ROM code (capstone).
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
        ├─ +0x08000 dbdma   +0x10000 mesh_stub   +0x13000 escc   +0x14000 awacs   +0x15000 swim3_stub
        ├─ +0x16000 cuda_via (VIA + Cuda MCU model, PRAM/RTC backdoor port)
        ├─ +0x60000 nvram (8 KB, one byte per 16)
        └─ other cells (BMac +0x11000, ESCC legacy +0x12000, ATA +0x20000/+0x21000): ack, read 0
```

ROM and RAM never go through the model. DMA masters are not connected yet (no DBDMA transfers needed so far).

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
| ESCC | no register pointer, no RX | WR0 pointer (+"point high"), RR0/RR1, one-byte RX buffer fed by the sim (console input) |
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
| P2-1 block benches | **pass** | `make tb`: 42 checks, 0 failed (Grackle IDs/BAR/MBER/sub-word, machine + Heathrow ID, NVRAM, ESCC RR0/RR1/pointer, VIA T1/T2/IFR/IER, VIA → PIC → irq_out and clear, Cuda sync, SET/GET_REAL_TIME, RTC +1 s after 66.8 M bus clocks, WRITE/READ_PRAM, bad command → `02 02`, ADB → `00 82`, SPD, absent DIMM → `02 05`, PRAM image save) |
| P2-2 first MMIO vs Phase 1 | done by inspection | same Grackle/Heathrow/VIA sequence as the Phase 1 `null` trace up to the first Cuda poll; from there real values replace the all-ones reads |
| P2-3 trace diff vs DingusPPC | **not done** | cloning DingusPPC worked, building it was refused by the session's permission policy (it would run downloaded code); its sources were read as a behavioural reference only (Cuda protocol facts, Gossamer IDs, OF NVRAM layout), nothing copied |
| P2-4 POST passes | **pass** | the ROM runs POST, sizes RAM over Cuda/SPD, programs Grackle banks and hands over to Open Firmware, which prints its banner; no error path taken (no AWACS/DBDMA chime activity at all; the Beige plays its chime later, from Mac OS) |
| P2-5 boot-device search | **not reached** | see §6 |
| P2-6 OF `ok` on ESCC, `printenv` | **pass** | console below |
| P2-7 PRAM/RTC | **pass at RTL/sim level** | bench: PRAM write/read and RTC set/get/advance through the Cuda protocol; full runs: RTC image `BA000000` → `BA000013` after a 19 s guest run, loaded into the next run and saved as `BA0000AA` (+151 s guest); PRAM/RTC and NVRAM survive restarts via `bus_pram_file`/`bus_nvram_file`. Not exercised by guest software: OF 2.0f1 issues no PRAM/RTC commands and the Toolbox (which would) does not get that far (§6) |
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

## 6. P2-5 diagnosis (where the run stops)

With `auto-boot? true` OF 2.0f1 still stops at the `ok` prompt (with `input-/output-device ttya`); typing `bye`
continues into Mac OS. What happens then (run with `MACG3_SIM_PCLOG=2` and a scratch-build exception logger that
prints the first non-DEC exceptions; neither changes behaviour):

| Step | Evidence |
|---|---|
| OF hands over to the ROM's Mac OS start code | `## PC fff04a48 r1=00001040`, `## PC fff100d4` |
| PIC set up by the nanokernel (IntMode) | `W4 f3000028 80`, `R4 f3000024 80`, `W4 f3000018 80`, `R4 f3000014 80` |
| Emulator / nanokernel entered | `## PC 6806db08 r1=68ffffac`, `## PC fff11094 r1=07f7e000` |
| First program exception (trap, normal emulator entry) | `[EXC] type=0700 pc=6806e740 flags=00020000` |
| **DSI at EA 0**, no translation (DSISR 0x40000000) | `[EXC] type=0300 pc=6806e830 a=00000000`, then `[EXC] type=0300 pc=fff11aa8 a=00000000 msr=00001050` (`fff11aa8` = `lwz r21,-4(r19)` in the 68k emulator's operand fetch) |
| 68k code at the ROM start runs with A7 = 0 | 68k entry `FFC0002A → FFC00074` (`move.w #$2700,sr; sub.l d0,d0; …`); bus-error frame pushed below 0: `w2 ffffffa4 2700` (SR), `w4 ffffffa6 ffc0007a` (PC), `w2 ffffffaa b008` (format B, vector 2 = bus error) |
| Endless recursion | illegal-instruction exceptions alternating `pc=68060c18` / `pc=6806e740` with r1 dropping 0x5C per round; 1.23 M unacknowledged writes from `0xFFFFFFFC` down past `0xFFC00000`; no MESH/ATA/SWIM3 access ever |

No CPU-core warnings in this phase after 0020. So the Toolbox starts but logical page 0 (68k low memory) is not
mapped when the 68k emulator first touches it, which turns into a bus error with an uninitialised stack. The device
models are not involved after the handover (only the PIC is touched). The page table is built by the nanokernel from
the machine description the ROM's start code passes it (RAM bank list, ConfigInfo); OF's `/memory` node itself is
right (128 MB), so the suspect is that description.

Next steps, in order:

- Run DingusPPC's Gossamer machine on the same ROM (separate program; building it needs the user's OK in this
  setup) and compare the PC/MMIO flow of the first ~40 k instructions after `bye`.
- Dump guest RAM at the first DSI (`MACG3_SIM_RAMDUMP=<file>` on a clean stop) and read the nanokernel's system
  info / bank table (SDR1 and the PTEG for EA 0) to see which RAM range it thinks it has.
- Check how the start code sizes RAM: our RAM never aliases (a real bank above its size wraps), and reads above
  128 MB return all ones without a machine check — a sizing probe could disagree with what POST/OF saw.
## 7. What's left before Phase 3

- P2-5 (above) and guest-level P2-7 (Toolbox reading PRAM/RTC).
- P2-3 trace diff once a DingusPPC reference trace exists.
- DBDMA masters into guest RAM (not needed by POST/OF so far), AWACS DMA for the chime.
- Rage Pro (`RAGEPRO_PRESENT`) once the Phase 5a model is integrated; OF currently sees no display.

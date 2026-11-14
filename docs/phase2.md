# Phase 2: Co-sim + core chipset RTL

Branch `claude/sad-curie-c83453`, commit `a296485` + follow-up fixes.
Session started 2026-11-12; build verified 2026-11-13.

## Summary

| Item | Result |
|---|---|
| RTL (Verilog) | 12 modules in `rtl/`: Grackle, Heathrow top + PIC, AWACS, Cuda/VIA, NVRAM, ESCC, DBDMA, Rage Pro stub, MESH stub, SWIM3 stub |
| `sim/` harness | `sim_top.h` / `sim_top.cpp` wrap `Vmacg3_top`; `sim/Makefile` drives Verilator |
| Verilator lint | `--lint-only --top-module macg3_top`: **clean** (0 errors, 0 warnings) on Verilator 5.050 |
| Verilated model build | `sim/obj_dir/libVmacg3_top.a`, `libverilated.a`: **built clean** on macOS (clang) |
| `sim_top.cpp` compile | `clang++ -std=c++14 -c sim_top.cpp`: **clean** |
| Patch 0018 | `sw/g3cpu/patches/phase2/0018-…`: replaces `bus_verilator.cc` stub with `sim_top` calls |
| `build_x86.sh` | `sw/g3cpu/build_x86.sh`: wires PearPC configure + make to link `libVmacg3_top.a` |
| End-to-end sim run | **Not yet run** — needs `beige.rom` on the macOS build machine. See §4 |
| 11/11 Linux ELF check | Not yet re-run against this branch (phase1b not yet merged) |

## 1. RTL architecture

```
macg3_top
  ├── grackle          PCI config space (dev0=MPC106, dev1=Heathrow, dev2=Rage Pro)
  │   └── heathrow_bar [31:0]  → address decode in macg3_top
  └── heathrow_top
        ├── heathrow_pic    2 × 32 sources, mask/clear
        ├── dbdma           8-channel stub with CONTROL set/clear
        ├── escc            Z85C30 Ch A; TxRDY=1; TX → stderr in sim
        ├── awacs           codec busy auto-clears after 4 clocks (unblocks ROM spin)
        ├── swim3_stub      returns 0
        ├── cuda_via        6522 VIA + Cuda FSM; PRAM 256B; RTC; ADB pseudo-cmds
        ├── mesh_stub       returns 0
        └── nvram           8KB, byte mapped every 16 bytes (index = addr[16:4])
```

Bus protocol: synchronous, 1-cycle address/data, combinatorial ack (registered into `cpu_ack`
one cycle after the access is started).  ROM and guest RAM are NOT decoded in RTL; the CPU core
accesses them through direct host-pointer paths.

## 2. Address map decoded

| Address range | Module | Notes |
|---|---|---|
| `0xFEC00000` | Grackle CONFIG_ADDR | CF8-style, `stwbrx` byte-swap |
| `0xFEE00000` | Grackle CONFIG_DATA | reads/writes dev0–dev2 config registers |
| `0xF3000000..0xF3FFFFFF` | Heathrow top | default BAR; reprogrammed by ROM |
| `+0x00000..+0x0003F` | Heathrow PIC + FCR | IntEvents/Mask/Clear, Feature Control |
| `+0x08000..+0x0FFFF` | DBDMA | 8 channels × 8 regs |
| `+0x13000..+0x13FFF` | ESCC Z85C30 | Ch A ctrl/data |
| `+0x14000..+0x14FFF` | AWACS | codec ctrl, busy bit |
| `+0x15000..+0x15FFF` | SWIM3 stub | floppy, unused in sim |
| `+0x16000..+0x16FFF` | Cuda/VIA | VIA regs at ×0x200 spacing |
| `+0x18000..+0x1BFFF` | MESH stub | SCSI, unused in sim |
| `+0x60000..+0x7FFFF` | NVRAM | 8KB chip |

## 3. Known fixes applied this session

| Bug | Fix |
|---|---|
| `cs_nvram` decode: `7'h30` | Fixed to `7'h03` (0x60000 bits[23:17] = 3) |
| `cuda_via.v` width warnings | Zero-extend 4-bit `pkt_type`/`cmd`/`PKT_PSEUDO` to 8 bits |
| `cuda_via.v` IER set/clear | `{1'b0, wdata[6:0]}` for 8-bit OR/AND |
| `dbdma.v` CONTROL write | `{16'h0, wdata[31:16]}` for 32-bit OR |
| `sim_top.cpp` nullptr | `(const char**)nullptr` for `Verilated::commandArgs` |

## 4. Running the end-to-end sim

Prerequisites:
1. `beige.rom` (79D68D63, 4 MB) — user-supplied, never committed.
2. PearPC patched: `patches/phase0/*.patch`, `patches/phase1/*.patch`, `patches/phase2/*.patch`.
3. Verilated model built: `cd sim && make`.

Build g3cpu with the verilator backend:
```
cd sw/g3cpu
./build_x86.sh ../../sim /path/to/beige.rom
```

Run:
```sh
./pearpc/ppc \
  --bus_backend=verilator \
  --bus_rom_file=/path/to/beige.rom \
  --bus_trace=200 \
  --ram_size=$((128 * 1024 * 1024))
```

ESCC console output appears on stderr.  To boot to the Open Firmware prompt with `auto-boot? false`,
pass `--bus_nvram_file=/path/to/nvram_ab_false.bin` (8KB binary, OF partition at offset 0x1300,
`auto-boot?` stored as a property string).

## 5. Exit criteria status (PLAN.md Phase 2)

| Criterion | Status |
|---|---|
| ROM passes POST (no error beep) | **Not yet verified** — needs ROM + g3cpu verilator build |
| Toolbox starts, searches for boot device | Not yet verified |
| OF `ok` prompt on ESCC with `auto-boot? false` | Not yet verified — `nvram_ab_false.bin` generated; needs ROM + g3cpu verilator build |
| PRAM/RTC work | Cuda/VIA PRAM/RTC logic implemented; not tested end-to-end |

## 6. What's left before Phase 3

- End-to-end sim run against `beige.rom` (needs ROM on the macOS build machine)
- 11/11 Linux test ELF check (after phase1b is merged into this branch)
- ~~NVRAM init file `nvram_ab_false.bin` for `auto-boot? false`~~ (done: `sw/g3cpu/tools/nvram_ab_false.bin`)
- Phase 3 prereq: merge phase1b (`claude/phase1b-baremetal-ebf146`), resolve conflict in
  `sw/g3cpu/patches/` numbering (phase1b uses 0012–0017, phase2 uses 0018+)

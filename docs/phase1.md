# Phase 1: emulator refactor, cut at the bus, JIT-ready

Done 2026-11-11 on the project's DE10-Nano/MiSTer (kernel `5.15.1 #7`, NeXT-Color core loaded with Main_MiSTer
busy on CPU1, as in Phase 0). Board work ran from tmpfs during the phase; afterwards the files moved to the SD card at `/media/fat/macg3/p1` at the
user's request (the board's `/tmp` is no longer used). Nothing else was written to the SD card,
and the boot config was not changed.

## Summary

| Item | Result |
|---|---|
| BusBackend seam | `src/io/bus/` in the PearPC fork: `pearpc_legacy` (works), `null` (works), `verilator` and `mister` (documented stubs). `io_mem_*`, guest RAM allocation and PIC raise/cancel all go through it. RAM fast path unchanged. |
| Fork carrying | **Patch series** on the pinned upstream submodule: `sw/g3cpu/patches/phase1/0005–0009` after Phase 0's `0001–0004`. Rationale in `sw/g3cpu/README.md`. |
| Real-ROM boot path | `--enable-macg3=rom` flavour: no io/prom linked, no OSI/gcard hooks, `0x003333xx` opcodes are illegal instructions. 750 hard reset (MSR=IP, PC=`0xFFF00100`), PVR `0x00080202`, HID0/HID1/L2CR/ICTC/THRM/IABR/DABR/PMC model, exception prefix. |
| `test/` ELFs, board, `pearpc_legacy` | **11/11 PASS** (testelf flavour, armhf, pinned to CPU0) |
| Synthetic boot ROM, board, rom flavour | **PASS**: 13/13 checks; first MMIO accesses logged (below) |
| Real Apple boot ROM, board, rom flavour | **Runs from `0xFFF00100`** and logs its first MMIO: Grackle config, Heathrow, VIA/CUDA, AWACS (§4). The supplied image is the **Beige G3** ROM (`79D68D63`, 4 MB OldWorld), not a B&W G3 ROM. Never committed |
| `g3mem` kernel module | built against the board's own config with the matching Arm GNU 10.2 toolchain; vermagic `5.15.1 SMP mod_unload ARMv7 p2v8`; loaded from tmpfs: **64 MiB at PA 0x28000000, write-back cacheable** |
| Interpreter on g3mem vs malloc | **6.83 vs 6.83 MIPS** (final series binary): identical. Phase 0 `/dev/mem` mapping: 2.72. Exit check met. |
| Absolute speed vs Phase 0 | **6.83–6.84 MIPS = Phase 0** after moving the IRQ poll into the existing periodic block. The first version (poll every instruction) cost 7.6%. |
| CPU placement | `g3cpu` pins itself to CPU0 (`host_cpu`, default 0). Findings below. |
| A9 global timer | enabled by Linux, **199.996 MHz**, 34 ns per read from user space: the timebase source in the JIT ABI |
| Guest timebase | `timebase = host` (rom default): TB = A9 global timer / 12 = 16.667 MHz, DEC as a real-time deadline; `icount` (testelf default) unchanged. Board check: five 1 s `mftb` intervals in 4.02 s wall for 4 gaps, three 1 s DEC interrupts ~1 s apart (§4c). 6.85 MIPS host / 6.88 icount |
| JIT ABI | `docs/jit_abi.md` |

## Exit criteria (PLAN.md Phase 1)

| Criterion | Status |
|---|---|
| `BusBackend` with `pearpc_legacy`, `verilator`, `mister` | **Met**: legacy works; verilator/mister are stubs, to be filled in Phases 2–3 |
| `io_mem_*`, `gMemory`, PIC raise/cancel through the seam, RAM fast path unchanged | **Met** |
| No Linux assumptions in core/seam/JIT ABI | **Met** for the seam: syscalls only in `bus_platform_linux.cc`. The CPU core still uses `String`/`gConfig`/libc (Phase 1b removes them) |
| Endianness-neutral memory access | **Partly**: the core keeps using `sysendian.h` (`ppc_*_from_BE`), and the seam passes values in PPC significance. A BE8 build is untested (Phase 1b) |
| `g3mem` at malloc speed (≈ 6.8 MIPS) | **Met**: 6.83 vs 6.83 |
| CPU placement: g3cpu on CPU0, isolcpus/nohz_full findings recorded | **Met** (§6); boot config unchanged |
| JIT ABI defined | **Met** (`docs/jit_abi.md`) |
| HLE PROM/OSI/gcard out of the production build; reset `0xFFF00100`; PVR `0x00080202`; HID0/HID1/L2CR/ICTC/THRM | **Met** (rom flavour, §2) |
| Test ELFs pass on `pearpc_legacy` | **Met**: 11/11 on the board and on x86 |
| Emulator executes the boot ROM and logs first MMIO | **Met**: Beige G3 ROM, which is now the target machine (PLAN.md, 2026-11-11). Trace in §4b |

## Commits

| Commit | Content |
|---|---|
| `c68991a` | PLAN.md: bare-metal core #1 as the product configuration, Phase 1b |
| `5e1c84d` | `sw/kernel/g3mem/` module, uapi header, `build.sh` |
| `9053ec6` | `sw/g3cpu/tools/mk_synth_rom.py`, `tests/synth_rom.cfg`, `bench/gtprobe.c` |
| `69b7847` | `docs/jit_abi.md` |
| `b25ea23` | `sw/g3cpu/patches/phase1/0005–0009`, `build_armhf.sh` flavour argument, `sw/g3cpu/README.md` |
| `cd8a4ae` | this document |
| `d426320` | this document: exit criteria, commits, reproduce |
| `a471e38` | `patches/phase1/0010`: ROM window up to 8 MB; README; real-ROM trace in §4 |
| `f5dbb1a` | PLAN.md retargeted to Beige G3 + ATI Rage Pro |
| `fd59b31` | board files moved to `/media/fat/macg3` |
| (this commit) | `patches/phase1/0011`: host timebase + `mttbl/mttbu`; `tools/mk_tb_rom.py`, `tests/tbtest.sh`; §4c |

## 1. BusBackend

Interface (`src/io/bus/bus.h`), one C-style vtable plus pointers, so the JIT can use the pointers inline:

```c
struct BusBackend {
    const char *name;
    void  (*init_config)();  bool (*init)();  void (*done)();
    byte *(*alloc_ram)(uint32 size, uint64 &ram_pa);       // guest RAM provider
    int   (*read)(uint32 pa, uint64 &data, int size);       // MMIO, PPC significance
    int   (*write)(uint32 pa, uint64 data, int size);
    int   (*write_burst)(uint32 pa, const byte *src, uint32 len);   // posted aperture writes
    uint32 (*poll_irq)();
    byte *ram_ptr; uint32 ram_size; uint64 ram_pa;
    byte *rom_ptr; uint32 rom_pa, rom_size; uint64 rom_host_pa;
    volatile uint32 *irq_word;                              // level-sensitive INT
};
```

- **Value convention:** values are what `lwz` would load (PPC byte significance); backends own byte lanes. Upstream
  devices expected byte-reversed values, so `pearpc_legacy` swaps at its edge. `io_mem_*` survive as thin wrappers
  with the old convention for the JIT glue only.
- **CPU side** (`ppc_mmu.cc`): RAM check first (unchanged), then the ROM window (`gBusRom*`: direct pointer for
  data and code fetch), then `bus_read/bus_write`. Guest RAM comes from `gBus->alloc_ram()`.
- **IRQ:** `pic.cc` no longer calls the CPU. It drives a level word (`bus_legacy_set_irq`), and the interpreter
  polls `*gBusIrqWord` (§5). This is the same model the FPGA IRQ mirror will use.
- **Tracing:** `bus_trace = N` logs the first N MMIO accesses with the guest PC. Lock-step replay
  (`gIOReadReplay`) moved into `bus_read/bus_write`.
- **No Linux in the seam:** after `docs/baseline.md`'s bare-metal recommendation (now in `PLAN.md`), everything
  that needs a syscall sits in `bus_platform_linux.cc` (RAM via `malloc`/g3mem/`/dev/mem`, CPU pinning). A bare-metal
  build replaces that one file.

## 2. Build flavours

| | testelf | rom |
|---|---|---|
| HLE PROM (io/prom, Forth, boot loaders) | linked | **not linked** (`nm`: no `prom_*`) |
| `0x00333301..04` | host calls | illegal instruction → program exception |
| `sc` gcard OSI, gcard BAT | yes | no |
| Start | PROM loads ELF | 750 hard reset at `0xFFF00100`, MSR = `0x40` |
| PVR default | `0x000c0201` (upstream) | `0x00080202` |

750 implementation registers (both flavours; kept in `gCPU.hid[]` so the struct layout is unchanged):

| SPR | Behaviour |
|---|---|
| HID0 (1008) | stored; ICFI/DCFI/BHTCLR self-clear |
| HID1 (1009) | read-only PLL_CFG, `cpu_hid1` default `0x80000000` (3×) |
| L2CR (1017) | read-back; L2IP always reads 0 (instant global invalidate). No L2 is modelled. |
| ICTC (1019) | stored |
| THRM1–3 (1020–1022) | thermal assist with a constant 45 °C junction: TIV/TIN computed from threshold and TID when THRM3[E] and THRMn[V] are set |
| IABR/DABR (1010/1013) | stored (upstream treated writes as fatal); breakpoints not emulated |
| MMCR0/1, PMC1–4, SIA | stored, no counting |
| Exceptions | MSR[IP] and MSR[ME] kept, LE ← ILE, vector `0xFFF00000 + off` while MSR[IP]=1 (upstream cleared the whole MSR and always vectored low) |

## 3. Test results (board, armhf, `pearpc_legacy`, testelf flavour, CPU0)

```
test_loop PASS  test_alu PASS  test_mem PASS  test_dsi PASS  test_branch_loop PASS  test_fpu_exc PASS
test_fpu_arith PASS  test_altivec PASS  test_crlogical PASS  test_defflags PASS  test_mid_block PASS
=== Results: 11 passed, 0 failed, 0 skipped ===
```

The same 11/11 pass natively on the x86 build box (both flavours build there too).

## 4. Boot ROM path: first MMIO accesses

### 4a. Synthetic ROM

Before a real ROM was available, `sw/g3cpu/tools/mk_synth_rom.py` builds a 1 MB synthetic ROM that does what a
ROM's first few hundred instructions do (SPR probes, Grackle config cycles, MacIO and ESCC accesses, `sc` and an
illegal opcode through the `0xFFF00xxx` vectors, a RAM test). Board run: rom flavour, `null` backend
(`sw/g3cpu/tests/synth_rom.cfg`), `bus_trace = 200`:

```
[MacG3] bus backend: null
[MacG3] ROM: synth.rom (1024 KB) at PA fff00000
CPU: PVR=00080202
[DBG] starting client PC=fff00100...
[BUS] W4 pa=f3ff0000 data=00000040 pc=fff04008    MSR at reset = IP
[BUS] W4 pa=f3ff0004 data=00080202 pc=fff04010    PVR
[BUS] W4 pa=f3ff0008 data=80000000 pc=fff04018    HID1
[BUS] W4 pa=f3ff000c data=00000000 pc=fff0402c    HID0 after ICFI|DCFI
[BUS] W4 pa=f3ff0010 data=00200000 pc=fff04048    L2CR after L2I, L2IP polled clear
[BUS] W4 pa=f3ff0014 data=cf000001 pc=fff04064    THRM1 TIN|TIV
[BUS] W4 pa=fec00000 data=00000080 pc=fff04078    Grackle CONFIG_ADDR <- 0x80000000 (stwbrx)
[BUS] R4 pa=fee00000 data=ffffffff pc=fff04080    CONFIG_DATA (no device: master abort)
[BUS] W4 pa=f3ff0018 data=ffffffff pc=fff04084
[BUS] W4 pa=fec00000 data=a8000080 pc=fff0408c    CONFIG_ADDR <- 0x800000a8 (PICR1)
[BUS] R4 pa=fee00000 data=ffffffff pc=fff04094
[BUS] W4 pa=f3ff001c data=ffffffff pc=fff04098
[BUS] R4 pa=f3000034 data=ffffffff pc=fff040a0    MacIO register
[BUS] W4 pa=f3ff0020 data=ffffffff pc=fff040a4
[BUS] W1 pa=f3013020 data=00 pc=fff040b4          ESCC A control
[BUS] W1 pa=f3013030 data=47 pc=fff040bc          ESCC A data 'G'
[BUS] W1 pa=f3013030 data=33 pc=fff040c4          ESCC A data '3'
[BUS] W4 pa=f3ff0024 data=00000001 pc=fff040d0    sc via 0xfff00c00
[BUS] W4 pa=f3ff0028 data=00080000 pc=fff040dc    0x00333304 -> program exc (ILL)
[BUS] W4 pa=f3ff002c data=12345678 pc=fff040f4    RAM PA 0x1000
[BUS] W4 pa=f3ff00fc data=600dc0de pc=fff04100    done
synthetic ROM: PASS
```

Note the value convention at work: `stwbrx 0x80000000` to the little-endian Grackle CONFIG_ADDR shows up as PPC
value `0x00000080`. That is the byte image the FPGA bridge will see.

### 4b. Real ROM: Power Mac G3 (Beige) `79D68D63`

The user supplied `79D68D63 - Power Mac G3 desktop.ROM` (4 MB, SHA-1 `e7fc183f…955e`; strings: "Boot Beep w/Error
Beep for Grackle/Heathrow"). This is the Gossamer OldWorld ROM, not the B&W G3 (Yosemite, NewWorld: 1 MB Open
Firmware 3 boot ROM plus a Mac OS ROM file from disk). Its CPU and north-bridge start-up is the same: 750 reset at
`0xFFF00100` (image offset `0x300100`) and Grackle config cycles. The loader was limited to 1 MB, so patch 0010 sizes
the ROM window to the image (up to 8 MB, Grackle's ROM space): 4 MB at `0xFFC00000`.

Board run: rom flavour, `null` backend, CPU0, ROM copied to tmpfs only:
`./ppc-rom --headless --rom_file=beige.rom --bus_trace=100000 synth_rom.cfg`, stopped after 20 s.

```
[MacG3] ROM: beige.rom (4096 KB) at PA ffc00000
CPU: PVR=00080202
[CPU/CPU] execution started at fff00100
[BUS] W4 pa=fec00000 data=00000080 pc=fff0309c    Grackle CONFIG_ADDR <- 0x80000000 (dev 0 fn 0, reg 0)
[BUS] R4 pa=fee00000 data=ffffffff pc=fff030a4    CONFIG_DATA: vendor/device ID (null: master abort)
[BUS] W4 pa=fec00000 data=a8000080 pc=fff03114    reg 0xA8 PICR1
[BUS] W4 pa=fee00000 data=ffffffff pc=fff03130      read-modify-write
[BUS] W4 pa=fec00000 data=ac000080 pc=fff03140    reg 0xAC PICR2 (three RMW passes)
[BUS] W4 pa=fec00000 data=70000080 pc=fff031a8    reg 0x70 power management
[BUS] W4 pa=fec00000 data=10800080 pc=fff031ec    dev 1 (Heathrow) reg 0x10 BAR0
[BUS] W4 pa=fee00000 data=000000f3 pc=fff031f4      <- 0xF3000000
[BUS] W4 pa=fec00000 data=04800080 pc=fff0320c    dev 1 reg 0x04 command
[BUS] W4 pa=fee00000 data=16000000 pc=fff03214      <- 0x0016 (memory, bus master, MWI)
[BUS] R2 pa=ff000004 data=ffff pc=fff040e8
[BUS] W4 pa=fec00000 data=f0000080 pc=fff041dc    reg 0xF0 MCCR1 (memory controller)
[BUS] W4 pa=f3000024 data=00000080 pc=fff03234    Heathrow interrupt mask
[BUS] W4 pa=f3000028 data=ffffffff pc=fff03244    Heathrow interrupt clear
[BUS] W4 pa=f3000038 data=3aff3e03 pc=fff03258    Heathrow feature control
[BUS] W1 pa=f3017e00 data=10 pc=fff032e8          VIA1 (0xF3016000, regs every 0x200): IER, ACR, ORB, DDRB...
[BUS] W1 pa=f3017c00 data=84 pc=fff052d0
[BUS] R1 pa=f3016000 data=ff pc=fff052f0          x 6,666: VIA1 port B, CUDA TREQ handshake
[BUS] W1 pa=f3016000 data=ef pc=fff05330
[BUS] R1 pa=f3016000 data=ff pc=fff05334          x 30,000: CUDA retries, then gives up
[BUS] R4 pa=f3014020 data=ffffffff pc=fff042e0    AWACS (sound) status
[BUS] W4 pa=f3014010 data=00600000 pc=fff04378    AWACS codec control
[BUS] R4 pa=f3014010 data=ffffffff pc=fff042b8    x 63,275+: codec busy bit never clears: spins here
```

So the real ROM's start-up code runs correctly on the interpreter: Grackle set-up, Heathrow configuration, the CUDA
handshake. In 20 s it retired about 150 M instructions, almost all of them in wait loops. All-ones reads first make
CUDA time out, then hang the AWACS codec poll (probably the error beep). That is the expected end on a backend with no devices. Each wait loop names a
device the `verilator`/`mister` backend must answer: Grackle config space and MCCR, the MacIO interrupt controller,
VIA/CUDA, AWACS. A B&W ROM will hit Paddington and PMU/CUDA at the same addresses. Annotations are from Grackle
(MPC106) and Heathrow register maps, not checked against a disassembly.

To repeat with another ROM: `ppc-rom --headless --rom_file=<rom> --bus_backend=null --bus_trace=100000 <cfg>`
(`bus_trace` takes no negative value).

Rerun with patch 0011 (`ppc-rom-0011`) in both timebase modes, trace summarised through a pipe (`/media/fat` is
mounted `sync`, so writing a trace file there throttles the emulator): same 56 distinct accesses, same end at the
AWACS codec poll, in `icount` and `host` mode. This early ROM code does not depend on the TB rate.

### 4c. Timebase (patch 0011)

`timebase = host`: TB = global timer / 12 (16.667 MHz, Beige G3 bus 66.8 MHz / 4, `docs/jit_abi.md` §7); DEC is a
deadline in global-timer units checked every 256 instructions in the periodic block; `mttbl/mttbu` now implemented
(upstream had none). `timebase = icount` keeps upstream's TB = instructions / 10.

`tools/mk_tb_rom.py` builds a ROM that spins on `mftb` for 16,666,667 ticks five times, then takes three DEC
interrupts of 16,666,667 ticks. `tests/tbtest.sh ./ppc-rom-0011 host` on the board, markers timestamped from
`/proc/uptime` (50 ms polling):

```
[MacG3] timebase: A9 global timer
169978.01 TB marker 1      TB = 0x00ff1054
169979.04 TB marker 2      TB = 0x01fdc622
169980.08 TB marker 3
169980.98 TB marker 4
169982.03 TB marker 5      TB = 0x04fb4063   (4 intervals in 4.02 s)
169983.11 DEC interrupt 1
169984.03 DEC interrupt 2
~169984.98 DEC interrupt 3 + done marker
```

`test_bench.elf`, CPU0, binary with 0011: **6.88 MIPS** (`icount`), **6.85 MIPS** (`host`). The extra test in the
64-instruction block and one global-timer read per 256 instructions cost < 0.5 %.

## 5. g3mem and interpreter speed

`sw/kernel/g3mem/`: misc device `/dev/g3mem`, `ioctl(G3MEM_IOC_INFO)` returns `{phys, size, flags}`, `mmap` →
`remap_pfn_range` with the default (write-back, write-allocate, shareable) `vm_page_prot`. It refuses PFNs the
kernel owns. Parameters `phys` (default 0x28000000), `size` (64 MiB), `mode=reserved|cma`, readable in
`/sys/module/g3mem/parameters/`. The CMA fallback (`dma_alloc_pages`, cacheable) is implemented but not needed:
remap works. The board has `CmaTotal: 0 kB`, so `mode=cma` would also need a `cma=` boot argument.

Build (`sw/kernel/g3mem/build.sh`): the board kernel uses `STACKPROTECTOR_PER_TASK` through a GCC plugin, so the
module is built with the **same Arm GNU 10.2-2020.11** toolchain (`~/toolchains/` on the build box), against
MiSTer-devel/Linux-Kernel_MiSTer prepared with the board's own `/proc/config.gz` (diff vs tree: only
`CONFIG_HID_VADER4`). `modules_prepare` only; MODVERSIONS is off.

```
g3mem: /dev/g3mem: 64 MiB at PA 0x28000000 (reserved DDR, write-back cacheable)
```

`test_bench.elf` (1,036,179,152 guest instructions), `--memory_size=64M`, CPU0, same board load:

| Binary | RAM | MIPS |
|---|---|---|
| Phase 0 (`docs/baseline.md`) | `/dev/mem` (uncached) | 2.72 |
| Phase 0 `ppc` | malloc | 6.83, 6.83 |
| Phase 1 v1 (poll every insn) | malloc | 6.31, 6.32 |
| Phase 1 v1 (poll every insn) | g3mem | 6.31, 6.32 |
| Experiment: IRQ poll removed | malloc | 6.86, 6.86, 6.87 |
| Experiment: separate `(ops & 63)` poll test | malloc | 6.61, 6.62, 6.62 |
| **Phase 1 final** (poll inside upstream's periodic block, every 64 insns) | malloc | **6.83, 6.84** |
| **Phase 1 final** | **g3mem** | **6.83** |
| **Phase 1 final, built from the committed patch series** | malloc / g3mem | **6.83 / 6.83** (151.67 s / 151.65 s) |

The A9 interpreter loop is tight enough (≈ 117 cycles per guest instruction, but register-starved) that one extra
global-pointer load plus a compare per instruction cost 7.6%, and even a separate counter test cost 3.6%. Upstream
already tests `ops & 0x3ffff` every instruction for its progress print. Narrowing that mask to 63 and polling
inside it adds no per-instruction work (patch 0009).

**g3mem = malloc**: the cacheable mapping removes the Phase 0 uncached penalty entirely.

## 6. CPU placement (Linux dev/test configuration)

- `g3cpu` pins itself to **CPU0** (`sched_setaffinity`, config `host_cpu`). Main_MiSTer's main thread is on CPU1
  (affinity mask 2) and its offload thread on CPU0 (mask 1).
- **All device interrupts land on CPU0** (`/proc/irq/*/smp_affinity` = 3, but the GIC delivers to CPU0). Measured
  rates: dwc2 USB ≈ 8,500/s, MiSTer_fb ≈ 70/s, eth0 ≈ 14/s, plus the local timer (`twd`) at 1,000/s on each CPU.
  The emulator on CPU0 therefore shares its core with ~9.5k IRQs/s and Main's offload thread.
- Kernel options (board `/proc/config.gz`): `CONFIG_HZ_PERIODIC=y`, `CONFIG_NO_HZ_FULL` **not set** →
  `nohz_full=` has no effect on this kernel; the 1 kHz tick cannot be stopped on either CPU. `CONFIG_CPU_ISOLATION=y`
  → `isolcpus=0` would keep other tasks off CPU0 but not the tick or the IRQs. `PREEMPT_NONE`, `HZ=1000`.
- Options for the dev build, none applied (boot config untouched): `isolcpus=0` in the core's `.txt`; move the USB
  IRQ to CPU1 at runtime (`/proc/irq/50/smp_affinity`). Neither removes the tick. The product configuration
  sidesteps all of this: Linux at `maxcpus=1`, bare-metal g3cpu on core #1 with no scheduler, tick or IRQs.

## 7. Decisions and deviations

- **Patch series, not a fork branch** (`sw/g3cpu/README.md`).
- **PLAN.md edited** (commit `c68991a`, at the user's request) to fold in the bare-metal product configuration
  and Phase 1b. That changed this phase: g3mem and CPU placement are dev-build items, and the seam has no Linux
  calls.
- IRQ: level-sensitive with re-raise after `rfi` (upstream latched one interrupt per PIC event). The interpreter polls every 64 retired instructions (≈ 10 µs at 6.8 MIPS), deterministically. The JIT polls at block exits and backward branches.
- MMIO to an address no legacy device decodes is still fatal (`ppc_machine_check_exception` is a hard error upstream).
  Real Grackle master-abort semantics (all-ones, optional machine check) are for the `mister`/`verilator` backends.
  Use `null` to watch a ROM.

## 8. Reproduce

Build box: `sw/g3cpu/build_armhf.sh <out-dir> testelf|rom` (applies the phase0 + phase1 patches to a copy of
the pinned submodule; `HOST=native` for x86). g3mem: `sw/kernel/g3mem/build.sh`. Board: everything in `/media/fat/macg3/p1` (never `/tmp`). It holds
`ppc-testelf`, `ppc-rom2` (rom flavour with patch 0010; `ppc-rom` is the pre-0010 build), `video.x`, `test/`,
`g3mem.ko`, `synth.rom`, `synth_rom.cfg` and the user's `beige.rom` (never committed):

```
cd /media/fat/macg3/p1
test/run_tests.sh ./ppc-testelf                               # 11 test ELFs, testelf flavour
insmod ./g3mem.ko                                             # defaults: phys=0x28000000, 64 MiB
./ppc-testelf --headless --bus_ram=g3mem test/test_bench.cfg  # MIPS on g3mem RAM
./ppc-rom2 --headless --rom_file=synth.rom synth_rom.cfg      # synthetic ROM, null backend
./ppc-rom2 --headless --rom_file=beige.rom --bus_trace=100000 synth_rom.cfg   # Beige G3 ROM (stop with Ctrl-C)
rmmod g3mem
```

Board state after this phase: g3mem unloaded; all files in `/media/fat/macg3` (Phase 0 tools at the top level,
Phase 1 in `p1/`), including the user's ROM copy `p1/beige.rom`; nothing left in `/tmp`.

## 9. Suggested PLAN.md follow-ups

- Phase 3/§3: route the FPGA's IRQ mirror to the poll word as planned. In the dev build, consider moving the dwc2
  IRQ off the emulator core.
- Track C J1: the interpreter's IRQ poll cost shows how tight the A9 loop is. Every per-instruction memory access
  matters, so the JIT's poll stays at block exits and backward branches (`docs/jit_abi.md` §6).
- Phase 1b exit: compare LE vs BE8 interpreter on `test_bench.elf`, then decide open decision 4.
- ~~§2/§3: B&W G3 timebase~~: superseded. Target is now the Beige G3 (66.8 MHz bus); TB = global timer / 12
  (`docs/jit_abi.md` §7). PLAN.md updated 2026-11-11: Beige G3 + ATI Rage Pro, Heathrow ATA, no USB/FireWire.

# MacG3 — MiSTer Power Macintosh G3 (Blue & White) core

**Approach:** the PowerPC 750 CPU is emulated in software on the DE10-Nano's ARM HPS, using PearPC's CPU core.
Everything else (memory controller/PCI host, I/O ASIC, interrupt controller, ADB/PRAM microcontroller, storage, video, sound)
is real hardware in the Cyclone V fabric. The Mac runs Apple's own ROM; no high-level emulated firmware. Graphics: ATI Rage 128 GL with 16 MB SDRAM.

Reviewed: `github.com/sebastianbiallas/pearpc` @ `2e27a1f` (Jul 2026, PearPC 0.6pre, ~33 kLoC of CPU + device code
plus ~19 kLoC aarch64 JIT).

---

## 1. What PearPC gives us (and what it doesn't)

| PearPC part | Files | Use in this project |
|---|---|---|
| Generic PPC interpreter (G3/G4, FPU, AltiVec, MMU w/ BATs + hashed page table, TB/DEC) | `src/cpu/cpu_generic/*` (ppc_mmu 2.2k, ppc_fpu 1.4k, ppc_opc/alu/dec) | **Keep — this is the CPU.** Builds for ARMv7 as-is (portable C++). Disable AltiVec (750 has none). |
| aarch64 JIT | `src/cpu/cpu_jitc_aarch64` | Reference only. HPS is Cortex-A9 = **ARMv7 (32-bit)**, so this can't run there. **Basis for the ARMv7 JIT** (Track C, starts early): reuse translation-cache/dispatcher design and the lock-step validator. |
| x86/x86_64 JITs | `cpu_jitc_x86*` | Not used. |
| CPU→bus seam | `io/io.h` `io_mem_read/write{,64,128}`, `ppc_mmu.cc` (`gMemory`, `gMemorySize`) | **The cut line.** Everything below `io_mem_*` gets replaced by FPGA. |
| Interrupt seam | `ppc_cpu_raise_ext_exception()` / `cancel` called from `io/pic/pic.cc` | Replaced by FPGA IRQ line state. |
| HLE Open Firmware (C++ Forth/FCode, device tree, BootX/yaboot loader) | `io/prom/*` (~8k lines) | **Drop.** Runs firmware in host code, violates "only CPU emulated". Real Apple ROM replaces it. Keep only for bare-metal test ELFs during bring-up. |
| Magic opcodes (`0x00333301..04`, PROM trap, `sc` gcard OSI hook) | `ppc_dec.cc`, `ppc_opc.cc:770` | Drop from production build; keep `0x00333303/04` for test ELFs. |
| Devices: Heathrow PIC, Cuda/ADB, NVRAM, MacIO DBDMA (partial), CMD646 IDE, gcard, RTL8139/3c90x, USB stub | `io/pic`, `io/cuda`, `io/nvram`, `io/macio`, `io/ide`, ... | **Behavioural spec only** for RTL. PearPC's machine is a *virtual* Mac (fake framebuffer card, CMD646 IDE, HLE OF) — it cannot boot a real ROM, so its device set is incomplete. |
| Test ELFs + lock-step validation hooks (`gIOReadReplay`, `test/`) | `test/` | Reuse for CPU regression on ARM and in co-sim. |

Useful coincidence: PearPC's address map is already Grackle-era Mac shaped — Grackle-style PCI config at `0xFEC00000/0xFEE00000`,
Heathrow-class MacIO BAR at `0x80800000` (PIC `+0x00`, Cuda `+0x16000`), PCI mem at `0x80000000`, and CMD646 IDE — the B&W G3 chipset.

## 2. Target machine

**Requirement: ATI Rage 128 graphics with 16 MB SDRAM.** That is the onboard configuration of the
**Power Macintosh G3 Blue & White ("Yosemite", 1999)** — Rage 128 GL, 16 MB SDRAM. The Beige G3 never shipped
with a Rage 128 (Rage II+/Pro only). Two ways to meet the requirement:

| | **A. Blue & White G3 — CHOSEN** | B. Beige G3 + Rage 128 PCI card |
|---|---|---|
| Graphics | Rage 128 GL 16 MB onboard (on the PCI/AGP-style bus, own FCode in boot ROM) | Rage 128 PCI card; needs the card's expansion ROM (FCode + ndrv) supplied by user |
| Firmware | New World: 1 MB boot ROM (OF 3.x) loads "Mac OS ROM" file from disk | Old World 4 MB ROM (Toolbox + OF 2.0f1) |
| OS range | Mac OS 8.5.1–9.2.2, Mac OS X 10.0–10.4 | Mac OS 8.6/9 (ATI driver), OS X 10.0–10.2 |
| Chipset | Grackle + **Paddington** (Heathrow derivative) + **CMD646 ATA** + OHCI USB + FireWire, one ADB port via Cuda | Grackle + Heathrow (ATA in Heathrow), MESH, SWIM3 |
| PearPC overlap | High: PearPC already models **CMD646 IDE**, Heathrow-class PIC, Cuda, Grackle-style config | Medium |

**Decision (2026-11-10): A — Blue & White G3.** Option B kept only for reference. Firmware/OS are user-supplied (boot ROM dump + Mac OS install media).
USB and FireWire are deferred: the B&W ADB port (via Cuda) carries keyboard/mouse, so USB is only needed later.

Hardware to build in RTL:

| Block | Real part | Function |
|---|---|---|
| Host bridge / memory ctrl | Motorola MPC106 **Grackle** | PCI config space, memory-config regs the ROM probes for RAM sizing, ROM decode at `0xFFF00000`, PCI arbitration |
| I/O ASIC | Apple **Paddington** | PIC (2×32 sources), **DBDMA** engine (channel programs in RAM), ESCC serial (Z85C30), sound DMA, NVRAM, feature control regs |
| ATA | **CMD646** (PCI, bus-master) | Ultra ATA ch0/ch1; spec: PearPC `ide.cc`/`cd.cc` (already CMD646) |
| ADB/PRAM/RTC/power | **Cuda** (68HC05) via 6522 VIA | ADB kbd/mouse, PRAM, RTC, power/reset, I²C. Do behaviourally from PearPC `cuda.cc` + Linux `via-cuda.c`; option later: real HC05 core + dumped firmware |
| Video | **ATI Rage 128 GL, 16 MB SDRAM** | See §2a |
| Sound | Burgundy/Screamer-class codec behind Paddington sound DMA (confirm per board rev) | 16-bit stereo out → MiSTer audio; input optional |
| Deferred | OHCI USB, FireWire (TI/Lucent PHY+link), Ethernet | Later phases; stub PCI config so OF/OS don't hang |

### 2a. ATI Rage 128 GL, 16 MB SDRAM

- **PCI function:** vendor `0x1002`, Rage 128 GL device ID matching the B&W (take exact ID/revision from boot ROM device
  tree dump), BAR0 = 64 MB-aligned linear framebuffer aperture (16 MB VRAM, big-endian aperture swappers),
  BAR1 = I/O, BAR2 = 16 KB MMIO register block, expansion-ROM BAR (B&W carries the Rage 128 FCode in the boot ROM).
- **Register model** (ref: Linux `aty128fb`, XFree86 `r128` driver, DingusPPC `atirage128`-family work):
  CRTC_GEN_CNTL/H/V timing, DAC + 256-entry palette (8 bpp), 15/16/24/32 bpp, PLL (PPLL/MPLL/XCLK) with lock bits,
  MEM_CNTL (report 16 MB SDRAM, 128-bit), CONFIG_MEMSIZE, BIOS/scratch regs, GEN_INT_CNTL/STATUS (VBLANK IRQ → PIC),
  hardware cursor (64×64, 2 bpp), DDC/I²C (fake EDID), surface/aperture byte-swap control.
- **2D GUI engine** (required — Mac OS ATI driver accelerates QuickDraw): solid fill, screen→screen blit with ROP3,
  host-data blits (mono expand, colour), clipping, GUI_STAT FIFO/idle, PM4/CCE micro-engine minimal (driver may use
  PIO path only — trace it first).
- **3D engine** (setup engine, texturing, Z) used by RAVE/OpenGL/QuickTime: **stretch goal**, likely does not fit
  alongside everything else on the 5CSEBA6. Report idle/no-op cleanly so drivers fall back to software.
- **16 MB VRAM backing = MiSTer SDRAM add-on board** (dedicated, no DDR3 contention, deterministic scanout).
  - Bandwidth: 16-bit SDRAM @ ~133 MHz ≈ 266 MB/s peak. 1024×768×16bpp@60 = ~94 MB/s scanout → fine;
    1024×768×32bpp ≈ 189 MB/s → too tight with 2D engine and CPU traffic. v1: 32 bpp up to 800×600, 16 bpp up to
    1024×768 (filter mode list in fake EDID / mode table).
  - Option: DDR3-backed VRAM (FPGA DDR region) for higher 32 bpp modes, selectable at synthesis.
  - CPU access path: ARM writes go over H2F full bridge as posted 64-bit writes (fast enough); ARM reads are slow
    (~µs) — mitigated because QuickDraw on Rage 128 mostly uses the engine; measure framebuffer-read hot spots.

## 3. System architecture on DE10-Nano

**Two run configurations (decided 2026-11-10 after `docs/baseline.md` "Bare-metal option"):**

| | **Product: bare-metal on core #1** | **Development/test: Linux process** |
|---|---|---|
| How it runs | Core's `MacG3.txt` boots Linux with `maxcpus=1` (one board restart on core load); a Main_MiSTer support module loads the `g3cpu` firmware image and starts it on core #1 (system-manager CPU1 start address + reset manager), as BigMig/Emu68-A964 does | `g3cpu` userland process pinned to CPU0 (Main_MiSTer pins itself to CPU1) |
| Guest RAM | DDR carve-out mapped write-back cacheable in g3cpu's own MMU tables | `g3mem` kernel module (`remap_pfn_range`, cacheable) or `malloc` |
| Host endianness | **BE8** candidate: big-endian guest RAM needs no `REV` (decide after Phase 1b measurement) | little-endian, `LDR+REV` |
| Scheduler/tick | none: core #1 runs only g3cpu | Linux tick on the CPU (no `isolcpus` on the stock cmdline) |
| Console/debug | UART, JTAG | gdb, `perf`, qemu-arm CI, lock-step validator, `pearpc_legacy` test bench |

Both share the CPU core, the JIT and the `BusBackend` (`mister` backend). Everything that needs an OS (RAM mapping,
ROM loading, console, start-up) sits behind a small **platform layer** (`platform/linux`, `platform/baremetal`); the CPU
core and the JIT hot path contain no syscalls, `mmap` or `/dev/mem`.

```
  HPS (Cortex-A9 ×2, 800 MHz, Linux)                      FPGA fabric (Cyclone V 5CSEBA6)
 ┌───────────────────────────────────────┐               ┌───────────────────────────────────────┐
 │ core1 (bare-metal g3cpu firmware;      │  H2F AXI      │ bus bridge: AXI slave → PPC 60x-like   │
 │   dev build: Linux process on CPU0)    │  seam         │ internal bus (BE byte lanes)           │
 │   ppc750 emulator (PearPC CPU + JIT)   │──────────────▶│                                        │
 │   - RAM/ROM: direct pointers           │  MMIO for     │   Grackle │ Paddington (PIC, DBDMA,     │
 │   - MMIO: volatile bridge loads/stores │  all I/O +    │   ESCC, sound, NVRAM) │ Cuda+VIA        │
 │   - IRQ: polls cached shared word      │  VRAM aperture│   CMD646 ATA │ Rage 128 (regs, 2D eng.) │
 │ core0: Linux (maxcpus=1) + Main_MiSTer │◀──────────────│ IRQ mirror → writes line state to DDR   │
 │   ⇄ core1 via shared uncached mailbox  │               │                                        │
 └──────────────┬────────────────────────┘  F2H→ACP      │ DMA masters (DBDMA, CMD646, sound,      │
                │ L1/L2 (SCU)               (coherent)    │   Rage host-data) via F2H AXI → ACP     │
        ┌───────▼──────────────────────────────────────┐ │ Rage 128 ⇄ SDRAM board: 16 MB VRAM      │
        │ DDR3 1 GB: guest RAM (BE), ROM copy          │◀┤ hps_io: disk images, OSD, input, ROM    │
        └──────────────────────────────────────────────┘ └───────────────────────────────────────┘
```

Key decisions:

1. **Guest RAM lives in HPS DDR3, cacheable for the ARM.** RAM access is the emulator's hot path; anything slower than
   a cached load kills performance. Reserve 64–256 MB in the MiSTer FPGA DDR region. Product: map it write-back
   cacheable in the bare-metal firmware's own page tables. Dev build: map it through the `g3mem` kernel module
   (plain `/dev/mem` is uncached on ARM: 2.7 vs 6.8 MIPS, Phase 0). Point `gMemory` at it. Byte order stays
   big-endian in memory (PearPC already does this), so FPGA DMA sees native Mac byte order; on a BE8 host the
   emulator then needs no byte swaps at all.
2. **All DMA masters go through the ACP** (F2H AXI → Accelerator Coherency Port) so DBDMA descriptor fetches, ATA
   buffers, sound and 2D-engine reads/writes are coherent with the A9 caches. No software cache maintenance.
3. **16 MB VRAM in the MiSTer SDRAM module**, owned by the Rage 128 block (scanout, 2D engine, CPU aperture).
   ARM reaches it through the H2F bridge (posted writes). DDR3-backed VRAM (write-combining mapping for the ARM,
   F2SDRAM scanout) kept as a build option for high-colour/high-res modes (see §2a).
4. **ROM copied to DDR at boot** and fetched directly by the emulator (ROM code is hot). Grackle still decodes ROM
   space for completeness; writes/flash cycles go to FPGA.
5. **Everything else is MMIO over the H2F bridge.** A single `bus_read/bus_write(pa, size)` replaces
   `io_mem_read/write`: a translation table maps guest PA windows (`0x80000000–0x80FFFFFF`, `0xF0000000+`,
   Grackle config `0xFEC00000/0xFEE00000`) into the bridge window; strongly ordered, sized accesses, byte lanes
   presented in PPC order. Unmapped/ master-abort → FPGA returns error → emulator raises machine check (matches
   PearPC's `ppc_machine_check_exception`).
6. **Interrupts without syscalls:** Paddington PIC output (and Cuda/NMI) is mirrored by the FPGA into a 32-bit word in
   coherent DDR via ACP. The emulator polls it once per dispatch block (a cached load) and calls
   `ppc_cpu_raise/cancel_ext_exception`. No Linux IRQ path, and it works the same bare-metal (no GIC routing needed;
   Linux owns the GIC distributor).
7. **Timebase/decrementer stay in the CPU emulator** (they are CPU-internal on a 750), paced to ARM wall clock at
   bus/4 (e.g. 66.8 MHz bus → 16.7 MHz TB). Source: the Cortex-A9 **global timer** (MMIO in the SCU private region,
   readable with plain loads bare-metal; dev build reads it via a mapping or falls back to `clock_gettime`). The A9
   has no `CNTVCT`. A free-running FPGA counter exported via MMIO is the fallback if drift shows up.
8. **Disk images via standard MiSTer `hps_io` sector interface**, serviced by Main_MiSTer — FPGA ATA controller
   requests sectors like every other MiSTer core. The emulator does no file I/O.
9. **Launch:** a small Main_MiSTer support module (`sw/main_support`) loads the boot ROM into the carve-out, loads the
   `g3cpu` firmware image and starts core #1 when the core loads (product), or spawns the `g3cpu` process on CPU0
   (dev). Core 0 keeps Linux + Main_MiSTer for OSD, input, disk I/O. Core 0 ⇄ core 1 talk through a few shared
   uncached mailbox pages (settings, status, doorbells, log ring), as BigMig does.
10. **FPGA seam:** start from BigMig's `sys/` changes that enable the H2F AXI bridge at 0xC0000000 (stock MiSTer
   leaves it unused) and its `seam.sdc`. Avoid ARM clock changes while running: BigMig reports the 6.18 kernel's
   CPU-frequency driver gates the bridge clock (fine on the current 5.15.1).

## 4. Repository layout

```
MacG3/
  rtl/            grackle, paddington (pic, dbdma, escc, sound, nvram), cmd646, cuda_via, rage128 (+ sdram vram ctrl), bus_bridge, irq_mirror
  sys/            MiSTer framework (from Template_MiSTer)
  MacG3.qpf/.qsf  Quartus 17.0 project (built on build box)
  sw/g3cpu/       Emulator: PearPC fork (git submodule) + bus backends + cpu_jitc_armv7 + platform/{linux,baremetal}
  sw/kernel/g3mem/ Linux module: cacheable mapping of the guest-RAM carve-out (dev build)
  sw/main_support/ Main_MiSTer patch (launch g3cpu, ROM/disk mounting)
  sim/            Verilator co-sim: PearPC CPU + Verilated FPGA peripherals in one process
  tests/          PPC test ELFs, ROM boot milestones, trace compares
  docs/           register maps, memory map, references
```

## 5. Phased plan

**Assumption (2026-11-10): the PearPC interpreter on a Cortex-A9 is too slow for a usable Mac, so an ARMv7 JIT is
on the critical path from the start.** Work runs in two parallel tracks once the bus seam (Phase 1) exists:

- **Track C (CPU, software):** Phase 1b bare-metal firmware, then ARMv7 JIT, Phase J1–J5. Developed and tested against PearPC's own legacy device
  models (used only as a test bench, never in the product), so it does not wait for any RTL.
- **Track H (hardware, RTL):** Phases 2–6, developed in Verilator co-sim with the interpreter, then on MiSTer.

The interpreter stays as the reference model: lock-step validation of the JIT, fallback for not-yet-translated
opcodes, and the CPU used in Verilator co-sim (deterministic, easy to debug). The JIT is required by the Phase 4 exit
(Mac OS boot on hardware).

```
wk:      0    4    8    12   16   20   24   28   32   36   40
Phase 0  ██
Phase 1    ██
Phase 1b      ███ (bare-metal core #1, parallel with J1)
Track C       J1──J2────J3────J4──────J5 (tuning, ongoing) ───────▶
Track H       2 co-sim/chipset ──────3 HW──4 storage──5 Rage 128 ─────6 input/sound
                                                 ▲ JIT required here (Mac OS boot)
```

### Phase 0 — Baselines & JIT feasibility (1–2 wks)
- Fork PearPC as submodule. Build generic CPU core for `arm-linux-gnueabihf` (MiSTer toolchain), `--enable-cpu=generic`,
  headless (strip SDL UI).
- Run `test/` ELFs and a CPU benchmark on DE10-Nano with guest RAM in an `mmap`'d `/dev/mem` DDR region.
- Measure: interpreter guest MIPS on A9 (baseline the JIT must beat); H2F MMIO read/write latency; ACP DMA throughput.
- JIT feasibility micro-benchmarks on A9: cost of `__clear_cache` after code emit, branch-to-generated-code overhead,
  `REV`/`REV16` byte-swap load/store sequences, VFP double throughput, executable `mmap` (W^X handling) on MiSTer kernel.
- **Exit:** numbers in `docs/baseline.md`; JIT performance target fixed (see J5).
- **Result (done 2026-11-10, `5847560`):** interpreter **6.83 guest MIPS** (≈1/40–1/60 of a real 750); `/dev/mem` mapping of
  reserved DDR is **uncached** (2.7 MIPS, ~150 ns/access) → needs a kernel driver; Main_MiSTer pins itself to CPU1;
  `__clear_cache` ≈3.1 µs/KB + 2.4 µs/call; C dispatcher ≈28 cyc/block vs ≈11 linked; `REV` cheap; no FMA confirmed.
  H2F latency and ACP throughput not measured (need test core → Phase 3). See `docs/baseline.md`.

### Phase 1 — Emulator refactor: cut at the bus, JIT-ready (1–2 wks)
- Introduce `BusBackend` interface: `read(pa,size)`, `write(pa,data,size)`, `write_burst()` (posted VRAM aperture
  writes), `poll_irq()`, `ram_ptr`, `rom_ptr`.
  Backends: `pearpc_legacy` (existing devices — JIT test bench + regression), `verilator`, `mister`.
- Route `io_mem_*`, `gMemory`, PIC raise/cancel through it. Fast path for RAM unchanged.
- **No Linux assumptions** in the CPU core, `BusBackend` MMIO paths or JIT ABI: no syscalls in the hot path, no
  `mmap`/`/dev/mem` in the core; RAM/ROM providers and start-up behind the platform layer (Linux implementation now,
  bare-metal in Phase 1b). Endianness-neutral memory access macros so a BE8 host build drops the swaps.
- **`g3mem` kernel module** (from Phase 0 finding; dev/test configuration — the product maps the carve-out itself): maps the FPGA-reserved DDR guest-RAM region into `g3cpu` as normal
  write-back cacheable memory (`remap_pfn_range`), exposes its PA for the FPGA's ACP master. Built against the MiSTer
  kernel (5.15.1, Arm GNU 10.2). Fallback: CMA-backed buffer after raising `mem=`. Exit check: interpreter on the
  mapping matches `malloc` speed (≈6.8 MIPS).
- **CPU core placement (dev build):** Main_MiSTer pins itself to CPU1; run `g3cpu` on CPU0. Record
  `isolcpus`/`nohz_full` findings for the dev build only — the product sidesteps them (`maxcpus=1`, bare-metal core #1).
- **Define the JIT ABI up front** so both CPU cores and both run configurations share it: soft-TLB layout (EA page →
  host pointer, separate R/W/X, IO marker bit), C slow-path helpers (`mmu_walk`, `bus_read/write`, `raise_exception`),
  IRQ poll word address, timebase source (A9 global timer), host byte order (LE+`REV` or BE8 plain loads).
- Remove HLE PROM / OSI / gcard paths from the production build (HLE PROM stays in `pearpc_legacy` test bench only);
  reset vector `0xFFF00100` into real ROM; PVR = real 750 (`0x00080202`); HID0/HID1/L2CR/ICTC/THRM as the ROM expects
  (L2CR probe must succeed or be faked sensibly).
- **Exit:** test ELFs pass on `pearpc_legacy`; emulator starts executing the B&W boot ROM and logs first MMIO accesses.

### Phase 1b — Bare-metal g3cpu on core #1 (2–4 wks, Track C, parallel with J1)
Product configuration from `docs/baseline.md` "Bare-metal option" (after Emu68-A964 / BigMig).
- **Freestanding CPU core build:** replace `String`, `gConfig`, `ht_printf`, `sys_mutex`, C++ exceptions and libc
  file/thread use in the CPU core + `mister` backend (tiny-stl / tlsf-style allocator, as Emu68). The Linux build
  stays the development, CI, lock-step and `pearpc_legacy` target.
- **`platform/baremetal`:** start-up on core #1, own MMU tables (carve-out write-back cacheable, H2F seam at
  0xC0000000 strongly ordered, mailbox pages uncached, everything else trap), L1/L2 maintenance, UART console,
  A9 global timer, exception vectors for aborts.
- **Big-endian (BE8) host build** of the interpreter: `sysendian.h` has the hooks but is untested on BE. Keep an LE
  bare-metal build too, to compare.
- **Boot path:** `MacG3.txt` with `maxcpus=1`; Main_MiSTer support module loads ROM + firmware image into the
  carve-out and releases core #1; mailbox protocol (status, log ring, stop/reset doorbell).
- **Exit:** `test_bench.elf` runs bare-metal on core #1 with cached carve-out RAM and reports MIPS over UART/mailbox:
  **≥ 6.83 MIPS** (the Linux `malloc` figure), LE and BE8 numbers recorded; 11 `test/` ELFs pass bare-metal.
  Decide BE8 vs LE for the JIT (open decision 4).

### Track C — ARMv7 JIT (`cpu_jitc_armv7`), 12–16 wks, starts after Phase 1

Basis: PearPC `src/cpu/cpu_jitc_aarch64` (~19k lines: `jitc.cc` translation cache/dispatcher, `aarch64asm.cc` emitter,
`jitc_mmu.S`, `jitc_debug.cc` lock-step validator, per-group `ppc_*.cc` translators). Keep its structure and
translation-cache design; rewrite the emitter and register model for 32-bit ARM.

**Before J1 (≤ 1 wk): evaluate Emu68-A964's approach** — it keeps Emu68's translator written against an A64 encoder
interface and implements that interface in A32 (`shims/` single instructions, `emit/` sequences, `superinc/`
encoder headers). Applied to `cpu_jitc_aarch64` this could replace "rewrite the emitter" with "implement the encoder
interface in A32", leaving the 31→16 register mapping as the hard part (their allocator is one solution). Only
MPL-2.0 files may be reused; Emu68-A964's GPL-3.0-or-later files (ZZ9000, uaesnd, `a3d_be_soft.c`) stay out.

Design:
- **ISA mode:** ARM (A32) encodings first — simpler emitter, A9 runs them well. Thumb-2 later only if I-cache pressure
  shows up in profiles.
- **Registers:** 16 ARM GPRs vs 32 PPC GPRs. Pin `r11` = `&gCPU`, `r10` = soft-TLB base; block-local allocator caches
  the hot PPC GPRs in `r4–r9`, spills at block exits/helper calls. PPC CR field compares map onto ARM NZCV for
  cmp+branch fusion; XER[CA] onto ARM C flag where it stays live.
- **Translation unit:** per guest 4 KB physical page, basic blocks within it, direct block linking (patched branches),
  indirect branches (`bclr`/`bcctr`) via small hash lookup.
- **Memory fast path:** inline soft-TLB probe → host pointer → `LDR`+`REV` on an LE host, plain `LDR` on a BE8 host
  (guest RAM stays big-endian). Miss, IO, or unaligned-cross-page → C helper (BAT/page-table walk, bus backend for
  MMIO). Guarded/IO pages never cached in TLB.
- **Self-modifying code:** write-protect translated pages in the soft-TLB (store path checks a "has code" bit),
  invalidate page translations on hit; `icbi`/`isync` also invalidate. `__clear_cache` after each emit batch.
- **FPU:** PPC FPRs held in memory with VFPv3-D32 (32 × double regs) used as a block-local cache. Cortex-A9 has
  **no fused multiply-add** (VFPv3, not VFPv4): `fmadd`/`fmsub` emitted as mul+add by default (rounding differs by
  ≤1 ulp), with an optional precise mode calling a soft-float helper. FPSCR flags computed lazily; rounding mode
  mirrored into ARM FPSCR. No paired-single, no AltiVec (750).
- **Exceptions/timers:** precise exceptions via PC reconstruction tables per block; IRQ word and DEC/TB checked at
  block exits and backward branches; TB/DEC from ARM global timer.
- **Supervisor ops:** `mtmsr`, `rfi`, `mtsr`, `mtsdr1`, BAT writes, `tlbie`, `sync` → flush soft-TLB / translation
  context as needed (translations keyed by MSR[IR/DR/PR] context).
- **Fallback:** any untranslated opcode emits a call to the interpreter's handler for that instruction, so the JIT
  can grow incrementally while always running full workloads.

Test bench: `pearpc_legacy` backend running headless on the DE10-Nano as a Linux process (serial console, no UI),
plus `qemu-arm` on the Quartus/Linux box for fast CI of correctness (not performance). Lock-step mode (adapted
`jitc_debug.cc`) compares JIT state with the interpreter after every block. Performance gates (J2, J5) are measured
in the product configuration (bare-metal core #1) once Phase 1b exits; Linux-process numbers are recorded alongside.

| Stage | Content | Exit |
|---|---|---|
| **J1** (3 wks) | ARM emitter, dispatcher, translation cache, integer ALU/logic/rotate, branches, CR ops; everything else via interpreter fallback | `test/` ELFs pass; lock-step clean over 10⁹ instructions |
| **J2** (3 wks) | Load/store fast path + soft-TLB, string/multiple ops, `lwarx/stwcx.`, SMC invalidation, direct block linking + inline indirect-branch hash (no C dispatcher round trip), batched `__clear_cache` | Linux PPC (PearPC legacy) boots to shell over serial on DE10-Nano; **≥ 25 MIPS** on `test_bench.elf` |
| **J3** (3 wks) | VFP FPU translation, lazy FPSCR, precise-FMA option; CR/XER flag fusion | FP test suite (e.g. TestFloat-style vectors, PearPC `test/`) matches interpreter |
| **J4** (3 wks) | Supervisor/MMU completeness, precise exceptions, DEC/IRQ timing, MMIO helper path through `BusBackend` | Mac OS X 10.3 / Darwin boot in `pearpc_legacy`; 24 h lock-step soak without divergence |
| **J5** (ongoing) | Register caching, hot-path tuning with `perf` (Linux build), Thumb-2 evaluation, MMIO shadow-page integration, PL310 L2 way lock for the translation cache (bare-metal; BigMig reports ≈18%) | **≥ 60 guest MIPS** on `test_bench.elf` (≈9× interpreter), stretch 100 MIPS (set by Phase 0) |

Integration: Phase 3 hardware bring-up may start on the interpreter; JIT (J4 level) switched in for Phase 4 so
Mac OS boots on real hardware at usable speed. Interpreter remains selectable from the OSD for debugging.

### Phase 2 — Co-sim + core chipset RTL → Open Firmware prompt (6–10 wks, Track H)
- `sim/`: Verilator model of the FPGA top (bus bridge + peripherals), linked into the emulator via `verilator` backend
  (interpreter CPU for determinism). DMA masters write a C++ RAM model shared with the CPU. Trace logging of every MMIO access.
- RTL, in order the ROM touches them: Grackle (config regs, mem-ctrl regs, PICR1/2, error regs) → ROM decode →
  Paddington feature/ID regs + **PIC** (spec: PearPC `pic.cc`) → **Cuda/VIA** (spec: PearPC `cuda.cc`: VIA shift
  register handshake, ADB, PRAM, RTC, autopoll) → NVRAM → **ESCC** (polling mode minimum) → **DBDMA** core →
  PCI config stubs for USB/FireWire/Rage 128 so OF's PCI probe completes.
- Diff MMIO traces against a reference emulator running the same ROM to find where behaviour diverges.
- **Exit:** in sim, boot ROM passes POST, reaches OF 3 (`ok` prompt) on ESCC serial; PRAM/RTC work.

### Phase 3 — Hardware bring-up on MiSTer (2–4 wks, Track H)
- Template_MiSTer integration: H2F AXI slave bridge (start from BigMig's `sys/` seam + `seam.sdc`), F2H→ACP master
  port + arbiter, IRQ mirror, SDRAM-board controller (VRAM) with arbitration: scanout > 2D engine > CPU aperture.
- HPS side: carve-out reserved, `g3cpu` with `mister` backend — first as a Linux process on CPU0 (g3mem RAM, easy
  debugging), then bare-metal on core #1 (Phase 1b firmware, `maxcpus=1`); Main_MiSTer launcher + ROM load from OSD.
  CPU core selectable: interpreter / JIT.
- ESCC routed to MiSTer UART (USER port) and/or a virtual tty for OF console.
- Build on Quartus box (`quartus_sh --flow compile MacG3`), track ALMs and slack (target fabric clock ~66–100 MHz).
- **Exit:** same OF prompt on real hardware, over serial.

### Phase 4 — Storage (3–5 wks, Track H; needs JIT ≥ J4)
- **CMD646** PCI bus-master ATA (PRD tables in RAM via ACP), ATA + ATAPI state machine — PearPC `ide.cc`/`cd.cc`
  already model this exact chip, so they are a near-direct RTL spec. Backed by `hps_io` sector requests; HDD image + CD ISO.
- New World boot: OF 3 reads the "Mac OS ROM" file from the HFS+ System Folder and jumps into it.
- **Exit:** OF `dir hd:,\` lists HFS+ volume; Mac OS ROM file loads and Mac OS 9 boot starts (happy Mac) on the JIT —
  screen via serial/OF trace until video.

### Phase 5 — Video: ATI Rage 128 GL, 16 MB SDRAM (8–12 wks, Track H, biggest RTL block)
- Spec in §2a. Order: PCI config + BARs + expansion ROM → MMIO register file → PLL/CRTC/DAC → scanout from SDRAM-board
  VRAM into MiSTer `ascal` → OF 3 FCode driver brings up console (`screen` device) → Mac OS Rage 128 ndrv/accelerator.
- 8/16/32 bpp + CLUT, hardware cursor, DDC (fake EDID with mode list limited by VRAM bandwidth), VBLANK IRQ.
- 2D GUI engine after pixels: solid fill, screen→screen blit + ROP3, host-data mono/colour expand, clipping, GUI_STAT.
  Trace which engine paths the Mac OS driver uses (PIO vs CCE/PM4) before building CCE.
- 3D engine: stub (idle, no-op) so RAVE/OpenGL fall back to software; real 3D is post-v1 and probably needs a bigger FPGA.
- **Exit:** OF console on screen; Mac OS 9 Finder at 640×480 → 1024×768 (16 bpp) / 800×600 (32 bpp); depth switching
  in Monitors control panel; accelerated window drags.

### Phase 6 — Input & sound (3–4 wks, Track H)
- ADB keyboard + mouse from MiSTer USB HID → Cuda ADB devices on the B&W ADB port (keymap table, mouse deltas, autopoll).
- Sound: Paddington sound DBDMA channels + codec register model (confirm B&W codec part from ROM device tree) → MiSTer audio.
- **Exit:** startup chime; usable desktop; System 9 alert sounds and game audio.

### Phase 7 — System performance tuning (ongoing)
- JIT J5 work continues against real Mac OS workloads on hardware (profile with `perf` on core 1).
- MMIO latency mitigations: shadow read-only/idempotent registers in RAM-mapped status pages written by the FPGA
  (e.g. VIA timers, PIC status, ATA status, Rage GUI_STAT), so hot polling loops don't hit the bridge; JIT emits
  direct loads for shadowed registers.
- DDR3 contention tuning (ACP burst sizes, scanout priority).
- **Exit targets:** Mac OS 9 interactive; OS X 10.2–10.4 boots (slow is acceptable).

### Phase 8 — Extras
- USB (OHCI) and FireWire; Ethernet; Mac OS X/Linux validation; save/restore of NVRAM/PRAM to SD; other B&W ROM revisions.

## 6. Resource estimate (Cyclone V 5CSEBA6: 41,910 ALMs, 553 M10K)

| Block | ALMs (rough) |
|---|---|
| MiSTer `sys` (ascal, hps_io, audio) | 8–10k |
| AXI bridges, ACP arbiter, IRQ mirror | 2–3k |
| Grackle | 1.5k |
| Paddington: PIC, DBDMA (≈6 ch), ESCC, sound, NVRAM | 5–7k |
| CMD646 ATA (bus-master) | 2k |
| Cuda/VIA | 1–1.5k |
| ATI Rage 128 (regs, CRTC, PLL, cursor, 2D GUI engine, SDRAM ctrl) | 10–14k |
| *(Rage 128 3D setup/texture/Z — stretch)* | *15k+, does not fit* |
| **Total** | **≈30–40k** — fits without the Rage 128 3D engine; 3D is out of budget |

No CPU in fabric, so timing pressure is moderate; the risk is DDR3 contention (ARM RAM traffic + scanout + DMA).

## 7. Risks

| Risk | Impact | Mitigation |
|---|---|---|
| **CPU speed** (real G3 is 233–300 MHz; measured interpreter 6.8 MIPS ≈ 1/40–1/60 of that) | OS usable or not | ARMv7 JIT on the critical path from week ~3 (Track C); isolated core; RAM fast path |
| JIT correctness (SMC, precise exceptions, MMU context switches) | Random crashes in Mac OS | Lock-step vs interpreter, 24 h soak gates, interpreter fallback per opcode, OSD switch to interpreter |
| No FMA on Cortex-A9 (VFPv3) | ≤1 ulp differences in `fmadd` family | Default fast mode; precise soft-float helper mode selectable |
| ARMv7 register pressure (16 GPRs) | JIT slower than aarch64 design | Block-local allocation, flag fusion, profile-driven tuning (J5) |
| MMIO round-trip on H2F (~sub-µs reads) in ROM/driver polling loops | Slowdown | Shadow status pages in coherent DDR; posted writes; profile hottest registers |
| Undocumented hardware behaviour the ROM depends on | Hangs during POST/boot | Co-sim trace diff vs DingusPPC; Linux drivers (`via-cuda.c`, `pmac` PIC, `atyfb`, `dbdma`) as ground truth |
| Rage 128 complexity (2D engine, CCE/PM4) | Schedule | Unaccelerated framebuffer first; implement only engine ops the Mac OS driver issues (trace them in an emulator) |
| SDRAM-board VRAM bandwidth | 32 bpp limited to ≤800×600 | Mode filtering; DDR3-backed VRAM build option |
| New World boot path (OF 3 loads Mac OS ROM file from disk) | Needs working ATA + HFS+ before any Toolbox runs | ATA early; serial OF console for debug |
| ACP bandwidth/coherency corner cases | DMA corruption | Single ACP arbiter, 64-bit bursts, stress tests in Phase 3 |
| ROM licensing | Distribution | User-supplied ROM, never shipped |
| Freestanding/bare-metal port of PearPC core (String, gConfig, printf, mutexes, exceptions) | Phase 1b slips | Keep Linux build as fallback product; port only CPU core + `mister` backend, not devices/PROM |
| BE8 host build untested in PearPC | Subtle endian bugs | LE bare-metal build kept; lock-step BE8 vs LE interpreter on test ELFs |
| Bare-metal debugging (UART/JTAG only, no gdb/`perf`) | Slow bring-up | Correctness work stays on the Linux build; mailbox log ring; same binary logic in both configurations |
| Kernel CPU-frequency driver gating the H2F bridge clock (reported on 6.18) | Hangs on newer kernels | Stay on 5.15.1; no clock changes while running |
| Third-party licences (Emu68 MPL-2.0 ok with GPL-2; Emu68-A964 has GPL-3.0+ files) | Licence conflict | Reuse MPL-2.0 parts only; record provenance per file |

## 8. References
- PearPC (CPU core, device behaviour): github.com/sebastianbiallas/pearpc
- DingusPPC — runs real Old/New World ROMs; Grackle, Heathrow/Paddington-family, ATI Rage family, Cuda (device behaviour reference)
- QEMU `g3beige`/`mac99` (Grackle, Heathrow, Cuda, CMD646); MAME Mac PCI drivers
- Linux `aty128fb`, XFree86/Xorg `r128` driver, ATI Rage 128 register reference (Rage 128 programming guide)
- Linux: `drivers/macintosh/via-cuda.c`, `arch/powerpc/platforms/powermac/`, `drivers/ata/pata_cmd64x.c`
- Motorola MPC106 user manual; PowerPC 750 user manual; Zilog Z85C30 manual; Apple DBDMA docs
- MiSTer Template_MiSTer, Main_MiSTer (support modules, hps_io)
- Emu68-A964 (github.com/raparici/Emu68-A964) and BigMig-Emu68A9 (github.com/raparici/BigMig-Emu68A9): bare-metal
  ARMv7 JIT on DE10-Nano core #1, `maxcpus=1` boot, H2F seam, BE8, A64-encoder-on-A32 shims (see `docs/baseline.md`)

## 9. Open decisions
~~Machine~~ — decided: B&W G3 (2026-11-10).
~~JIT timing~~ — decided: ARMv7 JIT early, parallel Track C (2026-11-10).

1. RAM size default (64 MB vs 256 MB — ACP/DDR region sizing).
2. JIT FP mode default: fast (mul+add) vs precise FMA helper.
3. VRAM backing: SDRAM board (default) vs DDR3 (higher 32 bpp modes).
4. Bare-metal host byte order: BE8 (no `REV`, untested in PearPC) vs LE — decide at Phase 1b exit from measurements.
5. Product configuration bare-metal core #1 (recommended, `docs/baseline.md`) vs Linux process — confirm at Phase 1b
   exit; the Linux process remains the fallback.

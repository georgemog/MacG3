# Phase 1b: bare-metal g3cpu on core #1 — results

Status: **done** (2026-11-12): exit criteria met on the hotplug development path and again in the product
configuration (T1.5, `maxcpus=1` via `MacG3.txt`). Not done: JTAG (T0.5), the full 8 h soak. Plan:
`docs/phase1b_plan.md`.

## Summary

| Item | Result |
|---|---|
| `test_bench.elf` bare-metal on core #1, **LE** | **7.52 / 7.54 / 7.54 MIPS** (137.3 s), exact instruction count 1,036,179,152 |
| `test_bench.elf` bare-metal on core #1, **BE8** | **7.79 / 7.79 / 7.79 MIPS** (132.9 s), same count |
| Linux process (Phase 1, g3mem, CPU0) | 6.83 MIPS (151.7 s) |
| 11 `test/` ELFs bare-metal | **11/11 LE, 11/11 BE8** |
| Beige ROM `79D68D63` bare-metal, `null` backend | first 1000 MMIO accesses **byte-identical** to the Linux build, LE and BE8 |
| Core #1 release / stop | 0.2–1.8 ms to RUNNING, ~3–10 ms to STOPPED; 200/200 LE + 50/50 BE8 fw_hello cycles and 200/200 full-firmware cycles clean |
| Runtime self-tests (M2) | all pass, LE and BE8 (numbers below) |
| Soak | 25/25 `test_bench` runs exact over ~1 h (LE/BE8 alternating) |
| PearPC patches | 0012–0017; Linux 11/11 after each. No BE8 patch needed (plan's 0019) |
| Open decision 4 (BE8 vs LE) | **BE8 for the product firmware**, LE for the Linux dev build, one emitter macro (below) |
| Open decision 5 (bare-metal vs Linux process) | **Bare-metal core #1 confirmed** as the product configuration |
| Root cause of two board hangs | the MiSTer **Menu core zero-fills DDR 0x24000000–0x3FFFFFFF** ("Finding" section) |

## M0 — groundwork and facts

### T0.2 Board facts (read only, 2026-11-12)

Board `root@mister`: kernel `5.15.1 #7 SMP`, NeXT-Color core loaded, Main_MiSTer running, uptime ~30 h. All reads
with `devmem` (32-bit) or from `/proc`, `/sys`. Nothing was written.

| Item | Value | Meaning / consequence |
|---|---|---|
| CPU | 2× Cortex-A9 **r3p0** (`0x413FC090`: variant 3, rev 0), VFPv3-D32, NEON, 800 MHz | r3p0 decides which errata apply (below) |
| cpufreq | governor `performance`, cur 800000, available 800000 / 400000 | Fixed at 800 MHz as required (§1.2). The loader must still check it. |
| `CONFIG_HOTPLUG_CPU` | `=y`; `/sys/devices/system/cpu/cpu1/online` exists, reads `1`; hotplug state 228 (online) | Dev path §1.3 is available |
| `CONFIG_SMP`, `NR_CPUS` | `=y`, 2 | |
| `CONFIG_CPU_BIG_ENDIAN` | not set | Linux is LE; mailbox stays LE |
| `CONFIG_ARM_LPAE` | not set | short descriptors; firmware uses the same |
| `MPUMODRST` `0xFFD05010` | `0x00000000` | Bit 1 = 0: CPU1 out of reset (Linux runs on it). Address confirmed (`/proc/iomem`: `ffd05000-ffd05fff : rstmgr`). |
| `CPU1STARTADDR` `0xFFD080C4` | `0x00101700` | PA of Linux `secondary_startup` (kernel text at PA 0x8000). Address confirmed. |
| sysmgr `0xFFD08000` silicon ID1 | `0x00000001` | Cyclone V |
| PA `0x00–0x1F` | `e28f0010 e8900006 e2422103 e5923000 e5934000 e12fff14 c0120e28 c0fd8384` | Linux `secondary_trampoline` (`headsmp.S`): `adr r0,1f; ldm r0,{r1,r2}; sub r2,r2,#PAGE_OFFSET; ldr r3,[r2]; ldr r4,[r3]; bx r4; .long .; .long socfpga_cpu1start_addr`. It reads the *variable* `socfpga_cpu1start_addr` (= `0xFFD080C4`) and then the register. |
| PA `0x20–0x3F` | `0x55555555` × 8 | Unused fill. The plan's 64-byte save/restore covers the trampoline with room to spare. |
| SCU control `0xFFFEC000` | `0x00000021` | bit 0 SCU **enabled**, bit 5 SCU standby enable |
| SCU config `0xFFFEC004` | `0x00000531` | 2 CPUs; bits 7:4 = `0b0011`: **both CPUs in SMP (coherent) mode** |
| SCU power status `0xFFFEC008` | `0x03030000` | CPU0, CPU1 normal mode (CPU2/3 absent) |
| SCU filtering start/end | `0 / 0` | address filtering not used by the SCU |
| SCU SAC / SNSAC | `0x0F` / `0xFFF` | all CPUs may access SCU, private timers, global timer (secure and non-secure) |
| Global timer `0xFFFEC200` | ctrl `0x00000001` (enabled, prescaler 0), count `0x00002F19_6AE57400` | 200 MHz, running: g3cpu's timebase (`docs/jit_abi.md` §7) |
| PL310 ID `0xFFFEF000` | `0x410030C9` | L2C-310 **r3p3** |
| PL310 cache type | `0x9E300300` | |
| PL310 control | `0x00000001` | L2 enabled (owned by Linux) |
| PL310 aux control | `0x76460001` | bit 0 **full line of zeros** enabled; bit 22 shared attribute override; bits 19:17 = 64 KB ways (512 KB, 8-way); bits 28/29 D/I prefetch; bit 30 early BRESP |
| PL310 tag / data latency | `0x000` / `0x010` | |
| PL310 address filter | start `0x00000001` (enabled, base 0), end `0xC0000000` | 0–3 GB through the L2 to SDRAM |
| PL310 debug / prefetch / power | `0x4` / `0x70000007` / `0x3` | debug: write-back disable = 0 (bit 2 = SPNIDEN); prefetch: double linefill, I+D prefetch, offset 7; standby + dynamic clock gating |
| `CONFIG_CACHE_L2X0` | `=y`, PL310 errata 588369, 727915, 769419 `=y`; 753970 no | Linux L2 driver active. Core #1 never touches PL310 control (§1.6). |
| `CONFIG_ARM_ERRATA_*` set | 643719, 754322, 764369, 775420 | see "Errata on core #1" below |
| GIC distributor | `GICD_CTLR` = 1, `GICD_TYPER` = `0xFC27` | 256 IRQs, 2 CPUs, security extensions. Not used by core #1 in 1b. |
| UARTs | ttyS0 = UART0 `0xFFC02000` (Linux console, IRQ 48, tx active); ttyS1 = UART1 `0xFFC03000` (IRQ 49, tx 0, rx 0) | Debug output, if any, on UART1 (unused). The mailbox log ring is the console. |
| Kernel cmdline | `console=ttyS0,115200 loglevel=4 loop.max_part=8 mem=511M memmap=513M$511M root=/dev/mmcblk0p1 loop=linux/linux.img ro rootwait` | Linux RAM `0x00000000–0x1FEFFFFF` (`/proc/iomem`); carve-out untouched by Linux |
| `/dev/mem` | `CONFIG_DEVMEM=y`, `STRICT_DEVMEM` not set | `devmem` tool fallback works |

**Linux hotplug on SoCFPGA (5.15 `platsmp.c`).** `socfpga_cpu_kill()` returns 1 without touching the reset
manager, and `socfpga_cpu_die()` loops on `WFI`. After `echo 0 > cpu1/online`, core #1 is therefore *not* in reset:
`MPUMODRST` bit 1 stays 0 and the core sits in a Linux `WFI` loop with its MMU on. The loader must assert reset
itself (plan §1.4 step 1 already does). Bringing cpu1 back online works regardless: `socfpga_boot_secondary()`
rewrites the trampoline, writes `CPU1STARTADDR`, asserts and then releases the CPU1 reset.

**Errata on core #1 (r3p0).** Of the enabled `CONFIG_ARM_ERRATA_*`, none is a CP15 diagnostic-register bit on
r3p0. `__ca9_errata` in `proc-v7.S` only writes the diagnostic register for 742230/742231/743622/751472 (r2p*, not
enabled and not applicable). The four enabled ones are code sequences:

| Erratum | Linux workaround | Core #1 firmware |
|---|---|---|
| 643719 (LoUIS, r0/r1 only) | `v7_flush_dcache_louis` variant check | n/a on r3p0 |
| 754322 (TLB/ASID switch) | `dsb` in `cpu_v7_switch_mm` | no ASID switches (one address space) |
| 764369 (cache maintenance by MVA, inner shareable) | `dsb ishst` before MVA maintenance | `platform_sync_icache` issues `DSB` before `DCCMVAU` |
| 775420 (aborting cache maintenance) | `dsb` in the abort fixup | maintenance only on mapped carve-out addresses |

**ACTLR on secondaries.** Besides `SMP` (bit 6) and `FW` (bit 0) from `__v7_ca9mp_setup`, Linux's L2C-310 driver
sets ACTLR bits 3, 2, 1 (write full line of zeros, L1 prefetch, L2 prefetch hint) on every CPU it starts
(`l2c310_starting_cpu`), because aux bit 0 (full line of zeros) is set. Core #1 mirrors this: **ACTLR = `0x4F`**.
(Using full-line-of-zeros without the PL310 bit would be unsafe; with it, as here, it is the configuration Linux
runs.) To be confirmed on core #0 from the `g3core` module (`mrc p15,0,r0,c1,c0,1`) in T1.3.

### T0.3 Memory map check

`sw/g3cpu/platform/baremetal/memmap.h` freezes `docs/phase1b_plan.md` §2 unchanged. Checked against Main_MiSTer
(`Main_MiSTer_nextosd` tree on the build box) for core-independent users of the reserved DDR:

| User | PA | MacG3 overlap |
|---|---|---|
| ascal scaler / core frame buffer (`MISTER_SCALER_BASEADDR`) | `0x20000000–0x21FFFFFF` | none |
| Main menu frame buffer (`FB_ADDR`, 3 × 1920×1080×4) | `0x22000000–0x237BAFFF` | none |
| minimig shared mem / DSND | `0x27FF4000`, `0x27800000` | minimig core only |
| BigMig | `0x27FF3000–0x27FF5FFF` | BigMig only |
| n64, x86, c64, mdplus, neogeo, saturn, mac_eth | `0x30000000–0x3BFFFFFF` | those cores only |
| save states | `0x3E000000` | cores with save states only |

Main_MiSTer pins its main thread to CPU1 (`main.cpp`) and its offload thread to CPU0. Under `maxcpus=1` or with
cpu1 offline, `sched_setaffinity(CPU1)` fails and Main stays on CPU0.

### T0.1 Toolchain

The build box has no `arm-none-eabi` toolchain, and downloading one was blocked in this session. The firmware is
therefore built with the **Arm GNU 10.2-2020.11 `arm-none-linux-gnueabihf`** toolchain already on the box (the one
that builds `g3mem.ko`), used freestanding (`-ffreestanding -nostdlib -nostartfiles`, own linker script, no glibc
headers). Checked: LE and BE8 (`-mbig-endian`, link `-Wl,--be8`; ELF flags `0x5800400` "BE8") link at
`0x24000000`, and BE8 instruction words stay little-endian in the image. libgcc exists only little-endian, so the
firmware carries its own small AEABI runtime (division and 64-bit helpers) and uses it in **both** byte orders, so
the LE/BE8 comparison is like for like.

## Finding: the Menu core zero-fills the carve-out (2026-11-12)

Two whole-board hangs (no kernel oops) and test_bench runs whose carve-out read back all zeros led to this check:
with **core #1 held in reset**, marker words written with `devmem` across 0x24000000–0x37FFFFFF were zeroed within
20–150 s, sweeping, while Main's framebuffer area (0x23xxxxxx) kept its contents. The loaded FPGA core was the MiSTer
**Menu core**. Its RTL (`Menu_MiSTer` `menu.sv` + `rtl/ddram.sv`) runs a background clear engine on the
FPGA-to-SDRAM port: a byte-wise **zero fill of ARM PA 0x24000000–0x3FFFFFFF**, repeating forever, paused only in
framebuffer mode (`ddr_pause = FB | fb_own`). It erases the firmware, its page tables and the guest RAM underneath
a running core #1, which then executes garbage. Every DDR-using core owns some of 0x20000000–0x3FFFFFFF; the NeXT
core used during Phase 1 only touches 0x1FF00000 (enet bridge) and 0x30000000+ (VRAM), which is why g3mem at
0x28000000 worked then.

Consequences:
- **Development:** core #1 work needs an FPGA core that leaves 0x24000000–0x2FFFFFFF alone (NeXT core, or a
  MacG3 test core), never the Menu core.
- **Product / T1.5:** the placeholder `MacG3.rbf` must **not** be the Menu core renamed (as the plan suggested).
  The MacG3 core itself owns the FPGA and its DDR use, so the conflict disappears with the real core.
- Safety fixes made in response (commit d1766f4): the loader cleans+invalidates the PL310 over the firmware working
  area before each release; core #1 maps only the MPCore private page (read-only) besides its carve-out, so a wild
  core #1 can no longer touch the reset/system managers, PL310, UARTs or the FPGA bridge windows; the loader only
  releases into an image with the `G3FW` header.

## M1 — core reservation and hello (hotplug path)

`echo 0 > /sys/devices/system/cpu/cpu1/online`, `insmod g3mem.ko`, `g3core run le/fw_hello_nommu.bin`:

```
started: state RUNNING after 203 us
hello from core #1: midr=413fc090 mpidr=80000001 sctlr=00c50078 actlr=0000004f flags=0 LE
stopped: state STOPPED, 3214 us
hello: STOP after 89 ticks (900 ms)
MPUMODRST     0x00000002  (cpu1 held in reset)
```

The MMU build reports SCTLR `0x00c5187d` (M, C, Z, I); BE8 builds `0x02c5…` (EE). T1.4: `g3core stress 200
le/fw_hello.bin`: 200/200 clean, 28.0/29.3/37.1 ms per load→start→stop cycle; 50/50 BE8; no new kernel messages,
network and USB fine. `g3core info` read ACTLR on CPU0 = `0x4F`, as T0.2 predicted for core #1.

## T1.5 — product path: `MacG3.txt` with `maxcpus=1` (user approved, 2026-11-12)

Main_MiSTer (`menu.cpp` `MENU_CORE_FILE_SELECTED1/2`, `fpga_io.cpp` `fpga_load_rbf(name, cfg)`): when a core is
**picked in the OSD** and `<core>.txt` sits next to the `.rbf`, Main writes `core="<rbf>"` plus the `.txt` lines as
U-Boot environment at `0x1FFFF000` and warm-reboots; U-Boot loads the core and boots Linux with that environment.
`load_core` through `/dev/MiSTer_cmd` passes no `.txt` and does not do this. Installed (modelled on BigMig's
`.txt` on this board, minus its `sidecar=1`):

```
/media/fat/_Computer/MacG3.rbf   placeholder = copy of the NeXT core (DDR use only 0x1FF00000 and 0x30000000+)
/media/fat/_Computer/MacG3.txt:
v=loglevel=4 maxcpus=1
scrtest=if test -e mmc 0:$mmc_boot /linux/u-boot.txt;then load mmc 0:$mmc_boot $loadaddr /linux/u-boot.txt;env import -t $loadaddr;setenv v $v maxcpus=1;fi
```

After the user picked Computer → MacG3: kernel command line `console=ttyS0,115200 loglevel=4 maxcpus=1 maxcpus=1
loop.max_part=8 mem=511M memmap=513M$511M …` (both `v` and `scrtest` append it; harmless), `nproc` = 1,
`cpu/online` = 0, `cpu/present` = 0-1, `cpu1/online` = 0, **MPUMODRST = 0x2 (core #1 held in reset since boot)**,
CPU1STARTADDR = 0 (Linux never wrote it). Carve-out markers stable for 60 s. Then, with no hotplug:
fw_hello LE and BE8 run; `g3core stress 50`: 50/50 clean (92.6 ms per cycle, now including the whole-L2 clean+invalidate
before each release); `run-tests`: **11/11 LE, 11/11 BE8**; `test_bench` **7.54 MIPS LE, 7.79 MIPS BE8**, the same as on
the hotplug path. No kernel messages besides the module's.

**Undo** (corrects the plan's assumption that loading another core gives Linux both CPUs back; Main reboots only for
a core that has its own `.txt`):
- now, without a reboot: `echo 1 > /sys/devices/system/cpu/cpu1/online` (`maxcpus=` only limits boot-time onlining);
- permanently: delete `/media/fat/_Computer/MacG3.txt` (and the placeholder `MacG3.rbf`); any reboot then boots
  with both CPUs.

## M2 — runtime self-tests (`g3core selftest`)

| Test | LE | BE8 |
|---|---|---|
| T2.1 cached bandwidth, 16 MB ×4 | read 518–530 MB/s, write 829–907 MB/s, memcpy 356–377 MB/s | read 506–531, write 840–912, memcpy 360–374 |
| T2.2a coherency, 8 × 1 MB each way, **no cache maintenance** on either side | PASS | PASS |
| T2.2b mailbox round trip (CPU0 doorbell → core #1 ack) | avg 4.5 µs, min 2.1 µs | same |
| T2.3 data abort (Linux RAM), undefined instruction, prefetch abort | correct fault records (DFSR/DFAR, IFSR/IFAR, PC) | same |
| T2.4 C++: static ctor, virtuals, new/delete, heap balance | PASS | PASS |
| T2.5 global-timer read | 45 ns | 45 ns |
| T2.5 `platform_sync_icache` | 2.6–2.9 µs/KB, **0.22 µs per 32-byte call** | same |
| T2.5 generated code rewritten 3× and executed | PASS | PASS |

Phase 0 on Linux: `__clear_cache` 3.1 µs/KB **+ 2.4 µs per call** (syscall). Per-block JIT emits are small, so the
per-call cost dominates: bare-metal is ~10× cheaper there. Bandwidth matches Phase 0 `malloc` (≈470 MB/s read,
≈1 GB/s write).

**BE8 and generated code:** in a BE8 image, instructions stay little-endian in memory while data is big-endian. Code
written as data must be stored byte-swapped (`le32_swap(opcode)`); the first BE8 self-test faulted on exactly this.
The ARMv7 JIT emitter needs the same swap on a BE8 host. Data shared with LE Linux (mailbox, coherency buffers) is
little-endian and swapped too.

## M3 — freestanding PearPC (patch series `patches/phase1b/`)

| Patch | Content |
|---|---|
| 0012 | `CpuConfig` (pvr, hid1, timebase) replaces `gConfig` in the core |
| 0013 | `cpu_log()` replaces `ht_printf`/`fprintf`; `PPC_*` macros in `cpu/cpu_trace.h` |
| 0014 | `cpu_lock()/cpu_unlock()` replace `exception_mutex` |
| 0015 | exit, file I/O, debugger, trace log, MIPS report → `cpu_platform_*` hooks |
| 0016 | header decoupling; `MACG3_HLE_PROM` flavour macro (HLE PROM/gcard only in the Linux testelf build) |
| 0017 | `ppc_cpu_save_state/restore_state`; Linux `MACG3_SNAPSHOT_OUT/IN` guest images |

The plan's separate `String` and allocation patches were not needed (String only reached the core through the
timebase key; the core allocates nothing once the debugger moved out). `tests/check_series.sh <dir> all` builds the
series natively (testelf + rom) and for armhf after every patch and runs the 11 ELFs: 11/11 after each. The core
then compiles with `-ffreestanding -nostdinc` against `platform/baremetal/include` and links into ~113 KB images.

What the core needs from its host is now exactly: `bus_read/bus_write`, `gBus`, `gBusRom*`, `gBusIrqWord`,
`bus_platform_gt_init/read`, the `cpu_*`/`cpu_platform_*` hooks (`cpu/cpu_platform.h`), `memcpy/memset/memmove` and
a few libm calls (AltiVec estimates).

## M4/M5 — test ELFs and test_bench

Guest images (T4.1, `tools/mk_guest_image.sh`): the Linux testelf build runs each test until its first guest
instruction, i.e. after the HLE PROM's `mapped_load_elf()` built the page table, and writes the architected state plus
every non-zero RAM page. Firmware and Linux (`MACG3_SNAPSHOT_IN`, `tests/run_images_linux.sh`: 11/11) start from the
identical state. The images are captured with 128 MB RAM (PROM pages near the top).

`g3core run-tests le/g3cpu_fw_testelf.bin img`: 11/11; `be8/…`: 11/11. `test_bench` 3 runs each order (table above).
BE8 needed **no PearPC change**: the generic `sysendian.h` BE path (`ppc_*_from_BE` = no-ops) is correct for the
whole interpreter including FPU, string/multiple and byte-reversed loads, as far as the 11 tests and the benchmark
cover it.

## M6 — ROM smoke test, soak, comparison

**T6.1:** `g3core run le/g3cpu_fw_rom.bin --flavour rom --rom ../p1/beige.rom --timebase icount --pvr 0x00080202
--bus-trace 1000` vs `ppc-rom-0011 --bus_backend=null --bus_trace=1000 --timebase=icount` on Linux: both traces have
1000 lines and are byte-identical (`cmp`), for LE and BE8. The trace covers the Grackle/Heathrow set-up and runs into
the CUDA handshake loop (`R1 pa=f3016000 data=ff pc=fff052f0`), 16 distinct accesses, as in `docs/phase1.md` §4b.

**T6.2 soak:** `soak.sh` on the board alternated LE/BE8 `test_bench` for 25 runs, 11:45–12:42 (~1 h, NeXT core
loaded, Linux idle on CPU0): **25/25 exact** (1,036,179,152 instructions each), every LE run 7.54 MIPS, every BE8 run
7.79 MIPS (run-to-run spread < 0.03 s in ~135 s), no kernel messages. The plan's full 8 h was not run (shortened; the
script takes the run count as argument). Start/stop with the full firmware (`tests/stress_full.sh`): 200 cycles of
load image → start → `test_bench` running ~0.5 s with dirty caches → STOP, LE/BE8 alternating, 12:56–13:00:
**200/200 clean** (RUNNING then STOPPED, never a forced reset), no kernel messages.

**T6.3 comparison** (`test_bench.elf`, 1,036,179,152 instructions):

| Configuration | MIPS | vs Linux |
|---|---|---|
| Linux process, g3mem cacheable RAM, CPU0 (Phase 1) | 6.83 | — |
| Bare-metal core #1, LE | 7.54 | +10.4 % |
| Bare-metal core #1, BE8 | 7.79 | +14.1 % (+3.3 % over LE) |

| Service | Linux process | Bare-metal |
|---|---|---|
| I-cache sync after a code emit | 3.1 µs/KB + 2.4 µs per call | 2.6–2.9 µs/KB + ~0.2 µs per call |
| Timebase read | 34 ns (`/dev/mem` global timer) | 45 ns (device mapping) |
| Interrupt/tick noise on the CPU | ~9.5k IRQ/s + 1 kHz tick + Main's offload thread (Phase 1 §6) | none |
| Guest ↔ host messaging | — | mailbox round trip 4.5 µs |

The bare-metal gain comes from running alone on a core (no tick, IRQs or scheduler) with the same compiler flags
(GCC 10.2 vs Linaro 6.5 for the Linux binary also differs; not separated here).

### T6.4 Decisions

**Open decision 4, BE8 vs LE host for the JIT: BE8 for the product firmware.**
- Measured: BE8 is 3.3 % faster already in the interpreter, which spends most of its time outside memory accesses. In
  the JIT the soft-TLB load/store fast path is ~10 instructions, one of which is the `REV` that BE8 removes, and memory
  operations are a much larger share of JIT time, so the gain there is larger.
- BE8 cost nothing in PearPC (0 patches) and little in the platform: LE accessors for device registers and the
  mailbox, opcode byte-swap in the emitter, `SETEND BE`/`SCTLR.EE` at start-up.
- The Linux build stays LE (dev, CI, lock-step). The J1 emitter therefore supports both from the start through the
  one `emit_load_be32()`/`emit_store_be32()` macro (`docs/jit_abi.md` rule 3) plus an opcode-store helper. J1 can
  develop and lock-step on Linux LE; the firmware's `run-tests` covers BE8 cheaply.
- Revisit only if a later JIT stage finds a BE8-specific cost that outweighs the gain.

**Open decision 5, bare-metal core #1 vs Linux process: bare-metal confirmed.**
- +10 % (LE) / +14 % (BE8) interpreter speed, no IRQ/tick jitter, deterministic.
- ~10× cheaper per-call I-cache maintenance, which matters for a JIT that emits small blocks.
- Costs: core #1 must be reserved (`maxcpus=1`, T1.5), the FPGA core must leave the carve-out alone (true for the
  MacG3 core; **not** for the Menu core, see below), debugging is through mailbox/fault record (JTAG T0.5 not set
  up). The Linux process build remains the dev, CI and lock-step configuration.

### Proposed plan deltas (`docs/phase1b_plan.md` / `PLAN.md`)

1. T1.5 placeholder `MacG3.rbf`: **not** the Menu core (it zero-fills 0x24000000–0x3FFFFFFF). Used: a copy of the
   NeXT core; later a minimal MacG3 test core or the Phase 3 core. The `.txt` takes effect only when the core is
   picked in the OSD, and loading another core does not undo `maxcpus=1` (see T1.5).
2. §1.3: an offlined cpu1 is not in reset on SoCFPGA (`socfpga_cpu_kill` is a no-op); the loader asserts it.
3. §1.5 step 3: no CP15 errata bits on r3p0; ACTLR = 0x4F (SMP, FW, L1/L2 prefetch, full line of zeros).
4. §1.5 step 6: core #1 maps only its carve-out and the MPCore private page (read-only). No H2F/LW-H2F windows until
   Phase 3 actually needs them; an access to an unclaimed bridge window can hang the interconnect.
5. §1.4: the loader cleans+invalidates the PL310 over the whole firmware working area before each release (stale dirty
   lines from the previous run), and only releases into an image with the `G3FW` header.
6. §4 M5: patch 0019 not needed. BE8 opcodes must be stored byte-swapped by any code generator.
7. T4.1: guest images are PROM snapshots (patch 0017), not a host re-implementation of `mapped_load_elf()`.
8. Toolchain: Arm GNU 10.2 Linux toolchain used freestanding, own AEABI runtime (same in both byte orders).

### Reproduce

Build box (`ssh nshearman@192.168.1.65`):

```
sw/g3cpu/tests/check_series.sh ~/work all                      # Linux series check, 11/11 per patch
sw/g3cpu/build_armhf.sh ~/work/pp testelf                       # patched tree in ~/work/pp/src
HOST=native sw/g3cpu/build_armhf.sh ~/work/nat testelf
sw/g3cpu/tools/mk_guest_image.sh ~/work/nat/ppc ~/work/nat/src ~/work/img
make -C sw/g3cpu/platform/baremetal PP=~/work/pp/src            # out/{le,be8}/*.bin
make -C sw/g3cpu/tools/g3core
CROSS_COMPILE=~/toolchains/gcc-arm-10.2-2020.11-x86_64-arm-none-linux-gnueabihf/bin/arm-none-linux-gnueabihf- \
  sw/kernel/g3mem/build.sh <board-config.gz>
```

Board (`/media/fat/macg3/p1b`, NeXT core loaded, **not** the Menu core):

```
echo 0 > /sys/devices/system/cpu/cpu1/online
insmod ./g3mem.ko
./g3core run le/fw_hello.bin; ./g3core log -a; ./g3core stop
./g3core stress 200 le/fw_hello.bin
./g3core selftest le/g3cpu_fw_selftest.bin
./g3core run-tests le/g3cpu_fw_testelf.bin img
./g3core run le/g3cpu_fw_testelf.bin --flavour testelf --image img/test_bench.g3gi --wait
./g3core run le/g3cpu_fw_rom.bin --flavour rom --rom ../p1/beige.rom --pvr 0x00080202 --bus-trace 1000 --wait --timeout 10
./g3core stop; rmmod g3mem; echo 1 > /sys/devices/system/cpu/cpu1/online
```

Product path: pick Computer → MacG3 in the OSD (reboots with `maxcpus=1`), then `insmod ./g3mem.ko` and the same
`g3core` commands without the hotplug step. Undo: see T1.5.

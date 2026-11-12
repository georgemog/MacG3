# Phase 1b: bare-metal g3cpu on core #1 — results

Status: **in progress** (started 2026-11-12). Plan: `docs/phase1b_plan.md`. This page collects facts,
measurements, decisions and reproduce steps as the milestones complete.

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

# Phase 1b task plan: bare-metal g3cpu on core #1

Status: **done 2026-11-12** (written 2026-11-11 as a plan). Results, board facts and reproduce steps are in
`docs/phase1b.md`; the 8 plan deltas found there are folded in below as "**Result (Phase 1b)**" notes. The patch
numbers in M3/M5 are the plan's; the series as built is `phase1b/0012–0017` (header decoupling became 0016, guest
images 0017; 0018/0019 unused). Parent: `PLAN.md` §5 "Phase 1b". Inputs: `docs/baseline.md`
("Bare-metal option"), `docs/phase1.md`, `docs/jit_abi.md`.

**Goal.** The PearPC CPU core (interpreter for now; the JIT joins in Track C) runs **without Linux** on Cortex-A9
**core #1** of the DE10-Nano HPS. Linux and Main_MiSTer keep core #0. Guest RAM is the DDR carve-out, mapped
write-back cacheable by g3cpu's own page tables. Main_MiSTer and g3cpu talk through a shared mailbox.

**Exit (from PLAN.md):**
1. `test_bench.elf` runs bare-metal on core #1 with cached carve-out RAM and reports MIPS through the mailbox
   (UART optional): **≥ 6.83 MIPS**, with both LE and BE8 numbers recorded.
2. All 11 `test/` ELFs pass bare-metal.
3. BE8 vs LE decided for the JIT (open decision 4), and bare-metal confirmed as the product configuration (open
   decision 5).

**Estimate:** 3–4 weeks. Runs in parallel with JIT stage J1 (§7 lists the shared interfaces).

---

## 1. How one core is reserved

### 1.1 Hardware background

The Cyclone V HPS has an ARM Cortex-A9 MPCore: two cores, a Snoop Control Unit (SCU) keeping their L1 data caches
coherent, a shared PL310 L2 cache, a shared GIC interrupt distributor, and per-core private resources (GIC CPU
interface, private timer, watchdog, banked CP15 state). The SCU also serves the **ACP** port, which is how FPGA DMA
masters see coherent memory.

Two HPS registers control whether core #1 runs and where it starts:

| Register | Address | Use |
|---|---|---|
| Reset manager `MPUMODRST` | `0xFFD05010` (rstmgr base `0xFFD05000` + `0x10`) | Bit 1 = **CPU1 held in reset**. Setting it stops core #1; clearing it releases core #1 from reset. |
| System manager `CPU1STARTADDR` | `0xFFD080C4` (sysmgr ROM-code group; Linux DT `cpu1-start-addr`) | Physical address core #1 should jump to. |

On release, core #1 starts executing in secure SVC mode, with its MMU and caches off, at the reset vector
(physical address `0x0`). After u-boot, address 0 on this board is **SDRAM**, not the boot ROM. So the Linux SoCFPGA
code (`arch/arm/mach-socfpga/platsmp.c`, `headsmp.S`) does three things to bring up a secondary core:

1. It copies a tiny `secondary_trampoline` to PA `0x0`. The trampoline loads `CPU1STARTADDR` and branches to that
   address.
2. It writes the real entry point's PA into `CPU1STARTADDR`, then cleans the caches.
3. It clears the CPU1 bit in `MPUMODRST`.

g3cpu uses **exactly this mechanism**, with its own entry point instead of Linux's `secondary_startup`.
Emu68-A964 (`src/de10nano/start_de10nano.c`, BigMig) does the same on this board.

### 1.2 Keeping Linux off core #1: `maxcpus=1` (product mechanism)

- MiSTer's per-core boot-argument file, **`MacG3.txt`** next to `MacG3.rbf`, carries `maxcpus=1`. This is the
  standard MiSTer mechanism and BigMig's proven route. When MiSTer loads a core whose `.txt` arguments differ from
  the running kernel's, it reboots Linux with them. So loading MacG3 costs one board restart, and loading any other
  core afterwards gives Linux both CPUs back.
- With `maxcpus=1`, Linux brings up only core #0. It never runs the trampoline for core #1, so **core #1 stays
  parked in reset** (held by the boot ROM/u-boot and never released). Main_MiSTer's request to pin itself to CPU1
  then has nowhere to go: the kernel keeps it on CPU0, which is fine.
- **Memory:** the carve-out is already outside Linux (`mem=511M memmap=513M$511M`, so Linux owns 0–0x1FEFFFFF).
  Nothing changes there.
- **The hazard:** core #1 is still "present" to Linux, so `/sys/devices/system/cpu/cpu1/online` exists. Writing `1`
  to it would rewrite the trampoline and steal the core. The loader refuses to start if `cpu1/online` reads `1`, and
  documents that nobody should online cpu1 while MacG3 runs. An optional udev rule can make it read-only.
- **Why `maxcpus=1` and not `nosmp`:** `maxcpus=1` keeps the kernel's SMP setup, so the SCU stays enabled and core
  #0 stays in coherent SMP mode. Coherency is needed for the mailbox, for loading images and for ACP DMA. `nosmp` may
  skip that setup. Task T0.2 checks the SCU state on the real board.
- **Shared clock:** both cores share the MPU clock. CPU frequency scaling must stay off: governor `performance`,
  800 MHz (BigMig reports bridge-clock gating during clock changes on newer kernels).

### 1.3 Development shortcut: CPU hotplug (no reboot)

For quick iteration, a dev board can stay in normal SMP mode and give up core #1 at runtime:

```
echo 0 > /sys/devices/system/cpu/cpu1/online     # Linux migrates tasks/IRQs, parks core #1
g3core start ...                                  # loader resets core #1 and starts the firmware
g3core stop; echo 1 > /sys/devices/system/cpu/cpu1/online   # give it back
```

- This needs `CONFIG_HOTPLUG_CPU=y` in the MiSTer kernel (T0.2 checks) and a working SoCFPGA `cpu_kill`. Main's
  CPU1 affinity is broken by the kernel and it falls back to CPU0.
- This is **dev only**: Linux keeps per-CPU state for cpu1 and could online it again. The product uses `maxcpus=1`.
- **Result (Phase 1b):** an offlined cpu1 is **not** held in reset on SoCFPGA (`socfpga_cpu_kill` is a no-op). The
  loader asserts `MPUMODRST` bit 1 itself before loading anything.

### 1.4 Release sequence (loader, `g3core`)

The loader is an extension of the `g3mem` kernel module (`/dev/g3core` ioctls). It runs in the kernel because it
touches PA 0, the reset manager and the PL310, and because Linux's own cache-maintenance calls are available there.
A user-space `/dev/mem` tool is the fallback.

1. **Preconditions:** `cpu1/online == 0`; core #1 held in reset (`MPUMODRST` bit 1 = 1). If it is not held, assert
   reset and wait.
2. **Load the images** through the cacheable carve-out mapping:
   - firmware → `FW_BASE`
   - boot ROM → `ROM_BASE`
   - guest image and initial CPU state (test ELFs) → `RAM_BASE`
   - mailbox → `MBOX_BASE`, with `state = BOOTING` and the config block filled in
3. **Clean to the point of coherency, L1 and PL310 L2, over all loaded ranges.** Core #1 starts with its caches off
   and reads DDR directly, so everything it reads before it enables its caches must be in DDR. Use `dmac_flush_range`
   plus `outer_flush_range` (kernel), or `cacheflush`+`/dev/mem` uncached writes (fallback).
   **Result (Phase 1b):** the loader cleans **and invalidates** the PL310 over the **whole firmware working area**
   (not only the loaded ranges) before each release, because the previous run leaves stale dirty lines there. It
   releases only into an image that starts with the `G3FW` header.
4. **Save the first 64 bytes at PA `0x0`**, write the trampoline there (the same instruction sequence as Linux's
   `secondary_trampoline`) and clean it to PoC.
5. Write `FW_BASE` (the firmware's entry point) to `CPU1STARTADDR` (`0xFFD080C4`). Then `DSB`.
6. Clear bit 1 of `MPUMODRST` (`0xFFD05010`). Core #1 leaves reset, runs the trampoline and jumps to `FW_BASE`.
7. Wait (100 ms timeout) for the mailbox `state` to leave `BOOTING`. Then **restore the saved 64 bytes at PA 0**.
   Linux never needs them under `maxcpus=1`, but restoring keeps the kernel's memory exactly as it was.
8. **Stop:** set doorbell `STOP`. The firmware cleans its caches, turns off its MMU and caches, sets
   `state = STOPPED`, then loops on `WFI`. The loader then sets `MPUMODRST` bit 1. If `STOPPED` doesn't arrive
   within the timeout, it asserts reset anyway, and the mailbox fault record says so.
9. **Restart** = stop, reload what changed, and repeat from step 3. Giving the core back to Linux needs a reboot
   (product) or `cpu1/online = 1` (dev hotplug mode, only after step 8).

### 1.5 What the firmware does on core #1 (first ~200 instructions, assembly)

1. Mask IRQ/FIQ/aborts. Set up SVC and abort/undefined stacks inside the firmware region. Point `VBAR` at its own
   vector table (abort handlers write a fault record to the mailbox, then park).
2. **Invalidate its own L1** I-cache, D-cache (by set/way, local only), branch predictor and TLBs. A9 L1 contents
   are undefined after reset. **Never** use clean or invalidate by set/way on L2; the L2 is shared with Linux.
3. Apply the **same per-CPU errata and diagnostic-register bits** that Linux applies in its secondary start-up
   (`proc-v7.S`, `__v7_ca9mp_setup`, guided by the board's `CONFIG_ARM_ERRATA_*`, which T0.2 lists). Core #1 never
   runs Linux's setup, so it must do this itself.
   **Result (Phase 1b):** the board's A9 is r3p0, which needs no CP15 errata bits. Core #1 sets ACTLR = `0x4F`
   (SMP, FW, L1/L2 prefetch, full line of zeros).
4. **Join coherency:** set `ACTLR.SMP` (bit 6) and `ACTLR.FW` (bit 0) **before** enabling the D-cache. Without
   `SMP`, the SCU ignores this core: no coherency with Linux, the mailbox or the ACP.
5. Enable VFP/NEON: `CPACR` cp10/cp11 full access, then `FPEXC.EN`.
6. Build short-descriptor page tables (1 MB sections, `TTBCR = 0`, domain 0 = client):

| Range | Attributes |
|---|---|
| Carve-out (firmware, heap, JIT cache, ROM copy, guest RAM, control page) | Normal, outer and inner write-back write-allocate, **shareable**, executable where needed |
| Mailbox pages | Normal non-cacheable (or strongly ordered). Shared with LE Linux. |
| H2F bridge `0xC0000000–0xFBFFFFFF` (seam, Phase 3) | Strongly ordered, XN |
| LW H2F `0xFF200000`, HPS peripherals (UART, rstmgr, sysmgr), SCU/GIC/global timer `0xFFFEC000`, PL310 `0xFFFEF000` | Device, XN |
| Everything else (incl. Linux RAM `0x0–0x1FEFFFFF`) | **Fault**, so a stray pointer can't corrupt Linux |

   **Result (Phase 1b):** core #1 maps **only its carve-out and the MPCore private page (read-only)**. The H2F,
   LW-H2F and HPS-peripheral rows above stay unmapped (fault) until Phase 3 actually needs them: an access to an
   unclaimed bridge window can hang the interconnect.

7. Set `TTBR0` (inner/outer WB, shareable walks) and `DACR`. Enable MMU, D-cache, I-cache and branch prediction
   (`SCTLR.M/C/I/Z`). In the BE8 build also set `SCTLR.EE` and `SETEND BE`.
8. Clear `.bss`, run C++ static constructors, `state = RUNNING`, then call `g3_main()`.

### 1.6 Ownership rules (who may touch what)

| Resource | Owner | Core #1 rules |
|---|---|---|
| SCU control, power status | Linux | Read only |
| PL310 L2 control, way ops, sync | Linux | No enable or disable, no way or set/way operations. Clean/invalidate by PA only if ever needed (normally not, since everything shared is coherent). Per-master way lockdown (`D/I LOCKDOWN` for CPU1) only in J5, after agreeing with Linux. |
| GIC distributor | Linux | Not used in 1b: no IRQs, everything is polled. Later, only the `ITARGETSR` byte of an agreed FPGA SPI (byte writes are atomic). |
| GIC CPU interface, private timer, private watchdog | Core #1 (banked) | Free to use |
| Global timer | Linux enables it | **Read only**: it is g3cpu's timebase (`docs/jit_abi.md` §7) |
| HPS UART0 | Linux console | Debug-only raw writes behind a build flag. The mailbox log ring is the real console. |
| Reset manager / system manager | Loader (Linux side) | Core #1 never writes them |
| CPU frequency | Linux | Must stay fixed; the loader warns if the governor isn't `performance` |
| Carve-out regions §2 | Split per table | Core #1 must not write the loader's images while `state = BOOTING` |

### 1.7 Debug access

- Mailbox log ring and fault record, read by `g3core log` / `g3core status` on Linux.
- JTAG through the DE10-Nano's on-board USB-Blaster II (OpenOCD or Arm DS) can halt core #1 alone while Linux keeps
  running on core #0. Set this up in T0.5. It is the only debugger for bare-metal crashes.

---

## 2. Carve-out memory map (proposal; T0.3 checks it against Main_MiSTer and `sys/`)

| Region | PA | Size | Notes |
|---|---|---|---|
| Firmware (text, rodata, data, bss) | `0x24000000` | 4 MB | `FW_BASE` = entry point |
| Page tables | `0x24400000` | 1 MB | 16 KB L1, plus L2 tables if needed |
| Stacks + heap (tlsf) | `0x24500000` | 27 MB | |
| JIT translation cache (Track C) | `0x26000000` | 16 MB | Executable. Later the candidate for L2 way lock. |
| Boot ROM copy | `0x27000000` | 4 MB (8 MB window) | Read only after load |
| Control page (IRQ word, FPGA-written) | `0x27800000` | 4 KB | `docs/jit_abi.md` §6 |
| **Mailbox** | `0x27F00000` | 64 KB | Uncached, little-endian. Avoids Main's minimig `0x27FF4000` and BigMig's `0x27FF3000–0x27FF5FFF`. |
| Guest RAM | `0x28000000` | 64 MB default, up to 256 MB | Same base as `g3mem` today |

All addresses are build constants in one header (`sw/g3cpu/platform/baremetal/memmap.h`), shared by the firmware,
loader and Main support module.

---

## 3. Mailbox protocol (v1)

One 64 KB uncached region. Every field is **little-endian** 32-bit (BE8 firmware swaps). Polling only, no interrupts.

| Offset | Field | Writer | Meaning |
|---|---|---|---|
| `0x000` | `magic` = `'G3MB'`, `version` = 1 | loader | Checked by firmware at boot |
| `0x008` | `state` | firmware | `BOOTING`=0 (loader sets), `RUNNING`, `PAUSED`, `STOPPED`, `EXITED`, `FAULT` |
| `0x00C` | `heartbeat` | firmware | Incremented in the periodic block (every 64 guest instructions → throttled to ~1 kHz) |
| `0x010` | `doorbell`, `doorbell_seq` | loader | `NONE`, `STOP`, `PAUSE`, `RESUME`, `RESET_GUEST`, `DUMP_STATE`. Firmware copies `seq` to `ack_seq` when done. |
| `0x018` | `ack_seq` | firmware | |
| `0x020` | `exit_code`, `instr_count` (64-bit), `elapsed_gt` (64-bit), `mips_x100` | firmware | `test_bench` results (testelf flavour opcode `0x00333304`) |
| `0x040` | Config: `flavour` (testelf/rom), `byte_order`, `timebase` (icount/host), `ram_base/size`, `rom_base/size`, `entry_pc`, `entry_msr`, `entry_sdr1`, `entry_sp`, `bus_backend` (null/legacy-lite/mister) | loader | Read once at boot |
| `0x100` | Guest state snapshot: `pc`, `msr`, `gpr[32]`, `lr`, `ctr`, `cr`, `xer`, `srr0/1`, `dar`, `dsisr` | firmware | On `DUMP_STATE`, exit or fault |
| `0x300` | Fault record: `DFSR`, `DFAR`, `IFSR`, `IFAR`, `r0–r15`, `CPSR`, `SPSR` | firmware | Host abort |
| `0x400` | Log ring header: `head` (firmware), `tail` (loader), `size` | both | |
| `0x1000–0xFFFF` | Log ring bytes | firmware | 60 KB text ring; `cpu_log()` / test-ELF print opcode `0x00333303` land here |

Linux tool `g3core` (CLI) does: `load`, `start`, `stop`, `status`, `log [-f]`, `dump`, `run-tests`.

---

## 4. Task list

IDs feed the session's own task list. "Depends" means it must finish first. 1 d = one focused working day.

### M0 — Groundwork and facts (≈2 d)

| ID | Task | Depends | Done when |
|---|---|---|---|
| T0.1 | Bare-metal toolchain on the build box: `arm-none-eabi` GCC (≥ 10, Arm GNU), LE and **BE8** (`-mbig-endian`, link `--be8`) multilib checked; CMake or Make skeleton `sw/g3cpu/platform/baremetal/`. **Result:** no `arm-none-eabi` on the box; the Arm GNU 10.2 `arm-none-linux-gnueabihf` toolchain is used freestanding, with its own AEABI runtime (`platform/baremetal/rt/`), same in both byte orders | — | "Hello" object files build in both byte orders |
| T0.2 | **Board facts**, read only: SCU control (`0xFFFEC000` bit 0); `CONFIG_HOTPLUG_CPU`, `CONFIG_ARM_ERRATA_*`, `CONFIG_CACHE_L2X0`, PL310 aux control; `MPUMODRST` state; `CPU1STARTADDR` value; first 64 bytes at PA 0; cpufreq governor; who uses UART0/UART1; `cpu1/online` presence | — | Facts table in `docs/phase1b.md`; plan deltas reported |
| T0.3 | Check the §2 memory map against Main_MiSTer sources (ascal/framebuffer, minimig, other support modules) and the MacG3 `sys/` plans. Freeze `memmap.h`. | T0.2 | No overlaps; header committed |
| T0.4 | Licences: tlsf (BSD), small printf (e.g. mpaland, MIT), any Emu68 MPL-2.0 file we read or copy (none of Emu68-A964's GPL-3 files) | — | List in `sw/g3cpu/platform/baremetal/THIRD_PARTY.md` |
| T0.5 | JTAG: OpenOCD (or Arm DS) config for DE10-Nano HPS over on-board USB-Blaster II; halt and resume core #1 alone | T1.3 | Can read core #1's PC while Linux runs |

### M1 — Core reservation and "hello" (≈4 d)

| ID | Task | Depends | Done when |
|---|---|---|---|
| T1.1 | Minimal firmware `fw_hello`: assembly start (§1.5 steps 1–2, 5, 8), **no MMU yet**, writes `state=RUNNING`, increments `heartbeat`, writes "hello" to the log ring, obeys `STOP` | T0.1 | Image builds |
| T1.2 | `g3core` kernel module (extend `sw/kernel/g3mem`): ioctls `LOAD(region, file)`, `START`, `STOP`, `STATUS`; release sequence §1.4 incl. PA-0 save/restore and cache clean; refuses if `cpu1/online=1` | T0.2, T0.3 | Builds against the 5.15.1 tree as in Phase 1 |
| T1.3 | **Dev path** first: hotplug (`cpu1/online=0`) + `g3core start fw_hello` on the board | T1.1, T1.2 | Heartbeat moves, log shows "hello", `stop` works |
| T1.4 | Start/stop stress: 200 cycles of load→start→stop, checking Linux stays healthy (dmesg clean, no lockups, USB/network fine) | T1.3 | 200/200 clean |
| T1.5 | **Product path:** `MacG3.txt` with `maxcpus=1` (plus a placeholder `MacG3.rbf`: **never the Menu core**, which zero-fills DDR 0x24000000–0x3FFFFFFF; Phase 1b used a copy of the NeXT core; later a minimal MacG3 test core or the Phase 3 core). The `.txt` takes effect only when the core is picked in the OSD (not via `load_core`), and loading another core afterwards does **not** undo `maxcpus=1`. **Ask the user before installing it or rebooting.** Undo: `echo 1 > /sys/devices/system/cpu/cpu1/online` (until reboot); delete the `.txt` (and `.rbf`) and reboot (permanent). | T1.4, user OK | After boot, `nproc`=1, cpu1 in reset, `fw_hello` runs via `g3core` |
| T1.6 | `g3core` CLI (user space, `sw/g3cpu/tools/g3core/`): `load/start/stop/status/log -f/dump` | T1.2 | Used by all later tasks |

### M2 — Bare-metal runtime (≈5 d)

| ID | Task | Depends | Done when |
|---|---|---|---|
| T2.1 | Full start-up (§1.5 steps 3–4, 6–7): errata bits mirrored from T0.2, `ACTLR.SMP/FW`, page tables per §1.5, MMU and caches on | T1.3 | Cached-RAM bandwidth test from core #1 ≈ Phase 0 `malloc` numbers (≈ 470 MB/s read, ≈ 1 GB/s write) |
| T2.2 | Coherency checks: (a) core #0 writes carve-out cached, core #1 reads it correctly with no flush; (b) mailbox round trip latency; (c) fault mapping (touching Linux RAM aborts cleanly into the fault record) | T2.1 | All three pass; latencies in the doc |
| T2.3 | Exception vectors and fault record; `panic()` → mailbox `FAULT` + guest/host dump | T2.1 | Forced data abort, undefined instruction and prefetch abort each produce a correct record |
| T2.4 | C/C++ runtime: crt0, `.bss`, `.init_array`, `operator new/delete` → tlsf heap, `__cxa_pure_virtual`, `-fno-exceptions -fno-rtti -ffreestanding -nostdlib`, `memcpy/memset/strlen` (optimised A9 versions), `snprintf` → log ring | T2.1, T0.4 | C++ test with globals, virtuals and new/delete runs |
| T2.5 | Platform services: global timer read, `platform_sync_icache(addr,len)` (`DCCMVAU`/`ICIMVAU`/`BPIALL`/`DSB`/`ISB`, no L2 ops), `platform_poll()` (doorbell + heartbeat), `platform_exit(code)` | T2.4 | Unit checks; `sync_icache` cost per KB measured vs Phase 0's 3.1 µs/KB + 2.4 µs syscall |

### M3 — Freestanding PearPC CPU core (≈5 d, patch series `sw/g3cpu/patches/phase1b/`)

Inventory of hosted dependencies in upstream `src/cpu/cpu_generic` (checked 2026-11-11): `gConfig` and
`sys_mutex exception_mutex` in `ppc_cpu.cc`; `ht_printf` in `ppc_cpu.cc`, `ppc_fpu.cc/.h`, `ppc_mmu.cc`; `String` in
`ppc_mmu.cc`; `fprintf/fopen/exit` in `ppc_cpu.cc`, `ppc_dec.cc`, `ppc_opc.cc`; `malloc/new` in `ppc_cpu.cc`,
`ppc_fpu.cc`, `ppc_mmu.cc`; includes of `tools/snprintf.h`, `debug/tracers.h`, `info.h`, `system/systhread.h`,
`system/display.h`, `<unistd.h>`. No C++ `throw`/`catch` is used in the core.

Each patch must keep the Linux build at **11/11** test ELFs (x86 and armhf), checked by a script on the build box.

| ID | Task | Depends | Done when |
|---|---|---|---|
| T3.1 | `0012`: `CpuConfig` struct (pvr, hid1, timebase, …) passed in by the platform; `ppc_cpu.cc` stops reading `gConfig`. Linux platform fills it from `gConfig`. | — | Linux 11/11 |
| T3.2 | `0013`: logging hook `cpu_log(level, fmt, …)` replaces `ht_printf`/`fprintf` in the core (Linux → `ht_printf`, bare-metal → log ring) | — | Linux 11/11 |
| T3.3 | `0014`: `exception_mutex` → platform hook `cpu_lock/unlock` (Linux: `sys_mutex`; bare-metal single core: IRQs masked, so no-op plus barrier) | — | Linux 11/11 |
| T3.4 | `0015`: remove `String` from `ppc_mmu.cc` (fixed `char` buffers); `0016`: `exit()`/file I/O → `platform_exit`/`cpu_log`; `0017`: allocations → `platform_alloc` (or static arrays where sizes are fixed) | — | Linux 11/11 |
| T3.5 | `0018`: header decoupling. The core includes only `system/types.h`, `sysendian.h`, its own headers, `cpu/*.h` and `io/bus/bus.h`. `tracers.h`, `info.h`, `systhread.h`, `display.h` and `prom` go behind the Linux platform. | T3.1–T3.4 | Core compiles with `-ffreestanding` and no PearPC `tools/` |
| T3.6 | Bare-metal build of the core + `io/bus` (backends `null` and a new `testmem` that only serves RAM) in `sw/g3cpu/platform/baremetal/`. Outputs `g3cpu_fw_le.img` and `g3cpu_fw_be8.img`. | T3.5, T2.4, T2.5 | Firmware links; size reported |

### M4 — Test ELFs bare-metal, LE (≈3 d)

| ID | Task | Depends | Done when |
|---|---|---|---|
| T4.1 | **Result:** guest images are **PROM snapshots** taken from the Linux build (patch 0017, `tools/mk_guest_image.sh`), not a host re-implementation of `mapped_load_elf()`. Original plan: guest-image tool `sw/g3cpu/tools/mk_guest_image`: does on the host what the HLE PROM's `mapped_load_elf()` did (load ELF at `0x100000`/`0x200000`, 1:1 page table at `0x300000`, SDR1 `0x300003`, MSR `0x2030`, stack). Outputs a RAM image + entry state for the mailbox config. Also usable by the Linux build, so both configurations run identical images. | — | Linux build runs the tool's images: 11/11 |
| T4.2 | Firmware testelf flavour: read config, set `gCPU` entry state, run, print opcode → log ring, exit opcode → `EXITED` + counters | T3.6, T4.1 | One ELF passes on core #1 |
| T4.3 | `g3core run-tests`: loops all 11 ELFs (load, start, wait `EXITED`, compare log with expected) | T4.2, T1.6 | **11/11 LE bare-metal** |
| T4.4 | `test_bench.elf` MIPS, LE bare-metal, 3 runs | T4.3 | Number recorded; target ≥ 6.83 |

### M5 — BE8 build (≈4 d)

| ID | Task | Depends | Done when |
|---|---|---|---|
| T5.1 | BE8 start-up: `SCTLR.EE=1`, `SETEND BE` before any data access; LE accessors (`le32_read/write` with `REV`) for **every** device register (UART, global timer, PL310 if touched) and for mailbox fields | T3.6 | `fw_hello` BE8 runs and logs correctly |
| T5.2 | PearPC `sysendian.h` BE host path: `ppc_*_from_BE` become no-ops. Audit the core for byte-order assumptions: FPU unions/`uint64` punning, `ppc_mmu.cc` sub-word loads, string/multiple ops, `lwbrx/stwbrx`, `dcbz`, and the guest-image tool's byte order. Patch `0019`. **Result:** no patch needed (0019 unused). Any code generator must store BE8 opcodes byte-swapped (instruction words stay LE in BE8). | T5.1, T4.3 | Linux LE still 11/11 |
| T5.3 | **11/11 BE8 bare-metal**, plus `test_bench` MIPS BE8, 3 runs | T5.2 | Numbers recorded |
| T5.4 | (Optional) qemu-arm BE8 user-mode run of the core for CI (`qemu-armeb`) | T5.2 | CI script, if it works |

### M6 — ROM smoke test, measurements, decision (≈3 d)

| ID | Task | Depends | Done when |
|---|---|---|---|
| T6.1 | Rom flavour bare-metal with the `null` backend: the user's Beige ROM (from the board's `/media/fat/macg3/p1/beige.rom`, never committed) runs from `0xFFF00100`. The first N MMIO accesses go to the log ring, matching the Phase 1 trace (§4b of `docs/phase1.md`). Host timebase from the global timer. | T4.3 | Trace matches Phase 1 for the first 1,000 accesses |
| T6.2 | Stability: `test_bench` loop for 8 h on core #1 while Linux does normal MiSTer work (OSD, USB, network); start/stop 200× with the full firmware | T5.3 | No faults, no Linux errors |
| T6.3 | Comparison table: Linux process (g3mem) vs bare-metal LE vs bare-metal BE8 (MIPS, ±%), plus `sync_icache` cost and mailbox latency | T4.4, T5.3 | Table in `docs/phase1b.md` |
| T6.4 | Decisions: BE8 vs LE for the JIT (decision 4) and product configuration (decision 5), with reasons. PLAN.md delta proposed (not edited by the session). | T6.3 | Written in `docs/phase1b.md` |
| T6.5 | `docs/phase1b.md`: facts, results, reproduce steps, undo steps for `MacG3.txt` | all | Committed |

### Explicitly out of scope for 1b

- Main_MiSTer support module with OSD (Phase 3; 1b uses the `g3core` CLI).
- FPGA H2F seam and `mister` backend traffic (Phase 3). Page-table entries are prepared but unused.
- GIC interrupt routing to core #1 (polling stays). L2 way lock (J5).
- Any change to Linux kernel sources or the MiSTer SD card image beyond `MacG3.txt` (and that only with the user's OK).

---

## 5. Critical path and schedule

```
T0.1 ─┬─ T1.1 ─┐
T0.2 ─┼─ T0.3 ─┴─ T1.2 ─ T1.3 ─ T1.4 ─ T1.5 (user OK)
      │                    └─ T2.1 ─ T2.2/T2.3 ─ T2.4 ─ T2.5 ─┐
      └─ T3.1..T3.4 (parallel, Linux-only) ─ T3.5 ────────────┴─ T3.6 ─ T4.2 ─ T4.3 ─ T4.4
                                                       T4.1 ──┘          └─ T5.1 ─ T5.2 ─ T5.3 ─ T6.x
```

Week 1: M0, M1, T3.1–T3.4. Week 2: M2, T3.5–T3.6, T4.1. Week 3: M4, M5. Week 4 (buffer): M6.

## 6. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| Errata/diagnostic bits on core #1 differ from Linux's | Rare data corruption or coherency bugs | T0.2 lists Linux's settings; T2.1 copies them exactly; T6.2 soak test |
| Forgetting `ACTLR.SMP` or using non-shareable attributes | Mailbox and ACP not coherent | Built into the start-up code, checked by T2.2(a) |
| Writing PA 0 disturbs Linux | Kernel corruption | Only the 64 bytes Linux itself uses for this purpose; saved and restored (§1.4) |
| Someone onlines cpu1 under `maxcpus=1` | Linux steals the core mid-run | Loader checks; documented; optional udev rule |
| L2 maintenance from core #1 | Corrupts Linux's cache state | Rule: no L2 ops in 1b; only coherent memory is shared |
| BE8 bugs in PearPC's untested BE path | Slips M5 | LE path finishes first; BE8 is a comparison, not a blocker for the J1 track |
| CPU frequency change | Bridge and timing problems | Loader checks governor = `performance` |
| Bare-metal crashes are hard to debug | Slow progress | Fault record, log ring, JTAG (T0.5), and the Linux build for all logic bugs |

## 7. Interfaces shared with Track C (J1, running in parallel)

- `platform_sync_icache(addr, len)`: the J1 emitter calls this; on Linux it wraps `__clear_cache`.
- JIT code buffer: on bare-metal, the carve-out region `0x26000000` (16 MB, executable). On Linux, the RWX `mmap`.
- `cpu_log`, `CpuConfig`, the `platform_*` hooks from M3: J1 uses the same hooks, so the JIT is freestanding from
  day one.
- Byte order: J1 starts LE (`LDR+REV`, as `docs/jit_abi.md`). If T6.4 picks BE8, the swap points go behind one
  emitter macro.

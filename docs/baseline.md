# Phase 0 baseline: interpreter speed, HPS memory/MMIO, JIT feasibility

Measured 2026-11-10 on the project's DE10-Nano/MiSTer. All numbers are from real runs on the board unless the
table marks them **NOT MEASURED** or **proxy**.

## Summary

| Quantity | Result |
|---|---|
| PearPC generic interpreter, guest RAM in `malloc` (cacheable) | **6.83 guest MIPS** (3 runs: 151.70 / 151.66 / 151.67 s for 1,036,179,152 instr.) |
| Same, guest RAM in `/dev/mem` window of FPGA-reserved DDR (PA 0x28000000) | **2.72 guest MIPS** (381.06 s): 2.5× slower, because that mapping is **uncached** |
| PearPC `test/` ELFs (11) | 11/11 PASS on the A9 (generic core, headless) |
| Reserved-DDR `/dev/mem` mapping vs cacheable RAM | read 29 vs 472 MB/s; write 60 vs 996 MB/s; 8 KB-working-set load 147 vs 5.4 ns |
| HPS device-register read (proxy for MMIO; FPGA manager GPI, L4 bus) | **186 ns (149 A9 cycles)**; rstmgr L4 register 342 ns |
| True H2F AXI bridge read/write latency | **Measured 2026-11-21 with the MacG3 core** (`docs/phase3.md` "Bridge latency"): H2F read **205 ns**, write 230 ns (strongly ordered, not posted); LW-H2F read **332 ns**, write 340 ns; master abort 1.2 µs |
| ACP / F2H DMA throughput | **NOT MEASURED, deferred to Phase 3**: needs new RTL (F2H bridge also unused by `sys/`) |
| Executable anonymous `mmap` | **Works**: RWX `PROT_READ|WRITE|EXEC` anonymous mapping OK; W^X `mprotect` flip ≈ 15.7 µs per cycle |
| `__clear_cache` | ≈ **3.1 µs per KB** (≈ 77 cycles per 32-byte line) for ≥ 4 KB; fixed cost ≈ 2.4 µs per call |
| Call + return into generated code | 10.8 cycles (`blx` → `add; bx lr`), loop overhead ≈ 2 cycles of that |
| Dispatcher (table lookup + `blx`, 256 blocks) | 27.6 cycles per block |
| Direct-linked blocks (`B` to next, 1024 × 4-insn blocks) | 10.8 cycles per block (BTAC overflowed by 1024 branch targets) |
| `LDR+REV` vs `LDR` (L1-resident) | 3.74 vs 2.03 ns per 32-bit access in an unrolled loop (+1.4 cycles); load-use chase 9.3 vs 5.5 cycles |
| `REV+STR` vs `STR` (L1) | 2.69 vs 2.03 ns (same ALU work); REV costs ≈ 0.5 cycle on the store side |
| VFP double | `vmul.f64` 2.14 cyc/op throughput, 7.5 cyc latency; `vadd.f64` 1.07 / 5.4; `vmla.f64` 2.15 cyc/op; fmadd as `vmul+vadd` 3.5 cyc |
| FPSCR `vmrs`+`vmsr` pair | 6.4 cycles |
| **Proposed J5 target** | **≥ 60 guest MIPS** on `test_bench.elf` (≈ 9× interpreter) as the exit gate; stretch 100 MIPS. J2 checkpoint ≥ 25 MIPS. |

## Hardware and software

| | |
|---|---|
| Board | Terasic DE10-Nano (Cyclone V SE 5CSEBA6, dual Cortex-A9 r3p0 `CPU part 0xc09`), MiSTer |
| CPU features | `half thumb fastmult vfp edsp thumbee neon vfpv3 tls vfpd32`; no VFPv4/FMA |
| Clock | 800 MHz (`scaling_cur_freq` 800000, governor `performance`; 400 MHz also offered) |
| Kernel | `Linux 5.15.1 #7 SMP Thu Jul 9 09:11:05 BST 2026`, built with Arm GNU 10.2-2020.11; `PREEMPT_NONE`, `HZ=1000`, `CMA=y`, `HW_PERF_EVENTS=y`, `STRICT_DEVMEM` off, no HIGHMEM |
| cmdline | `mem=511M memmap=513M$511M`: Linux owns 0–0x1FEFFFFF; 0x1FF00000–0x3FFFFFFF reserved for FPGA/Main |
| Userland | glibc 2.31, libstdc++ GLIBCXX_3.4.28; no `gcc`, no `perf` binary |
| Load during runs | Your NeXT-Color dev core (`clk66M`) was running. Main_MiSTer pins itself to **CPU1** and kept it ≈ 100% busy. All benchmarks ran on **CPU0** (`taskset -c 0`), so they shared L2 and DDR with that load. |
| Cross toolchain | Build box `quartus` (192.168.1.65): Linaro GCC 6.5.0-2018.12 `arm-linux-gnueabihf`. Flags: `-O2 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard` (configure adds `-O3 -fomit-frame-pointer`). Dynamic link against the MiSTer's glibc/libstdc++ works. |
| PearPC | submodule `sw/g3cpu/pearpc` @ `2e27a1f` (upstream, unmodified); build-time patches in `sw/g3cpu/patches/phase0/` |

DDR region choice: guest RAM tests used PA 0x28000000 (64 MB). The running Main_MiSTer maps only 0x1FF00000 (64 KB),
0x22000000 (≈ 24 MB, scaler/framebuffer) and 0xFF000000. The NeXT core's `DDRAM` port uses 0x30000000+. Stock Main
also uses 0x20000000 and 0x27FF4000 (minimig). Nothing else on the board was touched; all files lived in
`/tmp/macg3` (tmpfs), with no writes to the SD card.

## Method

### PearPC build (`sw/g3cpu/build_armhf.sh`)
Copies the pinned submodule, applies `patches/phase0/*.patch`, runs `./configure --host=arm-linux-gnueabihf
--enable-cpu=generic --enable-ui=none`, and builds `src/ppc`. The patches are kept minimal:

| Patch | Why |
|---|---|
| `0001-ui-none-headless-only-build` | New `--enable-ui=none`. Upstream already has runtime `--headless`, but must still link X11 or SDL; the MiSTer has neither. |
| `0002-guest-ram-from-dev-mem` | `PEARPC_DEVMEM_BASE=<PA>` mmaps guest RAM from `/dev/mem` instead of `malloc` (`PEARPC_DEVMEM_SYNC=1` adds `O_SYNC`). |
| `0003-mips-counter-and-optional-trace-log` | 64-bit retired-instruction counter + `CLOCK_MONOTONIC`, printed at the test-exit opcode. Upstream unconditionally writes `trace_generic.log` to cwd every 10k instructions; now only with `PEARPC_TRACE_GENERIC`. |
| `0004-generic-export-ppc_read_effective_byte` | Upstream bug: `inline` definition in `ppc_mmu.cc` but called from `ppc_dec.cc` → undefined symbol at `-O3`. The generic core does not link on any host without this. |

### Interpreter MIPS
`taskset -c 0 ./ppc --headless test/test_bench.cfg` (upstream `test_bench.elf`: xorshift data generation, MD5, LZSS
compress and decompress of 128 KB, MD5 check). MIPS = retired guest instructions / wall time from `ppc_cpu_run()` entry to the
exit opcode. The interpreter's own 1-in-1M-instruction progress print is included (negligible).
`--memory_size=67108864` for the `/dev/mem` comparison. The malloc run gives the same 6.83 MIPS at 64 and at 128 MB.

### HPS memory / MMIO proxy (`sw/g3cpu/bench/hpsbench.c`)
Stream read/write over 16 MB, plus a dependent random pointer chase within 1 MB and within 8 KB, for: `malloc`;
`/dev/mem` of reserved DDR; and the same with `O_SYNC`. Device-register latency: 1M back-to-back volatile reads
of FPGA-manager `GPI` (0xFF706014, the fabric-driven register Main_MiSTer's `fpga_io` polls), FPGA-manager `STAT`
and reset-manager `STAT`. These are **read-only**. Register **write** latency was not measured: the only
fabric-facing writable register is `GPO`, which is the live `hps_io` command channel of the running core.

### JIT micro-benchmarks (`sw/g3cpu/bench/jitbench.c`)
Hand-written A32 code in an anonymous RWX mapping, timed with `CLOCK_MONOTONIC`. Cycles assume 800 MHz.
- `__clear_cache`: write N bytes of fresh code (NOPs + `bx lr`), time `__builtin___clear_cache`, then execute it.
  Alternates between two buffers so lines are always dirty.
- Call/return: `blx` to a 2-instruction generated function in a C loop. Dispatcher: 256 generated blocks each
  return the next block index, and C looks up a table and calls it. Direct link: 1024 four-instruction blocks chained
  with patched `B` instructions.
- Byte swap: unrolled ×4 `LDR` vs `LDR+REV`, `STR` vs `REV+STR`, over 16 KB, 256 KB and 16 MB buffers. Load-use
  latency via a Sattolo-cycle pointer chase stored native vs big-endian.
- VFP: 8 independent `vmul.f64`/`vadd.f64` chains (throughput), dependent chains (latency), 4 independent
  `vmla.f64` and `vmul+vadd` pairs, `vmrs`/`vmsr fpscr`.

## Raw results

```
== 1. executable anonymous mmap ==
  RWX mmap: OK, generated code returned 42 (expect 42)
  W^X flip (RW->write->RX->call, 64 KB region): 15.73 us per cycle
== 2. __clear_cache cost (code freshly written each time) ==
       64 B: clear_cache     2.42 us  ( 38.70 us/KB, 967.6 cyc/line)  [emit-store 1.17 us]
      256 B: clear_cache     2.95 us  ( 11.82 us/KB, 295.4 cyc/line)  [emit-store 1.31 us]
     1024 B: clear_cache     5.14 us  (  5.14 us/KB, 128.4 cyc/line)  [emit-store 1.82 us]
     4096 B: clear_cache    13.90 us  (  3.47 us/KB,  86.9 cyc/line)  [emit-store 3.92 us]
    16384 B: clear_cache    49.68 us  (  3.10 us/KB,  77.6 cyc/line)  [emit-store 12.98 us]
    65536 B: clear_cache   193.36 us  (  3.02 us/KB,  75.5 cyc/line)  [emit-store 48.15 us]
   262144 B: clear_cache   806.33 us  (  3.15 us/KB,  78.7 cyc/line)  [emit-store 225.74 us]
  1048576 B: clear_cache  3162.97 us  (  3.09 us/KB,  77.2 cyc/line)  [emit-store 1065.28 us]
== 3. call/return into generated code ==
  blx -> add; bx lr round trip: 13.46 ns = 10.8 cycles
  baseline loop (inline add):    2.68 ns = 2.1 cycles
  dispatcher loop, 256 blocks, table lookup + blx: 34.56 ns = 27.6 cycles/block
  direct-linked chain (4-insn blocks, B to next): 13.55 ns = 10.8 cycles/block
== 4. byte-swapped load/store throughput (ns per 32-bit access) ==
  16 KB (L1)   LDR 2.030  LDR+REV 3.742  | STR 1.690  STR(+add) 2.032  REV+STR 2.687
  256 KB (L2)  LDR 7.411  LDR+REV 8.984  | STR 1.822  STR(+add) 2.172  REV+STR 2.834
  16 MB (DDR)  LDR 8.194  LDR+REV 9.600  | STR 4.016  STR(+add) 3.977  REV+STR 4.096
  chase 16 KB (L1)   LDR 6.85 ns (5.5 cyc)  LDR+REV 11.58 ns (9.3 cyc)
  chase 256 KB (L2)  LDR 43.55 ns (34.8 cyc)  LDR+REV 52.73 ns (42.2 cyc)
  chase 16 MB (DDR)  LDR 253.62 ns (202.9 cyc)  LDR+REV 259.47 ns (207.6 cyc)
== 5. VFP double throughput / latency ==
  vmul.f64 throughput (8 indep): 2.14 cycles/op = 373 MFLOPS
  vadd.f64 throughput (8 indep): 1.07 cycles/op = 745 MFLOPS
  fmadd as vmul+vadd (4 indep pairs): 3.49 cycles/fmadd
  vmla.f64 (4 indep accumulators): 2.15 cycles/op
  vmul.f64 latency (dependent): 7.50 cycles
  vadd.f64 latency (dependent): 5.37 cycles
  vmrs+vmsr fpscr pair: 6.44 cycles

== hpsbench, DDR window PA 0x28000000, 16 MB ==
  malloc (cacheable)             read 471.9 MB/s  write 995.9 MB/s  chase(1MB) 159.0 ns  chase(8KB)   5.4 ns
  /dev/mem reserved DDR          read  29.1 MB/s  write  59.8 MB/s  chase(1MB) 174.6 ns  chase(8KB) 146.9 ns
  /dev/mem reserved DDR, O_SYNC  read  29.1 MB/s  write  59.0 MB/s  chase(1MB) 174.9 ns  chase(8KB) 149.4 ns
  fpgamgr GPI 0xFF706014         read 186.5 ns (149.2 cyc)
  rstmgr STAT 0xFFD05000         read 342.1 ns (273.6 cyc)
  fpgamgr STAT 0xFF706000        read 186.1 ns (148.9 cyc)
```

## Findings

1. **The interpreter is slower than PLAN.md assumed.** At 6.8 MIPS it runs ≈ 1/40–1/60 of a 266–300 MHz 750
   (the risk table says 1/10–1/20). The JIT stays on the critical path, and the interpreter alone cannot even
   carry Phase 3 bring-up comfortably: the ROM's POST and OF memory tests will take minutes.
2. **Guest RAM in reserved DDR via `/dev/mem` is uncached.** On ARM, `phys_mem_access_prot()` returns
   `pgprot_noncached` for any PFN outside kernel memory (`!pfn_valid`); `O_SYNC` makes no difference. Each access costs
   ≈ 150 ns regardless of locality, and the interpreter drops to 2.7 MIPS. For a JIT, whose hot path *is* guest
   loads and stores, this would be fatal (≈ 27× per access). PLAN §3 decision 1 ("reserve in FPGA DDR region,
   `mmap` it, cacheable for the ARM") **cannot be done with plain `/dev/mem`.** Options:
   - a small kernel driver (`g3mem`) that `remap_pfn_range`s the reserved region with normal cacheable
     attributes (write-back, shareable). Coherent with FPGA DMA only if every FPGA master goes through the
     **ACP**, which PLAN already requires, and with no F2SDRAM writers into guest RAM. The MiSTer kernel is
     already custom-built (`#7`, Arm GNU 10.2), so adding a module is practical.
   - or carve guest RAM from Linux memory: raise `mem=`, then use CMA (`CONFIG_CMA=y` already) through a driver
     that hands out a physically contiguous, cacheable buffer and its PA (for the FPGA's ACP master).
   Either way it needs kernel work, and that should be a Phase 1 item.
3. **CPU-core assignment is the reverse of PLAN §3.** Main_MiSTer `main()` pins itself to **CPU1**
   (`sched_setaffinity(CPU_SET(1))`), and its offload thread to CPU0. The cmdline has no `isolcpus`. Either run
   `g3cpu` on CPU0, or patch Main_MiSTer (`sw/main_support`) to move to CPU0 for this core. Also,
   `PREEMPT_NONE` + `HZ=1000` with no `isolcpus`/`nohz_full` means 1 kHz tick interference on the emulator core.
4. **MMIO round trip will be ~150–350 ns** (proxy: L4 register reads). A real H2F AXI read through fabric logic
   at ~100 MHz is likely in the same 150–300 ns range, about 120–250 A9 cycles per guest MMIO read. That confirms the
   shadow-status-page plan for polled registers. Measure the real number with the Phase 3 bridge.
5. **`__clear_cache` is expensive relative to code size**: 3.1 µs/KB, about 3× the cost of just storing the
   code bytes (translation work comes on top). Batch flushes per translation group, not per block: there is a ≈ 2.4 µs fixed cost per call
   (syscall `cacheflush` on ARM Linux). Executable anonymous mmap works (RWX allowed), so W^X flips (≈ 16 µs
   each) are unnecessary.
6. **Block linking matters.** Returning to a C dispatcher costs ≈ 28 cycles per block, against ≈ 11 for a patched direct
   branch (and ≈ 11 for a bare call/return). For PPC basic blocks of ~5–6 instructions, the dispatcher alone would
   cap throughput near 160 MIPS before any real work, so direct linking (J2) and an inline indirect-branch hash
   (not a C round trip) are essential.
7. **Byte swapping is cheap**: `REV` adds ≈ 1.4 cycles per load in a throughput loop and ≈ 4 cycles to the
   load-use chain (L1), and ≈ 0.5 cycle per store. Keeping guest RAM big-endian is fine.
8. **VFP**: `vmul.f64` is half-rate (2 cycles), `vadd.f64` full-rate, latencies 7.5 and 5.4 cycles. Non-fused
   `fmadd` costs ≈ 3.5 cycles throughput. FPSCR access costs ≈ 6 cycles per pair, so mirror the rounding mode only on
   `mtfsf*` / `mtfsb*` / `mtfsfi`, never per FP instruction.

## Bare-metal option (after Emu68-A964 / BigMig)

**Status: evaluation only, not measured on MacG3.** Source: the READMEs of
[Emu68-A964](https://github.com/raparici/Emu68-A964) (0.9.354) and
[BigMig-Emu68A9](https://github.com/raparici/BigMig-Emu68A9), plus Emu68-A964's `src/pistorm/amiga_memmap.h` and
`src/de10nano/start_de10nano.c`, read 2026-11-10.

### What BigMig does
- Linux boots with **`maxcpus=1`**. That argument comes from the core's `<core>.txt` file next to the `.rbf`, which is
  MiSTer's standard per-core boot-argument mechanism (its second line keeps a user `u-boot.txt` `v=` line from
  overriding it). Loading the core reloads Linux, so the board restarts once. Any other core gets both CPUs back.
- BigMig's own Main (installed as a second binary, `main=MiSTer_BigMig`) starts `/media/fat/linux/Emu68.img`
  **bare-metal on core #1**. That firmware has its own MMU tables, L1/L2 maintenance, UART and timers, and takes
  core #1 out of reset via the system manager's CPU1 start address and the reset manager.
- The JIT and guest RAM live in a DDR carve-out mapped **cacheable** (`MMU_CACHED 0x4c06`). The carve-out starts at
  0x28000000 (image load address and core #1 entry), with more regions up to 0x3FFFFFFF.
- The FPGA is reached through an **AXI seam** at 0xC0000000 (`MMU_DEVICE`, strongly ordered). BigMig's `sys/` enables
  the bridge that stock MiSTer leaves unused. Unmapped guest regions are `MMU_TRAP`: the access aborts and the handler
  forwards it over the seam.
- Core #1 and Main share a few uncached pages (0x27FF3000–0x27FF5FFF) for settings, status, doorbells and data rings.
- Two PL310 L2 ways are locked for translated code; they report about 18% faster in BlitzQuake.
- The JIT runs the core **big-endian (BE8)**.
- Reported speed: SysInfo 837–842 "MIPS" at 1.2 GHz. That is a 68k SysInfo number, not comparable to guest
  MIPS here, but it is the only existing ARMv7 JIT on this board.

### What it would fix for MacG3

| Phase 0 finding | Bare-metal answer |
|---|---|
| 2: `/dev/mem` reserved DDR is uncached (2.72 vs 6.83 MIPS, 147 vs 5.4 ns per access) | Map the carve-out cacheable in our own page tables. No `g3mem` kernel driver. FPGA DMA still has to go through the ACP for coherency. |
| 3: Main_MiSTer pins to CPU1; no `isolcpus`; 1 kHz tick | With `maxcpus=1` Linux runs only on core 0 (Main's CPU1 affinity request has nowhere to go). Core #1 has no scheduler, no tick and no other processes. |
| 7: `REV` on every guest access | In BE8 a big-endian PPC guest needs no swap: guest loads/stores become plain `LDR`/`STR`. Only the few pages shared with Main (little-endian) need swapping. |
| H2F not instantiated in stock `sys/` | Start from BigMig's seam (`sys/`, `seam.sdc`). Their measured chip-RAM access over the seam, including Agnus arbitration, is 607 ns. |
| 4: MMIO round trip | Map guest MMIO windows as device memory over the bridge, or trap to a slow path. Both fit PLAN's soft-TLB "IO marker" design. |
| J5 tuning | L2 way lock for the translation cache; no Linux interference in timing. |

### What it costs
- **Freestanding PearPC.** The bare-metal build has no glibc, pthreads, files or C++ exceptions. The CPU core uses
  `String`, `gConfig`, `ht_printf` and `sys_mutex`, which need replacing. Emu68 uses tiny-stl and the tlsf allocator.
  Keep the Linux userland build (this document's build) for development, qemu-arm CI, lock-step validation and the
  `pearpc_legacy` test bench; add a bare-metal target for the product, as Emu68 does with its `raspi`/`virt` targets.
- **Big-endian host build of PearPC.** `system/arch/sysendian.h` has the hooks, but BE8 is untested.
- **Debugging** is UART or JTAG only: no gdb, no `perf`. The Linux build has to carry correctness work.
- **Interrupts:** keep polling a coherent word, or route FPGA IRQs through the GIC to core #1. Linux owns the GIC
  distributor, so routing needs care.
- **Kernel/clock:** BigMig is validated on Linux 5.15.1. It reports that the 6.18 CPU-frequency driver gates the
  bridge clock during clock changes. Avoid ARM clock changes while running, or apply them only at reset.
- **Boot path:** one board restart on core load (the `.txt` mechanism), plus a Main_MiSTer support module that
  loads and starts the firmware (PLAN's `sw/main_support`).
- **Licences:** Emu68 and most of Emu68-A964 are MPL-2.0, which may be combined with GPL. PearPC is GPL-2.
  Don't take Emu68-A964's GPL-3.0-or-later files (ZZ9000, uaesnd, `a3d_be_soft.c`).
- **Address map:** BigMig uses 0x27000000–0x3FFFFFFF. That doesn't matter, since only one core is ever loaded, but
  copying its constants means re-checking each one against the Rage 128 VRAM option and Main's own regions.

### Track C note
Emu68-A964 keeps Emu68's translator, written against an **A64 encoder interface**, and implements that interface in
A32: single instructions in `shims/`, multi-word sequences in `emit/`, encoder headers in `superinc/`. The same
approach could port PearPC's `cpu_jitc_aarch64` with less rewriting than a new emitter. The hard part is 31 vs 16
registers; their register allocator shows one solution. Worth a short evaluation before J1 starts.

### Recommendation
Treat bare-metal on core #1 as the **product configuration**, and the Linux process as the development and test
configuration. Phase 1's `BusBackend` and JIT ABI should not assume a Linux process: no syscalls in the hot path,
no `mmap`/`/dev/mem` in the core, and platform start-up behind its own layer. The first measurement to make is
`test_bench.elf` on the interpreter, bare-metal BE8 with cached carve-out RAM. Expected: at or above the 6.83 MIPS
`malloc` figure.

## Proposed J5 target

**J5 exit: ≥ 60 guest MIPS on `test/test_bench.elf`** (≈ 9× the 6.83 MIPS interpreter), measured with
guest RAM in the Phase 1 cacheable reserved-DDR mapping on the emulator core. Stretch goal **100 MIPS**.
Intermediate gate: **J2 ≥ 25 MIPS** on the same benchmark.

Rationale: from the numbers above, a translated integer instruction costs ~1–1.5 cycles; a load/store with an
inline soft-TLB probe plus `LDR+REV` costs ~7–9 cycles in L1 (more on misses). Block linking adds ~2 cycles per guest
instruction at 5–6 instructions per block. With ~25–30% memory operations that gives ≈ 5–7 cycles per guest instruction,
i.e. 115–160 MIPS peak. With cache/TLB misses, flag materialisation and helper calls, ~60 sustained is a realistic
committed target and 100 is the stretch. 60 MIPS is roughly a 750 at 60–80 MHz on this kind of code.
PLAN's "≥ 5× interpreter" (= 34 MIPS) is too low to call the JIT done.

## Not measured / follow-ups

| Item | Status | What is needed |
|---|---|---|
| H2F (and LW-H2F) AXI read/write latency | **DONE 2026-11-21** (Phase 3 core, `sw/g3cpu/bench/p3lat.c`): H2F 205 ns read / 230 ns write, LW 332 / 340 ns; the 150–350 ns proxy held | `docs/phase3.md` "Bridge latency" |
| Device-register write latency | **DONE 2026-11-21** for strongly-ordered stores: not posted (a store costs as much as a load, + `dsb` adds ~15–20 ns) | Device-type (posted) mapping still to try for the JIT MMIO path (J4) |
| ACP / F2H DMA throughput | DEFERRED to Phase 3 | F2H bridge + ACP AXI master RTL (`fpga2hps` also unused in `sys/`). |
| Cacheable reserved-DDR mapping | DONE in Phase 1 / 1b | `g3mem` gives 6.83 MIPS, same as `malloc` (`docs/phase1.md`); bare-metal core #1 gives 7.54 LE / 7.79 BE8 (`docs/phase1b.md`, Phase 1b branch). |
| `perf` profiling | Kernel supports HW perf events; no `perf` binary on the MiSTer | Cross-build `perf` (or `perf_event_open` in-process) before J5 tuning. |

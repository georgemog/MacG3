# MacG3 board set-up (DE10-Nano / MiSTer)

Two boards run the bare-metal PowerPC emulator on A9 core #1 with cached guest RAM. Both were set up the same way
(MiSTer2 on 2026-11-23). Use one board per session: take `/media/fat/macg3/board.lock` (`flock`) for every board
run, put files under `/media/fat/macg3`, never `/tmp`.

## 1. The two boards

| | MiSTer1 | MiSTer2 |
|---|---|---|
| Host | `root@mister` (always use the hostname) | `root@mister2` (always use the hostname) |
| Used by (2026-11) | Rage Pro board work | HPS disks / Mac OS boot |
| Kernel (`uname -r`) | `5.15.1` (MiSTer-v5.15) | `6.18.38-MiSTer` (MiSTer-v6.18, built 2026-09-12 at about `6a581bac4`) |
| Module vermagic | `5.15.1 SMP mod_unload ARMv7 p2v8` | `6.18.38-MiSTer SMP mod_unload ARMv7 p2v8` |
| `g3mem.ko` | `macg3/p1b/g3mem.ko` (`81db5323`) | `macg3/core1/g3mem.ko` (`8e63a7d7`) |
| Kernel cmdline | stock: `… mem=511M memmap=513M$511M …` | same |
| `linux/u-boot.txt` | `ethaddr=…` only | `ethaddr=…` only |
| `_Computer/MacG3.txt` | `v=loglevel=4 maxcpus=1` + `scrtest=…` | same file (`41ed2151`) |
| `_Computer/MacG3.rbf` | core `a3ab2e9a` (main 344be22 RTL: seam v3.4, PS/2→ADB, Cuda SR fix, 2026-11-23; older in `macg3/backup/`) | same core `a3ab2e9a` (older in `macg3/backup/`) |
| Core #1 kit | `macg3/p1b`, `p3b`, `j3`, … | `macg3/core1` (all of it, see §3) |

The modules are **not** interchangeable: `insmod` refuses a module whose vermagic does not match the running kernel.

Both kernels: Arm GNU 10.2-2020.11 toolchain, `CONFIG_MODVERSIONS` off, no module signing, `CONFIG_DEVMEM=y`
without `STRICT_DEVMEM`, `CONFIG_HOTPLUG_CPU=y`. The 6.18 kernel xz-compresses its own modules; `g3mem.ko` is
loaded uncompressed with `insmod`.

## 2. What core #1 needs

- **Carve-out:** nothing to configure. The stock MiSTer cmdline `mem=511M memmap=513M$511M` gives Linux
  0–0x1FEFFFFF only, and 0x1FF00000–0x3FFFFFFF is left to the FPGA and Main. Core #1 uses 0x24000000–0x37FFFFFF
  (`sw/g3cpu/platform/baremetal/memmap.h`): firmware 0x24000000 (4 MB), page tables 0x24400000, heap
  0x24500000 (27 MB), JIT cache 0x26000000 (16 MB), ROM copy 0x27000000 (8 MB), control/boot-state/NVRAM pages
  0x27800000–0x27803FFF, mailbox 0x27F00000 (64 KB, uncached), guest RAM 0x28000000 (64 MB default, up to
  256 MB). `/dev/g3mem` maps guest RAM write-back cacheable (default `phys=0x28000000 size=64M`; the Phase 3 Linux
  backend uses `phys=0x27000000 size=0x9000000`).
- **CPU1, two ways:**
  - *hotplug* (development): `echo 0 > /sys/devices/system/cpu/cpu1/online`, give it back with `echo 1`. No reboot.
    `sw/g3cpu/tests/core1_check.sh` does this itself.
  - *`maxcpus=1`* (product): pick **Computer → MacG3 in the OSD**. Main sees `MacG3.txt` next to the `.rbf`,
    writes it as U-Boot environment and warm-reboots; Linux then boots on CPU0 only and core #1 stays in reset.
    `load_core` through `/dev/MiSTer_cmd` does **not** do this (no reboot, both CPUs). Undo: delete `MacG3.txt`.
- **FPGA core:** the MacG3 core, or the NeXT core. **Never the Menu core**: it zero-fills 0x24000000–0x3FFFFFFF.

## 3. Setting up a new board

1. Survey, read-only: `uname -a`, `/proc/cmdline`, `/proc/iomem`, `cat /sys/devices/system/cpu/online`,
   `lsmod`, `linux/u-boot.txt`, `_Computer/MacG3.*`, `/media/fat/macg3`. Get the kernel's exact source commit
   (the build date in `uname -v`, matched against the branch log) and a module's vermagic
   (`strings <some>.ko | grep vermagic`; xz-decompress it first on 6.x).
2. Build `g3mem.ko` on the build box (`ssh nshearman@192.168.1.65`) against the board's own `/proc/config.gz`.
   For MiSTer2:
   ```
   git clone --single-branch -b MiSTer-v6.18 --filter=blob:none \
       https://github.com/MiSTer-devel/Linux-Kernel_MiSTer ~/Development/mister/Linux-Kernel_MiSTer-6.18
   KREV=6a581bac4 KLOCALVERSION=-MiSTer \
   CROSS_COMPILE=~/toolchains/gcc-arm-10.2-2020.11-x86_64-arm-none-linux-gnueabihf/bin/arm-none-linux-gnueabihf- \
     sw/kernel/g3mem/build.sh m2_config.gz ~/Development/mister/Linux-Kernel_MiSTer-6.18 ~/Development/MacG3-kernel-6.18
   ```
   `modinfo` must print the board's vermagic. The `modpost … undefined!` warnings are expected (no
   `Module.symvers`; `insmod` resolves the symbols). Kernels from 6.3 need `vm_flags_set()` (in the driver now).
3. Build the firmware, CLI and test images from the same tree (the kernel version does not matter for these):
   ```
   sw/g3cpu/build_armhf.sh ~/w/pp testelf
   CPU=jitc_armv7 sw/g3cpu/build_armhf.sh ~/w/ppj testelf
   HOST=native sw/g3cpu/build_armhf.sh ~/w/nat testelf
   sw/g3cpu/tools/mk_guest_image.sh ~/w/nat/ppc ~/w/nat/src ~/w/img
   make -C sw/g3cpu/platform/baremetal PP=~/w/ppj/src       # out/{le,be8}/*.bin, JIT included
   make -C sw/g3cpu/tools/g3core
   ```
4. Copy to `/media/fat/macg3/core1/`: `g3mem.ko`, `g3core`, `le/`, `be8/`, `img/`, `core1_check.sh`. The ROM and
   NVRAM come from `../p3b/beige.rom` (`b8612cc3`) and `../p3b/nvram_ab_false.bin` (`ae483c19`); never commit them.
5. With the user's OK: install `_Computer/MacG3.rbf` and `_Computer/MacG3.txt` (copy from MiSTer1). Back up any
   file you replace under `/media/fat/macg3/backup/`.
6. With the user's OK, load the MacG3 core (`echo "load_core /media/fat/_Computer/MacG3.rbf" > /dev/MiSTer_cmd`), then:
   ```
   cd /media/fat/macg3/core1 && flock /media/fat/macg3/board.lock ./core1_check.sh > check.log 2>&1
   ```
   Expected: `run-tests` 11/11 for the interpreter and the JIT, LE and BE8; `test_bench` with the JIT at about
   66–69 MIPS; ROM → OF ` ok` on ttyS1 plus a `printenv` table, for the interpreter and JIT ROM firmware.

## 4. MiSTer2 results (2026-11-23, hotplug, MacG3 v3.2 core)

`core1_check.sh` (log `/media/fat/macg3/core1/check1.log`); `g3mem.ko` loads ("64 MiB at PA 0x28000000,
write-back cacheable"), `g3core` holds/releases core #1 the same way as on 5.15.

| Check | LE | BE8 |
|---|---|---|
| `fw_hello` on core #1 | SCTLR `00c5187d` | SCTLR `02c5187d` |
| `run-tests`, interpreter firmware | 11/11 | 11/11 |
| `run-tests`, JIT firmware | 11/11 | 11/11 |
| `test_bench`, JIT (1,036,179,152 instructions) | **69.27 MIPS** | **69.01 MIPS** |
| `test_bench`, interpreter | 7.66 MIPS | 7.54 MIPS |
| ROM → OF, interpreter ROM firmware (`g3cpu_fw_rom`), `--bus mister` | ` ok` after 7 s, `printenv` table | ` ok` after 7 s, `printenv` table |
| ROM → OF, JIT ROM firmware (`g3cpu_fw_jitrom`) | no ttyS1 output in 45 s; **since jit/0143: ` ok` after 4 s** | same; **since jit/0143: 4 s** |

The JIT ROM firmware's "hang" was a slowdown to ~0.5 MIPS (page-granular SMC against Open Firmware's Forth
variables), fixed by jit/0143; with it and the DBDMA snoop in `bus_bm.cc` the JIT boots Mac OS 8.6 from the SD card to
the Finder (docs/jit_real_core.md). Not yet checked on MiSTer2: the `maxcpus=1` product boot (needs Computer → MacG3
picked in the OSD).

## 5. Board gotchas

- Main_MiSTer can drift to `SCHED_FIFO` after a long uptime; with one Linux CPU, RT throttling then leaves
  50 ms/s for everything else. A fresh boot puts it back to `SCHED_OTHER`.
- Never busy-poll at real-time priority (`chrt -f 50` knocked MiSTer2 off the network until a power cycle).
- Loading cores, rebooting and boot-config changes need the user's OK.

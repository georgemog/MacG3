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

## 4a. MiSTer2: 9.2.2 kit and Mac OS X 10.1 (2026-11-24)

**Kit.** MiSTer2 now carries MiSTer1's 9.2.2 kit under the same paths (`/media/fat/macg3/p922/…`, `p1/beige.rom`),
md5-identical after the copy; nothing was overwritten (the directories did not exist):

| File | md5 | MiSTer2 |
|---|---|---|
| `p922/run922f.sh` | `a2481e17` | copied |
| `p922/bs/jitrom_kit.bin` (J5 boot-speed firmware) | `7bbbe5b0` | copied |
| `p922/bs/lowmem` | `dd8f6fc6` | copied (same as `p3d/bs86/lowmem`) |
| `p922/macg3_922fix.mgl` | `c81e1180` | copied (points at MiSTer1's `macos922.img`; not on MiSTer2) |
| `p922/MacG3_cudafix.rbf` | `a3ab2e9a` | copied (= `_Computer/MacG3.rbf`, already identical on both) |
| `p922/g3core` | `0c541bbf` | copied (MiSTer2's `core1/g3core` `f35ddac8` kept) |
| `p922/nvram_ab_false.bin` | `ae483c19` | copied (= `p3b/nvram_ab_false.bin`, already there) |
| `p1/beige.rom` | `b8612cc3` | copied (= `p3b/beige.rom`, already there) |
| `p922/memdump` | `54728660` | copied (static ARM binary) |
| `p3b/g3mem.ko` | `81db5323` (5.15.1) | **not copied**: MiSTer2 runs 6.18.38, uses its own `core1/g3mem.ko` (`8e63a7d7`) |

**Image.** `sw/disks/MacOSPuma.img` is **QCOW2** (v3, 10 GiB virtual, 1.03 GiB on disk), not raw: converted with
`qemu-img convert -O raw` first. Raw md5 `c194cb91cac857d26d8fd4d0318384c7`, on MiSTer2 as
`/media/usb0/games/MacG3/MacOSPuma.img` + `.pristine` (both verified). Contents (read-only mount): APM with one
`Apple_HFS` "Untitled" (blocks 64…, HFS wrapper `BD` with embedded `H+`), Mac OS X **10.1 build 5G64** (files dated
2022: installed under an emulator), no driver partitions, BootX in CoreServices (CHRP-BOOT, type `tbxi`), kexts
AppleHeathrow, HeathrowATA, AppleMesh, ATIRagePro present. The partition's APM entry carries **Old World boot code**:
lgBootStart 0x20E0, bootSize 0xB4000, bootAddr 0x01C00000, bootEntry 0x01C00510, processor `powerpc`; the region is a
raw Mach-O BootX (`feedface`, `mflr r0` at +0x510). Copying 10 GiB over ssh ran at ~8 MB/s (exFAT USB mounted
`sync`), a local `cp` to `.pristine` took 25 min, so `run_puma.sh` restores from `.pristine` only without `KEEPIMG=1`.

**Run kit** `/media/fat/macg3/puma/` (repo `sw/g3cpu/tests/run_puma.sh`, `of.sh`, `ofq.sh`): MGL `macg3_puma.mgl`
(SCSI ID 0) or `macg3_puma_ata.mgl` (`index="1"` = IDE0), same firmware/ROM/NVRAM/RAM as `run922f.sh`, MiSTer2's
`g3mem.ko`; at OF `ok` it types `boot scsi-int/sd@0:2 -v` instead of `bye`. `of.sh "line"` types at the OF prompt;
`ofq.sh WAIT "line"…` types and prints the console reply.

**How far it gets: Open Firmware cannot read the disk, so BootX never loads.**
- OF 2.0f1 `ok` in 6 s; `devalias`: `scsi-int` = `/pci/mac-io/mesh` (children `sd@0,0`, `st@0,0`), `ide0` =
  `/pci/mac-io/ide@20000` (child `disk@0,0`); `boot-device /AAPL,ROM`, `auto-boot? false`, console `ttya`; there is no
  `boot-args` variable in 2.0f1.
- MESH (`scsi-int/sd@0:0` or `:2`, via `open-dev` or `boot`): OF never returns; the CPU sits in OF (pc 0x409B44, DEC
  reloads), disk DMA counter flat, hps_io requests 0, nothing at guest 0x01C00000 after minutes; OF's input buffer in RAM
  holds the command, so it was received. 300 s product run (`run6.out`): same.
- IDE0 (drive present per `g3disk --status`, 20,971,520 sectors): `open-dev` of `ide0/disk@0`, `@0,0`, `:0`, `:2`
  returns 0 at once, with **no** ATA register access (ATA_CNT stays 2 from POST); the `disk` node has only a `name`
  property, i.e. OF's POST probe did not find the drive.
- HDMI during the hang: **black** (user, 2026-11-24). OF's console is `ttya`, so it never draws; a VRAM dump
  (PA 0x3C000000, 640x480x8) still held a grey desktop + "?" from an earlier boot, i.e. stale: VRAM is not cleared by
  core reloads, so don't read the screen state from a dump without knowing who drew last. The Toolbox never ran.
- Mac OS 9 boots from the same MESH path because the Toolbox's own SCSI driver does the I/O (OF's MESH and ATA
  packages had never been exercised on the RTL before).
- The device ring (`--cfg 0xa0=1`) stayed empty with this g3core/firmware pair (not even POST PIC/VIA traffic), so it
  gave no MESH trace; not chased further.

Next steps: (1) Verilator: ROM → OF `ok` with a SCSI disk on MESH and an ATA disk on IDE0, then type
`" scsi-int/sd@0:0" open-dev .` and `" ide0/disk@0:0" open-dev .`; diff the MMIO trace against DingusPPC (whose g3beige OF
opens disks) to find which MESH status/interrupt OF waits for and why the POST ATA probe gives up after 2 accesses.
(2) After OF can read the disk: `boot scsi-int/sd@0:2 -v` should load BootX at 0x01C00000; Apple's OS X installer
also writes OF 2.0f1 `nvramrc` patches that this QEMU-installed image will not have, which may be needed next.

## 5a. Shut Down / Restart (2026-11-24: was "error type 10"; fixed, seam v3.5)

On MiSTer1 (core `MacG3_rp2d2`, fw `bs/jitrom_romwr.bin`, 9.2.2) the user chose Shut Down at the Finder. Mac OS
showed "It is now safe to switch off your computer", then a bomb box: "Sorry, a system error occurred. error type 10"
with a Restart button (photo `docs/phase5a/board-shutdown-error10.webp`). Low memory afterwards: `DSErrCode` = 10;
core #1 still RUNNING, guest pc 0x680A51C0, ticks advancing.

Cause (from the RTL): `rtl/cuda_via.v` takes Cuda `POWER_DOWN` (0x0A) and `RESTART_SYSTEM` (0x11) and does nothing
("no reply, sim keeps running"). On a real Beige G3, Cuda cuts the power at that point, so the CPU never runs the
code after the "safe to switch off" screen. Here the CPU carries on and hits a 68k F-line (1111) trap (error 10
= `dsLineFErr`, an unimplemented F-line instruction). Restart has the same gap.

Fix (branch `claude/jovial-turing-646636`):

- Real Cuda: no reply packet to either command; power is cut / the board reset straight away (DingusPPC, read only,
  also builds no reply and ends or re-creates the machine at once). `cuda_via.v` still sends no reply, but now latches
  `pwr_off` / `pwr_restart` (sticky until the chipset reset).
- Seam v3.5 (`0x00030005`): POWER register 0x78 (bit0 power-down, bit1 restart), mirrored in STATUS bits 3/4
  (docs/phase3.md seam table).
- `g3core power` prints `none|power-down|restart` (exit 0/10/11). `g3core powerwatch [SEC]` polls every 100 ms
  (usleep, no busy loop): power-down → stop core #1 and hold the chipset in reset (CTRL bit0: Rage Pro CRTC off, so
  HDMI goes blank; audio and disks idle), exit 10; restart → stop core #1, exit 11. A restart is then a plain re-run of
  the same `g3core run` command: the firmware pulses the chipset reset at start-up (`bus_bm.cc`), which also clears
  POWER, and the ROM boots again.
- Run script `sw/g3cpu/tests/run922_power.sh` (kit `/media/fat/macg3/p922`): boots as run922m.sh, then loops on
  `g3core powerwatch 30` (progress line every 30 s); on restart it re-runs the guest and types `bye` at the OF
  prompt again (up to `MAXBOOTS`), on power-down it logs and ends with the board idle.
- Verilator sim: on either command `sim_top` stops the run (NVRAM/PRAM saved) and the process exits with
  `SIM_EXIT_POWER_OFF` (0) or `SIM_EXIT_RESTART` (3). A restart in place would need a PearPC CPU reset, so the
  caller re-runs the sim instead (exit code 3 = "boot again").
- Tests: tb_blocks sends both commands (no reply, latched, sticky, cleared by the chipset reset, Cuda answers after
  it; fails with the latch removed); tb_blk checks POWER / STATUS and that seam writes do not clear it.
- Fit (box `~/Development/MacG3-power`, main RTL + this change): 23,920 ALMs (57 %), timing met (worst setup
  +0.403 ns hdmi, clk_sys +1.000 ns; hold +0.189 ns), rbf md5 c8b5bbef = MiSTer1 `p922/MacG3_power.rbf`
  (`macg3_power.mgl`), CLI `p922/g3core.power`.
- Board (MiSTer1, 2026-11-25, `run922_power.sh` with `G3CORE=./g3core.power`): Special > Restart at the Finder →
  `guest Restart: Cuda RESTART_SYSTEM` → boot 2 → Finder again (~4–5 min); a second Restart → boot 3 → Finder.
  Special > Shut Down → `guest Shut Down: Cuda POWER_DOWN, board idle`: core #1 STOPPED, CTRL = 1 (chipset in
  reset), no bomb box; HDMI has no picture (Main_MiSTer cannot even take a screenshot: no video input).
- Automated: `sw/g3cpu/tests/macg3_mouse.py` (runs on the Mac) moves the pointer with `g3core adb mouse` and finds it
  in Main_MiSTer screenshots (`echo screenshot > /dev/MiSTer_cmd`, 640×480 PNG) by matching the learnt pointer
  bitmap (`macg3_cursor.json`, from `calibrate`), so Mac OS mouse acceleration does not matter. Menus by
  press-drag-release (a click-opened sticky menu closed again during the slow closed-loop move). `powertest` does
  Restart → reboot → Finder → Shut Down → blank check; right after the Finder appears the menu bar ignores presses
  for a minute or two (start-up items), so `menu_pick` retries for up to 3 min.
  Run 2026-11-25 00:25–00:33 (pass, exit 0): Restart → reboot after 25 s → Finder back 242 s after Restart → Shut Down
  → POWER_DOWN after 20 s, no screenshot possible (no video), core #1 STOPPED. Screenshots
  `docs/phase5a/powertest_{1_restart_item,3_finder_again,4_shutdown_item}.png`, `board-power-finder.png`.
  Usage: on the board `cd /media/fat/macg3/p922 && G3CORE=./g3core.power flock /media/fat/macg3/board.lock sh
  run922_power.sh` (background), then on the Mac `macg3_mouse.py finder && macg3_mouse.py powertest`.
- PRAM / RTC (2026-11-25, seam v3.6): before, the chipset reset also cleared Cuda PRAM and the RTC, so after a
  Restart the clock went back to 2002-12-05 + uptime. Now `cuda_via.v` leaves both out of its reset (battery-backed, as
  a real Cuda): only FPGA configuration (core load) clears them. The seam PRAM window (0x7C / 0x80) wires the Cuda
  backdoor to the HPS: `g3core pram save|load FILE` (260 bytes, sim format), `g3core rtc set` (Linux local time; Mac OS
  keeps local time in the RTC). tb_blocks: PRAM + RTC kept over the chipset reset (fails with the old reset); tb_blk:
  window read/write/auto-increment.
- Mac OS settings are NOT in Cuda PRAM on this machine: Cuda PRAM stayed all zero through OF and a 9.2.2 boot to the
  Finder (board dump and sim `pram.bin`). The Beige G3 keeps xPRAM in the 8 KB Heathrow NVRAM (`rtl/nvram.v`, block
  RAM, never reset); after one boot 126 bytes differed from `nvram_ab_false.bin` (around offset 0x1300). It was lost
  on every boot because `g3core run --nvram nvram_ab_false.bin` rewrites it. `g3core nvram save FILE` (new) reads the
  8 KB through the H2F window (core #1 stopped; takes the chipset out of reset). `run922_power.sh` boots from
  `nvram.bin` when it exists and saves it on every Shut Down / Restart, plus `pram.bin` (Cuda PRAM + RTC, also every
  30 s via the seam) and sets the clock from Linux at start. Limitation: NVRAM is saved only at Shut Down / Restart
  (reading it over H2F while core #1 runs is avoided), so changes since then are lost if the board is reset or the
  core reloaded instead.
- Board (MiSTer1, 2026-11-25, `MacG3_pram.rbf` md5 8986ba53, fit 25,130 ALMs (60 %, +1,210: the backdoor read mux
  was pruned before), timing met (setup +0.345 ns hdmi, clk_sys +1.042 ns; hold +0.246 ns)): `powertest` PASS — Cuda
  PRAM + RTC unchanged over the Restart (RTC kept counting), NVRAM saved at the Restart and boot 2 came up from
  `nvram.bin`, Shut Down → idle. Then a core reload (`macg3_power`→`macg3_pram.mgl` again): `pram.bin` loaded, clock
  set, boot 1 from `nvram.bin` → Finder with the right local time (`docs/phase5a/pram_reload_finder.png`); NVRAM after
  that session differs from the one saved before the reload by 12 bytes (from `nvram_ab_false.bin` by 138).
  Boot from the saved NVRAM took ~7 min to the Finder vs ~4–5 min from `nvram_ab_false.bin` (not investigated).

## 5. Board gotchas

- Main_MiSTer can drift to `SCHED_FIFO` after a long uptime; with one Linux CPU, RT throttling then leaves
  50 ms/s for everything else. A fresh boot puts it back to `SCHED_OTHER`.
- Never busy-poll at real-time priority (`chrt -f 50` knocked MiSTer2 off the network until a power cycle).
- Loading cores, rebooting and boot-config changes need the user's OK.

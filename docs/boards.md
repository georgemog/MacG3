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
| `_Computer/MacG3.rbf` | core **`0704cd22`** (main b250616 = RTL e2a6101, fitter seed 6: ATAPI CD-ROM on IDE1 `rtl/atapi_cd.v`, seam v3.11 CFG, OSD "CD-ROM bus"; `docs/cdrom_boot.md`; installed 2026-12-09 08:33, also `macg3/main/MacG3_e2a6101.rbf`, kit MGLs name it; previous `3245a5f7` in `macg3/backup/atkit_20261209/`); before: core `3245a5f7` (main 64f2de5 = RTL f121336: CD-ROM boot support, seam v3.10 OSD register, OSD "Boot from" + "RAM", CD eject/media change, DIMM SPD = RAM size; `docs/cdrom_boot.md`; installed 2026-12-08 12:41, also `macg3/main/MacG3_f121336.rbf`, kit MGLs name it; previous `b8db5f20` in `macg3/backup/cdkit_20261208/`); before: core `b8db5f20` (main ff4d211 = RTL add5ee0: hires video, OSD monitor sense with default 13" RGB 640x480, pixel clock from the Rage Pro PLL, full-rate scanout FIFO, DBDMA pick timing fix; seam v3.9; `docs/hires.md`; installed 2026-12-07 16:37, also `macg3/main/MacG3_add5ee0.rbf`, kit MGLs name it); previous `a122f61c` (Rage Pro cursor top-edge fix c833ec0) in `macg3/backup/MacG3_a122f61c.rbf`, before that `48501ecf`, `5da5003c`, `8e190970`, `8b78b09d`, `4a24ac6a` | same core `0704cd22` (installed 2026-12-09 08:33, same script); previous `3245a5f7` in `macg3/backup/atkit_20261209/` |
| Kit `macg3/main/run_main.sh` | **`38a0e53f`** (2026-12-09 evening: `OS=osx` runs `g3core --pvr 0x00080202` (750, no AltiVec), `PVR=` env, `PVR=` empty keeps the 7400; docs/osx_boot_timing.md; previous in `macg3/backup/pvkit_20261209/run_main.sh`). Before: `6b16019b` (2026-12-09: `CDBUS=scsi|ide1` (seam CFG), `OS=osx BOOT=cd CDBUS=ide1 CD=<iso>` boots BootX from the ATAPI CD, ATAPI startup record; previous in `macg3/backup/atkit_20261209/run_main.sh`). Before: `61917ba5` (2026-12-08: `CD=`/`BOOT=`, OSD boot device + RAM, xPRAM startup device with `main/xpram_beige.bin` `a985cde7`, per-unit g3disk summary, `FINDEREND`, `NVF=`; docs/cdrom_boot.md; previous in `macg3/backup/cdkit_20261208/run_main.sh`). Before: **`e9582234`** (2026-12-04: `MMIDLE=20` default, Main_MiSTer under `main/mmidle.so` `b0547a75`, docs/main_mister.md); previous `d34c658e` (2026-12-03, `DISK=ddr` default) in `macg3/backup/mmidle_20261204/run_main.sh`. Before: `036f1285` (2026-12-02 09:07: `NET=1` default = guest Ethernet on the LAN through `macg3_net`, `NET=0` = no cable, a daemon that cannot start = no cable + log line; `IMGOVR`; branch claude/bmac-install 3d78f98); previous `309d59d7` in `macg3/backup/run_main_309d59d7.sh`. Before: `309d59d7` (lsfix 2026-12-01: RUNNING after stop -> heartbeat 2 s + MPUMODRST check; frozen + held in reset = stale, boot; frozen not in reset = "core #1 jammed", exit 2; jit_j5.md §18); previous `a3acdd70` in `macg3/backup/run_main_a3acdd70.sh`, before that `4bf8db3a`, `5f053ef2`, `1c9bec42` | same `e9582234` + `mmidle.so` (2026-12-04); previous `backup/mmidle_20261204/run_main.sh` (`d34c658e`), before `036f1285` (09:35) |
| Kit `macg3/main/macg3_net` | `20cf317d` (static armhf, `sw/g3cpu/tools/macg3_net`; guest MAC 02:47:33:ce:fa:25 = 02:47:33 + eth0's last 3 bytes; guest lease 192.168.1.152) | same `20cf317d` (09:35; guest MAC 02:47:33:2b:47:6c, OS X lease 192.168.1.5) |
| Standard kit | `macg3/main` (§1a), 9.2.2; MGL core `MacG3_eae4966` (5da5003c, SWIM3 + BMac) since 2026-12-02 09:07 (old MGLs in `backup/mgl_fd5a86eff/`) | `macg3/main` (§1a), 8.6 + Mac OS X 10.1; same MGL core `MacG3_eae4966` (09:35) |
| bmac-net test files (kept, user 2026-12-02) | `macg3/net/` (MacG3_net2-4 rbfs, test MGLs, macg3_net, run_main copies, run logs) | `macg3/net/` (same + `macg3_net_osxn.mgl`), `/media/usb0/games/MacG3/MacOSPuma2_net.img` (4 GB: the old pristine + the DHCP service, superseded by the patched shared image) |
| `MacOSPuma2.img` / `.pristine` | | **`6cf42b8a`** / **`7ca459ff`** since 2026-12-02 (was `e044815f` / `2730464b`): Built-in Ethernet DHCP service added to `/private/var/db/SystemConfiguration/preferences.xml` (user OK), in place (1600 B in the file's one allocation block at image offset `0x57cff000` + catalog logicalSize 902 → 1600 at `0xc62a9fe`); originals in `macg3/backup/preferences.xml.MacOSPuma2.img*.24823836…`; `fsck_hfs -n` on both: only the two findings the unpatched image already had (extended-attribute count, volume header minor repair: a 10.1 volume under a modern fsck) |
| `macos922.img` / `macos86_scsi.img`: Speedometer 4.02 (2026-12-10) | `macos922.img` `80f0927c` → Speedometer copied in the guest (Finder, from the HFS floppy `usb0/games/MacG3/speedo/speedo402.img`) into `Applications (Mac OS 9):Speedometer 4.02`; backup `macos922.img.pre_speedometer` (`80f0927c`, md5-checked: the first copy had a one-bit error, redone); `.pristine` unchanged | `macos86_scsi.img` `ebdb58ac` → `b18d61e5` (hfsutils on a Mac copy, changed sectors written back) → `Applications:Speedometer 4.02`; backup `macos86_scsi.img.pre_speedometer` (`ebdb58ac`); `.pristine` unchanged. Both: `RESTORE=1` removes it again; undo = `cp <img>.pre_speedometer <img>` with the guest stopped, under the lock. docs/speedometer.md |
| Kit firmware `macg3/main/jitrom.bin` | **`0796417e`** (2026-12-26: nv1 = f6 + jit/0291, AltiVec opcodes raise a program exception without AltiVec (PVR 750), merge 6624f89; lock-step `main/jitromls_nv1.bin` `73305af2` 100 M clean on 9.2.2 and 8.6, `jr/boot_lockstep.sh` default unchanged (f6); previous f6 in `backup/fukit_20261226/jitrom.bin`; install `sw/g3cpu/tests/fukit/fukit_install.sh`). Before: **`895b2ae2`** (2026-12-15: f6 = x1 + jit/0280-0284, FP: `lfs`/`stfs` in-line, ±0 FP results in-line, `lsw` word copies (+ prof-only FP slow-path counters), JIT round 17, main bd05831, jit_j5.md §38; Speedometer FPU average +55-57 %, boots flat, OS X within range; lock-step `main/jitromls_f6.bin` `311a857f`, `main/jr/boot_lockstep.sh` default f6 (old `main/jr/boot_lockstep_x1.sh`); previous x1 `6586c653` in `main/jitrom_6586c653.bin`; install `sw/g3cpu/tests/f6kit/f6_install.sh`). Before: **`6586c653`** (2026-12-12: x1 = i7 + jit/0258-0259, traces across `b`/`bl` in real-mode and IBAT-mapped code (+ prof-only bound counters), JIT round 14, main d5c089b, jit_j5.md §35; 9.2.2 −5.3 %, 8.6 −4.1 %; lock-step `main/jitromls_x1.bin` `be1d710b`; previous i7 `fc867422` in `main/jitrom_fc867422.bin`, `main/jr/boot_lockstep_i7.sh`; MiSTer2 `main/jr/smc/test/test_smc.elf` = trace cases 7-9 (`2b22cf4a`, old in `test_smc_pre14.elf`); install `sw/g3cpu/tests/x1kit/x1_install.sh`, smokes 922 Finder 97 s, 86 42 s, OS X Shut Down 31 s, all clean). Before: **`fc867422`** (2026-12-11: i7 = v7 + jit/0256, op-specialised interpret-first loop (no decode table, soft-TLB words at any in-page alignment, `tag_x` code-page stores), JIT round 13, main f43ea54, jit_j5.md §34; 9.2.2 −1.25 %, 8.6 −2.1 %; lock-step `main/jitromls_i7.bin` `6686803d`; previous v7 `b020ecd6` in `main/jitrom_b020ecd6.bin`, `main/jr/boot_lockstep_v7.sh`; install `sw/g3cpu/tests/i7kit/i7_install.sh`). Before: **`b020ecd6`** (2026-12-10: v7 = m3 + jit/0242-0252, OS X interpreted ops, FP I/O slow path, SPRs, lswx/stswx, vector loads/stores, tlbie class check + slot masks, AltiVec in NEON (two batches), main e6971fb, jit_j5.md §32; lock-step `main/jitromls_v7.bin` `b265bfd1`; previous m3 `103f71ab` in `main/jitrom_103f71ab.bin`). Before: **`103f71ab`** (2026-12-07: m3 = j5 + jit/0238-0239, JIT register map: GPR cache jit/0151 off, guest CR/XER/r29/r24/r4 in host registers across blocks, main b0871a2, jit_j5.md §31; lock-step `main/jitromls_m3.bin` `b0929ead`; previous j5 `343e0c41` in `main/jitrom_343e0c41.bin`). Before: **`343e0c41`** (2026-12-06: j5 = i3 + jit/0234-0236, page-table walk off gMemory + BAT segment reject, JIT speed round 10, main eb34ba1, jit_j5.md §29; lock-step `main/jitromls_j5.bin` `3afd8313`; previous i3 `d345895f` in `main/jitrom_d345895f.bin`). Before: **`d345895f`** (2026-12-06: i3 = h8 + jit/0231-0233, 4 KB translation cache fragments, JIT speed round 9, main b896eb8, jit_j5.md §28; lock-step `main/jitromls_i3.bin` `61da71a9`; previous h8 `b2d8dba4` in `main/jitrom_b2d8dba4.bin`). Before: **`b2d8dba4`** (2026-12-06: h8 = g3 + jit/0230, JIT speed round 8, main b0a851f, jit_j5.md §27; lock-step `main/jitromls_h8.bin` `96a26dc3`; previous g3 `2c6f85ff` in `main/jitrom_2c6f85ff.bin`). Before: **`2c6f85ff`** (2026-12-05: g3 = e3 + jit/0227-0229, JIT speed round 7, main 82cdb4b, jit_j5.md §26; lock-step `main/jitromls_g3.bin` `fb40f96b`; previous e3 `658bad01` in `main/jitrom_658bad01.bin`). Before: **`658bad01`** (2026-12-05: e3 = c1 + jit/0224-0226, JIT speed round 6, main f4a3d2a, jit_j5.md §25; lock-step `main/jitromls_e3.bin` `adf2d9eb`; previous c1 `e8a6a9fc` in `main/jitrom_e8a6a9fc.bin`). Before: **`e8a6a9fc`** (2026-12-05: c1 = b3 + jit/0219-0223, JIT speed round 5, main e6d8faa, jit_j5.md §24; lock-step `main/jitromls_c1.bin` `7957c15a`; previous b3 `9ccb9028` in `main/jitrom_9ccb9028.bin`). Before: **`9ccb9028`** (b3 = a8 + jit/0216-0218, JIT speed round 4, main 10cd5ce, jit_j5.md §23; lock-step `main/jitromls_b3.bin` `9566c5d1`; previous a8 `54ea3df3` in `main/jitrom_54ea3df3.bin`). Before that: **`54ea3df3`** (a8 = c4 + jit/0210-0215, JIT speed round 3, main 39170fe, jit_j5.md §22; lock-step `main/jitromls_a8.bin` `d29b8473`; previous `fda60a55` in `main/jitrom_fda60a55.bin`). Before that: `fda60a55` (2026-12-04: c4 = jit/0199 tlbie drops the TLB congruence class, main 94658a6, jit_j5.md §21; lock-step `main/jitromls_c4.bin` `4bd8e53e`; previous `885d553e` = JIT round 2 in `main/jitrom_885d553e.bin`; same on both boards). Before: `2aac6100` (tc2 = id1 + jit/0176-0177: 32 MB TC + context reset, OS X Dock -90 s, 8.6/9.2.2 unchanged; jit_j5.md §17; main a7ed075, `main/jr/inst_tc2ls/fw_install_tc2ls.sh`; lock-step `main/jitromls_tc2ls.bin` `112d8cef` = tc2 + jit/0178, parks on stop, §18); previous `87572361` in `macg3/backup/jitrom_87572361.bin`, before that `e27ef4e0`, `c60f9084`, `c120a8c7`, `e509014c`, `b4c8e730`, `59cedabd`, `025bf5f6`, `43e2112c`, `91f6db19`, `a45f4354` | same (installed 2026-12-01 21:18; MiSTer1 20:49) |
| Kit `macg3/main/g3core` + `main/jr/boot_lockstep.sh` | `g3core` **`281046e8`** (2026-12-09, main b250616: `seam` decodes CFG and the OSD CD-ROM bus; previous `backup/atkit_20261209/g3core`); before: `g3core` `e69243f5` (2026-12-08, main 64f2de5: `seam` decodes the OSD register; previous `backup/cdkit_20261208/g3core`); before: `g3core` `14ae8b1b` (stop writes STOPPED after a forced reset; main 73ae6fc, jit_j5.md §18) and `boot_lockstep.sh` `1759f3d8` (stale-state check like run_main 309d59d7; default fw `jitromls_tc2ls.bin`, default KIT main); installed 2026-12-02 04:07 via `main/jr/g3fix/inst_g3fix.sh`; previous `backup/g3core_398b6335`, `backup/boot_lockstep_<md5>.sh`; `g3mem.ko` unchanged | same (04:07) |
| Other core #1 kits | `macg3/p922`, `p1b`, `p3b`, `j3`, … | `macg3/core1` (§3), `puma`, `p3d`, `p922` |

## 1a. Standard install: core + firmware from main 5da8355 (2026-11-25)

One core and one firmware, both from main `5da8355`, on both boards.

- **Firmware**: full patch series on pristine PearPC `2e27a1f` (77 patches, **zero offset/fuzz** after refreshing the hunk
  headers of jit/0114 and jit/0140), `check_series.sh last` 11/11 + bcl/div/smc, J1-U 364 cases, FPU 60000/0, armhf
  generic + jitc_armv7 link (79 JIT warnings). `CPU=jitc_armv7 build_armhf.sh <dir> rom` + `make -C
  sw/g3cpu/platform/baremetal PP=<dir>/src`: `out/be8/g3cpu_fw_jitrom.bin` = kit `jitrom.bin` **`a45f4354`** (ROM-window
  write drop in `bus_bm.cc`, jit/0157). `g3core` from main = **`398b6335`**, byte-identical to MiSTer1's
  `p922/g3core.power` (powerwatch, pram, nvram save, rtc). Box tree `~/Development/MacG3-main`.
- **Core**: Quartus 17.0, box `~/Development/MacG3-main/fpga`: **26,056 ALMs (62 %)**, timing met (Slow 1100 mV 100 °C):
  setup clk_sys +1.038 ns, HDMI +0.114 ns, h2f_user0 +3.785 ns; hold ≥ +0.247 ns; recovery ≥ +4.188, removal ≥ +1.029.
  rbf **`83b86f07`** (seam v3.6), installed as `_Computer/MacG3.rbf` on both boards and as `macg3/main/MacG3_5da8355.rbf`
  (MGLs name this copy, so Main_MiSTer reprograms the FPGA when another core is loaded).
- **Kit `/media/fat/macg3/main/`** (repo `sw/g3cpu/tests/run_main.sh`): `MacG3_5da8355.rbf`, `jitrom.bin`, `g3core`,
  `g3mem.ko` (this board's own: MiSTer1 `81db5323` 5.15, MiSTer2 `8e63a7d7` 6.18), `nvram_ab_false.bin`, `lowmem`,
  `crsrmem`, `vblwatch`, `memdump`, `of.sh`, `wake_shot.sh`; ROM from `../p1/beige.rom`. MiSTer1: `macg3_main_922.mgl`
  (`macos922.img`, SCSI 0). MiSTer2: `macg3_main_86.mgl` (`macos86_scsi.img`, SCSI 0), `macg3_main_osx.mgl`
  (`MacOSPuma2.img`, IDE0) + `nvram_osx.bin` (`dba56f03`). Run:
  `cd /media/fat/macg3/main && OS=922|86|osx flock /media/fat/macg3/board.lock sh run_main.sh` (OS 8/9: `bye` at OF `ok`;
  osx: `0 bootr`, `BARGS=-v` for verbose). Shut Down / Restart handled (powerwatch); PRAM/RTC in `pram.bin`; xPRAM saved
  to `nvram_$OS.bin` (not for osx); `RESTORE=1` copies the image back from `.pristine`; `progress.txt` logs
  `FINDER at Ns` (OS 8/9, from low memory). `macg3_mouse.py [--host root@mister2] powertest` works against it (kit
  `macg3/main` and `./g3core` are its defaults since 2026-12-01; 9.2.2 and 8.6 Special menu layouts; an 8.6 run
  leaves `nvram_86.bin`, move it away afterwards).
- **MiSTer1 9.2.2 image restore (2026-11-30):** a swim3 floppy test left a partial Finder "copy volume to Desktop" in
  `/media/usb0/games/MacG3/macos922.img`; restored from the Mac copy `sw/disks/macos922.img` (2026-11-20, md5
  **`87fe468e2681bd9af864775ef5e71038`**, gzip stream over ssh at 7.9 MB/s). Next to it: `macos922.img.pristine`
  (same md5, verified on the board), `macos922.img.damaged-20261130` (the partial copy, delete when no longer wanted).
  The Mac copy was not cleanly shut down, so a boot from the image or `.pristine` shows a Disk First Aid alert once;
  that is expected. Scripts doing risky 9.2.2 tests: `RESTORE=1` (copy back from `.pristine`) first. Do not refresh
  `.pristine` without the user's OK.
- **MiSTer1 9.2.2** (2026-11-25): Finder 174 s (first boot) / 357 s (after the hang below, disk check) / 327 s after a
  Restart; window drag OK (`rp2d/wdrag.sh` 3 reps + one with a screenshot at the drop, no H2F timeouts); `powertest`:
  Restart → reboot after 25 s, PRAM + RTC kept, boot 2 from `nvram_922.bin`, Finder 389 s after Restart; Shut Down: pointer
  "lost" over the menu bar again, finished by hand (`special shutdown`, menu ignored presses ~1–2 min) → POWER_DOWN,
  NVRAM saved, core #1 STOPPED, screen blank.
- **Hang after ~34 min idle at the 9.2.2 Finder** (first run): screen black, MMIO counter and guest Ticks frozen, CPU
  still executing, mouse wiggle does nothing. Guest pc `001AEC48`, MSR `00001040` (real mode, EE off): Mac OS's
  Energy Saver sleep path (`mtmsr` with POW at `0x1ADDF0`) flushes the caches the G4 way, because `g3core` runs the CPU as
  a 7400 (default `--pvr 0x000c0201`): `dssall`, MSSCR0 DL1HWF (passes), then sets **L2CR L2HWF (0x800)** and loops
  until it clears. PearPC's L2CR write clears only L2IP (`cpu_jitc_armv7/ppc_alu.cc` case 25, `cpu_generic/ppc_opc.cc`
  `ppc_750_l2cr_write`), so L2HWF never clears. Pre-existing (not new in this build). Saved: MiSTer1
  `macg3/main/hang1/` (16 MB RAM dump, logs).
  **Fix (2026-11-27, branch `claude/l2hwf-fix-3d6dbd`): `phase2/0029` (generic) + `jit/0158` (JIT)** clear
  `L2CR_L2HWF` (`1 << 11`) on every L2CR write, like L2IP: no L2 is modelled, so the hardware flush completes at once;
  the bit is reserved on the 750. MSSCR0 (spr 1014) is not affected: both cores read it as 0, so the DL1HWF poll
  already ends (a write only logs "unknown mtspr"); HID0 ICFI/DCFI/BHTCLR already self-clear; no other 7400
  self-clearing bit is polled. Regression check: `mk_synth_rom.py` sets L2HWF and polls it (`+30`): old generic build
  times out at the poll (`+14` onwards MISSING, FAIL), new PASS; the same with the armhf `jitc_armv7` rom build
  run as a Linux process on MiSTer1 (null backend, under `board.lock`): old FAIL, new PASS. Series 79 patches, zero offset/fuzz; `check_series.sh last`
  11/11 + bcl/div/smc, J1-U 364, FPU 60000/0, armhf generic + JIT link (79 JIT warnings). Firmware (same recipe as
  `a45f4354`): BE8 `g3cpu_fw_jitrom.bin` **`91f6db19`** (LE `d3564914`), box `~/Development/MacG3-l2hwf`, on MiSTer1
  as `macg3/main/jitrom_l2hwf.bin` (kit `jitrom.bin` unchanged).
  **Board proof (MiSTer1, 2026-11-27):** `OS=922 FW=jitrom_l2hwf.bin SECS=3600 run_main.sh`, standard core: Finder
  at 486 s, then left idle **51 min** with no hang: MMIO counter kept rising, guest Ticks advancing at 60/s
  (`crsrmem`). From ~38 min idle the screen is black and the firmware heartbeat rises ~3x faster (Energy Saver sleep,
  which before the fix never got past the L2HWF poll). `wake_shot.sh` (raw seam mouse writes) did not wake it (cursor
  stayed put); `g3core adb tap 0x38` + `g3core adb mouse 30 30` did: Finder back with the right clock
  (`docs/phase5a/board-922-idle-wake.png`). `DMA_ERR` 9 by then (`DMA_ERR_PA f3014050`, seen from ~4 min into the boot);
  not looked into.
- **`DMA_ERR` 9 on 9.2.2 = the standard core `83b86f07` only** (2026-11-28, branch `claude/dbdma-hregs-3f76a0`):
  Mac OS 9.2.2's sound-out DBDMA program (ch 8) reads AWACS `FRAME_COUNT` with a key-6 `LOAD_QUAD` from `F3014050` at
  each start. `83b86f07` predates osx-fixes `8a9ce29`, so its DBDMA sent that read to the ACP (`FFFFFFFF`, `DMA_ERR`).
  Main since `8a9ce29` serves every DBDMA access inside the Heathrow window from the register bus (the osx1 core already
  had `DMA_ERR` 0), but `awacs.v` had no `+0x50` (read 0). Core **`MacG3_hregs.rbf` `8b78b09d`** = main RTL + AWACS
  `FRAME_COUNT` (`docs/phase2.md` §11): 26,233 ALMs (63 %), setup clk_sys +0.740 ns, HDMI +0.604 ns, h2f_user0
  +3.023 ns; hold ≥ +0.241 ns; recovery ≥ +3.863 ns (box `~/Development/MacG3-hregs`). MiSTer1
  (`macg3/main/macg3_hregs_922.mgl`, `OS=922 MGL=macg3_hregs_922.mgl SECS=900 run_main.sh`, kit fw `jitrom.bin`):
  **Finder 374 s, `DMA_ERR` 0 through 927 s** (the standard core in another session's run the same morning: 9 by 685 s);
  `docs/phase5a/board-922-hregs-finder.png`. MiSTer2 Mac OS X 10.1 with the same rbf (`puma/macg3_puma2_hregs.mgl`,
  `KEEPIMG=1 SECS=1200 SHOT=120 run_osx.sh hregs`, fw `jitrom_0157`): verbose boot with **no `Timeout: T/L` lines**
  (AppleMesh's DBDMA register path unchanged), `DMA_ERR` 0, Finder + Dock by 1,205 s (image as left by earlier runs:
  fsck repaired a leaf record count first; `docs/phase5a/board-osx101-hregs-finder.png`). Not installed as the
  standard core.
- **MiSTer2 8.6** (2026-11-26, `OS=86 RESTORE=1`): OF `ok` 6 s, `bye` 17 s, **Finder 73 s** after `g3core run`
  (screenshot: Mac OS 8.6 desktop, clock right). Earlier (2026-11-25) MiSTer2's `board.lock` was held by an orphan
  `cat /dev/ttyS1` (ppid 1, ~15 h old, from an earlier run that inherited the lock fd), so queued runs waited until it went.
  Lesson for run scripts: start background readers with the lock fd closed, or kill them at the end.
- **MiSTer2 Mac OS X**: `run_main.sh OS=osx` works (first Finder: 2026-11-28 smoke on core `4a24ac6a`, below; the
  "can't OPEN" failure that morning was a damaged image, see the `run_main.sh OS=osx` item at the end of this list).
- **2026-11-28: kit firmware updated to `91f6db19`** (the L2HWF fix above) on both boards, as `macg3/main/jitrom.bin`;
  `a45f4354` kept as `macg3/backup/jitrom_a45f4354.bin` (md5 checked at both ends, line in `backup/README.txt`). Core
  unchanged (`83b86f07`). `91f6db19` is the box build in `~/Development/MacG3-l2hwf`; its sources match main 1f180bc
  file for file (pristine PearPC `2e27a1f`, `sw/g3cpu/patches`, `platform/baremetal`, `build_armhf.sh`), so no rebuild.
  Smoke tests, `run_main.sh` with the default FW: MiSTer1 `OS=922` **Finder 486 s** (derr 4 by then, the known sound
  DBDMA errors); MiSTer2 `OS=86` **Finder 73 s** (same as with `a45f4354`). `OS=osx` not re-run.
- **2026-11-28: kit firmware updated to `43e2112c`** (jit/0158 L2HWF + jit/0159 address-space contexts, branch
  `claude/jit0159-merge-06e5ef`) on both boards, as `macg3/main/jitrom.bin`; `91f6db19` kept as
  `macg3/backup/jitrom_91f6db19.bin` (md5 checked at both ends, line in `backup/README.txt`); lock-step build
  `jitromls_comb.bin` `a94acbae` next to it. Core at install time `83b86f07` (replaced by `4a24ac6a` the same day, next item). Series 80 patches, zero offset/fuzz (0159's
  `ppc_alu.cc` hunks +7 lines after 0158). Box `~/Development/MacG3-jit0159` (`~/Development/j0159_box.sh`):
  `check_series.sh last` 11/11 + bcl/div/smc, J1-U 364, FPU 60000/0, 79 JIT warnings; synth-ROM L2HWF check old FAIL /
  new PASS (generic native), PASS with the armhf `jitc_armv7` rom build on MiSTer1. Board: MiSTer1 `OS=922` **Finder
  486 s** (derr 9 by the end, known), `boot_lockstep.sh` 9.2.2 900 s clean (100 M instructions, 32.35 M blocks);
  MiSTer2 `OS=86` **Finder 72 s**, `boot_lockstep.sh` 8.6 900 s clean (100 M instructions, 32.35 M blocks; run later on
  the new standard core `4a24ac6a`). MiSTer2 then went off the network (no ping) at the end of the next step's
  `RESTORE=1` copy of the 4 GB `MacOSPuma2.img.pristine` (~11 min, 8.6 guest still running and fine through it, last
  screenshot 09:57:05, image mtime 09:57:37), before the OS X guest started; power-cycled at ~10:10, dmesg lost.
  Mac OS X with `43e2112c` (MiSTer2, `puma/run_osx.sh`, core `MacG3_osx1`, `FW=../main/jitrom.bin`, `KEEPIMG=1` on a
  freshly restored image, no guest running during the restore; log `puma/run_demo/`): Finder with menu bar and Dock
  **≤ 484 s** after `g3core run` (between the 372 s and 484 s screenshots; `0 bootr -v` typed at 39 s), DMA_ERR 0;
  in line with `jitrom_0159` alone (menu bar 391 s, Dock 457 s), vs ~13 min on 0157/0158. Open (2026-11-28): (1) `run_main.sh OS=osx` does not boot even
  on the osx1 core (`MGL=../puma/macg3_puma2_osx1.mgl NOLOAD=1`, seam `0x00030006`, same image): OF answers
  `0 bootr -v` with repeated "can't OPEN:" (no device name), Mac ROM shows the floppy "?". NVRAM file same md5 as
  puma's. Remaining differences from `puma/run_osx.sh`: `./g3core` (power build) vs `../p922/g3core`, the
  `--pram pram.bin` load + `rtc set`, and main's `g3mem.ko`; not isolated yet. (2) `macg3_main_osx.mgl` named the old kit
  core `MacG3_5da8355` (`83b86f07`), which predates the osx-fixes RTL (MESH via DBDMA) in `MacG3_osx1` (`4a24ac6a`);
  fixed by the standard core update below (MGLs now name `MacG3_1f180bc` = `4a24ac6a`). Also `run_main.sh` has no EXIT trap: killing it leaves `cat /dev/ttyS1` holding
  `board.lock`. (1) and the trap: resolved, see the `run_main.sh OS=osx` item below.
- **2026-11-28: standard core updated to `4a24ac6a`** (main 1f180bc RTL = 5da8355 + osx-fixes: MESH via DBDMA channel
  programs, PIC level-OR) on both boards: `_Computer/MacG3.rbf` and `macg3/main/MacG3_1f180bc.rbf`; the
  `macg3_main_*.mgl` files now name `macg3/main/MacG3_1f180bc` (old MGLs in `macg3/backup/*.mgl.5da8355`;
  `MacG3_5da8355.rbf` left in `main/` for rollback); `83b86f07` in `macg3/backup/MacG3_83b86f07.rbf`. `4a24ac6a` is
  osx-fixes' box fit (`~/Development/MacG3-osxfix`, rtl/ + fpga/ identical to main 1f180bc, nothing newer than the rbf):
  **26,030 ALMs**, setup clk_sys +0.620 ns, HDMI +0.408 ns, hold ≥ +0.201 ns. A fresh fit of the same sources
  (`~/Development/MacG3-1f180bc`, rbf `b2116b56`, 26,230 ALMs) **failed timing** (clk_sys −0.394 ns, HDMI −0.131 ns), so
  was not used: fits of this design vary run to run (MiSTer `build_id.v` carries the date), and this one is near the edge.
  Smoke tests (fw `91f6db19`): MiSTer1 `OS=922` **Finder 487 s**, derr 0; MiSTer2 `OS=86` **Finder 72 s**; MiSTer2
  `OS=osx` Finder + Dock by 18 min, derr 0, clock right (`docs/phase5a/board-osx101-core-4a24ac6a.png`).
- **2026-11-28: standard core updated to `8b78b09d`** (main 0a009f2 RTL = 1f180bc + dbdma-hregs' AWACS `FRAME_COUNT`
  `+0x50`, so 9.2.2's sound DBDMA no longer raises `DMA_ERR`) on both boards: `_Computer/MacG3.rbf` and
  `macg3/main/MacG3_0a009f2.rbf`; `macg3_main_*.mgl` now name `macg3/main/MacG3_0a009f2` (old MGLs in
  `macg3/backup/*.mgl.1f180bc`; `MacG3_1f180bc.rbf` left in `main/` for rollback); `4a24ac6a` in
  `macg3/backup/MacG3_4a24ac6a.rbf` (md5 checked at both ends, line in `backup/README.txt`; script
  `main/core_install2.sh`). MiSTer2 also has `puma/macg3_puma2_core0a009f2.mgl` (MacOSPuma2.img, IDE0, this rbf) for
  `puma/run_osx.sh`. Fit: box `~/Development/MacG3-coremain` (`git archive` of main `fpga rtl`; qsf = main, **seed 1**
  unchanged), Quartus 17.0 Lite: **26,233 ALMs (63 %)**, setup clk_sys **+0.740 ns**, HDMI **+0.604 ns**, h2f_user0
  +3.023 ns; hold ≥ +0.241 ns; recovery ≥ +3.863 ns, removal ≥ +1.186 ns. The rbf is byte-identical to dbdma-hregs'
  `MacG3_hregs.rbf` (same sources, same `build_id.v` date `261128`): the fit is deterministic for a given date, so the
  run-to-run spread seen earlier (1f180bc: +0.620 vs −0.394) comes from the date stamp; a refit on another day may differ.
  Smoke tests, kit fw `43e2112c`: MiSTer1 `OS=922` **Finder 487 s, `DMA_ERR` 0** through 928 s (was 9 on the old
  standard cores); MiSTer2 `OS=86` **Finder 73 s**, derr 0; MiSTer2 Mac OS X 10.1 (`MGL=macg3_puma2_core0a009f2.mgl
  FW=../main/jitrom.bin SECS=900 run_osx.sh core0a009f2`, image restored from `.pristine` with the guest stopped first):
  **menu bar ≤ 437 s, Dock ≤ 486 s** (screenshots 437 s / 486 s), no `Timeout: T/L` lines in the verbose boot,
  `DMA_ERR` 0 through 911 s (`docs/phase5a/board-osx101-core-8b78b09d.png`).
- **2026-11-28: `run_main.sh OS=osx` works; the "can't OPEN:" run had a damaged image** (branch
  `claude/runmain-osx-313163`). The failing run (10:16, `NOLOAD=1 RESTORE=1 BARGS=-v`, OF `ok` after 64 s instead of
  35 s) came right after MiSTer2 died at the end of the 09:57 `RESTORE=1` copy of `MacOSPuma2.img` (power-cycled 10:10:
  page cache lost, so the image on USB was half written); the next OS X run that worked (puma demo) restored the image
  first. Nothing in the script was at fault: fw-install's smoke at 11:12 (`run_main.sh OS=osx`, fresh MGL load)
  reached the Finder, and on MiSTer2 (core `0a009f2` = `8b78b09d`, fw `43e2112c`, logs `macg3/main/rmx/`) every probe
  found the disk (OF `ok` 35 s, `0 bootr -v`, no "can't OPEN"): (A) old script, fresh load; (B) old script `NOLOAD=1` on
  the core the previous OS X guest used; (C) new script, same; (F) the failing order exactly: MGL loaded first, then old
  script `NOLOAD=1 RESTORE=1` (image copied under the IDE0 mount). So `pram.bin` / `rtc set`, the power `g3core`
  (`398b6335`), `g3mem.ko` (same `8e63a7d7` in both kits), typing, CR and core are all ruled out.
  `run_main.sh` changes: the guest is stopped (`g3core stop`) **before** a `RESTORE=1` copy (the 09:57 death had an 8.6
  guest running through it), `RESTORE=1` ignores `NOLOAD` (core reloaded after the copy); a chipset reset pulse (seam
  CTRL bit 0) before every `g3core run`, so a Restart or `NOLOAD=1` run starts from the chipset state of a core load
  (`g3core run` resets only the CPU); PRAM load + `rtc set` after the pulse, per boot; EXIT/INT/TERM trap kills the
  `cat /dev/ttyS1` reader and the Finder watcher (no orphan holding `board.lock`; the shell runs it once the current
  `powerwatch 30` returns, so within 30 s: board test TERM 21:17:56, all gone 21:18:12); the previous run's `tty.*.log`,
  `run.*.log`, `progress.txt` move to `logs/<date>/`; OS X: a "can't OPEN" in the OF output logs a hint to rerun with
  `RESTORE=1`. Board results with it: (D) `OS=osx RESTORE=1 BARGS=-v`: Finder with menu bar + Dock **≤ 506 s** after
  the start (screenshot 20:38:40; `0 bootr -v` at 40 s), DMA_ERR 0, clock right, still there at 1,525 s; (E) `OS=86`:
  **Finder 73 s**. MiSTer2 copy updated (old one in `macg3/backup/run_main.sh.77bb11b2`, line in `backup/README.txt`);
  MiSTer1 copy not yet (`OS=922` not run with it).
- **2026-11-29: kit firmware updated to `025bf5f6` (s2f, jit/0160–0162)** on both boards, as `macg3/main/jitrom.bin`;
  `43e2112c` kept as `macg3/backup/jitrom_43e2112c.bin` (md5 checked at both ends, line in `backup/README.txt`;
  script `main/fw_install3.sh`, under `board.lock`); lock-step build `main/jitromls_s2f.bin` `377e316e` next to it.
  Build: box `~/Development/MacG3-s2finst` (`git archive` of main c5dbe97 `sw` + pristine PearPC `2e27a1f` from the
  submodule; `~/Development/s2finst_box.sh`): 83 patches, zero offset/fuzz, 213 warning lines in the jitc_armv7 rom
  build. Its BE8 `g3cpu_fw_jitrom.bin` first came out `2abe0f70`: only the `__FILE__` assert paths differ
  (`~/w/s2finst/...` vs `~/w/speed2/...`); rebuilt in the same work path (`~/w/speed2`, osx-boot-speed2's dir moved
  aside and restored) it is **byte-identical to the tested s2f: jitrom `025bf5f6`, jitromls `377e316e`**. The
  firmware md5 depends on the box work directory, so build in a fixed path when comparing. The puma kit
  (`puma/run_osx.sh`, default `FW=jitrom_0157.bin`) is a test kit and was left as is; it already has
  `puma/jitrom_s2f.bin` (same md5), and `FW=../main/jitrom.bin` picks up the kit fw. MiSTer1 `main/run_main.sh` updated
  to the runmain-osx version `043352b3` (= repo, same as MiSTer2's; old `77bb11b2` in `macg3/backup/run_main.sh.77bb11b2`,
  line in `backup/README.txt`). Core unchanged (`8b78b09d`). Smoke tests, `run_main.sh` with a fresh core load and the
  default FW (logs `macg3/main/s2fi/` on each board, scripts `main/s2fi_m1.sh` / `s2fi_m2.sh`): MiSTer1 `OS=922`
  **Finder 487 s**, `DMA_ERR` 0 through 928 s (43e2112c: 487 s, 0); MiSTer2 `OS=86` **Finder 73 s**, derr 0 (43e2112c:
  73 s); MiSTer2 `OS=osx RESTORE=1 BARGS=-v SECS=900` (guest stopped before the restore by the script; MiSTer2 survived
  it): OF `ok` 35 s, `0 bootr -v` at 40 s, no "can't OPEN" or `Timeout: T/L` lines, **menu bar ≤ 365 s** (none at
  334 s), **Dock ≤ 427 s** (none at 396 s), clock in the menu bar by 458 s (screenshots every ~30 s from 304 s, times
  from boot start; `docs/phase5a/board-osx101-fw-s2f.png` = 458 s), `DMA_ERR` 0 through 928 s; `DMA_CNT` 0x3E7D91 at
  202 s, so the "fast" boot path (s2f fast path 374 / 425 s with `run_osx.sh`). 43e2112c on the same core: menu bar
  ≤ 437 s, Dock ≤ 486 s (run_osx.sh), Finder + Dock ≤ 506 s (run_main.sh).
- **2026-11-29: where the 9.2.2 boot goes (branch `claude/disk922-speed-f87406`, docs/jit_j5.md §8).** Not the disk:
  13.6 k block requests, 62 MB, **21.8 s of HPS service (4 %)** in the 487 s to the Finder (`tools/dsamp.c`, per
  request from the LW block server's status registers). Every `run_main.sh` boot follows an unclean stop (the run
  ends with the guest running, the next run stops it), so Mac OS runs **Disk First Aid** (~40–60 s of reads) and then
  leaves its finished "did not shut down properly" alert up for **~104 s with no I/O** (J5's "disk-bound stretch").
  The rest is extension loading at 4–6 MIPS, where `jitcIbFlush` took 23 % of core #1. Fixes (not installed):
  `run_main.sh` **`DFA=1`** (default; `dfa_alert.py` next to it reads the Rage Pro frame buffer from VRAM, PA
  `0x3C000000`, RGB555 LE, pitch 1280, +1792, and presses Return on the finished alert) and **`jit/0164`** (per-page
  IB-hash drop; fw `jitrom_0164` `9347c029`, ls `eea45840`). MiSTer1 `OS=922`, same core, fresh load: kit 487 s
  (×5) → `DFA=1` 380 s (×2) → jit/0164 400 s (×4) → **both 293–298 s (×3)**; `DMA_ERR` 0. MiSTer2: 8.6 73 → 68 s;
  OS X (fast path) menu bar / Dock in the same screenshots as the kit (≤ 368 / ≤ 439 s); 8.6 and 9.2.2 lock-step
  clean (100 M). Test copies and logs: `macg3/main/dsk/` on both boards (`m1chain.log`, `m2chain.log`).
  To time a boot without Disk First Aid, end the previous run with Special › Shut Down (`macg3_mouse.py special
  shutdown`, or the ADB power key `g3core adb tap 0x7f` + Return): clean boot ~350 s with the sampler (dirty: 522 s).
- **2026-11-29: kit firmware updated to `59cedabd` (jit/0160–0164, main 70ad086) and `run_main.sh` to `1c9bec42`
  (`DFA=1` default)** on both boards. jit/0163 and jit/0164 had only been tested apart, each on s2f; this is the first
  build with both. Build: box `~/Development/MacG3-fw0164` (`git archive` of main 70ad086 `sw` + pristine PearPC
  `2e27a1f`), fixed work path `~/w/fw0164` (`~/Development/fw0164_box.sh`): 85 patches, zero offset/fuzz;
  `check_series.sh last` 11/11 + bcl/div/smc, J1-U 364, FPU 60000/0, synth ROM PASS, 79 JIT warnings (unchanged).
  BE8 jitrom **`59cedabd`**, lock-step `jitromls_f64.bin` **`9075e115`**, profile `62bfcf62`. Lock-step clean,
  100 M instructions each: 9.2.2 on MiSTer1 (32.36 M blocks) and 8.6 on MiSTer2 (32.36 M blocks). Smoke tests ran
  before the install with `FW=f64/jitrom_f64.bin`, the repo `run_main.sh` and a fresh core load
  (`main/f64/m1chain.sh` / `m2chain.sh`, logs in `main/f64/`). MiSTer1 `OS=922` on a dirty boot: **Finder 293 s**, DFA
  alert dismissed at 132 s, `DMA_ERR` 0 (disk922-speed, 0164 + DFA: 293–298 s; s2f kit 487 s). A clean boot after
  another session's Shut Down reached the Finder in 242 s. MiSTer2 `OS=86`: **Finder 68 s**, derr 0 (s2f 73 s; 0164
  alone 68 s). MiSTer2 `OS=osx RESTORE=1 BARGS=-v`, back to back with the s2f kit fw, screenshots every ~18 s
  (times from boot start): new fw **menu bar ≤ 368 s** (none at 350 s), **Dock ≤ 422 s** (none at 404 s); s2f
  menu bar ≤ 368 s, Dock ≤ 439 s (none at 421 s). That is the 17–33 s Dock gain jit/0163 showed. `DMA_ERR` 0 on
  both through 929 s. Install (`main/f64/fw_install4.sh`, under `board.lock`, md5 checked at both ends): `main/jitrom.bin`
  = `59cedabd`, plus `main/jitromls_f64.bin`, `main/run_main.sh` `1c9bec42`, `main/dfa_alert.py` `a4fc8a0d` and
  `main/boot_timeline.sh` `3d31c8cd`. Old copies are `macg3/backup/jitrom_025bf5f6.bin` and
  `backup/run_main.sh.043352b3`, each with a line in `backup/README.txt`. Post-install check with the default FW
  (`main/f64/post/`): MiSTer1 `OS=922` **Finder 248 s** (no DFA alert, so a clean boot after another session's Shut Down), derr 0; MiSTer2 `OS=86` **Finder 68 s**, derr 0. The guests were left running.
- **2026-11-29: clean Shut Down at the end of `run_main.sh` (branch `claude/clean-shutdown-a9ccdf`, docs/jit_j5.md
  §9).** `SHUTDOWN=1` (default): at the end of a run, in the EXIT/INT/TERM trap, and at the start when the guest an
  earlier `run_main.sh` booted is still up (`/tmp/macg3_guest`), the script presses the ADB power key and Return on
  the "Are you sure you want to shut down your computer now?" dialog, and waits for Cuda POWER_DOWN (`g3core
  powerwatch`; timeout 180 s, OS X 600 s, then `g3core stop` as before). The power key is `g3core adb down 0x7f 0x7f`
  then `up 0x7f 0x7f` (Talk R0 `7F 7F`, as a real keyboard); `adb tap 0x7f` (the note above) sends `7F FF` and does
  nothing. Measured Shut Down: 9.2.2 31–32 s after a settled Finder (93–141 s while start-up items still run), 8.6
  15–16 s, OS X 10.1 66–172 s (power key every 120 s: a second key during logout opens a dialog Return cannot
  answer; boot after a clean Shut Down showed no fsck errors). Clean 9.2.2 boots (MiSTer1, f64 fw `59cedabd` = s2f + jit/0163 + jit/0164): **Finder 248,
  242, 248 s**, no Disk First Aid, no alert (kit fw: 329 s clean, 385 s dirty with `DFA=1`). `SHUTDOWN=0`: old
  behaviour. Test copies and logs: `macg3/main/cs/` on both boards.
  8.6 finding (not changed): the NVRAM saved at Shut Down (`nvram_86.bin`, 128 bytes of xPRAM differ from the template)
  makes the next 8.6 boot reach the Finder at 110 s instead of 68 s; MiSTer2's copy from these tests is parked as
  `main/cs/nvram_86_saved.bin`, so kit 8.6 runs boot from the template until that is understood.

- **2026-11-29: Copy-on-write disk, `run_main.sh RESTORE=cow` (branch `claude/disk-cow-6f98fa`).** `RESTORE=1`
  copies the 4 GB `MacOSPuma2.img.pristine` over `MacOSPuma2.img` on the same USB drive: 682–724 s per OS X run.
  `RESTORE=cow` serves the boot unit (osx: ATA IDE0; 86/922: SCSI ID 0) from `<img>.pristine` through **`g3disk`**
  (the LW block-server override, `docs/phase3.md` §6, which already keeps guest writes in RAM and opens the image
  read only). Every run starts from the same disk; `<img>` is not touched (the MGL's `hps_io` mount is shadowed while
  `g3disk` runs); at the end the guest is shut down or stopped *before* `g3disk` exits (also in the EXIT trap, and if
  `g3disk` dies mid-run), so a guest never falls through to the `hps_io` image. `G3DISK` (default `./g3disk`),
  `G3DNICE` (default −10, `nice` only: real-time polling once took MiSTer2 off the network), `disk.log` (counters).
  - **Why `g3disk`:** MiSTer2's 6.18 kernel has **no device mapper** (no dm-snapshot, no `dmsetup`) and **no
    overlayfs**; only loop and FUSE. A FUSE file served to Main_MiSTer (keeps the `hps_io` path) is the alternative
    if the boot-time cost below matters; it needs a new daemon. Patching Main_MiSTer was not considered.
  - **MiSTer2 OS X 10.1 `BARGS=-v`, kit fw `jitrom.bin`, gate v2 (times from boot start, screenshots ~14 s apart,
    upper bounds):**

    | Run | before boot | desktop | menu bar | Dock | overlay | Shut Down |
    |---|---|---|---|---|---|---|
    | r1, r2 `RESTORE=1` | 724, 682 s | 243, 244 s | 369, 371 s | 439, 441 s | – | failed (600 s), both |
    | c1–c3 `cow`, nice 0 | 9–10 s | 276–278 s | 405–407 s | 491–493 s | 7864–7865 sect (3.9 MB) | 45–46 s |
    | c4, c5 `cow`, nice −10 | 11, 10 s | 266, 267 s | 399, 400 s | 473, 474 s | 7823, 7865 sect | failed, 46 s |

    `.pristine` md5 `2730464bbff1d86b0730e9bb77e57456` before and after c1–c3 (235–249 s to read). Every `-v`
    console shows "Checking disk" → "Automatic reboot in progress" → mount, no fsck repair, as on the restored image.
    So: **~12 min saved per run, boot ~30 s slower** (`g3disk` polls from Linux beside Main_MiSTer's busy loop on
    the one CPU; ~21.5 k requests per boot). Compare cow runs with cow runs. 8.6 / 9.2.2 on SCSI (`-s`) not run yet.

The modules are **not** interchangeable: `insmod` refuses a module whose vermagic does not match the running kernel.

Both kernels: Arm GNU 10.2-2020.11 toolchain, `CONFIG_MODVERSIONS` off, no module signing, `CONFIG_DEVMEM=y`
without `STRICT_DEVMEM`, `CONFIG_HOTPLUG_CPU=y`. The 6.18 kernel xz-compresses its own modules; `g3mem.ko` is
loaded uncompressed with `insmod`.
- **2026-11-29: kit firmware updated to `b4c8e730` (jit/0165 + jit/0166, branch `claude/jit-translate-2345c3` on
  main 106ba49)** on both boards. 0165: `icbi` and SMC stores drop a code page only if a translated word changed;
  0166: a changed word drops only the translation runs over it (docs/jit_j5.md §10). Box build `~/Development/MacG3-jt3`
  (`~/w/jt3`): 86 patches, zero offset/fuzz; `check_series` 11/11 + bcl/div/smc, J1-U 364, FPU 60000/0, synth PASS,
  79 JIT warnings. BE8 jitrom **`b4c8e730`**, lock-step `jitromls_jt3.bin` **`0d8987de`**, profile `b067bb27`.
  Lock-step clean, 100 M each: 9.2.2 (MiSTer1) and 8.6 (MiSTer2). A/B vs kit 59cedabd (MiSTer1 `main/jt/chain.log`,
  clean Shut Down each run): 9.2.2 Finder **240/244 s vs 291 s** ×4; MiSTer2 8.6 83/83 vs 84/84 s; OS X 10.1 menu
  bar 430–449 vs 412–430 s, Dock 505–524 vs 505–523 s (no gain). Install `main/jt/fw_install_jt3.sh` under
  `board.lock`, md5 checked: `main/jitrom.bin` `b4c8e730`, `main/jitromls_jt3.bin` `0d8987de`; old fw
  `backup/jitrom_59cedabd.bin` with a `backup/README.txt` line. `run_main.sh` unchanged (`1c9bec42`). Post-install
  check, default FW (`main/jt/post/`): MiSTer1 `OS=922` **Finder 245 s**, clean Shut Down, derr 0; MiSTer2 `OS=86`
  **Finder 84 s**, derr 0.
- **2026-11-30: OS X Shut Down fix: wake the display first (branch `claude/osx-shutdown-6fc7d8`, docs/jit_j5.md §9
  "display sleep").** OS X 10.1 sleeps the display after ~5 min without input; a power key then only wakes it, so the
  Shut Down waited a whole 120 s key cycle (162–172 s) or never came (600 s timeout: disk-cow r1, r2 on hps_io and c4
  on cow; not a disk-path effect). `guest_off` now wiggles the ADB mouse (`g3core adb mouse 8 0` / `-8 0`) 10 s
  before every power key. MiSTer2: f1, f2 (hps_io, display asleep) clean in 46, 52 s; f3 (`RESTORE=cow`) 51 s.
  8.6/9.2.2 check (×2 back to back each, all Cuda POWER_DOWN, derr 0, no DFA alert): MiSTer1 9.2.2 Finder 182, 181 s,
  Shut Down 26, 26 s (21 s with the old script); MiSTer2 8.6 template Finder 66, 67 s, Shut Down 21, 21 s (was
  15–16 s): +5 s from the first key now at 10 s.
  Kit `run_main.sh` on the boards not updated (both still `5f053ef2`). Gotcha found on the way:
  qgate tagged a flock by its first `<tag>/`, so `G3DISK=cow/g3disk … sh sd/…` counted as cow (fixed in main 993cb28).
- **2026-11-29: MiSTer1 kit `run_main.sh` updated to `5f053ef2` (main b46abe5, SHUTDOWN=1 + DFA=1; branch
  `claude/ab922-305d8c`).** `main/ab/install.sh` under `board.lock`, guest stopped first; old `1c9bec42` in
  `backup/run_main.sh.1c9bec42` with a `backup/README.txt` line; md5 checked on the Mac and the board. MiSTer2 kit
  unchanged. Then a 9.2.2 A/B of the kit firmware (`main/ab/chain.sh`, one `flock` per run, `OS=922 SECS=480`, fresh
  core load, every run ended in a clean Shut Down after a clean one, derr 0, no Disk First Aid alert; results
  `main/ab/time.log`): warm-up `59cedabd` 290 s, then old/new/new/old ×2: **`59cedabd` 286, 291, 291, 291 s (mean
  290) vs `b4c8e730` 240, 240, 241, 239 s (mean 240), −17 %** (relative gain; both firmwares under the same
  conditions). These ran under queue gate v1 (`qgate.sh` forked a pipeline per PID every 5 s, up to ~4.8 s CPU per
  scan on the one Linux CPU that Main_MiSTer uses to serve the disk), which inflates the absolute times. Under gate v2
  (since 18:49, <1 % CPU), one clean boot each: **`b4c8e730` 201 s, `59cedabd` 247 s (−19 %)**; those are the
  absolute figures (docs/jit_j5.md §10).
- **2026-11-30: kit firmware updated to `e509014c` (jit/0165–0169, branch `claude/jit-smc-retrans-191565` on main
  a1c1c12)** on both boards: + jit/0167 (load/store slow path without the interpreter, docs/jit_j5.md §11), 0168
  (a partial drop clears only the dropped words' IB slots and `xlated` bits), 0169 (cheaper translation, same code;
  §12). Box build `~/Development/MacG3-rt` (`~/w/rt6`): 90 patches, zero offset/fuzz; `check_series` 11/11 +
  bcl/div/smc (incl. case 6), J1-U 364, FPU 60000/0, 79 JIT warnings. BE8 jitrom **`e509014c`**, lock-step
  `jitromls_rt6.bin` **`19f0fa40`**, profile `f72bf213`. Lock-step clean, 100 M each: 9.2.2 (MiSTer1) and 8.6
  (MiSTer2). A/B vs kit b4c8e730 (`main/rt/chain.log`, one `board.lock` per boot, clean Shut Down each, derr 0, no
  DFA alert): MiSTer1 9.2.2 (kit `run_main.sh`) warm-up 202, then **kit 202, 202 vs new 181, 186 s** (mean 183.5,
  −9 %); MiSTer2 8.6 with `nv/vB1_10.bin` (`rt/run_main.sh`) warm-up 115, then **new 100 vs kit 115 s**. Without
  0167 the same two patches gave 9.2.2 183.8 vs 200.3 s and 8.6 100.3 vs 115.8 s (ABBA ×2, §12). Install
  `main/rt/fw_install_rt6.sh` under `board.lock`, md5 checked against the box build: `main/jitrom.bin` `e509014c`,
  `main/jitromls_rt6.bin` `19f0fa40`; old fw `backup/jitrom_b4c8e730.bin` with a `backup/README.txt` line.
  `run_main.sh` unchanged.
- **2026-12-07: JIT register map m3 as kit firmware (both boards, user OK "Merge and install m3").**
  `m3kit/m3_install.sh` under board.lock on both boards at 16:42: `main/jitrom.bin` = **`103f71ab`** (m3, main
  b0871a2, jit/0238-0239, `docs/jit_j5.md` §31), `main/jitromls_m3.bin` `b0929ead`, `main/jr/boot_lockstep.sh`
  `e4d201a8` (default fw `jitromls_m3.bin`; repo `sw/g3cpu/tests/boot_lockstep.sh`). Backups: `main/jitrom_343e0c41.bin`
  (j5), `main/jr/boot_lockstep_j5.sh`. md5 checked on both boards. Core is the hires kit core `b8db5f20` (installed
  16:37, entry below). Kit smoke (SECS=240, `m3kit/smoke_*.out`): MiSTer1 9.2.2 Finder 96 s (j5 on the same core
  107 s), Shut Down 21 s; MiSTer2 8.6 Finder 42 s (j5 47 s), Shut Down 20 s; OS X Shut Down 31 s (31). AXI errors 0,
  core #1 STOPPED in all. MiSTer1 has no 8.6 image (8.6 smoke on MiSTer2 only). Undo: copy the backups back.
- **2026-12-09: ATAPI kit (both boards, user OK "Merge the branch and install cores").** `atkit/ak.sh` (repo
  `sw/g3cpu/tests/atkit/`) under board.lock: `_Computer/MacG3.rbf` and `main/MacG3_e2a6101.rbf` = **`0704cd22`** (main
  b250616, RTL e2a6101, seed 6, setup +0.379 ns), kit MGLs -> `macg3/main/MacG3_e2a6101`, `main/run_main.sh` **`6b16019b`**,
  `main/g3core` **`281046e8`**. Firmware m3 `103f71ab`, g3disk, xpram_beige.bin unchanged. Backups `backup/atkit_20261209/`.
  Smoke (AXI errors 0, core #1 STOPPED after each): MiSTer1 9.2.2 Finder 97 s, Shut Down 21 s; MiSTer2 8.6 Finder 42 s,
  Shut Down 21 s; 8.6 + 9.2.2 CD on SCSI `BOOT=cd` Finder 47 s (cd R 4581 req), Shut Down 20 s; OS X Shut Down 31 s;
  OS X `BOOT=cd CDBUS=ide1 CD=puma101.iso`: installer "Select Language" on HDMI at 150 s, 6082 CD reqs, ended by
  `g3core stop` (the installer ignores the power key; read-only CD, nothing written).
- **2026-12-09: OS X runs as a 750 by default (both boards, user OK "Merge and install").** `pvkit/pvkit_install.sh`
  (repo `sw/g3cpu/tests/pvkit/`) under board.lock: `main/run_main.sh` `6b16019b` -> **`38a0e53f`** (main b4ff955,
  branch `claude/osx-boot-speed`): `OS=osx` passes `--pvr 0x00080202` (Beige G3 750; g3core's default is a 7400 G4, so
  OS X ran AltiVec code the JIT interprets). MiSTer2 10-boot A/B (kit core/fw): login 146.0 -> 140.9 s, Dock 172.7 ->
  166.5 s, settled 196.0 -> 181.9 s after bootr. Core `d0867093`, g3core `281046e8`, firmware `103f71ab`, MGLs
  unchanged. Backup `backup/pvkit_20261209/run_main.sh`. Smoke (`pk.sh`, scripted Shut Down, AXI errors 0): MiSTer1
  9.2.2 Finder 97 s, Shut Down 21 s; MiSTer2 OS X Shut Down 31 s, 8.6 Finder 42 s, Shut Down 21 s.
- **2026-12-10 22:58: run_main.sh b25ab91a -> 84391bb9 on both boards (main 2a53d71; MiSTer1 queued under
  board.lock; MiSTer1 23:08).** MiSTer1 kit smoke after it (scripted `OS=922 flock board.lock sh run_main.sh`, MMIDLE
  skipped under `[MacG3]`): Finder 103 s, clean Shut Down 21 s, AXI 0, core #1 STOPPED. MiSTer1 rebooted at ~22:54, a minute after its install: the stock Main started before the install
  still ran with MacG3 loaded; another session's job (`bw/bw_run.sh`, its own old run_main copy, MMIDLE=20)
  restarted Main under the shim, the new stock Main exec'd MiSTer_MacG3 at once (MiSTer.ini `[MacG3]`), no `MiSTer`
  process was left, the old fallback started a second Main, and Linux rebooted. That job had not booted a guest yet.
  After the reboot the FPGA still held MacG3, so Main came up as MiSTer_MacG3 and the launcher autostarted the
  kit 9.2.2 (shut down cleanly 22:57 for the queued job). Fix: no MMIDLE restart when MiSTer.ini has `[MacG3]`;
  the fallback counts MiSTer_MacG3. Old one: `backup/osdkit_20261210/run_main_b25ab91a.sh`. Private kit copies
  with an old run_main should take the new one or run with `MMIDLE=0`.
- **2026-12-10 22:19 (MiSTer2) / 22:53 (MiSTer1): OSD/menu boot kit INSTALLED (user "Merge and install", main
  702dbb8).** `osdkit/osdkit_install.sh` under board.lock:
  `_Computer/MacG3.rbf` d0867093 -> **4a08388b** (also `main/MacG3_ae1f670.rbf`, kit MGLs -> MacG3_ae1f670),
  `main/run_main.sh` 38a0e53f -> **b25ab91a**, `main/macg3_net` 309c5587 -> **b301dd39**, new `main/MiSTer_MacG3`
  5a07b769, `main/macg3_launch.sh` e135f197, `main/osdkey.py`, MiSTer.ini `[MacG3] main=macg3/main/MiSTer_MacG3`.
  Backups `backup/osdkit_20261210/`. Smoke MiSTer2: kit 8.6 MGL pick -> autostart, Finder 42 s, OSD Power key +
  Return -> Shut Down; Computer -> MacG3 -> Finder 46 s, `macg3_launch.sh shutdown` clean 21 s; scripted
  `OS=86 flock board.lock sh run_main.sh` (new run_main, section active): Finder 42 s, Shut Down 21 s, AXI 0,
  launcher stood down. Undo: `osdkit/osdkit_undo.sh`.
- **2026-12-10 (evening): OSD/menu boot kit, install recipe (branch `claude/osd-menu-finish-5db97d`).** Stage on each board in `/media/fat/macg3/osdkit/`: `MacG3_osd.rbf`
  (`4a08388b`, RTL `ae1f670`, seed 1, +0.376 ns), `MiSTer_MacG3` (`5a07b769`), `macg3_launch.sh`, `run_main.sh`,
  `macg3_net` (`b301dd39`), `osdkey.py`, `osdkit_install.sh`, `osdkit_undo.sh` (repo `sw/g3cpu/tests/osdkit/`).
  Then, with another core loaded under the stock Main_MiSTer and no Mac OS running:
  `flock /media/fat/macg3/board.lock sh /media/fat/macg3/osdkit/osdkit_install.sh`. It checks every staged md5, that
  `_Computer/MacG3.rbf` is `d0867093` and the kit MGLs name `MacG3_be35ffd`, that MiSTer.ini has no `[MacG3]` yet;
  backs up to `backup/osdkit_20261210/` (rbf, run_main.sh, macg3_net, MGLs, MiSTer.ini); installs the core as
  `_Computer/MacG3.rbf` + `main/MacG3_ae1f670.rbf` (kit MGLs repointed), the new files in `main/`, and appends
  `[MacG3] main=macg3/main/MiSTer_MacG3` to `/media/fat/MiSTer.ini`. `osdkit_undo.sh` puts it all back and removes
  only the `[MacG3]` section. Untouched: jitrom, g3core, g3disk, g3mem.ko, lowmem, mmidle.so, NVRAM templates,
  `MacG3.txt`, `config/MacG3.*`. After it: Computer -> MacG3 boots the disk last mounted on SCSI 0 / IDE 0 (MiSTer1:
  `macos922.img`; MiSTer2: whatever the last test mounted: mount the kit image in the OSD CD & HDD page once and Save
  settings). Guest MAC changes from `02:47:33:xx` to `00:05:02:xx` (new macg3_net default): a DHCP server may hand out
  a new address. Scripted kit runs and chains keep working (`docs/osd_menu.md` §2 "Scripted runs").
- **2026-12-10 (evening): seed-1 core + launcher fixes tested on both boards (test folders, not the kit).** MiSTer1
  `/media/fat/macg3/launch` created (copies of MiSTer1's kit tools, `g3mem.ko` 81db5323 is MiSTer1's own, + the
  MiSTer2 test files), `macos922_osd.img` (copy of `macos922.img.pristine`, md5 ca9a0850), `MiSTer.ini`
  `[MacG3] main=macg3/launch/MiSTer_MacG3` for the test window (backup `MiSTer.ini.osdbak`, logged in
  `launch/logs/osdtest.log`). MiSTer2: `macos86_osd.img` (copy of `macos86_scsi.img.pristine`) for the switch loops.
  Results: `docs/osd_menu.md` §7.
- **2026-12-10: OSD tidy-up + menu-runnable core, MiSTer2 test install (not the kit; branch
  `claude/osd-menu-boot-c3ef9a`, `docs/osd_menu.md`).** Test folder `/media/fat/macg3/launch`: `MiSTer_MacG3`
  (Main_MiSTer Release 20261203 + `sw/main_mister/*.patch`), `macg3_launch.sh`, `run_main.sh` (launcher mode
  `MGL=-`, `NETIF`, `RTCSET`, SECS on uptime), `macg3_net` (tap mode, Apple-OUI MAC), `osdkey.py`, `t.sh`, test MGLs
  `t_{86,922,osx}.mgl` and core `MacG3_osd.rbf` (seam v3.12), copies of the kit tools. `MiSTer.ini` gets
  `[MacG3] main=macg3/launch/MiSTer_MacG3` only during test windows (backup `MiSTer.ini.osdbak`); `_Computer/MacG3_osd.rbf`
  + `MacG3_osd.txt` (copy of `MacG3.txt`) for the core-browser pick. `macos922_osd.img` = copy of MiSTer1's
  `macos922.img.pristine` (4 GB). Kit, `_Computer/MacG3.rbf` and the kit MGLs untouched. Results in `docs/osd_menu.md`
  §7. Gotcha: replacing `MiSTer_MacG3` while it runs makes the next core load cold-reboot the board into the Menu core
  (Main_MiSTer re-execs `/proc/self/exe`).
- **2026-12-10: JIT v7 as kit firmware (both boards, user OK "Merge and install").** `v7kit/v7_install.sh` (repo
  `sw/g3cpu/tests/v7kit/`) under board.lock on both boards at 01:31: `main/jitrom.bin` `103f71ab` -> **`b020ecd6`**
  (v7, main e6971fb, jit/0242-0252, `docs/jit_j5.md` §32), `main/jitromls_v7.bin` `b265bfd1`, `main/jr/boot_lockstep.sh`
  `a0296920` (default fw `jitromls_v7.bin`). Backups `main/jitrom_103f71ab.bin`, `main/jr/boot_lockstep_m3.sh`; note in
  `backup/README.txt`. Core `d0867093`, run_main `38a0e53f`, g3core `281046e8` unchanged. Before the install (core
  0704cd22, same chains interleaved with the kit): 9.2.2 88.03 -> 87.88 s, 8.6 43.23 -> 43.18 s (16 boots), OS X G4
  Dock 172/171 -> 155/155 s; lock-step 9.2.2 and 8.6 100 M clean. Smoke (SECS=240, `v7kit/smoke_*.out`, scripted
  Shut Down, AXI errors 0, core #1 STOPPED): MiSTer1 9.2.2 Finder 97 s, Shut Down 21 s; MiSTer2 8.6 Finder 42 s, Shut
  Down 21 s, OS X (750 default) Shut Down 31 s, OS X `PVR=` (7400, AltiVec) Shut Down 31 s. Undo: copy the backups back.
- **2026-12-09: OS X Shut Down fix kit (both boards, user OK "Merge and install").** `sdkit/sdkit_install.sh` (repo
  `sw/g3cpu/tests/sdkit/`) under board.lock: `_Computer/MacG3.rbf` and `main/MacG3_be35ffd.rbf` = **`d0867093`** (main
  9eb4119, RTL be35ffd, seed 6, setup +0.229 ns, hold +0.149 ns, 29,900 ALMs), kit MGLs `main/macg3_main_*.mgl` ->
  `macg3/main/MacG3_be35ffd` (`main/MacG3_e2a6101.rbf` kept: test MGLs still name it). run_main `6b16019b`, g3core
  `281046e8`, firmware m3 `103f71ab` unchanged. Backups `backup/sdkit_20261209/` (rbf `0704cd22` + kit MGLs).
  Smoke (`sdkit_smoke.sh`, scripted Shut Down, AXI errors 0): MiSTer1 9.2.2 Finder 97 s, Shut Down 21 s; MiSTer2 8.6
  Finder 42 s, Shut Down 20 s; OS X (`MacOSPuma2.img`) Shut Down 31 s, guest stopped in AppleCuda `cuda_poll` (pc
  `001f12f0`, no panic). CD boot (MiSTer2, `sdkit_cd.sh`): 9.2.2 CD on SCSI `BOOT=cd` Finder 53 s (cd R 4587 req),
  Shut Down 21 s; OS X `BOOT=cd CDBUS=ide1 CD=puma101.iso` installer "Select Language" on HDMI at ~150 s, 6096 CD reqs,
  ended by `g3core stop` after the 600 s Shut Down timeout (the installer ignores the power key, as on `0704cd22`).
- **2026-12-09: OS X Shut Down panic found and fixed (branch `claude/osx-shutdown-panic`, merged 9eb4119).** Every
  OS X 10.1 Shut Down on the kit core `0704cd22` panics right after "CPU halted" (`CUDA - TODO CHECK FOR TRANSACTION
  TYPE AND ERROR`, AppleCuda): the kit's "clean Cuda POWER_DOWN" lines only hid it, because powerwatch stops core #1
  ~100 ms later, mid panic print. Cause and fix in `rtl/cuda_via.v` (Cuda silent after POWER_DOWN / RESTART_SYSTEM):
  `docs/osx_shutdown.md`. Test core `d0867093` (setup +0.229 ns) on MiSTer1 only, in `macg3/sd/` with MGLs
  `main/macg3_sdfix_{osx,922}.mgl`: OS X Apple-menu Shut Down 6/6 clean, kit-script Shut Down clean, Restart clean;
  9.2.2 Finder 97 s ×2, Shut Down 20–21 s. Installed as the kit core (entry above).
- **2026-12-08: CD-ROM boot kit (both boards, user OK "Merge + install").** `cdkit/ck.sh` (repo `sw/g3cpu/tests/cdkit/`:
  waits until no JIT chain runs, `cdkit_install.sh` under board.lock, then the kit smoke): MiSTer1 12:41, MiSTer2 12:43.
  `_Computer/MacG3.rbf` and `main/MacG3_f121336.rbf` = **`3245a5f7`** (main 64f2de5, RTL f121336: seam v3.10 OSD register,
  OSD "Boot from" / "RAM", CD eject + media change, DIMM SPD = RAM size; `docs/cdrom_boot.md`); kit MGLs name
  `macg3/main/MacG3_f121336`; `main/run_main.sh` **`61917ba5`** (`CD=`, `BOOT=`, OSD boot device/RAM, xPRAM startup device),
  `main/g3core` **`e69243f5`** (OSD decode), new `main/xpram_beige.bin` `a985cde7`. Firmware (m3 `103f71ab`), g3disk,
  mmidle.so, macg3_net, `MacG3.txt` unchanged; `main/MacG3_add5ee0.rbf` (b8db5f20) kept. md5 checked on the Mac and both
  boards. Backups: `backup/cdkit_20261208/` (rbf, run_main.sh, g3core, mgl/), README line. Undo: copy those back, rm
  `main/xpram_beige.bin`. No `config/MacG3.CFG` on either board (OSD defaults: hard disk, 128 MB). Kit smoke (SECS=240,
  `cdkit/smoke_*.out`): MiSTer1 9.2.2 Finder 101 s (hires kit 107 s), Shut Down 20 s; MiSTer2 8.6 Finder 42 s (47),
  Shut Down 20 s; OS X Shut Down 31 s (31); 8.6 kit + `CD=Mac-OS-9.2.2.iso BOOT=cd` Finder 47 s from the CD (cd R 4582 req,
  scsi R 107), Shut Down 21 s. All AXI errors 0, core #1 STOPPED.
- **2026-12-07: hires video core in the standard kit (both boards, user OK "Yes, install").** `hireskit/hk.sh` (repo
  `sw/g3cpu/tests/hireskit/`: waits until no JIT chain runs, then `hires_install.sh` under board.lock, then the kit
  smoke) on both boards at 16:37: `_Computer/MacG3.rbf` and `main/MacG3_add5ee0.rbf` = **`b8db5f20`** (main ff4d211,
  RTL add5ee0; `docs/hires.md`); kit MGLs `main/macg3_main_*.mgl` name `macg3/main/MacG3_add5ee0`. md5 checked on the
  Mac and both boards. Firmware, g3disk, run_main.sh, mmidle.so, macg3_net, `MacG3.txt` unchanged; `main/MacG3_c833ec0.rbf`
  (a122f61c) kept. Neither board has a saved `config/MacG3.CFG`, so the OSD monitor is the default 13" RGB 640x480
  (status 0). Backups: `backup/MacG3_a122f61c.rbf`, `backup/mgl_c833ec0/`, README line. Undo: copy those back. Kit
  smoke (SECS=240, `hireskit/smoke_*.out`): MiSTer1 9.2.2 (fw j5 `343e0c41`) Finder 107 s (j5 kit check 102 s),
  Shut Down 21 s; MiSTer2 8.6 (j5) Finder 47 s (47), Shut Down 20 s; OS X Shut Down 31 s (31), run with fw m3
  `103f71ab`, which the coordinator installed at 16:42 between the 8.6 and OS X runs. All AXI errors 0, core #1 STOPPED.
- **2026-12-06: JIT speed round 10, j5, in the standard kit (both boards, user OK "Merge and install").** `main/jitrom.bin`
  **`343e0c41`** (i3 + jit/0234-0236, main eb34ba1), backup `main/jitrom_d345895f.bin`; `main/jitromls_j5.bin` `3afd8313`;
  `jr/boot_lockstep.sh` `84f52393` (default `jitromls_j5.bin`; old `jr/boot_lockstep_i3.sh`). Kit check (SECS=240,
  `main/jr/kitcheck/j5_*.out`): MiSTer1 9.2.2 Finder 102 s (i3 105), Shut Down 20 s; MiSTer2 8.6 Finder 47 s (i3 49),
  Shut Down 21 s; OS X Shut Down 31 s (i3 31); all AXI errors 0, core #1 STOPPED. (A/B vs i3: 9.2.2 -0.89 %, 8.6 flat.)
- **2026-12-06: JIT speed round 9, i3, in the standard kit (both boards, user OK "Merge and install").** `main/jitrom.bin`
  **`d345895f`** (h8 + jit/0231-0233, main b896eb8), backup `main/jitrom_b2d8dba4.bin`; `main/jitromls_i3.bin` `61da71a9`;
  `jr/boot_lockstep.sh` `8b58d7d9` (default `jitromls_i3.bin`; old `jr/boot_lockstep.sh.h8`). Kit check (SECS=240,
  `main/jr/kitcheck/i3_*.out`): MiSTer1 9.2.2 Finder 105 s (h8 114), Shut Down 20 s; MiSTer2 8.6 Finder 49 s (h8 49),
  Shut Down 21 s; OS X Shut Down 31 s (h8 36); all AXI errors 0, core #1 STOPPED. (A/B vs h8: 9.2.2 -7.9 %, 8.6 -6.5 %;
  vs g3 -10.7 % / -8.3 %; OS X Dock earlier, Shut Down 31 vs 36 s.)
- **2026-12-06: JIT speed round 8, h8, in the standard kit (both boards, user OK "Merge and install").** `main/jitrom.bin`
  **`b2d8dba4`** (g3 + jit/0230, main b0a851f), backup `main/jitrom_2c6f85ff.bin`; `main/jitromls_h8.bin` `96a26dc3`;
  `jr/boot_lockstep.sh` `ff8ce600` (old `jr/boot_lockstep_g3.sh`). Kit check (`main/jr/kitcheck/h8_*.out`): MiSTer1 9.2.2
  Finder 114 s (g3 118), MiSTer2 8.6 Finder 49 s (g3 52); both ran with the default SECS=3600 by mistake and were ended
  by TERM at ~440 s (run_main's trap: clean guest Shut Down 20-21 s, AXI errors 0). OS X (SECS=600): clean Shut Down 36 s, AXI
  errors 0, core #1 STOPPED. Kit checks from now on: SECS=240 (user, 2026-12-06). (A/B: 9.2.2 -3.0 %, 8.6 -2.0 %, OS X flat.)
- **2026-12-05: JIT speed round 7, g3, in the standard kit (both boards, user OK "Merge and install").** `main/jitrom.bin`
  **`2c6f85ff`** (e3 + jit/0227-0229, main 82cdb4b), backup `main/jitrom_658bad01.bin`; `main/jitromls_g3.bin` `fb40f96b`;
  `jr/boot_lockstep.sh` `6d409ff4` (old `jr/boot_lockstep.sh.e3`). Kit check (plain defaults, `main/jr/kitcheck/g3_*.out`):
  MiSTer1 9.2.2 Finder 118 s (e3 122), Shut Down 21 s; MiSTer2 8.6 Finder 52 s (e3 53), Shut Down 21 s; OS X 600 s run,
  Shut Down 36 s. AXI errors 0, clean Cuda POWER_DOWN, core #1 STOPPED. (A/B: 9.2.2 -5.0 %, 8.6 -3.8 %, OS X flat.)
- **2026-12-05: JIT speed round 6, e3, in the standard kit (both boards, user OK "Merge and install").** `main/jitrom.bin`
  **`658bad01`** (c1 + jit/0224-0226, main f4a3d2a), backup `main/jitrom_e8a6a9fc.bin`; `main/jitromls_e3.bin` `adf2d9eb`;
  `jr/boot_lockstep.sh` `5f5c3409` (old `jr/boot_lockstep.sh.c1`). Kit check (plain defaults, `main/jr/kitcheck/e3_*.out`):
  MiSTer1 9.2.2 Finder 122 s (5 s ticks; c1 122), Shut Down 21 s; MiSTer2 8.6 (template NVRAM) Finder 53 s, Shut Down 21 s;
  OS X 600 s run, Shut Down 36 s. AXI errors 0, clean Cuda POWER_DOWN, core #1 STOPPED. (A/B: 9.2.2 and 8.6 flat, OS X Dock
  ~14 s earlier.)
- **2026-12-05: JIT speed round 5, c1, in the standard kit (both boards, user OK "Merge and install").** `main/jitrom.bin`
  **`e8a6a9fc`** (b3 + jit/0219-0223, main e6d8faa), backup `main/jitrom_9ccb9028.bin`; `main/jitromls_c1.bin` `7957c15a`;
  `jr/boot_lockstep.sh` `894288cd` (old `jr/boot_lockstep.sh.b3`). Kit check (core `a122f61c`, run_main `e9582234`, plain
  defaults, `main/jr/kitcheck/c1_*.out`): MiSTer1 9.2.2 Finder 122 s (5 s ticks; b3 128; A/B FINDER2 117.8 -> 111.8 s),
  Shut Down 21 s; MiSTer2 8.6 (template NVRAM) Finder 53 s, Shut Down 20 s. AXI errors 0, clean Cuda POWER_DOWN, core #1
  STOPPED.
  OS X on MiSTer2 (coordinator, `main/jr/kitcheck/c1_osx.out`, 600 s run): clean Shut Down 35 s (b3 41 s), AXI errors 0,
  network tx 25 / rx 4238 no errors.
- **2026-12-04: JIT speed round 4, b3, in the standard kit (both boards, user OK "Merge and install").** `main/jitrom.bin`
  **`9ccb9028`** (a8 + jit/0216-0218, main 10cd5ce), backup `main/jitrom_54ea3df3.bin`; `main/jitromls_b3.bin` `9566c5d1`;
  `jr/boot_lockstep.sh` `a40dc9e6` (old `jr/boot_lockstep.sh.a8`). Kit check (core `a122f61c`, run_main `e9582234`, plain
  defaults, `main/jr/kitcheck/b3_*.out`): MiSTer1 9.2.2 Finder 128 s (5 s ticks; A/B FINDER2 122.4 -> 118.0 s), Shut Down
  21 s; MiSTer2 8.6 (template NVRAM) Finder 53 s, Shut Down 21 s. AXI errors 0, clean Cuda POWER_DOWN, core #1 STOPPED.
- **2026-12-04: JIT speed round 3, a8, in the standard kit (both boards, user OK "Yes, install a8").** `main/jitrom.bin`
  **`54ea3df3`** (c4 + jit/0210-0215, main 39170fe), backup `main/jitrom_fda60a55.bin`; `main/jitromls_a8.bin` `d29b8473`;
  `jr/boot_lockstep.sh` `4b217dbd` (old `jr/boot_lockstep.sh.c4`). Kit check (core `a122f61c`, run_main `e9582234`, plain
  defaults, `s3/r/kitcheck_*.out`): MiSTer1 9.2.2 Finder 128 s (c4 154 s), Shut Down 26 s; MiSTer2 8.6 (template NVRAM)
  Finder 59 s (c4 64 s), Shut Down 21 s. AXI errors 0, clean Cuda POWER_DOWN.
- **2026-12-04: JIT tlbie fix c4 in the standard kit (both boards, user OK "Merge and install").** `main/jitrom.bin`
  **`fda60a55`** (jit/0199, main 94658a6/98a9e1d), backup `main/jitrom_885d553e.bin`; `main/jitromls_c4.bin`
  `4bd8e53e`; `jr/boot_lockstep.sh` `815d2539` (old `jr/boot_lockstep_077806cb.sh`). Kit check on the full kit
  (core `a122f61c`, fw `fda60a55`, run_main `e9582234`, plain defaults, `main/jr/kitcheck/c4_*.out`): MiSTer1 9.2.2
  Finder 154 s, Shut Down 26 s; MiSTer2 8.6 Finder 64 s, Shut Down 21 s; OS X 600 s run, Shut Down 41 s, network
  tx 29 / rx 7343 no errors. All: AXI errors 0, clean Cuda POWER_DOWN.
- **2026-12-04: Rage Pro cursor top-edge fix in the standard kit (both boards, user OK "Yes, all three").**
  `rpline/rpcur_install.sh` (repo `sw/g3cpu/tests/rpline/rpcur_install.sh`, `7b47875b`) under board.lock, MiSTer2
  09:44, MiSTer1 09:47: `_Computer/MacG3.rbf` and `main/MacG3_c833ec0.rbf` = **`a122f61c`** (48501ecf RTL +
  `ragepro_crtc.v` c833ec0: the cursor row index ignores `CUR_VERT_OFF`; removes 8.6's white line under the pointer
  at the top edge); kit MGLs `main/macg3_main_*.mgl` name `macg3/main/MacG3_c833ec0`. Firmware, g3disk, run_main.sh,
  mmidle.so, macg3_net unchanged; `main/MacG3_bbb1504.rbf` (48501ecf) kept for other folders' MGLs. Backups:
  `backup/MacG3_48501ecf.rbf`, `backup/mgl_bbb1504/`, README line. Undo: copy those back.
- **2026-12-04: Main_MiSTer idle shim in the standard kit (both boards, user OK "Yes, install").** Under board.lock,
  kit `main/run_main.sh` checked = `d34c658e` first: `main/run_main.sh` **`e9582234`** (**`MMIDLE=20` default**,
  `MMIDLE=0` = off) and `main/mmidle.so` **`b0547a75`** (`sw/g3cpu/tools/mmprobe/mmidle.c` v2, linaro 6.5 build on
  the box). Before the core load (core #1 stopped) `run_main.sh` restarts the stock Main_MiSTer with the same
  arguments under `LD_PRELOAD=main/mmidle.so MMIDLE_MS=20`; that Main_MiSTer stays after the run (inert on other
  cores; restart it or the board for stock). The Main_MiSTer binary itself is unchanged. 9.2.2 −6.5 s, OS X menu bar
  ~−12 s, 8.6 0 (`docs/main_mister.md`). Backup `backup/mmidle_20261204/run_main.sh` (`d34c658e`); undo = copy it
  back and restart Main_MiSTer.
- **2026-12-03: disk data through DDR in the standard kit (both boards, user OK "Yes, install DDR").** `ddrinstall.sh`
  (repo `sw/g3cpu/tests/ddr_install.sh`, `49e28ad5`) under board.lock at 12:32: `_Computer/MacG3.rbf` and
  `main/MacG3_bbb1504.rbf` = **`48501ecf`** (main 5eea18b: eae4966 RTL + disk DDR block engine, seam v3.9, DDR buffer
  PA `0x3A000000`); kit MGLs `main/macg3_main_*.mgl` name `macg3/main/MacG3_bbb1504`; `main/g3disk` `e7f62edb`
  (`--ddr`, spin 100 ms); `main/run_main.sh` `d34c658e` (**`DISK=ddr` default**, `DISK=hps` = old hps_io path; older
  cores fall back to hps_io with a log line). Backups in `backup/`: `MacG3_5da5003c.rbf`, `mgl_eae4966/`,
  `run_main_036f1285.sh`, `g3disk.pre_ddr`, README line. Kit checks (fw j6 `afa94aca`, NET=1, logs
  `main/jr/kitcheck/ddr_*.out`): MiSTer1 9.2.2 Finder **162 s** (166 before), Shut Down 26 s, 11,661 DDR copies;
  MiSTer2 8.6 Finder **64 s**, Shut Down 21 s; OS X (`BARGS=-v`) boots and shuts down cleanly (41 s), 21,409 copies,
  net tx 46 / rx 4398. AXI errors 0 and derr 0 in all three.
- **2026-12-02: standard core updated to `8e190970` (`fd5a86eff`, SWIM3 floppy, main 7cb69d5)** on both boards as
  `_Computer/MacG3.rbf` (`main/fd/fd_install.sh`, under `board.lock`, no core loaded; md5 checked after the copy;
  previous `8b78b09d` in `macg3/backup/MacG3_8b78b09d.rbf`, line in `backup/README.txt`). Adds the SWIM3 floppy
  (`rtl/swim3.v`, OSD slot 3 `SC3,IMGDSK,Floppy (1.44 MB)`): pick a raw 1.44 MB `.img`/`.dsk` in the OSD and it mounts in
  the Finder; Finder Cmd-E, OSD Backspace (eject) and OSD swap with a disk mounted work. Box fit 27,153 ALMs (65 %),
  setup ≥ +0.099 ns (emu), hold ≥ +0.249 ns. Tests (`docs/swim3.md` §6): 8.6 OSD swap 7/7 + fsck OK (MiSTer2), 9.2.2
  floppy + clean Shut Down (MiSTer1), 8.6 floppy, OS X boot + Shut Down. Kit switched the same day (07:34, user OK):
  `macg3_main_*.mgl` (used by `run_main.sh`) now name `macg3/main/MacG3_fd5a86eff` (8e190970, copy in `main/`); old
  MGLs in `macg3/backup/mgl_0a009f2/`, `MacG3_0a009f2.rbf` left in `main/` for rollback (copy the MGLs back). Kit
  boots on it: MiSTer1 9.2.2 Finder 171 s, derr 0; MiSTer2 8.6 Finder 89 s + clean Shut Down. Not a core
  regression: 8.6 boots on MiSTer2 that day (all `nvram_ab_false`, no RESTORE, all with one `retry-cr` at OF) ran
  66-90 s with no pattern by core or drive state: kit fd5a86eff empty drive 89/90/73 s, with `FLOPPY=` 73 s, old
  core 0a009f2 79 s, bmac-net cores 73/83 s, swim3 runs (floppy in) 66-67 s (logs `main/jr/kitcheck/`, `net/r86_*`). `run_main.sh FLOPPY=<image>` now works from the kit.
- **2026-12-02: BMac Ethernet in the standard kit (MiSTer1; user OK "Install it on mister1").** Core `5da5003c` (main
  eae4966 = fd5a86eff + BMac, `docs/phase2.md` §13; box fit 27,669 ALMs (66 %), emu setup +0.410 ns, hold +0.255) as
  `_Computer/MacG3.rbf` and `main/MacG3_eae4966.rbf`, kit MGLs → `MacG3_eae4966`, `main/macg3_net` `20cf317d`,
  `main/run_main.sh` `036f1285` (`NET=1` default, user "Yes, on"; `NET=0` = no cable), via `net/netinstall.sh` under
  `board.lock` (temp copy + md5 + rename; backups `backup/MacG3_8e190970.rbf`, `backup/mgl_fd5a86eff/`,
  `backup/run_main_309d59d7.sh`, `backup/README.txt` line). Kit check: plain 9.2.2 (NET=1) Finder 182 s, DHCP lease
  192.168.1.152, ping from the LAN 10/10, clean Shut Down; `NET=0` Finder 171 s, "no cable", BMac link bit 0, clean Shut
  Down; eth0/ssh fine throughout. (182 vs 171 s is one pair; earlier net-core 9.2.2 boots gave 176-178 s: an A/B to see
  whether the daemon's polling costs the hps_io disk path anything is still to do.) MiSTer2 installed 09:35 (the
  coordinator, user "Run it here", same `netinstall.sh`, same md5s). MiSTer2 kit check (NET=1 default): 8.6 Finder
  72 s, clean Shut Down (8.6 sends no frames: its Open Transport is not on Ethernet); OS X on the patched shared image:
  BMacEnet up at 84 s, DHCP at 154 s, lease 192.168.1.5, ping 10/10, clean Shut Down (36 s); eth0/ssh fine. Before the
  install, the patched image also booted on the fd5a86eff kit core (no BMac) to a clean Shut Down.
- **2026-12-02: `MacOSPuma2.img` + `.pristine` (MiSTer2) got a Built-in Ethernet / DHCP network service** (user OK):
  the stock image had none (installed while the port was dead), so OS X never started DHCP. In-place patch of the one
  file (row above), md5s `6cf42b8a` / `7ca459ff`.
- **2026-12-01: kit firmware updated to `2aac6100` (tc2) + lock-step `112d8cef` (tc2 + jit/0178) + `run_main.sh` `309d59d7`**
  (main a7ed075 + 1bbcf4e, user OK). tc2 A/B vs id1: OS X menu bar 318-333 -> 258-273 s, Dock 378-393 -> 288-303 s, Shut Down
  41 -> 36 s; 8.6 Finder 80/79 vs 80/80; 9.2.2 176/171 vs 172/171. Lock-step tc2 8.6 100 M clean; tc2ls 9.2.2 600 s clean and
  parks STOPPED on `g3core stop` (no stale RUNNING). Install `main/jr/inst_tc2ls/fw_install_tc2ls.sh` under `board.lock`, md5
  checked; MiSTer1 20:49, MiSTer2 21:18. Old files `backup/jitrom_87572361.bin`, `backup/run_main_a3acdd70.sh`, `backup/README.txt` line.
- **2026-12-01: kit firmware updated to `87572361` (id1 = ox1 + IDE1 empty-bus fix, branch `claude/blissful-austin-d09d32`)**
  on both boards (MiSTer1 first; MiSTer2 was offline, installed with the same script at 07:07 when it came back). The
  empty IDE1 channel no longer soaks up 12.7 M accesses before OF `ok` on the OS X path: **OS X OF ok 35 → 6 s**, menu
  bar / Dock after ok 339/401 vs kit 341/403 s, 8.6 80 s and 9.2.2 171 s unchanged (docs/jit_j5.md §16); `--cfg 0xac=1`
  turns the fix off. `check_series` 0 offset/fuzz, lock-step `jitromls_id1` `e8a3be4f` 100 M clean on 9.2.2 + 8.6.
  Install `main/jr/fw_install_id1.sh` under `board.lock`, md5 checked: `main/jitrom.bin` `87572361`,
  `main/jitromls_id1.bin` `e8a3be4f`; old fw `backup/jitrom_e27ef4e0.bin` with a `backup/README.txt` line.
- **2026-11-30: kit firmware updated to `e27ef4e0` (ox1 = rg6 + jit/0175, branch `claude/suspicious-proskuriakova-7ce0c4`)**
  on both boards: page creation purges soft-TLB write entries only from the tables `jitcTlbFillW` gave one for that
  page (was a 272 KB scan of all 17 tables per new client page, 14–16 % of core #1 late in the OS X boot;
  docs/jit_j5.md §15). `check_series` 0 offset/fuzz, 11/11 + bcl/div/smc, J1-U 364, FPU 60000/0, 79 JIT warnings;
  lock-step clean 100 M on 9.2.2 (MiSTer1) and 8.6 (MiSTer2). A/B vs kit c60f9084 (warm OS X boots, no restore,
  `main/jr/ox/chain.log`): **OS X menu bar 370–372 → 340 s, Dock 433–434 → 386–401 s** (s after OF `ok`); MiSTer1 9.2.2
  171–172 vs 171 s, MiSTer2 8.6 `nv/vB1_10.bin` 80 vs 80 s; all clean Shut Down. Install `main/jr/fw_install_ox1.sh`
  under `board.lock`, md5 checked: `main/jitrom.bin` `e27ef4e0`, `main/jitromls_ox1.bin` `92d3a801`; old fw
  `backup/jitrom_c60f9084.bin` with a `backup/README.txt` line. `run_main.sh` unchanged.
- **2026-11-30: kit firmware updated to `c60f9084` (rg6 = jit/0165–0174, branch `claude/jit-retrans-gap-ae3d3c`, merged
  through `claude/epic-proskuriakova-d2c4e9`)** on both boards: + jit/0172 (no debug-log calls with logging off), 0173
  (profiling counters only), 0174 (on a page an SMC/icbi drop has hit, an untranslated entry is interpreted for its
  first 8 arrivals, then translated; mailbox cfg `0xA8` = N + 1, bit 31 = every RAM page; docs/jit_j5.md §14). Box
  rebuild from the merge branch (`~/Development/MacG3-mg`, `~/w/mg1`) equals the tested rg6 binaries once the
  `__FILE__` build path is substituted; `check_series` 0 offset/fuzz, 11/11 + bcl/div/smc, J1-U 364, FPU 60000/0, 79
  JIT warnings; Linux JIT diff set 60/60 + SMC ELF. A/B vs kit c120a8c7 (`main/jr/chain.log`, ABBA, one `board.lock`
  per boot, clean Shut Down each): **MiSTer2 8.6 `nv/vB1_10.bin` kit 100–101 vs rg6 80 s ×4; MiSTer1 9.2.2 kit
  181–182 vs rg6 171–176 s**; OS X rg6 906 s run + clean Shut Down; lock-step clean 100 M on 8.6 and 9.2.2. Install
  `main/jr/inst.sh` under `board.lock`, md5 checked: `main/jitrom.bin` `c60f9084`, `main/jitromls_rg6.bin` `ce361cb7`;
  old fw `backup/jitrom_c120a8c7.bin` (c120a8c7) with a `backup/README.txt` line. Sanity boots of the installed kit fw:
  MiSTer1 9.2.2 (kit `run_main.sh`) Finder **171 s**, clean Shut Down; MiSTer2 8.6 vB1_10 Finder 97 s in a boot that
  overlapped another session's unlocked SCSI image copy on the same SD card (`sc_copy.md5` written mid-boot),
  rerun alone (16:32, `jr/kit_rg6_86b`) **80 s**, clean Shut Down. `run_main.sh` unchanged.
- **2026-11-30: RESTORE=1 death closed, `run_main.sh` hardened; powertest pointer fixed (branch
  `claude/zealous-jepsen-0e9b9c`).**
  *RESTORE=1 death.* The only one (2026-11-28 09:57, §1a above, `progress.md`) had an **8.6 guest still running on
  core #1** through the 4 GB copy, followed by a core load (old script: no `g3core stop`); the identical copy with
  no guest survived, and every `RESTORE=1` since the 11-28 fix (guest stopped first) passed. Reprogramming the FPGA
  under a running core #1 takes away the H2F/LW bridges it is using mid-access (as with the Menu core, §2). Memory is
  not the cause: repro `main/kit/rs/r1.sh` (MiSTer2, `board.lock`): dmesg + `/tmp/messages*` saved first, memory
  every 5 s to `/media/fat` (`kit/rs/mem1.log`), 4 GB `MacOSPuma2.img` copy, md5 `2730464b…` OK, core load with core
  #1 stopped, then a full `OS=86 RESTORE=1` run (restore 121 s, Finder 66 s, clean Shut Down 21 s): MemAvailable
  **≥ 457 MB** throughout (the page cache fills to ~390 MB of clean pages and recycles; Dirty/Writeback ≤ 0.4 MB:
  both USB and SD are exFAT mounted `sync`), `/tmp` 376 KB, no OOM or kernel warnings. Facts for the next time:
  `kernel.panic = 0` (a panic hangs, no reboot), no pstore, `/dev/watchdog` unused, syslog only in RAM
  (`/tmp/messages`), `vm.min_free_kbytes` 2833. `/tmp` is a 246 MB RAM tmpfs on a 491 MB board without swap: dumps
  left there (257 MB once) pin RAM. `run_main.sh` now: exits if core #1 is still RUNNING after `g3core stop` (no
  copy, no core load); lists `/tmp`'s biggest entries when `/tmp` > 64 MB or MemAvailable < 160 MB and then refuses
  `RESTORE=1`; copies in place with `dd bs=4M conv=notrunc,fsync` (no truncate + re-allocation of 4 GB of clusters;
  a first try with `nice 10` + `iflag=direct` took 781 s for 4 GB vs ~680 s for `cp`: Main_MiSTer busy-loops at nice
  0 on the one Linux CPU); `logs/restore_<date>.log` has memory every 10 s and the dmesg tail before/after.
  *powertest pointer.* `macg3_mouse.py` found the pointer only by its arrow bitmap; after a Restart the Finder shows the
  busy cursor for a while (start-up items), so `goto` exited with the button still held for the menu drag and the
  Special menu stayed open (2026-11-25, finished by hand twice). Now the pointer comes from the guest's `Mouse` global
  (0x830, `memdump` of low memory; equal to the screenshot match, (15, 15) on both OSes), the menu state from
  `TheMenu` (0xA26, 260 = Special), the item's highlight is checked before the release and the menu's close after it,
  a press handled late (menu opens sticky after the release) is closed with Escape and retried, and any exit releases
  the button. Special menu per OS: 9.2.2 title x 245, items Sleep/Restart/Shut Down y 103/119/135; 8.6 (no Window
  menu, no Burn CD) x 182, y 87/103/119 (`--os`, default from the board's `/tmp/macg3_guest`). Kit default now
  `macg3/main` + `./g3core`; the PRAM dump goes to the kit dir, not board `/tmp`. Results: MiSTer1 9.2.2 (`main/kit/mp`,
  `run_main.sh` `OS=922`) **3/3 PASS unattended**: Restart → reboot 25 / 36 / 86 s (the Restart dialog waits while
  the Finder is busy; run 2 needed 6 retries of the menu press), PRAM/RTC kept, boot 2 from `nvram_922.bin`, Finder
  back 243 / 712 / 290 s after Restart, Shut Down after 0 / 0 / 2 busy retries → POWER_DOWN in 5–20 s, screen blank,
  core #1 STOPPED. Run 2's 712 s: `finder` wanted CurApName = Finder in two reads 20 s apart, but CurApName is the
  *current* process (swapped on each context switch), so busy background start-up apps hid the Finder; now the
  Finder is asked for once (up to 4 reads) and the settle check only wants the menu bar (run 3: 290 s). MiSTer2 8.6
  (`OS=86`) **2/2 PASS**: Restart → reboot 20 s, Finder back 93 s, Shut Down → POWER_DOWN 5 s, no retries.
  Gotcha: an 8.6 powertest saves `nvram_86.bin` (Restart + Shut Down, `NVSAVE=1`), which makes later 8.6 boots slow
  (xPRAM 0xB1, below); both were moved to `main/kit/mp/nvram_86.bin.from_powertest*` so 8.6 boots from the template
  again. Restore copy speed (MiSTer2, 665 MB `macos86_scsi.img`, `kit/rs/r2.sh`): `dd bs=4M conv=notrunc,fsync`
  **84 s**, `cp` 96 s, `nice 10 dd bs=1M iflag=direct` 121 s; md5 equal. Kit `run_main.sh` `4bf8db3a` → **`a3acdd70`**
  on both boards (old in `macg3/backup/run_main.sh.4bf8db3a`, `backup/README.txt` line, `main/kit/inst/`). The
  installed copy is the one the powertest runs used (no `RESTORE`); its `RESTORE=1` copy command ran standalone (r2),
  the full `RESTORE=1` path ran with the earlier `nice`/`iflag=direct` variant (r1).

- **2026-12-13 MiSTer2 disk tidy-up (user OK, user-testing session):** test copies and old backups moved (rename,
  same exFAT disk, nothing deleted) from `/media/usb0/games/MacG3/` into `/media/usb0/games/MacG3/old/` (54 GB):
  `MacOSPuma.img` + `.pristine`, `MacOSPuma2_hires/_osdfu/_prof.img`, `macos922_osd.img`, `macos86_osd.img`,
  `macos86_hires.img`, `macos86_full.img`, `macos86_scsi.img.pre_speedometer/.pre_ati/.pristine.pre_ati`,
  `macos86_r3d.img` + `.pristine`, `macos86_r3d_arm/_arm2/_arm3/_ctl.img` (ragepro-3d-rave test copies), `fdosd/`.
  Left in place: `MacOSPuma2.img` + `.pristine` (OS X kit), `macos86_scsi.img` + `.pristine` (8.6 kit),
  `macos86_full_speedo.img` (user's 8.6 disk) + `macos86_full.img.pristine`, CDs `puma101.iso`,
  `Mac-OS-8.6-apm.iso`, `Mac-OS-9.2.2.iso`, `OS10.1_Developer_Tools.iso` (user's), `fd/`, `speedo/`. Scripts or MGLs
  that name a moved image (e.g. `tests/osdfu/*.mgl`, `osxprof/tb1.sh`, r3d jobs) now need `old/` in the path.

## 2. What core #1 needs

- **Carve-out:** nothing to configure. The stock MiSTer cmdline `mem=511M memmap=513M$511M` gives Linux
  0–0x1FEFFFFF only, and 0x1FF00000–0x3FFFFFFF is left to the FPGA and Main. Core #1 uses 0x24000000–0x39FFFFFF
  (`sw/g3cpu/platform/baremetal/memmap.h`): firmware 0x24000000 (4 MB), page tables 0x24400000, heap
  0x24500000 (43 MB; 27 MB before jit/0176), ROM copy 0x27000000 (8 MB), control/boot-state/NVRAM pages
  0x27800000–0x27803FFF, mailbox 0x27F00000 (64 KB, uncached), guest RAM 0x28000000 (64 MB default, up to
  256 MB), JIT translation cache 0x38000000 (32 MB, jit/0176; was 0x26000000 16 MB). `/dev/g3mem` maps guest RAM write-back cacheable (default `phys=0x28000000 size=64M`; the Phase 3 Linux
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

**Second image** (2026-11-24 evening, user's fresh QEMU **g3beige**/OpenBIOS install,
`/Volumes/Home/nigelshearman/Development/qemu/puma.img`): raw 4 GiB (md5 `2730464bbff1d86b0730e9bb77e57456`), on MiSTer2 as
`/media/usb0/games/MacG3/MacOSPuma2.img` + `.pristine` (md5 checked at both ends), MGLs `macg3_puma2.mgl` (SCSI ID 0) /
`macg3_puma2_ata.mgl` (IDE0), `run_puma.sh` with `IMG=…`. Differences from MacOSPuma.img: raw, not QCOW2; 4 GiB, not 10 GiB;
APM has a 128 MB `Apple_Free` first, so the volume is **partition 3** (block 262208); **plain HFS+**, no HFS wrapper. Same
10.1 build 5G64 and the same Old World boot-code fields (lgBootStart 0x1900, bootSize 0xB4000, bootAddr 0x01C00000,
bootEntry 0x01C00510, raw Mach-O BootX), so QEMU's OpenBIOS boots it through the APM boot code. macOS mounted the
volume read-write after the install (`.DS_Store`, `.fseventsd` dated 19:06). Result: **the same wall**, nothing differs:
- SCSI ID 0, `boot scsi-int/sd@0:3 -v`: OF never returns; after 180 s, 0 hps_io requests, disk DMA flat (0x195C8),
  MMIO_TMO 0 (so not 63 ms bridge timeouts), guest 0x01C00000 still zero.
- IDE0: OF's `disk` node has only `name`; `open-dev ide0/disk@0[,0]:3` returns 0; `boot ide0/disk@0:3 -v` prints
  `can't OPEN: ide0/disk@0:3` and returns to `ok`; ATA_CNT stays 2, hps_io requests 0.
Neither layout gives OF another way to load BootX: both rely on OF reading the APM boot-code blocks through its
own disk driver.

**MESH cause found** (board ring trace, MiSTer2, firmware `p922/bs/jitrom_romwr.bin` `fac6cf79` + `--cfg 0xa0=1`; the
J5 kit firmware does not log): OF's `open` arbitrates, selects ID 0, sends START STOP UNIT (`1B 01 00 00 01 00`); the
target goes to STATUS; OF then writes **count 0** and Status (seq 4). `rtl/mesh.v` moved `count` bytes, so it raised
CMD_DONE with nothing moved, the phase stayed STATUS and OF retried every ~0.5 ms forever. DingusPPC's
`RCV_STATUS`/`RCV_MESSAGE` move one byte whatever the count. Fix d2bca23: count 0 = 1 byte for Status/MessageIn;
tb 297/297, the new count-0 check fails on the old RTL. **Paused here (user, 2026-11-24): not yet run on a board.**
Core with the fix compiled on the box in `~/Development/MacG3-mesh/fpga` (this branch = main + fix); its rbf is kept
there, not copied to a board. To resume: copy it to MiSTer2 as `macg3/puma/MacG3_mesh.rbf`, point `macg3_puma2.mgl`'s
`<rbf>` at it, run `run_puma.sh` with `IMG=…MacOSPuma2.img MGL=macg3_puma2.mgl BOOTDEV=scsi-int/sd@0:3`, expect
hps_io requests > 0 and BootX at guest 0x01C00000. IDE0 is still open (OF's POST ATA probe gives up after 2 accesses;
the ring doesn't cover IDE).

**Board runs with the fixes** (2026-11-24/25, user OK via coordinator; MiSTer2, fw `jitrom_romwr.bin` + ring,
`MacOSPuma2.img` restored from `.pristine` before the first run and unwritten since: 0 hps_io requests in every run).
Cores built in box `~/Development/MacG3-mesh/fpga`, deployed under new names in `/media/fat/macg3/puma/` with their
own MGLs (`_Computer/MacG3.rbf` untouched on both boards):

| Core | Change | Fit | clk_sys / HDMI / worst hold | rbf | OF `boot scsi-int/sd@0:3 -v` |
|---|---|---|---|---|---|
| `MacG3_mesh.rbf` (`macg3_puma2_mesh.mgl`) | d2bca23 count 0 = 1 byte for Status/MessageIn | 24,001 ALMs | +0.944 / +0.237 / +0.252 ns | `a0df4565` | status byte read; then BusFree from MESSAGE IN → phase-mismatch exception → `RESETing SCSI bus`, retry loops |
| `MacG3_mesh2.rbf` (`macg3_puma2_mesh2.mgl`) | + 8a24bcf BusFree in MESSAGE IN releases the target without MessageIn | 23,917 ALMs | +0.534 / +0.749 / +0.224 ns | `8febfe61` | START STOP UNIT completes cleanly (no bus reset); READ CAPACITY (`25`, 10-byte CDB) → target in DATA IN (bs0 `21`); OF never starts a data transfer (no DBDMA CommandPtr write, no DataIn), issues Status (count 0) → phase mismatch (intr 3), loops every ~0.5 ms; BootX not loaded |

**DingusPPC is not a reference here**: upstream `dingusdev/dingusppc` (ba622015, built in the scratchpad with a MESH
register trace) with the same ROM (`b8612cc3`), `pmg3dt`, the Puma2 image on MESH and our NVRAM (+ `boot-device
scsi-int/sd@0:3`) polls the FIFO count 2.4 M times after Status (its FIFO stays empty), its BusFree from MESSAGE IN also
raises an exception (`RESETing SCSI bus`), and its disk model aborts at READ CAPACITY (`ScsiHD2,0: unhandled phase 2 in
xfer_data()`). We are past both of its failure points. Open question: why OF 2.0f1 skips the data phase of READ CAPACITY.
Ideas: OF may expect DBDMA set up some other way (ring logs only ch 0 at `F3008000`); a real MESH may finish the
Command sequence differently (e.g. stay in COMMAND or report via the exception/error registers, which the ring logs only
on change); OF's FCode MESH driver (in the ROM) needs reading to see what it expects after Command.

**OF's own drivers read at the `ok` prompt** (2026-11-25, `see` / `(see)` over ttyS1 with `ofq.sh`; headerless words
show as `^-xxxxxx` = their xt, so `-7CA798 (see)` decompiles one and `<xt> execute` runs it):

- **MESH (`scsi-int`)**: `do-cmd` sends the CDB, then loops while bus status 0 has REQ|ACK (`30 and`) and dispatches on
  `bs0 & 7` (`^-7CA798` = `bs1<<8 | bs0`, mask word = 7): **`2 of`** → DMA DataIn `86`/DataOut `85` (or Status if no data),
  `3 of` → Status, `7 of` → MessageIn, `0 of`/`1 of` → Status. On the standard encoding (Linux `mesh.h`, DingusPPC, our
  RTL: IO=1, CD=2, MSG=4) 2 is COMMAND and DATA IN is 1, so OF's MESH driver cannot do a data-in command such as READ
  CAPACITY. Unless a real MESH reports phases differently, OF 2.0f1 cannot boot from SCSI at all. That fits Apple's own
  requirement for Mac OS X on a Beige G3, as remembered here and not checked against a source: internal **ATA** master,
  first 8 GB. The two MESH fixes (d2bca23, 8a24bcf) still match DingusPPC and pass tb; keep them.
- **IDE (`ide0`, heathrow-ata)**, image `MacOSPuma2.img` on IDE0 (`macg3_puma2_ata.mgl`):
  1. `probe-bus` only runs `identify-bus` (and loads the `ata-disk` FCode into the `disk` node) when the first 3
     characters of **`boot-device` are `ide`**; with `/AAPL,ROM` it creates a bare `disk` node (name only), hence the
     2-access probe and `can't OPEN` before. Fix: NVRAM with `boot-device ide0/disk@0:3`:
     `nvram_gen.py -i sw/g3cpu/tools/nvram_ab_false.bin --var boot-device=ide0/disk@0:3 -o nvram_ide.bin` (on MiSTer2 as
     `macg3/puma/nvram_ide.bin`; `run_puma.sh NVRAM=nvram_ide.bin`). Then POST probes for ~30 s (OF `ok` after 35 s),
     ATA_CNT 2 → 10, and the node is `disk@0,0 [ata-disk]`, `device_type block`, with open/read-blocks/load/... methods;
     task file after probe: status 0x50 (DRDY|DSC), error 01.
  2. The `ata-disk` `open` starts with `my-unit swap " set-device-id" $call-parent`, but heathrow-ata has **no
     `set-device-id`** (it has `set-drive-select ( drive -- )`). A shim `dev ide0 : set-device-id set-drive-select drop 0 ;`
     works when called by hand (`$call-method`), as does `reset-ata-bus` (2 ATA accesses).
  3. Still `can't OPEN`: with marker wrappers, `ide0`'s `open` runs and returns true, but the disk's `open` is never
     called (no ATA access at all), with or without a `reg` (0,0) property added to the disk node. Not understood yet
     (path resolution / instance creation for this probe-made node). Apple's OS X installer writes `nvramrc` patches for
     OF 2.0f1 on the Beige G3 (a QEMU-installed image has none); these most likely cover 2 and 3, so the next step is to
     get that patch text (from a Beige G3 OS X install, XPostFacto's patch set, or BootX/Startup Disk sources) and put
     it in `nvramrc` with `use-nvramrc? true`.

**Mac OS X 10.1 boots from IDE on MiSTer2** (2026-11-25). What it took, in order:

1. **Disk on IDE0**, not SCSI (`macg3_puma2_ata3.mgl`, `index="1"`).
2. **Apple's Old World OF patch in NVRAM**, taken from the disk itself: both Puma images carry the `bless` stub
   (`System/Library/CoreServices/System`, resource fork = Apple's `hdbootdata`, identical to `bless-24`). The Mac OS ROM
   can't run that stub here (no driver partition, flashing `?`), so the script was installed by hand. Of the nine
   scripts in `hdbootdata`, number 2 (v1.2.0, 8-17-2000) is the one for OF 2.0f1: its hard-coded xts `-7E89E0`,
   `-7D9D40` (`xl@ lbflip` = its `rl@`) and `-7D6C20` match this ROM. It patches `kbd`, `enet`, `obp-tftp`, `mac-parts`,
   `ide0`/`ide1` (`open use-ata-interface 0 &c -1`, `set-device-ID set-drive-select`, `reset-atapi-bus`) and `scsi`,
   and defines `bootr`. NVRAM image `macg3/puma/nvram_osx.bin` (`dba56f03`): `nvram_ab_false.bin` + `use-nvramrc? true`,
   `load-base 600000`, `diag-device` empty, that `nvramrc` (1,729 characters), `boot-device ide0/disk@0:3`,
   `boot-command 0 bootr`; built with `nvram_gen.py` (whose flags-offset bug is fixed in 5760053). At `ok`:
   `0 bootr -v`.
3. **IDENTIFY words 53–58** (5760053): OF's `ata-disk` sizes the disk from the current capacity; without it
   `read-blocks` clamps every read to 0 blocks. Core `MacG3_ata3.rbf` (24,057 ALMs, clk_sys +1.244 ns, HDMI +0.809 ns,
   hold ≥ +0.222 ns, `1601f07f`).
4. **jit/0157** (4144968): misaligned `lfd`/`stfd` went through `ldrd`/`strd` in `ppc_read/write_physical_dword` and
   faulted core #1 (alignment abort, `g3core` state FAULT) when the Aqua WindowServer started. Firmware
   `macg3/puma/jitrom_0157.bin` (`0af5d3a8`) = the `jitrom_romwr` tree + 0157 (box `~/Development/MacG3-pumafw`).

Run (MiSTer screenshots, `echo screenshot > /dev/MiSTer_cmd`): BootX loads (`feedface` at `0x01C00000`, ~13,400 PIO
requests in 10 s), verbose kernel boot on HDMI (`Got boot device … HeathrowATA … Untitled 3@3`, `BSD root: disk0s3`,
fsck, root mounted, kexts), SystemStarter (`Welcome to Macintosh`, `Puma` mounted on `/`), Aqua desktop picture with
the pointer at ~12 min. Then the screen goes black: all 6 MB of VRAM read zero, the disk idles at 21,689 requests, and
the CPU keeps running (MMIO slow, heartbeat rising). It was **display sleep**: a seam-injected ADB mouse wiggle
(`sw/g3cpu/tests/wake_shot.sh`: writes `0xFF200070`, then `echo screenshot > /dev/MiSTer_cmd`) woke it to the
**Finder**: menu bar (Finder File Edit View Go Window Help, clock), `Puma` and `Desktop (Mac OS 9)` icons, full Dock
(screenshot `docs/phase5a/board-osx101-finder.png`). VRAM reads zero while the display sleeps. Also seen: ATA `Timeout … Cmd = 00ca4600`
(WRITE DMA) during boot, DMA error counter 0x15; the Heathrow PIC still lacks the native-mode level-OR that xnu is said
to need.

**The "WRITE DMA" timeouts are MESH SCSI timeouts; fixed in RTL** (2026-11-25, branch `claude/great-hermann-7f95af`).
`Timeout: T/L = 0:0 Cmd = 00ca4600 Cmd Type = 1` (then T/L 1:0 … 4:0, `Cmd` 00ca4800 / 00ca4c00) is printed by xnu's
`IOSCSIParallelDevice::timer()` (xnu-201 source): T/L = SCSI target:LUN, `Cmd` = the address of the command object, not
an ATA command byte. It is AppleMesh's bus scan timing out on every ID, 5 s each (`kSCSIProbeTimeoutmS`). AppleMesh
(the 10.1 kext, read from the image with a read-only mount and disassembled for reference) drives MESH from a **DBDMA
channel-0 program** (`initCP` copies an 80-descriptor `gDescriptorList`, addresses relocated to the MESH registers or
the program area): key-6 `STORE_QUAD`s write MESH registers (interrupt clear, sequence `0x22` = Select+ATN, int mask
…), then `NOP` with "wait while S5" and "branch to the error exit unless S6 & S7" (WaitSelect `0x00200020`,
BranchSelect `0x00C000C0`), and stage numbers are stored to RAM for the interrupt handler. Our DBDMA sent the register
stores to RAM over the ACP (dropped, counted in `DMA_ERR`: the 0x15 seen) and no device drove S5..S7, so no selection
and no interrupt ever happened. Fix `8a9ce29` + `dbdma` timing fix: `heathrow_top` serves DBDMA accesses inside the
Heathrow window on its own register bus (arbitrated with the CPU), `dbdma` takes device-driven status bits, `mesh`
drives S5 = command in progress, S6 = no exception, S7 = no error (polarity follows from the program; S6/S7 may be
swapped on the chip, the program tests them together). Bench: an AppleMesh-style select program on an empty ID (error
exit, MESH interrupt) and on ID 0 (stage 5, MESSAGE OUT); both fail on the old RTL. Core `MacG3_osx1.rbf`
(`macg3_puma2_osx1.mgl`): 26,030 ALMs, clk_sys +0.620 ns, HDMI +0.408 ns, hold ≥ +0.201 ns, md5 `4a24ac6a`.
No ATA write fault has been seen; HeathrowATA (IOATAFamily `MacIOATA`) uses plain OUTPUT/INPUT descriptors.

**PIC level-OR** (same commit): in native mode the Heathrow PIC now also requests while a group-1 level-type source
(20–28, mask `0x1FF00000`; the Rage Pro at 22) is high and unmasked, after its event was cleared. That is what xnu's
Heathrow-family driver assumes (Darwin `OHare.cpp`: dispatch `(Events & ~0x1FF00000) | (Levels & Mask & 0x1FF00000)`,
edge sources only through their events) and what granny-smith PR 331 models. Edge sources and Mac OS mode unchanged.

**Board result with the fix** (2026-11-26/27, MiSTer2, core `MacG3_osx1`):
- Boot 1 (`run_osx.sh fix1`, image from `.pristine`, fw `jitrom_0157`): verbose boot with **no `Timeout: T/L` lines**
  (AppleMesh's bus scan now completes), DMA_ERR **0** (was 0x15), Finder menu bar ~13 min after start, Dock ~16 min
  (`docs/phase5a/board-osx101-fix1-verbose.png`, `board-osx101-fix1-finder.png`). **Not faster**: the five 5 s MESH
  probe timeouts cost only ~25 s of the ~13 min. OS X then stayed up at the Finder for 34 h.
- Write persistence: Apple menu > Restart, clicked with the seam mouse (`macg3_mouse.py --host root@mister2
  --g3core /media/fat/macg3/main/g3core`, after `calibrate` for the OS X pointer; the Finder menu opens as a sticky
  menu after a click; `board-osx101-restart-item.png`) → clean shutdown, Cuda `RESTART_SYSTEM` latched
  (`g3core power` = restart). Boot 2 on the same image (`KEEPIMG=1`): fsck clean (`Checking disk` → mount, no repair;
  `board-osx101-boot2-fsck.png`), Finder again (menu bar ~14 min, `board-osx101-boot2-finder.png`). The image's
  mtime moves while OS X runs. No ATA write problem seen at any point.
- Where the time goes (boot 2, fw `jitromprof_0157`, `--cfg 0x9c=2000`, 1,080 s from ~60 s after start, report
  `sw/g3cpu/tools/profreport.py`): **38 % of host time in `jitcTlbFlush`** (~3,000 flushes/s; `tlbf_msr` 5,000/s,
  `mtsr` 5,200/s), 4–6 guest MIPS for most of the boot, 43 % of samples on guest page 0x2000 (xnu's low-memory
  exception code). The boot is bound by JIT TLB flushes on xnu's MSR/segment-register changes, not by disk I/O.
  Follow-up: cheaper flushes (per-address-space TLB tags or lazy flush on MSR IR/DR toggles).
- **Fix: jit/0159 address-space contexts** (2026-11-27). Soft-TLB, IB hash and dispatcher ITLB are kept per set of
  the 16 SRs (8 contexts, LRU, resolved lazily at the next translated dispatch or TLB fill), so an mtsr no longer
  clears ~165 KB of tables. Same-day A/B on MiSTer2 (core `MacG3_osx1`, image from `.pristine`, `SHOT=30`, times
  from guest start): fw `jitrom_0157` menu bar **791 s**, Dock **940 s**, 10.0 G instructions in 1,080 s; fw
  `jitrom_0159` menu bar **391 s**, Dock **457 s**, 14.8 G instructions. About **2x faster** to the Finder; no fault,
  DMA_ERR 0. Profile (`jitromprof_0159`, 1,080 s): `jitcTlbFlush` gone from the top (was 38 %); table clears for a
  new SR set 41/s (was ~3,000/s) with `sr_change` 2,762/s and `as_hit` 648/s; 12.5 guest MIPS average. Top now:
  `ppc_new_pc_common` 16 %, `jitcNewPC` 8 %, `jitcMmuContext` 5.6 % (`tlbf_msr` 5,400/s), `ppc_cpu_poll_timer`
  4.6 %. Regression with 0159: MiSTer2 8.6 Finder 72 s (was 73); MiSTer1 9.2.2 Finder 481 s (same; DMA_ERR 9 at the
  end, as in the 0157 `hang2` run); `boot_lockstep.sh` (now takes `KIT`/`MGL`/`NVRAM`/`G3CORE`/`CMD`) clean on 8.6
  and 9.2.2 (100 M instructions, 32.35 M blocks checked each, 900 s). Fw be8 md5: `jitrom_0159` `794b4479`,
  `jitromls_0159` `4a0c5539`, `jitromprof_0159` `6019e573` (in `puma/`; the first two also in MiSTer1 `main/`).
- **jit/0160–0162 (s2f, 2026-11-28, branch `claude/osx-boot-speed2-cc20db`; kit fw on both boards since 2026-11-29, §1a).** `isync` leaves through
  the inline IB hash, r10 reloaded after every interpreter fallback, TC eviction in 1 MB batches; also fixes the
  byte-swapped r10 reload of jit/0159 on BE8 (still in kit fw `43e2112c`). Details: docs/jit_j5.md §6. Same core
  `4a24ac6a`, image from `.pristine`, kit fw `../main/jitrom_comb.bin` (`43e2112c`) as base. OS X takes one of two
  boot paths whatever the firmware (`DMA_CNT` at 206 s ~0x3F0000 "fast" or ~0x1C00000 "slow"); within each, s2f is
  ahead: fast mode menu bar / Dock **374 / 425 s** vs 407 / 457–458 s (base 3 runs); slow mode **491 / 556 s** vs
  524 / 575 s. Profile (460 s): C dispatches 128 M → 31 M, fallbacks 426 M → 249 M, TLB fills 132 M → 87 M.
  Regression: MiSTer2 8.6 Finder 77 s (kit 72–73, one run), MiSTer1 9.2.2 Finder 486 s (kit 481–493),
  `boot_lockstep.sh` clean on 8.6 and 9.2.2 (100 M instructions). Fw be8 md5 (MiSTer2 `puma/`): `jitrom_s2f`
  `025bf5f6`, `jitromls_s2f` `377e316e`, `jitromprof_s2f` `31de816f`. Scripts `puma/s2chain7.sh`, `s2chain8.sh`.

**Standard Mac OS X kit (MiSTer2, `/media/fat/macg3/puma`)**: core `MacG3_osx1.rbf` (`4a24ac6a`) via
`macg3_puma2_osx1.mgl` (`MacOSPuma2.img` on IDE0), fw `jitrom_0157.bin` (`0af5d3a8`; profiling `jitromprof_0157.bin`
`03deef4f`), NVRAM `nvram_osx.bin` (`dba56f03`), ROM `../p1/beige.rom`, 128 MB, at OF `ok`: `0 bootr -v`. Script:
`cd /media/fat/macg3/puma && MGL=macg3_puma2_osx1.mgl flock /media/fat/macg3/board.lock sh run_osx.sh TAG`
(`KEEPIMG=1` keeps the image, `PROF=1 FW=jitromprof_0157.bin G3X="--cfg 0x9c=2000"` profiles; `wake_shot.sh` wakes
display sleep). Regression with the same core: MiSTer1 9.2.2 Finder (481 s from the saved NVRAM), 4 window drags with
MMIO_TMO 0, Special > Restart → Finder again after 323 s; MiSTer2 8.6 Finder after 73 s; DMA_ERR 0 on both (the
old core had 9 on 9.2.2).

Next steps (2026-11-24, before the IDE boot; superseded): (1) Verilator: ROM → OF `ok` with a SCSI disk on MESH and an ATA disk on IDE0, then type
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
- Saved-NVRAM slowdown, 8.6 (nvram86-slow, 2026-11-29, MiSTer2): the cause is **xPRAM byte 0xB1** (NVRAM offset
  `0x13B1`). The template has it 0; Mac OS writes it during a session (0x70 in the `nvram_86.bin` saved at Shut Down),
  so a boot from the saved NVRAM runs with it set. Finder times (fw 59cedabd, clean Shut Down each run, qgate v2):
  template 68 s, saved 85–90 s, saved with 0xB1 = 0 70 s (the other 2 s is OF time from the 0x1000–0x11BF record);
  0xB1 = 0x10 166 s, 0x20 106 s, 0x40 85 s. Smaller nonzero = slower, so it is a size, not a flag. Reverting
  any other group of differing bytes (xPRAM 0x4E–4F, 0x80–87, 0x8A, 0xB8–BE, 0xE3) leaves it at 85 s.
  xPRAM 0x77 = 0 (or 0x78–0x7B missing) gives a flashing "?" floppy instead. Kit fw b4c8e730 (jt3) shrinks the
  gap to +7 s (68 → 74–75 s).
  Mechanism (2 kHz sampler, `jitromprof_0159`, template vs 0xB1 = 0x10): the time is in "Starting Up…" before the
  first extension icon. With 0xB1 set the guest runs code it writes at EA `0x69010000`–`0x6901E000`, and code at
  `0x68070000`/`0x68077000` gets hot. That looks like a code cache sized by 0xB1 (probably the 68k DR emulator's).
  The JIT pays for every rewrite: 6.6 vs 79 MIPS, C 74 % vs 13 %, SMC data hits 21 k/s, page create/destroy 1.1 k/s,
  translations 4.5 k/s (51 k instructions/s), 1.08 M emitted words/s. This is the same guest region and cost as the 9.2.2
  Starting Up profile (`docs/jit_j5.md`), which runs it with 0xB1 = 0. Guest behaviour is legitimate (real hardware
  pays nothing for it), so the root fix is cheaper JIT retranslation of SMC-dropped pages (the open item in
  `docs/jit_j5.md`), not a board script change. Scripted runs are not affected: clean-shutdown's `run_main.sh`
  has `SDNVSAVE=0`, so scripted Shut Downs don't save NVRAM and 8.6 keeps booting from the template. A boot from
  a hand-saved `nvram_86.bin` is slower until the JIT fix lands. Clearing 0x13B1 before such a boot gives 70 s
  (one-byte workaround, not applied).

## 5. Board gotchas

- Main_MiSTer can drift to `SCHED_FIFO` after a long uptime; with one Linux CPU, RT throttling then leaves
  50 ms/s for everything else. A fresh boot puts it back to `SCHED_OTHER`.
- Never busy-poll at real-time priority (`chrt -f 50` knocked MiSTer2 off the network until a power cycle).
- Loading cores, rebooting and boot-config changes need the user's OK.
- **2026-12-01: BMac test core (not installed).** `macg3/main/kit/bmac/MacG3_bmac1.rbf` (`b44ff1de`, branch
  `claude/laughing-cerf-134e8d`: main 33aa18b RTL + `rtl/bmac.v`) on both boards with MGLs
  `kit/bmac/macg3_bmac_{osx,86,922}.mgl`; A/B scripts `kit/bmac/oxb.sh` (OS X) / `m9.sh` (8.6/9.2.2). OS X, 8.6 and
  9.2.2 boot as on the standard core, no gain (`docs/phase2.md` §12). Standard core unchanged.

- 2026-12-14 MiSTer1: OSD stage 2 (UT-6, branch claude/sad-brattain-bebb8f 416d447) installed as the normal setup at
  the user's request: `_Computer/MacG3.rbf` 4a08388b -> 2b948b7c (also `main/MacG3_2b948b7c.rbf`),
  `main/MiSTer_MacG3` 5a07b769 -> 1e1a00de, `main/macg3_launch.sh` e135f197 -> dc0b7862, MiSTer.ini `[MacG3]` +
  `waitmount=/media/usb0` (MiSTer.ini 5ac52088 -> 6ea54e17). Old files in `macg3/backup/osdstage2_20261214/` (+ the
  four slot files; no MacG3.CFG existed). Kit 9.2.2 shut down clean (84 s), then Computer -> MacG3 (`load_core
  _Computer/MacG3.rbf`): no Linux reboot (cpu1 was already offline), so the waitmount-after-reboot case (UT-1) is
  not exercised yet; real macos922.img Finder 95 s. Kit MGLs still name `MacG3_ae1f670` (old CONF_STR: the new Main
  then shows the old menu). Rollback: copy the backup files back while another core is loaded. Test folder
  `macg3/osd6` removed. MiSTer2 unchanged.
- 2026-12-14 MiSTer1, stage 2 follow-up: kit MGL `main/macg3_main_922.mgl` `MacG3_ae1f670` -> `MacG3_2b948b7c`
  (RTL of 2b948b7c = ae1f670 + CONF_STR only; old MGL in `macg3/backup/osdstage2_20261214/`). Test-folder MGLs
  (`s13`-`s16`, `osdfu`, `p922`) left as they are (they pin the core of their test). UT-1 verified: launcher shutdown of
  9.2.2 clean (20 s), Linux `reboot`, user picked Computer -> MacG3: maxcpus=1 boot, `MiSTer_MacG3` started at 7.4 s
  (waitmount) with all four slot images open, OSD CD & HDD page shows the file names; 9.2.2 booted from SCSI 0.
  JIT-round restore scripts that check `_Computer/MacG3.rbf` = `4a08388b` must now expect `2b948b7c` on this board
  (same RTL), or the stage 2 install gets undone.
- 2026-12-14 MiSTer2: OSD stage 2 installed (user 'Yes, install'): launcher shutdown of OS X 10.1 clean (31 s), then
  `_Computer/MacG3.rbf` 4a08388b -> 2b948b7c (also `main/MacG3_2b948b7c.rbf`), `main/MiSTer_MacG3` 5a07b769 -> 1e1a00de,
  `main/macg3_launch.sh` e135f197 -> dc0b7862, MiSTer.ini `[MacG3]` + `waitmount=/media/usb0` (79648547 -> ca3b98dc),
  kit MGLs `macg3_main_86`, `macg3_main_osx`, `macg3_boot_osx` -> `MacG3_2b948b7c`. `config/MacG3.CFG` (a2d09003,
  0x1550: Mac OS X, 256 MB) and the slot files `MacG3.s0-s3` unchanged (md5 before = after). Old files in
  `macg3/backup/osdstage2_20261214/`; line in `macg3/backup/README.txt`. Rollback: copy them back while another core
  is loaded. Mistake: the files were swapped while MacG3 (so `MiSTer_MacG3`) was still the running Main, against
  `docs/osd_menu.md` §4 ("Replace MiSTer_MacG3 only while another core is loaded"): at the `load_core` its re-exec of
  `/proc/self/exe` failed and Main_MiSTer fell back to a cold reboot into the Menu core (as 2026-12-10). No harm (guest
  was already shut down, files and md5s fine); the user then picked Computer -> MacG3 from the menu.
  10:42: user menu pick -> MacG3 (maxcpus=1): `MiSTer_MacG3` at 8.0 s with the three slot images open (UT-1 fixed on
  MiSTer2 too), launcher booting OS X from IDE 0 (CFG 0x1550 kept).
- 2026-12-19 both boards: kit core 2b948b7c -> 8646d031 (user 'Merge and install'; main 876b0a5, PIC DMA + VIA IFR +
  MESH int_stat interrupt race fixes, `docs/net_wget_stress.md`). `_Computer/MacG3.rbf` replaced (old kept as
  `_Computer/MacG3.rbf.2b948b7c`), `main/MacG3_8646d031.rbf` added, kit MGLs repointed `MacG3_2b948b7c` ->
  `MacG3_8646d031` (MiSTer1 `macg3_main_922`; MiSTer2 `macg3_main_86`, `macg3_main_osx`, `macg3_boot_osx`); old MGLs in
  `macg3/backup/kitcore_20261219/`, line in `macg3/backup/README.txt`. `main/MacG3_2b948b7c.rbf`, Main, launcher and
  scripts unchanged. Rollback: copy `MacG3.rbf.2b948b7c` back and restore the MGLs while another core is loaded.
  Check (Computer -> MacG3 equivalent, `load_core _Computer/MacG3` MGL, launcher auto-boot): MiSTer1 9.2.2 Finder 95 s
  (CD mounted), clean Shut Down 21 s; MiSTer2 OS X 10.1 Dock (Developer Tools CD mounted; display was in the screen
  saver at 600 s, woken by ADB), clean Shut Down 31 s. MiSTer2's previous scripted OS X session (15 h idle) ignored
  the launcher Shut Down and was stopped unclean after 600 s (likely asleep). Both left at Menu, board.lock free.
- 2026-12-21 both boards: kit core 8646d031 -> 47b41a0f (user 'Merge and install'; main 453f3da, `rtl/atapi_cd.v`
  answers IDENTIFY DEVICE 0xEC with the IDENTIFY PACKET data: 9.2.2 + CD on IDE1 hang, `docs/cdrom_boot.md`; fitter
  seed 5). `sw/g3cpu/tests/ide922kit/ide922kit_install.sh` under board.lock: `_Computer/MacG3.rbf` replaced,
  `main/MacG3_47b41a0f.rbf` added, kit MGLs repointed `MacG3_8646d031` -> `MacG3_47b41a0f` (MiSTer1 `macg3_main_922`;
  MiSTer2 `macg3_main_86`, `macg3_main_osx`, `macg3_boot_osx`); old rbf + MGLs in `macg3/backup/kitcore_20261221/`,
  line in `macg3/backup/README.txt`. Firmware, Main, launcher, scripts unchanged. Rollback: copy
  `backup/kitcore_20261221/MacG3_8646d031.rbf` to `_Computer/MacG3.rbf` and `mgl/*` to `main/` while another core is
  loaded. MiSTer2 installed while its Maximig core was loaded (no core switch). Check on MiSTer1 (core-browser load of
  `_Computer/MacG3.rbf`, launcher auto-boot): 8.6 (`cdb/macos86_scsi.img`, slots as the ide922 tests left them) Finder
  61 s after boot start, Shut Down 21 s; then slot s0 restored to `macos922.img` (from `backup/osdstage2_20261214/`;
  the ide922 s0/s2 kept in `backup/kitcore_20261221/slots/`): 9.2.2 Finder 100 s, CD read (82 req), Shut Down 26 s,
  AXI errors 0. MiSTer1 left at Menu, lock free. MiSTer2: first smoke (user's slots, OS X `old/MacOSPuma.img`) cut
  off by OSD use on the board (Restart Mac, IDE 0 changed to an 8.6 disk, Linux reboot). User 'Update the default
  settings to a known good setting': MiSTer2 Startup config set (Menu loaded, board.lock) to SCSI 0
  `macos86_scsi.img`, IDE 0 `MacOSPuma2.img` (mounted last, so Mac OS Auto boots OS X; the 8.6 MGL still picks 8.6),
  CD `OS10.1_Developer_Tools.iso` on IDE1, `MacG3.CFG` status 0x1150 (RAM 256 MB, CD on IDE1, Mac OS Auto, CPU 7400,
  eth0, monitor as before); previous CFG + s0-s3 in `macg3/backup/osddefault_20261221/`. Smoke: OS X running at
  240 s (derr 0), CD on IDE1 read (78 req), clean Shut Down 31 s, AXI errors 0, no reboot. MiSTer2 left at Menu, lock
  free.
- 2026-12-21 both boards: launcher for Mac OS 8/9 from IDE 0 (user 'Merge and install'; main 219bbc2,
  `docs/osd_menu.md` §1 / §7.8): `sw/g3cpu/tests/ide86kit/ide86kit_install.sh` under board.lock replaced
  `main/macg3_launch.sh` 6c8cd433 -> f33d19cd, `main/run_main.sh` 2adc675a -> 929d223e (`HDBUS`),
  `main/g3ossniff.py` 9ab68907 -> 4deb77f0 (`--ata`); old ones in `macg3/backup/ide86launch_20261221/`, line in
  `backup/README.txt`. Core, firmware, MiSTer_MacG3 unchanged. An 8/9 disk with `Apple_Driver_ATA` on IDE 0 now boots
  (OF `bye`, ROM boots the ATA disk); a SCSI-only 8/9 disk there is refused with the reason. Rollback: copy the three
  back into `main/` while another core is loaded.
- 2026-12-21 MiSTer1: OSD patch 0006 (user 'merge and install ut4 and osd 6'; main 44bb341, `docs/osd_menu.md` §7.9):
  `sw/g3cpu/tests/osd6kit/osd6kit_install.sh` under board.lock (Menu core loaded) replaced `main/MiSTer_MacG3`
  1e1a00de -> a53dd9fd (box build, `macg3-main` 0dda033); old one in `macg3/backup/osd6_20261221/`, line in
  `backup/README.txt`. Core 47b41a0f, firmware, launcher unchanged. Smoke (core-browser load of
  `_Computer/MacG3.rbf`, launcher auto-boot, no wrapper lock: a smoke that holds board.lock itself makes the launcher
  stand down): MiSTer_MacG3 a53dd9fd running as Main, 9.2.2 from SCSI 0 FINDER at 94 s, clean Shut Down 21 s, AXI
  errors 0, back to Menu.
- 2026-12-21 MiSTer2: same install (osd6kit, 20:22, after the loose-ends idle test freed the board): `main/MiSTer_MacG3`
  1e1a00de -> a53dd9fd, old one in `macg3/backup/osd6_20261221/`. Smoke: a53dd9fd as Main, OS X from IDE 0 running
  at 240 s (derr 0), clean Shut Down 31 s, AXI errors 0, back to Menu. The smoke booted `le_osx/le_prof.img`: the
  loose-ends session had left `config/MacG3.s1` on its test copy (17:03). s1 put back to the default
  `../usb0/games/MacG3/MacOSPuma2.img` (old s1 in `macg3/backup/MacG3.s1.le_prof_20261221`); s0, s2, s3, CFG 0x1150
  untouched.
- 2026-12-22 both boards: loose ends (user 'merge and install the loose ends'; main 80b0127,
  `docs/net_wget_stress.md` "Loose ends"): `sw/g3cpu/tests/lekit/lekit_install.sh` under board.lock (Menu core)
  replaced `main/run_main.sh` 929d223e -> 8e9d7fd4 (`LOWMEM`, a missing lowmem is logged instead of a silent missed
  FINDER mark) and `main/macg3_net` b301dd39 -> b0a7191f (box build, Linaro 6.5 static, no warnings: `sock drop` in
  the stats and stop lines, `--rcvbuf` test option); old ones in `macg3/backup/lekit_20261222/`, line in
  `backup/README.txt`. Core, firmware, MiSTer_MacG3 a53dd9fd, launcher unchanged. Smoke (core-browser load, launcher
  auto-boot): MiSTer1 9.2.2 from SCSI 0 FINDER at 95 s, clean Shut Down 22 s, AXI 0, net stop line `sock drop 0`;
  MiSTer2 OS X from IDE 0 `MacOSPuma2.img` running at 240 s (derr 0), clean Shut Down 31 s, AXI 0, `sock drop 0`.
  Both back at Menu, lock free.
- 2026-12-22 both boards: OSD patch 0007 (user 'Install on kit'; `docs/osd_menu.md` §7.9: the refused-boot watch
  compares a snapshot of `state/last_error`, so a backward clock step no longer hides the `No boot` message):
  `sw/g3cpu/tests/osd7kit/osd7kit_install.sh` under board.lock (Menu core loaded, 16:15) replaced
  `main/MiSTer_MacG3` a53dd9fd -> 8919314f (box build, `macg3-main` 9d38bec); old one in `macg3/backup/osd7_20261222/`,
  line in `backup/README.txt`. Core 47b41a0f, firmware, launcher unchanged. Smoke (`osd7kit/smoke.sh`, core-browser
  load, launcher auto-boot, no lock held by the smoke): 8919314f running as Main on both; MiSTer1 9.2.2 from SCSI 0
  FINDER at 94 s, clean Shut Down 21 s, AXI 0, `sock drop 0`; MiSTer2 OS X from IDE 0 `MacOSPuma2.img` running at
  240 s (derr 0), clean Shut Down 31 s, AXI 0, `sock drop 0`. Both back at Menu, lock free.
- 2026-12-22 both boards: launcher refusal texts (user 'fix the OSD disks text in the launcher', then 'Install on
  kit'; `docs/osd_menu.md` §7.9): `sw/g3cpu/tests/lt7kit/lt7kit_install.sh` under board.lock (Menu core, 16:51)
  replaced `main/macg3_launch.sh` f33d19cd -> ea1de161 (the three refusals say `(OSD CD & HDD)`, nothing else
  changed); old one in `macg3/backup/lt7_20261222/`, line in `backup/README.txt`. Core, firmware, MiSTer_MacG3
  8919314f unchanged. Smoke (`lt7kit/smoke.sh`): launcher ea1de161 ran the boots; MiSTer1 9.2.2 from SCSI 0 FINDER
  at 95 s, clean Shut Down 21 s, AXI 0; MiSTer2 OS X from IDE 0 running at 240 s (derr 0), clean Shut Down 32 s,
  AXI 0. Both back at Menu, lock free.
- 2026-12-22 MiSTer1: `install_macg3.sh` real-`/media/fat` test of the release bundle (BeigeMacG3_MiSTer `abf594f`
  `releases/`, copied to `macg3/rel22inst/`; script `40dfe681`, bundle `765734c9`). Refusals, nothing written
  (no `backup/install_*`, no `.install_*`, `jitrom.bin` unchanged): MacG3 core loaded -> "the MacG3 core is loaded";
  Menu core with `board.lock` held by another process -> "board.lock is held". (A first lock test run inline over
  ssh hit "MiSTer_MacG3 is running" instead: the installer's `ps w | grep` matched the ssh command line, which
  contained that name; rerun from a script file.) Real install from Menu: 20 files (16 replaced, old ones in
  `macg3/backup/install_20261222_130554/`), `KIT_MD5SUMS` check 0 failures, core 47b41a0f, MiSTer_MacG3 a53dd9fd,
  jitrom 6b22753b, lowmem 6eaa1ba7, MiSTer.ini `[MacG3]` left as it was (1 section), no ROM / g3mem.ko TODO.
  Smoke (core-browser load, launcher auto-boot): 9.2.2 from SCSI 0 FINDER at 100 s, clean Shut Down 20 s, AXI 0,
  `sock drop 0`, back to Menu. Undo as the script's header says (backup folder copied back) plus removal of the 4 new
  files (`KIT_MD5SUMS`, `MacG3_20261221.rbf`, `macg3_main_86.mgl`, `macg3_main_osx.mgl`): all 22 recorded kit files
  back to their pre-install md5s (`rel22inst/pre_kit.md5`); smoke on the restored kit (jitrom 895b2ae2, lowmem
  dd8f6fc6) FINDER at 99 s, clean Shut Down 21 s, AXI 0, Menu, lock free. Lines in `backup/README.txt`.
- 2026-12-23 both boards: core with the IDE 0 text in CONF_STR + MiSTer_MacG3 patch 0008 (`docs/osd_menu.md` §7.11),
  tested from a private folder `macg3/ide0lbl` (copy of `main/`'s top-level files + `state/`, MiSTer_MacG3 `eb585b04`
  in it, `MiSTer.ini [MacG3] main=` pointed there during each test; `sw/g3cpu/tests/ide0lbl/t.sh`). Not installed in
  `main/`. MiSTer1: kit core `47b41a0f` (OSD label rewritten) 9.2.2 FINDER 99 s, SD 21 s, AXI 0; core `c5b349cd`
  (seed 5, setup −0.185 ns: not a release core) 9.2.2 FINDER 94 s, SD 21 s, AXI 0. MiSTer2: `c5b349cd` OS X from IDE 0
  (CD on IDE1) Finder + Dock, derr 0, SD 31 s, AXI 0. Then the timing-clean core **`26b23114`** (seed 9, setup
  +0.011 / hold +0.234 ns, 29,758 ALMs): MiSTer1 9.2.2 FINDER 95 s, SD 21 s, AXI 0; MiSTer2 OS X Finder + Dock,
  derr 0, SD 31 s, AXI 0. OSD CD & HDD page `IDE 0   (X / 8/9 ATA drv)` in all five.
  Both back at Menu, `MiSTer.ini` / slot files / `MacG3.CFG` md5 = before, lock free; `macg3/ide0lbl` deleted after
  the install below (its log kept as `macg3/ide0kit/ide0lbl_t.log`). Earlier the same day: core `53f5595e` with the comma label showed
  `IDE 0   (X` (MiSTer1, 9.2.2 FINDER 100 s, SD 21 s).
- 2026-12-23 both boards: IDE 0 label kit (user 'Install on kit'; `docs/osd_menu.md` §7.11):
  `sw/g3cpu/tests/ide0kit/ide0kit_install.sh` under board.lock (Menu core; MiSTer1 16:33, MiSTer2 16:37) replaced
  `_Computer/MacG3.rbf` 47b41a0f -> 26b23114 (also `main/MacG3_26b23114.rbf`; seed 9) and `main/MiSTer_MacG3`
  8919314f -> eb585b04 (patch 0008); kit MGLs repointed to `MacG3_26b23114` (MiSTer1 `macg3_main_922.mgl`; MiSTer2
  `macg3_boot_osx.mgl`, `macg3_main_86.mgl`, `macg3_main_osx.mgl`). Old ones in `macg3/backup/ide0_20261223/`, line
  in `backup/README.txt`. Firmware, launcher ea1de161 unchanged. Smoke (`ide0kit/smoke.sh`, core-browser load,
  launcher auto-boot, no lock held by the smoke): eb585b04 running as Main on both; MiSTer1 9.2.2 from SCSI 0 FINDER
  at 95 s, clean Shut Down 21 s, AXI 0, `sock drop 0`; MiSTer2 OS X from IDE 0 `MacOSPuma2.img` running at 240 s
  (derr 0), clean Shut Down 31 s, AXI 0, `sock drop 0`. OSD CD & HDD page `IDE 0   (X / 8/9 ATA drv)` on both.
  Both back at Menu, lock free.
- 2026-12-24 both boards: DBDMA pick kit (user 'Do 1, 2 & 3'; `docs/phase2.md` §14, merge `3782ac0`):
  `sw/g3cpu/tests/dbpick/dbkit_install.sh` under board.lock (Menu core; 08:53) replaced `_Computer/MacG3.rbf`
  26b23114 -> 142fa5c3 (also `main/MacG3_142fa5c3.rbf`; the board-tested seed 9 build) and repointed the same kit
  MGLs to `MacG3_142fa5c3`. MiSTer_MacG3 eb585b04, firmware, launcher unchanged. Old ones in
  `macg3/backup/dbpick_20261224/` (with the install script), line in `backup/README.txt`. Smoke (core-browser load of
  `_Computer/MacG3.rbf`, launcher auto-boot, no lock held by the smoke): MiSTer1 9.2.2 from SCSI 0 OF ok 5 s, FINDER
  at 99 s, clean Shut Down 21 s, AXI 0; MiSTer2 OS X from IDE 0 `MacOSPuma2.img` (CD on IDE1) clean guest Shut Down
  31 s after ~8 min, derr 0, AXI 0 (OS X writes no Dock mark to `progress.txt`). `MiSTer.ini` / slot files /
  `MacG3.CFG` md5 = before, both at Menu, lock free. Test folders `macg3/dbpick` deleted on both (`ide0lbl` was
  already gone).

- **2026-12-24: Mac OS X 10.2 Jaguar installed on MiSTer2** (`/media/usb0/games/MacG3/MacOSJaguar.img`, 6 GB, HFS
  wrapper + HFS+ at APM entry 3; no kit change). Install CD `Jaguar_Disc1_noati.iso` (the user's Disc 1 with
  ATIRagePro taken out of `Extensions.mkext`; `sw/g3cpu/tools/jaguar/noati.py`), the same kext moved to
  `/System/Library/Extensions.disabled/` on the installed disk. Cold boot through the launcher: Dock ~277 s; OSD
  Power key Shut Down clean (24 s). Panic cause (ATIRagePro 1.2.0 needs BAR2, OF lists BAR0 only), steps and
  numbers: `docs/jaguar.md`. Test folder `/media/fat/macg3/jaguar`; OSD files, CFG, `pram.bin`, `MiSTer.ini`
  restored (md5 = `jaguar/bak`).
- **2026-12-26 both boards: Jaguar ATI kit** (user 'Do the ship it tasks'; `docs/jaguar.md` "Kit integration",
  merge `6f9034f`): `sw/g3cpu/tests/jagati/atikit_install.sh` under board.lock (Menu core; 08:33) replaced
  `_Computer/MacG3.rbf` 142fa5c3 -> 04089f83 (also `main/MacG3_04089f83.rbf`; Rage Pro CONFIG_CNTL = BAR0, seed 9),
  `main/nvram_osx.bin` dba56f03 -> 250627b1 (`atibar2.py`: BAR2 0x83000000 in the ATI node at `bootr`) and repointed
  the kit MGLs to `MacG3_04089f83`. MiSTer_MacG3 eb585b04, firmware, launcher unchanged. Old ones in
  `macg3/backup/jagati_20261226/`, line in `backup/README.txt`. MiSTer1 9.2.2 kit smoke: Finder 97 s, Shut Down 22 s,
  AXI 0, configs same. MiSTer2: real `MacOSJaguar.img` given `ATIRagePro.kext` back (28 blocks, `6eb4637d`); Jaguar
  Finder + Dock ~403 s (first boot) with ATIRagePro 1.2 attached, Shut Down 41 s; 10.1 `MacOSPuma2.img` Dock ~247 s,
  Shut Down 31 s; AXI 0. MiSTer2's OSD: IDE 0 slot `old/MacOSPuma.img` (a Dec 25 restore from the older
  `jaguar/bak`; before that `MacOSJaguar.img`, kept in `jagati/bak`), CD slot the Jaguar install CD (CFG 0x1170):
  the launcher then boots the CD. Kit `pram.bin` f287c704 (2ca7d240 on Dec 25; changed by a launcher smoke that
  booted that CD and was stopped uncleanly).
- **2026-12-26 both boards: jaguar-followups kit** (user 'Implement 1 and 3'; merge `6624f89`): lock-step of
  `jitromls_nv1.bin` `73305af2` first (100 M clean: 9.2.2 32.29 M blocks, 8.6 32.29 M). Then
  `sw/g3cpu/tests/fukit/fukit_install.sh` under board.lock (Menu core; MiSTer1 22:45, MiSTer2 22:46) replaced
  `_Computer/MacG3.rbf` 04089f83 -> 4ed06e33 (also `main/MacG3_4ed06e33.rbf`; CFG bit2 media change), `main/g3disk`
  e7f62edb -> e57b48df (`--cd-slot`), `main/run_main.sh` 8e9d7fd4 -> 171487b6, `main/jitrom.bin` 895b2ae2 -> 0796417e
  (jit/0291), added `main/jitromls_nv1.bin`, repointed the kit MGLs to `MacG3_4ed06e33`. MiSTer_MacG3, launcher,
  NVRAM templates unchanged. Old ones in `macg3/backup/fukit_20261226/`, line in `backup/README.txt`. MiSTer2 had a
  stale `/tmp/macg3_guest` (8.6, 17:14, nothing running) that stopped the first try before any change; set aside to
  `macg3/fukit/stale_macg3_guest_1714`. Smoke on the kit (private PRAM/NVRAM copies): MiSTer1 9.2.2 Finder 100 s,
  Shut Down 31 s; MiSTer2 8.6 Finder 42 s, Shut Down 21 s, Jaguar (`MacOSJaguar_ati.img`) Shut Down 42 s; all Cuda
  POWER_DOWN, AXI 0; slots, CFG, kit `pram.bin` unchanged. Staging folder `macg3/fukit/` on both boards.

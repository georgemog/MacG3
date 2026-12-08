# CD-ROM boot and saved OSD settings

Added 2026-12-08, branch `claude/cdboot-osd`. Covers booting Mac OS from a CD image on the CD-ROM drive (SCSI ID 3),
and keeping the core's OSD settings across core loads with Main_MiSTer's own "Save settings".

## 1. What the user sees

OSD (core seam v3.10, `fpga/MacG3.sv` CONF_STR), below "Monitor":

| Item | Values | status bits |
|---|---|---|
| Boot from | Hard disk, CD-ROM | `[5]` |
| RAM | 128 MB, 256 MB, 64 MB (guest sees it with the follow-up core: §3) | `[7:6]` |

Plus two hint lines: "Boot/RAM: read at each boot" and "Keep: System > Save settings".

- Put a CD image in "CD-ROM (ID 3)" (ISO / raw 2048-byte blocks; any size that is a multiple of 512).
- Set "Boot from" to CD-ROM. The next boot (or guest Restart) starts from the CD; set it back to Hard disk for the
  boot after that.
- To keep the choices: OSD → the System page (the second OSD page, right arrow) → **Save settings**. Main_MiSTer
  writes `config/MacG3.CFG` (16 bytes, the status word) and loads it again at every core load, so the settings survive
  the core load that every `run_main.sh` run does. "Reset settings" on the same page clears them. This is stock
  Main_MiSTer (`menu.cpp` "Save settings", `user_io.cpp` CORE_TYPE_8BIT config load); nothing had used it for MacG3
  before, which is why `docs/boards.md` found no `MacG3.CFG` on either board.
- The last image mounted in each slot is remembered by Main_MiSTer anyway (`config/MacG3.s0`–`.s3`).
- Changing discs with the guest running (core with the follow-up RTL, `43fef1a9`; not yet the kit core): eject the
  disc in Mac OS first (Special > Eject / drag to the Trash), then pick the next image in the OSD's CD-ROM entry; the
  guest mounts it within a couple of seconds. The drive must have had a disc at boot.

## 2. How it works

**Seam OSD register** (`fpga/rtl/macg3_seam.v`, v3.10): LW `0x94` reads `status[31:0]` from `hps_io` (registered,
same clock). `g3core seam` prints it decoded (`OSD  000000a0  (boot CD-ROM, RAM 256 MB, monitor 0)`).
`sw/g3cpu/platform/baremetal/seam.h`: `G3SEAM_OSD`, `G3OSD_BOOT_CD`, `G3OSD_RAM()`.

**run_main.sh** reads the register at the start of every boot (`osd()`), so an OSD change applies at the next boot or
Restart. `RAM=` and `BOOT=hd|cd` in the environment override it; an older core (seam < v3.10) gives 128 MB, hard disk.
New env: `CD=<image>` mounts the image on hps_io slot 2 through a copy of the MGL (so it stays in the OSD after the
run) and, when g3disk runs (`DISK=ddr` default, `RESTORE=cow`), also serves it with `g3disk -c` (DDR path).
`CDHOLD` (default 20 s), `CDREP` (2 s), `XPRAM` (default `xpram_beige.bin`), `STARTDEV=off` (tests).

**Boot from CD-ROM** (OS 8/9; `OS=osx` logs "not supported yet" and boots the hard disk; no disc in the drive: hard
disk, logged): as on a real Mac, hold C: ADB key 0x08 down before `bye`, again every `CDREP` s (the ROM resets ADB
after `bye`), up after `CDHOLD` s.

**Startup device** (the part that needed tests): while a disc is in the drive, the ROM boots a bootable CD **even
with C not held**, whenever the xPRAM has no valid default startup device. The kit boots from the template NVRAM
(`nvram_ab_false.bin`), whose xPRAM (NVRAM `0x1300–0x13FF`) is blank: no `NuMc` signature at xPRAM `0x0C`, so the ROM
re-initialises all of xPRAM at boot, and anything written there (the startup device too) is lost. MiSTer1's saved
`nvram_922.bin` has a valid xPRAM but `0x6666` in the startup-device field (never set), and the CD wins there too.
So while a disc is present (seam block server `DRIVES` bit 2, LW `0x18068`), each OS 8/9 boot runs from a copy,
`nvram_boot.bin`:
1. a blank xPRAM is replaced by `xpram_beige.bin` (`sw/g3cpu/tools/`, 256 bytes: MiSTer1's saved 9.2.2 xPRAM with
   `0xB1` = 0, the 8.6 slow-boot byte of `docs/boards.md`, the map location `0xE4–0xEF` zeroed, and byte `0x01` =
   `0xC0`, below);
2. the default startup device, xPRAM `0x78–0x7B` = `00 00` + driver refnum (NVRAM `0x1378`), is set to SCSI ID 0
   (refnum −33, `BOOT=hd`) or SCSI ID 3 (−36, `BOOT=cd`);
3. bit 7 of xPRAM `0x01` (NVRAM `0x1301`) is set, also in a saved xPRAM.

**Why step 3** (follow-ups, 2026-12-08): xPRAM `0x01` is the ROM's `_InternalWait` byte. Beige ROM `0xFFC02782`
(the `_InternalWait` selector table): low 5 bits = timeout in seconds (0 = 25 s), bits 5–7 = wait flags
(`GetWaitFlags`/`SetWaitFlags`). With a default startup device set, the Start Manager waits for that drive
(`0xFFC02012`: flags bit 7 set → no wait; else load the drivers for the internal SCSI ID, look for driver refnum
−33 − ID in the drive queue, poll every 15 ticks until `Ticks` passes 60 × timeout). On this core the drive is
never found inside that loop, so the boot sat there for the whole 25 s and then went on to boot the default
device anyway: 8.6 disk 62 s instead of 42 s, 9.2.2 CD 73 s instead of 52 s. Found with the 2 kHz sampler
(`jitromprof_e3`): for 18 s after `bye` the 68k PC is `0xFFC020B4–B8` (the 15-tick delay), disk DMA flat, ATA
access count frozen at 9. Both the ROM's own default xPRAM and MiSTer1's saved one have `0x01` = `0x40` (timeout
0 = 25 s, flags without bit 7). With bit 7 set the startup device is still honoured (tests h1–h4, c1, c2 below).
The xPRAM bytes were not the cause: the ROM-default xPRAM + startup device was as slow (M), and with `0x6666` in
the startup-device field it was fast (V1).

With no disc the NVRAM is used unchanged, so ordinary kit boots are exactly as before. A Startup Disk choice made in
the guest is overridden while a disc is in the drive.

## 3. Tests (MiSTer2, 2026-12-08, `OS=86` disk `macos86_scsi.img` + `Mac-OS-9.2.2.iso`)

Boot volume read from guest low memory (`VCBQHdr` 0x356: the startup volume is mounted first, vRefNum −1; script
`vcb.py` in the board job folder `/media/fat/macg3/cdboot/`). Kit core `b8db5f20` + kit fw m3 unless noted.

| Run | Setup | Boot volume | Finder | Shut Down |
|---|---|---|---|---|
| t1 | `BOOT=cd`, template NVRAM, C held | 9.2.2 CD (−36) | 52 s | clean 21 s, AXI 0 |
| t2 | `BOOT=hd`, template NVRAM, no patch | **9.2.2 CD** | 47 s | clean |
| t3 | `BOOT=hd`, refnum −33 into the blank xPRAM | **9.2.2 CD** (wiped by the ROM) | 47 s | clean |
| t4 | `BOOT=cd`, refnum −36 into the blank xPRAM, C held | 9.2.2 CD | 47 s | clean |
| e1 | valid xPRAM (`0x6666`), no patch | **9.2.2 CD** | 48 s | clean |
| e2 | valid xPRAM + −33 | 8.6 disk (−33) | 62 s | clean |
| f1 | final script, `BOOT=hd` | 8.6 disk (−33) | 62 s | clean 20 s, AXI 0 |
| f2 | final script, `BOOT=cd` | 9.2.2 CD (−36) | 73 s | clean 21 s, AXI 0 |
| f3 | final script, no `CD=` (NVRAM untouched: template) | 8.6 disk, only volume | 42 s | clean 20 s, AXI 0 |
| g1 | new core `9d80b94a`, `MacG3.CFG` = `60 00…` (boot CD + 256 MB), `CD=`, no env | 9.2.2 CD; OSD reg `0x60`, seam RAM_SIZE `0x10000000` | 73 s | clean 21 s, AXI 0 |
| g2 | new core, no CFG, no `CD=` | 8.6 disk; OSD reg 0, 128 MB | 41 s | clean 21 s, AXI 0 |

g1 shows the whole settings path: the CFG written as "Save settings" would write it, Main_MiSTer loading it at the
core load, the seam OSD register, and run_main.sh acting on it with no environment. `MacG3.CFG` was removed after
the test (neither board has one now). Guest-side RAM size (Gestalt) not checked; the firmware got 256 MB.

The slower boots from the inserted xPRAM (e2, f1, f2, g1) were the `_InternalWait` timeout (§2, step 3), fixed in
the follow-ups below. The g3disk counters in e2/f1 (`R 47 req`) were right: `run_main.sh`'s "g3disk done" line
grepped only the last unit's stats line, the CD's. g3disk prints one line per unit; f1's `disk.log` has `scsi R
3438 req, W 158 req` + `cd R 47 req` = 3,643 = the engine copy count (all units). The line now lists every unit
(`g3disk done: scsi R … ; cd R … ; ddr engine copies …`).

Core `9d80b94a` (box `~/Development/MacG3-cdboot`): 28,691 ALMs (68 %), worst setup slack +0.113 ns, timing met.

### Follow-ups (MiSTer1, 2026-12-08, branch `claude/cdboot-followups-355c3f`)

MiSTer2 went off the network during the first sampler run (needs a power cycle), so these ran on MiSTer1, job
folder `/media/fat/macg3/cdboot` used as `KIT=` (run_main.sh from there, kit folder untouched), kit core
`MacG3_add5ee0` + kit fw m3, disk `cdb/macos86_scsi.img.pristine` (md5 `ebb4d368…`, `RESTORE=cow`, never written)
and `cdb/Mac-OS-9.2.2.iso` (`4089869e…`) on `/media/usb0/games/MacG3/`. Every run `OS=86`, clean Shut Down.

| Run | NVRAM / xPRAM | CD | Boot volume | Finder |
|---|---|---|---|---|
| c0 | template | — | 8.6 disk | 42 s |
| M | template + ROM-default xPRAM (read live at `bye`+6 s from c0, `0xB1` 0, map 0) + −33 | — | 8.6 disk | 62 s (MiSTer2: 63) |
| V1 | as M, startup device `0x6666` | — | 8.6 disk | 41 s (MiSTer2: 41) |
| A (MiSTer2) | template + old `xpram_beige.bin` + −33 | — | 8.6 disk | 62 s |
| h0 | script, old `xpram_beige.bin` (`0x01` = `0x40`), `BOOT=hd` | 9.2.2 | 8.6 disk (−33) | 62 s |
| h1 | script, `0x01` = `0xC0`, `BOOT=hd` | 9.2.2 | 8.6 disk (−33) | **41 s** |
| h2 | script, `0x01` = `0x41` (timeout 1 s), `BOOT=hd` | 9.2.2 | 8.6 disk (−33) | 41 s |
| c1 | script, `0x01` = `0xC0`, `BOOT=cd` (C held) | 9.2.2 | 9.2.2 CD (−36) | **52 s** |
| h3 | final script, saved-style NVRAM (M, `0x01` = `0x40`) patched by the script, `BOOT=hd` | 9.2.2 | 8.6 disk (−33) | 42 s |
| h4 | final script, new `xpram_beige.bin`, `BOOT=hd` | 9.2.2 | 8.6 disk (−33) | 41 s |
| c2 | final script, new `xpram_beige.bin`, `BOOT=cd` | 9.2.2 | 9.2.2 CD (−36) | 47 s |

Disc-present boots are back at the no-disc times, and the startup device is still honoured (vcb.py: the boot volume
is vRefNum −1 with the asked-for driver refnum, the other volume mounted second).

**Guest RAM size** (OSD "RAM" / `RAM=`). Before the fix (kit core, MiSTer1): with `RAM=0x10000000` About This
Computer said **Built-in Memory: 128 MB**, and with `RAM=0x4000000` neither 8.6 nor 9.2.2 booted. There was no disk
access after `bye`; after 300 s the guest pc was `0xFFFFFFFC`, MSR `0x1040`, lr `0xFFF6D6CC`.

Cause: Open Firmware 2.0f1 does not probe RAM. It sizes memory from the SPD EEPROM of DIMM 1, which `rtl/cuda_via.v`
serves over Cuda I2C (address 0x57), and that SPD was fixed at 128 MB (parameter `DIMM1_MB`). At the OF prompt
(`dev /memory .properties`, kit core) `reg` was `00000000 08000000` at 64, 128 and 256 MB alike. So Mac OS saw
128 MB at 256 MB, and at 64 MB it used RAM above 64 MB that the firmware does not back. Reads there return
all-ones and writes are dropped (`bus_bm.cc`), hence the crash. The Grackle bank registers are the same at every
size (MiSTer1 OF probe; ppc sim trace up to POST).

Fix (`f121336`): `cuda_via` takes `ram_size` (the seam RAM_SIZE register the firmware writes, wired through
`heathrow_top`/`macg3_top`/`macg3_fpga`) and describes a single-row PC100 DIMM of 32/64/128/256 MB (column bits
8/9/10/11, row density byte 0x08/0x10/0x20/0x40). `ram_size` 0, as in the sim, keeps `DIMM1_MB` (128). tb_blocks
434/434, with 4 new SPD-per-size checks. No firmware change. Core `3245a5f7` (box `~/Development/MacG3-cdfu`,
seed 2): 28,209 ALMs (67 %), setup +0.226 ns, hold +0.250 ns.

Results on MiSTer2 with core `3245a5f7` + kit fw m3, OF `/memory` from `dev /memory .properties` at the `ok` prompt,
About This Computer via ADB mouse (screenshots `x1/<run>_about.png` in the MiSTer2 job folder):

| RAM | OF `/memory` `reg` | OS | Boot volume | Finder | About This Computer | `BufPtr` (top of RAM in use) | Shut Down |
|---|---|---|---|---|---|---|---|
| 64 MB | `0 04000000` (avail. to `03B00000`) | 8.6 disk | 8.6 (−33) | 41 s | **Built-in Memory 64 MB** (largest block 49 MB) | `0x3D5EEE8` | clean 20 s |
| 128 MB | `0 08000000` | 8.6 disk | 8.6 (−33) | 41–42 s | (128 MB, unchanged) | `0x7ADAEE8` | clean 20–21 s |
| 256 MB | `0 10000000` (avail. to `0FB00000`) | 8.6 disk | 8.6 (−33) | 42 s | **Built-in Memory 256 MB** (largest block 233.2 MB) | `0xF5DBEE8` | clean 20–21 s |
| 64 MB | as above | 9.2.2 CD | 9.2.2 (−36) | 48–53 s | not captured | `0x3D596F6` | clean 21 s |
| 128 MB | as above | 9.2.2 CD | 9.2.2 (−36) | 47–48 s | not captured | `0x7AD16F6` | clean 20–21 s |
| 256 MB | as above | 9.2.2 CD | 9.2.2 (−36) | 47–49 s | not captured | `0xF5CA6F6` | clean 20–21 s |

Two passes per row (runs `r*`, `a*`, and the held guests `h86_64`/`h86_256`/`h92_256`), all clean. `BufPtr` scales with
the size on both systems (61 / 123 / 245 MB), where before the fix it was `0x7ADAEE8` at 256 MB too. On 9.2.2 the
Apple menu opens under injected ADB clicks, but mouse moves are dropped while the menu is tracking, so the About box
could not be opened there; the OF `/memory` node and `BufPtr` are the evidence for 9.2.2. 64 MB now boots on both
(before: ROM exception loop). Screenshot method for 8.6: pointer to the top-left corner, (+10,+2) twice, click,
wait 2 s, four (+1,+4) moves 0.5 s apart, click.

**Disc eject and swap** (core `43fef1a9`, below; MiSTer1, 8.6 disk + `Mac-OS-9.2.2.iso` on hps_io slot 2 from the
MGL, OSD driven by injected keys, `sw/g3cpu/tests/fd/osdkey.py`; volumes from vcb.py, drive size from `G3BLK_DSIZE`
unit 2, screenshots):

| Step | Guest / OSD action | Result |
|---|---|---|
| e1 | Finder, CD icon selected | 8.6 (−33) + Mac OS 9.2.2 (−36) |
| e2 | Special > Eject (Cmd-E) | CD volume gone; still gone 25 s later (no remount: TEST UNIT READY now NOT READY) |
| e3 | OSD CD-ROM > browser > first `m…` entry (it was `macos922.img`, 4 GB) | guest mounted it within 2 s (UNIT ATTENTION), read only, as "untitled" |
| e4 | eject "untitled", OSD `cdb/Mac-OS-9.2.2.iso` | "Mac OS 9.2.2" mounted again, DSIZE 1,415,538 |
| e5 | OSD swap to `puma101.iso` **without** a guest eject | guest keeps showing "Mac OS 9.2.2" (a mounted disc is locked and not polled, as on a real drive) |
| e6 | guest eject now | volume gone; the Puma disc is not mounted (the eject latch holds until the next mount) |
| e7 | OSD mount `puma101.iso` again | "Mac OS X Install CD" mounted, its window opens |

So: eject in the guest first, then mount the next disc from the OSD. Swapping under a mounted volume is not noticed
until that volume is ejected and the next disc mounted. Regression on the same core: n1–n3 below.

**OS X CD boot** (MiSTer1, kit core, `OS=86` disk + `Mac OS X 10.1 Puma.iso` from the Mac's `~/Development/qemu`,
md5 `fd4b2f67…`, as `cdb/puma101.iso`): the image is an Old World boot CD (APM with `Apple_Driver43_CD` and a
partition-9 HFS+ volume carrying BootX as Old World boot code, as on the installed disks). With `BOOT=cd` the ROM
boots the CD's Mac OS stub (124 CD reads). The stub installs Apple's OF 2.0f1 `nvramrc` patch (the same script 2 of
`hdbootdata` that `nvram_osx.bin` uses), sets `boot-device scsi/@3,0:0` (`scsi` is the external 53C94 bus, which
this core does not have) and asks for a restart about 1 s after `bye` (NVRAM saved by run_main: `x1/puma_nv.bin`).
At OF `ok` with that NVRAM, `0 bootr` hangs with no console output and **no CD request at all** (pb1). The same with
`boot-device scsi-int/sd@3:9`, the MESH bus (pb2): no request. That is the OF 2.0f1 MESH driver limit in
`docs/boards.md` (it cannot run a data-in command such as READ CAPACITY), and Apple's patch fixes only the 53C94
`scsi` driver and adds ATAPI glue for `ide0`/`ide1`. On a real Beige G3 the CD drive is ATAPI on the IDE bus, so OS X
CD boot needs an **ATAPI CD-ROM on IDE** in the core (`rtl/ata.v` has no PACKET command set: A0/A1 abort):
packet protocol + signature `14 EB`, the same SCSI command set as `scsi_disk.v` (INQUIRY, TUR, READ(10), READ
CAPACITY, READ TOC, MODE SENSE, REQUEST SENSE, START STOP), as IDE0 slave or a second channel, then OF's
`ata-disk`/`atapi` packages, BootX and HeathrowATA in xnu would read it. Several hundred lines of RTL plus OF/xnu
testing; not started. `run_main.sh` still logs "not supported" for `OS=osx BOOT=cd`.

**OSD-only boot** (start the guest from the OSD with no `run_main.sh`): not done, design only. The firmware runs on
HPS core #1 and is loaded and started by `g3core` from Linux (`g3mem.ko`, firmware image, ROM, NVRAM/PRAM, core #1
release, then g3disk/net/watchers). Main_MiSTer can load the core (MGL) but runs nothing on Linux. Smallest route: a
board daemon started from `linux/user-startup.sh` that waits for `/tmp/CORENAME` = MacG3 with core #1 idle and the
seam OSD register's (new) "Start" bit, then runs `run_main.sh` with `NOLOAD=1`. Questions for the user first:
autostart on every core load or only on an OSD "Start" item, and how it coexists with scripted runs and board.lock.

| Run | Core | CD | Boot volume | Finder |
|---|---|---|---|---|
| n1 | `43fef1a9` | — | 8.6 disk (only volume) | 42 s |
| n2 | `43fef1a9` | 9.2.2, `BOOT=cd` | 9.2.2 CD (−36) | 47 s |
| n3 | `43fef1a9` | 9.2.2, `BOOT=hd` | 8.6 disk (−33) | 42 s |
| em1 | `43fef1a9` | none at boot; OSD insert at the Finder | 8.6 disk; the inserted disc is **not** mounted (30 s): the drive was off the bus at boot | 42 s |

All clean Shut Down (21 s). MiSTer1 left with the kit core loaded, no `MacG3.CFG`; `config/MacG3.s0–s2` (Main_MiSTer's
remembered OSD browser paths, not auto-mounted) now name the test images under `games/MacG3/cdb/`.

Core `43fef1a9` (box `~/Development/MacG3-cdfu`, this branch's RTL; fitter seed 2, the seed-1 fit missed by
−0.071 ns on an unrelated dbdma→swim3 path): 28,748 ALMs (69 %), worst setup slack +0.264 ns, hold +0.247 ns. On
MiSTer1 as `/media/fat/macg3/cdboot/MacG3_cdfu43f.rbf`, not installed.

### ATAPI CD-ROM on IDE1 (started 2026-12-08, not finished)

Why: OS X CD boot on Old World needs an ATAPI CD-ROM (§3, OS X CD boot). What is in place (commit `ca39717` +
follow-ups):
- `rtl/atapi_cd.v` on Heathrow ATA bus 1 (+0x21000, DBDMA channel 12, PIC source 14 / DMA 3). It is an ATA task
  file and PACKET protocol front end that drives a `scsi_disk` (IS_CD, new `ALWAYS_ON`) through its byte interface,
  so the CD command set, eject, NOT READY and UNIT ATTENTION are shared with the SCSI CD-ROM. It provides the
  signature EB14, IDENTIFY PACKET DEVICE (word 0 `0x85C0`), PACKET with PIO data in (chunks of at most
  min(byte count limit, 2048)), DBDMA data in, PIO data out (MODE SELECT), and status with the sense key in the
  error register. `scsi_disk` also gained READ(12) and a `sense_key` output.
- CD image routing: OSD item "CD-ROM bus" (SCSI ID 3 / IDE1 (ATAPI), status[8]) or seam CFG bit 0 (LW 0x98, seam
  v3.11); `run_main.sh CDBUS=scsi|ide1` writes CFG at every boot. `g3core seam` shows both.
- Sim: tb_blocks 465/465 (31 ATAPI checks), tb_blk 17528/17528.
- Core `a5dec0cb` (box `~/Development/MacG3-cdfu`, seed 2): 30,072 ALMs (72 %), setup +0.288 ns, hold +0.247 ns.
  On MiSTer2 as `/media/fat/macg3/cdboot/MacG3_atapi.rbf` (`macg3_atapi_86.mgl`). Not installed.

Board (MiSTer2, kit fw m3): with the CD on SCSI the new core boots as before (t0: 8.6, 41 s). With the drive on
IDE1 the Mac ROM **stalls** after `bye`, with or without a disc and with or without the startup-device patch
(t1, t2, u1, u2): no disk access, IDE0 probe count stuck at 9, the guest spinning in native ROM code at
0xFFEE0000–0xFFEE1FFF (2 kHz sampler, translation-block offsets spread over the 8 KB). A debug firmware that logs
IDE1, DBDMA channel 12 and Heathrow ID/FCR accesses (box `~/Development/MacG3-atapifw`, not committed) shows the
ROM's sequence: SRST, signature read (EB14), IDENTIFY DEVICE skipped, IDENTIFY PACKET DEVICE (256 words read
correctly), timing register 0x25000000 at pc 0xFFEE3EDC. Then **no further access** to IDE1, DBDMA channel 12 or
the FCR. So the ROM's ATA manager is waiting on something that is not a device register: an interrupt or a
software event. Fixed since then, sim only: no INTRQ after the last IDENTIFY word (as `ata.v`).

Next steps: find the exact loop (an interpreter firmware build with periodic PC/LR prints, or the sampler with
guest PCs instead of translation-block offsets). Then check what the ROM expects after IDENTIFY PACKET:
IDENTIFY word values (49/53/63/71–72/80), INTRQ/DMA interrupt behaviour on PIC 14 / DMA 3, and whether IDE1 must
be a media bay. After that: OF `boot` from `ide1/@0:9` with the stub's NVRAM, then BootX and xnu (HeathrowATA
ATAPI).

## 4. Not done

- OS X install/boot CDs (`OS=osx`): need the ATAPI CD-ROM on IDE1 (started, §3: the Mac ROM stalls after IDENTIFY
  PACKET DEVICE); OF 2.0f1 cannot read a CD on MESH.
- No OSD-only boot: the firmware still starts only through `run_main.sh` (§3).
- Swapping discs under a mounted volume is not noticed until the guest ejects it (real drive behaviour); an empty
  drive appears on the bus only after its first disc since reset, so a CD inserted into a drive that was empty at
  boot is not seen until the next boot (em1). Making the empty drive answer from reset (NOT READY) would fix that
  but changes what the ROM sees on every kit boot; not done.

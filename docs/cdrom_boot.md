# CD-ROM boot and saved OSD settings

Added 2026-12-08, branch `claude/cdboot-osd`. Covers booting Mac OS from a CD image on the CD-ROM drive (SCSI ID 3),
and keeping the core's OSD settings across core loads with Main_MiSTer's own "Save settings".

## 1. What the user sees

OSD (core seam v3.10, `fpga/MacG3.sv` CONF_STR), below "Monitor":

| Item | Values | status bits |
|---|---|---|
| Boot from | Hard disk, CD-ROM | `[5]` |
| RAM | 128 MB, 256 MB, 64 MB | `[7:6]` |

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
   `0xB1` = 0, the 8.6 slow-boot byte of `docs/boards.md`, and the map location `0xE4–0xEF` zeroed);
2. the default startup device, xPRAM `0x78–0x7B` = `00 00` + driver refnum (NVRAM `0x1378`), is set to SCSI ID 0
   (refnum −33, `BOOT=hd`) or SCSI ID 3 (−36, `BOOT=cd`).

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

Boots from the inserted xPRAM are slower than from the blank template: 8.6 disk 62 vs 42–47 s, 9.2.2 CD 73 vs
47–52 s (only while a disc is in the drive). Not chased: likely another xPRAM setting (cf. the 0xB1 story); a
smaller xPRAM (signature + startup device only) is the obvious next try. The g3disk counters in e2/f1 (`R 47 req`)
look wrong next to 3,643 engine copies; not chased.

Core `9d80b94a` (box `~/Development/MacG3-cdboot`): 28,691 ALMs (68 %), worst setup slack +0.113 ns, timing met.

## 4. Not done

- OS X install/boot CDs (`OS=osx`): Old World OS X boots through OF (`0 bootr`, nvramrc patch), not the ROM's C key;
  booting the Puma CD needs an OF boot path for the CD (`boot-device` → `scsi/sd@3`) and was not tried.
- No eject from the guest (START STOP UNIT is answered GOOD and ignored) and no media-change UNIT ATTENTION
  (`rtl/scsi_disk.v`): swap discs between runs or with the guest off.
- No OSD-only boot: the firmware still starts only through `run_main.sh`.

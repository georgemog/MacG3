# SWIM3 floppy (Heathrow +0x15000)

The Beige G3 has a 1.44 MB SuperDrive on the SWIM3 controller in Heathrow. The core models the controller and one
drive at sector level (`rtl/swim3.v`, no flux) and serves a raw disk image from the HPS (MiSTer OSD "Floppy",
hps_io slot 3). Added 2026-11-30 (branch `claude/swim3-950b70`), replacing `swim3_stub.v` (all reads 0).

| | |
|---|---|
| Registers | Heathrow +0x15000, one byte every 16 bytes (reg = addr[7:4]) |
| DMA | DBDMA channel 1 (+0x8100), input = read, output = write/format stream |
| Interrupts | PIC source 19 (device), DBDMA group bit 1 (channel 1) |
| Media | raw 1,474,560-byte (HD, 18 sectors/track) or 737,280-byte (DD, 9) MFM image; 800 KB GCR not supported |
| Host | `fpga/rtl/macg3_hpsfd.v`: hps_io slot 3, one 512-byte sector per request |
| Sim | `MACG3_SIM_FLOPPY=<image>` (`MACG3_SIM_FLOPPY_WP=1`), unit bench `make tb_swim3`, decoder `sim/tools/trace_swim3.py` |

Note: the HANDOFF backlog item said DBDMA channel 2; Heathrow's floppy DMA is channel 1 (+0x8100; channel 2/3 are
Ethernet), which is what the PIC wiring and `dbdma.v` already said.

## 1. What the ROM does (sim trace, 2026-11-30)

Open Firmware never touches SWIM3 before `bye` (OF `printenv`/prompt: 0 accesses). After `bye`, the Mac ROM's floppy
driver (68k code under the emulator; accesses from `pc=6806xxxx`) runs this sequence (`sim/tools/trace_swim3.py`
on a `MACG3_SIM_TRACE` of a sim boot with a blank 1.44 MB image):

1. **Controller check**: `imask = 0`, mode set `0x01`, clear GO/WRITE, writes phases `05`, `06`, `07` and reads each
   back, `param = 0x95`, `setup = 0x4C` read back. (A stub reading 0 fails this: no floppy driver.)
2. **Drive scan**: drive 1 (`mode` bit 1) and drive 2 (bit 2) in turn, sense `dd-media` (reg 15), `no-drive`, `2-sided`,
   `superdrive`. Drive 1 must report present (`no-drive` = 0), drive 2 absent (sense high).
3. **Media**: `no-disk`, `motor-off`, `mfm`; motor on (strobe 2); `dd-media`, `not-wp`; `setup = 0x28` (IBM drive,
   FCLK/2, MFM); later the MFM-mode strobe (9) once it knows the disk is HD.
4. **Recalibrate**: dir- (strobe 4), select `step` (CA=1), `step = 0x4F` (79), `imask = 0x02`, mode `DO_SEEK`; waits
   for intr `0x02`, clears DO_SEEK, checks `not-trk0` = 0. The driver never strobes "step" itself: the controller
   pulses LSTRB on the selected drive register `step` times.
5. **ID read**: `imask = 0x04`, GO, waits for intr `0x04` (ID seen), clears GO, reads `error`, `fmt` (2), `ctrack`,
   `csect` (bit 7 = valid). Done twice (to learn the current track and where the head is).
6. **Sector reads, one per GO**: `sect1` = sector (1-based), `xfer = 1`, `gap = 0`, DBDMA channel 1 program,
   `imask = 0x08`, GO; intr `0x0C` (ID seen + transfer done); clear GO, read `error`, `ctrack`. LBA 4..8, then 0, 1.
7. **No boot blocks** (blank image): seek to track 39 (dir+, `step = 0x27`), motor off, **EJECT** (strobe 7). Then
   it polls `no-disk` with the motor off, as a real Mac with the flashing-disk icon.

Mac OS 8.6/9.2.2 use the same driver family (the "Sony"/SWIM3 driver is in the ROM's 68k code); board traces of the
desktop driver are in §4.

## 2. Model (`rtl/swim3.v`)

Register names and bits follow MAME `src/devices/machine/swim3.cpp` (Olivier Galibert) and Linux
`drivers/block/swim3.c` (reference only, nothing copied):

| reg | read | write |
|---|---|---|
| 0 data | pop a read byte (PIO) | push a write-stream byte (PIO) |
| 1 timer | count (1 MHz down-counter) | load; intr `0x01` at 0 |
| 2 error | error, cleared by the read | – |
| 3 param | precompensation (0x77 at reset) | store |
| 4 phases | CA0–CA2 (2:0), LSTRB (3) | drive command on LSTRB rising |
| 5 setup | stored (bit 2 GCR: no IDs are found while set) | store |
| 6 mode | mode | clear bits |
| 7 status | `0x80/0x40` FIFO, `0x20` error, `0x10` drive enabled, `0x0C` sense high, `0x02` irq pending | set mode bits |
| 8 intr | `0x20` error, `0x08` transfer done, `0x04` ID seen, `0x02` step done, `0x01` timer; cleared by the read | – |
| 9 step | step count | DO_SEEK step count |
| 10 ctrack | cylinder \| head << 7 of the last ID | – |
| 11 csect | sector of the last ID, bit 7 = ID valid (cleared when the data field starts) | – |
| 12 | size code of the last ID (2) | gap3 |
| 13 sect1 | | first sector; bit 6 = any, bit 7 = none (ID scan only) |
| 14 xfer | | sectors to transfer |
| 15 imask | | interrupt enable (intr bits) |

mode: `0x80` DO_SEEK, `0x40` FORMAT, `0x20` head select (SEL; also bit 3 of the drive register index), `0x10` WRITE,
`0x08` GO, `0x04` drive 2, `0x02` drive 1, `0x01` (stored, does not gate the interrupt, as MAME).

**Drive** (Apple 3.5" register file, index {SEL, CA2, CA1, CA0}; sense = status bit 3, read only with drive 1
enabled, otherwise high = "no drive"):

| idx | sense | strobe (LSTRB) |
|---|---|---|
| 0 | step direction | direction + (in) |
| 1 | step done (1) | step |
| 2 | motor off | motor on |
| 3 | disk switched (eject seen) | – |
| 4, 12 | index (low during the index pulse) | 4: direction − (out), 12: clear "switched" |
| 5 | SuperDrive (1) | – |
| 6 | double sided (1) | motor off |
| 7 | no drive (0) | **eject** |
| 8 | no disk | – |
| 9 | not write protected | MFM mode |
| 10 | not track 0 | – |
| 11 | tachometer (60 Hz while spinning) | – |
| 13 | MFM mode | GCR mode |
| 14 | not ready (0 while the motor runs with a disk) | – |
| 15 | **DD** media: high for a 720 KB image, low for 1.44 MB (HD) or no disk (MAME `is_2m`). Inverted, Mac OS reads a 1.44 MB disk with 9 sectors/track and calls it unreadable | – |

**Rotation and IDs.** While the motor runs with a disk in, the sector under the head advances every sector period
(1 ms by default; a real HD disk takes ~11 ms, so a track turns ~11× faster than real; seam FLOPPY can change it).
With GO set, each sector boundary presents an ID (ctrack, csect, intr `0x04`). If it matches `sect1`:

- **read**: one host request for the sector, its 512 bytes go to DBDMA channel 1 (or the data register); further
  sectors (xfer > 1) follow directly (the next physical sector, as MAME); when xfer reaches 0 and the DBDMA has taken
  the last bytes (or 100 µs passed): intr `0x08`, GO cleared.
- **write** (WRITE + GO): the DBDMA output stream goes through the SWIM3 escape code: `$99 $A1` mark, `$99 $C2` index
  mark, `$99 $04` CRC, `$99 $08` end of data, `$99 $0F` "next 512 bytes raw"; any other `$99 xx` writes `xx`. The 512
  data bytes after a data address mark (`A1` then `FB`/`F8`, or `$99 $0F`) are the sector, written to the host;
  `$99 $08` ends it (xfer−1; next ID or intr `0x08`). This is the stream Linux's swim3.c sends (preamble with
  `99A1 99A1 99A1 99FB 990F`, postamble `9904 … 9908`).
- **format** (FORMAT + GO): the whole track stream is parsed the same way; each ID field (`A1 … FE C H S N`) names
  the sector for the data field that follows; `$99 $08` ends the track (intr `0x08`). No index wait.

DO_SEEK steps `step` times (100 µs each) in the current direction, then intr `0x02`. Seeks/IDs need drive 1 enabled;
no IDs appear without a disk, with the motor off, in GCR mode (setup bit 2) or past cylinder 79.

**Media.** `img_mounted` with 2880 or 1440 sectors inserts the disk (any other size: none). Eject: drive command 7
(the guest), or seam FLOPPY bit 0. `macg3_hpsfd` sends the insert pulse again whenever the chipset leaves reset
(core load, seam CTRL bit 0, a guest Restart), so an OSD-mounted image is in the drive at every boot; after an eject
in the guest it stays out until seam FLOPPY bit 1, re-selecting the image in the OSD, or the next reset.

Not modelled: GCR (400/800 KB), copy-protection mode, write precompensation, CRC/overrun errors (the error register
stays 0), drive 2, the "sense" interrupt (intr bit 4), real rotation timing (the index pulse and tachometer are
derived from the sped-up rotation / a fixed 60 Hz).

## 3. HPS side

| | |
|---|---|
| OSD | `SC3,IMGDSK,Floppy (1.44 MB);` (hps_io VDNUM 4, slot 3) |
| Adapter | `fpga/rtl/macg3_hpsfd.v` (slots 0–2 stay in `macg3_hpsdisk.v`) |
| Seam 0x84 FLOPPY | read: `{mode, csect, 0, cyl[6:0], seq state[3:0], wp, hd, motor, disk in}`; write: bit 0 eject, bit 1 insert again, bit 8 = set speed from [23:16] (sector period in 100 µs, 0 = 1 ms) |
| Seam 0x88 FLOPPY_CNT | `[31:16]` sectors written, `[15:0]` sectors read since the chipset reset |
| Seam VERSION | 0x00030007 |
| `run_main.sh` | `FLOPPY=<raw image>` (opt-in): loads the core from a copy of the MGL with `<file type="s" index="3" …>` added |

Guest writes go straight into the image file (Main_MiSTer writes the sector). DiskCopy 4.2 `.image` files have an
84-byte header: `dd if=x.image of=x.img bs=84 skip=1` (then check the size is 1474560).

Make a test image on a Mac (raw, HFS+, no partition map):

```sh
dd if=/dev/zero of=fd.img bs=512 count=2880
DEV=$(hdiutil attach -imagekey diskimage-class=CRawDiskImage -nomount fd.img | awk '{print $1}')
newfs_hfs -v FDTEST $DEV && hdiutil detach $DEV
hdiutil attach -imagekey diskimage-class=CRawDiskImage fd.img     # copy files in, then detach
```

## 4. Board tests

`sw/g3cpu/tests/fd/fdtest.sh` (board: `/media/fat/macg3/main/fd/`, under `board.lock`), results in §5.

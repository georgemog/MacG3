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

**OSD swap (disk already in).** Mac OS does not poll a mounted floppy for removal, so a timed "out" gap goes unnoticed
and the old volume's periodic flush (~30 s after mount) lands in the new image (seen twice: the new image's volume
header became the old one's). So a mount while a disk is in (or held) sets `mhold`: the drive reads empty, dskchg is
set, and the new disk stays out until the guest notices, i.e. it either ejects (drive command 7) or senses "disk in"
(reg 8 on drive 1) while empty. `SWAP_US` (2 s, sim 200 µs) later the new disk goes in. While no disk is in, a
pending sector write is dropped (`ST_WCOMMIT`), and `macg3_hpsfd` cancels a request still waiting when a new mount
arrives. In practice 8.6 notices within seconds: the old volume becomes a greyed "ghost" icon (Cmd-E it), the new one
mounts.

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

**Using it.** OSD (F12) → "Floppy (1.44 MB)" → pick a `.img`/`.dsk` (1,474,560 or 737,280 bytes, raw). The disk
appears in the Finder within a few seconds; Finder Cmd-E (or Put Away) ejects. OSD eject: open the Floppy item and press Backspace
in the file browser; picking another image while one is mounted swaps (above). Main_MiSTer remembers the
image in `config/MacG3.s3`, and it is inserted again at every core load / chipset reset. At startup the ROM ejects a
non-bootable disk (real Mac behaviour); re-select it in the OSD.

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

`sw/g3cpu/tests/fd/fdtest.sh` (board: `/media/fat/macg3/main/fd/`, under `board.lock`): boots `OS` with
`fd/run_main.sh FLOPPY=` from the kit MGL's core (`RBF=` for another; until 2026-12-04 the default was the 11-30 test core `fd/MacG3_swim3.rbf`) and a fresh copy of `fdtest.img.pristine` (1.44 MB
HFS+, `README.txt` + a 300,000-byte `random.bin`, md5 6d5b8bbe…). The ROM ejects it at startup (no boot blocks), so
after the Finder (+ `SETTLE` s: 90 on 9.2.2, 20 on 8.6) the script inserts it again (seam FLOPPY bit 1), starts the
SWIM3 trace, and drives the Finder by ADB keys: type-select FDTEST, Cmd-O, type-select random.bin, Cmd-D, Cmd-W,
select FDTEST, Cmd-E. Screenshots (Main_MiSTer `screenshot`), seam FLOPPY/FLOPPY_CNT, the trace (`fd/fdtrc.sh dump`)
and run_main's clean Shut Down at `SECS`. Check the image on the Mac: `fsck_hfs -n` and the md5 of `random.bin copy`.

**Board trace** (`fd/fdtrc.sh`, `sim/tools/trace_swim3.py --seam`): the desktop driver (8.6/9.2.2) polls "disk
switched" every 0.5 s; on insert it reads no-disk, motor, MFM (strobes GCR then MFM mode), **reg 15**, write protect,
recalibrates twice, reads two IDs, then reads whole tracks one sector per GO starting after the current ID
(sect1 1-based, xfer 1) and wrapping at the last sector of the track. With reg 15 high (my first model said "HD") it
wrapped after sector 9 (720 KB geometry): every block past track 0 landed in the wrong place ("This disk is
unreadable", format offered: 800K only). Reg 15 is the DD-media line (MAME SuperDrive `is_2m()`), fixed.

## 5. Results (2026-11-30)

Core `claude/swim3-950b70` (rbf 5587a268: 27,121 ALMs (main 26,233), setup slack +0.420 ns, hold +0.175 ns),
kit firmware c120a8c7, kit run_main + FLOPPY.

| Test | Board | Result |
|---|---|---|
| Unit bench `make tb_swim3` | Mac | PASS (seek, IDs, 18-sector reads both heads, escaped write, format, timer, eject/insert, DD media, trace) |
| `make tb` (tb_blocks, real DBDMA ch 1) | Mac | 348/348: 3-sector read into an unaligned tail buffer, Linux-style write, read back, eject |
| ROM probe (sim, blank image) | sim | controller check, drive 1 / no drive 2, recalibrate, IDs, LBA 4-8 + 0-1, seek 39, EJECT |
| ROM probe (board, HFS+ image) | both | same: image read, no boot blocks, ejected at startup (real Mac behaviour) |
| 8.6 mount / read / write / eject | MiSTer2 | **PASS**: FDTEST mounts (3 items, 860 K free), window opens, Duplicate random.bin -> "random.bin copy" (4 items, 564 K free), Cmd-E ejects; 852 sectors read, 740 written; image `fsck_hfs` OK, copy md5 = original (6d5b8bbe…), Desktop DB/DF written |
| 9.2.2 mount / write | MiSTer1 | mounts, writes Desktop DB/DF + TheVolumeSettingsFolder (409 read, 71 written), `fsck_hfs` OK. Finder key steps not valid in that run (keys sent before the Finder was ready; see note) |
| Hard-disk regression 9.2.2 | MiSTer1 | Finder 186-187 s on the swim3 cores (5 boots; kit c120a8c7 ~181 s), derr 0, clean Shut Down (POWER_DOWN 26 s) |
| Hard-disk regression 8.6 | MiSTer2 | Finder 67 s (kit ~66 s), derr 0, clean Shut Down (21 s) |
| Floppy boot (Disk Tools) | – | not tested: no bootable Mac floppy image on the boards (the ROM does read the boot blocks) |
| OS X 10.1 | – | not tested |

Note (9.2.2, 13:15): at run_main's FINDER mark 9.2.2's Finder was still loading; the hard disk was the selection and
the script's Cmd-D started "Copy to the Desktop" of the whole volume, stopped part way by the Shut Down. `fdtest.sh`
now waits `SETTLE` (90 s on 9.2.2) first.

Not modelled / limits: see §2; also no 800 KB GCR (an 819,200-byte image is refused: no disk), no DiskCopy 4.2 headers.

## 6. Results (2026-12-02, merged core)

Branch `claude/bold-cannon-079bb3` = `claude/swim3-950b70` + main + OSD fixes (`402c77c` write drop / request cancel,
`5a86eff` hold-until-noticed). Core `MacG3_fd5a86eff.rbf` md5 8e190970: 27,153 ALMs (65 %), worst setup slack
+0.099 ns (emu), +0.545 (HDMI), +2.700 (h2f); hold +0.249; recovery +3.151; removal +0.960; MPW +1.122.
Unit bench `make tb_swim3` PASS (incl. swap release by eject and by sense, mid-write swap), `make tb` 348/348.

| Test | Board | Result |
|---|---|---|
| OSD swap test `MODE=osdswap` (8.6, OSD driven by a uinput keyboard, `fd/osdkey.py`) | MiSTer2 | **7/7 PASS**: OSD insert fdtest; Finder open + Cmd-E; OSD insert fdtwo; OSD swap fdtwo → fdtest with the disk mounted (guest noticed by itself, new disk in + read); Cmd-E ghost + FDTEST; OSD insert fdtwo; OSD eject. Both images `fsck_hfs` OK; fdtest VHB keeps its own create date |
| 9.2.2 floppy (RESTORE=1) | MiSTer1 | **PASS**: Finder 176 s, mount, open, Duplicate (writes 0x58 → 0x314 sectors), Cmd-E; `fsck_hfs` OK; clean Shut Down (POWER_DOWN 26 s) |
| 8.6 floppy | MiSTer2 | **PASS**: Finder 66 s, mount, open, Duplicate, Cmd-E; `fsck_hfs` OK |
| OS X 10.1 boot | MiSTer2 | boots, clean Shut Down (POWER_DOWN 41 s); no Dock screenshot taken. Floppy under OS X not tested |

Earlier runs on the intermediate cores (`402c77c`) failed the swap step and corrupted the new image; see
`.agents/progress.md` fd-merge entries.

2026-12-04 (main-mister): `MODE=osdswap` on the **kit core** `MacG3_bbb1504` (`48501ecf`, DDR disk line, includes
`5a86eff`) with Main_MiSTer under the `mmidle.so` shim (kit default since 12-04, `docs/main_mister.md`): **7/7 PASS**
on MiSTer2 8.6, STEP4 swap noticed by the guest by itself, both images `fsck_hfs` OK. Four osdswap runs on 12-03
failed STEP4 (stock and shim alike) only because `fdtest.sh`/`chain_fd.sh` still defaulted to `RBF=fd/MacG3_swim3`
(`5587a268`, 11-30 test core, no swap fix); the 12-02 7/7 run had set `RBF` to `fd/MacG3_fd5a86eff`. Both scripts
now default to the core the kit MGL names and log its md5 (board copies updated, old ones `fd/*.bak`).


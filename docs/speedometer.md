# Speedometer 4.02 on the MacG3 core (Mac OS 8.6 and 9.2.2)

HANDOFF §6.01 step 5 (user, 2026-12-10). Speedometer 4.02 (Scott Berfield, 1994, PowerPC native, shareware) run on
both boards with the standard kit: core **`d0867093`** (`MacG3_be35ffd.rbf`), JIT v7 **`b020ecd6`** (`jitrom.bin`),
`run_main.sh` **`38a0e53f`**, 128 MB guest RAM, guest CPU = g3core's default PVR (7400). All runs ended before the
OSD/menu kit install the same evening (MiSTer2 22:19, MiSTer1 23:08: core `4a08388b`, `run_main.sh` `84391bb9`,
docs/boards.md); the JIT is the same, so CPU/Math should carry over, but they were not re-measured on that kit.

## 1. Results

Speedometer 4 scores are relative to a **Quadra 605 = 1.0** (its own label; the FPU window says "Quadra 650 should be
1.0"). Its graphics test needs 1-, 2- and 4-bit video, which no Power Mac (and not the Rage Pro driver here) offers:
the app says "This machine does not support monochrome graphics. GrafTest will be skipped", Graphics stays n/a and
so the overall **Performance Rating (PR) is never computed (0.000)**, exactly as on a real Power Mac (Low End Mac
gives no PR for any Power Mac either). The four lines below are the Performance Test window; Benchmark Mix, FPU and
Color are the averages of the other three windows (all from the same "Run All Tests", Tests › ⌘A).

| Board / OS / screen | run | CPU | Disk | Math | Benchmark Mix | FPU | Color QD |
|---|---|---|---|---|---|---|---|
| MiSTer2, 8.6, 640×480 (13" RGB), VM off | 1 | 6.226 | 3.838 | 480.878 | 12.488 | 3.058 | 0.472 |
| | 2 | 6.204 | 3.870 | 480.074 | 12.761 | 3.075 | 0.473 |
| | 3 | 6.198 | 3.884 | 480.827 | 12.769 | 3.108 | 0.473 |
| MiSTer2, 8.6, 1152×870 (Multiple Scan 20/21), VM off | 1 | 6.269 | 4.012 | 487.553 | 12.524 | 3.127 | 0.441 |
| | 2 | 6.282 | 4.087 | 487.866 | 12.904 | 3.146 | 0.442 |
| | 3 | 6.287 | 4.102 | 488.830 | 12.743 | 3.167 | 0.442 |
| MiSTer1, 9.2.2, 640×480 (13" RGB), VM on | 1 | 6.089 | 2.897 | 470.840 | 12.106 | 3.065 | 2.345 |
| | 2 | 6.103 | 2.856 | 472.034 | 12.204 | 3.029 | 2.343 |
| | 4 | 6.081 | 2.859 | 474.305 | 12.361 | 3.069 | 2.353 |
| | 5 | 6.092 | 2.930 | 474.231 | 12.400 | 3.061 | 2.351 |
| | 6 | 6.078 | 2.907 | 472.430 | 12.261 | 2.973 | 2.353 |
| **Means** | 8.6 640×480 | **6.209** | **3.864** | **480.6** | 12.67 | 3.08 | 0.473 |
| | 8.6 1152×870 | 6.279 | 4.067 | 488.1 | 12.72 | 3.15 | 0.442 |
| | 9.2.2 640×480 | **6.089** | **2.890** | **472.8** | 12.27 | 3.04 | 2.349 |

9.2.2 run 3 is left out (another session's 4 GB copy on the same USB disk during it, §5). The 9.2.2 Color QD
averages are computed from the 8- and 16-bit ratings (its Color window's average line was covered); the 8.6 ones are
read from the window and equal the same mean.

Spread between runs is < 1 % (CPU, Math) and < 2 % (Disk), so three runs per mode are enough. Math is "Math" in the
Performance Test window (the FPU benchmark score, PowerPC native: Speedometer's Hardware Information shows "FPU:
PowerPC Math").

Screenshots (Main_MiSTer `screenshot`, scaler output): [8.6 640×480](img/speedometer/86_640x480_run3.png),
[8.6 1152×870 (top-left 730×540)](img/speedometer/86_1152x870_run3.png), [9.2.2 640×480](img/speedometer/922_640x480_run5.png),
[9.2.2 install: the copied folder on the hard disk](img/speedometer/922_install_copied.png). At 640×480 the windows
overlap at the end of a run: CPU was read from the screenshot taken at the "no monochrome" alert (~75 s into the run),
Disk and Math from the end screen or the next run's alert screen (they stay on screen until replaced).

## 2. Against a real Beige G3

Reference: Dan Knight, "Beige Power Mac G3 Benchmarks", Low End Mac, 2002-01-22
(https://lowendmac.com/2002/beige-power-mac-g3-benchmarks/): Beige G3/266 (267.28 MHz, 512 KB L2 at half speed,
288 MB, Quantum Fireball SE, 640×480 at 8 bits), Speedometer 4.02, graphics n/a for the same reason:

| Real Beige G3/266 (Speedometer 4.02) | CPU | Disk | Math |
|---|---|---|---|
| Mac OS 8.1, VM off, disk cache 96 KB / 128 KB / 256 KB / 512 KB | 21.05 / 21.05 / 21.05 / 21.04 | 3.46 / 3.53 / 3.54 / 3.55 | 746.2 / 745.6 / 745.5 / 745.3 |
| Mac OS 9.2.2, VM off, 256 KB / default cache | 21.03 / 21.04 | 3.47 / 4.09 | 745.2 / 744.5 |
| Mac OS 9.2.2, VM on (289–576 MB), default cache | 20.99–21.00 | 4.08–4.54 | 743.2–743.4 |

Low End Mac's Speedometer 4.02 table (https://lowendmac.com/benchmarks/speedo4.shtml) has the same G3/266 row
(21.05 / n/a / 3.54 / 745.5) and an iMac Rev. B (233 MHz G3) at 15.22 / 2.52 / 644.7; Mac Daniel's "Speeding Up a
Beige G3" (https://www.lowendmac.com/macdan/02/1028dk.html, 9.2.2) gives 21.03–21.04 / 3.55–4.51 / 745.3–745.4.
Published numbers are context only (different disk, cache, OS settings).

MacG3 against the 266 MHz Beige G3 (8.6 640×480 mean vs 8.1 VM off; 9.2.2 mean vs 9.2.2 VM on, default cache):

| | CPU | Disk | Math |
|---|---|---|---|
| 8.6 / real 8.1 | 6.21 / 21.05 = **0.30** | 3.86 / 3.54 = **1.09** | 480.6 / 745.5 = **0.64** |
| 9.2.2 / real 9.2.2 (VM on, default cache) | 6.09 / 21.00 = **0.29** | 2.89 / 4.08–4.54 = **0.64–0.71** | 472.8 / 743.3 = **0.64** |

Scaled linearly by clock (a rough guide only), the integer CPU test runs like a G3 at **~80 MHz** (0.30 × 267 MHz,
about a third of the Beige G3/266) and the FPU tests like one at **~170 MHz**. On 8.6 the disk (the core's SCSI path
to the image on the board's USB disk) is ~10 % faster than the real 1998 Quantum; on 9.2.2 it is ~30 % slower than
the real 9.2.2 figure (VM is on here, and 9.2.2's numbers on the real machine depend strongly on the disk-cache
setting, 3.47 vs 4.09). 9.2.2 is ~2 % slower than 8.6 on CPU and Math.

Other observations:
- **Color QuickDraw** is ~4–6× faster on 9.2.2 (8-bit 4.6 s, 16-bit 5.7 s) than on 8.6 (18.9 s / 35.2 s) at the same
  640×480 (not investigated; the two systems use different video drivers for the Rage Pro). No reference: Low End
  Mac gives no Color numbers.
- 1152×870 vs 640×480 on 8.6: CPU, Disk and Math 1–5 % *higher* at 1152×870 (two separate boots; not investigated),
  Color QD 7 % lower.
- **VM**: the 9.2.2 kit disk has virtual memory on (Speedometer's Hardware Information: Physical RAM 131072K, Logical
  RAM 525960K); 8.6 has it off (Logical = Physical). Left as it is (kit disk setting). On the real G3 VM costs < 0.3 %
  on CPU and Math.
- Hardware Information reports "Native CPU: MC68020" and "Computer: Power Macintosh": Speedometer 4 reads the 68K
  emulator's Gestalt, as on any Power Mac.

## 3. Download and install

Source (user's choice, only this one): https://www.macintoshrepository.org/33334-speedometer-4-02, file
**`Speedo402.sit`** (the page's HTTP button is a plain form POST with a "this is old software" confirm, no login or
captcha). 258,868 bytes, **md5 `01df62e0845e755ef7592530a9690292`**, sha1 `1b078d98…1edec2de` (= the sha1 the page
lists). Kept on the Mac in `~/Development/speedometer_dl/` (own folder, never run on the Mac).

Unpacked with `unar`/`lsar` (Homebrew): a StuffIt archive holding `Speedo402.img`, a DiskCopy (`dimg`/`ddsk`) file
whose data fork is a **raw 792,576-byte HFS volume** "Speedo402" (md5 `edf18ccd…`): `Speedometer 4.02` (APPL/sPd3,
rsrc 498,911 + data 193,396 bytes), `Machine Records` (MchT/sPd3, 64,696), `SS_Athlon5000` (someone's saved record,
not installed), Desktop files. hfsutils (`hmount` needs the image padded to 800 KB) exported the two files as MacBinary.

| Disk | Filesystem | Method | Installed as |
|---|---|---|---|
| 8.6 `macos86_scsi.img` (MiSTer2) | plain HFS (partition 3, "Mac OS 8.6") | on the Mac: copy of the image, `hmkdir`, `hcopy -m` (MacBinary in, type/creator/forks kept); the changed 512-byte sectors (13 runs, 1461 sectors: MDB, bitmap, catalog nodes, file data) written back on the board with `dd conv=notrunc` under the lock, only after the board image's md5 matched the copy's | `Mac OS 8.6:Applications:Speedometer 4.02:` (new `Applications` folder; app + Machine Records) |
| 9.2.2 `macos922.img` (MiSTer1) | HFS+ in an HFS wrapper ("untitled") | in the guest: a 1.44 MB HFS floppy image (`speedo402.img`, hformat + hcopy -m, md5 `a5e1c720…`, files at its root) on the SWIM3 drive (`run_main.sh FLOPPY=`; the ROM ejects a non-boot floppy, seam FLOPPY bit 1 re-inserts it), Finder drag of the floppy onto the hard disk (ADB mouse), folder moved into "Applications (Mac OS 9)", floppy ejected | `untitled:Applications (Mac OS 9):Speedometer 4.02:` |

No extensions, control panels or startup items were added; nothing in System Folder changed by the install. On first
launch the app shows a splash (click) and a shareware "Register / Not Yet" alert (Not Yet), and on Quit asks to save
the Machine Record (answered **No**). The disk test writes and deletes a 1 MB temp file on the tested volume.

`fsck_hfs -n`: macOS 27's `fsck_hfs` no longer checks plain HFS (it exits with a trap, also on the untouched 8.6
image), so the 8.6 image was checked by re-mounting it with hfsutils (catalog listing) and by the guest (Finder opens
the folder, the app runs; clean Shut Down after each run, no Disk First Aid at the next boot). 9.2.2 (HFS+, written by
Mac OS 9's own Finder): the image was pulled to the Mac after the runs (gzip stream under the lock, md5 `40e39237…`
on the board and on the Mac; this includes one more 9.2.2 boot by another session after mine) and checked read-only
(`hdiutil attach -readonly -nomount`, `fsck_hfs -n` on the Apple_HFS slice): "Checking non-journaled HFS Plus Volume
… The volume untitled appears to be OK."

## 4. How the runs were driven

`sw/g3cpu/tests/speedo/job.sh` (copied to the board as `/media/fat/macg3/speedo/job.sh`, not part of the kit; the Mac-side helpers `gk.sh` keys, `shot.sh`, `run1.sh` one Run All Tests, `mm.py`, `drag.py`, and `apply_sectors.sh` for the 8.6 sector write-back are next to it) under
`flock /media/fat/macg3/board.lock`: `cd macg3/main; NVSAVE=0 OS=… SECS=… [FLOPPY=…] sh run_main.sh`; `MON13=1`
clears MiSTer2's saved OSD Monitor (`config/MacG3.CFG` byte 0 = 0x10, Multiple Scan 20/21) for the run and puts the file
back after; `config/MacG3.s3` (the remembered floppy) is saved and put back. From the Mac: ADB keys (`g3core adb
tap/down/up`: Finder type-select + ⌘O to launch, ⌘A = Run All Tests, Return for the drive choice and the "no
monochrome" alert), the closed-loop ADB mouse of `macg3_mouse.py` for the clicks, Main_MiSTer screenshots read after
a 4 s wait (the stock reader in `macg3_mouse.py` gets a truncated PNG at 1152×870). One Run All Tests takes ~6.5 min.
Each session ended with Speedometer › Quit (don't save) and Special › Shut Down (NVSAVE=0: the guest Shut Down does
not leave a `nvram_86.bin` in the kit; one did after the first 8.6 session and was moved to
`macg3/speedo/nvram_86.bin.speedo_2140`).

## 5. Gotchas

- 8.6 type-select "app" picks **Apple Extras**, not Applications (and Cmd-O on its single item launched Register with
  Apple): type "applic".
- **One-bit copy error on MiSTer1**: the first `cp macos922.img macos922.img.pre_speedometer` (under the lock, guest
  not using that image, image mtime unchanged) differed from the source in exactly one byte (offset 246,739,222: 0x9E
  in the image, 0x96 in the copy). Re-copied with `echo 3 > /proc/sys/vm/drop_caches` before the md5: identical.
  Worth an md5 check after every big copy on MiSTer1 (USB disk or RAM).
- A **4 GB `cp` by another session** (`macos922.img.pre_speedometer` → `macos922_bw.img`, outside the board lock)
  during 9.2.2 run 3 made the board ~50 % iowait: that run was ~5 % slower and its disk test did not run (Disk 0.000,
  0 iterations). Discarded; runs 4–6 on an idle board.

## 6. Disk state, backups and `.pristine`

| Image (board) | Before (= `<img>.pre_speedometer`, md5 checked) | After the install + benchmark sessions | `.pristine` |
|---|---|---|---|
| `macos86_scsi.img` (MiSTer2) | `ebdb58ac…` | install alone `b18d61e5…`; after the two sessions `5398f3b9…` | `f231cd15…`, **not changed** |
| `macos922.img` (MiSTer1) | `80f0927c…` | after the session `40e39237…` (incl. one later boot by another session) | `87fe468e…` (2026-11-30, per §1a), **not changed** |

The `.pristine` copies are left alone: docs/boards.md says not to refresh `.pristine` without the user's OK, and the
current images already differ from them (both had been booted since). So **`RESTORE=1` takes Speedometer off again**
(and so does `RESTORE=cow`, which serves `.pristine`). To keep it after a restore: 8.6, repeat §3 on the restored
image (hfsutils, a few seconds); 9.2.2, rerun the floppy install (`OS=922 FLOPPY=/media/usb0/games/MacG3/speedo/speedo402.img`,
drag, ~5 min) or, with the user's OK, copy the current image over `.pristine` with the guest stopped.
Undo: with the guest stopped and under the lock, `cp <img>.pre_speedometer <img>` (md5 above).
Board files: `/media/fat/macg3/speedo/` (job.sh, run logs, progress copies, the 8.6 sector patch, the moved
`nvram_86.bin.speedo_2140`), `/media/usb0/games/MacG3/speedo/speedo402.img{,.pristine}` (MiSTer1).

## 7. Full Mac OS 8.6 install vs the kit 8.6 disk (2026-12-11)

Coordinator request: the same benchmark on the full 8.6 install (`macos86_full.img`, QEMU-built Recommended install
with ATI Graphics/3D/Video Accelerator, QuickDraw 3D etc., docs/disk_86_full.md), on a **copy**:
`/media/usb0/games/MacG3/macos86_full_speedo.img` (MiSTer2, `cp` under the lock, md5 `10966ff5…` = the original's
after `drop_caches`; the original full image, its `.pristine` and the kit disks untouched by this). Kit of that
evening: core **`4a08388b`** (`MacG3_ae1f670`, OSD/menu kit), JIT v7 `b020ecd6`, `run_main.sh` `84391bb9`; MGL
`macg3/speedo/macg3_full86.mgl` (= `macg3_main_86.mgl` with the copy's path) via `MGL=../speedo/macg3_full86.mgl
IMGOVR=… FLOPPY=…speedo402.img MON13=1 OS=86 sh job.sh`. The full disk is HFS+ (wrapper), so the install was the
floppy + Finder drag of §3 (into `Macintosh HD:Speedometer 4.02`, the disk root). Its **VM was on** (Memory control
panel default, logical RAM 132744K): switched **Off** in the copy's Memory control panel and restarted (logical =
physical 131072K) before the runs. 640×480 13" RGB for all.

| 640×480, VM off, core 4a08388b | run | CPU | Disk | Math | Benchmark Mix | FPU | Color QD (8-bit / 16-bit s) |
|---|---|---|---|---|---|---|---|
| Full 8.6 (`macos86_full_speedo.img`) | 1 | 6.244 | 4.175 | 484.640 | 12.349 | 3.099 | 2.262 (5.007 / 5.641) |
| | 2 | 6.250 | 4.237 | 486.219 | 12.472 | 3.079 | 2.277 (4.930 / 5.650) |
| | 3 | 6.251 | 4.272 | 485.996 | 12.613 | 3.113 | 2.272 (4.972 / 5.631) |
| Kit 8.6 (`macos86_scsi.img`), same session | 1 | 6.283 | 4.073 | 483.830 | 12.423 | 3.139 | 0.479 (18.554 / 34.939) |
| Kit 8.6, core d0867093 (§1, mean of 3) | | 6.209 | 3.864 | 480.6 | 12.67 | 3.08 | 0.473 (18.9 / 35.2) |
| 9.2.2, core d0867093 (§1, mean of 5, VM on) | | 6.089 | 2.890 | 472.8 | 12.27 | 3.04 | 2.349 (4.6 / 5.66) |

(Color QD rating = mean of the 8- and 16-bit ratings, computed where the window's average was covered.)

**Answer: yes.** With the ATI extensions the full 8.6 disk scores **Color QD 2.27**, like 9.2.2 (2.35) and 4.7× the
kit 8.6 disk (0.48): 8-bit 5.0 s vs 18.6 s, 16-bit 5.6 s vs 34.9 s. CPU, Math and the Benchmark Mix are the same
within 1 % (the extra extensions cost nothing measurable there); Disk 4.23 vs 4.07 (+4 %, HFS+ 2 GB volume vs the
kit's plain HFS 665 MB one).

Why: the full disk's `System Folder:Extensions` has **ATI Graphics Accelerator**, ATI 3D Accelerator, ATI Video
Accelerator, iMac ATI Driver, Apple QD3D HW Driver/Plug-In and QuickDraw 3D (+ IR, RAVE, Viewer), all enabled (no
"Extensions (Disabled)" folder; listed read-only from the Mac copy `~/Development/qemu/macos86_full.img`); the kit
8.6 disk (`macos86_scsi.img`, bare CD System Folder) has **no ATI extension at all** (hfsutils listing). The kit
disk has no display-driver file, so it runs on the card ROM's driver; the full disk also has `iMac ATI Driver` (a
driver update for the iMac's Rage Pro, installed for QEMU's mac99 host per disk_86_full.md), so which driver the
Rage Pro uses there, and whether the speed-up comes from ATI Graphics Accelerator or that driver, was not checked
(Extensions Manager / Apple System Profiler in the guest were not opened).

Core d0867093 → 4a08388b on the kit 8.6 disk (one run vs the earlier mean): CPU +1.2 %, Disk +5 %, Math +0.7 %,
Color +1 %: inside the run-to-run and boot-to-boot spread (§1), so the §1 numbers stand for the new kit.

Side notes: MiSTer2's Main_MiSTer had the "Mac OS X Install CD" in the CD-ROM slot (remembered OSD mount); Mac OS
mounts it and opens its window at startup on both disks, which catches Finder type-select (close it first). The
full disk reaches the Finder in 74 s (first boot of the copy) / 68 s (after the Restart) vs 42 s for the kit disk.
Screenshots: [full 8.6 run 3](img/speedometer/86full_640x480_run3.png),
[kit 8.6 on core 4a08388b](img/speedometer/86kit_core4a08388b_run1.png).
Board files: `macos86_full_speedo.img` (2 GB, with Speedometer, VM off; delete when not needed),
`macg3/speedo/macg3_full86.mgl`, `/media/usb0/games/MacG3/speedo/speedo402.img{,.pristine}` (MiSTer2 copy).

## 8. JIT round 14 (traces, x1) against the round 13 kit (2026-12-12)

On the user's ask to run Speedometer as part of the round 14 testing (`docs/jit_j5.md` §35). Core `4a08388b`,
`run_main.sh` `84391bb9`, kit disks as in §1/§7, 640×480 (MiSTer2 `MON13=1`), one Run All Tests per boot, order
K x1 x1 K on each board. K = round 13 kit i7 `fc867422` (`main/jitrom_fc867422.bin`), x1 = round 14 `6586c653`
(now `main/jitrom.bin`), chosen per boot with `run_main.sh FW=`. Driver: `sw/g3cpu/tests/speedo/session.sh` (close
all Finder windows, click the desktop, type-select + ⌘O down to the app, click the splash and **"Not Yet"** — Return
is "Register" and opened the registration form in two discarded first attempts; on 9.2.2 keys typed while the CD
window was in front launched the Mac OS 9.2.2 installer twice, quit at its Welcome screen, nothing installed). Every
boot ended in a clean guest Shut Down (AXI 0).

| 9.2.2 (MiSTer1) | CPU | Disk | Math | Benchmark Mix | KWhetstones/s | FPU | Color QD |
|---|---|---|---|---|---|---|---|
| K run 1 / run 2 | 6.118 / 6.042 | 2.904 / 2.899 | 471.4 / 471.6 | 12.226 / 12.265 | 16,926 / 16,909 | 2.992 / 3.027 | 2.352 / 2.358 |
| x1 run 1 / run 2 | 6.051 / 6.032 | 3.073 / 3.050 | 473.7 / 472.6 | 11.830 / 11.708 | 15,697 / 15,281 | 2.933 / 3.004 | 2.376 / 2.381 |
| x1 vs K (means) | −0.6 %, overlap | **+5.5 %** | +0.3 % | **−3.9 %** | **−8.4 %** | −1.0 %, overlap | +1 % |

| 8.6 (MiSTer2) | CPU | Disk | Math | Benchmark Mix | KWhetstones/s | FPU | Color QD |
|---|---|---|---|---|---|---|---|
| K run 1 / run 2 | 6.218 / 6.217 | 4.089 / 4.093 | 484.9 / 485.3 | 12.387 / 12.365 | 16,838 / 16,754 | 3.104 / 3.100 | 2.288 / 2.297 |
| x1 run 1 / run 2 | 6.193 / 6.197 | 4.179 / 4.167 | 486.2 / 483.8 | 12.077 / 12.070 | 15,978 / 15,972 | 3.050 / 3.080 | 2.324 / 2.324 |
| x1 vs K (means) | −0.4 % | **+2.0 %** | 0.0 % | **−2.4 %** | **−4.9 %** | −1.2 % | +1.4 % |

(9.2.2 Color QD = mean of the 8- and 16-bit ratings. 8.6 Color QD is now ~2.3, not §1's 0.47: the kit 8.6 disk
carries the ATI Graphics Accelerator since 2026-12-11, `docs/ati_86.md`.)

**Reading.** The boot gains of x1 (FINDER2 −5.3 % / −4.1 %) do not carry over to Speedometer's small native loops:
CPU is flat to −0.6 %, Disk is up (more of the disk path's guest code is traced), and the Benchmark Mix is **down
2.4–3.9 %, almost all of it KWhetstones (−5 to −8 %)** (Dhrystone, Towers, Sorts etc. within ±1 %). Likely cause, not
yet measured: a `bl` into a math routine pulls it into the caller's trace, and the routine's own same-page branches
(loops), patched links in its own code, become direct exits with a link cache inside the trace (the 50–80 M exits
§35 lists as Next 1). Two runs a side: differences under ~1 % are noise here.

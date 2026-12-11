# ATI extensions on the Mac OS 8.6 kit disk (2026-12-11)

Question (coordinator): the kit 8.6 disk (`macos86_scsi.img`) scores Color QuickDraw **0.48** in Speedometer 4.02,
the full 8.6 install (`macos86_full.img`) **2.27** and 9.2.2 **2.35** (docs/speedometer.md §7). Which ATI
extension gives the 2D speed-up, what does it cost, and should the kit disk get it?

**Answer: `ATI Graphics Accelerator` 3.8.9 alone gives all of it** (Color QD 0.48 → 2.28, 4.7×). `iMac ATI Driver`
does nothing on the Beige G3, ATI 3D / Video Accelerator add nothing to 2D. No measurable boot-time or Shut Down
cost, no CPU/FPU/Math/Disk change. Recommended kit change: add that one file to
`Mac OS 8.6:System Folder:Extensions:` (script `sw/g3cpu/tests/ati86/kit_ati_update.sh`). **Applied 2026-12-11** to
`macos86_scsi.img` and its `.pristine` on MiSTer2 with the user's OK: kit Color QD now 2.30 (§7).

## 1. Method

- Source files: `~/Development/qemu/macos86_full.img` (HFS+ wrapper, attached read-only on the Mac), files from
  `System Folder:Extensions` MacBinary-encoded (`~/Development/ati86/mb/`).
- Every candidate is a **copy** of the kit disk (pulled from MiSTer2 under `board.lock`, md5 `aec0f5d3…`), files added
  with hfsutils `hcopy -m` (`mkcand.sh`, plain HFS partition 1), turned into a 512-byte sector patch (`secdiff.py`),
  and applied on the board to a fresh `cp` of the kit disk (`prep.sh`, md5 checked before and after). Two copies
  `ati86_a.img` / `ati86_b.img` alternate because `MiSTer_MacG3` keeps the last MGL's image open.
- Boots on MiSTer2 only (MiSTer1 has no 8.6 image), each under `flock board.lock` (`ati_job.sh` → `speedo/job.sh`,
  MON13=1 = 640×480 13" RGB, NVSAVE=0); kit core **`4a08388b`**, JIT `b020ecd6`, `run_main.sh` `84391bb9`. Kit
  disk, kit config, MiSTer.ini unchanged (MON13 swaps MacG3.CFG byte 0 for the run and puts it back).
- In the guest (`drive.sh`, from the Mac): Speedometer 4.02 three runs (VM off, as on the kit), then Apple System
  Profiler → Extensions (screenshots), then Special → Shut Down.
- To see which extensions load, candidates A..F also get Apple System Profiler (Apple Menu Items) and Monitors &
  Sound (Control Panels) from the full disk; candidate A (those two only) is the control.

Candidates: **A** = ASP + M&S; **G** = A + ATI Graphics Accelerator; **I** = A + iMac ATI Driver; **GI** = A + both;
**F** = A + ATI Graphics Accelerator + iMac ATI Driver + ATI 3D Accelerator + ATI Video Accelerator (Apple QD3D HW
Driver / Plug-In left out: the kit has no QuickDraw 3D). **X** = kit + ATI Graphics Accelerator only (the proposed
kit change); **K0** = plain kit copy.

## 2. Speedometer 4.02 (640×480, VM off, core 4a08388b, 3 runs each)

| Disk | CPU | Disk | Math | Benchmark Mix | FPU | Color QD | 8-bit / 16-bit s |
|---|---|---|---|---|---|---|---|
| A (ASP + M&S, control) | — | 4.16 / 4.21 / 4.21 | — | 12.445 / 12.725 / 12.738 | 3.080 / 3.083 / 3.120 | **0.478 / 0.479 / 0.479** | 18.6 / 35.0 |
| G (+ ATI Graphics Accelerator) | 6.201 / 6.208 / 6.215 | 4.141 / 4.161 / 4.139 | 483.955 / 482.328 / 483.209 | 12.227 / 12.580 / 11.645 | 3.083 / 3.109 / 3.111 | **2.279 / 2.284 / 2.264** | 4.9 / 5.7 |
| I (+ iMac ATI Driver) | 6.211 / 6.217 / 6.209 | 4.151 / 4.163 / 4.191 | 483.817 / 484.233 / 483.833 | 12.463 / 12.791 / 12.825 | 3.087 / 3.135 / 3.112 | **0.478 / 0.480 / 0.480** | 18.6 / 34.9 |
| GI (+ both) | — | 4.19 / 4.19 / 4.21 | — | 12.354 / 12.653 / 12.655 | 3.020 / 3.072 / 3.060 | **2.292 / 2.306 / 2.298** | 4.8 / 5.6 |
| F (+ GA, iMac, 3D, Video) | — | 4.16 / 4.17 / 4.18 | — | 12.448 / 12.699 / 12.766 | 3.110 / 3.135 / 3.149 | **2.287 / 2.298 / 2.304** | 4.8 / 5.6 |
| Kit 8.6 (speedometer.md §7) | 6.283 | 4.073 | 483.830 | 12.423 | 3.139 | 0.479 | 18.6 / 34.9 |
| Full 8.6 (speedometer.md §7) | 6.25 | 4.23 | 485.6 | 12.48 | 3.10 | 2.27 | 5.0 / 5.6 |

(— = CPU/Math line not cropped for that set; the Benchmark Mix, which contains them, is in the table. Disk for
A/GI/F read from the Benchmark Mix window's Disk row.)

- **ATI Graphics Accelerator is the whole effect**: G = GI = F = full disk within 1 %.
- **iMac ATI Driver: inert on a Beige G3.** It is an ndrv whose match is `ATY,RageIIC_C` (iMac); the card here is
  `ATY,mach64_3DUPro` (ASP Devices: model `ATY,GT-C`, rev 92, vendor 1002, 6 MB VRAM), which keeps the ROM ndrv
  `.Display_ATImach64_3DR3`. ASP lists it "enabled" (an extension file, not a loaded driver); I = A = kit.
- ATI 3D Accelerator (RAVE engine, needs QuickDraw 3D RAVE, absent on the kit) and ATI Video Accelerator (QuickTime
  component) do not touch 2D QuickDraw: GI = F.
- CPU, Math, FPU, Benchmark Mix, Disk: no change beyond run-to-run spread (Mix run 3 of G was low, 11.6, once).

ATI Graphics Accelerator (`INIT`/`ATI `, resource fork only, 553K in ASP) is ATI's QuickDraw acceleration INIT; it
names the ROM driver (`.Display_ATImach64_3DR3`) and moves CopyBits/fills/text onto the Rage Pro 2D engine, i.e. it
runs on the FPGA core's GUI engine instead of the CPU.

## 3. Cost: boot time and Shut Down

Paired interleaved boots `K0 X X K0 X K0 K0 X` (kit copy vs kit copy + ATI Graphics Accelerator; each a fresh copy of
the kit disk with its patch, so every boot is a "first boot" of that copy), Finder from `run_main` "FINDER at",
Shut Down from the Mac's Special → Shut Down to the guest's Cuda POWER_DOWN:

| Boot | K0 | X | X | K0 | X | K0 | K0 | X |
|---|---|---|---|---|---|---|---|---|
| FINDER at (s) | 43 | 42 | 42 | 42 | 47 | 43 | 47 | 47 |
| Shut Down → POWER_DOWN (s) | 11 | 11 | 11 | 11 | 12 | 10 | 11 | 11 |

K0 mean 43.8 s, X mean 44.5 s: +0.75 s, inside the spread (both drift 42 → 47 s over the series); every Shut Down
clean. No boot or shutdown cost.

## 4. Visual checks

- 640×480 (all runs above): Finder, Speedometer windows, ASP, cursor normal; Speedometer's Color tests switch the
  screen to 8-bit and 16-bit and back by themselves, and the desktop came back right every time (no palette damage).
- **1152×870** (G copy, OSD monitor left at MultiScan 21in, `MON13=0`; Finder 48 s): desktop, menus, icons, cursor
  normal; Speedometer splash and dialogs drawn right; a Finder window dragged across the screen redraws cleanly
  behind and in place (`shots/vis_finder.png`, `vis_drag.png` in `~/Development/ati86/`). Clean Shut Down.
- Depth switching from Monitors & Sound was **not** testable: the kit disk has no Monitors & Sound, and the copy from
  the full disk refuses to open without `SystemAV` (not on the kit either). So on the kit the user cannot change depth
  anyway; nothing new to break there. Other OSD monitor modes (17in, VGA) not tried; 21in is the largest.

## 5. Recommendation and kit update

Add **only `ATI Graphics Accelerator`** to `Mac OS 8.6:System Folder:Extensions:` on `macos86_scsi.img` (MiSTer2;
MiSTer1 has no 8.6 image). Patch = 9 sector runs, 1115 sectors (X: `aec0f5d3…` → `dab76291…` on the copy pulled
for this work; the script rebuilds the patch from the image as it is on the day).

`sw/g3cpu/tests/ati86/kit_ati_update.sh` (run 2026-12-11 with `PRISTINE=1 GO=1`, §7):

- `sh kit_ati_update.sh` — dry run: pull the image under the lock (md5 checked), build the patch on the Mac, stage it
  in `/media/fat/macg3/ati86/kit_macos86_scsi.img/`; nothing on the board changes.
- `GO=1 sh kit_ati_update.sh` — also apply: under the lock, refused while a guest runs or if the image changed since
  the pull; backup `macos86_scsi.img.pre_ati` (md5 = before), dd the runs, md5 = expected after.
- `PRISTINE=1` — the same for `macos86_scsi.img.pristine` (the `RESTORE=1` / `RESTORE=cow` source). Proposed in the
  same step, with the user's OK: otherwise `RESTORE=1` silently removes the speed-up again. (The .pristine also lacks
  Speedometer, which was installed on the kit disk only, docs/speedometer.md; this change does not touch that.)
- Undo: guest stopped, under the lock: `cp macos86_scsi.img.pre_ati macos86_scsi.img` (and `.pristine.pre_ati`).

Release repo: if the kit disk ships, the same file must be added there (ATI Graphics Accelerator is from the Mac OS
8.6 CD/full install, Apple-distributed); not done here.

## 6. Files

`sw/g3cpu/tests/ati86/`: `mkcand.sh` (copy + hcopy + sector patch), `secdiff.py`, `prep.sh` / `ati_job.sh` (board,
under the lock; `MON13=0` env keeps the OSD monitor), `ati86_{a,b}.mgl`, `drive.sh` (Speedometer + ASP + Shut Down),
`bootdrive.sh` (Finder → Shut Down), `series.sh` (queue + drive a list), `kit_ati_update.sh`.
Mac: `~/Development/ati86/` (kit copy, MacBinary files, patches, screenshots `shots/`). Board (MiSTer2):
`/media/fat/macg3/ati86/` (patches, logs), `/media/usb0/games/MacG3/ati86_{a,b}.img` (test copies, delete when
done).

## 7. Applied to the kit (2026-12-11, user "do step 2" via the coordinator)

After the clean visual check: `PRISTINE=1 GO=1 sh kit_ati_update.sh` on MiSTer2 (under `board.lock`, guest stopped):

| Image (`/media/usb0/games/MacG3/`) | before | after | backup (md5 = before) |
|---|---|---|---|
| `macos86_scsi.img` | `aec0f5d32ac2a638638cd3067764cd5c` | `238641f34e4a67b6585d91414892a317` | `macos86_scsi.img.pre_ati` |
| `macos86_scsi.img.pristine` | `f231cd1581fb9ab45b7e2a81a505a729` | `352476310ec71d8683e79b801c599a01` | `macos86_scsi.img.pristine.pre_ati` |

(The kit disk's md5 changes on every boot, so `238641f3…` is only the state right after the update; the `.pristine`
md5 stays until changed on purpose. Nothing pins the old `.pristine` md5. Staged patches:
`/media/fat/macg3/ati86/kit_macos86_scsi.img{,.pristine}/`.)

Verify, kit disk itself (kit MGL, MON13=1 640×480, VM off), two boots:

| Boot | Finder | Speedometer run | CPU/Mix | Disk | Math | FPU | Color QD (8 / 16-bit s) | Shut Down |
|---|---|---|---|---|---|---|---|---|
| 1 | 48 s | 1 | Mix 11.683 | 2.019 | 366.5 | 2.930 | 2.045 (5.71 / 6.08) | clean |
| 2 | 48 s | 1 | Mix 12.246 | 4.103 | 484.1 | 3.021 | **2.291** (4.88 / 5.64) | clean |
| | | 2 | Mix 12.697 | 3.988 | 483.0 | 3.073 | **2.303** (4.81 / 5.65) | |

Boot 1's run was slow in every test (Disk half, Math −24 %): a guest-side hiccup on that run, not graphics; boot 2
matches the copies (G 2.28, kit before 0.48). **Kit 8.6 Color QD 0.48 → 2.30**, Finder 48 s (kit copies 42–47 s
the same morning; within the drift seen in §3).

Afterwards MiSTer2's `config/MacG3.s0` and `macg3/main/pram.bin` were put back from `macg3/osdfu/bak/` (s0
`0cb7939a`, pram.bin `ac8bc233`; the values before are kept in `macg3/ati86/*.before_restore`), so s0-s3, CFG,
pram.bin and MiSTer.ini again equal the osd-followups 06:14 restore set. Test copies `ati86_{a,b,test}.img` deleted.

Undo (guest stopped, under the lock): `cp macos86_scsi.img.pre_ati macos86_scsi.img` and
`cp macos86_scsi.img.pristine.pre_ati macos86_scsi.img.pristine`. Not done: release repo (ships the disk? add the
same file there), MiSTer1 (no 8.6 image).

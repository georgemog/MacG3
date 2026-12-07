# Mac OS 8.6 full-install disk (`macos86_full.img`, 2026-12-05)

A retail-style full install of Mac OS 8.6, made by Apple's own installer in QEMU, to replace the stripped
`macos86_scsi.img` (bare HFS volume off the CD + 8.0 driver, `mk_boot_disk.py --strip-xboo`).

| | |
|---|---|
| File | `<main checkout>/sw/disks/macos86_full.img` (gitignored, never commit) |
| Size | 2 GiB raw (2,147,483,648 bytes) |
| md5 | `258fdad6cb3dcc779d8717a86046207b` |
| Layout | Apple partition map, same as `macos922.img`: 2x `Apple_Driver43` (SCSI), 2x `Apple_Driver_ATA`, `Apple_FWDriver`, `Apple_Driver_IOKit`, `Apple_Patches`, `Apple_HFS` "Macintosh HD" at block 1544 (HFS wrapper + embedded HFS+), `Apple_Free` |
| System | System 8.6, Finder 8.6 (`vers` 1); `Mac OS ROM` 1.1.2 file present (NewWorld only, unused on a Beige G3) |
| Check | `fsck_hfs -n` clean (read-only attach on the Mac: `hdiutil attach -readonly -nomount -imagekey diskimage-class=CRawDiskImage`) |
| Board | MiSTer2 2026-12-05, on the kit of that day (core `MacG3_c833ec0`, JIT `658bad01`): **Finder at 95 s** (first boot), clean Shut Down (Cuda POWER_DOWN) 26 s after the power key (§ Board test). Not re-measured on the current kit (hires core `b8db5f20` + JIT m3 `103f71ab`, 8.6 Finder ~42 s on `macos86_scsi.img`) |

Checkpoint without QuickDraw 3D: `~/Development/qemu/macos86_full_noqd3d.img` (md5 `07545c0c2d44a4812150e3153d231f6c`).

## Why it is not built on g3beige

QEMU 11.1 OpenBIOS cannot boot Mac OS 8.6 at all:

- The 8.6 CD's `Mac OS ROM` bootinfo has `<COMPATIBLE>iMac,1 PowerMac1,1 PowerBook1,1`, so OpenBIOS stops with
  "this image is not for this platform" on both `g3beige` and `mac99`.
- Faking it at the OF prompt gets further but not to a desktop (OpenBIOS cuts input lines at about 75 chars, so type
  short lines):
  ```
  dev /
  " compatible" delete-property
  " PowerMac1,1" encode-string
  " MacRISC" encode-string encode+
  " compatible" property
  new-device " rtas" device-name finish-device
  device-end
  boot cd:,\\:tbxi
  ```
  On `g3beige` the ROM then fails "unable to find an interrupt controller node". On `mac99` it gets past that and
  loops forever (68k emulator at `68061034` re-trapping, NanoKernel at `00f11xxx`, screen stays on OF).
- The 9.2.2 CD does not boot on `g3beige` either (same interrupt-controller message); it boots on `mac99,via=pmu`.

So the disk was initialised and installed from Mac OS 9.2.2 running on `mac99`. Drive Setup writes the same
driver partitions whatever the emulated machine; Old World Macs (Beige G3) boot from ROM and ignore `Mac OS ROM`.

## Steps

Files live in `~/Development/qemu/` (outside the repo). Run script `run86full.sh`:

```sh
qemu-img create -f raw macos86_full.img 2G
./run86full.sh inst     # = qemu-system-ppc -M mac99,via=pmu -m 512 -boot d \
                        #   -drive file=Mac-OS-9.2.2.iso,format=raw,if=ide,index=2,media=cdrom,readonly=on \
                        #   -drive file=Mac-OS-8.6-apm-pm31.iso,format=raw,if=ide,index=3,media=cdrom,readonly=on \
                        #   -drive file=macos86_full.img,format=raw,if=ide,index=0,media=disk \
                        #   -g 1024x768x32 -qmp unix:qmp86.sock,server,nowait -display cocoa
./run86full.sh          # boot from the hard disk (mac99; it will not boot 8.6 under QEMU, see above)
```

1. Boot the 9.2.2 CD. `Utilities:Drive Setup` (from the 9.2.2 CD) → `<not initialized>` ATA 0/0/0 → Initialize,
   default "1 Mac OS" partition. Renamed the volume "Macintosh HD".
2. 8.6 CD: `Mac-OS-8.6-apm.iso` is the retail CD (bare HFS, `Mac-OS-8.6.iso`, md5 `43c76fa6…`) wrapped in an APM
   by `add_apm.py`. Under 9.2.2 on mac99 its `Mac OS Install` says "This program cannot run on your computer": the
   `IncompatHW` plug-in checks the device-tree `compatible` against `STR# 13577` in
   `Full Install Pieces:Install Mac OS 8.6`, and mac99 is `PowerMac3,1`. `Mac-OS-8.6-apm-pm31.iso` (md5
   `fd06f635…`) is a copy with one byte changed in that list, `PowerMac1,1` → `PowerMac3,1` (file offset
   279083609). Nothing else on the CD is changed; disabling the plug-in does not work (the shell requires it).
3. `Install Mac OS 8.6`: destination Macintosh HD, licence agreed (by the user), Options: **Update Apple Hard Disk
   Drivers off** (the 8.6 Drive Setup Lite cannot open on 9.2.2/mac99, and the 9.2.2 Drive Setup drivers are the
   ones known to boot on the core), Create Installation Report on. Recommended Installation.
4. The Recommended run installed Mac OS 8.6, Internet Access, Apple Remote Access, Personal Web Sharing, then hung
   in QuickDraw 3D: its sub-installer shows a welcome splash and a licence that stay hidden behind Mac OS Install,
   and the guest wedges (no Force Quit). Powered off; `fsck_hfs -n` clean.
5. `Install Mac OS 8.6` again → "Add/Remove": Text-to-Speech + Mac OS Runtime for Java, then ColorSync + English
   Speech Recognition (Recommended Installation each). Clean Shut Down; checkpoint copy.
6. QuickDraw 3D on its own: `Full Install Pieces:Software Installers:QuickDraw 3D:Installer` → Continue, licence
   (agreed by the user), install. Clean Shut Down.

Not installed (not part of the Recommended set): QuickDraw GX, Multilingual Internet Access.

Installed set (checked on the Mac, read-only): System/Finder 8.6, Appearance, Open Transport (AppleTalk, TCP/IP,
Remote Access, Modem), AppleScript, QuickTime 3 (+ MPEG, VR, PowerPlug, Musical Instruments), ColorSync, QuickDraw 3D
(+ IR, RAVE, Viewer), Speech Manager, Speech Recognition, English Text-to-Speech, MRJ, Location Manager, File/Web
Sharing, Internet Access (IE, Outlook Express, Netscape Communicator, Internet Setup Assistant), Apple Extras,
Sherlock (Find), Network Browser, Drive Setup, Disk First Aid. The Recommended install chose iMac-flavoured extras
for the mac99 host (`iMac ATI Driver`, `iMac Modem Extension`); they are harmless on a Beige G3 but can be removed
with Extensions Manager if they misbehave.

## Driving QEMU without a mouse

`q.py` (scratch, not in the repo) talks QMP: `screendump` → PNG, `sendkey` for typing (Finder type-select + ⌘O
opens anything by name), relative `input-send-event` moves (Mac OS acceleration makes them non-linear: about
0.35–0.46 px per unit; move, screenshot, correct). `hfsls.py` / `hfsget.py` list and extract files from a bare HFS
image on the host (used to find the installer pieces and the machine list).

## Board test (MiSTer2, 2026-12-05, with the user's OK)

Measured on the kit as it was on 2026-12-05 (core `MacG3_c833ec0`, JIT `658bad01`). The kit has since moved to hires core
`b8db5f20` + JIT m3 `103f71ab` (2026-12-07; 8.6 Finder ~42 s on `macos86_scsi.img`, docs/boards.md); the q86 test
kit below was set up with the old core path and firmware copy, and `macos86_full.img` has not been timed on the new kit. The kit
image is still `macos86_scsi.img` (swapping it for the full install needs the user's OK).

Test kit `/media/fat/macg3/q86/`: copies of `macg3/main`'s `run_main.sh`, `g3core`, `g3disk`, `g3mem.ko`,
`jitrom.bin` (md5 `658bad01…`), `lowmem`, `dfa_alert.py`, `macg3_net`, `mmidle.so`, `nvram_ab_false.bin`, `pram.bin`,
and `macg3_main_86.mgl` with the disk path changed (core `macg3/main/MacG3_c833ec0`, the kit's). Image on the USB
disk next to the kit image: `/media/usb0/games/MacG3/macos86_full.img` (+ `.pristine` copy, md5 verified after the
upload). `macg3/main/` and `macos86_scsi.img` untouched.

```sh
cd /media/fat/macg3/q86 && flock /media/fat/macg3/board.lock env KIT=/media/fat/macg3/q86 OS=86 SECS=300 \
  IMGOVR=/media/usb0/games/MacG3/macos86_full.img sh run_main.sh
```

(`IMGOVR` is required: `OS=86` otherwise expects `macos86_scsi.img` and refuses the MGL.)

Run 1 (first boot of the fresh install; DISK=ddr write-through, NET=1, MMIDLE=20): OF ok 6 s, `bye` 19 s,
**FINDER at 95 s**, derr 0 throughout; after the 300 s watch the script's ADB power key → **guest Shut Down (Cuda
POWER_DOWN) after 26 s**. g3disk: R 7967 req / 55,933 sectors, W 924 req / 8,814 sectors, 0 AXI errors; 52.6 MIPS
average. For comparison the kit 8.6 image (`macos86_scsi.img`) reaches the Finder in ~62 s on the same firmware
family; the full install loads many more extensions (QuickTime, OT/ARA, speech, QD3D, MRJ libraries, ColorSync),
and a first boot also writes new preferences, so a warm second boot should be a little faster (not measured yet).
The image on the board now has those first-boot writes; the `.pristine` copy is the uploaded original.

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
| Board | not yet tested on MiSTer2 (needs the user's OK; plan below) |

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

## Board test plan (MiSTer2, needs the user's OK)

```sh
ssh root@192.168.1.98 mkdir -p /media/fat/macg3/q86
scp sw/disks/macos86_full.img root@192.168.1.98:/media/fat/macg3/q86/
# MGL: copy macg3/main/macg3_main_86.mgl to q86/, point it at q86/macos86_full.img
ssh root@192.168.1.98 'cd /media/fat/macg3/main && flock /media/fat/macg3/board.lock env KIT=/media/fat/macg3/q86 OS=86 sh run_main.sh'
```

Record Finder time and a clean Shut Down. Do not replace the kit image `macos86_scsi.img` or touch `macg3/main/`.

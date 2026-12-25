# Mac OS X 10.2 Jaguar: ATIRagePro kext panic (root cause)

Status 2026-12-24: diagnosis only. Nothing in RTL, firmware, launcher or `MiSTer_MacG3` changed.
Kit core 142fa5c3, MiSTer2 (8.6 + OS X kit).

## Symptom

The Jaguar install CD boots through OF and BootX into the kernel. Darwin 6.0 (xnu-344) then panics during
IOKit start. The screenshot is `img/jaguar_cd_panic_atiragepro.png`:

```
panic(cpu 0): 0x300 - Data access
PC=0x0EC94C18 MSR=0x00009030 DAR=0x00000338 DSISR=0x40000000 LR=0x0EC94964 R1=0x0812BBD0
Backtrace: 0x0E73E2C4 0x0EC9484C 0x00213A38 ...
Kernel loadable modules in backtrace:
  com.apple.ATIRagePro(1.2.0)@0xec85000 (deps IONDRVSupport, IOGraphicsFamily, IOPCIFamily)
  com.apple.iokit.IOPCIFamily(1.2)@0xe739000
```

This is a kernel panic (a data access to `NULL + 0x338`). It is not a kext load failure or a hang. It looks
like a hang only because the panic text goes to the kernel console in VRAM (BAR0 at 0x82000000) while HDMI
keeps showing BootX's grey screen. It is the same with PVR 750 or 7400 and with `-x`, because BootX loads
the kext from `Extensions.mkext` either way.

## Where it faults

ATIRagePro 1.2.0 is an `MH_OBJECT`. Its image is loaded at 0x0EC85000 and `__text` (vmaddr 0) starts at
image + 0x1000. So PC is `__text` 0xEC18 and LR is 0xE964:

| addr (`__text`) | function | instruction |
|---|---|---|
| 0xEC10 | `ATIRagePro::waitForTimeStamp(unsigned long)` | `lwz r11,0x43c(r3)` (register aperture pointer) |
| 0xEC14 | | `li r10,0x338` |
| **0xEC18** (PC) | | `lwbrx r9,r11,r10`: reads GUI_STAT (0x338, bit 0 GUI_ACTIVE) with r11 = 0 |
| 0xE960 / 0xE964 (LR) | `ATIRagePro::stop(IOService*)` | `bctrl` on vtable 0x554 (waitForTimeStamp) |
| 0xE848 / 0xE84C (backtrace) | `ATIRagePro::start(IOService*)` | failure path: `this->stop(provider)` |

The saved state in the panic RAM dump (savearea at phys 0x01415080, from the Jaguar session's 256 MB dump)
agrees: r3 = r30 = this = 0x018CD000, **r11 = 0**, r10 = 0x338, r9 = vtable 0x0EC9AF80.

So `start()` failed, its cleanup called `stop()`, and `stop()` waits for the 3D engine through the register
mapping that `start()` never made. The NULL dereference is an Apple bug in that error path. The question is
why `start()` fails on our machine.

## Why start() fails

`ATIRagePro::start` (`__text` 0xE598-0xE86C), in order:

1. `IOAccelerator::start`; zero the fields (0x43C register pointer = 0, ...); create the `ATIRProMemory` (0x470).
2. `provider->getDeviceMemoryWithRegister(0x18)` (IOPCIDevice vtable 0x578) -> `this+0x8C`; **NULL -> fail**.
3. `provider->mapDeviceMemoryWithRegister(0x18, 0)` (0x57C) -> 0x46C; `getVirtualAddress` -> 0x43C.
4. `getDeviceMemoryWithRegister(0x10)` and map BAR0 + 0x7FFC00, 1 KB (register block 0 in the big-endian
   aperture), overwriting 0x43C; read CHIP_ID at 0xE0; `initialize_hardware`; success.

Step 2 needs **BAR2 (config 0x18), the 4 KB register aperture**. The ATIRagePro object in the panic RAM
(phys 0x0158A000, found by its vtable and by `+0x420 = 0x4000` from start) has `+0x8C = 0`, `+0x46C = 0`,
`+0x43C = 0` and `+0x470` set. So the failure is at step 2.

IOPCIFamily 1.2 gets a PCI nub's `IODeviceMemory` from the device tree only:
`IOPCIBridge::getNubResources` -> `isDTNub` -> `getDTNubAddressing` (vtable 0x568), which parses
`assigned-addresses` and nothing else. It never sizes BARs from config space for an OF nub, and
AppleGracklePCI does not override this. So BAR2 exists for IOKit only if Open Firmware put a `0x18` entry
in `assigned-addresses`.

### The device tree we hand the kernel

From the flattened tree in the panic RAM, node `ATY,mach64_3DUPro@12`:

```
reg                 00009000 00000000 00000000 00000000 00000000    config space
                    02009010 00000000 00000000 00000000 01000000    BAR0, 16 MB
assigned-addresses  82009010 00000000 82000000 00000000 01000000    BAR0 only
```

There is no BAR1 (I/O, 0x14) and no BAR2 (0x18) entry. This comes from the Beige G3 ROM, not from our RTL. The
ROM carries the FCode for this card (PCIR vendor 0x1002 device 0x4750 class 030000; FCode header at ROM
0x33DD3C, `ATY,Fcode` 1.49). Its `reg` is built in one straight-line, unconditional sequence (ROM about 0x33FE40):

```
my-address my-space encode-phys 0 encode-int encode+ 0 encode-int encode+           \ config
my-address my-space 02000010 or encode-phys encode+ 0 encode-int encode+
                                          01000000 encode-int encode+ " reg" property  \ BAR0 16 MB
```

OF assigns addresses from `reg`, so BAR2 is never assigned or published. The FCode itself only uses BAR0,
plus BAR1 internally through `map-in` for its own I/O. The GT-B FCode copy (0x342000) has the same sequence.

Our `rtl/ragepro.v` implements BAR2 correctly (4 KB, sizable, decoded at line 219), so the model is not at fault.

### Why 10.1 boots and 10.2 does not

The 10.1 install CD's ATIRagePro is 1.1.0, and its `IOPCIMatch` is `0x47491002` only (Rage Pro "GI"). It never
matches our 0x4750, so on 10.1 the kext never starts. The 10.2 kext 1.2.0 matches
`0x47491002 0x47501002 0x4c4e1002`, so Jaguar is the first release that runs this code on our chip. The 10.1
framebuffer path (IONDRV + the ROM's ATI NDRV, BAR0 only) is the same in 10.2 and is fine.

No other kext in the 10.2 mkext (AppleGossamerPE, AppleGracklePCI, IONDRVSupport, ...) adds BAR2 to the ATI
node.

### Open question: real hardware

Everything above is Apple's ROM and Apple's kexts. So a real Beige G3 with this ROM (checksum 79D68D63) should
build the same tree and panic the same way, unless its OF assigns BARs in a way we have not seen. A real Beige
G3 OF dump of `ATY,mach64_3DUPro` (`reg`, `assigned-addresses`) would settle it; the mailing-list copies found
online are gone. Real-world reports of 10.2 on Beige G3 mention graphics-driver trouble, but none is specific
enough to confirm this. The diagnosis of *our* panic does not depend on this.

## Proposed fixes

1. **Keep the workaround (recommended for the install).** The Jaguar session's `Jaguar_Disc1_noati.iso`
   strips ATIRagePro's personality from the CD mkext. After the install, do the same on the installed disk:
   move `/System/Library/Extensions/ATIRagePro.kext` aside and delete `Extensions.mkext` /
   `Extensions.kextcache`. The only loss is the IOAccelerator (Rage Pro GL / 2D accel client). The
   framebuffer (IONDRV) is unaffected. We do not model the Rage Pro 3D/setup engine or command-buffer bus
   mastering that this kext drives, so accel would probably not have worked anyway.

2. **Publish BAR2 in OF (experimental, no RTL change).** Add an `nvramrc` patch to the OS X NVRAM image
   (`nvram_osx.bin`, built by `sw/g3cpu/tools/nvram_gen.py`) that runs after the PCI probe and does three things:
   - writes BAR2 = 0x83000000 (config 0x80009018 through Grackle CF8/CFC; it is inside the JIT's guest PCI
     window 0x80000000-0x83FFFFFF and clear of BAR0 0x82xxxxxx);
   - appends `02009018 0 0 0 1000` to `reg`;
   - appends `82009018 0 83000000 0 1000` to `assigned-addresses` of `/pci/ATY,mach64_3DUPro`.

   Then `start()` passes step 2. **Risk:** `start()` then calls `initialize_hardware` / `reset_GUI` /
   `set_display_mode_and_vram` and later submits command buffers. These touch engine state that
   `ragepro_2d.v` does not model and poll GUI_STAT, so the panic may become a hang or bad output. Try it only
   if accel is wanted.

3. Not proposed: changing the device ID. The ROM matches its FCode by 0x4750, so the OF display would go away,
   and 0x4749 would also make the 10.1 kext match. Patching Apple's FCode in the ROM image is also not
   proposed (we do not ship Apple code).

## How to test

- **Confirm the tree at the OF prompt** (`of.sh`, see boards.md): run `dev /pci/ATY,mach64_3DUPro .properties`.
  Expect `assigned-addresses` with one entry. `80009018 FEC00000 rl! FEE00000 rl@ .` should print 0, meaning
  OF never programmed BAR2.
- **Workaround:** boot the original Jaguar CD with `-v` and the kext moved aside on the target (or the noati
  CD). Expect no panic, the installer UI on HDMI and IOKit past IOAccelerator.
- **Fix 2:** with the nvramrc patch, the OF check shows the second `assigned-addresses` entry and BAR2 reads
  0x83000000. Booting the unmodified CD with `-v`: the kext's `start()` must not take the stop path. Watch for
  a GUI_STAT busy-wait (hang) once the accelerator starts, and keep the noati CD as the fallback.

## Side findings (from the Jaguar session, not fixed)

- `run_main.sh:342`: `GDC="-c $CD"` is unquoted, so a CD file name with a space breaks `g3disk` and the run
  falls back to hps_io.
- JIT: AltiVec opcodes under PVR 750 log "unknown opcode" and do not raise a program exception
  (`ppc_opc_invalid` returns 0); a real 750 traps.
- Kernel console output during a panic goes to VRAM (BAR0) while HDMI shows BootX's grey screen, so panics
  look like hangs.

## Evidence files (scratch, not in the repo)

The panic RAM dump with its tree and savearea, the extracted 10.2 mkext kexts (ATIRagePro, IOPCIFamily,
AppleGracklePCI) and the 10.1 ATIRagePro 1.1.0 are in the session scratchpads. Disassembly used capstone
(Mach-O `MH_OBJECT` parser plus relocations, to resolve vtable slots).

## Install on MiSTer2 (2026-12-24, jaguar session)

Kit as installed (core `142fa5c3`, `MiSTer_MacG3` `eb585b04`, launcher `ea1de161`, `jitrom.bin` `895b2ae2`); no kit
file changed. Media: the user's `Jaguar_Disc1 converted.iso` / `Jaguar_Disc2.iso` (2048-byte APM, `Apple_HFS`
"Mac_OS_X" at map entry 9 = OF partition 8, Old World boot code: BootX 0xC1000 bytes at 0x01C00000, entry
0x01C00CB0). Files on MiSTer2 (`/media/usb0/games/MacG3/`): `Jaguar_Disc1.iso` (copy without the space,
cmp-identical), `Jaguar_Disc1_noati.iso` (md5 `c2da46af`), `MacOSJaguar.img` (6 GB). Private folder
`/media/fat/macg3/jaguar` (MGLs `jag_inst.mgl` / `jag_noati.mgl`, `jag_run.sh` = `run_main.sh` by hand with
`OS=osx IMGOVR=... CD=... BOOT=cd|hd CDBUS=ide1 BARGS=...`, `shot.sh`, `res/`, `bak/`).

Steps that worked:

1. **Patched CD** (`sw/g3cpu/tools/jaguar/noati.py`, `mkext.py`): mount Disc 1 read-only on a Mac, copy
   `System/Library/Extensions.mkext`, run `noati.py orig.mkext Jaguar_Disc1.iso Jaguar_Disc1_noati.iso`. The
   install CD has no kexts outside the mkext (only `AppleNDRV`), so BootX's safe-boot `-x` does not help.
2. **Boot the CD** from IDE1 with the target on IDE 0 (OSD Boot from CD-ROM, or `jag_run.sh`): OF `0 bootr` with
   `boot-device ide1/@0:8,\\:tbxi`; the installer is up at ~150 s, 1152x870 through the ROM's NDRV (no panic).
3. **Target volume**: **Mac OS Extended** as Jaguar's Disk Utility makes it (HFS wrapper `BD` + embedded `H+`).
   The run that worked installed onto such a volume ("Macintosh HD1"): the user ran the second install at the
   board and, in the installer's destination-disk screen, used Options to erase and reformat the drive
   (Mac OS Extended). A plain HFS+ volume made by a modern `newfs_hfs` mounts in the installer, takes the Old World
   StartupFile (BootX written into the HFS+ startup file and the APM boot fields) and then fails: "Disk (disk0s3)
   could not be mounted for installation" / "Couldn't prepare volume for installation". Keep the volume at APM
   entry 3 so the kit `nvram_osx.bin` (`boot-device ide0/disk@0:3`) boots it (`MacOSJaguar.img`: APM like
   `MacOSPuma2.img`, 128 MB `Apple_Free` first, volume at block 262208).
4. **Install** (Easy Install, ~1.35 GB written): ~3 h on the board (11:45-14:45); "Preparing" the localized
   packages alone ~45 min, the closing installer script ~20 min with almost no disk writes. The installer then
   restarts into the CD again (BOOT=cd): stop there.
5. **Strip the kext on the installed disk** (Linux on the board has no HFS+): copy the image to a Mac (`scp`,
   ~20 min for 6 GB), `diskutil mount` the APFS clone of it (modern macOS mounts the wrapped HFS+ read-write;
   `mount_hfs` without root does not), move `/System/Library/Extensions/ATIRagePro.kext` to
   `/System/Library/Extensions.disabled/`, delete `/System/Library/Extensions.mkext` and
   `/System/Library/Extensions.kextcache`, unmount, and write back only the changed 1 MB blocks (9 of 6144, APM
   untouched), md5 per block. Send blocks as files: `dd count=1` reading from an ssh pipe short-reads and writes
   partial blocks. Without this step the installed system hangs at ~140 s on the BootX screen (same panic).
6. **First boot from IDE 0** (`-v`): no panic, SystemStarter at ~150 s, Aqua at ~330 s, the installer's
   "Additional Software" (Disc 2) at ~480 s, Setup Assistant after Quit. Disc 2 was skipped: `g3disk` opens the CD
   image once at start and does not follow an OSD disc change, so swapping discs needs the guest's eject plus a
   new run (or g3disk media-change support).

Tools: `sw/g3cpu/tests/osxui.py` drives the OS X GUI from screenshots (pointer pinned at (0,0), bitmap learnt there,
closed-loop moves); it loses the pointer while it is an I-beam (use keys there). `macg3_mouse.py` needs Mac OS 8/9
low memory, and its `shot()` deletes the old files in `/media/fat/screenshots/MacG3`.
7. **Setup Assistant** (registration, admin account) done by the user at the board; then the Finder + Dock.

Results (kit, no kit file changed):

| Run | Result |
|---|---|
| IDE 0, `jag_run.sh hd2` (`-v`, first boot after the strip) | Finder + Dock after Setup Assistant; scripted Shut Down (TERM -> mouse wiggle, ADB power key + Return): Cuda POWER_DOWN 46 s after the key, AXI errors 0 |
| IDE 0 cold boot through the launcher (core load of `jag_hd.mgl`, IDE 0 only; `disk: osx`, OSD 0x1150) | `0 bootr` at 11 s, Dock at ~277 s, Finder menu bar ~309 s after the core load (screenshot `docs/img/jaguar_finder_dock.png`) |
| OSD Power key route (`macg3_launch.sh power` = the OSD item) + Return on the Shut Down dialog | Cuda POWER_DOWN 24 s after the power key, session ended, core #1 STOPPED, AXI errors 0, board.lock free |

Jaguar's Dock (~277 s) is ~110 s behind 10.1's on the same kit (~155-170 s); first boots after the install
do extra work (kext cache rebuild without `Extensions.mkext`), so a later boot may be faster. `g3ossniff.py`
reports the installed Jaguar disk as `osx` (CoreServices blessed), so OSD Mac OS = Auto picks it from IDE 0.
Open: Disc 2 (Additional Applications, printer drivers) not installed; the 3D accelerator stays disabled.

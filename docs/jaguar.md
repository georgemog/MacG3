# Mac OS X 10.2 Jaguar: ATIRagePro kext panic (root cause)

Status 2026-12-25: **fixed on branch `claude/jaguar-ati`** (not in the kit): an `nvramrc` patch publishes BAR2 and
Jaguar boots with ATIRagePro.kext loaded and attached (section "Fix: ATIRagePro running", below). The 2026-12-24
diagnosis follows unchanged. Kit core 142fa5c3, MiSTer2 (8.6 + OS X kit).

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

## Fix: ATIRagePro running (2026-12-25, branch `claude/jaguar-ati`)

Result: Jaguar boots from IDE 0 to the Finder and Dock with `com.apple.ATIRagePro (1.2)` in `kextstat` and
`ATIRagePro` attached in `ioreg`, with WindowServer's 2D client (`ATIR32DContext`, from `ATIRageProGA.plugin`) and
an `ATIR3Surface` under it. No panic, no hang, display correct, clean Shut Down. Fix 2 above was enough to make the
kext run on the **kit core**; one RTL change (CONFIG_CNTL) makes its VRAM address right.

### 1. BAR2 in the device tree (`sw/g3cpu/tools/jaguar/atibar2.of`, `atibar2.py`)

Checked at the OF prompt first: `assigned-addresses` has BAR0 only and BAR2 reads 0. Two things make the obvious
nvramrc patch fail:

- **nvramrc runs before the PCI FCode probe.** At that point `/pci/ATY,mach64_3DUPro` does not exist ("can't find
  device"), and the probe then sizes and rewrites the BARs. So the patch redefines `bootr` (defined by Apple's OS X
  nvramrc patch; the launcher and `run_main.sh` type `0 bootr`, `boot-command` is `0 bootr`), and the new `bootr`
  patches the tree and then calls the old one, right before BootX loads.
- **The OF block is 2 KB and Apple's OS X patch fills it**: 199 bytes are free, the patch is exactly 199. Hence the
  terse Forth: the OS X patch's own `$D` (find-device) and `$p` (`0 to my-self property`), the `pci` alias
  (`pci/@12` is the ATI node), and a `"(hex)"` literal for the whole property. Apple's `property` stores a pointer,
  so the literal must go through `encode-bytes` (without it the next string overwrote the first byte).

```
: bootr 80009018 fec00000 rl! 83000000 fee00000 rl! " pci/@12" $D " "(8200901000000000820000000000000001000000
8200901800000000830000000000000000001000)" encode-bytes " assigned-addresses" $p bootr ;
```

(one line in the image). `rl!`/`rl@` on Grackle CF8/CFC are little-endian-correct (`80009010 ... rl@` reads
0x82000000). BAR2 = 0x83000000 lies inside the JIT's guest PCI window (0x80000000-0x83FFFFFF) and clear of BAR0
(16 MB at 0x82000000). OF itself cannot read 0x83000000 (no OF mapping: DSI); the kernel maps it, and from the HPS
`devmem 0xC30004E0` (H2F window) returns CHIP_ID through BAR2. `reg` is left as it is: IOPCIFamily 1.2 reads only
`assigned-addresses`, and there is no room.

`atibar2.py nvram_osx.bin nvram_jag.bin` appends the patch to the template's nvramrc (before its last
`unselect-dev`) and rewrites the checksum; it refuses an image that is already patched or has no OS X patch.
The result is byte-identical to the image tested. Neither image is in the repo (Apple's nvramrc patch).

### 2. What the kext does once start() passes (disassembly of 1.2.0)

- `start()` only *fetches and maps* BAR2 (`getDeviceMemoryWithRegister(0x18)`, `mapDeviceMemoryWithRegister`);
  its own register I/O then goes through a 1 KB map of **BAR0 + 0x7FFC00 (register block 0)**, which overwrites the
  BAR2 pointer at `this+0x43C`. Block 1 (3D setup regs) is never mapped by the kernel side.
- `initialize_hardware` = `reset_GUI` + `set_display_mode_and_vram`:
  - `reset_GUI`: GEN_TEST_CNTL bit 8 off/on, writes 0 to GUI_STAT/FIFO_STAT, BUS_CNTL |= 0x00A00000, DP_PIX_WIDTH
    from CRTC_GEN_CNTL, DP_WRITE_MASK, scissors (0..0xFFF, 0..0x3FFF), CLR_CMP_*, DST/SRC_OFF_PITCH from
    CRTC_OFF_PITCH, SRC_CNTL 0, DST_CNTL 0x23; waits for FIFO_STAT[15:0] <= 2, then **for GUI_STAT bit 0 = 0 with no
    timeout** (`thread_block` loop). Our FIFO drains and GUI_STAT goes idle, so it returns.
  - `set_display_mode_and_vram`: reads CRTC_H/V_TOTAL_DISP, CRTC_OFF_PITCH, CRTC_GEN_CNTL, MEM_CNTL[3:0] (VRAM size
    table: 1/3/7/9/B/F = 1/2/4/6/8/16 MB; ours reads 7 = 4 MB at the OS X desktop), and **CONFIG_CNTL[13:4]**:
    `IOMemoryDescriptor::withPhysicalAddress(CONFIG_CNTL << 18 & 0xFFC00000, vram)` is the VRAM descriptor that
    `ATIR3Surface` hands to GL / full-screen surfaces. The LT Pro (0x4C49) overlay path is skipped for 0x4750.
- `waitForTimeStamp` / `sleepForTimeStamp` poll GUI_STAT bit 0 (10 M tries, then give up); `submit_buffer`
  writes (offset, value) pairs into block 0 after waiting for FIFO_STAT free entries. `ATIR32DContext::write_regs`
  / `read_regs` take register offsets from the user client (the GA plugin): 2D engine registers.
- On our card the GA plugin is used: at the desktop the 2D registers change between reads (scissors, DST pitch
  0x0207A800 = 1152 px), i.e. WindowServer draws through `ragepro_2d.v`. Terminal scrolling, Finder windows and
  the Dock looked right.

### 3. RTL change: CONFIG_CNTL AP_LOC (`rtl/ragepro.v`, model `sim/ragepro/ragepro.cc`)

CONFIG_CNTL was plain register RAM and read 0 (nothing writes it on our boot path), so the kext's VRAM descriptor
pointed at **physical 0 (system RAM)**. On the PCI Rage Pro CFG_MEM_AP_LOC [13:4] is the linear aperture
address [31:22]; it now reads BAR0[31:22] (0x208 for 0x82000000), read-only, the other bits from the RAM.
Mac OS 8/9 are unaffected (the NDRV does not use it; smokes below). `tb_ragepro` (RTL vs model lock-step) both
seeds PASS. On the kit core nothing used the wrong descriptor in our tests (it is for GL and full-screen
surfaces), but GL would have mapped low RAM as VRAM.

### Not covered

- **3D / OpenGL (RAVE)**: the setup engine, texture paths and command-buffer bus mastering (`IOMallocContiguous`
  "GART", block 1) are not modelled. Nothing at boot or in the Finder uses them; a GL application would. Not
  tested. Earlier 3D notes: branch `claude/ragepro-3d-rave-a4edad`, `docs/phase5b.md` §9.
- Real Beige G3: still open whether a real machine publishes BAR2 (see above).

### Tests (MiSTer2, kit core 142fa5c3 unless noted)

Test disk `MacOSJaguar_ati.img` = `MacOSJaguar.img.pristine` (new, md5 39539a3d = the working disk) with
`ATIRagePro.kext` moved back from `Extensions.disabled` and `Extensions.mkext` / `Extensions.kextcache` deleted (edit
on a Mac APFS clone, 28 changed 1 MB blocks sent as files; `fsck_hfs -n` clean; a modern `fsck_hfs -y` would
rewrite the 10.2 hard-link records into the 10.5 chain format, so it was not used). The working disk is untouched.
Board scripts in `/media/fat/macg3/jagati` (`jrun.sh`: holds board.lock, so the launcher stands down, loads the
core, `run_main.sh` with `NVSAVE=1 NVF=nvram_jag.bin` (copy of the patched template) and a private PRAM).

| Run | Result |
|---|---|
| t1: Jaguar, `-v`, first boot (no mkext) | no panic, Finder + Dock ~420 s; Terminal: `kextstat` ATIRagePro (1.2), `ioreg` ATIRagePro + ATIR32DContext + ATIR3Surface; TERM -> Shut Down, Cuda POWER_DOWN 51 s, AXI errors 0 |
| t2: Jaguar, no `-v`, second boot | Finder + Dock by ~260 s (kext disabled: ~277 s); Shut Down 41 s, AXI 0 |
| puma1: 10.1 `MacOSPuma2.img` + patched NVRAM | Finder + Dock by 230 s; Shut Down 31 s, AXI 0 (10.1's kext does not match 0x4750) |
| **Core `04089f83`** (this branch: CONFIG_CNTL; Quartus 17.0 seed 9 as the kit: setup +0.221 ns, hold +0.208 ns, 30,285 ALMs; box `~/Development/MacG3-jagati`) | |
| t3: Jaguar, no `-v` | Finder + Dock; CONFIG_CNTL reads 0x00002080 (AP_LOC 0x208 = 0x82000000); `kextstat` ATIRagePro (1.2), `ioreg` ATIRagePro + ATIR32DContext + ATIR3Surface (`img/jaguar_atiragepro_kextstat.png`) |
| t4: Jaguar, no `-v` | scripted Shut Down (power key + Return): Cuda POWER_DOWN 42 s, AXI errors 0 |
| s101: 10.1 `MacOSPuma2.img`, kit `nvram_osx.bin` | Finder + Dock by 245 s; Shut Down 31 s, AXI 0 |
| s86b: 8.6 `macos86_scsi.img` (SCSI 0) | Finder 42 s (kit reference 42 s); Shut Down 21 s, AXI 0 |
| s922: 9.2.2 on **MiSTer1** (`macos922.img`; MiSTer2 has no 9.2.2 disk) | Finder 97 s (kit reference 96-97 s); Shut Down 21 s, AXI 0 |

Board notes: loading a MacG3 core makes the launcher boot Mac OS unless `board.lock` is held (`jrun.sh` and
`smoke.sh` load the core inside their own `flock`). An 8.6 `run_main.sh` with a disc in the OSD CD slot boots the CD
and saves `nvram_86.bin` (NVSAVE=1 is its default): smokes need `BOOT=hd` and a private `NVF=`.

### Kit integration (done 2026-12-26, user "Do the ship it tasks")

Merged as `6f9034f`; installed on both boards with `sw/g3cpu/tests/jagati/atikit_install.sh` (board.lock, Menu
core; old files in `macg3/backup/jagati_20261226/`):

1. NVRAM: `main/nvram_osx.bin` `dba56f03` -> **`250627b1`** (`atibar2.py` of the old one; byte-equal to the tested
   `nvram_jag.master`). It is the template for every OS X boot.
2. Core: `_Computer/MacG3.rbf` and `main/MacG3_04089f83.rbf` **`04089f83`** (CONFIG_CNTL), kit MGLs repointed.
3. The real `MacOSJaguar.img` (checked equal to `.pristine` `39539a3d` first) got the 28 `blk_ati` 1 MB blocks
   (`ATIRagePro.kext` back in `/System/Library/Extensions`, both caches deleted), each block md5-checked after the
   write: `6eb4637d` before its first boot.

Checks after the install (kit core, a copy of the kit `nvram_osx.bin`, private PRAM, `BOOT=hd`, board.lock held):

| Run | Result |
|---|---|
| MiSTer1 9.2.2 kit smoke (launcher auto-boot from the OSD) | Finder 97 s, Shut Down 22 s, AXI errors 0, configs unchanged |
| MiSTer2 k1: real `MacOSJaguar.img`, first boot (rebuilds the caches) | desktop picture ~284 s, Finder + Dock ~403 s, no panic; `kextstat` ATIRagePro (1.2), `ioreg` ATIRagePro + ATIR32DContext + ATIR3Surface, `Extensions.mkext` rebuilt; Shut Down 41 s, AXI 0 |
| MiSTer2 p1: 10.1 `MacOSPuma2.img` | Dock ~247 s; Shut Down 31 s, AXI 0 |

A MiSTer2 launcher smoke from the OSD did not test this: the OSD then booted the Jaguar install CD (CD slot
`Jaguar_Disc1 converted.iso`, CFG 0x1170, and IDE 0 left on `old/MacOSPuma.img` by a restore from the wrong
backup), and that installer CD did not honour the power key within 600 s (unclean g3core stop).

## Side findings (from the Jaguar session)

- `run_main.sh:342`: `GDC="-c $CD"` was unquoted, so a CD file name with a space broke `g3disk` and the run fell
  back to hps_io. Fixed 2026-12-26 (`"$GDI"` and `${CD:+-c "$CD"}`; MiSTer1 9.2.2 with `Mac OS 922 test.iso`).
- JIT: AltiVec opcodes under PVR 750 logged "unknown opcode" and did not raise a program exception
  (`ppc_opc_invalid` returns 0); a real 750 traps. Fixed by `jit/0291` (program exception, illegal instruction;
  firmware `0796417e`; gates in the commit; OS X as a 750 boots as before, no AltiVec opcode reached in those boots).
- Disc 2: g3disk kept the first CD for the run, so no disc change in a live session. Fixed 2026-12-26 by
  g3disk `--cd-slot` + core `4ed06e33` (`docs/cdrom_boot.md` §5). Disc 2 installed 2026-12-27 (below).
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
reports the installed Jaguar disk as `osx` (CoreServices blessed), so OSD Mac OS = Auto can boot it from IDE 0
(when IDE 0 was mounted after SCSI 0, or SCSI 0 is empty).
Disc 2, 2026-12-27, MiSTer2, kit core `4ed06e33`: `run_main` with the real `MacOSJaguar.img` on IDE 0 and
`Jaguar_Disc2.iso` on IDE1 (`macg3/disc2/d2run.sh`: `OS=osx BOOT=hd CDBUS=ide1 NET=1`, board.lock held). The
"Mac OS X Install Disc 2" window opened in the Finder at ~7 min with its 8 packages; the user installed from it
at the board (admin password). Session ended with SIGTERM to `run_main`: guest Shut Down (Cuda POWER_DOWN) after
42 s at 4549 s, ATA W 2008 req / 29985 sectors, AXI errors 0, exit 0. OSD slots + `MacG3.CFG` restored from
`macg3/backup/disc2_20261227/` (CD slot back to Disc 1, md5s match). With OSD Mac OS = Auto and both disks
mounted the launcher boots the one mounted last (newer `config/MacG3.sN` mtime, whole seconds; a tie = SCSI 0).
Test restores had rewritten s0-s3 in the same second, so it booted 8.6 from SCSI 0; Disc 2 used `run_main`
directly. Restore slot files with `cp -p` (backups too) so the mounted-last order survives.
Open: the 3D accelerator stays disabled.

# MacG3 OSD in the Minimig layout (design, 2026-12-13)

Requested by the user during hand-testing (UT-6 in `docs/user_testing.md`), with seven Minimig OSD screenshots as the
model: main page with the drives on top, sub-pages (CD & HDD, System, Audio & Video), Load preset / Load
configuration / Save configuration with self-describing config names, Reset at the bottom. This file is the design
only; building it is a fix session.

Today's menu (`fpga/MacG3.sv` CONF_STR, `docs/osd_menu.md` §1): pages Disks and System, then Monitor, Start Mac OS
at load, Power key, Restart Mac. Everything below keeps the same status bits and slot files, so the launcher
(`macg3_launch.sh`, `run_main.sh`) does not change, except where marked **new**.

OSD lines are 28 characters wide (Minimig font). Mock-ups use that width.

## 1. Main page (Minimig: df0–df3 on top)

```
 MacG3
 Floppy: * no disk *           <- slot 3 (Minimig df0), Enter = file browser, Backspace = eject

 Mac OS:  9.2.2 on SCSI 0      <- status line, not selectable (what will boot)
 Power key                     <- R[16]
 Restart Mac                   <- R[17]

 CD & HDD                   >
 System                     >
 Video & Sound              >

 Load preset                >
 Load configuration         >
 Save configuration         >

 Reset settings
```

- Only the floppy is on the main page, like Minimig's df0–df3 (user, 2026-12-13); hard disks and CD are under
  CD & HDD.
- Drive lines show `* no disk *` like Minimig, never `-` (UT-1). Main_MiSTer needs the slot remount to work first
  (UT-1 root cause: wait for `/media/usb0`).
- **new** "Mac OS:" status line: what the launcher would boot now (Auto rule: OS of the slot mounted last; 8/9 from
  SCSI 0, X from IDE 0, CD when Boot from = CD-ROM). Shows a warning when it can't work, e.g.
  `Mac OS: X? IDE 0 has no OS X` (UT-3). Needs MiSTer_MacG3 code (a dynamic line); the check itself is the
  launcher's disk/OS check from UT-3.
- The scrolling help line at the bottom (Minimig: "Keypad can be toggled with…") carries
  `Backspace in a drive's list ejects it` (UT-4).
- The "Mac OS:" line also names the boot disk, so the main page still says what will boot without opening CD & HDD.

## 2. CD & HDD page (Minimig: CD & HDD)

```
 CD & HDD
 SCSI 0  (Mac OS 8 / 9)   : Hard disk
   macos922.img                <- slot 0, Enter = file browser, Backspace = eject
 IDE 0   (Mac OS X)       : Hard disk
   MacOSPuma2.img              <- slot 1
 CD-ROM bus               : SCSI ID 3
   Mac-OS-9.2.2.iso            <- slot 2

 Boot from                : Hard disk

 Images: .img .vhd .hda .dsk / CD .iso .cdr .toast
                                back
```

- Two lines per drive like Minimig ("Pri. Master: Fixed/HDD" then the file). The label says which Mac OS belongs
  on which bus, so an 8.6 image on IDE 0 (UT-3) is less likely.
- CD-ROM bus = O[8]. Note under it when it is IDE1: `9.2.2 hangs with a CD on IDE1` (known issue).
- Boot from = O[5] moves here from System (it is about drives).

## 3. System page (Minimig: System)

```
 System
 Mac OS       : Auto
 CPU          : Auto (G4 7400)
 RAM          : 256 MB

 ROM          : beige.rom
 NVRAM / PRAM : Keep            <- new: Keep / Reset at next boot

 Ethernet     : eth0
 Start at load: Yes
 JIT          : x1 (6586c653)   <- read-only info line
                                back
```

- Mac OS O[10:9], CPU O[12:11] (shows what Auto resolves to), RAM O[7:6], Ethernet O[19:18], Start at load O[14].
- **new** PRAM reset: the launcher deletes/replaces `main/pram.bin` from the template at the next boot (the Mac's
  Cmd-Opt-P-R). Needs one status bit and a few launcher lines.
- ROM and JIT lines are information only (like Minimig's ROM line); MiSTer_MacG3 code.
- Footer as today: `Applies at the next boot`.

## 4. Video & Sound page (Minimig: Audio & Video)

```
 Video & Sound
 Monitor      : MultiScan 21in   <- O[4:3], applies at restart
                (13in RGB 640x480 / MultiScan 17in /
                 MultiScan 21in / VGA-SVGA)
 Scaling, filters, aspect: MiSTer's own (Main_MiSTer
                 "video_mode", ini), not core options
 Sound        : (none yet)
                                back
```

- Only Monitor exists today. The page is there so later items (sound volume, RAGE Pro 3D on/off from the
  ragepro sessions) have a home. If that stays thin, fold Monitor into System and drop the page.

## 5. Presets and configurations (Minimig: Load preset / Load / Save configuration)

Minimig names each config from its contents (`020/AGA/P/HD 2M+256M HRT` + the ROM file) and marks one as the
Startup config. MacG3 the same way:

```
 Load configuration
 Startup config:
  7400/9/SCSI 256M eth0
  macos922.img
 Other configs:
  750/X/IDE 256M eth0           <- line 1: CPU / Mac OS / boot bus, RAM, Ethernet
  7400/8/SCSI 128M off
  750/X/CD 256M eth0
  < EMPTY >
                                back
```

- Name format: `<CPU>/<OS>/<boot drive> <RAM> <net>`, second line = the boot image's file name. Auto shows the
  resolved value.
- **Save configuration** writes slot N; **Load** restores it and remounts the four disks; **Startup config** = the
  one loaded at core load (today's `config/MacG3.CFG` + `MacG3.s0-s3`).
- **Load preset** = fixed, shipped setups (read-only): `Mac OS 9.2.2`, `Mac OS 8.6`, `Mac OS X 10.1`,
  `Install Mac OS X (CD)`, `Install Mac OS 9 (CD on SCSI ID 3)`. These replace the MGL files as the named setups
  (`docs/osd_menu.md` §3 "MGL files act as named setups").
- **Reset settings** = stock "Reset settings" (defaults, disks kept).

Storage (**new**, MiSTer_MacG3): `config/MacG3_cfgN.bin` = status[127:0] + four image paths (1 KB each, as the
`.sN` files), N = 1..8. Presets: `macg3/main/presets/*.cfg`, same format.

## 6. What needs what

| Piece | Stock CONF_STR | MiSTer_MacG3 code | Launcher |
|---|---|---|---|
| Floppy on the main page, disks + CD on a CD & HDD page, `* no disk *` | yes (`SC3` line moves out of P1; P1 renamed CD & HDD) | label text only (`macg3_slot_label`, `menu.cpp:2361`) | — |
| CD & HDD / System / Video & Sound pages | yes (`P1`/`P2`/`P3`) | — | — |
| Two-line drive entries, bus hint labels | no | small (menu rendering) | — |
| "Mac OS:" status line + warning | no | yes (dynamic line) | disk/OS check (UT-3) |
| PRAM reset option | yes (one `O` bit) | — | yes (few lines) |
| ROM / JIT info lines | no | yes | — |
| Load / Save configuration with names, Startup config | no | yes: Minimig-style `MENU_MACG3_LOADCONFIG/SAVECONFIG` states, modelled on `MENU_MINIMIG_LOADCONFIG1/2` (`menu.cpp:7172`) | — |
| Load preset | no | yes (same states, read-only list) | — |

Order: (1) CONF_STR regroup (stock syntax, cheap, works under stock Main too); (2) UT-1 fix so names show;
(3) MiSTer_MacG3: config slots + presets; (4) status line with the UT-3 disk check. The Main_MiSTer patch grows from
"one module + 9 hook lines" (`osd_menu.md` §3) to a Minimig-sized menu module, so show the user the CONF_STR-only
version first and ask before (3)–(4), as `osd_menu.md` asked for any custom Main_MiSTer work.

## 7. Open questions for the user

1. ~~Drives on the main page or their own page?~~ **Decided 2026-12-13 (user): as Minimig** — the floppy on the
   main page (like df0), SCSI 0 / IDE 0 / CD-ROM (with CD-ROM bus and Boot from) under a **CD & HDD** page.
2. Config slots: 8 like the screenshots, or fewer?
3. Presets: which setups ship (kit disks differ between boards)?

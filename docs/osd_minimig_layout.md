# MacG3 OSD in the Minimig layout (design, 2026-12-13)

Requested by the user during hand-testing (UT-6 in `docs/user_testing.md`), with seven Minimig OSD screenshots as the
model: main page with the drives on top, sub-pages (CD & HDD, System, Audio & Video), Load configuration / Save
configuration with self-describing config names, Reset at the bottom. User review 2026-12-13: all drives (floppy
included) on the CD & HDD page, 8 config slots, no presets. This file is the design
only; building it is a fix session.

Today's menu (`fpga/MacG3.sv` CONF_STR, `docs/osd_menu.md` §1): pages Disks and System, then Monitor, Start Mac OS
at load, Power key, Restart Mac. Everything below keeps the same status bits and slot files, so the launcher
(`macg3_launch.sh`, `run_main.sh`) does not change, except where marked **new**.

OSD lines are 28 characters wide (Minimig font). Mock-ups use that width.

## 1. Main page

```
 MacG3
 Mac OS:  9.2.2 on SCSI 0      <- status line, not selectable (what will boot)
 Power key                     <- R[16]
 Restart Mac                   <- R[17]

 CD & HDD                   >
 System                     >
 Video & Sound              >

 Load configuration         >
 Save configuration         >

 Reset settings
```

- No drive lines on the main page (user review 2026-12-13): all four drives are at the top of CD & HDD.
- **new** "Mac OS:" status line: what the launcher would boot now (Auto rule: OS of the slot mounted last; 8/9 from
  SCSI 0, X from IDE 0, CD when Boot from = CD-ROM). Shows a warning when it can't work, e.g.
  `Mac OS: X? IDE 0 has no OS X` (UT-3). Needs MiSTer_MacG3 code (a dynamic line); the check itself is the
  launcher's disk/OS check from UT-3.
- The "Mac OS:" line also names the boot disk, so the main page still says what will boot without opening CD & HDD.

## 2. CD & HDD page (Minimig: CD & HDD)

```
 CD & HDD
 Floppy                   : 1.44 MB
   * no disk *                 <- slot 3, Enter = file browser, Backspace = eject
 SCSI 0  (Mac OS 8 / 9)   : Hard disk
   macos922.img                <- slot 0
 IDE 0   (Mac OS X)       : Hard disk
   MacOSPuma2.img              <- slot 1
 CD-ROM bus               : SCSI ID 3
   Mac-OS-9.2.2.iso            <- slot 2

 Boot from                : Hard disk

 Images: .img .vhd .hda .dsk / CD .iso .cdr .toast
                                back
```

- All drives on this page, floppy first at the top (user review 2026-12-13; Minimig puts df0–df3 at the top).
- Empty drives show `* no disk *` like Minimig, never `-` (UT-1). Main_MiSTer needs the slot remount to work first
  (UT-1 root cause: wait for `/media/usb0`).
- The scrolling help line at the bottom carries `Backspace in a drive's list ejects it` (UT-4).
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

## 5. Configurations (Minimig: Load / Save configuration)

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
- 8 slots (user review 2026-12-13), as in the Minimig screenshots: Startup config + 7 others, `< EMPTY >` when unused.
- No presets (user review 2026-12-13). MGL files stay as they are for named setups outside the OSD.
- **Reset settings** = stock "Reset settings" (defaults, disks kept).

Storage (**new**, MiSTer_MacG3): `config/MacG3_cfgN.bin` = status[127:0] + four image paths (1 KB each, as the
`.sN` files), N = 1..8.

## 6. What needs what

| Piece | Stock CONF_STR | MiSTer_MacG3 code | Launcher |
|---|---|---|---|
| All drives (floppy first) on a CD & HDD page, `* no disk *` | yes (P1 renamed CD & HDD, `SC3` line moved first) | label text only (`macg3_slot_label`, `menu.cpp:2361`) | — |
| CD & HDD / System / Video & Sound pages | yes (`P1`/`P2`/`P3`) | — | — |
| Two-line drive entries, bus hint labels | no | small (menu rendering) | — |
| "Mac OS:" status line + warning | no | yes (dynamic line) | disk/OS check (UT-3) |
| PRAM reset option | yes (one `O` bit) | — | yes (few lines) |
| ROM / JIT info lines | no | yes | — |
| Load / Save configuration with names, Startup config | no | yes: Minimig-style `MENU_MACG3_LOADCONFIG/SAVECONFIG` states, modelled on `MENU_MINIMIG_LOADCONFIG1/2` (`menu.cpp:7172`) | — |

Order: (1) CONF_STR regroup (stock syntax, cheap, works under stock Main too); (2) UT-1 fix so names show;
(3) MiSTer_MacG3: 8 config slots; (4) status line with the UT-3 disk check. The Main_MiSTer patch grows from
"one module + 9 hook lines" (`osd_menu.md` §3) to a Minimig-sized menu module, so show the user the CONF_STR-only
version first and ask before (3)–(4), as `osd_menu.md` asked for any custom Main_MiSTer work.

## 7. Decisions

All decided (user review 2026-12-13):
1. Drives: all four on the **CD & HDD** page, floppy at the top, then SCSI 0, IDE 0, CD-ROM (with CD-ROM bus and
   Boot from). None on the main page.
2. Config slots: **8**.
3. Presets: **none**.

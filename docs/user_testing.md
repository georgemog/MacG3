# User testing log (hand-testing the kit)

Started 2026-12-12. Issues found by the user while hand-testing the MacG3 core on both boards.
Collected and checked here; fixes happen later in separate sessions.

## Kit under test

| Board | OS | Core (`_Computer/MacG3.rbf`) | jitrom | Disk / CD at session start |
|---|---|---|---|---|
| MiSTer1 (`root@mister`) | Mac OS 9.2.2 | 4a08388b | 6586c653 (JIT x1) | `macos922.img`, CD `cdb/Mac-OS-9.2.2.iso` |
| MiSTer2 (`root@192.168.1.98`) | Mac OS 8.6 (+ATI GA), Mac OS X | 4a08388b | 6586c653 (JIT x1) | `macos86_scsi.img`, CD `puma101.iso` |

Launch: MiSTer menu -> Computer -> MacG3 (MiSTer.ini `[MacG3] main=macg3/main/MiSTer_MacG3`), OSD Disks/System pages.

Known before testing (not re-logged unless the user hits them):
- 9.2.2 hangs at "Starting Up" with any CD on IDE1 (workaround: CD on SCSI ID 3). `docs/osd_menu.md` §7.3.
- Speedometer KWhetstones maybe 5–8 % slower on JIT x1, cause not found. `docs/speedometer.md`.

Severity: **crash/hang**, **wrong behaviour**, **cosmetic**. Status: new / confirmed / known / needs-info.

## Summary

(Written when testing is done.)

## Issues

### UT-1 — OSD Disks page shows "-" instead of the mounted disk name

- **Date:** 2026-12-12 (reported ~14:10)
- **Board / OS:** MiSTer2, Mac OS 8.6 (user, 14:25)
- **Steps:** load MacG3 from the MiSTer menu, open the OSD, go to the Disks page.
- **Expected:** each line shows the label and file, e.g. `SCSI 0: macos922.img` (`docs/osd_menu.md` §1 and §3).
- **Actual:** the disk line shows only `-`.
- **Severity:** cosmetic (the launcher still boots the right disk: g3disk on MiSTer1 has `macos922.img`, on MiSTer2
  `macos86_scsi.img`, both taken from the slot files).
- **Status:** confirmed (MiSTer2 Main_MiSTer has no disk open; MiSTer1 has all four). Root cause not yet proven.

**Evidence (read-only, 14:08–14:20):**
- Slot files are fine on both boards: `config/MacG3.s0`–`s3` hold absolute paths (`/media/usb0/games/MacG3/...`).
  Exception: MiSTer2 `MacG3.s3` holds `|./usb0/games/MacG3/fdosd|fdtwo.img` (a leading NUL, so it reads as empty,
  plus stale bytes) = no floppy; that line would rightly show `-`.
- Code (`~/Development/Main_MiSTer_macg3`, kit MiSTer_MacG3 md5 5a07b769 on both): `menu.cpp:2361` prints
  `macg3_slot_label(lab, get_image_name(num) ? ... : "-")`. `get_image_name()` (`user_io.cpp:107`) returns NULL when
  Main's own `sd_image[num].size == 0`, i.e. Main_MiSTer itself has no file open on that slot. Main opens them at
  core load in `user_io_init` (`user_io.cpp:750`: `SC` lines read `config/<corename>.sN` and call
  `user_io_file_mount`). So "-" = that remount did not happen or failed. The launcher/g3disk path is separate,
  which is why Mac OS still boots.
- **Difference between boards:** MiSTer1 runs `MiSTer_MacG3 /media/fat/_Computer/MacG3.rbf`; MiSTer2 (booted
  14:05) runs `MiSTer_MacG3 ""` with an empty core path and an empty `/tmp/RBFNAME` (`/tmp/CORENAME` = MacG3).
  If Main_MiSTer did not get the core path, the slot remount may be skipped or use a different name. Strong
  suspect if the user saw this on MiSTer2.
- MiSTer2 `MiSTer.ini` is only 6 lines (103 bytes): `[BigMig]`, `[NeXT-Color]`, `[MacG3]` `main=` entries, no
  `[MiSTer]` section, so all Main defaults. MiSTer1 has a full ini (`bootcore` commented out).
- MiSTer2 was rebooted at ~14:05 (kernel cmdline `maxcpus=1`), i.e. this MacG3 load came through the `MacG3.txt`
  maxcpus=1 reboot; MiSTer1 has been up since ~10:25 with no reboot since, and its Main got the core path. Main
  enters `user_io_init(argc > 1 ? argv[1] : "")` (`main.cpp:73`); with an empty path it still reads CONF_STR and
  the core name, and `parse_config()` (`user_io.cpp:1403`) should still run the `SC` remount, so the empty path
  alone does not explain it. Unproven: the remount may run but `user_io_file_mount` fail, or the post-reboot
  start may skip it. Main's stdout is not logged on the board, so no direct evidence.
- **Confirmed 14:30 via `/proc/<pid>/fd` (read-only):** MiSTer1 `MiSTer_MacG3` (pid 733, started with the core
  path) has all four slot images open (fd 5–8: `macos922.img`, `sd/MacOSPuma2_sd.img`, `cdb/Mac-OS-9.2.2.iso`,
  `fd/fdtest.img`) -> its OSD should show the names. MiSTer2 `MiSTer_MacG3` (pid 935, empty core path, started
  after the 14:05 reboot) has **no** image open -> `get_image_name()` NULL -> "-". So Main_MiSTer's `SC` slot
  remount did not happen on MiSTer2. Link to the empty core path / post-reboot start is the lead.
- Cheap check for the fix session (or the user, with no risk): on MiSTer2, load MacG3 again from the menu without a
  reboot and see if the names appear; and mount a disk from the Disks page and see if that line then shows the name.

**Area guess:** OSD/launcher — Main_MiSTer remount of saved slots under MiSTer_MacG3 (`user_io.cpp` `user_io_init`
SC branch, `support/macg3/macg3.cpp` exec/start path, `menu.cpp:2361`), or how MiSTer2 got to MacG3 with no
core path (boot after the `MacG3.txt` maxcpus=1 reboot).

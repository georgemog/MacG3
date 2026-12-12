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

(none yet)

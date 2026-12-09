# Mac OS X 10.1 boot timing on the MacG3 core

20 measured boots of Mac OS X 10.1 (Puma), auto-login, on MiSTer2: kit core 0704cd22, firmware m3, 128 MB, IDE0 disk
with data through DDR, on 2026-12-09. All times below are **seconds after `0 bootr`**, the board's progress line that
sends `boot` to Open Firmware. That line comes 11 s after run_main starts, and OF ok comes 5 s before it.

Short version: the desktop is usable about **200 s after bootr**. It breaks down as follows:
- **21 s** in BootX and the kernel;
- **85 s** from the kernel to syslogd (rc, kextd, configd, network);
- **35 s** of SystemStarter daemons;
- **10 s** to auto-login;
- **30 s** until Finder, Dock and SystemUIServer are running;
- **20 s** more until the guest goes quiet.

The guest's processes use only about 93 s of CPU in the first 238 s. That first read suggested waits (network
timeouts, disk). A board-side profile later showed the opposite: the guest is almost never idle from the kernel to
the desktop, the CPU (and the JIT's own C code) is the limit, and the network and disk add almost nothing. Running
the CPU as a 750 instead of g3core's default 7400 G4 saves ~6 s to login and Dock and ~14 s to settled; run_main
now does that for OS=osx (see "Speed-up work (2026-12-09)").

## Method

Scripts are in `sw/g3cpu/tests/osxprof/`.

- `tb1.sh` is the board side. It runs under `flock /media/fat/macg3/board.lock`, boots the test copy
  `/media/usb0/games/MacG3/MacOSPuma2_prof.img` through `macg3_prof_osx.mgl` and `run_main.sh` (SECS=330, then a
  scripted Shut Down), and takes HDMI screenshots (`echo screenshot > /dev/MiSTer_cmd`) from 90 to 230 s.
  `t0.txt` records board epochs for the run_main start, `bootr` and every shot.
- `osxprof.sh` is the Mac driver. Per boot it:
  - starts tb1.sh and waits for `bootr`;
  - measures the Mac−board clock offset over ssh (both before and after, ~0.1–0.5 s);
  - at bootr+235 s, finds the guest and reads it once over ssh with `guest_collect.sh`;
  - copies the board files back.

  The board can't reach its own bridged guest, so the guest is read from the Mac. Its DHCP address changed almost
  every boot (.8, .10, .12, .14, .16, .19, .162–.165). osxprof.sh ping-sweeps the /24, tries every ARP address for the
  guest MAC, and takes the one whose `kern.boottime` belongs to this boot. ssh uses `HostKeyAlias`.
- `guest_collect.sh` reads, at about bootr+238 s:
  - `kern.boottime`;
  - wtmp;
  - `ls -lTc` of `/var/run`, `/var/tmp` and `/tmp`;
  - `ps -axo pid,ppid,user,time,command`;
  - `vm_stat`;
  - `system.log` from the last `syslogd: restart`;
  - `/Users/Shared/bootstamp.log`.

  Darwin 1.4 has no process start times (`ps lstart` prints `-` and KERN_PROC `p_starttime` is 0). Start times
  therefore come from file mtimes, wtmp, system.log and the logger. Guest clock = Mac clock (GMT, 1 s resolution).
  Mac clock = board clock + `mac_minus_board`.
- `StartupItem/BootStamp` is a SystemStarter item (OrderPreference First) that forks perl. The perl logs:
  - its start time;
  - the first `ps -axco command` poll that lists `Window Manager` (WindowServer), loginwindow, Finder, Dock and
    SystemUIServer;
  - then 200 s of wake lateness: 4 × 250 ms sleeps per second. A busy guest wakes late, which gives "settled".

  The poll interval comes from `/Users/Shared/bootstamp.poll` (default 1 s). The first attempt, a login item
  (`BootStamp.app`, a shell-script .app), never ran: 10.1 LaunchServices refuses a shell-script executable (-2857).
- `analyse.py RUNDIR [--split 8] [--per-boot]` turns the boot directories into the tables below. HDMI stages are
  detected on the 1152×870 frames:
  - startup panel gone;
  - blue desktop picture;
  - Finder menu bar (osx_mbdock.py's top-strip test);
  - Dock strip;
  - menu-bar clock.

### Boot groups

| group | boots | logger |
|---|---|---|
| no logger | 1–8 | none. The login-item attempts in boots 6–8 never ran. The guest reads for boots 6 and 7 failed (DHCP move, host key), so they give board and HDMI times only. |
| ps every 1 s | 9–14 | BootStamp StartupItem, 1 s poll |
| ps every 5 s | 15–20 | BootStamp StartupItem, 5 s poll (switched after boot 14's read) |

Other conditions:
- Boot 5 had two extra ssh logins during the boot (key setup); its timings are normal.
- Boots 17–20 ran with hostname `macBeigeG3`, set at the user's request between boots 16 and 17; the timings don't
  change.
- Boots 2, 8, 16 and 20 waited 6–14 min for the board lock. That doesn't affect their timings.

### HDMI screenshot caveats (important for older docs too)

- **Boots 1–10 (old tb1.sh loop):** once the desktop is up, MiSTer takes much longer to deliver a 1152×870
  screenshot. The old loop waited 4 s and then moved the newest file in `/media/fat/screenshots/MacG3`. That folder
  held 171 old files, mostly 640×480 OS X Installer shots from other sessions. So about every other "shot" from
  ~150 s on was a stale 640×480 file, and real frames could land one slot late. analyse.py ignores everything that
  isn't 1152×870.
- **Boots 11–20 (fixed loop):** tb1.sh waits up to 15 s for a file that wasn't in the folder before the run, and logs
  its MiSTer name. That name holds the capture time, which matches the command to the second. While Finder and the
  Dock are drawing, every other screenshot command produces no file at all, so the gap between real frames grows to
  22–38 s.
- **Result:** HDMI times after ~165 s are upper bounds with brackets of 10–30 s. For the desktop phase, use the
  logger's `ps` times from the 5 s-poll group. The earlier figure "menu bar + Dock in the 155 s shot" (boot 1) was a
  stale Installer frame. The same `ls -t | head -1` pattern is in `boot_timeline.sh`, `disk_measure.sh` and
  `wake_shot.sh`, so the OS X shot times in `docs/jit_j5.md` §24–§30 may be stale too (flagged separately).

## Results

Each cell is mean ±stdev [min–max] (n). Δ is the group mean minus the no-logger mean.

| phase | no logger (1–8) | ps every 1 s (9–14) | ps every 5 s (15–20) | Δ 1 s | Δ 5 s |
|---|---:|---:|---:|---:|---:|
| kernel start (kern.boottime) | 21.4 ±0.5 [21–22] (6) | 21.3 ±0.2 [21–22] (6) | 21.4 ±0.3 [21–22] (6) | −0.1 | 0.0 |
| /tmp symlink (rc, root fs rw) | 26.4 ±0.5 [26–27] (6) | 26.3 ±0.2 [26–27] (6) | 26.4 ±0.3 [26–27] (6) | −0.1 | 0.0 |
| BootStamp StartupItem / WindowServer seen | – | 67.6 ±0.6 (6) | 68.2 ±0.6 (6) | | |
| IntlDataCache.tecx.0 written (6 MB) | 65.6 ±1.4 [64–67] (6) | 64.8 ±0.7 (6) | 65.1 ±0.8 (6) | −0.8 | −0.5 |
| pppconfd socket (configd) | 79.1 ±1.5 [77–81] (6) | 80.8 ±0.7 (6) | 79.9 ±0.8 (6) | +1.7 | +0.8 |
| resolv.conf (network up) | 87.8 ±6.6 [83–101] (6) | 90.7 ±6.6 (6) | 91.8 ±7.8 (6) | +2.9 | +4.0 |
| syslogd (first system.log line) | 105.8 ±5.6 [96–110] (5) | 112.5 ±4.6 (6) | 103.9 ±3.7 (6) | +6.7 | −1.9 |
| netinfod local pid | 114.1 ±4.1 [106–117] (6) | 121.7 ±2.7 (6) | 112.3 ±3.4 (6) | +7.6 | −1.8 |
| lookupd pid | 115.9 ±4.0 [108–119] (6) | 123.5 ±2.2 (6) | 113.9 ±3.2 (6) | +7.6 | −2.0 |
| inetd pid | 120.8 ±3.0 [115–123] (6) | 129.2 ±1.2 (6) | 119.3 ±3.3 (6) | +8.4 | −1.5 |
| automount pid | 128.6 ±2.1 [125–131] (6) | 138.0 ±1.6 (6) | 126.9 ±3.4 (6) | +9.4 | −1.7 |
| sshd pid | 139.3 ±3.2 [134–143] (6) | 151.7 ±3.8 (6) | 137.3 ±5.2 (6) | +12.4 | −2.0 |
| cron pid (last SystemStarter item) | 140.8 ±3.0 [136–145] (6) | 153.2 ±3.7 (6) | 138.8 ±5.3 (6) | +12.4 | −2.0 |
| startup panel gone (HDMI) | 145.0 ±3.9 [139–150] (8) | 159.3 ±6.1 (6) | 144.0 ±5.6 (6) | +14.3 | −1.0 |
| loginwindow seen (ps) | – | 156.3 ±3.6 (6) | 144.5 ±5.8 [138–155] (6) | | |
| **auto-login** (wtmp console) | **151.8 ±2.8 [147–155] (6)** | 166.0 ±3.7 [160–171] (6) | **150.4 ±4.6 [146–159] (6)** | **+14.2** | **−1.3** |
| Finder seen (ps) | – | 173.0 ±3.9 (6) | 159.3 ±4.4 [155–167] (6) | | |
| Dock seen (ps) | – | 194.8 ±3.8 (6) | 178.4 ±6.5 [171–190] (6) | | |
| SystemUIServer seen (ps) | – | 196.7 ±4.2 (6) | 180.4 ±5.7 [174–190] (6) | | |
| desktop picture (HDMI, upper bound) | 179.7 ±3.3 (8) | 200.0 ±3.8 (6) | 185.3 ±3.6 (6) | | |
| Finder menu bar (HDMI, upper bound) | 183.6 ±5.0 (8) | 200.0 ±3.8 (6) | 191.6 ±12.8 (6) | | |
| Dock (HDMI, upper bound) | 196.3 ±4.4 (8) | 224.7 ±10.4 (6) | 210.9 ±13.1 (6) | | |
| guest settled (wake late < 30 ms for 15 s) | – | 220.7 ±6.9 (5) | 201.4 ±5.2 [194–209] (6) | | |
| Shut Down → Cuda POWER_DOWN (s) | 35.9 ±8.8 [31–57] (8) | 32.7 ±2.6 (6) | 36.2 ±3.2 (6) | | |

Notes on the table:
- **Spread:** the boot is repeatable. The kernel start varies by ±0.5 s and auto-login by ±3–5 s. Most of the spread
  appears between the kernel and syslogd: resolv.conf runs 83–104 s and syslogd 96–115 s, which points at network /
  DHCP timing.
- **HDMI rows:** the stages after ~165 s are coarse upper bounds (see the caveats). The 1–8 and 11–20 columns used
  different shot loops, so their HDMI Δ isn't meaningful.
- **Best unperturbed desktop times:** Finder ~159 s, Dock ~178 s, SystemUIServer ~180 s, menu bar visible ~184 s,
  settled ~200 s. These are the 5 s-poll `ps` times; that group equals the no-logger group through auto-login.

### What the logger costs

- **1 s poll:** the whole boot is delayed by **+14.2 s at auto-login**, and more after it. The delay starts once the
  logger runs (68 s): pppconfd +1.7, syslogd +6.7, automount +9.4, sshd +12.4, login +14.2. Each poll forks and execs
  `ps`, which walks every task. That's about 90 polls between 68 s and loginwindow. perl itself has only 3.2 s CPU at
  the read, and the `ps` children are gone by then.
- **5 s poll:** **no measurable cost.** Auto-login is −1.3 ±2.2 s against no logger (standard error of the
  difference), and all daemon times are within 2 s. Expect under ~3 s from ~18 polls. perl CPU: 2.1 s.
- **Recommendation:** keep the 5 s poll for timing runs. Treat the 1 s poll's `seen` times as ~+15 s late.

### CPU time at the read (~238 s, `ps` TIME, no-logger means)

| process | CPU s | process | CPU s |
|---|---:|---|---:|
| WindowServer | 15.8 | configd | 5.7 |
| Finder | 14.6 | SystemUIServer | 5.3 |
| kextd | 9.1 | Dock | 3.6 |
| loginwindow | 7.6 | coreservicesd | 3.4 |
| pbs | 6.8 | sshd (incl. the read) | 3.1 |
| netinfod | 6.7 | lookupd | 2.6 |

The total across live processes is 92.9 s (90–95). It leaves out the kernel, exited processes (rc, SystemStarter
items, kextload, the `ps` polls) and interrupt time, so real busy time is higher. Still, well under half of the
238 s is accounted for by user processes.

### Slow phases (largest gaps between system.log lines, 17 boots)

| gap (s) | at | between |
|---:|---:|---|
| 13.3 | ~118 | lookupd starting → `automount version 23` |
| 11.1 | ~132 | `lookupd: _lookup_all(getfsent) failed` → `sshd: Server listening` |
| 8.2 | ~143 | sshd listening → mach_init sub-bootstrap (loginwindow) |
| 7.2 | ~110 | kernel messages (flushed at syslogd start) → `netinfod local: setsid failed` |
| 5.5 | ~151 | loginwindow sub-bootstrap → `Root power domain` (login) |

## Where the time goes

| phase | from → to | s | what runs |
|---|---|---:|---|
| BootX + kernel | bootr → 21 | 21 | OF loads BootX, kernel and kext cache, then IOKit match. Fixed (±0.5 s). |
| early rc | 21 → 26 | 5 | rc, fsck skip, root fs rw |
| rc → SystemStarter | 26 → 66 | 40 | kextd loads kexts (9 s CPU); IntlDataCache.tecx.0 (6 MB) is rebuilt every boot, written at ~65 s |
| configd + network | 66 → 88 | 22 | configd, Network item, DHCP (spread 83–104 s) |
| syslogd / NetInfo | 88 → 106 | 18 | restart-NetInfo, syslogd; a 7 s gap before netinfod |
| SystemStarter daemons | 106 → 141 | 35 | netinfod, lookupd, **automount and NFS (13 s gap)**, **getfsent → sshd (11 s gap)**, inetd, cron |
| loginwindow | 141 → 151 | 10 | WindowServer and loginwindow (IntlDataCache.0 at 145), auto-login |
| user session | 151 → 180 | 30 | pbs, Finder (seen 159), Dock (178), SystemUIServer (180); IntlDataCache.501 rebuilt at ~185 |
| settle | 180 → 200 | 20 | Finder and Dock finish drawing; the guest goes idle |

## Speed-up work (2026-12-09)

Branch `claude/osx-boot-speed`. MiSTer2, kit core d0867093, kit firmware `jitrom.bin` 103f71ab, test disk
`MacOSPuma2_prof.img`, no HDMI screenshots (`SHOT0=0`: each shot costs the guest ~7 s by Dock), dsamp running.

### Before / after

Seconds after `0 bootr`, mean [range]. "G4" = g3core default PVR 0x000c0201 (7400), "G3" = `--pvr 0x00080202`
(the Beige G3's 750). Columns 1-2: 10 interleaved boots (odd G4, even G3, `G3X`). Column 3: 5 boots of the new
run_main default (no `G3X`, `PVR` unset).

| phase | G4 (kit) | G3 (`G3X`) | G3 (run_main default) |
|---|---:|---:|---:|
| kernel start | 21.2 [21–22] | 21.5 [21–23] | 21.1 [20–22] |
| syslogd | 102.2 [100–105] | 100.3 [99–101] | 99.9 [99–100] |
| sshd | 133.6 [131–136] | 128.3 [127–129] | 129.1 [127–133] |
| auto-login | 146.0 [144–148] | 140.9 [140–142] | 141.3 [140–146] |
| Finder seen | 155.5 [153–159] | 148.6 [148–151] | 148.9 [146–153] |
| Dock seen | 172.7 [170–176] | 166.5 [164–170] | 166.9 [165–171] |
| guest settled | 196.0 [191–207] | 181.9 [181–183] | 182.3 [181–185] |

All 15 boots ended with a clean guest Shut Down; all 5 run_main-default boots reported `hw.vectorunit = 0`: on the G3 PVR OS X sees no vector unit, so it never runs
AltiVec code (the libSystem/QuickDraw/CoreGraphics vector paths), which this core's JIT interprets one
instruction at a time (3.47 M interpreted AltiVec ops in one profiled boot). The G3 boots are also much steadier
(settled spread 2 s against 16 s). 9.2.2 and 8.6 keep the G4 default (not measured here).

### Causes found

- **The boot is CPU-bound throughout.** Profiling firmware at 1 kHz (25–255 s, 5 s buckets): the guest idle loop
  (`machine_idle_ppc`, kernel page 0x91000) is under 3 % of samples in every bucket except 95–100 s (24 %). Every
  wait (DHCP, disk) is filled by other runnable work. Split: guest kernel 37 %, guest user 29 %, the JIT's own C code
  34 % (`jprof_ib_miss`, `ppc_new_pc_common`, `jitcMmuContext`, `jitcTlbInvalidatePage`, `ppc_effective_to_physical`,
  `jitcIbFill`). Hot kernel pages: 0x88000 (locks, atomics), 0x2000 (exception vectors), 0x8e000/0x8f000 (bzero,
  bcopy, copyin, page zero/copy, sync_cache), 0x33000 (scheduler), 0x93000 (clock).
- **Process creation is expensive** (idle desktop, product firmware): fork ~40 ms, exec of `/usr/bin/true` ~47 ms,
  `sh -c true` ~190 ms. rc and SystemStarter fork and exec hundreds of processes (rc.common runs `uname`, `sed`,
  `ConsoleMessage` per item), so the 85 s from kernel to syslogd and the 35 s of daemons are mostly this. In an exec
  loop each exec does ~66 page `tlbie`s and ~5200 JIT TLB-class walks; `jitcTlbInvalidatePage` is 6–7 % and
  `jitcAsIbDropPage` 3.4 % of samples (counters handed to the JIT round; see docs/jit_j5.md §32).
- **AltiVec interpreted** under the default G4 PVR: fixed by the G3 PVR above.
- **Core #0 DDR traffic slows core #1:** a Linux `dd` on core #0 made fork 70 ms (+75 %) and `sh -c` 320 ms (+64 %).
  Keep the board quiet during timing runs.

### Fixed

- `sw/g3cpu/tests/run_main.sh`: `PVR` env, default `0x00080202` for OS=osx (`PVR=` gives the old 7400 default).
- osxprof tooling: `tb1.sh` takes `MGL`, `FW`, `PROF` (profiling rate), `DSAMP`, `BIN`, `RMS` (another run_main),
  `SHOT0=0` (no screenshots); `osxprof.sh` takes `H` (board job dir) and `TBENV`; `guest_collect.sh` records
  `kern.boottime`, `uptime`, `hw.vectorunit`.

### Ruled out

- **Network:** macg3_net log over a whole boot: one DHCP request/ACK pair (9 ms) at ~73 s, four ARP probes, nothing
  during the netinfod, automount or sshd gaps. The "timeouts" in the gap table are fork/exec-heavy rc work.
- **Disk:** dsamp: 4.7 s of total ATA service time to Dock.
- **L2 lockdown** of the HPS L2 for either master (0x900/0x904 or 0x908/0x90C = 0xFC): fork got slower (~46 ms),
  so contention isn't L2 capacity. Restored to 0.
- **SDRAM port priority** (`mppriority` 0xFFC250AC = 0x3FFC0000): no change. Restored.
- **Clocks and caches:** MPU 800 MHz, DDR 400 MHz, MMU WBWA, ACTLR prefetch already on.
- **Framebuffer over DDR:** 1–2.5 % of samples (bus_write, mister_*, jitcLsFast) in a non-verbose boot.
- **Firmware/kext caches:** mkext is current (no rebuild at boot).

### Still open (biggest first)

1. **fork/exec cost in the JIT** (`jitcTlbInvalidatePage`, `jitcAsIbDropPage`, `jitcMmuContext`): the next JIT item
   (docs/jit_j5.md §32 Next). A 2x cut on exec would be worth tens of seconds to syslogd.
2. **Guest-side** (test disk only, not tried): `AUTOMOUNT=-NO-` and `NFSLOCKS=-NO-` in `/etc/hostconfig` remove two
   SystemStarter items, which saves their fork/exec work, not a timeout.
3. G3 PVR for 9.2.2 and 8.6: measure before changing their default.

## What to speed up next (first read, before the profile)

1. **Find where the 85 s from kernel to syslogd go.** It's the biggest block and has the most spread. A board-side
   trace would split I/O wait from CPU and timeouts: ATA request timestamps from the g3disk counters, the
   instruction count per second (run.out heartbeats every 30 s already show MIPS), and BMac traffic. The 40 s from
   rc to SystemStarter with only kextd (9 s CPU) busy suggests disk reads. Kexts and the 6 MB IntlDataCache.tecx are
   read, not computed. Each boot reads about 109,000 sectors (53 MB) in 20,700 ATA requests.
2. **Network-dependent daemons:** the automount gap (13 s), the lookupd getfsent → sshd gap (11 s) and the DHCP
   spread (up to 15 s). These look like timeouts, not work. A cheap guest-side test would be to set `AUTOMOUNT=-NO-`
   and `NFSLOCKS=-NO-` in `/etc/hostconfig` on the test disk, or give the guest a static IP. A core-side fix would
   only help if BMac/DHCP latency is the cause. Expected gain: 10–25 s.
3. **CPU-bound pieces:** WindowServer (16 s), Finder (15 s), kextd (9 s), loginwindow (8 s), pbs (7 s) and netinfod
   (7 s) total ~60 s of guest CPU. These scale directly with JIT speed (core MIPS 42.6 averaged over the run).
4. **Measurement:**
   - Fix the board screenshot path so shots arrive every 5 s while the desktop draws (MiSTer drops every other
     command then).
   - Clear the 171 stale files in `/media/fat/screenshots/MacG3`.
   - Fix the older scripts that use `ls -t | head -1`.
   - A guest-side logger at a 5 s poll is free. A `kdebug`/`fs_usage`-style trace isn't available on 10.1 without
     root setup.

## Reproduce

```bash
cd sw/g3cpu/tests/osxprof
SC=<dir>/ssh_config caffeinate -i ./osxprof.sh <outdir> <last> [first]   # ~7 min per boot, under board.lock
python3 analyse.py <outdir> --split 8 --per-boot
```

`ssh_config` needs a `Host guest` entry with:
- `User admin` and the guest key;
- `HostKeyAlias macg3-osx-guest`;
- the legacy options OpenSSH 10 needs for OpenSSH 2.9p2: `KexAlgorithms +diffie-hellman-group1-sha1`,
  `HostKeyAlgorithms +ssh-rsa`, `PubkeyAcceptedAlgorithms +ssh-rsa`, `Ciphers +aes128-cbc`.

The guest shell is tcsh, so scripts are piped to `/bin/sh -s`. The raw per-boot data (guest.txt, t0.txt, shots) is
kept outside the repo.

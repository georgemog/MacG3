# OS X guest runner without a guest login (loose-ends, 2026-12-21)

For `MacOSPuma2_prof.img` copies when no ssh key for the guest is at hand. The image's `/etc/rc` sources
`/Users/Shared/macg3_rchook.sh` as root (docs/osx_boot_timing.md). On a **throwaway copy** the hook's 705 bytes are
overwritten in place, same length, with `hook705.sh` (no HFS+ metadata change, so 10.1 still opens the file). Five
identical copies of the old text were on the image (the live file + stale free blocks); all five were patched after
checking each matched `../macg3_rchook.sh` byte for byte.

- `hook705.sh`: at boot, curls `le.sh` from the Mac (`srv.py`, port 8765) and runs it.
- `le.sh` (runner v4): polls `cmd.N` from the Mac, runs it in the background as root, uploads `out.N` every 15 s
  and at the end (`PUT /up/out.N`), kills it after `#T=<s>` (first line). `LE_STOP` in a cmd ends the runner.
  It ignores HUP/TERM: without that the runner and its children die 1.5-4 min after boot (they are in `/etc/rc`'s
  process group).
- `srv.py <dir>`: Mac side, serves `<dir>` and stores uploads in `<dir>/up/`.
- `le_run.sh`: board side, private folder `macg3/le_osx` under board.lock: loads the MGL, waits for the core, runs
  run_main.sh with `NOLOAD=1` (run_main refuses to start from the Menu core), back to Menu at the end. End a run
  with `kill -TERM $(cat <tag>/rm.pid)` (run_main's guest_off Shut Down).
- `burst.py N B GAP`: N bursts of B x 1400-byte UDP datagrams to the guest's discard port, GAP s apart.
- `bmpoll_le.py S`: 1 ms read-only poll of the BMac host window for S s (load test).

Avoid `sysctl` in commands for now: after a few `sysctl <name>` reads the runner stopped reporting (it was the rc
process-group kill above in at least some of those boots; not separated).

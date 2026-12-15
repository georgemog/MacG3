# OS X timing rig (round 16 follow-up, jit_j5.md §39)

Copies of the scratchpad rig used for chains o2/o3 (based on the osx-boot-speed2 rig). Run from the Mac.
`abx.sh TAG "K x1 xi xr ..."` runs one OS X 10.1 boot per arm on MiSTer2 (`MacOSPuma2_prof.img`, net on)
through `e.sh` -> `go.sh` -> `osxprof.sh` (board side `tb1.sh`, under board.lock), reads the guest over ssh
after the Dock (`guest_collect.sh`), then `loops.sh`: fork / exec / `sh -c` loops and two TextEdit launches
timed by `applaunch.pl` (uploaded to the guest; the guest's login shell is tcsh, so no inline perl).

Not included: the guest ssh config and key (`g/ssh_config` with a HostKeyAlias, `g/guest_rsa`). The paths
inside point at the session scratchpad; set `S` before reuse. Use the board IP, not the `mister2` name:
the name stopped resolving mid-chain once and an ssh with no ConnectTimeout hung for hours.

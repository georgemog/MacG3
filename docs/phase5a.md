# Phase 5a: ATI Rage Pro model integration (2026-11-19, in progress)

Branch `claude/ragepro-integration-3b8495` (from `main` 86c1f49; model commit 4109611 cherry-picked).

## Done
- **PCI target port** on `macg3_top` (`pci_*`): with `RAGEPRO_PRESENT=1` (default) Grackle forwards config cycles
  to dev 0x12, and PCI memory (0x80000000-0xFDFFFFFF outside Heathrow) / I/O (0xFE000000-0xFEBFFFFF) cycles go
  out on it; no DEVSEL = master abort (all ones, `cpu_err`, lower-case in the sim trace). `sim_top.cpp` serves it
  from the C++ model via `sim/ragepro/ragepro_bus.h` (in `libsimtop.a`). `rtl/ragepro_stub.v` removed.
- **pearpc_legacy**: patch `phase5/0500` (was `phase5/0022` on the branch; renumbered at the merge to main so it
  does not share a number with `phase2/0022`; needs `-DMACG3_RAGEPRO`, added to `build_x86.sh`) puts the same model
  on PearPC's PCI bus as dev 0x12; no change without the define. All three scripts (`build_x86.sh`, `build_armhf.sh`,
  `check_series.sh`) apply phase0 → 1 → 1b → 2 → 5 (→ jit). Compiled in the x86 sim build; **not run with
  `--bus-backend=pearpc_legacy` yet**.
- **Model**: identity 0x1002:0x4750 rev 0x5C, subsystem 0x1002:0x6987 (as DingusPPC's Gossamer Rage Pro); BAR0
  16 MB / BAR1 256 B I/O / BAR2 4 KB, no expansion ROM (the Beige ROM has the driver); LE/BE apertures over the
  same VRAM, register blocks 0/1; byte-lane registers: PLL, DAC, GP_IO Apple monitor sense (default 13" RGB, 6/0x2B),
  CRTC VLINE/VBLANK, FIFO/GUI_STAT idle; 2 MB VRAM default. Unit checks 30/30, bench `make tb` 170/170
  (158 old + 12 Rage Pro).
- **Real ROM**: POST programs the card through the I/O BAR (640x480 8 bpp from the sense code), OF creates
  `/pci/ATY,mach64_3DUPro @12`, after `bye` the Toolbox draws the grey desktop and the flashing "?" disk:

  ![after bye](phase5a/after-bye.png)

  At OF `ok` the screen is black (`output-device ttya`; `" screen" output` did not switch, see below).
- Debug aids: `MACG3_SIM_FBDUMP=<prefix>` (PPM at every console prompt, SIGUSR1, clean stop),
  `MACG3_RAGEPRO_TRACE`, `MACG3_RAGEPRO=0`, `MACG3_RAGEPRO_VRAM_MB`, `MACG3_RAGEPRO_MON=s:e`.

## DingusPPC comparison
Reference d0fb7118 (earlier session's build, `--pci_GPU=AtiRagePro --mon_id=HiRes12-14in`). First diff of the POST
part: identical config/I/O sequence until the GP_IO sense probe. Known difference: with a sense line driven low,
DingusPPC returns the standard code unless the undriven lines' output bits are 0; ours returns pin levels (physical).
The first reference runs were corrupted (two readers on one FIFO); a clean run (`ref/run.sh hires`) was started,
the full display-window diff is **not done**.

## Left
1. Clean ref trace diff over the display window (POST, OF, after `bye`), fix model differences.
2. OF output on the screen (`output-device screen` in NVRAM, or find why `" screen" output` stays on ttya).
3. Run the legacy backend (`--bus-backend=pearpc_legacy`) with `phase5/0500` and the Rage Pro model.
4. VBLANK interrupt to the PIC (not modelled).

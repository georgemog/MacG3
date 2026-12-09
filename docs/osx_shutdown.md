# Mac OS X 10.1 Shut Down panic (Cuda after POWER_DOWN)

Branch `claude/osx-shutdown-panic`, 2026-12-09. Fix in `rtl/cuda_via.v`; no firmware or `run_main.sh` change.

## What was seen

The user chose **Apple menu › Shut Down** in Mac OS X 10.1 (MiSTer2, `MacOSPuma2.img`, kit core `0704cd22`) and got a
kernel panic. The kit logs looked clean: `run_main.sh` printed `guest Shut Down: Cuda POWER_DOWN, board idle`, the
same line its own scripted Shut Down (power key + Return) prints.

## Reproduction (MiSTer1)

- Test copy of the kit disk: `/media/usb0/games/MacG3/sd/MacOSPuma2_sd.img` (md5 `b11e635d`, copied from MiSTer2
  under its `board.lock`), MGL `main/macg3_sd_osx.mgl`, template `main/nvram_osx.bin` (copied from MiSTer2; MiSTer1's
  kit had no OS X files). Job dir `/media/fat/macg3/sd`.
- `sw/g3cpu/tests/osxsd/sd_boot.sh TAG` boots it verbose (`BARGS=-v`) with `SHUTDOWN=0`, so the script never sends
  the power key; `osx_menu.py` (on the Mac) picks Apple › Shut Down; `osx_menu.py watch` takes an HDMI screenshot
  every ~3 s until the video stops; `sd_loop.sh` chains boots.
- `osx_menu.py`: OS X keeps no classic low-memory pointer, so the pointer is pinned top-left with large negative
  ADB moves, then moved in 2-count steps (OS X 10.1: ~0.66 px per slow count). Larger counts are accelerated, and
  more than 16 `g3core adb mouse` writes in a burst overflow Cuda's ADB queue, so moves are paced (50 ms). The menu
  item is found from the blue highlight bar inside the open menu (closed loop), and the button is released off the
  menu if the right item is not highlighted. In 10.1 the Apple menu's Shut Down has no confirmation dialog.

The verbose console, frozen when `g3core powerwatch` stops core #1:

```
continuing
done
CPU halted
panic(cpu 0): CUDA - TODO CHECK FOR TRANSACTION TYPE AND ERROR
Latest stack backtrace for cpu 0:
      Backtrace:
         0x0008122c 0x0008
```

Every Apple-menu Shut Down on the old core panics (r1, L_1, L_2), and the guest pc at the stop is the same each time
(`00088b68`, lr `0009d794`, also in the coordinator's boot-timing run on MiSTer2): the kit's scripted Shut Down hits
the same panic. It only looked clean because powerwatch polls every 100 ms and stops core #1 (and then holds the
chipset in reset, so HDMI goes blank) while the panic is still being printed.

## Cause

xnu-201 `iokit/Drivers/platform/drvAppleCuda/AppleCuda.cpp`: `Cuda_PE_halt_restart(kPEHaltCPU)` sends the pseudo
command `[01 0A]` (POWER_DOWN) synchronously in polled mode. After the last byte `cuda_transmit_data` negates TIP and
ByteAck with the VIA shift register still set to output and enters `CUDA_STATE_ATTN_EXPECTED`; `cuda_poll` then waits
for the next SR interrupt. `cuda_interrupt` decodes port B (TIP, TREQ) plus the SR direction: a reply would come as
`kCudaExpectedAttention` (0x30, TREQ asserted). Anything else that is not a known state goes to `cuda_error`, which in
`CUDA_STATE_ATTN_EXPECTED` panics with exactly the text above.

`cuda_via.v` sent no reply to POWER_DOWN / RESTART_SYSTEM (right: a real Cuda cuts the power or resets the board at
once) but still ran its normal end-of-command handshake: TIP negated → TREQ negated and the idle SR interrupt after
`D_IDLE_SR` (61 µs). With no reply queued TREQ stayed negated, so AppleCuda read 0x38 (`kCudaIllegalState`: output,
TIP negated, TREQ negated) → `cuda_error` → panic, about 61 µs after the command, long before powerwatch's next poll.
On a real Beige G3 the power is already gone.

Mac OS 8.6 / 9.2.2 Shut Downs were never seen to fail this way (their ROM Cuda Manager's handling of that interrupt
was not traced; the board stops core #1 on the latched POWER_DOWN either way). The older 9.2.2 "error type 10" after
"It is now safe to switch off" (docs/boards.md) was the missing power cut itself, fixed by the seam POWER latch.

## Fix

Once `pwr_off` / `pwr_restart` is latched, Cuda behaves as powered off until the chipset reset (`rst_n`): no SR
interrupt, no TREQ, no autopoll or one-second packets, handshake changes ignored (`cuda_dead` in `cuda_via.v`). The
kernel then spins in `cuda_poll` until powerwatch stops core #1 (Shut Down) or re-runs the guest (Restart, which
reset clears). RESTART_SYSTEM had the same race and gets the same treatment.

Tests:
- `tb_blocks` (`make tb`): POWER_DOWN and RESTART_SYSTEM sent the AppleCuda way (`cuda_send_power`: no wait for an
  SR interrupt after TIP negation, SR left as output), then no SR interrupt, TREQ negated, no unsolicited packets over
  100,000 clocks, and a host TIP toggle is ignored. 4 new checks; they **fail on the old RTL** (473 checks, 4 failed)
  and pass with the fix (473/473). `tb_blk` 17528/17528.

## Board results (MiSTer1, 2026-12-09)

Test core `d0867093` (box `~/Development/MacG3-osxsd`, main `bf434c0` + this fix, seed 6): **29,900 ALMs (71 %),
setup +0.229 ns, hold +0.149 ns**. On the board as `macg3/sd/MacG3_osxsd.rbf` with MGLs `main/macg3_sdfix_osx.mgl`
and `main/macg3_sdfix_922.mgl` (kit core and kit MGLs untouched). Kit `run_main.sh` `6b16019b`, fw `103f71ab`.

| Run | Core | Shut Down | Result | Guest pc at the stop |
|---|---|---|---|---|
| r1, L_1, L_2 | kit `0704cd22` | Apple menu | POWER_DOWN logged, **panic** on screen when caught (L_1) | `00088b68` (panic path) |
| SO_1 (stop delayed 15 s) | kit `0704cd22` | Apple menu | full panic: AppleCuda frames `0x1f130c 0x1f1574 0x1f1be4`, 0x700 Program, ends "double panic: We are hanging here..." | `00027ca4` |
| F_1–F_4 | fix `d0867093` | Apple menu | **clean**, POWER_DOWN 10–20 s after the pick | `001f12f0` (`cuda_poll`) |
| SF_1 (stop delayed 15 s) | fix | Apple menu | **clean**: console stays at "continuing / done" for the 15 s, no panic | `001f12f0` |
| K1 (non-verbose, stop delayed 15 s) | fix | kit script (`SHUTDOWN=1`: power key + Return) | **clean**, POWER_DOWN after 46 s, blue shutdown screen held 15 s | `001f12f0` |
| R1 | fix | Apple › Restart, then Apple › Shut Down | RESTART_SYSTEM → boot 2 (`0 bootr` again) → **clean** Shut Down | `001f12f0` |
| N1, N2 (9.2.2, `macos922.img`) | fix | kit script | Finder 97 s, Shut Down 21 / 20 s, AXI errors 0 | — |

`001f12f0` is AppleCuda's polled wait (guest RAM there: `eieio; lbz r0,0(r9); andi. r11,r0,4; beq -12`, then
`bl cuda_interrupt; lwz r0,0x104(r31); cmpwi r0,0; bne`): the kernel waits for an SR interrupt that never comes,
which is where a real Beige G3 loses power.

The 15 s delay comes from `sw/g3cpu/tests/osxsd/g3core_slowstop.sh`, a `G3CORE` wrapper whose `powerwatch` lets the
guest run on for `SLOW` seconds after the latch before the real powerwatch stops core #1 (tests only). The "double
panic, 0x700 Program" that the 2026-11-29 clean-shutdown work saw with the power-key dialog up (docs/jit_j5.md §9,
taken then for a JIT/guest bug) is this panic.

Not done: no board install (kit still `0704cd22` on both boards), MiSTer2 not re-run (it was busy with the
boot-timing runs), OS X 8.6 not re-run (its disk is on MiSTer2 only).

Files left on MiSTer1: `/media/fat/macg3/sd/` (job dir: test core, logs, shots), `/media/usb0/games/MacG3/sd/
MacOSPuma2_sd.img` (4 GB test copy), and in `main/`: `macg3_sd_osx.mgl`, `macg3_sdfix_osx.mgl`,
`macg3_sdfix_922.mgl`, `nvram_osx.bin` (the OS X template, identical to MiSTer2's; MiSTer1's kit had none).

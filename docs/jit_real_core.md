# ARMv7 JIT on the real MacG3 core (2026-11-23)

The JIT (jit/0100–0142) had only run test ELFs and the boot ROM against the null bus. This round put it on the
real MacG3 FPGA core: bare-metal core #1 on MiSTer2 (kernel 6.18, docs/boards.md), `--bus mister`, cached g3mem
guest RAM, 128 MB.

## Results

| | Interpreter (`g3cpu_fw_rom`) | JIT (`g3cpu_fw_jitrom`) |
|---|---|---|
| ROM → OF ` ok` + `printenv`, MacG3 v3.2 core, LE / BE8 | 7–8 s / 7–8 s | **4 s / 4 s** |
| Mac OS 8.6 from SD (`p3d_bm.sh`, `macg3_86.mgl`, hps_io, BE8): last boot disk request (3,653 requests) | ~212 s | **~110 s** |
| 8.6 state after the boot | Finder (CurApName, MBarHeight 20, menu list, DSErrCode 0) | **Finder**, same |
| MIPS over the run (idle included) | 7.6 | 34 (150 s run), 45 (180 s), 71 (300 s) |
| `run-tests` 11/11, LE + BE8 (core #1) | yes | yes |
| `test_bench` (1,036,179,152 instructions) | 7.53 / 7.74 MIPS | **69.22 / 69.06 MIPS** |

Linux process on MiSTer2 CPU0 (jit/0100–0144): 11/11 ELFs generic, JIT and JIT lock-step; differential set
**60/60** (`mk_jit_diff_set.sh`, now with `jd_smc`). `check_series.sh last` on the box: native 11/11, test_bcl,
test_div, test_smc, J1-U 364/364, fpu_ieee 60000/0, armhf generic + JIT link, 80 warnings.

The 8.6 boot is about 1.9× faster, not 9×: after the CPU fix, disk service (Main_MiSTer / hps_io, ~35 requests/s
during the boot) dominates. The hps-disk core has no video card (`RAGEPRO_PRESENT=0`); "Finder" is read from guest
low memory (`/dev/mem` at 0x28000000: CurApName 0x910, MBarHeight 0xBAA, DSErrCode 0xAF0), not seen on screen.

## Bug 1: "hang before OF" = page-granular SMC (jit/0143)

Seam counters showed every MMIO completing (MMIO_TMO 0), so neither the bus nor the routing was involved. The JIT ran
at ~15 MIPS until Open Firmware started from RAM, then at ~0.5 MIPS. STOP and `g3core status` are only polled every
2^20 instructions, so it looked dead. A counter build showed, per 2M instructions, 590,000 dispatches,
220,000 translations and 15,000 page drops. The store was at pc ff80b114 to pa 0x40ca10. Open Firmware is Forth:
a variable's data cell sits right after its code field (`mflr r18; bl dovar; .long value`), and jit/0120 dropped
every translation of a page on any store into it. `bl` already ends translation, so the data cell itself is never
translated.

jit/0143 keeps one bit per translated instruction word (`ClientPage::xlated`). A store (`jitcSmcStore(pa, size)`)
drops the page only if it covers a translated word, and checks the next page for a page-crossing store; `icbi` does
the same for its 32-byte block. Test: `sw/g3cpu/tests/gen_smc_elf.py` (check_series `test_smc`, diff set `jd_smc`).

## Bug 2: 68k "illegal instruction" in 8.6 = DMA into translated pages (firmware `bus_bm.cc`)

With jit/0143 alone, 8.6 bombed: DSErrCode 3 (68k illegal instruction) after 1,145–2,024 SCSI requests, always at the
same disk position whatever the CPU speed. The interpreter reached the Finder on the same image. How it was found:

- bare-metal lock-step firmware (jit/0144, `make jitls`): with `timebase=host` it reports a false mismatch on
  `mftb`; with `timebase=icount` it runs at ~0.2 MIPS, too slow to boot 8.6;
- a debug mask (`--cfg 0x8c=MASK`, read from the uncached mailbox) that sends opcode groups to the interpreter
  fallback: still bombed with every non-branch group interpreted, and with no IB hash and no link patching;
- the same mask switched on live after `bye`: page-granular SMC + full-page `icbi` still bombed (not jit/0143),
  but **dropping every translation every 2^20 instructions got past the stop**.

The chipset's DBDMA engine writes guest RAM through the ACP. The JIT never sees those writes, so translations of a page
that a disk read overwrote stayed live. Mac OS's `icbi` cannot cover that case: the generic core never needed it, and
`icbi` on an unmapped page is a no-op in both cores. The firmware now snoops the guest's DBDMA register writes
(Heathrow +0x8000, 16 channels): on RUN or WAKE it walks the channel's descriptor program from the last CommandPtr,
following branch-always descriptors, and drops the translations of every INPUT_MORE/INPUT_LAST buffer before the
engine fills it. `jitcInvalidatePA` is a weak symbol, so the interpreter firmware is unchanged.

Follow-up: the Linux-process `mister` backend (phase2/0025 `bus_mister.cc`) needs the same snoop for a JIT Linux build.

## Serial paste (OF over ttyS1)

Three 75-character `."` lines were pasted in one write at OF ` ok`. The seam counted all 231 bytes received by the
FPGA UART and 0 overruns (64-byte RX FIFO), but only 25 (JIT) / 31 (interpreter) characters came back as line-editor
echo. The loss is not CPU-speed bound: the JIT at ~70 MIPS loses as much as the interpreter. The FPGA side hands each
byte to the ESCC only when its one-byte buffer is empty, so the bytes reach the guest, and Open Firmware's input
handling drops them. Typing with a ~0.1 s gap per character works (`printenv`). Board script:
`/media/fat/macg3/jitrc/pst.sh ORDER FW TAG`.

## Board scripts (MiSTer2, `/media/fat/macg3/jitrc/`)

`tr.sh` (ROM run with bus trace), `pc.sh` (status samples), `mrun.sh MASK TAG [SECS] [FW]` (8.6 boot via
`p3dm.sh`, a `p3d_bm.sh` copy that passes `$G3X` to g3core), `lrun.sh` (`LATE=` mask written after `LD` s),
`trun.sh FW TAG SECS` (boot with the disk request count every 2 s), `lowmem.py`, `pst.sh`. `fwd/` holds the final
firmware and a `core1_check.sh` copy pointed at it.

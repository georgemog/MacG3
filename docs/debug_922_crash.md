# Mac OS 9.2.2 "Blue task terminated" Crash — Root Cause Analysis

**Date:** 2026-11-20 (analysis), 2026-11-21 (review, fix, verification)
**Branches:** `claude/priceless-pasteur-90306f` (analysis), `claude/fix-922-crash-03b82c` (fix)
**Symptom:** Mac OS 9.2.2 crashes with "Blue task terminated" after extensions load
**Root cause:** PearPC's `bc`/`bclr`/`bcctr` with LK=1 wrote LR only when the branch was taken
**Fix:** `sw/g3cpu/patches/phase2/0024` (generic core), `jit/0123` (the JIT core's interpreter copies);
regression test `sw/g3cpu/tests/gen_bcl_elf.py`

---

## 0. Review (2026-11-21) — what holds, what does not

Sections 1–9 below are the original analysis. They were checked against the architecture, the patched PearPC
source, a fresh reproduction and a direct trace. Summary:

| Claim | Verdict |
|---|---|
| Architecture: `bcl`/`beql` (LK=1) sets LR = CIA+4 even when not taken | **Correct** (Book I, `bc`: "if LK then LR ← CIA + 4" is outside the branch condition; same for `bclr` — target is the *old* LR — and `bcctr`) |
| PearPC `ppc_opc_bcx` writes LR only on a taken branch | **Correct, and incomplete**: `ppc_opc_bclrx` and `ppc_opc_bcctrx` had the same bug |
| The JIT is fine | **No**: `cpu_jitc_armv7/ppc_alu.cc` carries its own interpreter `ppc_opc_bcx/bclrx/bcctrx` with the same bug, and jit/0108 sends every conditional branch with LK=1 to them. The native paths are right (LK=1 is native only for always-taken forms, which write LR first). Fixed in `jit/0123` |
| Which core failed | The generic interpreter: the sim is `build_x86.sh` (`--enable-cpu=generic`; jit/0114 refuses `jitc_armv7` on non-ARM) |
| NK entry: `rlwinm. r0,msr,0,27,27; beql …; mflr r9; addi r9,r9,-0x1c` | **Correct**. MSR bit 27 (IBM numbering) is DR (0x10): EQ ⇔ DR=0, so the second entry (MMU on) falls through. `stw r9,0x5a4(r1)` follows |
| "LR = 0 (PearPC initial CPU state)" | **Value correct, reason not**: traced LR = 0 at the not-taken `beql` (whatever the caller left), see below |
| Addresses (`0x195000`, KDP `0x1b9000`) | Build-dependent. With the current main (Rage Pro `phase5/0500`) the replacement NK loads at `0x1a4000`, new KDP `0x1c8000`; offsets are the same (`beql` at NK+0x18, `stw r9,0x5a4(r1)` at NK+0xa4, selector 2 at NK+0x8804) |
| §5: `protect_page` returns -1, the error path skips `lmw r29`, r29–r31 leak into the 68k emulator | **Not supported.** Selector 2 (`0x1ac804` here) loads r31 = KDP+0x5a4, clears KDP+0x5a4, prints, and loops page by page; **both** the loop end and the lookup-failure exit (`bge cr4,0x1ac8b0`) go to `0x1ac8b0`, which reaches `lmw r29,0x74(r8)`. The log never says "error number -1"; it ends with `Blue task terminated - no exception handler registered - srr1/0 0002d072 6806d3a4 lr 6806e740` (the 68k emulator double exception of `docs/phase2.md` §9). KDP+0x7c = `ffffffe4` in the dump is just r31 saved by the `stmw` |
| The `Protecting …: ffffffe4` line is the crash | **It is a symptom of the bug, not the proven crash site.** The NK executes not-taken `bcl`s constantly (scratch trace over NK space: `bnel` at NK+0x2cb8 61 421×, `beql` at NK+0x897c 32 606×, `bltl cr5`/`bgel cr5` inside selector 2 itself, …); every one left a stale LR. Which of them derails the blue task was not isolated — not needed: the fix removes the whole class, and the boot then gets far past the old stop |

### Reproduction and trace (2026-11-21)

Unfixed build (`build_x86.sh`, current tree), `MACG3_SIM_SCSI=macos922.img`, `bye`: the run stops in the NK
debugger polling SCC A (RR0/RR1 at `f3012002`, pc `0x1ba3a0`); `sim/tools/nklog.py` ends with

```
Protecting the nanokernel: ffffffe4 00043fe4
Blue task terminated - no exception handler registered - srr1/0 0002d072 6806d3a4 lr 6806e740
```

A scratch build with a log line in `ppc_opc_bcx` for LK=1 branches in `0x190000–0x1fffff` (not committed) shows
the entry directly:

```
[dbg] bcl pc=001a4018 opc=41820491 cr=40000000 lr=00000000 msr=00001072 taken=0
```

`beql` (BO=12, BI=2), CR0 = GT (EQ clear), MSR IR|DR set → not taken; LR stays 0 → r9 = `0 - 0x1c` = `ffffffe4`
→ KDP+0x5a4. Nothing else produces the value: `old_KDP+0x5a4` is not read on this path (r9 comes from LR), and
translation is not involved (the `stw` goes through r1 = new KDP, the value is wrong before it is stored).

---

## 1. Crash Symptom

> **Review:** the reproduced log ends `Blue task terminated - no exception handler registered - srr1/0 0002d072
> 6806d3a4 lr 6806e740`, not "error number -1" (§0).

The NanoKernel log (extracted with `sim/tools/nklog.py` from a RAM dump) shows:

```
Kernel code base at 0x00195000
Protecting the nanokernel: ffffffe4 00043fe4
Blue task terminated Kernel:  error number -1
```

"Protecting the nanokernel" is printed just before `$FE06` selector 2 runs. The two values printed
are the start and end physical addresses it will mark read-only. `ffffffe4` is a corrupted address
that should be `0x00195000` (the NK's actual physical load address). The page-protection call
fails with -1, which propagates as the crash.

---

## 2. NanoKernel Two-Phase Initialization

The replacement NanoKernel (version 0227, loaded at physical 0x195000, ~272 KB) initialises in
two phases:

### Phase 1 — called on first entry (identity-mapped, MSR[27] = 0)

Entry at `0x195018`:
```
  00195018  beql  0x1954a8    ; EQ condition true → TAKEN
```
Jumps immediately to `0x1954a8`, which runs the full startup:
- Allocates old KDP at `0x07f7e000` (SPRG0 ← old KDP)
- Sets up BAT registers, HTAB (SDR1 = `0x07f80007`, HTAB at `0x07f80000`)
- Calls `bl 0x195790` — a large init function (~10 KB) ending in an `rfi` at `0x1976e4`
- Never returns to `0x0019501c` (the PIC anchor address)

The long init function (`0x195790`–`0x1976e4`) ends with:
```
  001976d0  lwz  r8, 0x5a4(r1)      ; old_KDP+0x5a4 = NK phys base (set correctly in phase 1)
  001976d8  addi r8, r8, 0x26e8     ; SRR0 = NK_phys_base + 0x26e8 = 0x1976e8
  001976dc  mtspr 0x1a, r8          ; SRR0 ← 0x1976e8 (OK in phase 1)
  001976e0  mtspr 0x1b, r9
  001976e4  rfi                     ; jumps to 0x1976e8, MSR from SRR1
```
In phase 1 the old KDP's `+0x5a4` field holds the correct value (`0x195000`), so this `rfi`
lands at `0x1976e8` as intended. Phase 1 completes cleanly.

### Phase 2 — called later by Mac OS bootstrap (MSR[27] = 1)

Entry at `0x195018` again, but EQ is now false (MSR[27] = 1):
```
  00195018  beql  0x1954a8    ; EQ condition false → NOT TAKEN (falls through)
  0019501c  mflr  r9          ; r9 = LR  ← THE BROKEN READ
  00195020  addi  r9, r9, -0x1c ; r9 = LR - 0x1c (supposed to give NK phys base)
  ...
```
Falls through to `0x0019501c`, which implements a **PIC (position-independent code) idiom**
to compute the NK physical base address at run time (since the NK must work wherever it is loaded).

---

## 3. The PIC Idiom — Design Intent

`beql` has the form `bcl 6, cr0[EQ]` — a **conditional branch with link**.

The PowerPC architecture specification requires that for any `bcl` instruction:
> **LR is set to CIA+4 regardless of whether the branch condition is met.**

(PowerPC Architecture Book Vol. I §2.4.1)

The design intent is:
```
  beql  0x1954a8   ; always sets LR = 0x0019501c (CIA+4), even if NOT taken
  ; ...
  mflr  r9         ; r9 = 0x0019501c   (the PIC anchor)
  addi  r9, r9, -0x1c ; r9 = 0x0019501c - 0x1c = 0x00195000  (NK phys base ✓)
```

---

## 4. The PearPC Bug

**File:** `sw/g3cpu/pearpc/src/cpu/cpu_generic/ppc_opc.cc`

```c
void ppc_opc_bcx()
{
    uint32 BO, BI, BD;
    PPC_OPC_TEMPL_B(gCPU.current_opc, BO, BI, BD);
    if (!(BO & 4)) {
        gCPU.ctr--;
    }
    bool bo2 = (BO & 2);
    bool bo8 = (BO & 8);
    bool cr = (gCPU.cr & (1 << (31 - BI)));
    if (((BO & 4) || ((gCPU.ctr != 0) ^ bo2)) && ((BO & 16) || (!(cr ^ bo8)))) {
        if (!(gCPU.current_opc & PPC_OPC_AA)) {
            BD += gCPU.pc;
        }
        if (gCPU.current_opc & PPC_OPC_LK) {
            gCPU.lr = gCPU.pc + 4;   // BUG: LR only set when branch IS taken
        }
        gCPU.npc = BD;
    }
    // LR assignment is inside the branch-taken block.
    // When the branch is NOT taken but LK=1, LR is not updated.
}
```

The PPC spec requires the LK update to happen unconditionally when the LK bit is set:

```c
// CORRECT (compare with ppc_opc_bx — unconditional branch):
if (gCPU.current_opc & PPC_OPC_LK) {
    gCPU.lr = gCPU.pc + 4;   // set BEFORE branch-taken check
}
if (branch_taken) {
    gCPU.npc = BD;
}
```

---

## 5. Failure Chain

> **Review:** the first half (to `stw r9,0x5a4(r1)`) is confirmed by trace. The selector-2 half is not: both exits of
> the protect loop reach the `lmw` restore, and no -1 appears in the log (§0).

```
Phase 2 NK entry (MSR[27]=1):
  0x195018: beql 0x1954a8        → NOT taken
  PearPC: LR NOT updated         → LR = 0 (PearPC initial CPU state)
  0x0019501c: mflr r9            → r9 = 0
  0x195020: addi r9, r9, -0x1c  → r9 = 0 - 0x1c = 0xffffffe4
  ...
  0x001950a4: stw r9, 0x5a4(r1) → new_KDP+0x5a4 = 0xffffffe4  ← WRONG NK phys base
  (new_KDP+0x64c set correctly = 0x195000 via a separate PIC idiom at 0x195800)

$FE06 selector 2 "ProtectNanoKernel" (0x0019d804):
  0019d804: mfspr r8, 0x110      ; r8 = SPRG0 = new KDP = 0x001b9000
  0019d808: stmw r29, 0x74(r8)  ; save r29-r31 to KDP+0x74-0x7c
  0019d814: lwz r31, 0x5a4(r1)  ; r31 = KDP+0x5a4 = 0xffffffe4 ← corrupted value
  ...
  0019d880: srwi r4, r31, 0xc   ; r4 = 0xfffff  (nonsense page number)
  0019d888: bl 0x19ea08          ; call protect_page(0xfffff) → returns -1
  ; on -1 return, code skips the restore:
  0019d8c0: lmw r29, 0x74(r8)   ; ← NOT REACHED (success path only)
  ; r29 = 0x001d9000, r31 = 0xffffffe4 leak into 68k emulator context
  ; → "Blue task terminated Kernel: error number -1"
```

The `stmw`/`lmw` asymmetry means that on any error return from `protect_page`, r29–r31 are
left holding NK-internal values and are never restored from the saved copies. These leak into
the 68k emulator context, corrupting the Blue task execution environment.

---

## 6. What Is Correct

`KDP+0x64c` (NK virtual base) = `0x00195000`, computed by **PIC idiom #2** at `0x195800`:
```
  00195800  bl 0x195804          ; unconditional bl → LR = 0x195804, PC = 0x195804
  00195804  mflr r12             ; r12 = 0x195804
  00195808  addi r12, r12, -0x804 ; r12 = 0x195804 - 0x804 = 0x195000  ✓
```
This idiom is NOT affected by the PearPC bug because the branch is unconditional and always taken.
The NK correctly prints "Kernel code base at 0x00195000" using this field.

`KDP+0x5a4` (NK physical base) = `0xffffffe4` — computed by the broken PIC idiom #1 at `0x195018`.

---

## 7. Secondary Consequence (Not the Direct Crash Path)

> **Review:** not checked; moot with the fix (KDP+0x5a4 is now the real base).

The `rfi` at `0x1976e4` in the phase-1 long init also uses `KDP+0x5a4`:
```
  001976d0  lwz  r8, 0x5a4(r1)
  001976d8  addi r8, r8, 0x26e8
  001976dc  mtspr 0x1a, r8        ; SRR0 ← KDP+0x5a4 + 0x26e8
  001976e4  rfi
```
During phase 1 this uses the **old KDP** (`0x07f7e000`), whose `+0x5a4` is set correctly by
phase-1 code (not via the broken PIC idiom). So this `rfi` is not broken in phase 1.

If, however, any code path causes this function to be called with the **new KDP** active (where
`+0x5a4 = 0xffffffe4`), the `rfi` would jump to `0xffffffe4 + 0x26e8 = 0x000026cc`, causing a
second crash. This has not been observed in practice because the crash at selector 2 occurs first.

---

## 8. Fix (original proposal; applied, extended, see §10)

Move the LR update outside the branch-taken block in `ppc_opc_bcx()`:

```c
// In ppc_opc.cc, ppc_opc_bcx():
if (gCPU.current_opc & PPC_OPC_LK) {
    gCPU.lr = gCPU.pc + 4;   // unconditional per PPC spec
}
if (branch_taken) {
    if (!(gCPU.current_opc & PPC_OPC_AA)) {
        BD += gCPU.pc;
    }
    gCPU.npc = BD;
}
```

After this fix, `beql` at `0x195018` will set `LR = 0x0019501c` even when not taken, allowing
`mflr r9; addi r9, r9, -0x1c` to correctly compute `r9 = 0x195000`, which will be stored to
`KDP+0x5a4`, allowing selector 2 to succeed.

---

## 9. Files Referenced

| File | Relevance |
|------|-----------|
| `sw/g3cpu/pearpc/src/cpu/cpu_generic/ppc_opc.cc` | Contains the `ppc_opc_bcx()` bug (line ~97) |
| `sw/g3cpu/pearpc/src/cpu/ppc_semantics_branch.h` | Template semantics for `bcx` (correctly models `write_lr` before `branch_cond`) |
| `sw/g3cpu/pearpc/src/cpu/ppc_concrete_sem.h` | `ConcreteSemantics::write_lr()` implementation |
| `sim/tools/nklog.py` | Extract NK log from RAM dump |
| `sim/tools/romdis.py` | Disassemble ROM or RAM images |

---

## 10. Fix and verification (2026-11-21)

**Patches** (pinned submodule untouched):

- `phase2/0024-MacG3-generic-bc-bclr-bcctr-set-LR-when-not-taken.patch`: in `cpu_generic/ppc_opc.cc`, `bcx`,
  `bclrx` and `bcctrx` write LR = CIA+4 whenever LK=1; `bclrx` takes its target from the old LR first.
- `jit/0123-MacG3-jitc_armv7-bc-bclr-bcctr-set-LR-when-not-taken.patch`: the same in the JIT core's interpreter
  functions (`cpu_jitc_armv7/ppc_alu.cc`).

**Regression test:** `sw/g3cpu/tests/gen_bcl_elf.py` makes a self-checking ELF (no PPC toolchain): 168 cases,
`bc`/`bclr`/`bcctr` × LK 0/1 × BO forms (CR true/false/always, every CTR-decrement form for `bc`/`bclr`) × CR
bit set/clear × CTR 1/2, each checking taken/not taken, LR and CTR against values computed from the architecture.
Exit code = failed cases. The J1-D register diff could not catch this — `gen_jit_diff_elf.py` already emits
random `bcl`, but both cores had the same bug. Wired in as `test_bcl` in `check_series.sh` (after the 11 ELFs,
once phase2 is applied) and as `jd_bcl` in `mk_jit_diff_set.sh`.

| Run | Result |
|---|---|
| `test_bcl`, native generic, unfixed (macOS host build) | exit 44 — exactly the 44 LK=1 not-taken cases |
| `test_bcl`, native generic, with 0024 | exit 0 |
| Box `check_series.sh … last` (whole series, phase0 → jit/0123) | 11/11 + `test_bcl` PASS, J1-U 249/249, armhf generic + `jitc_armv7` link, 147 JIT warnings (unchanged) |
| Board J1-D set, `run_jit_diff.sh` generic / `jitc_armv7` / lock-step, built with 0024 + 0123 (`/media/fat/macg3/922/`) | **48/48** (30 `jd_<s>`, `jd_srawi/mcrxr/oe`, new `jd_bcl`, 10 `jm_`, 4 `jl_`) |
| `jd_bcl` with the old board binaries (`ls/ppc-jitp`, `ls/ppc-gen`, pre-fix) | exit 44 each — the test catches the bug in both cores |
| 9.2.2 boot in the sim (SCSI, `bye`) | see below |

**9.2.2 boot with the fix:** the NK log now reads `Protecting the nanokernel: 001a4000 001e8000` and has no
"Blue task terminated". The boot goes on to **9 092 block requests** (was ~3 000), then disk I/O stops and the
screen (`MACG3_SIM_FBDUMP`, SIGUSR1) shows the Mac OS "your computer did not shut down properly … Disk First Aid"
alert with its **Done** button, waiting for a click — the system is up to the point of user interaction. The
dialog is drawn with vertical stripe artefacts and no menu bar is visible yet: a display-side question for the
Rage Pro model (`docs/phase5a.md`), not a CPU one. Next: click Done (ADB script, `MACG3_SIM_ADB`) and see whether
the Finder comes up; re-check Mac OS 8.6's stale-pointer NK debugger stop (§9 of `docs/phase2.md`) with this fix,
since a stale LR after a not-taken `bcl` is a plausible source of a stale native routine pointer.

**Dismissing the alert (2026-11-21):** live ADB from a FIFO (`MACG3_SIM_ADB=-`); once the disk had been idle
for 2 minutes after request 9 092, `tap 0x24` (Return = the default Done button). The alert closes and the
"Mac OS 9.2 / Starting Up…" screen is drawn cleanly (no stripes; progress bar at its start), and the boot reads
on: 10 059 block requests (100 699 sectors) and 18 writes (55 sectors) in the next 17 minutes, still one NK log
(no restart), no blue-task termination. That run was then stopped from outside (SIGTERM when the driving session
ended), not by the guest, so whether the boot reaches the Finder is still open.

## 11. Next stop: sound input DMA never completes (2026-11-21)

Long rerun (Return on Done, screenshots every 5 min): the boot stops deterministically at **10 059 block
requests**, ~5 minutes after Done, on the "Starting Up…" splash (progress bar barely started); screen frozen, NK log
clean, CPU alive. Stop state: pc `0x0048a3b0`, r20 = `'ndrv'`, r26 = `'vm  '`.

The loop (`0x48a398–0x48a3b0`, native driver code in RAM) is

```
lwz r4,0(r12); lwz r3,4(r4); bl <bswap32 = ROM 0xffe7c338>; rlwinm. r3,r3,0,21,21; bne loop
```

i.e. spin while bit 0x400 (**ACTIVE**) of ChannelStatus at `base+4` is set. `base` = `**r31` = **`0xf3008900`
= Heathrow DBDMA channel 9, audio (AWACS) input** (the driver object also holds `0xf3008800`, audio out). Just
before, the driver writes ChannelControl = `0x00010001` (set S0) — the stop request — and expects the channel
program to branch out. The program it runs (at `0x5a2000`, little-endian descriptors in the RAM dump):

| Addr | Command |
|---|---|
| `5a2000` | NOP (completed, xferStatus `0x8400` = RUN\|ACTIVE) |
| `5a2010` | INPUT_MORE 0x4000 → `0x59a000`, b=1 (branch if S0) → `5a2060` — **xferStatus 0, never completed** |
| `5a2020` | STORE_QUAD key 6, i=3 |
| `5a2030` | INPUT_MORE 0x4000 → `0x59e000`, b=1 → `5a2060` |
| `5a2040` | STORE_QUAD |
| `5a2050` | NOP, branch always → `5a2000` |

The branch-on-S0 test runs only when an INPUT_MORE completes, and this one never moves a byte: in
`rtl/heathrow_top.v` the DBDMA `dev_ready` for channel 9 is tied to 0 (only MESH ch 0, AWACS out ch 8 and ATA ch 11
are connected), and `rtl/awacs.v` has no capture side. Real AWACS delivers a capture frame every sample period
(silence with no input), so the descriptor finishes, the S0 branch is taken and ACTIVE clears. Not a CPU bug.

Fix (`5c199ad`): `rtl/awacs.v` owes one 4-byte frame of silence per sample period (at most two banked) on
`in_ready`/`in_stb`, wired to DBDMA `dev_ready[9]`/`dev_rdata[9]` in `rtl/heathrow_top.v`. Bench check
(`8e56541`, `sim/tb/tb_blocks.cpp`): the driver's ring (INPUT_MORE, branch if S0 → STOP; NOP back) completes on
silence, fills the buffer with zeros and leaves ACTIVE once S0 is set; with `dev_ready[9]` tied low the same check
fails with status `01840000`, the guest's hang. Bench **269/269**. The CPU series is unchanged by this, so the
generic 11/11 + `test_bcl` and the board J1-D 48/48 of §10 stand.

**9.2.2 boot with both fixes** (sim rebuilt, SCSI, `bye`, Return on Done at 9 092 requests): the boot passes the
old stop and reads on to **11 221 block requests** (109 006 sectors) and 23 writes, then disk I/O stops again. The
"Starting Up…" splash now has the **first extension icon** at the bottom left; five screenshots over 15 minutes are
identical. NK log clean (still `Protecting the nanokernel: 001a4000 001e8000`, no blue-task termination). Stop
state: pc `0x68067f40` (68k emulator), r24 (68k PC) = `0x00787642` in RAM — an extension's 68k code, not yet
identified. Next stop to investigate from here.

## 12. Next stop: LocalTalk waits for an SCC external/status interrupt (2026-11-21)

The stop at 11 221 requests is deterministic (reproduced in a second run). The 68k code at `0x787600–0x787700` is
the **"SCC LocalTalk B v58.6.4"** driver (AppleTalk's LLAP on SCC channel B, the printer port; the string and the
AppleTalk error alerts sit just below it in RAM, `.MPP`/`.ATP` nearby). Disassembly (capstone m68k):

```
787632  movem.l ...; bsr $787658        ; st.b $3a6(a2) (busy); bsr $7876c4; clr.b $3a6(a2)
78763c  tst.b $3a6(a2); bne $78763c     ; wait for the operation to finish
787642  cmpi.w #$8001,(a1); dbeq d4,$787632   ; retry until the reply word is $8001
7876c4  clr.l $398(a2); move.l (a7)+,$39c(a2) ; asynchronous: return address parked, completion from the interrupt
7876f8  movea.l $1d8.w,a0; movea.l $1dc.w,a1  ; SCCRd / SCCWr low-memory globals
787ec4  move.b #3,(a1); move.b d1,(a1)  ; WR3 = $d9/$dd
```

MMIO trace of the stall (`MACG3_SIM_TRACE_DISK=11150`): the CPU keeps drawing (Rage Pro aperture `0x82xxxxxx`) and
taking VIA/timer interrupts, and every ~20 000 accesses re-initialises SCC channel B (`f3012000`, legacy control):
WR9 `40` (reset B), **WR4 `20` (SDLC)**, WR10 `e0` (FM0, CRC preset), WR6 node address, WR7 `7e` (flag), WR12/13 BRG,
WR14 `c0` (DPLL FM), **WR3 `dd`** (Rx enable, hunt, CRC, address search), WR11 `70` (Rx clock DPLL), WR5 `60` (Tx
off), WR0 `30`/`10`/`10` (error reset, reset ext/status), three data reads to drain, WR0 `20`, RR0 read → `44`,
then **WR1 `09` (ext/status interrupt enable) and WR15 `80` (Break/Abort IE only)** — and nothing arrives until its
timer re-initialises.

What it waits for: on real hardware with nothing on the printer port the idle line is continuous 1s, which the SCC
in SDLC mode reports as an **abort** — RR0 bit 7 (Break/Abort) goes to 1 and, with WR15 bit 7 and WR1 bit 0 set,
channel B raises an **external/status interrupt** (RR3 bit 0, IP ext B). That is LLAP's "line idle" signal before it
sends lapENQ to claim a node address. `rtl/escc.v` has no external/status interrupts at all and a fixed RR0 of `0x44`
(Break/Abort 0, Sync/Hunt 0), so the interrupt never comes. DingusPPC (reference) at least sets RR0 Sync/Hunt when
hunt or SDLC mode is entered; it does not model ext/status interrupts either.

Fix (`b93d32e`): external/status interrupts in `rtl/escc.v`, per channel —
- status bits Break/Abort (RR0 b7: 1 in SDLC mode with the receiver on, idle line), Tx Underrun/EOM (b6: cleared by
  WR0 `C0` "reset Tx underrun/EOM latch", set again one character time after the last transmitted byte),
  Sync/Hunt (b4: 1 in sync/SDLC mode while hunting; nothing is ever received);
- IP latched on a change of a bit enabled in WR15 while WR1 bit 0 is set; WR0 `10` (reset ext/status) clears it
  and re-samples; RR3 ext bits (A b3, B b0), RR2 vector codes (ext = 101 A / 001 B), `irq_a`/`irq_b`;
- bench checks for the sequence above (18 new, bench **287/287**; async channels still read RR0 = `44`).

**Result: Mac OS 9.2.2 reaches the Finder desktop in the sim** (SCSI, `bye`, Return on the Disk First Aid
alert). After Return: 13 627 block requests at +5 min, **16 975** at +10 min, plus **108 writes**, then the disk is
idle and the screen stays the same for 15 minutes — what an idle Finder does. The last frame shows the desktop with
its icons (Sherlock, Browse the Internet, Mail, QuickTime Player, Register with Apple, Trash) and the extension
icon strip along the bottom (startup finished). No further LocalTalk work was needed: with the abort interrupt the
driver claims its node address on the empty line by itself. NK log clean. Open: the frame is drawn wrongly
(dithered/striped desktop, no visible menu bar) — a Rage Pro model / display question for `docs/phase5a.md`;
whether the Finder answers input (move the mouse, open the Apple menu via `MACG3_SIM_ADB`) is not checked yet.

**Idle or stopped? Idle.** From the files of that run (trace from request 11 150, RAM dump, PC samples):
- After the last block request the CPU is in the NanoKernel idle task: 11 422 of 11 640 PC samples (98 %) are in
  `0x1adxxx` (NK base `0x1a4000`), stop registers r23/r24 = `'idle'`,`'task'`; the 68k emulator runs only in short
  periodic bursts. That is the blue task blocked in `WaitNextEvent` with nothing to do.
- MMIO in that window (183 000 trace lines, ~15 min): VIA timer 2 (`f3017000/200`), VIA IFR/IER, ~10 500 PIC
  interrupts serviced, 800 Rage Pro register writes; no device being polled in a loop, no disk.
- Low memory: `CurApName` = "DVD AutoLauncher" (a startup background application, the current process when the
  dump was taken), `MBarHeight` = 20, `MenuList` set, cursor visible (`CrsrVis` 1), `Ticks` = 8 577 (guest time
  ~143 s), `ScrnBase` = `0x82800700` (QuickDraw draws through the Rage Pro's big-endian aperture at +8 MB).

So the boot has finished and the system waits for input. The missing menu bar and the extension strip left on
screen are drawing that does not reach the displayed frame — the desktop-pattern fill and the menu-bar fill are
done by the ATI driver, very likely through the 2D engine (`sim/ragepro/ragepro_2d.cc` does solid fill, blit and
host data, no pattern sources, and logs nothing for unhandled operations) or through the BE aperture. Not
verified; it belongs to the Rage Pro work (`docs/phase5a.md`), not to the CPU or the boot path.

## 13. RTL lock-step boot after the divide fix (2026-11-22)

The Rage Pro RTL lock-step boot (`MACG3_RAGEPRO_IMPL=both`) had stopped on a guest `divw` by zero (PearPC
single-step at `ppc_alu.cc:312`). phase2/0026 + jit/0129 (`docs/phase2.md` §10) make divide by zero non-trapping
in both cores. Runs (SCSI, `bye`, Return on the Disk First Aid alert, build `build_x86.sh` with 0026; a scratch
build that also logged every zero divisor / `0x80000000 / -1`):

| Run | Card | Result |
|---|---|---|
| run1 | RTL + model | no `divw` stop; alert at 9 110 requests (RTL and model frames identical), Return; then **13 273 reads / 68 writes** and disk idle; screen: desktop pattern, empty menu bar strip, ROM mini-debugger box (`>`); NK log: **"Blue task terminated - no exception handler registered - srr1/0 00025072 6806d3a4 lr 6806e740"** |
| run2 | RTL + model, divide logging | identical stop (13 273 / 68, same NK line): deterministic. **No divide by zero logged** |
| run3, run4 | model only, divide logging | Finder (16 975–17 101 reads, 108 writes), as before 0026. No divide by zero logged |

So the new RTL-only stop is not the divide result (no divide by zero happens in that run at all; the `divw` of the
pattern-fill session's run was itself on an RTL-timing path). The only card-side difference the lock-step reports
is **`GUI_STAT` (BE aperture `0x827fff38`, register 0x338)**: the CPU gets the RTL value `0x007f0001` (bit 0 =
engine active, 127 FIFO entries free: one register write still queued) where the model always answers
`0x00800000` (idle, 128 free). The check masks `GUI_STAT`/`FIFO_STAT` only while `rtl->idle()` is false at
compare time, so reads that land as the FIFO drains count as mismatches (370–388 per run, first ~request 11 830,
after Done; only the first 20 are printed). "Busy, 127 free" is legal hardware behaviour, so either the driver
mishandles it (a path the model never exercises) or the RTL's busy window is longer/odd. Not yet shown which read
leads to the 68k exception. Next: an RTL run logging PC/LR/value of every `GUI_STAT`/`FIFO_STAT` read and every
mismatch from ~request 11 800; disassemble the reader from the RAM dump; cross-check by making the RTL report idle
once only its FIFO is draining.

**Finder input (model-only runs, `MACG3_SIM_ADB=-`):** keyboard works (⌘N made "untitled folder"); the mouse
**button** works (a click opens the Apple menu at the pointer); mouse **motion does not**: after +240 px of
`mouse` deltas the pointer and the click stay at the top left, and the RAM dump has `MTemp` = `RawMouse` =
`Mouse` = (15,15) — the deltas never reach the Cursor Device Manager. `rtl/cuda_via.v` answers Talk R0 with
`{~btn, dy[6:0]}`, `{1, dx[6:0]}` on autopoll; why 9.2.2 ignores the motion is open (ADB follow-up).

### 13.1 Isolating the RTL-only stop (2026-11-22)

New sim debug switches (`sim/ragepro/ragepro_bus.cc`): `MACG3_RAGEPRO_LS_PRINT=<n>` prints up to n lock-step
mismatches (default 20), now with the PPC pc and r24 (68k PC); `MACG3_RAGEPRO_LS_CPU=model-stat|model` hands the CPU
the model's value for GUI_STAT/FIFO_STAT, or for every read, while the RTL still runs; `MACG3_RAGEPRO_RTL_IRQ=0`
disconnects the RTL's interrupt.

Traced run (MMIO trace from disk request 11 700, `MACG3_SIM_TRACE_DISK`): all GUI_STAT mismatches come from one driver
routine at `0086ced4` — `lwbrx GUI_STAT; clrlwi. r0,r0,31; bne busy` — an "engine idle?" check that returns 0 when
busy (the caller retries); harmless. The crash is at about request 13 030: 68k code copies the Pascal string
"Recent Applications" to `0xfffffeaa` (a NULL handle/pointer minus 0x156), then pushes on a 68k stack below 0
(`0xfffffdxx`), and the blue task dies at `6806d3a4`. Card bus errors in the trace (`r4/w4 827f…`, `cpu_err`) start
only at 13 341, after the crash, from a driver loop writing junk to CRTC_INT_CNTL.

| Run | Card | CPU reads | Card IRQ | Result |
|---|---|---|---|---|
| run6 | RTL + model | GUI/FIFO_STAT from the model | RTL | crash at 13 340 |
| run7 | RTL + model | every register from the model | RTL | crash at 13 340 |
| run8 | model | model | model (`MACG3_RAGEPRO_IRQ=1`) | **Finder** (17 082) |
| run9 | RTL + model | RTL | **disconnected** | **Finder** (17 082) |

So the RTL-only stop is caused by the **RTL's interrupt** (CRTC VBLANK/VLINE via `pci_irq`), not by register
values or access latency. The model's interrupt, with the same `irq = (bit2 & bit1) | (bit4 & bit3)` rule, does not
trigger it; the model only sets VBLANK_INT when polled (every 256 clocks or on a CRTC_INT_CNTL read), the RTL from
its CRTC. Next (Rage Pro RTL work): log both cards' irq edges and CRTC_INT_CNTL accesses with sim time and compare
rate/phase/ack-to-deassert; check whether the RTL raises an interrupt the driver did not enable (e.g. VLINE with
CRTC_VLINE_CRNT from reset) or re-asserts right after the w1c ack; then which interrupt-time code path in the
guest leaves the NULL handle behind.

### 13.2 Interrupt ack fix, and what is left (2026-11-23)

`rtl/ragepro.v` queued `CRTC_INT_CNTL` writes in the 16-entry command FIFO and made its reads wait for the engine to
go idle, so an interrupt ack written during a blit did not take effect, and the line stayed up after the handler
returned. On the mach64 only draw-engine registers are queued. Fixed: `CRTC_INT_CNTL` has a direct bus path (`B_INTW`
write, read through `B_RREG2` like GUI_STAT). Bench: `tb_ragepro` `check_int_direct` (end of every synth run, RTL only)
acks VBLANK_INT mid-fill and reads INT_CNTL mid-fill; the old RTL fails it (read stalls until idle, irq still up after
the ack), the new one passes (seeds 1–12); `make tb` 287/287.

It was not this crash. Run matrix (9.2.2, SCSI, `bye`, Return on Done; new switch `MACG3_RAGEPRO_RTL_IRQ=model` =
interrupt line from the model's timing):

| Run | Card | Interrupt | Result |
|---|---|---|---|
| run8 | model | model | Finder (17 082) |
| run9 | RTL + model | none (`RTL_IRQ=0`) | Finder (17 082) |
| run7 | RTL + model, CPU reads the model's values | RTL | crash at 13 340 |
| run10 | RTL with the direct INT_CNTL path | RTL | crash at 13 341 |
| run11 | RTL + model | model's timing (`RTL_IRQ=model`) | crash at 13 341 |
| run12 | RTL only (`IMPL=rtl`) | RTL | crash at 13 341 |

The crash needs card interrupts **and** the RTL card's access timing; register values, interrupt phase and the
lock-step harness are ruled out. What the RTL does that the model does not: every register read and framebuffer
access waits until the FIFO is empty and the engine idle, and the engine takes real time (the model is instant),
so the CPU stalls inside PCI accesses and interrupts land at different points of the guest's code. Next: measure the
RTL's per-access stall (histogram of req→ack clocks, longest stalls with pc) around the crash; compare with what a
real mach64 does (framebuffer reads while the engine draws are not held off by the chip; QuickDraw waits for idle
itself), and either narrow the RTL's wait-for-idle to what the hardware does or speed up the engine; then find the
guest race (68k code storing "Recent Applications" through a NULL handle at ~request 13 030).

### 13.3 RTL-only stop: what the 68k code does (2026-11-23; resolved in 13.4)

- RTL access latency up to the alert: 1–15 clocks, no access ≥ 16 (`MACG3_RAGEPRO_STALL_LOG=16`), so the RTL's
  wait-for-idle does not stall the CPU materially; the driver polls GUI_STAT before touching the framebuffer.
- Model card + `MACG3_RAGEPRO_IRQ=1` with a constant ack delay of 4/8/12 clocks, and with a random 1–15 clock delay
  (`MACG3_RAGEPRO_MODEL_LAT=rand`), all pass 13 341 and reach the Finder (17 088). Plain latency is not the trigger.
- Disk request stream is identical (13 345 requests) model vs RTL up to the stop.
- The "Recent Applications" store through a NULL pointer is **Apple Menu Options** (prefs "Apple Menu Options Prefs",
  types `C&Jp`/`CDAA`): its INIT calls its own A5 glue (`move.l a5,-(a7); lea A5save(pc),a0; movea.l (a0),a5`)
  before the INIT has stored A5, so A5 = 0 and its globals land in the ROM window at `0xfffffdxx`. `MACG3_SIM_PCWIN`
  shows the **model run takes the same path with A5 = 0** — a latent extension bug in both runs (writes to ROM are
  ignored), not the RTL divergence. The prefs on disk are valid (CDAA = 3, counts 10/10/10).
- The INIT is loaded 0x30 bytes higher in the RTL run: the heap layout already differs before it runs, so the fork
  is earlier and the blue-task termination (`6806d3a4`) later.
- `MACG3_SIM_POSTLOG=600000` (pc/r24/r1 per poll after that common stray write) runs exist; 68k code pages seen only
  in the RTL run after it: `0x4dxxx`, `0x20bxxx`, `0x42axxx`. Next: look at those pages in the RTL run (what runs
  there, from which caller), then work back to the first divergence (heap 0x30).

New sim debug switches (`sim/sim_top.cpp`): `MACG3_SIM_REGRING=<n>` (ring of poll samples dumped on the first CPU
write ≥ 0xfff00000), `MACG3_SIM_PCWIN=<lo>:<hi>` (registers when the 68k PC is in a window), `MACG3_SIM_POSTLOG=<n>`,
`MACG3_SIM_BUSCLK=tb` (MMIO clocks count against the timebase budget; breaks the OF console, kept for reference).

### 13.4 Root cause: the sim's 32-clock bus timeout (fixed by fc11e58); 9.2.2 reaches the Finder on the RTL card

**Result.** On main `b9d77fa` (rebased), 9.2.2 with `MACG3_RAGEPRO_IMPL=rtl` and the card interrupt on reaches the
Finder: 17 084 block reads, 108 writes, then idle; menu bar, desktop pattern, icons and the extension strip, the same
as the model card. Bench: `make tb` 287/287, `tb_ragepro` seeds 1 and 2 PASS (each ends with `check_int_direct`).
No RTL change was needed, so no new Quartus fit.

**Cause.** `sim_top_read/write` gave every CPU access 32 clocks to be acked and then faked a master abort (read
all-ones, write dropped) and released the bus. The Rage Pro RTL acks a register read or framebuffer access only
when its write FIFO has drained and the VRAM port is free, which behind a 2D operation or a scanout burst can take
longer. When it did, the CPU got a bogus value or lost a write, and the card's late ack then answered the CPU's
**next** access. The ragepro-board session found and fixed this in `fc11e58` ("sim: PCI accesses wait like the
board's H2F bridge": PCI memory/I/O now wait up to 4 194 304 clocks, as `fpga/rtl/macg3_h2f.v` does) while chasing
lock-step mismatches; it was merged into main after this branch was cut.

Why it looked like "interrupts + RTL timing":
- The model card acks in one clock, so it never times out (model + constant 4/8/12 or random 1–15 clock ack delays all
  reach the Finder: the delays stay under 32).
- With the 05caff8 RTL nearly all accesses took 1–15 clocks; the run-wide histograms show the rare exception (run14:
  one access of 4 096–8 191 clocks). One such access before ~13 340 is enough: a lost or misattributed MMIO access
  shifts the guest's state (the system heap is already 0x30 bytes different when Apple Menu Options loads), and the
  boot later dies with a nested 68k exception (blue-task trap at `6806d3a4`, ROM offset `0x36d3a4`: the emulator's
  exception entry traps if its "entering a 68k exception" bit, r25 & 0x800, is already set).
- Whether a long stall lands before that point depends on when the 2D engine is busy, which the card interrupt
  changes (VBL-time cursor/drawing work), hence "no interrupt, no crash".

**Check.** Same main build with the old timeout forced back (`MACG3_SIM_PCI_WAIT=32`, new debug override): the boot
stops again (13 677 requests, no Finder). With main's RTL (DDR VRAM timing from ragepro-board) accesses are slower
still: 49 718 of 32–63 clocks and a tail up to 16 384+ in one Finder run, so with the 32-clock timeout it fails earlier.

**What the guest symptom was not.** The "Recent Applications" store through A5 = 0 (13.3) is a latent Apple Menu
Options bug that also happens with the model card (writes into the ROM window, ignored); it is not related.

**RTL wait-for-idle vs the mach64.** The RTL holds register reads and framebuffer accesses until its FIFO is empty
and the engine idle; DingusPPC (reference) has no FIFO/busy model at all (engine runs inside the trigger write), and
the Linux mach64 driver treats all GUI registers as FIFOed and waits for idle before touching the framebuffer, as the
ATI Mac driver does (it polls GUI_STAT first; 13.1). The RTL's behaviour is a stricter but legal ordering; the waits
are visible only as bus latency, which the board bridge tolerates (4M-clock timeout). Narrowing them is not needed for
correctness; a word-wide fill/blit would shorten them (performance item, not done here).

**Timebase.** In `--timebase=icount` TB/DEC advance only with retired instructions, while devices also run during
the clocks a CPU access is stalled; on a 750 the TB keeps counting through a stall. A prototype that advances TB/DEC by
the stall (and takes those clocks off the next poll so device time stays 4 bus clocks per TB tick) also reaches the
Finder on the RTL card. Not committed: not needed for this fix, and it changes every run's timing; worth a separate
change if long PCI stalls (now up to 4M clocks) make DEC-based timing drift visible.

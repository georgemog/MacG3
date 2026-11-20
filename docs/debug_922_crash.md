# Mac OS 9.2.2 "Blue task terminated" Crash — Root Cause Analysis

**Date:** 2026-11-20  
**Branch:** `claude/priceless-pasteur-90306f`  
**Symptom:** Mac OS 9.2.2 crashes with "Blue task terminated" after extensions load  
**Root cause:** PearPC `bcl` instruction bug → wrong NK physical base → `$FE06` selector 2 fails

---

## 1. Crash Symptom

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

## 8. Fix (Not Applied — Diagnosis Only)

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

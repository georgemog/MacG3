# Guest memory through the A9 MMU: high-level design (2026-12-12)

Status: **proposal, not started**. This is item 9 in `docs/jit_speed_options.md`. Estimates are not measured; every one
of them is named as an estimate and has a measure-first step in the plan below.

## 1. Today: the soft-TLB

Every guest load and store in translated code runs an inline probe of a direct-mapped soft-TLB (`jit/0122`, `0227`):

- 1024 entries indexed by EA bits 21:12, with the table base pinned in `r10`.
- Each entry `JitcTlbEntry {tag_r, tag_w, addend, tag_x}` gives host address = EA + addend.
- The inline word load is 8 words (`jit/0227`): index, load the tag, `teq tag, ea, lsr #12` (which also catches page
  crossing), load the addend, the access, and the miss branch.
- Misses go to an out-of-line stub. It walks the BATs and the hashed page table without raising an exception and fills
  the entry, or sends the access to MMIO (`jitcLsFast`), or runs the interpreter op, which raises the DSI.
- One table per data context (DR = 0; DR = 1 PR = 0; DR = 1 PR = 1), times 16 address-space contexts keyed by all 16
  SRs and the BATs (`jit/0146`, `0159`, `0192`).
- `tag_w` is never filled for pages with translated code (`gJitcCodePage`), so stores there take the self-modifying-code
  (SMC) path.
- Cost: inline loads and stores are 9–12 % of core #1 time and C load/store about 5.8 % (`jit_j5.md` §29). `r10` is
  pinned for the probe, which is one reason a register allocator has no host registers left (§31).

On the host side, core #1 runs one short-descriptor L1 table (`platform/baremetal/mmu.c`): 1 MB sections, TTBCR = 0,
all domains client, and identity maps of the carve-out (firmware `0x24000000`, guest RAM `0x28000000`, JIT cache
`0x38000000`), the mailbox, the H2F/LW bridges and the HPS registers.

## 2. Idea

Give translated code a second ARM page table, a **shadow** of the guest's current PPC translation. A guest load then
becomes `LDR rD, [rA, #d]` at the guest EA itself, with no soft-TLB probe:

- The A9 MMU translates the EA through the shadow table to the host PA of guest RAM.
- A miss in the shadow table is an ARM data abort. The abort handler walks the guest BATs and HTAB in the same way as
  today's fill stub, installs the ARM entry and retries the instruction.
- Only a translation the guest does not have becomes a guest DSI.

This is what Emu68 does for the Amiga, except that Emu68's map is static. Ours would follow the guest MMU.

## 3. Design

### 3.1 Two page tables, switched at the JIT boundary

| Table | Used by | Contents |
|---|---|---|
| **Host** (today's, ASID 0) | C code: dispatcher, interpreter, slow paths, devices, DMA | Unchanged identity map, with all entries made **non-global** (nG) |
| **Shadow** (one per guest context and PR, with its own ASID) | Translated code only | The guest's EA → host PA of guest RAM or ROM, plus the **host window** (§3.2) |

- Entering translated code (dispatcher → block) writes TTBR0 and CONTEXTIDR (the ASID) and does an `ISB`. Every exit to
  C switches back. ASID tagging means neither switch flushes the TLB.
- Host entries must be non-global. Otherwise a global host TLB entry would answer for a guest EA at the same VA.
- Contexts map one-to-one onto today's: 16 SR+BAT contexts × {PR = 0, PR = 1}, plus one real-mode table (DR = 0, EA =
  PA, static). That is 33 shadow tables. The A9 has 256 ASIDs, so ASIDs never need recycling.
- `jitcMmuContext` (exception, `rfi`, `mtmsr`) and `jitcSrChanged` (`mtsr`, BAT writes) pick a shadow table instead of a
  soft-TLB table. A context seen before keeps its table, so a switch is a TTBR write. Today a switch to an unseen
  context clears its tables; under this design it would also clear a 16 KB L1.

### 3.2 The host window: one reserved guest segment

The shadow table covers all 4 GB of guest EA, but translated code still needs some host memory at the same time: the
code cache (32 MB, `B` range), `gCPU` (r11), the IB hash and the stubs. These have to sit somewhere in the same 32-bit
address space, which is the **collision** problem.

Design choice:
- Reserve **one 256 MB guest segment** (for example EA `0x30000000`–`0x3FFFFFFF`, where the code cache already lives)
  as the host window, at the same VA in both tables.
- Relink or remap the firmware's data that translated code touches into that window, or reserve segments 2 and 3 if
  relinking is too much.
- Every inline load and store gets a **segment guard**: the access goes through the shadow only if EA[31:28] is not the
  reserved segment. Guest accesses to that segment fall back to the current soft-TLB path, so correctness never depends
  on the guest leaving the segment alone; it only costs speed.
- The guard is 2–3 words (`eor tmp, ea, #K<<28; cmp tmp, #1<<28; blo soft`). An inline load becomes about 3–4 words
  instead of 8.
- The segment is chosen at firmware start (a config word), because Mac OS 9 and OS X lay out EA differently. A prof
  counter of guard hits tells you whether the choice is right.

### 3.3 Filling the shadow (and the R/C bits)

- Shadow entries are created **on fault**, just as today's soft-TLB fills on a miss.
- The abort handler does the following:
  1. Switch to the host table.
  2. Decode the fault: DFAR gives the EA and DFSR gives read or write.
  3. Walk the BATs and the HTAB.
  4. Then do one of three things:
     - **Fill:** install a 4 KB small page, or a section or supersection for a BAT block, and return to retry the
       instruction.
     - **MMIO:** emulate the access (§3.6).
     - **DSI:** raise a guest DSI (§3.5).
- **R/C bits fall out of this.** The PPC sets R on any access and C on the first store. A fill happens on a first
  access, so the handler sets R in the guest PTE then. A page filled by a load is installed read-only unless C is
  already set; the first store faults again, the handler sets C and makes the page writable. This matches the
  hardware's semantics.
- The architecture requires `tlbie` after the OS clears R or C, and that drops the shadow entry, so the cycle restarts.
  No change is lost.
- BAT mappings become 1 MB sections or 16 MB supersections when they are aligned. That gives far more TLB reach than 4 KB
  pages (§4.4).

### 3.4 Invalidation

| Guest event | Today | Shadow |
|---|---|---|
| `tlbie` | Drop the page in every context's soft-TLB | Clear the L2 entry in every shadow that has the EA; `TLBIMVAA` (all ASIDs) |
| `tlbia`, SDR1 | Drop all contexts | Clear all shadows (L1 16 KB each, L2s to free list); `TLBIALL` |
| `mtsr`, BAT write | Leave context (`jitcSrChanged`) | Same; next entry switches TTBR / ASID |
| Store into a page with translated code | `tag_w` never filled → SMC path | Page mapped **read-only** in all shadows → store aborts → SMC path (§4.2) |
| Guest RAM page newly translated | `tag_w` dropped (`gJitcCodePage`) | Write permission dropped in every shadow mapping that PA (needs a PA → shadow-entries reverse map) |

### 3.5 Precise guest DSI

- Most aborts are fills and simply retry, so no guest state needs rebuilding.
- A real guest DSI needs the guest PC and registers at the faulting instruction:
  - **Registers:** guest GPRs live in `gCPU`, apart from the static map (CR in `r9`, XER in `r4`, guest r29/r24/r4 in
    `r5`–`r7`). The handler stores those back from the banked abort context. Any later register allocator must keep
    the same property.
  - **Guest PC:** each page's `entrypoints[]` maps guest word → host address. The inverse (host PC → guest word) is a
    binary search over the page's runs, as long as each instruction's inline code is contiguous. Loads and stores in
    cold stubs need their own small table.
  - **Update forms** (`lwzu`, `stwu`): keep the access before the rA update in every template, so a fault leaves rA
    unchanged.
  - **`lmw`/`stmw`/string ops:** a partial transfer is architecturally allowed on a DSI, so they restart.

### 3.6 MMIO, ROM and VRAM

- **ROM:** mapped read-only to the copy at `0x27000000`. Guest writes to ROM fault, then are ignored or emulated as
  today.
- **I/O** (Heathrow, PCI, Cuda, the Rage Pro registers): never mapped, so every access aborts and is emulated. This is
  slower per access than today's `jitcLsFast` route (§4.3).
- **VRAM:** could map straight to DDR at `0x3C000000`. That is the OS X boot-speed session's lever (item 6) for free,
  but only after ordering against the 2D engine, the aperture endian modes and scanout coherency are solved. Start with
  VRAM faulting like other I/O, as today.

### 3.7 Phasing: loads first

Stores into pages with translated code are frequent: 16.5 M to the 9.2.2 Finder (`jit_j5.md` §29). The ARM's smallest
page is 4 KB, so it cannot follow today's line-granular tracking (`gJitcLineMap`). Each of those stores would become an
abort.

- **Phase A:** loads go through the shadow and stores stay on the soft-TLB path. Most guest memory accesses are loads,
  so this takes most of the gain and none of the SMC risk.
- **Phase B:** stores through the shadow too, but only if the Phase A profile shows the aborts on code-page stores
  would be cheaper than the soft path they replace.

### 3.8 Back-end switch

The JIT chooses the soft-TLB or shadow template at translate time, from a firmware config word. That allows the
following:
- **Lock-step:** builds keep the soft-TLB, because their RAM write log sits in `ppc_write_physical_*`. Lock-step then
  checks the shadow build only at block ends, so add a shadow lock-step mode whose filled pages must match the
  soft-TLB's walk.
- **A/B timing:** the same firmware with the flag on and off.
- **A safe fallback** if a guest or OS turns out to misbehave.

## 4. Problems

| # | Problem | Severity | Mitigation |
|---|---|---|---|
| 1 | **4 GB address collision**: guest EA and the host's code cache, `gCPU` and tables share one 32-bit space | Blocker without §3.2 | Reserved segment plus inline guard; guest accesses there use the soft path |
| 2 | **Abort cost**: an A9 data abort with handler entry, TTBR switch, walk and return costs hundreds of cycles (to be measured), against a soft-TLB miss stub of tens | High | Fills are once per page per context; measure abort rate × cost before Phase A is committed |
| 3 | **Stores into code pages** at 4 KB granularity: 16.5 M on the 9.2.2 boot | High for stores | Phase A keeps stores on the soft path (§3.7) |
| 4 | **TLB reach**: the A9 main TLB has 128 entries (512 KB with 4 KB pages), while the soft-TLB has 1024 (4 MB). HW refills are hardware walks, cheap when the tables are in L2, but more frequent | Medium, unmeasured | Sections and supersections for BAT ranges; keep shadow L1/L2 tables cacheable |
| 5 | **MMIO by abort** is slower than `jitcLsFast` | Medium on I/O-heavy phases (disk, video) | Constant-address I/O can keep a direct call, as Emu68 does; the soft path also stays for the reserved segment |
| 6 | **TTBR switch on every exit to C** (dispatcher about 136,000 calls/s, plus slow paths): a TTBR0/CONTEXTIDR write and an `ISB` each way | Low to medium | ASIDs avoid TLB flushes; batch exits where possible |
| 7 | **Context churn on OS X**: 16 `mtsr` per return to user, and new SR sets per fork | Medium on OS X | Same context cache as today; a new context costs a 16 KB L1 clear plus fills |
| 8 | **Reverse map PA → shadow entries** for SMC write-protect and `tlbie` | Medium (memory, code) | Per-page list of filled shadow slots, as §32 already suggests for IB entries |
| 9 | **Precise state from aborts**: host PC → guest PC tables, registers in the abort context | Medium | Fixed static register map; contiguous templates; a cold-stub table |
| 10 | **Shadow table memory**: 33 L1s × 16 KB plus 1 KB L2 per MB of mapped EA per context, about 5–10 MB at worst | Low | Lazy L2 allocation from a pool with LRU; fits in the 43 MB heap |
| 11 | **Protection model**: PPC Ks/Kp + PP vs ARM AP | Low | Separate shadows for PR = 0 and PR = 1 (as today's soft-TLB tables), so each shadow needs only RW/RO/none; no domain switching. Guest no-execute (N) is irrelevant because the host never executes from guest mappings: all shadow entries are XN except the code-cache window |
| 12 | **Guest little-endian mode** (`MSR[LE]`) and byte-reversed ops | Low | `lwbrx` etc. keep `REV`; LE mode stays on the soft path |
| 13 | **Verification**: lock-step never sees the shadow tables | Medium | Shadow lock-step mode (§3.8) and a per-fill cross-check against the software walk in debug builds |

## 5. Improvements

| Improvement | Estimated effect |
|---|---|
| Inline load from 8 words to 3–4 (guard plus `LDR`) | Inline ld/st is 9–12 % of core #1; about half of that template time is removed for loads (≈3–5 %, est.) |
| Misses handled by a hardware walk once filled; no soft-TLB conflict misses (1024 direct-mapped entries today) | Part of the 5.8 % C ld/st bucket (est. 1–2 %) |
| Unaligned and page-crossing accesses in hardware (A9 with SCTLR.A = 0; normal memory) | Removes the page-crossing miss case |
| **`r10` freed** (no soft-TLB base in translated code once loads and stores are shadow) | The host register the §29/§31 register allocator lacks |
| R/C bits set exactly when the guest touches a page | Equal to today's fill path, no extra work |
| VRAM straight to DDR becomes a mapping (after coherency work) | Item 6's 1–2.5 % on OS X |
| Fewer soft-TLB flush costs: `tlbie` drops one shadow entry, no 128 KB clears | Small, mostly OS X |

**Net estimate: 5–10 % on 9.2.2 and 8.6, less on OS X**, where problems 2, 6 and 7 cost the most. The range is wide
because the abort cost and the TLB reach are unmeasured.

## 6. Plan (each step gated like a speed round)

1. **Measure first (no product change):**
   - the A9 data-abort round trip on the board (fault, handler, TTBR switch, return)
   - prof counts of guest loads and stores by page and context, soft-TLB fills per second and conflict misses
   - exits to C per second
   - stores into code pages
   - EA distribution by segment per OS, which decides the reserved segment

   Go ahead only if (inline ld/st share × template saving) − (fills × abort cost) − (exits × switch cost) is ≥ 3 %.
2. **Host table non-global and the host window:**
   - move or relink what translated code touches into the reserved segment
   - add a second static TTBR with an empty shadow and the TTBR switch at every JIT entry and exit

   No guest change yet. Gate: boots and timing flat.
3. **Real-mode shadow (DR = 0)**, static: EA = PA for guest RAM and ROM, I/O faulting. Loads only.
4. **Translated shadows (DR = 1)** with the abort-fill handler, R/C bits, `tlbie`/`tlbia`/SDR1/`mtsr`/BAT invalidation,
   precise DSI, and the segment guard. Loads only (Phase A).
5. **A/B**, lock-step in shadow mode, and the usual gates on 9.2.2, 8.6 and OS X.
6. **Phase B (stores)** only if step 1's numbers for code-page stores allow it.
7. **Register allocator** with the freed `r10`: separate item 3 in `jit_speed_options.md`.

## 7. Open questions

- The real A9 abort cost on the board, with L1 and L2 warm.
- Whether any guest uses the chosen reserved segment for hot data (OS X user processes can map anything).
- Whether `gJitcLineMap`-style line tracking can be kept for stores without the soft path (it probably can't at 4 KB).
- Whether the Rage Pro 2D engine and scanout can live with VRAM mapped cacheable from core #1.
- Interaction with the lock-step build and its RAM write log.

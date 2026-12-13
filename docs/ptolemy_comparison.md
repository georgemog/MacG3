# Ptolemy's Epicycle and the MacG3 PowerPC JIT: ideas to borrow

Dec 13, 2026

Ptolemy (`github.com/dadanobel/ptolemy`, read at `458b27f`, 2026-12-13, GPL-2.0-or-later) is a G3/G4 Power Mac
emulator for Apple silicon. Its CPU, Epicycle, translates PowerPC to ARM64 block by block and runs the result inside a
Hypervisor.framework vCPU. The host MMU does the guest's address translation through ARM page tables that mirror the
PowerPC MMU, so a guest load is one ARM load and a byte swap. There is no soft-TLB.

This note compares it with `cpu_jitc_armv7` and lists what MacG3 could take. Only the CPU side was read
(`epicycle/README.md`, `jit.c`, `hvf.c`, `interp.c`, `docs/architecture.md`). Graphics (Metal, Radeon, Voodoo) has no
counterpart here. **Nothing below has been tried or measured on MacG3.** Figures quoted from Ptolemy are its own
measurements, taken from its source comments.

## Side by side

| Aspect | Ptolemy Epicycle | MacG3 `cpu_jitc_armv7` |
| --- | --- | --- |
| Host | ARM64 on Apple silicon, EL1 in an HVF vCPU | ARMv7 Cortex-A9 core #1, bare metal |
| Guests | 750, 7400, 7455, 7447A, dual 7447A; Mac OS 9.2.2, OS X 10.0–10.5 | 750; Mac OS 8.6, 9.2.2, OS X 10.1 |
| Translation unit | Block within a 4 KB page, superblocks | Run within a page; traces across `b`/`bl` (jit/0259) |
| Cache key | `pc`, PR, IR, XER.SO, physical page | Physical page, word index |
| Guest memory | ARM stage-1 tables mirror the PPC MMU, filled on data abort | Inline soft-TLB probe on every access, 16 contexts |
| Address-space switches | Up to 8 SR configurations, each with its own roots and ASIDs | 16 contexts keyed by 16 SRs + 16 BAT words (jit/0192) |
| `icbi` | Inline filter; exits only at `isync` with a non-empty queue | C helper `jitcIcbiEA` per `icbi` (jit/0222) |
| Rare instructions | Interpreter runs on until >8 translatable in a row (max 256) | One interpreter call per instruction; interpret-first on SMC-hit pages |
| Registers | r0–r12, r31 fixed; per-block cache for others | CR, XER, r29, r24 pinned; rest in memory |
| CR | Each field a 64-bit value (needs 64-bit host registers) | Field written eagerly; cmp+bc fused on NZCV |
| FP | FPR cache, lazy FPSCR, hoisting, directed-rounding fast paths | Inline VFP checked against an IEEE oracle; no FPR cache |
| Devices | Stage-2 data abort, decoded on the host | Never in the soft-TLB; slow path via the I/O cache |
| Verification | Interpreter lock-step, Unicorn random-program lab with ddmin, bare-metal journals | Lock-step vs PearPC, 60-ELF diff set, encoder golden test |

## Ideas to borrow

### 1. A working reference for shadow page tables (`jit_speed_options.md` item 9)

`docs/arm_mmu_design.md` proposes a shadow ARM page table so that guest loads and stores become plain `LDR`/`STR`.
Ptolemy ships that design (`epicycle/hvf.c`). Its comments record the problems it hit and what fixed them, each of which
MacG3 would meet:

| Ptolemy mechanism | Why (Ptolemy's measurement) | MacG3 relevance |
| --- | --- | --- |
| **SR slots:** up to 8 configurations of all 16 SRs, each with its own DR=1 supervisor and user roots and ASIDs; a configuration seen before comes back by a TTBR0 write alone, with its TLB entries | XNU reloads the SRs on every exception from user mode and back: up to 126,000 switches a second in Xbench Quartz | `arm_mmu_design.md` §3.1 plans 33 tables with fixed ASIDs; OS X 10.1 does 16 `mtsr` per return to user (§33) |
| **`tlbie` of an unmapped page does nothing:** a bitmap of pages within a segment that any table may hold an L3 entry for; a miss needs no TLB work and no new ASID | XNU's physical-copy windows: 1.3 M `tlbie` a second, 39 % of the vCPU | Blocker (c); MacG3 already drops only the congruence class (jit/0199) |
| **Invalidate by VA, not by fresh ASIDs:** a removed entry is queued for `TLBI` by VA in every ASID that shows its set, at both aliases; fresh ASIDs only when the queue overflows | Fresh ASIDs lost every slot's TLB; Xbench Quartz removed entries ~17,000 times a second | A9 has `TLBIMVA`/`TLBIMVAA`; same choice |
| **Small DBATs stay out of the address-space key:** DBATs up to 512 KB are handled page by page, not as part of the BAT set an SR value is tied to | XNU moves DBAT0/1 for its copy windows ~10,000 times a second | Also applies to today's soft-TLB contexts: jit/0192 keys on all 16 BAT words. Check whether 10.1 moves small DBATs |
| **SR values tied to BAT sets** (`bat_tied_ok` in `jit.c`): a BAT change flushes only when an SR value in use was first used with other BATs | Mac OS 9's nanokernel moves between task and idle spaces ~5,000 times a second; each move flushed everything (24,871 flushes in 5 s) | MacG3's jit/0192 solves the same problem by keying contexts; no change needed |
| **Generations, not `memset`, on flush:** a flush frees every set by bumping a generation; a set's tables are cleared only when it is taken again | Zeroing 8.5 MB of sets kept the vCPU in `memset` 77 % of an idle Mac OS 9 desktop | A 16 KB L1 per context would be cleared on every unseen-context switch (`arm_mmu_design.md` §3.1) |
| **Precise DSI from a data abort:** `dfault` decodes the faulting host instruction to recompute the guest EA (`jit_mem_ea`), checks both pages for a crossing access, then rebuilds PPC state from the host PC (`jit_restore`) | Required for correctness | Blocker (e). MacG3 has the page-offset word after each helper call, not a host-PC → guest-state table |
| **C bit by write permission:** `map_page` maps a page read-only unless the access may set C; a later store faults and upgrades the entry | Required: no hardware R/C bits | Blocker (b), same answer on ARMv7 short descriptors (AP[2]) |
| **A protection DSI drops the page's entries at once** (`PT_DSI_UNMAP`), so the guest's following `tlbie` of that page finds nothing to do | XNU replaces such PTEs right after the fault | Cheap to copy |
| **`icbi` maps the page** as a load would (`AT` in JIT code) | Apple Service Diagnostic's line-by-line flush loop left the VM 3.58 M times in 5 s | Relevant only once item 1 exists |

**What does not carry over.** Ptolemy has a 64-bit address space: the engine lives above 8 GiB, and guest EAs at
4–8 GiB alias 0–4 GiB in every root. Blocker (a), the collision between the 4 GB guest EA space and the JIT's own
memory, therefore never arises for it. On the A9 the reserved host window of `arm_mmu_design.md` §3.2 is still needed.
Ptolemy's stage-2 MMIO trap also has no direct A9 equivalent; MMIO pages would stay unmapped in the shadow table and
fault (blocker (f)).

### 2. `icbi` inline

Epicycle's `icbi` (`jit.c`, case 982) never calls C when it does not need to:

- the same page as the previous `icbi`: nothing;
- a physical page no translated code has been made from (`cm[]`, one byte per physical page, set when a block is
  translated): nothing;
- otherwise the EA is queued in the environment (`icbi_ea[]`, `icbi_n`).

Only an `isync` with a non-empty queue leaves translated code. OS X's `sync_cache` runs `icbi` per 32-byte line over
every new page, so most `icbi`s land on pages without code or on the page just seen.

MacG3 calls `jitcIcbiEA` for every `icbi` (jit/0222). `jit_j5.md` counts 6.1 M `icbi`s on the OS X 10.1 boot (§15)
and 1.5 M fallbacks on 8.6 (§24). **Measure first:** count `icbi`s that hit the previous page or a page with no
`xlated` bit, and the cost of one `jitcIcbiEA` call. Est. well under 1 % on Mac OS 9, more on OS X.

### 3. Stay in the interpreter for a run

After an instruction Epicycle cannot translate, the interpreter keeps going until more than 8 translatable
instructions come in a row, at most `PT_INTERP_BATCH` (default 256 on the machine). Clusters of rare instructions then
cost one exit, not one per instruction.

MacG3 calls the interpreter one instruction at a time from translated code (`ppc_opc_gen_interpret`, about 59 opcode
classes) and has a separate interpret-first loop for SMC-hit pages (jit/0256). The fit is the call-outs that come in
clusters, such as supervisor code around exceptions and the firmware. **Measure first:** histogram the run lengths of
consecutive interpreter call-outs per block. Small; listed with the ≤1 % items.

### 4. Verification

- **Random programs against Unicorn** (`tests/epicycle/lab.py`): random instruction sequences run on the JIT and on
  Unicorn's 750 model, with Book I corrections where Unicorn is wrong, and failing cases shrunk by ddmin. Lock-step
  compares the JIT with PearPC's interpreter, so it cannot see a bug in PearPC itself. MacG3 has no Unicorn use.
- **Bare-metal tests with reference journals** (`sys1.S`–`sys9.S`): exceptions, MMU, DEC, POW, `icbi`, string
  instructions, SR switches in real mode, one VSID in two SRs, the jump cache across a segment alias. Each mode
  (interpreter, JIT, lock-step) must reproduce a stored 4 KB journal byte for byte.
- **Range-gated lock-step** (`PT_CHECK=lo-hi`): comparison starts when the pc first enters a range. Cheap way to
  localise a fault like round 15's x5 (`jit_j5.md` §36) without paying lock-step for the whole boot.
- **Proof the comparator works** (`tests/jit-check-state.c`): a test that corrupts MSR, VSCR or a VR and asserts
  lock-step reports it.

### 5. Floating point (application speed, not boot)

Epicycle keeps FPRs in NEON registers within a block (`PT_FPR_CACHE`), computes FPSCR lazily (`PT_FP_LAZY`), hoists FP
setup out of blocks (`PT_FP_HOIST`) and has guarded native paths for directed rounding. MacG3 reserves `d8`–`d15`
(`jit_abi.md`) but has no FPR cache. FP is a small share of the boots, so this would show in Speedometer's Math score
and in applications rather than in Finder times.

### 6. Guest integration

- **A private instruction channel** (`PTA_INSN`, `include/pt_agent.h`): guest code calls the host directly, and the
  host checks every guest buffer page by page. Ptolemy Tools Classic uses it in Mac OS 9 for the clipboard, files both
  ways and an orderly shut down. On MiSTer, file transfer between the guest and the SD card would be the useful part;
  shut down already works through Cuda.
- **Mac OS 9 idle detection** (`ppc_idle_task_sc` in `interp.c`): the nanokernel's idle task is recognised by its
  instruction pattern around one `sc`, and the host naps until an interrupt. On MiSTer this would only cut core #1's
  power and heat, not boot time.

## Not applicable

- Hypervisor.framework, Metal, the Radeon and Voodoo models, two CPUs, AltiVec in NEON (the 750 has no AltiVec).
- The 64-bit CR field representation: it needs 64-bit host registers.
- Already in MacG3: physical-page block keys, cmp+bc fusion, the jump cache with `tlbie` generations (MacG3's IB hash
  generations and jit/0199), keeping a block whose PPC bytes are unchanged on `icbi` (jit/0165), timebase reads inline
  (jit/0163), SR+BAT address-space contexts (jit/0192).

## Sources

- `epicycle/README.md`: design notes, test list, environment switches.
- `epicycle/hvf.c`: SR slots, `map_page`, `dfault`, `tlbie` handling, VA invalidation queue.
- `epicycle/jit.c`: `bat_tied_ok`, `flush_all`, `icbi` (case 982), `interp_batch`, `fast_paths`.
- `epicycle/interp.c`: `ppc_idle_task_sc`, `ppc_irq`.
- `docs/architecture.md`: firmware, display NDRV, Ptolemy Tools.
- `tests/epicycle/lab.py`, `tests/epicycle/sys*.S`, `tests/jit-check-state.c`.

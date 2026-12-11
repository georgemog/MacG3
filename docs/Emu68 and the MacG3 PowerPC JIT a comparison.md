# Emu68 and the MacG3 PowerPC JIT: a comparison

Dec 11, 2026 · @Nigel Shearman

Emu68-A964 and the MacG3 PowerPC JIT both translate guest code to ARMv7 on core #1 of the DE10-Nano, but they make opposite bets. Emu68 maps Amiga memory 1:1 onto the A9's MMU, builds long traces with inlined calls, closed loops and lazy flags, and detects changed code by checksum. The MacG3 JIT emulates the full PowerPC MMU in a soft-TLB, translates by physical page, links blocks directly, tracks self-modifying code per word and snoops disk DMA, and keeps the PearPC interpreter as fallback and lock-step reference. The guest operating systems explain most of the split: AmigaOS needs no MMU, while Mac OS and OS X depend on one.

## Background: same board, same core, different guests

Both JITs run bare metal on core #1 of the DE10-Nano's Cortex-A9 pair, while MiSTer Linux and its Main program run on core #0 and the guest machine's chipset lives in the FPGA. Both reach that chipset through an AXI bridge (the "seam") and share a few memory pages with the Main for disks, settings and status.

|  | Emu68-A964 (BigMig) | MacG3 `cpu_jitc_armv7` |
| --- | --- | --- |
| Guest CPU | Motorola 68k (68040 and 68060 personalities), 68882 FPU | PowerPC 750 (G3), FPU, AltiVec subset |
| Guest machine | Amiga (Minimig chipset in FPGA) | Beige G3 Power Macintosh (Heathrow chipset in FPGA) |
| Guest OS | AmigaOS 3.x | Mac OS 8.6, 9.2.2, Mac OS X 10.1 |
| Origin | Fork of Michal Schulz's Emu68 at upstream `b100dbd`, AArch64 translator retargeted to ARMv7 | Fork of PearPC (pinned `2e27a1f`), new ARMv7 back-end written as patch series `jit/0100`–`0252` |
| Host byte order | BE8 only | BE8 (product) or little-endian with `REV` |
| Other targets | AArch64 (DE25-Nano, Raspberry Pi) in `a64/` | Linux process on core #0, for development and lock-step only (2.1–2.3× slower) |

The hardware is identical, so every difference below comes from the guest architecture, the guest operating system, or the history of each code base.

## How Emu68 works

Emu68 translates 68k code into long, multi-path units, runs guest addresses 1:1 on the A9's own MMU, and checks for changed code with CRC32 checksums instead of tracking stores. Emu68-A964 keeps upstream Emu68's translator, instruction handlers and register allocator, and adds an ARMv7 back-end plus a set of JIT extensions. The repository publishes no MIPS or benchmark figures.

### The A64-to-A32 shim

Upstream Emu68's 68k handlers are written against an AArch64 encoder interface. Emu68-A964 does not rewrite them. Instead `superinc/A64.h`, first on the include path, maps each A64 encoder name to A32:

- `shims/`: one-word equivalents (ALU, load/store, branches, FP).
- `emit/`: multi-word sequences where A32 has no single instruction, for example `csel` becomes two conditional `mov`s, plus `cbz`/`tbz` and 64-bit bitfield and pair ops.
- Immediates A32 cannot encode fall back to `movw`/`movt`; an unsupported case emits `UDF` so it fails loudly.

The same handler source therefore drives both the AArch64 translator (DE25-Nano, in `a64/`) and the ARMv7 one.

### Translate-only: no interpreter

Emu68 translates every 68k instruction before it runs; it has no interpreter to fall back on. Four rules cover what an interpreter would otherwise handle:

- **Every opcode has an emitter.** Each opcode-group table entry names a function that writes ARM code for it (for example `MOVEC` at `M68k_LINE4.c:3626`).
- **Hard instructions exit to C.** `MOVEC`, `RTE`, `STOP`, `MOVE to SR` and `CACR` writes emit code that sets a request word or a special PC and leaves the unit; the dispatcher runs a C routine written for that one case. FPU transcendentals call the C math library.
- **Unknown or unimplemented opcodes raise guest exceptions.** The emitter writes code that takes the 68k illegal-instruction, Line-A or Line-F vector (`M68k_LINEF.c:4345`, `M68k_Translator.c:163`), and the guest OS handles it.
- **Single-stepping uses one-instruction units.** In guest trace mode units are one instruction deep and not cached.

The cost is in verification rather than speed: with no second implementation, Emu68 cannot run lock-step and relies on guest benchmarks, verify modes and real software. The MacG3 JIT can instead send any single instruction to the PearPC interpreter, which makes bring-up of new instructions, FPU result checking and lock-step testing possible.

### Translation unit: a trace with inlined calls

- A unit starts at one 68k PC and follows `BRA` and `BSR` inline when the target is within 8191 bytes and in an inlining-allowed region (Zorro III RAM at $01000000 and up, or Kickstart ROM). Chip RAM and Zorro II fast RAM never inline.
- `BSR` pushes onto a **translate-time return stack** (32 deep). The matching `RTS` emits a compare of the real return address against the predicted one, with an exit if they differ. Calls and returns are thus flattened into straight-line code.
- Translation stops at an indirect `JMP`/`JSR (An)`, an `RTS` with an empty return stack, `RTE`, traps, 256 instructions (OSD-selectable down to 1), or when the ARM buffer is nearly full.
- **Conditional exits stay in the unit** (`jit_r10c.c`): up to 16 conditional branches are kept as labels with a register-allocator snapshot. When the main path reaches an exit's target, the exit is joined to it. Otherwise up to 6 continuations of up to 64 instructions are translated after the main path; the rest become out-of-line exits.
- **Loops close inside the unit**: a backward branch to the unit start becomes an internal back edge. The body is unrolled up to 8 times, capped at 512 bytes of ARM code. A loop budget (256 back edges) forces an exit so interrupts are still polled.

### Code cache and dispatch

- Units are allocated from a 64 MB TLSF pool at 0x3A000000, kept in two locked ways of the PL310 L2 cache.
- Lookup is a 65,536-bucket hash on the 68k PC, `(pc ^ pc>>16) & 0xffff`, with linked lists. A hit lower in the list is promoted to the bucket head.
- On allocation failure the 8 least-recently-used units are freed. A mode or lever change flushes the whole cache.
- **Units are not linked directly.** Each unit is a called function that stores the next PC and returns. A hand-written dispatcher (`fast_dispatch_run`, about 20 instructions) calls the unit, checks request words, decrements the interrupt countdown, hashes the PC and calls the next unit.
- `JMP (An)` / `JSR (An)` get up to 8 "islands" per unit: a slot holding {target unit, generation}. A global generation counter, bumped whenever any unit is freed, validates the slot; a hit branches straight to the target.

### Registers and condition codes

- **Dynamic allocation**: an LRU allocator maps the 16 68k registers onto ARM `r0`–`r8` on demand within a unit. Dirty registers are stored at each exit. The prologue's push mask is patched afterwards to save only the callee-saved registers used.
- Fixed: `r9` emit scratch, `r10` the cached SR, `r11` the context pointer, `r12` the PC.
- FPU: FP0–FP7 pinned to `d8`–`d15`; OMMX vector registers in `d16`–`d31`.
- **Lazy CCR**: the CCR update words stay pending and are emitted only where something can observe them (Bcc, Scc, labels, unit end), and dropped if the next producer overwrites the bits. A Bcc straight after a simple producer tests the live ARM flags.
- Lazy FPSR: 68882 condition codes are computed only where read; `FBF`/`FNOP` emit nothing.

### Memory: guest address = host address

- **No soft-TLB.** The A9 MMU maps the Amiga address space in 1 MB sections, so a guest load is one host load. Fast RAM at $200000 maps to DDR 0x28800000, Zorro III RAM at $40000000 to 0x2A000000, ROM read-only and cached.
- The host runs BE8, so no byte swap is needed.
- **Chipset registers trap**: their sections fault, and the data-abort handler decodes the faulting `LDR`/`STR` and forwards it over the AXI seam. For constant addresses in fixed banks the JIT emits a direct call instead, skipping the abort.
- Chip RAM is mapped read-only as Device memory onto the seam window: reads are direct loads, writes fault and go through the seam.
- Guest MMU (68040/060), off by default: guest page tables are shadowed into real A9 page tables with an ASID per space. One record per 68k instruction, stored after the unit, makes faults precise.

### Self-modifying code: checksums and cache instructions

- Each unit stores a CRC32 of its source. Units in chip RAM are verified on every dispatch; fast RAM units only until the guest shows it issues cache-clear instructions; ROM units never.
- `CINV`/`CPUSH` free the overlapping units, or in the default SOFT mode mark them for a full CRC check on next use. Above a threshold the whole cache is invalidated.
- No page protection and no DMA snoop are used.

### Interrupts and FPU

- An interrupt countdown is decremented per dispatched unit and per chained jump (default every 32 units). At zero, C reads the IPL from the FPGA and runs board ticks.
- The 68882 is emulated in double precision on VFP, with transcendentals from a C math library.

### Verification and tuning

- No unit-test or differential harness is in the repository. What exists: guest benchmarks in `examples/` (Dhrystone, Linpack, SysInfo), runtime counters, verify modes and unit dumps.
- Many levers are live from the MiSTer OSD: cache mode, unit depth, interrupt poll interval, CCR scan depth, inline range, loop unroll count, blitter pacing. Most changes flush every unit.

## How the MacG3 PowerPC JIT works

`cpu_jitc_armv7` translates PPC 750 code page by page into A32, behind a full software MMU, with the PearPC interpreter as reference and per-instruction fallback. It is PearPC's `cpu_jitc_aarch64` structure retargeted to ARMv7 by patch series `jit/0100`–`0252`. It reaches about 105 MIPS on `test_bench` (interpreter: 7.5) and boots Mac OS 9.2.2 to the Finder in about 88 s.

### Translation unit: runs inside a physical page

- The cache is keyed by **physical 4 KB page**. Each page has a `ClientPage` with 1024 entry points, one native address per guest word.
- A translation **run** starts at the entry word and decodes straight on. A conditional branch ends the basic block but not the run: it records an entry at pc+4 and keeps going, so one run is a superblock of fall-through paths.
- An unconditional `b`, `bl` or `blr` ends the run, and so does the page end. A run never exceeds 1024 instructions and never crosses a page.
- Up to 255 runs per page are tracked, so that self-modifying code can drop one run instead of the page.
- Taken branches inside the page are patchable `B` instructions, linked on first execution. Taken exits of conditional branches are emitted out of line as cold stubs.

### Code cache

- 32 MB, fixed at 0x38000000 on bare metal so that one A32 `B` (±32 MB) reaches anywhere.
- Sliced into 4 KB fragments; a page's code is a chain of fragments. At most 2048 client pages, kept in an LRU list.
- Lookup: guest EA → per-context code ITLB → PA → `clientPages[pa>>12]` → `entrypoints[ofs>>2]`.
- Eviction drops LRU pages until 2 MB is free. There is no full flush.
- Density is about 24 ARM words (97 bytes) per PPC instruction.

### Chaining and indirect branches

- Same-page branches: patched `B` links, recorded so a partial drop can undo them.
- Exits to another page: a 38-word dispatch stub with an in-site link cache {EA, IB tag, code}, validated by tags so no unlink bookkeeping is needed.
- `blr`, `bctr`, `isync` and `rfi`: an inline probe of a two-way indirect-branch (IB) hash, 16384 entries per address-space context. A hit costs about 3 instructions; `blr` hits 98–99 %. There is no return-address stack.
- A link budget in `r8` counts down; every 4096 guest instructions control returns to the C dispatcher, which polls timers and interrupts. The dispatcher takes 6–9.5 % of core #1.

### Registers and condition codes

- Pinned: `r10` = current soft-TLB base, `r11` = `&gCPU`, `r8` = segment entry plus link budget.
- A static cross-block map keeps XER in `r4`, CR in `r9`, and guest `r29`, `r24`, `r4` in `r5`–`r7` (the registers Mac OS's 68k emulator uses most). This gained about 6.7 % on boot time.
- The earlier block-local LRU GPR cache was measured as a net loss and is compiled out. Most templates load and store `[r11,#ofs]` per instruction. There is no FPR cache.
- CR fields are written after each compare or Rc=1 op (2 words in place). A `bc` straight after the compare branches on the host NZCV flags. CR is not fully lazy; XER\[CA\] lives in memory, not in the host carry flag.

### Memory: soft-TLB and a full PPC MMU

- Every guest load and store goes through a 1024-entry direct-mapped soft-TLB `{tag_r, tag_w, addend, tag_x}`. The fast path is `ubfx; add; ldr; teq; bne`, then host address = EA + addend.
- 16 **address-space contexts**, keyed by the 16 segment registers plus the 8 IBAT and 8 DBAT pairs. Each has its own soft-TLBs (PR=0/1), IB hash and ITLB, so Mac OS X process switches do not flush everything.
- `tlbie` drops only its congruence class, and only the slots filled since that class was last cleared.
- Slow path: an out-of-line stub walks the BATs and hashed page table without raising an exception, fills the TLB, or routes the access to MMIO. If that fails, the interpreter op runs and raises the DSI.
- MMIO pages are never in the TLB; a 256-entry I/O cache routes them to the bus. Guest RAM is big-endian: BE8 builds load directly, LE builds add `REV`.

### Self-modifying code and DMA

- One bit per translated word (`xlated`) plus a copy of each original word. A store or `icbi` drops only the runs whose words **actually changed**.
- A per-32-byte-line map lets a store to a code page that misses every translated word complete in assembly.
- Disk DMA writes RAM behind the CPU. The firmware snoops DBDMA RUN/WAKE writes, walks the descriptor program and invalidates the target buffers before the engine fills them.
- Pages that have taken an SMC hit are **interpreted first**: a new entry point runs in the interpreter for its first 32 arrivals before it is translated.

### FPU, AltiVec, exceptions

- FPU: VFPv3 inline in "exact" mode. An inline result is kept only when it matches an IEEE oracle; otherwise the interpreter redoes the op.
- AltiVec: the integer subset in NEON on BE hosts; float vector ops are interpreted (NEON flushes denormals).
- Fallback granularity is one instruction (a 14-word helper call). The JIT executes 98.8–99.93 % of guest instructions natively.
- Exceptions are precise: each helper call is followed by a data word giving the page offset of the faulting instruction. The retired count is recovered from the link budget.
- Timebase: A9 global timer / 12 = 16.667 MHz, or retired instructions / 10 for deterministic runs.

### Verification

- **Lock-step build**: every block is replayed in the interpreter and the full CPU state compared. Gate: 100 M instructions clean on 9.2.2 and 8.6 boots.
- A 60-ELF differential set compared three ways, an encoder golden test of 364 cases against GNU `as`, and 60,000 IEEE FPU vectors.
- A 2 kHz host-PC sampler and per-path counters drive the tuning rounds; changes are accepted only on ABBA-timed boots.

## Side-by-side differences

The two JITs agree on the basics (BE8 host, VFP inline, superblocks, inline hash probes for indirect jumps) and part ways on memory, code invalidation and how units connect.

| Aspect | Emu68-A964 | MacG3 PPC JIT |
| --- | --- | --- |
| Translation unit | Trace: inlines `BRA`/`BSR`, flattens calls with a translate-time return stack, up to 256 insns | Run inside one 4 KB physical page, falls through not-taken branches, up to 1024 insns |
| Conditional branches | Up to 16 exits joined to later code or translated as continuations | Taken path is an out-of-line cold stub, patched to the target when translated |
| Loops | Closed and unrolled (up to 8×, 512 B) inside the unit | Patched `B` within the page; no unrolling |
| Cache key and lookup | 68k PC (virtual), 65,536-bucket hash with move-to-front | Physical page, then word index in a per-page entry table |
| Code cache | 64 MB TLSF pool, L2-locked; frees 8 LRU units | 32 MB, 4 KB fragments, 2048 pages LRU; frees until 2 MB free |
| Static chaining | None: every unit returns to an asm dispatcher | Patched `B` links within a page; in-site link cache across pages |
| Indirect branches | Per-site islands validated by a global generation counter | Per-context two-way IB hash, inline probe, 98–99 % hits on `blr` |
| Returns | Predicted at translate time (inlined `BSR`/`RTS`) | IB hash only; no return stack |
| Register allocation | Dynamic LRU over `r0`–`r8`, per unit | Static map: CR, XER and 3 hot GPRs pinned across all code; rest in memory |
| FP registers | FP0–FP7 pinned to `d8`–`d15` | No FPR cache |
| Flags | Lazy CCR and lazy FPSR, Bcc on live ARM flags | CR field written eagerly; compare+branch fused on NZCV |
| Guest memory | 1:1 on the A9 MMU, no translation cost | Soft-TLB on every access, 16 address-space contexts |
| Guest MMU | Optional: shadowed into real A9 page tables | Always: BATs, segments, hashed page table in software |
| Device registers | Data abort on trapped sections, or direct call for constant addresses | Never in the TLB; slow path via 256-entry I/O cache |
| Self-modifying code | CRC32 verify on dispatch, `CINV`/`CPUSH` mark units | Per-word translated bits plus original-word copy; drop only changed runs |
| DMA into code | Not handled | Firmware snoops DBDMA descriptors and invalidates first |
| New code on hot pages | Translated at once | Interpreted for first 32 arrivals on SMC-hit pages |
| Interrupt polling | Countdown per unit dispatch (every 32 units) | Link budget, back to C every 4096 guest insns |
| Precise faults | Per-instruction records after the unit (MMU on) | Page offset word after each helper call |
| FPU accuracy | Double precision, C libm | Inline VFP checked against an IEEE oracle; interpreter on mismatch |
| Fallback | None to an interpreter | Per-instruction call into the PearPC interpreter |
| Verification | Verify modes, guest benchmarks | Lock-step vs interpreter, 60-ELF diff set, encoder golden test |
| Published speed | None in the repository | 105 MIPS `test_bench`; 9.2.2 Finder ≈ 88 s, 8.6 ≈ 43 s |

## Why they differ

Most differences follow from one fact: AmigaOS runs with a flat, mostly physical address space, while Mac OS and Mac OS X depend on the PowerPC MMU. Emu68 can hand guest memory to the A9's MMU; the PPC JIT has to emulate translation on every access.

- **Address translation.** AmigaOS 3.x never turns on an MMU, so Emu68 maps the Amiga map once in 1 MB sections and a guest load is one host load. Mac OS 8.6/9 run with BATs, segment registers and a hashed page table, and OS X switches address spaces per process. The PPC JIT therefore carries a soft-TLB probe (about 5 instructions) on every load and store, and keys code by physical page so that aliases share translations.
- **How code changes.** Amiga software flushes caches with `CINV`/`CPUSH` only on 68040/060-aware code, and chip-RAM code is modified freely, hence Emu68's checksums. Mac OS mixes code and data on the same page (Open Firmware's Forth keeps a variable's data right after its code) and loads code by DMA from disk. The PPC JIT tracks stores per word and snoops DMA instead; a checksum on every dispatch would likely cost more at that rate of writes (an inference, not measured).
- **Call and return shape.** 68k code calls through `BSR`/`JSR` with near targets, which suits inlining. PPC code returns through `blr` and calls across libraries through glue (`bctr`), which suits a hash with a high hit rate.
- **Register pressure.** The 68k has 16 registers, all of which can fit in ARM's free pool within a unit. The PPC has 32 GPRs, 32 FPRs, CR and XER, more than A32 can hold; the PPC JIT's measurements showed a per-block cache costing more in write-backs than it saved, so only the hottest registers are pinned.
- **Origins.** Emu68 is a mature translator written for AArch64 and carried to A32 through a shim, so its design favours long units and dynamic allocation. The PPC JIT was grown from PearPC's interpreter in measured steps, with the interpreter kept as fallback and as a lock-step reference.

## Ideas each could borrow

The strongest candidates for the PPC JIT are Emu68's flag laziness and in-unit loops; the strongest for Emu68 is the PPC JIT's verification harness. None of these has been tried or measured here.

### From Emu68 into the MacG3 PPC JIT

| Idea | Emu68 mechanism | Fit for the PPC JIT |
| --- | --- | --- |
| Fully lazy CR | CCR words pending until observed, dropped if overwritten | Listed as "not done" in `jit_j5.md` §22; CR writes run after every compare and Rc=1 op |
| Loops closed in the unit | Back edge to unit start, unrolled up to 8× within 512 B | Page-local `B` links already exist; unrolling and keeping registers across the back edge would be new |
| Inlined calls with return prediction | `BSR` inlined, `RTS` checked against a translate-time stack | Avoids the reason a return stack was rejected (the return point is untranslated at `bl`), since the caller's continuation is in the same unit; limited by the one-page unit |
| FPR pinning | FP0–FP7 in `d8`–`d15` | `jit_abi.md` reserves `d8`–`d15` but no FPR cache exists; the GPR-cache result suggests measuring first |
| L2-locked code cache | JIT pool in two locked PL310 ways | Code cache at 0x38000000 is ordinary cached memory |
| Patched push mask | Prologue saves only callee-saved registers used | Small; the PPC JIT has no per-unit prologue |

### From the MacG3 PPC JIT into Emu68

| Idea | PPC JIT mechanism | Fit for Emu68 |
| --- | --- | --- |
| Lock-step and differential testing | Every block replayed in the interpreter; 60-ELF diff set | Emu68 has no interpreter, so it would need a reference model such as Musashi |
| Per-word code tracking | Translated-word bits plus original words; drop only changed runs | Could replace per-dispatch CRC on chip RAM, which is verified on every dispatch |
| DMA invalidation | Snoop DBDMA descriptors before the engine writes | Amiga disk and blitter DMA write chip RAM; currently covered by the always-on chip-RAM CRC |
| Direct links | Patched `B` and in-site link caches | Every Emu68 unit returns to the dispatcher (about 20 instructions per unit) |
| Interpreter fallback | Rare or awkward ops run one instruction in C | Emu68 translates everything; a fallback would ease new-opcode bring-up |

## Sources

- [Emu68-A964](https://github.com/raparici/Emu68-A964), release 0.9.377.2 (commit `44c058c`, 1 Dec 2026): `README.md`, `src/M68k_Translator.c`, `src/jit_r10c.c`, `src/jit_r10a1.c`, `src/jit_b162.c`, `src/jit_b166.c`, `src/jit_levers.c`, `src/armhf/RegisterAllocator.c`, `src/armhf/guest_mmu.c`, `src/de10nano/start_de10nano.c`, `src/pistorm/chipset_backend_axi.c`, `superinc/`, `shims/`, `emit/`, `include/config.h`.
- [Emu68](https://github.com/michalsc/Emu68), Michal Schulz's upstream translator.
- MacG3 repository, `main` at `aa97476`: `sw/g3cpu/patches/jit/` (`jit/0100`–`0252`), `cpu_jitc_armv7/jitc.h`, `jitc.cc`, `jitc_mmu.S`, `jitc_map.h`, `ppc_cpu.cc`, `jitc_lockstep.cc`; `sw/g3cpu/platform/baremetal/`; `docs/jit_abi.md`, `docs/jit_j0.md`–`jit_j3.md`, `docs/jit_j5.md`, `docs/jit_real_core.md`.

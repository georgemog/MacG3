# Plan: JIT speed work from the Ptolemy comparison (2026-12-13)

Source: `docs/ptolemy_comparison.md` (ideas 1–6) and `docs/jit_speed_options.md` items 9–12. This plan orders that
work into rounds, says what each round must measure before it builds anything, and when to stop.

**Where we start.**
- Kit firmware x1: jitrom `6586c653`, series up to jit/0262.
- Baselines: 9.2.2 Finder ≈87.3 s, 8.6 ≈42.0 s (`jit_j5.md` §35–36).
- Round 15 closed tracing: longer translation units cost more translation than they saved.
- What is left of the soft-TLB is the largest unaddressed cost: inline loads and stores are 9–12 % of core #1 (§29), and
  the C load/store bucket is 5.8 %.
- KWhetstones lost 5–8 % from round 13 to x1, cause not found (§36).

**Rules for every round.**
- Use the `jit-speed-round` skill and the gates and measurement rules of `docs/jit_speed_redesign_prompt.md`. The six
  correctness gates are: check_series; diffi/diffi2 60/60 plus SMC; the product boots; the FPU oracle; lock-step 100 M on
  9.2.2 and 8.6; OS X K x x K.
- Paired chains K x x K x K K x on FINDER2. A gain counts only if the ranges don't overlap and it is ≥0.5 % on 9.2.2 or
  ≥1 % on 8.6.
- New patches are numbered from jit/0269. Rejected ones go to `patches/jit-pending/`.
- Board jobs run under `flock /media/fat/macg3/board.lock`. No large dumps to /media/fat. Boards go back to the kit at
  the end of each round, with md5s checked.
- Merge, install and push only with the user's OK.

---

## Round 16: cheap items and test tools (Ptolemy ideas 2, 3, 4 and item 11)

**Done 2026-12-13 (`jit_j5.md` §37):** 16.1–16.3 not built (bounds ≤0.4 % / ≤0.13 % / 0 context misses saved);
range-gated lock-step, comparator self-test and journal tests kept (jit/0270, `tests/gen_journal_elf.py`).
**Follow-up 2026-12-14 (§39):** 16.1 and 16.2 built as jit/0274 / jit/0275 (switch cfg 0xC0), all gates pass, timing
flat on 9.2.2, 8.6 and OS X; kept in the series, not installed. 16.3 n/a. Re-measure in rounds 17 and 18.

Each item measures first, and is built only if its count says it can pass the gain bar.

### 16.0 Measurement build (no product change)

A prof build with counters for:
- **`icbi`** (item 10): the total; those on the same page as the previous `icbi`; those on a physical page with no
  `xlated` bit; and the cycles per `jitcIcbiEA` call. Measured on 9.2.2, 8.6 and OS X 10.1. §15 has 6.1 M `icbi` on
  10.1, and §24 has 1.5 M fallbacks on 8.6.
- **Interpreter call-out runs** (item 12): a histogram of consecutive interpreter call-outs per block exit, by opcode
  class, and how many of them are supervisor or firmware code.
- **DBAT churn** (item 11): DBAT0–3 writes per second on 10.1, the size of each BAT, and how many cause an unseen-context
  switch under jit/0192's key (16 SRs + 16 BAT words).
- **For round 18's go/no-go:** guest loads and stores per second, soft-TLB fills and conflict misses, exits to C per
  second, stores into code pages, and the EA distribution by segment per OS (`arm_mmu_design.md` §6 step 1, minus
  the abort timing).

Output: a table in a new `jit_j5.md` §37, with an estimated gain per item.

### 16.1 `icbi` inline (item 10)

Build it only if 16.0 shows that most `icbi`s are on the previous page or on a page with no code, and that the call
cost × count is ≥0.5 % of a boot.
- The template checks, inline: the same page as last time, then the `xlated` bit of the physical page. In both cases
  it does nothing.
- Otherwise it queues the EA in `gCPU`, and translated code exits only at `isync` with a non-empty queue. A full queue
  exits at once.
- **Risk:** this changes when code changes are seen. A store, `icbi`, `isync` sequence must still see the new code at
  the `isync`. Add a case for it to the SMC ELF set.

### 16.2 Interpreter runs (item 12)

Build it only if the histogram shows runs of 2 or more call-outs make up ≥0.5 % of a boot.
- After a call-out, stay in the interpreter until more than 8 translatable instructions come in a row, at most 256.
- Reuse jit/0256's op-specialised interpret-first loop rather than writing a new one.

### 16.3 Small DBATs out of the context key (item 11)

OS X only, and only if 16.0 shows that 10.1 moves small DBATs often enough to cause context switches.
- BATs of 512 KB or less come out of jit/0192's context key and are handled page by page in the soft-TLB fill.
- **Gate:** the OS X K x x K check, plus a full lock-step run on OS X.

### 16.4 Test tools (Ptolemy idea 4). Keep these whatever the speed results

1. **Range-gated lock-step:** `MACG3_LS_RANGE=lo-hi` starts comparing when the pc first enters the range. Builds on
   jit/0262. Prove it by finding round 15's x5 fault quickly.
2. **Proof the comparator works:** a test that corrupts MSR, CR, XER, an FPR and a GPR in turn and asserts that
   lock-step reports each one.
3. **Bare-metal journal tests**, after Ptolemy's `sys1–9.S` but written for MacG3: exceptions, MMU on/off, DEC, `icbi`
   and `isync`, SR switches, one VSID in two SRs, and BAT changes. Each run writes a 4 KB journal that must match a
   stored one in interpreter, JIT and lock-step modes. These become a new correctness gate before round 18.
4. **Optional:** a Unicorn random-program lab (750 model, Book I corrections, ddmin shrinking). Do it only if 3 is in
   place and time allows. It is the only check that would catch a bug in PearPC's own interpreter.

**Round 16 is done when:** §37 has the measurements and each item is accepted, rejected or not built (with why). The
test tools are in the series or `tests/`, and the boards are back on the kit.

---

## Round 17: floating point (Ptolemy idea 5, and the KWhetstones loss)

Application speed, not boot time. The gain bar uses Speedometer (KWhetstones, FPU, Math) instead of FINDER2, with
paired K x x K per board, plus a FINDER2 check that boots don't get slower.

1. **Find the x1 KWhetstones loss first:** a prof-build Speedometer session (`session15.sh` with `jitromprof`; §36
   step 1). Compare i7 (round 13 kit) with x1 by opcode class and exit reason. If one cause shows up, fix that first.
2. **FPR cache:** keep guest FPRs in the reserved `d8`–`d15` within a block (`jit_abi.md`). Write them back at block
   exit, at call-outs, and on exceptions. Gate: the FPU oracle 60000/0, plus a lock-step check on an FP-heavy ELF.
3. **Lazy FPSCR:** compute FX, FEX, VX and FPRF only when a later instruction or exception reads them. This is the
   largest FP saving in Ptolemy.
4. **FP setup hoisting:** do the FPSCR → VFP rounding mode set-up once per block, not once per instruction.
5. **Directed-rounding fast paths:** only if the profile shows non-default rounding modes in use (unlikely in
   Speedometer).

**Round 17 is done when:** the KWhetstones cause is found, or written up as not found, and each of 2–4 is accepted or
rejected on Speedometer.

**Round 17 status (2026-12-14, `jit_j5.md` §38):** the profile pointed somewhere else than items 2–4. Speedometer's
FP tests spent ~45 % of their time in `lfs`/`stfs` C helpers (software unpack/pack) and the rest in integer code,
string loads and interpreter slow paths; the in-line FP op sequences were ≤1.3 % of them. jit/0280 (`lfs`/`stfs`
in-line) gives FPU average +49–51 % and KWhetstones +5–10 %, boots flat; jit/0282–0284 (±0 results in-line, `lsw` word
copies) add FPU average +4.3 % and Dhrystones +3 %. Candidate f6 = jit/0280–0284: FPU average +55–57 % over the kit,
all gates, OS X within range. Items 2–4 measured and **not built** (bound
≤1.3 % of the FP tests even though the microbenchmark makes one op 2.7× cheaper); item 5 not needed. The x1
KWhetstones loss is **not found** (prof profiles equal, product traces-off runs inside the ~11 % run-to-run noise of
9.2.2's Mix KWhetstones).

**Also (from §39):** re-time jit/0274 (`icbi` inline) and jit/0275 (call-out runs) on top of round 17's kit (f6 `895b2ae2`, now installed): one
paired `K x x K` FINDER2 chain per OS with cfg 0xC0=0 (both on) vs 0xC0=3 (both off).

---

## Round 18 onwards: shadow page tables on the A9 MMU (Ptolemy idea 1, item 9)

This is the biggest item: estimated 5–10 % on 9.2.2 and 8.6, less on OS X. Follow `arm_mmu_design.md` §6, with
Ptolemy's lessons built in from the start rather than found again.

**Go/no-go before any code.** `arm_mmu_design.md` §6 step 1:
- measure the A9 data-abort round trip on the board (with L1 and L2 warm);
- combine it with round 16.0's counts.

Go ahead only if (inline ld/st share × template saving) − (fills × abort cost) − (exits × switch cost) ≥ 3 %. If not,
write it up and stop: shadow tables stay on the list but are not worth doing.

**Round 18 step 1 status (2026-12-15, `jit_j5.md` §40):** timed on the board (selftest test 5): data abort round
trip 87.5 ns, fault + fill + retry ~120–140 ns over a walk, TTBR0 switch pair 52.5 ns (117.5 ns with an ASID change).
Net for Phase A (loads only) +3.2 to +5.2 % on 9.2.2 and 8.6 **only if** helpers and slow paths run without a table
switch; with switching helpers it is about −2 to +3 %. Narrow GO: 18.1, then 18.2 to measure the per-load saving
before going further.

If it's a go, in the design's steps:

| Step | Work | Ptolemy lessons that apply |
|---|---|---|
| 18.1 | Host window (one reserved guest segment) + second TTBR switched at every JIT entry and exit. No guest change. Gate: flat | Not applicable: Ptolemy has 64-bit room |
| 18.2 | Real-mode shadow (DR = 0): static EA = PA for RAM and ROM; I/O faults. Loads only | — |
| 18.3 | Translated shadows (DR = 1), loads only (Phase A): abort-fill handler, R/C bits, invalidation, precise DSI, segment guard | **SR slots:** up to 8 SR configurations with their own roots and ASIDs, brought back by a TTBR0 write. **`tlbie` filter:** a bitmap per segment of pages any table holds, so a miss does no TLB work. **Invalidate by VA** (`TLBIMVA`) in each ASID holding the set, with fresh ASIDs only on queue overflow. **Generation-based flush:** never `memset` the tables on a flush; clear a set only when it is reused. **C bit via write permission:** map read-only unless the access may set C (AP[2]). **Protection DSI drops the page's entries** at once. **Precise DSI:** decode the faulting host instruction for the guest EA, check page crossings, and rebuild PPC state from the host PC (needs a host PC → guest state table) |
| 18.4 | A/B and a shadow lock-step mode (filled pages must match the soft-TLB walk); all gates on 9.2.2, 8.6 and OS X; **re-time jit/0274 and jit/0275 (cfg 0xC0=0 vs 3) on the shadow build**, since their share of a boot grows once loads and stores are cheaper (§39). Note jit/0274's inline check reads the soft-TLB (`tag_r`/`tag_w`/addend) and must follow the shadow path if the soft-TLB stops being filled | The round 16.4 journal tests should pass in shadow mode too |
| 18.5 | Phase B (stores through the shadow) only if 18.0's code-page store counts allow it | — |
| 18.6 | Register allocator using the freed `r10` (`jit_speed_options.md` item 3) | — |

Each step is a round of its own with the full gates. The soft-TLB stays as the default until 18.4 passes. A firmware
config word picks shadow or soft-TLB at translate time (`arm_mmu_design.md` §3.8), so A/B testing and a fallback are
always one flag away.

---

## OS X follow-ups (added 2026-12-13)

Round 16's counts show the Ptolemy items do little for OS X. The OS X list is in `jit_speed_options.md` "OS X items":
- **Item 13, `mtmsr`/`mtsr` inline:** the best OS X-only candidate. Measure the split by case first; a round of its own
  after round 17, or folded into round 18 if the shadow-table work changes how `mtsr` is handled.
- **Round 18 go/no-go must count OS X SR sets and switches per second** (boot and an app launch), because the SR-slot
  design decides whether shadow tables help OS X.
- OS X gains should also be measured on an app-launch workload, not just the boot.

## Not planned

- **Guest integration** (Ptolemy idea 6). A private instruction channel for file transfer between the guest and the
  SD card is useful, but it's a feature, not speed; propose it separately if wanted. Idle detection would only save
  power on core #1.
- Everything in `ptolemy_comparison.md` "Not applicable", and what MacG3 already has (physical-page keys, cmp+bc
  fusion, `tlbie` generations, jit/0165, jit/0163, jit/0192 contexts).

## Order and rough size

| Round | Expected gain | Size | Boards |
|---|---|---|---|
| 16 | ≤1 % each on 9.2.2 and 8.6, more on OS X if `icbi` and DBAT counts are high; the test tools are lasting value | 1 session | Both, mostly measurement |
| 17 | Speedometer FP / KWhetstones; boots flat | 1 session | Both |
| 18 go/no-go | Decides on 5–10 % | Part of round 16's data plus 1 abort-timing test | MiSTer2 |
| 18.1–18.6 | 5–10 % on 9.2.2 and 8.6 if a go | 4–6 sessions | Both |

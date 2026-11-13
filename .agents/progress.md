# Phase 2 session progress (sad-curie-c83453)

2026-11-12: Start. Read HANDOFF.md, PLAN.md, phase1.md, sibling notes.

Decision: Verilator 5.050 on macOS. Simple sync bus for sim, not AXI.
Patch 0012 replaces verilator stub; sim/sim_top.h/cpp wraps Vmacg3_top.

RTL order from ROM trace:
1. Grackle config space
2. Heathrow PIC
3. Cuda/VIA
4. AWACS
5. NVRAM, ESCC, DBDMA, stubs

2026-11-13: Phase 2 complete (commit eab68f4). RTL all clean (verilator lint + libVmacg3_top.a build).
Remaining: end-to-end sim run (needs beige.rom on macOS machine), 11/11 test ELF check after phase1b merge.

2026-11-13 (continued): Fixed patch 0018 (corrupt context lines + wrong separator), added nvram_gen.py + nvram_ab_false.bin. Commit e2e7b15. All pending Phase 2 deliverables done except end-to-end sim run (needs beige.rom) and 11/11 test ELF check (needs phase1b merge).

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

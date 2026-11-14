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

2026-11-14: Cuda/VIA startup exchange debug. Root cause: startup_ctr tick-based timer never fired (PearPC only clocks RTL during bus transactions — 300×64=19200 cycles needed but <100 happen). Fix: replaced timer with IER SR-enable write trigger (fires at fff052d0 when BootROM writes IER=0x84). Also removed if(!tip_n) guard from CS_SEND_REQ so TREQ stays asserted through CS_SEND. Result: IER trigger fires, sr=0x01 preloaded, ORB reads return 0xF7 (bit3=0=TREQ asserted) through 3333-iteration delay loop. Post-loop byte transfer not yet verified (bus_trace budget exhausted at 2000; re-running with 6000).

2026-11-14 (continued): First byte (0x01) confirmed transferred end-to-end: IER trigger → CS_SEND_REQ → ORB=0xF7 → delay loop exits → IFR=0x84 (SR irq) → SR=0x01 read → TACK toggle → ptr advances 1→2, loads sr=0x00. Second byte transfer and exchange completion pending (new sim run with head -200 launched).

2026-11-14 (later): Full exchange protocol traced via ROM disassembly. NO RTL bugs found. BootROM startup exchange needs ~36k bus transactions: 2×3333 delay loop + 2×15000-iteration polling timeouts (IFR at fff05394 times out via bdnz fallthrough; ORB at fff05334 also times out via bdnz → b fff053c8 = SUCCESS). Both bytes 0x01 and 0x00 transfer correctly. Second exchange pass skips to fff0531c when TREQ already deasserted. RTL is correct; just need bus_trace=40000+ to see post-exchange boot progress. Sim running in background.

2026-11-14 (sim failure diagnosis): Sim "keeps failing" root cause: 11:29 rebuild produced binary with bus_backend=pearpc_legacy (default) instead of verilator. Binary DOES have verilator backend compiled in — just needs --bus-backend=verilator on command line. Also requires --rom-file=/path/to/beige.rom (MACG3_ROM_BOOT flavour exits without it). beige.rom not found at ~/beige.rom or in MacG3 worktree. Waiting on user for ROM path. Correct invocation: ./src/ppc --headless --bus-backend=verilator --rom-file=<path> --bus-trace=5000 --bus-nvram-file=<nvram_ab_false.bin>.

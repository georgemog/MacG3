/*
 * MacG3 Phase 1b: mailbox between Linux (g3core loader + CLI) and the
 * bare-metal g3cpu firmware on core #1 (docs/phase1b_plan.md section 3).
 *
 * One 64 KB region at G3_MBOX_BASE, mapped uncached on both sides. Every
 * field is a little-endian 32-bit word (a BE8 firmware swaps). Offsets are
 * byte offsets from the mailbox base; use them, not a C struct, so that the
 * kernel, the CLI and both firmware byte orders agree by construction.
 * Polling only, no interrupts.
 */
#ifndef MACG3_BAREMETAL_MAILBOX_H
#define MACG3_BAREMETAL_MAILBOX_H

#define G3MB_MAGIC		0x424D3347u	/* bytes 'G','3','M','B' */
/* firmware image header word 1 (data: byte-swapped when read from a BE8 image) */
#define G3FW_MAGIC		0x57463347u	/* bytes 'G','3','F','W' on LE */
#define G3MB_VERSION		1u

/* header */
#define G3MB_MAGIC_OFF		0x000	/* loader */
#define G3MB_VERSION_OFF	0x004	/* loader */
#define G3MB_STATE		0x008	/* firmware (loader sets BOOTING) */
#define G3MB_HEARTBEAT		0x00C	/* firmware */
#define G3MB_DOORBELL		0x010	/* loader: G3DB_* */
#define G3MB_DOORBELL_SEQ	0x014	/* loader: incremented with every doorbell */
#define G3MB_ACK_SEQ		0x018	/* firmware: = doorbell_seq when handled */
#define G3MB_FW_INFO		0x01C	/* firmware: G3FW_* build flags */

/* results (test ELFs, test_bench) */
#define G3MB_EXIT_CODE		0x020
#define G3MB_INSTR_LO		0x028	/* retired guest instructions, 64-bit */
#define G3MB_INSTR_HI		0x02C
#define G3MB_ELAPSED_LO		0x030	/* global-timer ticks (200 MHz), 64-bit */
#define G3MB_ELAPSED_HI		0x034
#define G3MB_MIPS_X100		0x038	/* MIPS * 100 */

/* config block, written by the loader, read once at boot */
#define G3MB_CFG		0x040
#define G3MB_CFG_FLAVOUR	0x040	/* G3FL_* */
#define G3MB_CFG_BYTE_ORDER	0x044	/* informational: 0 = LE, 1 = BE8 image */
#define G3MB_CFG_TIMEBASE	0x048	/* 0 = icount, 1 = host (global timer) */
#define G3MB_CFG_RAM_BASE	0x04C	/* host PA of guest RAM */
#define G3MB_CFG_RAM_SIZE	0x050
#define G3MB_CFG_ROM_BASE	0x054	/* host PA of the ROM copy */
#define G3MB_CFG_ROM_SIZE	0x058	/* 0 = no ROM */
#define G3MB_CFG_ENTRY_PC	0x05C
#define G3MB_CFG_ENTRY_MSR	0x060
#define G3MB_CFG_ENTRY_SDR1	0x064
#define G3MB_CFG_ENTRY_SP	0x068	/* guest r1 */
#define G3MB_CFG_BUS_BACKEND	0x06C	/* G3BUS_* */
#define G3MB_CFG_PVR		0x070
#define G3MB_CFG_BUS_TRACE	0x074	/* log the first N MMIO accesses */
#define G3MB_CFG_HID1		0x078
#define G3MB_CFG_ENTRY_R3	0x07C	/* guest r3..r5 at entry */
#define G3MB_CFG_ENTRY_R4	0x080
#define G3MB_CFG_ENTRY_R5	0x084
#define G3MB_CFG_TEST		0x088	/* firmware self-test selector (M2), 0 = none */
#define G3MB_CFG_TEST_ARG	0x08C
#define G3MB_CFG_BOOTSTATE	0x090	/* PA of guest start state words, 0 = use ENTRY_* */
#define G3MB_CFG_NVRAM		0x094	/* mister: PA of an 8 KB NVRAM image to preload, 0 = none */
#define G3MB_CFG_IRQ_MODE	0x098	/* mister: 0 = ACP-mirrored word at G3_CTRL_BASE, 1 = poll seam STATUS */
#define G3MB_CFG_PROF_HZ	0x09C	/* profiling firmware: sample rate, 0 = off */
#define G3MB_CFG_RING		0x0A0	/* mister: 1 = device access ring on; 2 = ring 2 IDE1/ch12 only; 3 = as 2 with physical pc + LR (bus_bm.cc) */
#define G3MB_CFG_IDE_EMPTY	0x0A4	/* mister: 1 = IDE status 0 reads as 0x7F (experiment) */
#define G3MB_CFG_JIT_HEAT	0x0A8	/* JIT (jit/0174): 0 = default; n > 0: interpret new code on SMC-hit pages n - 1 times; | 1<<31: every RAM page (test) */
#define G3MB_CFG_IDE1_NOSIG	0x0AC	/* mister: 1 = no reset signature on the empty IDE1 bus (bus_bm.cc; OF waits 30 s) */
#define G3MB_CFG_LS_RANGE_LO	0x0B0	/* lock-step builds (jit/0270): check from the first block entered in [LO, HI) */
#define G3MB_CFG_LS_RANGE_HI	0x0B4
#define G3MB_CFG_LS_RANGE_ONLY	0x0B8	/* 1 = check only blocks entered in the range */
#define G3MB_CFG_LS_CORRUPT	0x0BC	/* comparator self-test: field | n << 8 (jitc_lockstep.cc) */
#define G3MB_CFG_JIT_OPTOFF	0x0C0	/* JIT (jit/0274..): bits = round 16 follow-up changes off (1 icbi inline, 2 call-out runs) */
#define G3MB_CFG_END		0x100

/* guest state snapshot (DUMP_STATE, exit, fault) */
#define G3MB_GUEST		0x100
#define G3MB_GUEST_PC		0x100
#define G3MB_GUEST_MSR		0x104
#define G3MB_GUEST_GPR		0x108	/* 32 words */
#define G3MB_GUEST_LR		0x188
#define G3MB_GUEST_CTR		0x18C
#define G3MB_GUEST_CR		0x190
#define G3MB_GUEST_XER		0x194
#define G3MB_GUEST_SRR0		0x198
#define G3MB_GUEST_SRR1		0x19C
#define G3MB_GUEST_DAR		0x1A0
#define G3MB_GUEST_DSISR	0x1A4

/* self-test results (M2), free-form words */
#define G3MB_TEST_RESULT	0x200	/* 64 words */

/* host fault record (data/prefetch abort, undefined instruction, panic) */
#define G3MB_FAULT		0x300
#define G3MB_FAULT_TYPE		0x300	/* G3FAULT_* */
#define G3MB_FAULT_DFSR		0x304
#define G3MB_FAULT_DFAR		0x308
#define G3MB_FAULT_IFSR		0x30C
#define G3MB_FAULT_IFAR		0x310
#define G3MB_FAULT_R		0x314	/* r0..r15, 16 words */
#define G3MB_FAULT_CPSR		0x354
#define G3MB_FAULT_SPSR		0x358

/* log ring: head is a free-running byte count written by the firmware,
 * tail a free-running count written by the reader; bytes at
 * G3MB_LOG_DATA + (count % G3MB_LOG_SIZE). The firmware never waits: if
 * head - tail > size, the reader lost the oldest bytes. */
#define G3MB_LOG_HEAD		0x400
#define G3MB_LOG_TAIL		0x404
#define G3MB_LOG_SIZE_OFF	0x408
#define G3MB_LOG_DATA		0x1000
#define G3MB_LOG_SIZE		0xF000

/* state */
#define G3ST_BOOTING		0
#define G3ST_RUNNING		1
#define G3ST_PAUSED		2
#define G3ST_STOPPED		3
#define G3ST_EXITED		4
#define G3ST_FAULT		5

/* doorbell */
#define G3DB_NONE		0
#define G3DB_STOP		1
#define G3DB_PAUSE		2
#define G3DB_RESUME		3
#define G3DB_RESET_GUEST	4
#define G3DB_DUMP_STATE		5
/* self-test firmware only (M2) */
#define G3DB_TEST_SUM		16	/* checksum 1 MB at TEST_ARG -> TEST_RESULT[8] */
#define G3DB_TEST_FILL		17	/* fill 1 MB at TEST_ARG with pattern seed TEST_RESULT[9] */
#define G3DB_TEST_PING		18	/* acknowledge only (round-trip latency) */

/* flavour */
#define G3FL_HELLO		0
#define G3FL_TESTELF		1
#define G3FL_ROM		2
#define G3FL_SELFTEST		3

/* bus backend */
#define G3BUS_NULL		0
#define G3BUS_TESTMEM		1
#define G3BUS_MISTER		2

/* fault type */
#define G3FAULT_NONE		0
#define G3FAULT_UNDEF		1
#define G3FAULT_PABT		2
#define G3FAULT_DABT		3
#define G3FAULT_PANIC		4
#define G3FAULT_OTHER		5

/* firmware info flags */
#define G3FW_BE8		(1u << 0)
#define G3FW_MMU		(1u << 1)
#define G3FW_PEARPC		(1u << 2)
#define G3FW_ROMFLAVOUR		(1u << 3)

#endif

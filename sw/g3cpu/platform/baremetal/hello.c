/*
 * MacG3 Phase 1b T1.1: fw_hello. Proves the core #1 release path: writes
 * state = RUNNING, logs "hello", bumps the heartbeat about every 10 ms and
 * obeys STOP. Built with and without the MMU (fw_hello_nommu = T1.1 as
 * planned, fw_hello = T2.1 start-up with caches on).
 */
#include "fw.h"

void fw_mailbox_init(void);

void fw_main(void)
{
	fw_mailbox_init();
	uint32_t sctlr, actlr, mpidr, midr;
	__asm__ volatile("mrc p15, 0, %0, c1, c0, 0" : "=r"(sctlr));
	__asm__ volatile("mrc p15, 0, %0, c1, c0, 1" : "=r"(actlr));
	__asm__ volatile("mrc p15, 0, %0, c0, c0, 5" : "=r"(mpidr));
	__asm__ volatile("mrc p15, 0, %0, c0, c0, 0" : "=r"(midr));
	mb_write(G3MB_STATE, G3ST_RUNNING);
	fw_printf("hello from core #1: midr=%08x mpidr=%08x sctlr=%08x actlr=%08x flags=%x %s\n",
		  midr, mpidr, sctlr, actlr, fw_build_flags,
#ifdef __ARMEB__
		  "BE8"
#else
		  "LE"
#endif
		  );
	uint64_t t0 = gt_read();
	for (uint32_t n = 0;; n++) {
		gt_delay_us(10000);
		fw_heartbeat();
		uint32_t db = fw_doorbell();
		if (db == G3DB_STOP) {
			fw_printf("hello: STOP after %u ticks (%u ms)\n", n,
				  (uint32_t)((gt_read() - t0) / (A9_GT_HZ / 1000)));
			fw_stop(G3ST_STOPPED);
		} else if (db != G3DB_NONE) {
			fw_printf("hello: doorbell %u ignored\n", db);
			fw_doorbell_ack();
		}
	}
}

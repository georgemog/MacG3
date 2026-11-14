/*
 * MacG3 Phase 1b: bare-metal firmware services on core #1 (C/C++).
 */
#ifndef MACG3_BAREMETAL_FW_H
#define MACG3_BAREMETAL_FW_H

#include <stdint.h>
#include <stddef.h>
#include <stdarg.h>
#include "memmap.h"
#include "mailbox.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Little-endian 32-bit device/mailbox access (REV on a BE8 build) */
static inline uint32_t le32_swap(uint32_t v)
{
#ifdef __ARMEB__
	return __builtin_bswap32(v);
#else
	return v;
#endif
}
static inline uint32_t le32_read(uintptr_t a)
{
	uint32_t v = *(volatile uint32_t *)a;
	return le32_swap(v);
}
static inline void le32_write(uintptr_t a, uint32_t v)
{
	*(volatile uint32_t *)a = le32_swap(v);
}
static inline uint32_t mb_read(uint32_t off) { return le32_read(G3_MBOX_BASE + off); }
static inline void mb_write(uint32_t off, uint32_t v) { le32_write(G3_MBOX_BASE + off, v); }

static inline void dsb(void) { __asm__ volatile("dsb" ::: "memory"); }
static inline void dmb(void) { __asm__ volatile("dmb" ::: "memory"); }
static inline void isb(void) { __asm__ volatile("isb" ::: "memory"); }

/* A9 global timer, 64-bit, 200 MHz */
static inline uint64_t gt_read(void)
{
	uint32_t hi, lo, hi2;
	do {
		hi = le32_read(A9_GT_CNT_HI);
		lo = le32_read(A9_GT_CNT_LO);
		hi2 = le32_read(A9_GT_CNT_HI);
	} while (hi != hi2);
	return ((uint64_t)hi << 32) | lo;
}
void gt_delay_us(uint32_t us);

/* log ring (the console) */
void fw_log_write(const char *s, size_t n);
int fw_printf(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
int fw_vprintf(const char *fmt, va_list ap);
int vsnprintf(char *buf, size_t size, const char *fmt, va_list ap);
int snprintf(char *buf, size_t size, const char *fmt, ...);

/* doorbell: returns the pending command (G3DB_*) or G3DB_NONE */
uint32_t fw_doorbell(void);
void fw_doorbell_ack(void);
void fw_heartbeat(void);

/* entry, stop, faults */
void fw_main(void) __attribute__((noreturn));		/* per image */
void fw_stop(uint32_t state) __attribute__((noreturn));	/* clean, leave coherency, park */
void fw_leave_and_park(uint32_t state) __attribute__((noreturn));	/* start.S */
void fw_panic(const char *fmt, ...) __attribute__((noreturn, format(printf, 1, 2)));
void fault_entry(uint32_t type, uint32_t *frame, uint32_t svc_sp, uint32_t svc_lr);
void l1d_clean_inv_all(void);

/* MMU and caches (mmu.c) */
void mmu_enable(void);
void platform_sync_icache(void *addr, uint32_t len);	/* JIT ABI, Track C */
void dcache_clean_range(void *addr, uint32_t len);

/* heap (rt/heap.c) */
void heap_init(void *base, size_t size);
size_t heap_free_bytes(void);

extern uint32_t fw_build_flags;

#ifdef __cplusplus
}
#endif
#endif

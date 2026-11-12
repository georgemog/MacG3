/*
 * MacG3 Phase 1b: mailbox, log ring, doorbell, faults (core #1 side).
 */
#include <string.h>
#include <stdlib.h>
#include "fw.h"

uint32_t fw_build_flags =
#ifdef __ARMEB__
	G3FW_BE8 |
#endif
#ifndef NO_MMU
	G3FW_MMU |
#endif
	0;

static uint32_t log_head;	/* private copy: the ring head is write-only for us */
static uint32_t last_seq;

void gt_delay_us(uint32_t us)
{
	uint64_t end = gt_read() + (uint64_t)us * (A9_GT_HZ / 1000000);
	while ((int64_t)(gt_read() - end) < 0)
		;
}

void fw_log_write(const char *s, size_t n)
{
	volatile uint8_t *ring = (volatile uint8_t *)(G3_MBOX_BASE + G3MB_LOG_DATA);
	for (size_t i = 0; i < n; i++)
		ring[(log_head + i) % G3MB_LOG_SIZE] = s[i];
	log_head += n;
	dmb();			/* bytes before the head update */
	mb_write(G3MB_LOG_HEAD, log_head);
}

int fw_vprintf(const char *fmt, va_list ap)
{
	char buf[256];
	int n = vsnprintf(buf, sizeof buf, fmt, ap);
	fw_log_write(buf, n < (int)sizeof buf ? (size_t)n : sizeof buf - 1);
	return n;
}

int fw_printf(const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	int n = fw_vprintf(fmt, ap);
	va_end(ap);
	return n;
}

uint32_t fw_doorbell(void)
{
	uint32_t seq = mb_read(G3MB_DOORBELL_SEQ);
	if (seq == last_seq) return G3DB_NONE;
	return mb_read(G3MB_DOORBELL);
}

void fw_doorbell_ack(void)
{
	last_seq = mb_read(G3MB_DOORBELL_SEQ);
	mb_write(G3MB_ACK_SEQ, last_seq);
}

void fw_heartbeat(void)
{
	mb_write(G3MB_HEARTBEAT, mb_read(G3MB_HEARTBEAT) + 1);
}

/* called once from fw_main of every image, before RUNNING */
void fw_mailbox_init(void)
{
	log_head = mb_read(G3MB_LOG_HEAD);	/* loader zeroes it */
	last_seq = mb_read(G3MB_DOORBELL_SEQ);
	mb_write(G3MB_LOG_SIZE_OFF, G3MB_LOG_SIZE);
	mb_write(G3MB_FW_INFO, fw_build_flags);
}

void fw_stop(uint32_t state)
{
	fw_doorbell_ack();
	fw_leave_and_park(state);
}

static void park_after_fault(void) __attribute__((noreturn));
static void park_after_fault(void)
{
	/* wait for STOP so the loader sees an orderly STOPPED (it resets us
	 * anyway on timeout); keep the FAULT state visible until then */
	for (;;) {
		if (fw_doorbell() == G3DB_STOP) {
			mb_write(G3MB_STATE, G3ST_FAULT);
			fw_doorbell_ack();
			fw_leave_and_park(G3ST_FAULT);
		}
		gt_delay_us(1000);
	}
}

void fw_panic(const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	fw_printf("\n*** PANIC: ");
	fw_vprintf(fmt, ap);
	fw_printf("\n");
	va_end(ap);
	uint32_t lr = (uint32_t)(uintptr_t)__builtin_return_address(0);
	mb_write(G3MB_FAULT_TYPE, G3FAULT_PANIC);
	mb_write(G3MB_FAULT_R + 14 * 4, lr);
	dsb();
	mb_write(G3MB_STATE, G3ST_FAULT);
	park_after_fault();
}

void abort(void)
{
	fw_panic("abort() from %p", __builtin_return_address(0));
}

void fault_entry(uint32_t type, uint32_t *frame, uint32_t svc_sp, uint32_t svc_lr)
{
	uint32_t dfsr, dfar, ifsr, ifar, spsr, cpsr;
	__asm__ volatile("mrc p15, 0, %0, c5, c0, 0" : "=r"(dfsr));
	__asm__ volatile("mrc p15, 0, %0, c6, c0, 0" : "=r"(dfar));
	__asm__ volatile("mrc p15, 0, %0, c5, c0, 1" : "=r"(ifsr));
	__asm__ volatile("mrc p15, 0, %0, c6, c0, 2" : "=r"(ifar));
	__asm__ volatile("mrs %0, spsr" : "=r"(spsr));
	__asm__ volatile("mrs %0, cpsr" : "=r"(cpsr));
	mb_write(G3MB_FAULT_TYPE, type);
	mb_write(G3MB_FAULT_DFSR, dfsr);
	mb_write(G3MB_FAULT_DFAR, dfar);
	mb_write(G3MB_FAULT_IFSR, ifsr);
	mb_write(G3MB_FAULT_IFAR, ifar);
	for (int i = 0; i < 13; i++) mb_write(G3MB_FAULT_R + 4 * i, frame[i]);
	mb_write(G3MB_FAULT_R + 4 * 13, svc_sp);
	mb_write(G3MB_FAULT_R + 4 * 14, svc_lr);
	mb_write(G3MB_FAULT_R + 4 * 15, frame[13]);	/* faulting PC */
	mb_write(G3MB_FAULT_CPSR, cpsr);
	mb_write(G3MB_FAULT_SPSR, spsr);
	static const char *const names[] = { "none", "undefined instruction", "prefetch abort",
					     "data abort", "panic", "unexpected exception" };
	fw_printf("\n*** HOST FAULT: %s at pc=%08x dfsr=%08x dfar=%08x ifsr=%08x ifar=%08x lr=%08x\n",
		  names[type < 6 ? type : 5], frame[13], dfsr, dfar, ifsr, ifar, svc_lr);
	dsb();
	mb_write(G3MB_STATE, G3ST_FAULT);
	park_after_fault();
}

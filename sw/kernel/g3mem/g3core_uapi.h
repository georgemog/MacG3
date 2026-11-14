/* SPDX-License-Identifier: GPL-2.0 WITH Linux-syscall-note */
/*
 * g3core - MacG3 Phase 1b loader for the bare-metal g3cpu firmware on
 * Cortex-A9 core #1, user ABI (part of g3mem.ko). See docs/phase1b_plan.md
 * section 1.4 and sw/g3cpu/platform/baremetal/{memmap,mailbox}.h.
 *
 * /dev/g3core:
 *   ioctl(G3CORE_IOC_INFO)   state of core #1 and the carve-out
 *   ioctl(G3CORE_IOC_LOAD)   copy a buffer to a carve-out PA, clean to PoC
 *   ioctl(G3CORE_IOC_START)  release core #1 at entry (core must be held)
 *   ioctl(G3CORE_IOC_STOP)   STOP doorbell, wait, then hold core #1 in reset
 *   ioctl(G3CORE_IOC_HOLD)   hold core #1 in reset now (no doorbell)
 *   mmap(offset = PA - carve_base): the carve-out; the mailbox section is
 *       mapped normal non-cacheable, everything else write-back cacheable.
 */
#ifndef G3CORE_UAPI_H
#define G3CORE_UAPI_H

#include <linux/types.h>
#include <linux/ioctl.h>

#define G3CORE_DEVICE "/dev/g3core"

struct g3core_info {
	__u32 carve_base;	/* PA of the carve-out (= firmware base) */
	__u32 carve_size;
	__u32 mbox_base;	/* PA of the mailbox */
	__u32 mbox_size;
	__u32 cpu1_online;	/* Linux has cpu1 online (loader refuses to start) */
	__u32 mpumodrst;	/* reset manager MPUMODRST */
	__u32 cpu1startaddr;	/* system manager CPU1STARTADDR */
	__u32 actlr_cpu0;	/* ACTLR as Linux runs it, read on CPU0 */
	__u32 started;		/* the loader released core #1 and has not held it since */
	__u32 reserved[7];
};

struct g3core_load {
	__u32 pa;		/* destination PA inside the carve-out */
	__u32 len;
	__u64 data;		/* user pointer */
};

struct g3core_start {
	__u32 entry;		/* PA core #1 jumps to (firmware base) */
	__u32 timeout_ms;	/* wait for mailbox state != BOOTING */
	__u32 state;		/* out: mailbox state seen */
	__u32 elapsed_us;	/* out: release -> state change */
};

struct g3core_stop {
	__u32 timeout_ms;
	__u32 state;		/* out: mailbox state seen before reset */
	__u32 forced;		/* out: 1 if the firmware did not park in time */
	__u32 elapsed_us;
};

#define G3CORE_IOC_MAGIC 'G'
#define G3CORE_IOC_INFO	 _IOR(G3CORE_IOC_MAGIC, 0x10, struct g3core_info)
#define G3CORE_IOC_LOAD	 _IOW(G3CORE_IOC_MAGIC, 0x11, struct g3core_load)
#define G3CORE_IOC_START _IOWR(G3CORE_IOC_MAGIC, 0x12, struct g3core_start)
#define G3CORE_IOC_STOP	 _IOWR(G3CORE_IOC_MAGIC, 0x13, struct g3core_stop)
#define G3CORE_IOC_HOLD	 _IO(G3CORE_IOC_MAGIC, 0x14)

#endif

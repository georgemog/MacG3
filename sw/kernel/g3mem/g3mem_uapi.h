/* SPDX-License-Identifier: GPL-2.0 WITH Linux-syscall-note */
/*
 * g3mem - MacG3 guest RAM mapping driver, user ABI.
 *
 * Shared verbatim by the kernel module (sw/kernel/g3mem/) and g3cpu
 * (PearPC fork: src/io/bus/g3mem_uapi.h). Keep both copies identical.
 *
 * /dev/g3mem:
 *   ioctl(G3MEM_IOC_INFO)  -> physical address/size of the region
 *   mmap(offset 0, len <= size, MAP_SHARED) -> write-back cacheable mapping
 */
#ifndef G3MEM_UAPI_H
#define G3MEM_UAPI_H

#include <linux/types.h>
#include <linux/ioctl.h>

#define G3MEM_DEVICE "/dev/g3mem"

#define G3MEM_FLAG_CMA		(1u << 0)	/* region is a CMA buffer, not reserved DDR */
#define G3MEM_FLAG_CACHED	(1u << 1)	/* mapping is normal write-back cacheable */

struct g3mem_info {
	__u64 phys;	/* host physical address of region start (for FPGA ACP DMA) */
	__u64 size;	/* bytes */
	__u32 flags;	/* G3MEM_FLAG_* */
	__u32 reserved;
};

#define G3MEM_IOC_MAGIC 'G'
#define G3MEM_IOC_INFO _IOR(G3MEM_IOC_MAGIC, 1, struct g3mem_info)

#endif

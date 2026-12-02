// SPDX-License-Identifier: GPL-2.0
/*
 * g3core - MacG3 Phase 1b: loader for the bare-metal g3cpu firmware on
 * Cortex-A9 core #1 (docs/phase1b_plan.md section 1.4). Part of g3mem.ko.
 *
 * Core #1 must not belong to Linux: either the kernel booted with
 * maxcpus=1 (product, MacG3.txt) or cpu1 was taken offline with
 * "echo 0 > /sys/devices/system/cpu/cpu1/online" (development). The loader
 * refuses to start while cpu1 is online.
 *
 * Release sequence (same mechanism as arch/arm/mach-socfpga/platsmp.c):
 *   1. hold core #1 in reset (MPUMODRST bit 1); after a hotplug offline
 *      it is NOT in reset but in a Linux WFI loop (socfpga_cpu_kill() is
 *      a no-op), so assert it here
 *   2. images were copied with G3CORE_IOC_LOAD, which cleaned them to the
 *      point of coherency (L1 by VA, PL310 by PA): core #1 starts with its
 *      caches off and reads DDR directly
 *   3. save the 64 bytes at PA 0, write a trampoline there (loads
 *      CPU1STARTADDR, branches), clean it to PoC
 *   4. CPU1STARTADDR = entry, then release MPUMODRST bit 1
 *   5. wait for the mailbox state to leave BOOTING, restore PA 0
 * Stop: STOP doorbell, wait for STOPPED/FAULT/EXITED parking, assert reset.
 *
 * Only bit 1 of MPUMODRST is ever changed (bit 0 resets core #0!).
 */

#include <linux/module.h>
#include <linux/version.h>
#include <linux/kernel.h>
#include <linux/fs.h>
#include <linux/mm.h>
#include <linux/miscdevice.h>
#include <linux/uaccess.h>
#include <linux/io.h>
#include <linux/delay.h>
#include <linux/cpu.h>
#include <linux/mutex.h>
#include <linux/ktime.h>
#include <linux/slab.h>
#include <linux/swab.h>
#include <asm/cacheflush.h>
#include <asm/outercache.h>

#include "g3core_uapi.h"
#include "memmap.h"
#include "mailbox.h"

int g3core_init(void);
void g3core_exit(void);

#define CARVE_BASE	G3_CARVE_BASE
#define CARVE_SIZE	(G3_CARVE_END - G3_CARVE_BASE)

static void __iomem *rstmgr;	/* 0xFFD05000 */
static void __iomem *sysmgr;	/* 0xFFD08000 */
static void __iomem *mbox;	/* mailbox, normal non-cacheable */
static DEFINE_MUTEX(g3core_lock);
static bool started;
static u8 pa0_saved[64];
static bool pa0_is_saved;

#define MPUMODRST_OFF	(HPS_RSTMGR_MPUMODRST - HPS_RSTMGR_BASE)
#define CPU1START_OFF	(HPS_SYSMGR_CPU1START - HPS_SYSMGR_BASE)

/*
 * Trampoline at PA 0, ARM, little-endian, MMU off (a BE8 firmware does its
 * own SETEND BE at its entry):
 *	ldr	r0, [pc, #4]	@ =CPU1STARTADDR register
 *	ldr	r0, [r0]
 *	bx	r0
 *	.word	0xffd080c4
 */
static const u32 trampoline[] = { 0xe59f0004, 0xe5900000, 0xe12fff10, HPS_SYSMGR_CPU1START };

static inline u32 mb_rd(u32 off) { return readl(mbox + off); }
static inline void mb_wr(u32 off, u32 v) { writel(v, mbox + off); }

static u32 read_actlr(void)
{
	u32 v;
	asm volatile("mrc p15, 0, %0, c1, c0, 1" : "=r"(v));
	return v;
}

static bool cpu1_in_reset(void)
{
	return readl(rstmgr + MPUMODRST_OFF) & HPS_MPUMODRST_CPU1;
}

static void cpu1_hold(void)
{
	u32 v = readl(rstmgr + MPUMODRST_OFF);
	writel(v | HPS_MPUMODRST_CPU1, rstmgr + MPUMODRST_OFF);
	(void)readl(rstmgr + MPUMODRST_OFF);
	udelay(10);
	started = false;
}

static void cpu1_release(void)
{
	u32 v = readl(rstmgr + MPUMODRST_OFF);
	writel(v & ~HPS_MPUMODRST_CPU1, rstmgr + MPUMODRST_OFF);
	(void)readl(rstmgr + MPUMODRST_OFF);
}

/* clean + invalidate [va, va+len) (L1, by VA) and [pa, pa+len) (PL310, by PA) */
static void flush_to_poc(void *va, phys_addr_t pa, size_t len)
{
	__cpuc_flush_dcache_area(va, len);
	outer_flush_range(pa, pa + len);
}

static void pa0_restore(void)
{
	void *va = phys_to_virt(0);

	if (!pa0_is_saved)
		return;
	memcpy(va, pa0_saved, sizeof(pa0_saved));
	flush_to_poc(va, 0, sizeof(pa0_saved));
	pa0_is_saved = false;
}

static bool in_carve(u32 pa, u32 len)
{
	return pa >= CARVE_BASE && len <= CARVE_SIZE && pa - CARVE_BASE <= CARVE_SIZE - len;
}

static int do_load(struct g3core_load *l)
{
	void *va;
	int ret = 0;

	if (!l->len)
		return 0;
	if (!in_carve(l->pa, l->len))
		return -EINVAL;
	if (started)
		return -EBUSY;	/* core #1 may own these caches lines; stop first */
	/* the mailbox is uncached on both sides: write it through mmap */
	if (l->pa < G3_MBOX_BASE + G3_MBOX_SIZE && l->pa + l->len > (G3_MBOX_BASE & 0xFFF00000u))
		return -EINVAL;
	va = memremap(l->pa, l->len, MEMREMAP_WB);
	if (!va)
		return -ENOMEM;
	if (copy_from_user(va, u64_to_user_ptr(l->data), l->len))
		ret = -EFAULT;
	flush_to_poc(va, l->pa, l->len);
	memunmap(va);
	return ret;
}

static int do_start(struct g3core_start *s)
{
	void *pa0 = phys_to_virt(0);
	ktime_t t0;
	u32 st = G3ST_BOOTING;
	long left;

	if (cpu_online(1)) {
		pr_err("g3core: cpu1 is online; 'echo 0 > /sys/devices/system/cpu/cpu1/online' first\n");
		return -EBUSY;
	}
	if (started)
		return -EBUSY;
	if (!in_carve(s->entry, 4) || (s->entry & 3))
		return -EINVAL;
	if (mb_rd(G3MB_MAGIC_OFF) != G3MB_MAGIC || mb_rd(G3MB_STATE) != G3ST_BOOTING) {
		pr_err("g3core: mailbox not initialised (magic/state)\n");
		return -EINVAL;
	}
	if (!s->timeout_ms)
		s->timeout_ms = 100;
	{	/* image header: word 1 = G3FW_MAGIC (either byte order); core #1
		   runs with its MMU off at first and could write anywhere */
		u32 *hdr = memremap(s->entry, 16, MEMREMAP_WB);
		u32 m;

		if (!hdr)
			return -ENOMEM;
		m = hdr[1];
		memunmap(hdr);
		if (m != G3FW_MAGIC && swab32(m) != G3FW_MAGIC) {
			pr_err("g3core: no firmware image at %#x (word 1 = %#x)\n", s->entry, m);
			return -ENOEXEC;
		}
	}

	/* 1. hold core #1 */
	if (!cpu1_in_reset())
		cpu1_hold();

	/*
	 * 2b. Clean + invalidate the L2 over the firmware's whole working
	 * area (text, page tables, stacks, heap, JIT, ROM, control/boot
	 * state). A previous run left dirty lines there in the shared PL310;
	 * the new run writes .bss and its stack with caches off (straight to
	 * DDR) and would read those stale lines once it turns its caches on.
	 * Core #1 is in reset, so this cannot race with it. (A range larger
	 * than the L2 becomes a clean+invalidate by way inside Linux's
	 * l2c310 driver, which handles the PL310 errata.)
	 */
	outer_flush_range(G3_FW_BASE, G3_MBOX_BASE & 0xFFF00000u);

	/* 3. trampoline at PA 0 */
	memcpy(pa0_saved, pa0, sizeof(pa0_saved));
	pa0_is_saved = true;
	memcpy(pa0, trampoline, sizeof(trampoline));
	flush_to_poc(pa0, 0, sizeof(pa0_saved));

	/* 4. entry point, then release */
	writel(s->entry, sysmgr + CPU1START_OFF);
	(void)readl(sysmgr + CPU1START_OFF);
	dsb(sy);
	started = true;
	t0 = ktime_get();
	cpu1_release();

	/* 5. wait for the firmware */
	for (left = s->timeout_ms * 10; left > 0; left--) {
		st = mb_rd(G3MB_STATE);
		if (st != G3ST_BOOTING)
			break;
		udelay(100);
	}
	s->elapsed_us = ktime_us_delta(ktime_get(), t0);
	s->state = st;
	pa0_restore();
	if (st == G3ST_BOOTING) {
		pr_err("g3core: firmware at %#x did not leave BOOTING in %u ms; holding core #1\n",
		       s->entry, s->timeout_ms);
		cpu1_hold();
		return -ETIMEDOUT;
	}
	pr_info("g3core: core #1 started at %#x, state %u after %u us\n", s->entry, st, s->elapsed_us);
	return 0;
}

static int do_stop(struct g3core_stop *s)
{
	ktime_t t0 = ktime_get();
	u32 st = mb_rd(G3MB_STATE);
	long left;

	if (!s->timeout_ms)
		s->timeout_ms = 200;
	s->forced = 0;
	if (started) {
		mb_wr(G3MB_DOORBELL, G3DB_STOP);
		wmb();
		mb_wr(G3MB_DOORBELL_SEQ, mb_rd(G3MB_DOORBELL_SEQ) + 1);
		for (left = s->timeout_ms * 10; left > 0; left--) {
			st = mb_rd(G3MB_STATE);
			/* parked = STOPPED, or FAULT/EXITED with the STOP acknowledged */
			if (st == G3ST_STOPPED ||
			    ((st == G3ST_FAULT || st == G3ST_EXITED) &&
			     mb_rd(G3MB_ACK_SEQ) == mb_rd(G3MB_DOORBELL_SEQ)))
				break;
			udelay(100);
		}
		if (left <= 0) {
			s->forced = 1;
			pr_warn("g3core: firmware did not park in %u ms (state %u); resetting core #1\n",
				s->timeout_ms, st);
		}
		udelay(50);	/* let it reach WFI after the state write */
	}
	cpu1_hold();
	/*
	 * Core #1 is now held in reset. If it did not park (forced reset), or
	 * the mailbox still says RUNNING/PAUSED from a run this module did not
	 * start, the firmware never wrote its final state: write STOPPED so
	 * readers (g3core status, run_main.sh, boot_lockstep.sh) see the truth.
	 * BOOTING is left alone (g3core run writes it before IOC_START), as are
	 * FAULT/EXITED (diagnostics). s->state keeps the state seen before reset.
	 */
	{
		u32 now = mb_rd(G3MB_STATE);

		if (now == G3ST_RUNNING || now == G3ST_PAUSED) {
			mb_wr(G3MB_STATE, G3ST_STOPPED);
			wmb();
		}
	}
	s->state = st;
	s->elapsed_us = ktime_us_delta(ktime_get(), t0);
	return 0;
}

static long g3core_ioctl(struct file *f, unsigned int cmd, unsigned long arg)
{
	void __user *up = (void __user *)arg;
	long ret = 0;

	mutex_lock(&g3core_lock);
	switch (cmd) {
	case G3CORE_IOC_INFO: {
		struct g3core_info i = {
			.carve_base = CARVE_BASE, .carve_size = CARVE_SIZE,
			.mbox_base = G3_MBOX_BASE, .mbox_size = G3_MBOX_SIZE,
			.cpu1_online = cpu_online(1),
			.mpumodrst = readl(rstmgr + MPUMODRST_OFF),
			.cpu1startaddr = readl(sysmgr + CPU1START_OFF),
			.actlr_cpu0 = read_actlr(),	/* cpu1 offline: we run on CPU0 */
			.started = started,
		};
		if (copy_to_user(up, &i, sizeof(i)))
			ret = -EFAULT;
		break;
	}
	case G3CORE_IOC_LOAD: {
		struct g3core_load l;

		if (copy_from_user(&l, up, sizeof(l)))
			ret = -EFAULT;
		else
			ret = do_load(&l);
		break;
	}
	case G3CORE_IOC_START: {
		struct g3core_start s;

		if (copy_from_user(&s, up, sizeof(s))) {
			ret = -EFAULT;
			break;
		}
		ret = do_start(&s);
		if (copy_to_user(up, &s, sizeof(s)))
			ret = -EFAULT;
		break;
	}
	case G3CORE_IOC_STOP: {
		struct g3core_stop s;

		if (copy_from_user(&s, up, sizeof(s))) {
			ret = -EFAULT;
			break;
		}
		ret = do_stop(&s);
		if (copy_to_user(up, &s, sizeof(s)))
			ret = -EFAULT;
		break;
	}
	case G3CORE_IOC_HOLD:
		if (cpu_online(1))
			ret = -EBUSY;
		else
			cpu1_hold();
		break;
	default:
		ret = -ENOTTY;
	}
	mutex_unlock(&g3core_lock);
	return ret;
}

static int g3core_mmap(struct file *f, struct vm_area_struct *vma)
{
	unsigned long len = vma->vm_end - vma->vm_start;
	unsigned long off = vma->vm_pgoff << PAGE_SHIFT;
	unsigned long mb_sec = (G3_MBOX_BASE & 0xFFF00000u) - CARVE_BASE;

	if (off >= CARVE_SIZE || len > CARVE_SIZE - off)
		return -EINVAL;
	if (!(vma->vm_flags & VM_SHARED))
		return -EINVAL;
	/* the mailbox section must be mapped alone, uncached */
	if (off < mb_sec + 0x100000 && off + len > mb_sec) {
		if (off < mb_sec || off + len > mb_sec + 0x100000)
			return -EINVAL;
		vma->vm_page_prot = pgprot_writecombine(vma->vm_page_prot);	/* normal NC */
	}
#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 3, 0)
	vm_flags_set(vma, VM_IO | VM_DONTEXPAND | VM_DONTDUMP);	/* vm_flags is read-only since 6.3 */
#else
	vma->vm_flags |= VM_IO | VM_DONTEXPAND | VM_DONTDUMP;
#endif
	return remap_pfn_range(vma, vma->vm_start, (CARVE_BASE + off) >> PAGE_SHIFT, len,
			       vma->vm_page_prot);
}

static const struct file_operations g3core_fops = {
	.owner = THIS_MODULE,
	.unlocked_ioctl = g3core_ioctl,
	.mmap = g3core_mmap,
	.llseek = noop_llseek,
};

static struct miscdevice g3core_dev = {
	.minor = MISC_DYNAMIC_MINOR,
	.name = "g3core",
	.fops = &g3core_fops,
	.mode = 0600,
};

int g3core_init(void)
{
	int ret;

	rstmgr = ioremap(HPS_RSTMGR_BASE, 0x100);
	sysmgr = ioremap(HPS_SYSMGR_BASE, 0x200);
	mbox = ioremap_wc(G3_MBOX_BASE, G3_MBOX_SIZE);
	if (!rstmgr || !sysmgr || !mbox) {
		ret = -ENOMEM;
		goto err;
	}
	ret = misc_register(&g3core_dev);
	if (ret)
		goto err;
	pr_info("g3core: /dev/g3core: carve-out %#x-%#x, mailbox %#x; cpu1 %s, MPUMODRST %#x, "
		"CPU1STARTADDR %#x, ACTLR(cpu%d) %#x\n",
		CARVE_BASE, G3_CARVE_END - 1, G3_MBOX_BASE, cpu_online(1) ? "online" : "offline",
		readl(rstmgr + MPUMODRST_OFF), readl(sysmgr + CPU1START_OFF),
		raw_smp_processor_id(), read_actlr());
	return 0;
err:
	if (mbox)
		iounmap(mbox);
	if (sysmgr)
		iounmap(sysmgr);
	if (rstmgr)
		iounmap(rstmgr);
	return ret;
}

void g3core_exit(void)
{
	mutex_lock(&g3core_lock);
	if (started && !cpu_online(1)) {
		struct g3core_stop s = { .timeout_ms = 200 };

		do_stop(&s);
	}
	pa0_restore();
	mutex_unlock(&g3core_lock);
	misc_deregister(&g3core_dev);
	iounmap(mbox);
	iounmap(sysmgr);
	iounmap(rstmgr);
}

// SPDX-License-Identifier: GPL-2.0
/*
 * g3mem - MacG3 guest RAM mapping driver (Linux dev/test configuration).
 *
 * MacG3 keeps the emulated Power Mac's RAM in DDR that the MiSTer kernel
 * does not own (cmdline "mem=511M memmap=513M$511M" leaves
 * 0x1FF00000-0x3FFFFFFF to the FPGA/Main). Mapping that region through
 * /dev/mem gives an UNCACHED mapping on ARM (phys_mem_access_prot() returns
 * pgprot_noncached for !pfn_valid PFNs), which made the PearPC interpreter
 * 2.5x slower in Phase 0. This driver maps it as normal write-back
 * cacheable, shareable memory instead, and reports its physical address so
 * the FPGA's DMA masters (through the ACP, i.e. cache-coherent) can address
 * it.
 *
 * Modes (module parameter "mode"):
 *   reserved (default)  remap_pfn_range() of [phys, phys+size), which must
 *                       lie outside the kernel's memory.
 *   cma                 fallback: a physically contiguous, cacheable buffer
 *                       from the DMA/CMA allocator (needs enough CMA, i.e.
 *                       a larger cma= / mem= on the cmdline). phys is then
 *                       whatever the allocator returned.
 *
 * Coherency contract: the CPU side is cached, so every FPGA master that
 * touches this region must go through the ACP. Nothing else (F2SDRAM
 * ports, /dev/mem users) may map it at the same time.
 *
 * Interface: /dev/g3mem, see g3mem_uapi.h. Parameters are readable in
 * /sys/module/g3mem/parameters/.
 *
 * The product configuration (bare-metal g3cpu on core #1) maps the
 * carve-out in its own page tables and does not use /dev/g3mem. The same
 * module also provides /dev/g3core (g3core.c), the Phase 1b loader for
 * that firmware.
 */

#include <linux/module.h>
#include <linux/version.h>
#include <linux/kernel.h>
#include <linux/fs.h>
#include <linux/mm.h>
#include <linux/miscdevice.h>
#include <linux/uaccess.h>
#include <linux/io.h>
#include <linux/dma-mapping.h>
#include <linux/memblock.h>

#include "g3mem_uapi.h"

int g3core_init(void);
void g3core_exit(void);

static unsigned long phys = 0x28000000;
module_param(phys, ulong, 0444);
MODULE_PARM_DESC(phys, "Physical base of the guest RAM region (reserved mode)");

static unsigned long size = 64UL << 20;
module_param(size, ulong, 0444);
MODULE_PARM_DESC(size, "Region size in bytes (multiple of PAGE_SIZE)");

static char *mode = "reserved";
module_param(mode, charp, 0444);
MODULE_PARM_DESC(mode, "reserved (remap FPGA-reserved DDR) or cma (contiguous kernel buffer)");

static bool use_cma;
static struct page *cma_pages;
static dma_addr_t cma_dma;

static struct miscdevice g3mem_dev;

static long g3mem_ioctl(struct file *f, unsigned int cmd, unsigned long arg)
{
	struct g3mem_info info;

	if (cmd != G3MEM_IOC_INFO)
		return -ENOTTY;
	memset(&info, 0, sizeof(info));
	info.phys = phys;
	info.size = size;
	info.flags = G3MEM_FLAG_CACHED | (use_cma ? G3MEM_FLAG_CMA : 0);
	if (copy_to_user((void __user *)arg, &info, sizeof(info)))
		return -EFAULT;
	return 0;
}

static int g3mem_mmap(struct file *f, struct vm_area_struct *vma)
{
	unsigned long len = vma->vm_end - vma->vm_start;
	unsigned long off = vma->vm_pgoff << PAGE_SHIFT;

	if (off >= size || len > size - off)
		return -EINVAL;
	if (!(vma->vm_flags & VM_SHARED))
		return -EINVAL;

	/*
	 * Keep vma->vm_page_prot as mmap() computed it: on ARMv7 SMP that is
	 * normal memory, inner/outer write-back write-allocate, shareable.
	 * (Explicitly NOT pgprot_noncached / pgprot_writecombine.)
	 */
#if LINUX_VERSION_CODE >= KERNEL_VERSION(6, 3, 0)
	vm_flags_set(vma, VM_IO | VM_DONTEXPAND | VM_DONTDUMP);	/* vm_flags is read-only since 6.3 */
#else
	vma->vm_flags |= VM_IO | VM_DONTEXPAND | VM_DONTDUMP;
#endif
	return remap_pfn_range(vma, vma->vm_start, (phys + off) >> PAGE_SHIFT,
			       len, vma->vm_page_prot);
}

static const struct file_operations g3mem_fops = {
	.owner = THIS_MODULE,
	.unlocked_ioctl = g3mem_ioctl,
	.mmap = g3mem_mmap,
	.llseek = noop_llseek,
};

static struct miscdevice g3mem_dev = {
	.minor = MISC_DYNAMIC_MINOR,
	.name = "g3mem",
	.fops = &g3mem_fops,
	.mode = 0600,
};

static int __init g3mem_init(void)
{
	int ret;

	if (!size || (size & ~PAGE_MASK)) {
		pr_err("g3mem: size %lu must be a non-zero multiple of PAGE_SIZE\n", size);
		return -EINVAL;
	}

	if (!strcmp(mode, "cma")) {
		use_cma = true;
	} else if (strcmp(mode, "reserved")) {
		pr_err("g3mem: mode must be 'reserved' or 'cma'\n");
		return -EINVAL;
	}

	if (!use_cma) {
		unsigned long pfn;

		if (phys & ~PAGE_MASK) {
			pr_err("g3mem: phys %#lx not page aligned\n", phys);
			return -EINVAL;
		}
		/* refuse to alias memory the kernel owns (it is mapped cached already
		 * in the linear map, but handing it out would corrupt the kernel) */
		for (pfn = phys >> PAGE_SHIFT; pfn < (phys + size) >> PAGE_SHIFT; pfn++) {
			if (pfn_valid(pfn)) {
				pr_err("g3mem: %#lx is kernel memory; use mode=cma or move phys\n",
				       pfn << PAGE_SHIFT);
				return -EINVAL;
			}
		}
	}

	ret = misc_register(&g3mem_dev);
	if (ret)
		return ret;

	if (use_cma) {
		struct device *dev = g3mem_dev.this_device;

		ret = dma_coerce_mask_and_coherent(dev, DMA_BIT_MASK(32));
		if (ret)
			goto err;
		cma_pages = dma_alloc_pages(dev, size, &cma_dma, DMA_BIDIRECTIONAL, GFP_KERNEL);
		if (!cma_pages) {
			pr_err("g3mem: cannot allocate %lu MiB contiguous (raise cma=)\n", size >> 20);
			ret = -ENOMEM;
			goto err;
		}
		phys = page_to_phys(cma_pages);
		memset(page_address(cma_pages), 0, size);
	}

	pr_info("g3mem: /dev/g3mem: %lu MiB at PA %#lx (%s, write-back cacheable)\n",
		size >> 20, phys, use_cma ? "CMA" : "reserved DDR");
	ret = g3core_init();
	if (ret)
		goto err_free;
	return 0;
err_free:
	if (cma_pages)
		dma_free_pages(g3mem_dev.this_device, size, cma_pages, cma_dma, DMA_BIDIRECTIONAL);
err:
	misc_deregister(&g3mem_dev);
	return ret;
}

static void __exit g3mem_exit(void)
{
	g3core_exit();
	if (cma_pages)
		dma_free_pages(g3mem_dev.this_device, size, cma_pages, cma_dma, DMA_BIDIRECTIONAL);
	misc_deregister(&g3mem_dev);
}

module_init(g3mem_init);
module_exit(g3mem_exit);

MODULE_LICENSE("GPL");
MODULE_AUTHOR("MacG3");
MODULE_DESCRIPTION("MacG3 guest RAM: cacheable mapping of FPGA-reserved DDR; core #1 loader (g3core)");

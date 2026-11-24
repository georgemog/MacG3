/*
 * MacG3 Phase 1b: entry of the bare-metal firmware on Cortex-A9 core #1
 * (docs/phase1b_plan.md section 1.5).
 *
 * Reached from the loader's trampoline at PA 0 (which loads CPU1STARTADDR
 * and branches here): secure SVC, MMU and caches off, little-endian.
 *
 *   1. mask IRQ/FIQ/aborts, (BE8) SETEND BE + SCTLR.EE
 *   2. invalidate this core's L1 I/D (D by set/way: local only), branch
 *      predictor, TLBs. Never set/way on L2: it is shared with Linux.
 *   3. errata: none are CP15 bits on r3p0 (docs/phase1b.md, T0.2)
 *   4. ACTLR = SMP | FW | L1/L2 prefetch | full line of zeros, as Linux
 *      runs its secondaries (SMP before any cacheable access)
 *   5. VFP/NEON on
 *   6./7. page tables + MMU/caches: mmu_enable() in C (skipped in the
 *      NO_MMU hello build)
 *   8. .bss, C++ constructors, main()
 */
#include "memmap.h"
#include "mailbox.h"

	.syntax unified
	.arm

#define MODE_FIQ	0x11
#define MODE_IRQ	0x12
#define MODE_SVC	0x13
#define MODE_ABT	0x17
#define MODE_UND	0x1B

	.section .text.start, "ax"
	.global _start
_start:
	b	entry			@ word 0: branch over the image header
	.word	G3FW_MAGIC		@ word 1: checked by the loader before release
	.word	__fw_end - _start	@ word 2: image size (incl. .bss)
	.word	0
entry:
#ifdef __ARMEB__
	setend	be			@ data accesses big-endian from here on
#endif
	cpsid	aif, #MODE_SVC

	/* SCTLR: MMU, caches, alignment checks, high vectors off; EE for BE8 */
	mrc	p15, 0, r0, c1, c0, 0
	bic	r0, r0, #0x0007		@ M, A, C
	bic	r0, r0, #0x1800		@ Z, I
	bic	r0, r0, #0x2000		@ V (vectors through VBAR)
	bic	r0, r0, #0x30000000	@ TRE, AFE
#ifdef __ARMEB__
	orr	r0, r0, #0x02000000	@ EE: exceptions and table walks big-endian
#else
	bic	r0, r0, #0x02000000
#endif
	mcr	p15, 0, r0, c1, c0, 0
	isb

	/* L1 I-cache, branch predictor, TLBs */
	mov	r0, #0
	mcr	p15, 0, r0, c7, c5, 0	@ ICIALLU
	mcr	p15, 0, r0, c7, c5, 6	@ BPIALL
	mcr	p15, 0, r0, c8, c7, 0	@ TLBIALL
	bl	l1d_invalidate_all
	dsb
	isb

	/* ACTLR: SMP (6), full line of zeros (3), L1 prefetch (2), L2 hint (1), FW (0) */
	mrc	p15, 0, r0, c1, c0, 1
	orr	r0, r0, #0x4F
	mcr	p15, 0, r0, c1, c0, 1
	isb

	/* VFP/NEON: CPACR cp10/cp11 full access, then FPEXC.EN */
	mrc	p15, 0, r0, c1, c0, 2
	orr	r0, r0, #(0xF << 20)
	mcr	p15, 0, r0, c1, c0, 2
	isb
	mov	r0, #0x40000000
	vmsr	fpexc, r0
	mov	r0, #0			@ FPSCR = 0 (RN, no flush-to-zero, no default NaN),
	vmsr	fpscr, r0		@ as Linux gives a new armhf process

	/* stacks (all inside the firmware's stack area, see fw.ld) */
	cps	#MODE_ABT
	ldr	sp, =__stack_abt_top
	cps	#MODE_UND
	ldr	sp, =__stack_und_top
	cps	#MODE_IRQ
	ldr	sp, =__stack_irq_top
	cps	#MODE_FIQ
	ldr	sp, =__stack_fiq_top
	cps	#MODE_SVC
	ldr	sp, =__stack_svc_top

	/* exception vectors */
	ldr	r0, =vectors
	mcr	p15, 0, r0, c12, c0, 0	@ VBAR
	isb

	/* .bss */
	ldr	r0, =__bss_start
	ldr	r1, =__bss_end
	mov	r2, #0
1:	cmp	r0, r1
	strlo	r2, [r0], #4
	blo	1b

#ifndef NO_MMU
	bl	mmu_enable		@ page tables, MMU, D/I caches, BP
#endif

	/* C++ static constructors */
	ldr	r4, =__init_array_start
	ldr	r5, =__init_array_end
2:	cmp	r4, r5
	bhs	3f
	ldr	r0, [r4], #4
	blx	r0
	b	2b
3:
	bl	fw_main			@ never returns
	b	fw_park_loop

/*
 * Invalidate (no clean) this core's L1 data cache by set/way.
 * Clobbers r0-r7. Uses CCSIDR for the geometry (A9: 32 KB, 4-way, 32 B).
 */
	.global l1d_invalidate_all
l1d_invalidate_all:
	mov	r0, #0
	mcr	p15, 2, r0, c0, c0, 0	@ CSSELR = level 1 data
	isb
	mrc	p15, 1, r1, c0, c0, 0	@ CCSIDR
	and	r2, r1, #7
	add	r2, r2, #4		@ set shift = log2(line bytes)
	ubfx	r3, r1, #3, #10		@ ways - 1
	ubfx	r4, r1, #13, #15	@ sets - 1
	clz	r5, r3			@ way shift
1:	mov	r6, r4
2:	lsl	r7, r3, r5
	orr	r7, r7, r6, lsl r2
	mcr	p15, 0, r7, c7, c6, 2	@ DCISW
	subs	r6, r6, #1
	bge	2b
	subs	r3, r3, #1
	bge	1b
	dsb
	bx	lr

/*
 * Clean and invalidate this core's L1 data cache by set/way (local only).
 * C callable, clobbers r0-r3 and r12 only (saves the rest).
 */
	.global l1d_clean_inv_all
l1d_clean_inv_all:
	push	{r4-r7}
	dsb
	mov	r0, #0
	mcr	p15, 2, r0, c0, c0, 0
	isb
	mrc	p15, 1, r1, c0, c0, 0
	and	r2, r1, #7
	add	r2, r2, #4
	ubfx	r3, r1, #3, #10
	ubfx	r4, r1, #13, #15
	clz	r5, r3
1:	mov	r6, r4
2:	lsl	r7, r3, r5
	orr	r7, r7, r6, lsl r2
	mcr	p15, 0, r7, c7, c14, 2	@ DCCISW
	subs	r6, r6, #1
	bge	2b
	subs	r3, r3, #1
	bge	1b
	dsb
	pop	{r4-r7}
	bx	lr

/*
 * Leave coherency and park (plan section 1.4 step 8): D-cache off, clean
 * and invalidate L1, MMU off, ACTLR.SMP off, then state = r0 in the
 * mailbox and WFI forever. The loader then asserts the CPU1 reset.
 * void fw_leave_and_park(uint32 state) __attribute__((noreturn))
 */
	.global fw_leave_and_park
fw_leave_and_park:
	cpsid	aif
	mov	r8, r0
	mrc	p15, 0, r0, c1, c0, 0
	bic	r0, r0, #0x0004		@ C off: no new allocations
	mcr	p15, 0, r0, c1, c0, 0
	isb
	bl	l1d_clean_inv_all
	mov	r0, #0
	mcr	p15, 0, r0, c7, c5, 0	@ ICIALLU
	mrc	p15, 0, r0, c1, c0, 0
	bic	r0, r0, #0x1800		@ I, Z off
	bic	r0, r0, #0x0001		@ MMU off (code runs 1:1, PA = VA)
	mcr	p15, 0, r0, c1, c0, 0
	isb
	mrc	p15, 0, r0, c1, c0, 1
	bic	r0, r0, #0x40		@ ACTLR.SMP off: SCU stops snooping us
	mcr	p15, 0, r0, c1, c0, 1
	isb
	dsb
	ldr	r1, =G3_MBOX_BASE
#ifdef __ARMEB__
	rev	r8, r8
#endif
	str	r8, [r1, #G3MB_STATE]
	dsb
fw_park_loop:
	wfi
	b	fw_park_loop

/*
 * Exception vectors. Every exception other than reset is a host fault:
 * frame = r0-r12, faulting PC; then fault_entry(type, frame, svc_sp, svc_lr)
 * writes the mailbox fault record and parks (never returns).
 */
	.align	5
vectors:
	b	_start
	b	vec_undef
	b	vec_svc
	b	vec_pabt
	b	vec_dabt
	b	vec_other
	b	vec_irq
	b	vec_fiq

vec_undef:
	sub	lr, lr, #4
	push	{r0-r12, lr}
	mov	r0, #G3FAULT_UNDEF
	b	fault_common
vec_pabt:
	sub	lr, lr, #4
	push	{r0-r12, lr}
	mov	r0, #G3FAULT_PABT
	b	fault_common
vec_dabt:
	sub	lr, lr, #8
	push	{r0-r12, lr}
	mov	r0, #G3FAULT_DABT
	b	fault_common
#ifdef MACG3_JIT_PROF
/* profiling firmware: private-timer sample (prof.cc); r8 = the running
   JIT segment's page offset, passed along */
vec_irq:
	sub	lr, lr, #4
	push	{r0-r3, r12, lr}	@ 24 bytes: sp stays 8-byte aligned
	mov	r0, lr
	mov	r1, r8
	bl	prof_sample
	ldmfd	sp!, {r0-r3, r12, pc}^
#endif
vec_svc:
vec_other:
#ifndef MACG3_JIT_PROF
vec_irq:
#endif
vec_fiq:
	sub	lr, lr, #4
	push	{r0-r12, lr}
	mov	r0, #G3FAULT_OTHER
fault_common:
	mov	r1, sp
	mrs	r6, cpsr
	cps	#MODE_SVC
	mov	r2, sp			@ interrupted SVC sp / lr (we only run in SVC)
	mov	r3, lr
	msr	cpsr_c, r6
	bic	sp, sp, #7		@ AAPCS alignment for the C call
	bl	fault_entry
	b	fw_park_loop

	.ltorg

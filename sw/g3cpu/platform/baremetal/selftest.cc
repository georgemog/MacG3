/*
 * MacG3 Phase 1b M2: runtime self-tests on core #1 (T2.1-T2.5).
 * Mailbox G3MB_CFG_TEST selects:
 *   1  bandwidth, C++ runtime, global-timer and sync_icache costs, then
 *      serve TEST_SUM / TEST_FILL / TEST_PING doorbells (coherency and
 *      latency checks driven by 'g3core selftest') until STOP
 *   2  data abort: read Linux RAM (unmapped: must fault cleanly)
 *   3  undefined instruction
 *   4  prefetch abort: branch to an unmapped address
 *   5  round 18 step 1 (docs/arm_mmu_design.md section 6): A9 data-abort round trip (skip and fill+retry)
 *      and TTBR0 switch costs, with this test's own vector table; results in the log, then serve doorbells
 * Results: TEST_RESULT words (listed in 'g3core status') and the log.
 */
#include "fw.h"
#include <stdlib.h>
#include <string.h>
#include <new>

extern "C" void fw_mailbox_init(void);
extern char __heap_start[], __heap_end[];

#define RES(i) (G3MB_TEST_RESULT + 4 * (i))

/* ---- T2.4: C++ runtime ---- */
struct Shape {
	virtual ~Shape() {}
	virtual uint32_t area() const = 0;
};
struct Rect : Shape {
	uint32_t w, h;
	Rect(uint32_t a, uint32_t b) : w(a), h(b) {}
	uint32_t area() const override { return w * h; }
};
struct Sq : Rect {
	explicit Sq(uint32_t a) : Rect(a, a) {}
	uint32_t area() const override { return Rect::area() + 1; }
};
static uint32_t gCtorRan;
struct GlobalInit { GlobalInit() { gCtorRan = 0xC70A; } } gGlobalInit;

static bool cxx_test()
{
	size_t before = heap_free_bytes();
	Shape *s[8];
	uint32_t sum = 0;
	for (int i = 0; i < 8; i++) s[i] = (i & 1) ? (Shape *)new Sq(i) : (Shape *)new Rect(i, 2);
	for (int i = 0; i < 8; i++) sum += s[i]->area();
	for (int i = 0; i < 8; i++) delete s[i];
	uint32_t *arr = new uint32_t[1000];
	for (int i = 0; i < 1000; i++) arr[i] = i;
	uint32_t asum = 0;
	for (int i = 0; i < 1000; i++) asum += arr[i];
	delete[] arr;
	/* expected: Rect(i,2) for i=0,2,4,6 -> 0+4+8+12 = 24; Sq(i) for 1,3,5,7 -> 2+10+26+50 = 88 */
	bool ok = gCtorRan == 0xC70A && sum == 24 + 88 && asum == 499500 && heap_free_bytes() == before;
	fw_printf("T2.4 C++: ctor %s, virtual sum %u (112), new[] sum %u, heap %s -> %s\n",
		  gCtorRan == 0xC70A ? "ran" : "MISSING", sum, asum,
		  heap_free_bytes() == before ? "balanced" : "LEAK", ok ? "PASS" : "FAIL");
	return ok;
}

/* ---- T2.1: cached bandwidth ---- */
static uint32_t mbps(uint64_t bytes, uint64_t ticks) { return (uint32_t)(bytes * 200ull / (ticks ? ticks : 1)); }

static void bandwidth(uint32_t *res)
{
	const uint32_t len = 16u << 20;	/* 16 MB of guest RAM area, >> L2 */
	volatile uint32_t *p = (volatile uint32_t *)(uintptr_t)(G3_RAM_BASE + (32u << 20));
	uint64_t t0 = gt_read();
	for (int rep = 0; rep < 4; rep++)
		for (uint32_t i = 0; i < len / 4; i += 8) {
			p[i] = i; p[i + 1] = i; p[i + 2] = i; p[i + 3] = i;
			p[i + 4] = i; p[i + 5] = i; p[i + 6] = i; p[i + 7] = i;
		}
	uint64_t tw = gt_read() - t0;
	uint32_t acc = 0;
	t0 = gt_read();
	for (int rep = 0; rep < 4; rep++)
		for (uint32_t i = 0; i < len / 4; i += 8)
			acc += p[i] + p[i + 1] + p[i + 2] + p[i + 3] + p[i + 4] + p[i + 5] + p[i + 6] + p[i + 7];
	uint64_t tr = gt_read() - t0;
	/* memcpy 4 MB -> 4 MB */
	t0 = gt_read();
	for (int rep = 0; rep < 4; rep++)
		memcpy((void *)(uintptr_t)(G3_RAM_BASE + (8u << 20)), (const void *)(uintptr_t)(G3_RAM_BASE + (16u << 20)), 4u << 20);
	uint64_t tc = gt_read() - t0;
	res[0] = mbps(4ull * len, tr);
	res[1] = mbps(4ull * len, tw);
	res[2] = mbps(16ull << 20, tc);
	fw_printf("T2.1 bandwidth (16 MB x4, cached): read %u MB/s, write %u MB/s, memcpy %u MB/s (acc %x)\n",
		  res[0], res[1], res[2], acc);
}

/* ---- T2.5: platform service costs ---- */
static void costs(uint32_t *res)
{
	const int N = 100000;
	uint64_t t0 = gt_read(), x = 0;
	for (int i = 0; i < N; i++) x += gt_read();
	uint64_t t = gt_read() - t0;
	res[0] = (uint32_t)(t * 5 / N);	/* ns per read: 200 MHz ticks x 5 */
	/* sync_icache over 64 KB code-like buffer in the JIT region, and per call */
	uint8_t *buf = (uint8_t *)(uintptr_t)G3_JIT_BASE;
	memset(buf, 0, 64 * 1024);
	t0 = gt_read();
	for (int i = 0; i < 100; i++) { buf[i * 64] = i; platform_sync_icache(buf, 64 * 1024); }
	t = gt_read() - t0;
	uint32_t ns_per_kb = (uint32_t)(t * 5 / 100 / 64);
	t0 = gt_read();
	for (int i = 0; i < 10000; i++) { buf[i & 4095] = i; platform_sync_icache(buf, 32); }
	t = gt_read() - t0;
	uint32_t ns_per_call = (uint32_t)(t * 5 / 10000);
	res[1] = ns_per_kb;
	res[2] = ns_per_call;
	fw_printf("T2.5 costs: gt_read %u ns; platform_sync_icache %u ns/KB (64 KB), %u ns per 32-byte call (x%u)\n",
		  res[0], ns_per_kb, ns_per_call, (uint32_t)x & 1);
	/* sync_icache correctness: write a function, sync, call it */
	uint32_t *code = (uint32_t *)(uintptr_t)(G3_JIT_BASE + 0x10000);
	for (int k = 1; k <= 3; k++) {
		/* BE8: instructions stay little-endian in memory while data
		   is big-endian, so an emitter must store opcodes swapped */
		code[0] = le32_swap(0xe3a00000 | k);	/* mov r0, #k */
		code[1] = le32_swap(0xe12fff1e);	/* bx lr */
		platform_sync_icache(code, 8);
		uint32_t r = ((uint32_t (*)(void))code)();
		if (r != (uint32_t)k) { fw_printf("T2.5 sync_icache: FAIL (got %u want %d)\n", r, k); res[3] = 0; return; }
	}
	res[3] = 1;
	fw_printf("T2.5 sync_icache: generated code updated 3x and executed correctly: PASS\n");
}

static uint32_t sum1m(uint32_t pa)
{
	const uint32_t *p = (const uint32_t *)(uintptr_t)pa;
	uint32_t s = 0;
	for (uint32_t i = 0; i < (1u << 20) / 4; i++) s = s * 31 + le32_swap(p[i]);	/* shared data is LE */
	return s;
}


/* ---- round 18 step 1: data-abort and TTBR0 switch costs (test 5) ---- */
extern "C" {
volatile uint32_t g_mmu_mode;		/* 1: skip the faulting load, 2: map its 1 MB section and retry */
volatile uint32_t g_mmu_l1;		/* L1 table the fill handler writes */
volatile uint32_t g_mmu_desc;		/* section descriptor it writes */
volatile uint32_t g_mmu_faults;
}
__asm__(
"	.text\n"
"	.align	5\n"
"mmu_vectors:\n"
"	b	.\n	b	.\n	b	.\n	b	.\n"
"	b	mmu_dabt\n"
"	b	.\n	b	.\n	b	.\n"
"mmu_dabt:\n"
"	push	{r0-r2}\n"
"	ldr	r0, =g_mmu_faults\n"
"	ldr	r1, [r0]\n"
"	add	r1, r1, #1\n"
"	str	r1, [r0]\n"
"	ldr	r0, =g_mmu_mode\n"
"	ldr	r0, [r0]\n"
"	cmp	r0, #1\n"
"	ldmeqfd	sp!, {r0-r2}\n"
"	subeqs	pc, lr, #4\n"		/* skip: lr = faulting instruction + 8 */
"	mrc	p15, 0, r0, c6, c0, 0\n"	/* DFAR */
"	ldr	r1, =g_mmu_l1\n"
"	ldr	r1, [r1]\n"
"	ldr	r2, =g_mmu_desc\n"
"	ldr	r2, [r2]\n"
"	lsr	r0, r0, #20\n"
"	str	r2, [r1, r0, lsl #2]\n"
"	dsb\n"
"	isb\n"
"	pop	{r0-r2}\n"
"	subs	pc, lr, #8\n"		/* retry */
"	.ltorg\n"
"	.global	mmu_vectors_addr\n"
"mmu_vectors_addr: .word mmu_vectors\n"
);
extern "C" uint32_t mmu_vectors_addr;

#define TVA	0x10000000u		/* unmapped in the firmware's table (selftest 4 uses it) */
#define NG	(1u << 17)
static uint32_t ttb_flags = 0x6Au;

static inline void ld(uint32_t va) { uint32_t v; __asm__ volatile("ldr %0, [%1]" : "=r"(v) : "r"(va) : "memory"); }
static inline void set_ttbr0(uint32_t t) { __asm__ volatile("mcr p15, 0, %0, c2, c0, 0" :: "r"(t) : "memory"); }
static inline void set_asid(uint32_t a) { __asm__ volatile("mcr p15, 0, %0, c13, c0, 1" :: "r"(a) : "memory"); }
static inline void tlbimvaa(uint32_t va) { __asm__ volatile("mcr p15, 0, %0, c8, c7, 3" :: "r"(va) : "memory"); }

static uint32_t best(uint64_t (*f)(int), int n)		/* min of 7, ns per iteration x 100 */
{
	uint64_t b = ~0ull;
	for (int r = 0; r < 7; r++) { uint64_t t = f(n); if (t < b) b = t; }
	return (uint32_t)(b * 500 / n);		/* 200 MHz ticks -> ns x 100 */
}

static uint32_t *l1a, *l1b;
static uint32_t mapped_va;

static __attribute__((noinline)) uint64_t t_base(int n)
{ uint64_t t0 = gt_read(); for (int i = 0; i < n; i++) ld(mapped_va); return gt_read() - t0; }
static __attribute__((noinline)) uint64_t t_skip(int n)
{ g_mmu_mode = 1; dsb(); uint64_t t0 = gt_read(); for (int i = 0; i < n; i++) ld(TVA); return gt_read() - t0; }
static __attribute__((noinline)) uint64_t t_unmap(int n)	/* map by store, load, unmap: no fault */
{
	uint64_t t0 = gt_read();
	for (int i = 0; i < n; i++) {
		l1a[TVA >> 20] = g_mmu_desc; dsb(); isb();
		ld(TVA);
		l1a[TVA >> 20] = 0; dsb(); tlbimvaa(TVA); dsb(); isb();
	}
	return gt_read() - t0;
}
static __attribute__((noinline)) uint64_t t_fill(int n)		/* fault, handler maps, retry, unmap */
{
	g_mmu_mode = 2; dsb();
	uint64_t t0 = gt_read();
	for (int i = 0; i < n; i++) {
		ld(TVA);
		l1a[TVA >> 20] = 0; dsb(); tlbimvaa(TVA); dsb(); isb();
	}
	return gt_read() - t0;
}
static __attribute__((noinline)) uint64_t t_isb(int n)
{ uint64_t t0 = gt_read(); for (int i = 0; i < n; i++) { isb(); isb(); } return gt_read() - t0; }
static __attribute__((noinline)) uint64_t t_sw(int n)		/* TTBR0 pair, same ASID, ISB each */
{
	uint32_t a = (uint32_t)l1a | ttb_flags, b = (uint32_t)l1b | ttb_flags;
	uint64_t t0 = gt_read();
	for (int i = 0; i < n; i++) { set_ttbr0(b); isb(); set_ttbr0(a); isb(); }
	return gt_read() - t0;
}
static __attribute__((noinline)) uint64_t t_sw_ld(int n)	/* pair + a load through each table */
{
	uint32_t a = (uint32_t)l1a | ttb_flags, b = (uint32_t)l1b | ttb_flags;
	uint64_t t0 = gt_read();
	for (int i = 0; i < n; i++) { set_ttbr0(b); isb(); ld(TVA); set_ttbr0(a); isb(); ld(mapped_va); }
	return gt_read() - t0;
}
static __attribute__((noinline)) uint64_t t_sw_asid(int n)	/* pair with ASID change (b: ASID 1, nG entry) */
{
	uint32_t a = (uint32_t)l1a | ttb_flags, b = (uint32_t)l1b | ttb_flags;
	uint64_t t0 = gt_read();
	for (int i = 0; i < n; i++) {
		set_asid(0); isb(); set_ttbr0(b); isb(); set_asid(1); isb(); ld(TVA);
		set_asid(0); isb(); set_ttbr0(a); isb(); ld(mapped_va);
	}
	return gt_read() - t0;
}
static __attribute__((noinline)) uint64_t t_sw_asid1(int n)	/* pair, ASID + TTBR0 then one ISB */
{
	uint32_t a = (uint32_t)l1a | ttb_flags, b = (uint32_t)l1b | ttb_flags;
	uint64_t t0 = gt_read();
	for (int i = 0; i < n; i++) {
		set_ttbr0(b); set_asid(1); isb(); ld(TVA);
		set_asid(0); set_ttbr0(a); isb(); ld(mapped_va);
	}
	return gt_read() - t0;
}

static void mmu_timing(void)
{
	const uint32_t desc = (G3_RAM_BASE + (64u << 20)) | 0x2u | (1u << 12) | (1u << 3) | (1u << 2) | (3u << 10) | (1u << 16) | (1u << 4);
	uint32_t ttbr; __asm__ volatile("mrc p15, 0, %0, c2, c0, 0" : "=r"(ttbr));
	l1a = (uint32_t *)(ttbr & ~0x3FFFu);
	ttb_flags = ttbr & 0x7Fu;
	l1b = (uint32_t *)(uintptr_t)(G3_RAM_BASE + (60u << 20));	/* 16 KB aligned, mapped WBWA */
	for (int i = 0; i < 4096; i++) l1b[i] = l1a[i];
	l1b[TVA >> 20] = desc | NG;
	mapped_va = G3_RAM_BASE + (64u << 20);
	g_mmu_l1 = (uint32_t)l1a; g_mmu_desc = desc; g_mmu_faults = 0;
	dsb();
	uint32_t vbar; __asm__ volatile("mrc p15, 0, %0, c12, c0, 0" : "=r"(vbar));
	__asm__ volatile("mcr p15, 0, %0, c12, c0, 0" :: "r"(mmu_vectors_addr) : "memory"); isb();
	const int N = 100000;
	uint32_t r_base = best(t_base, N), r_skip = best(t_skip, N), r_isb = best(t_isb, N);
	uint32_t r_unmap = best(t_unmap, N), r_fill = best(t_fill, N);
	uint32_t f1 = g_mmu_faults;
	uint32_t r_sw = best(t_sw, N), r_swld = best(t_sw_ld, N), r_swa = best(t_sw_asid, N), r_swa1 = best(t_sw_asid1, N);
	set_asid(0); set_ttbr0((uint32_t)l1a | ttb_flags); isb();
	__asm__ volatile("mcr p15, 0, %0, c12, c0, 0" :: "r"(vbar) : "memory"); isb();
	g_mmu_mode = 0;
#define NS(x) (x) / 100, (x) % 100
	fw_printf("R18 load (mapped, warm)            %u.%02u ns\n", NS(r_base));
	fw_printf("R18 data abort, skip (round trip)  %u.%02u ns per fault\n", NS(r_skip));
	fw_printf("R18 map-store+load+unmap, no fault %u.%02u ns\n", NS(r_unmap));
	fw_printf("R18 fault+fill+retry+unmap         %u.%02u ns  (faults counted %u, want %u)\n", NS(r_fill), f1, 7 * N * 2);
	fw_printf("R18 2 x ISB                        %u.%02u ns\n", NS(r_isb));
	fw_printf("R18 TTBR0 pair (2 x mcr+ISB)       %u.%02u ns\n", NS(r_sw));
	fw_printf("R18 TTBR0 pair + load each         %u.%02u ns\n", NS(r_swld));
	fw_printf("R18 TTBR0+ASID pair, ISB each step %u.%02u ns\n", NS(r_swa));
	fw_printf("R18 TTBR0+ASID pair, one ISB each  %u.%02u ns\n", NS(r_swa1));
	mb_write(RES(0), r_skip); mb_write(RES(1), r_fill); mb_write(RES(2), r_unmap);
	mb_write(RES(3), r_sw); mb_write(RES(4), r_swld); mb_write(RES(5), r_swa);
}

extern "C" void fw_main(void)
{
	fw_mailbox_init();
	heap_init(__heap_start, __heap_end - __heap_start);
	uint32_t test = mb_read(G3MB_CFG_TEST);
	dsb();
	mb_write(G3MB_STATE, G3ST_RUNNING);
	fw_printf("selftest %u (%s)\n", test, (fw_build_flags & G3FW_BE8) ? "BE8" : "LE");
	switch (test) {
	case 2:
		fw_printf("T2.3: reading Linux RAM at 0x00100000 (must data-abort)\n");
		(void)*(volatile uint32_t *)0x00100000;
		fw_panic("no data abort");
	case 3:
		fw_printf("T2.3: undefined instruction\n");
		__asm__ volatile(".word 0xe7f000f0");	/* UDF */
		fw_panic("no undefined-instruction exception");
	case 4:
		fw_printf("T2.3: branch to 0x10000000 (must prefetch-abort)\n");
		((void (*)(void))0x10000000)();
		fw_panic("no prefetch abort");
	case 5:
		mmu_timing();
		mb_write(RES(7), 1);
		fw_printf("selftest: serving coherency doorbells\n");
		for (;;) {
			uint32_t db = fw_doorbell();
			if (db == G3DB_NONE) continue;
			if (db == G3DB_STOP) fw_stop(G3ST_STOPPED);
			fw_doorbell_ack();
		}
	default:
		break;
	}
	uint32_t res[8] = { 0 };
	bandwidth(res);
	mb_write(RES(0), res[0]); mb_write(RES(1), res[1]); mb_write(RES(2), res[2]);
	costs(res);
	mb_write(RES(3), res[0]); mb_write(RES(4), res[1]); mb_write(RES(5), res[2]); mb_write(RES(6), res[3]);
	mb_write(RES(7), cxx_test());
	fw_printf("selftest: serving coherency doorbells\n");
	for (;;) {
		uint32_t db = fw_doorbell();
		switch (db) {
		case G3DB_NONE:
			continue;
		case G3DB_STOP:
			fw_stop(G3ST_STOPPED);
		case G3DB_TEST_SUM:
			mb_write(RES(8), sum1m(mb_read(G3MB_CFG_TEST_ARG)));
			break;
		case G3DB_TEST_FILL: {
			uint32_t *p = (uint32_t *)(uintptr_t)mb_read(G3MB_CFG_TEST_ARG);
			uint32_t seed = mb_read(RES(9));
			for (uint32_t i = 0; i < (1u << 20) / 4; i++) p[i] = le32_swap(seed + i * 2654435761u);
			break;
		}
		default:
			break;	/* PING and anything else: just acknowledge */
		}
		fw_doorbell_ack();
	}
}

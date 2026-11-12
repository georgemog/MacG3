/*
 * MacG3 Phase 1b M2: runtime self-tests on core #1 (T2.1-T2.5).
 * Mailbox G3MB_CFG_TEST selects:
 *   1  bandwidth, C++ runtime, global-timer and sync_icache costs, then
 *      serve TEST_SUM / TEST_FILL / TEST_PING doorbells (coherency and
 *      latency checks driven by 'g3core selftest') until STOP
 *   2  data abort: read Linux RAM (unmapped: must fault cleanly)
 *   3  undefined instruction
 *   4  prefetch abort: branch to an unmapped address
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

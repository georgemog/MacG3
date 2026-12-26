/*
 * MacG3 — Rage Pro 3D capture path (docs/ragepro_3d.md §8.2).
 *
 * The HPS draws the card's 3D triangles (sim/ragepro/ragepro_3d_engine.*).
 * This header is the firmware side of the hand-over and the ring layout
 * both sides share. Header-only, freestanding (stdint only): the core-1
 * firmware (bus_bm.cc), the HPS consumer (sim/ragepro/hps/r3dd.cc) and the
 * model tests (sim/ragepro/test_ragepro.cc, with a fake ring) include it.
 *
 * Ring: 1 MB of reserved DDR at R3D_RING_PA, uncached on both sides
 * (firmware: a Normal non-cacheable section, mmu.c; Linux: /dev/mem
 * O_SYNC). 32-bit little-endian words. Header words W_* below; entry i at
 * word W_ENTRIES + 2 * (i % ENTRIES): {model offset, register value}. The
 * firmware owns W_FW_* and W_WR, the HPS owns W_HPS_* and W_RD.
 *
 * Protocol:
 *  - The firmware writes FW_MAGIC, a new epoch and WR = 0 at start-up.
 *  - The consumer, on a new epoch: resets its engine, stores RD = 0, then
 *    HPS_EPOCH = that epoch and HPS_MAGIC (in that order, with barriers).
 *  - The firmware forwards nothing until it sees HPS_MAGIC with its epoch
 *    (checked again at each 3D register write while inactive). On
 *    activation it replays its shadow of every forwarded register written
 *    so far, so a consumer that starts late (or restarts) gets the state.
 *  - Forwarding: every 3D register write (RagePro3D::is_3d_reg) goes into
 *    the ring; the 2D state a triangle uses (CRTC_H_TOTAL_DISP,
 *    DST_OFF_PITCH, the scissors, DP_FRGD_CLR, DP_PIX_WIDTH) is only kept
 *    in the shadow and pushed (if changed) right before the next 3D write,
 *    so a 2D-only guest never writes the ring and never waits.
 *  - Pending = entries written that the consumer has not consumed. While
 *    pending: a write that starts a 2D operation or a page flip (2D
 *    triggers, HOST_DATA, CRTC_OFF_PITCH) and every framebuffer access
 *    wait until the ring is drained (blits, buffer swaps and CPU pixel
 *    accesses see the triangles); GUI_STAT reads engine active with the
 *    free FIFO entries scaled from the ring fill, FIFO_STAT one used slot
 *    per 1/16 of the ring (the driver's idle waits see an engine at work
 *    and the guest keeps taking interrupts).
 *  - A consumer that makes no progress for TIMEOUT_MS while entries are
 *    pending is dropped: the firmware bumps the epoch, empties the ring
 *    (W_DROPS++) and goes on without 3D until a consumer acks again.
 *
 * Register value convention: the card's bus data is right-justified with
 * the byte at the lowest address most significant (rtl/ragepro.v), the
 * register dword little-endian, so an aligned 4-byte access carries
 * bswap32(register). Sub-dword writes are merged into the shadow by lane.
 *
 * Offsets are the model's MM byte offsets (block 0 = 0x000-0x3FF, block 1 =
 * 0x400-0x7FF): from either aperture of BAR0 (top 2 KB of each 8 MB half)
 * or BAR2 (wraps at 2 KB), model = (pa & 0x7FF) ^ 0x400. BAR0 / BAR2 are
 * learnt by snooping the guest's PCI configuration writes to device 0x12
 * (Grackle CONFIG_ADDR / CONFIG_DATA).
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#ifndef MACG3_R3D_CAPTURE_H
#define MACG3_R3D_CAPTURE_H

#include <stdint.h>

namespace r3dcap {

enum : uint32_t {
	RING_PA = 0x3A100000u,		/* after G3_DISKBUF (memmap.h), below the VRAM */
	RING_BYTES = 0x100000u,
	FW_MAGIC = 0x46443352u,		/* "R3DF" in memory */
	HPS_MAGIC = 0x48443352u,	/* "R3DH" */
	/* firmware words */
	W_FW_MAGIC = 0, W_FW_EPOCH = 1, W_SIZE = 2, W_WR = 3, W_DROPS = 4, W_WAITS = 5,
	W_BUSY = 6, W_ACTIVE = 8, W_BAR0 = 9, W_BAR2 = 10,	/* BAR0 / BAR2 as snooped (debug) */
	/* consumer words (own 64-byte line) */
	W_HPS_MAGIC = 16, W_HPS_EPOCH = 17, W_RD = 18, W_HEART = 19, W_HPS_TRIS = 20, W_HPS_PIX = 21,
	W_ENTRIES = 32,
	ENTRIES = 65536,		/* 512 KB of entries */
	TIMEOUT_MS = 1000,
};

/* model MM offsets */
enum : uint32_t {
	O_CRTC_H_TOTAL_DISP = 0x000, O_CRTC_OFF_PITCH = 0x014, O_DST_OFF_PITCH = 0x100,
	O_DST_WIDTH = 0x110, O_DST_HEIGHT_WIDTH = 0x118, O_DST_X_WIDTH = 0x11C,
	O_HOST_DATA0 = 0x200, O_HOST_DATAF = 0x23C,
	O_SC_LEFT = 0x2A0, O_SC_RIGHT = 0x2A4, O_SC_LEFT_RIGHT = 0x2A8,
	O_SC_TOP = 0x2AC, O_SC_BOTTOM = 0x2B0, O_SC_TOP_BOTTOM = 0x2B4,
	O_DP_FRGD_CLR = 0x2C4, O_DP_PIX_WIDTH = 0x2D0,
	O_DST_X_Y = 0x2E8, O_DST_WIDTH_HEIGHT = 0x2EC, O_DP_SET_GUI_ENGINE = 0x2FC,
	O_FIFO_STAT = 0x310, O_GUI_STAT = 0x338,
	O_DUP_FIRST = 0x6AC, O_ONE_OVER_AREA_UC = 0x700,
};

/* the 3D registers: same set as RagePro3D::is_3d_reg (checked by test_ragepro) */
static inline bool is_3d(uint32_t off)
{
	off &= 0x7FCu;
	switch (off) {
	case 0x148: case 0x14C: case 0x150: case 0x1FC: case 0x340: case 0x344:
	case 0x370: case 0x374: case 0x378: case 0x37C: case 0x700: case 0x704:
		return true;
	default:
		break;
	}
	return (off >= 0x1C0 && off <= 0x1E8) || (off >= 0x640 && off <= 0x6FC) || (off >= 0x728 && off <= 0x73C);
}

/* the 2D state a triangle uses; the scissor aliases are split into the four */
static inline bool is_2d_state(uint32_t off)
{
	off &= 0x7FCu;
	switch (off) {
	case O_CRTC_H_TOTAL_DISP: case O_DST_OFF_PITCH: case O_SC_LEFT: case O_SC_RIGHT: case O_SC_LEFT_RIGHT:
	case O_SC_TOP: case O_SC_BOTTOM: case O_SC_TOP_BOTTOM: case O_DP_FRGD_CLR: case O_DP_PIX_WIDTH:
		return true;
	default:
		return false;
	}
}

static inline bool forwarded(uint32_t off) { return is_3d(off) || is_2d_state(off); }

/* writes that make the card read or show VRAM: wait for the ring to drain first */
static inline bool needs_drain(uint32_t off)
{
	off &= 0x7FCu;
	switch (off) {
	case O_CRTC_OFF_PITCH: case O_DST_WIDTH: case O_DST_HEIGHT_WIDTH: case O_DST_X_WIDTH:
	case O_DST_X_Y: case O_DST_WIDTH_HEIGHT: case O_DP_SET_GUI_ENGINE:
		return true;
	default:
		return off >= O_HOST_DATA0 && off <= O_HOST_DATAF;
	}
}

static inline uint32_t bswap32(uint32_t v)
{
	return (v >> 24) | ((v >> 8) & 0xFF00u) | ((v << 8) & 0xFF0000u) | (v << 24);
}

/*
 * Firmware side. Env (static members):
 *   uint32_t ld(uint32_t word), void st(uint32_t word, uint32_t v)  ring words (LE in DDR)
 *   void mb()        order earlier ring stores before later ones (dmb)
 *   uint64_t now()   a free-running tick count, TICKS_PER_MS ticks a millisecond
 *   void idle()      called in the wait loops (the test runs its consumer there)
 * Plain data, no constructor: call init() before use.
 */
template <class Env>
struct Capture {
	enum : uint32_t { NONE = 0, REG = 1, FB = 2 };

	uint32_t m_bar0_hi;		/* BAR0[31:24] (16 MB), 0 = unassigned */
	uint32_t m_bar2_pg;		/* BAR2[31:12] (4 KB), 0 = unassigned */
	uint32_t m_cfg_addr;		/* Grackle CONFIG_ADDR (LE value) */
	uint8_t  m_cfg[0x20];		/* device 0x12 config bytes 0x00-0x1F */
	uint32_t m_epoch, m_wr, m_rd;
	bool     m_active;
	uint64_t m_progress;		/* tick of the last consumer progress (or of the first pending entry) */
	uint32_t m_shadow[512];
	uint32_t m_written[16];		/* bitmap: shadow dword ever written */
	uint32_t m_dirty2d;		/* bitmap over k2d[] */
	uint32_t m_drops, m_waits, m_busy, m_fwd;

	static const uint32_t *k2d(uint32_t &n)
	{
		static const uint32_t t[] = { O_CRTC_H_TOTAL_DISP, O_DST_OFF_PITCH, O_SC_LEFT, O_SC_RIGHT,
					      O_SC_TOP, O_SC_BOTTOM, O_DP_FRGD_CLR, O_DP_PIX_WIDTH };
		n = sizeof t / sizeof t[0];
		return t;
	}

	void init()
	{
		m_bar0_hi = m_bar2_pg = m_cfg_addr = 0;
		for (unsigned i = 0; i < sizeof m_cfg; i++) m_cfg[i] = 0;
		for (unsigned i = 0; i < 512; i++) m_shadow[i] = 0;
		for (unsigned i = 0; i < 16; i++) m_written[i] = 0;
		m_dirty2d = 0;
		m_drops = m_waits = m_busy = m_fwd = 0;
		m_epoch = Env::ld(W_FW_MAGIC) == FW_MAGIC ? Env::ld(W_FW_EPOCH) + 1 : 1;
		for (uint32_t w = W_DROPS; w < W_HPS_MAGIC; w++) Env::st(w, 0);	/* DDR holds anything at power-up */
		new_epoch();
	}

	/* drop the ring and wait for a consumer to ack a new epoch */
	void new_epoch()
	{
		m_active = false;
		m_wr = m_rd = 0;
		Env::st(W_ACTIVE, 0);
		Env::st(W_WR, 0);
		Env::st(W_SIZE, ENTRIES);
		Env::st(W_FW_EPOCH, m_epoch);
		Env::mb();
		Env::st(W_FW_MAGIC, FW_MAGIC);
		Env::mb();
	}

	/* ---- address decode ---- */
	uint32_t classify(uint32_t pa, uint32_t &off) const
	{
		if (pa - 0x80000000u >= 0x04000000u) return NONE;
		if (m_bar0_hi && (pa >> 24) == m_bar0_hi) {
			if ((pa & 0x7FF800u) == 0x7FF800u) { off = (pa & 0x7FFu) ^ 0x400u; return REG; }
			return FB;
		}
		if (m_bar2_pg && (pa >> 12) == m_bar2_pg) { off = (pa & 0x7FFu) ^ 0x400u; return REG; }
		return NONE;
	}

	/* guest write to the Grackle config ports (CONFIG_ADDR 0xFEC00000, CONFIG_DATA 0xFEE00000) */
	void cfg_write(uint32_t pa, uint32_t data, int size)
	{
		if ((pa & 0xFFE00000u) == 0xFEC00000u) {
			if (size == 4) m_cfg_addr = bswap32(data);
			return;
		}
		if ((pa & 0xFFF00000u) != 0xFEE00000u) return;
		uint32_t a = m_cfg_addr;
		if (!(a & 0x80000000u) || ((a >> 16) & 0xFF) || ((a >> 11) & 0x1F) != 0x12 || ((a >> 8) & 7)) return;
		uint32_t reg = (a & 0xFC) + (pa & 3);
		for (int i = 0; i < size && i < 4; i++) {
			uint32_t r = reg + i;
			if (r < sizeof m_cfg) m_cfg[r] = (uint8_t)(data >> (8 * (size - 1 - i)));
		}
		m_bar0_hi = m_cfg[0x13];
		if (m_bar0_hi - 0x80u >= 4u) m_bar0_hi = 0;	/* outside the PCI window (or being sized) */
		m_bar2_pg = ((uint32_t)m_cfg[0x1B] << 12) | ((uint32_t)m_cfg[0x1A] << 4) | (m_cfg[0x19] >> 4);
		if (m_bar2_pg - 0x80000u >= 0x4000u) m_bar2_pg = 0;
		Env::st(W_BAR0, m_bar0_hi << 24);
		Env::st(W_BAR2, m_bar2_pg << 12);
	}

	/* ---- ring ---- */
	bool consumer_acked() const { return Env::ld(W_HPS_MAGIC) == HPS_MAGIC && Env::ld(W_HPS_EPOCH) == m_epoch; }

	/* refresh m_rd; drop a consumer stuck for TIMEOUT_MS. Returns false if dropped. */
	bool poll()
	{
		uint32_t rd = Env::ld(W_RD);
		uint64_t t = Env::now();
		if (rd != m_rd) { m_rd = rd; m_progress = t; return true; }
		if (m_wr != m_rd && (t - m_progress > (uint64_t)TIMEOUT_MS * Env::TICKS_PER_MS ||
				     Env::ld(W_HPS_MAGIC) != HPS_MAGIC)) {	/* stuck, or the consumer quit */
			m_drops++;
			Env::st(W_DROPS, m_drops);
			m_epoch++;
			new_epoch();
			return false;
		}
		return true;
	}

	bool pending() const { return m_active && m_wr != m_rd; }

	/* wait until the consumer has taken everything (or was dropped) */
	void drain()
	{
		if (!pending()) return;
		m_waits++;
		Env::st(W_WAITS, m_waits);
		while (m_active && m_wr != m_rd) {
			if (!poll()) return;
			if (m_wr != m_rd) Env::idle();
		}
	}

	void put(uint32_t off, uint32_t val)
	{
		if (m_wr == m_rd) m_progress = Env::now();	/* first pending entry: start the timeout */
		while (m_active && m_wr - m_rd >= ENTRIES) {	/* full */
			if (!poll()) return;
			if (m_wr - m_rd >= ENTRIES) Env::idle();
		}
		if (!m_active) return;
		uint32_t w = W_ENTRIES + 2 * (m_wr % ENTRIES);
		Env::st(w, off);
		Env::st(w + 1, val);
		m_wr++;
		Env::mb();
		Env::st(W_WR, m_wr);
		m_fwd++;
	}

	void push_2d()
	{
		uint32_t n;
		const uint32_t *t = k2d(n);
		for (uint32_t i = 0; i < n; i++)
			if (m_dirty2d & (1u << i)) put(t[i], m_shadow[t[i] >> 2]);
		m_dirty2d = 0;
	}

	/* consumer just acked: replay the shadow (the 2D state, then the 3D state, no triggers) */
	void activate()
	{
		m_active = true;
		m_wr = m_rd = 0;
		Env::st(W_ACTIVE, 1);
		uint32_t n;
		k2d(n);
		m_dirty2d = 0;
		for (uint32_t i = 0; i < n; i++) m_dirty2d |= 1u << i;
		push_2d();
		for (uint32_t o = 0; o < 0x800; o += 4) {
			if (!is_3d(o) || !(m_written[o >> 7] & (1u << ((o >> 2) & 31)))) continue;
			if (o >= O_DUP_FIRST && o <= O_ONE_OVER_AREA_UC) continue;	/* duplicates and the trigger */
			put(o, m_shadow[o >> 2]);
		}
	}

	void shadow_set(uint32_t off, uint32_t v)
	{
		m_shadow[off >> 2] = v;
		m_written[off >> 7] |= 1u << ((off >> 2) & 31);
		uint32_t n;
		const uint32_t *t = k2d(n);
		for (uint32_t i = 0; i < n; i++)
			if (t[i] == off) m_dirty2d |= 1u << i;
	}

	/* ---- guest accesses (pa in the PCI window; data as the bus carries it) ---- */
	void before_write(uint32_t pa)
	{
		if (!pending()) return;
		uint32_t off, c = classify(pa, off);
		if (c == FB || (c == REG && needs_drain(off))) drain();
	}

	void after_write(uint32_t pa, uint32_t data, int size)
	{
		uint32_t off;
		if (classify(pa, off) != REG) return;
		uint32_t o = off & 0x7FCu;
		if (!forwarded(o)) return;
		uint32_t v;
		if (size == 4 && !(off & 3)) {
			v = bswap32(data);
		} else {			/* merge the written lanes into the shadow */
			v = m_shadow[o >> 2];
			for (int i = 0; i < size && i < 4; i++) {
				uint32_t ln = ((off & 3) + i) & 3;
				v = (v & ~(0xFFu << (8 * ln))) | (((data >> (8 * (size - 1 - i))) & 0xFFu) << (8 * ln));
			}
		}
		switch (o) {			/* the scissor aliases, split as the card does */
		case O_SC_LEFT_RIGHT:
			shadow_set(O_SC_LEFT, v & 0x1FFFu);
			shadow_set(O_SC_RIGHT, (v >> 16) & 0x1FFFu);
			return;
		case O_SC_TOP_BOTTOM:
			shadow_set(O_SC_TOP, v & 0x7FFFu);
			shadow_set(O_SC_BOTTOM, (v >> 16) & 0x7FFFu);
			return;
		default:
			shadow_set(o, v);
			break;
		}
		if (!is_3d(o)) return;
		if (!m_active) {
			if (!consumer_acked()) return;
			activate();		/* replays this write too (unless a trigger) */
			if (!m_active) return;
			if (o < O_DUP_FIRST || o > O_ONE_OVER_AREA_UC) { m_dirty2d = 0; return; }
		}
		if (m_dirty2d) push_2d();
		put(o, v);
	}

	void before_read(uint32_t pa)
	{
		if (!pending()) return;
		uint32_t off;
		if (classify(pa, off) == FB) drain();
	}

	/* GUI_STAT / FIFO_STAT while the ring is not drained: the HPS engine is busy */
	void after_read(uint32_t pa, int size, uint32_t &data)
	{
		if (!m_active || m_wr == m_rd) return;
		uint32_t off;
		if (classify(pa, off) != REG || size != 4 || (off & 3)) return;
		if (off != O_GUI_STAT && off != O_FIFO_STAT) return;
		poll();
		if (!m_active || m_wr == m_rd) return;
		uint32_t fill = m_wr - m_rd;
		uint32_t used16 = (fill * 16u + ENTRIES - 1) / ENTRIES;	/* 1..16 */
		uint32_t r = bswap32(data);
		if (off == O_GUI_STAT) {
			uint32_t used128 = (fill * 128u + ENTRIES - 1) / ENTRIES;
			uint32_t fr = (r >> 16) & 0xFF;
			fr = fr > used128 ? fr - used128 : 0;
			r = (r & ~0x00FF0000u) | (fr << 16) | 1u;
		} else {
			r |= (0xFFFF0000u >> used16) & 0xFFFFu;	/* bits 15 down */
		}
		data = bswap32(r);
		m_busy++;
		Env::st(W_BUSY, m_busy);
	}
};

/*
 * Consumer side (HPS daemon, tests). Env: ld, st as above, and mb(): a full
 * barrier that also completes the engine's VRAM stores (dsb on the HPS).
 * Engine: reset(), write(off, val).
 */
template <class Env, class Engine>
struct Consumer {
	uint32_t m_epoch, m_rd;
	bool     m_live;

	void init() { m_epoch = m_rd = 0; m_live = false; }

	/* One pass: take up to `max` entries. Returns the number taken. */
	uint32_t run(Engine &e, uint32_t max)
	{
		if (Env::ld(W_FW_MAGIC) != FW_MAGIC) return 0;
		uint32_t ep = Env::ld(W_FW_EPOCH);
		if (!m_live || ep != m_epoch) {		/* new firmware epoch: start over, then ack */
			e.reset();
			m_rd = 0;
			Env::st(W_RD, 0);
			Env::mb();
			Env::st(W_HPS_EPOCH, ep);
			Env::mb();
			Env::st(W_HPS_MAGIC, HPS_MAGIC);
			Env::mb();
			m_epoch = ep;
			m_live = true;
			return 0;
		}
		uint32_t wr = Env::ld(W_WR);
		Env::mb();				/* entries after WR */
		uint32_t n = 0;
		while (m_rd != wr && n < max) {
			uint32_t w = W_ENTRIES + 2 * (m_rd % ENTRIES);
			e.write(Env::ld(w), Env::ld(w + 1));
			m_rd++;
			n++;
		}
		if (n) {
			Env::mb();			/* pixels in DDR before RD says so */
			Env::st(W_RD, m_rd);
		}
		return n;
	}

	/* stop: the firmware stops forwarding (drops us after TIMEOUT_MS if it is waiting) */
	void quit() { Env::st(W_HPS_MAGIC, 0); Env::mb(); m_live = false; }
};

}	/* namespace r3dcap */

#endif

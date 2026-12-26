/*
 * MacG3 — ATI 3D Rage Pro: HPS 3D engine front end (docs/ragepro_3d.md §8)
 * sim/ragepro/ragepro_3d_engine.h
 *
 * The consumer side of the HPS drawing path: it takes the stream of card
 * register writes that the capture path forwards (offset, value), keeps
 * the register state the 3D engine needs, decodes the setup-engine
 * registers with RagePro3D and draws each started triangle into VRAM with
 * r3d_draw_tri. The same class runs in the C++ model's tests and in the
 * HPS daemon.
 *
 * Stream contract: `off` is the model's MM byte offset (block 0 =
 * 0x000-0x3FF, block 1 = 0x400-0x7FF; Mesa/BAR2 offsets XOR 0x400), `val`
 * the register value (as the register file holds it; the capture path
 * undoes the guest's byte order). Full-dword writes only. The forwarded
 * set: every 3D register (RagePro3D::is_3d_reg) and the 2D state a 3D
 * triangle uses: CRTC_H_TOTAL_DISP (display width = pitch 0), DST_OFF_PITCH, DP_PIX_WIDTH, DP_FRGD_CLR (fog colour),
 * SC_LEFT / SC_RIGHT / SC_TOP / SC_BOTTOM and their write aliases
 * SC_LEFT_RIGHT / SC_TOP_BOTTOM (split here, as the card does).
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#pragma once

#include <cstdint>
#include "ragepro_3d.h"
#include "ragepro_3d_draw.h"

class R3DEngine {
public:
    R3DEngine(uint8_t *vram, uint32_t vram_sz, uint32_t disp_width);
    void reset();

    /* One forwarded register write. Returns true if it started a triangle. */
    bool write(uint32_t off, uint32_t val);

    /* Is `off` part of the forwarded set (what the capture path sends)? */
    static bool forwarded(uint32_t off);

    void set_disp_width(uint32_t w) { m_disp_width = w; }
    const R3DStats &stats() const { return m_stats; }
    uint32_t reg(uint32_t off) const { return m_regs[(off & 0x7FCu) >> 2]; }

private:
    uint8_t   *m_vram;
    uint32_t   m_vram_sz, m_disp_width;
    uint32_t   m_regs[512];
    RagePro3D  m_dec;
    R3DStats   m_stats;
};

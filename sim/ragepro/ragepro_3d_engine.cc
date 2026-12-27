/*
 * MacG3 — ATI 3D Rage Pro: HPS 3D engine front end
 * sim/ragepro/ragepro_3d_engine.cc — see ragepro_3d_engine.h.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#include "ragepro_3d_engine.h"
#include <cstring>

/* 2D state registers (model MM offsets, ragepro.h) */
enum : uint32_t {
    E_CRTC_H_TOTAL_DISP = 0x000, E_DST_OFF_PITCH = 0x100, E_SC_LEFT = 0x2A0, E_SC_RIGHT = 0x2A4, E_SC_LEFT_RIGHT = 0x2A8,
    E_SC_TOP = 0x2AC, E_SC_BOTTOM = 0x2B0, E_SC_TOP_BOTTOM = 0x2B4, E_DP_FRGD_CLR = 0x2C4,
    E_DP_PIX_WIDTH = 0x2D0,
};

R3DEngine::R3DEngine(uint8_t *vram, uint32_t vram_sz, uint32_t disp_width)
    : m_vram(vram), m_vram_sz(vram_sz), m_disp_width(disp_width)
{
    reset();
}

void R3DEngine::reset()
{
    memset(m_regs, 0, sizeof m_regs);
    m_regs[E_SC_RIGHT >> 2] = 4095;         /* the card's reset scissors (ragepro.cc) */
    m_regs[E_SC_BOTTOM >> 2] = 16383;
    m_dec.reset();
    memset(&m_stats, 0, sizeof m_stats);
}

bool R3DEngine::forwarded(uint32_t off)
{
    off &= 0x7FCu;
    switch (off) {
    case E_CRTC_H_TOTAL_DISP: case E_DST_OFF_PITCH: case E_SC_LEFT: case E_SC_RIGHT: case E_SC_LEFT_RIGHT:
    case E_SC_TOP: case E_SC_BOTTOM: case E_SC_TOP_BOTTOM: case E_DP_FRGD_CLR: case E_DP_PIX_WIDTH:
        return true;
    default:
        return RagePro3D::is_3d_reg(off);
    }
}

bool R3DEngine::write(uint32_t off, uint32_t val)
{
    off &= 0x7FCu;
    switch (off) {
    case E_CRTC_H_TOTAL_DISP:               /* display width (pitch 0), as the card's default pitch */
        m_disp_width = (((val >> 16) & 0xFFu) + 1) * 8;
        break;
    case E_SC_LEFT_RIGHT:
        m_regs[E_SC_LEFT >> 2] = val & 0x1FFFu;
        m_regs[E_SC_RIGHT >> 2] = (val >> 16) & 0x1FFFu;
        break;
    case E_SC_TOP_BOTTOM:
        m_regs[E_SC_TOP >> 2] = val & 0x7FFFu;
        m_regs[E_SC_BOTTOM >> 2] = (val >> 16) & 0x7FFFu;
        break;
    default:
        break;
    }
    m_regs[off >> 2] = val;
    const size_t before = m_dec.tris().size();
    m_dec.write(off, val, m_regs);
    if (m_dec.tris().size() == before) return false;
    r3d_draw_tri(m_dec.tris().back(), m_vram, m_vram_sz, m_disp_width, &m_stats);
    m_dec.clear_tris();
    return true;
}

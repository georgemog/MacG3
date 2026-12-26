/*
 * MacG3 — ATI 3D Rage Pro software model, 3D register block (Phase 5b step 1)
 * sim/ragepro/ragepro_3d.cc — see ragepro_3d.h and docs/phase5b.md.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#include "ragepro_3d.h"
#include <cstring>

void RagePro3D::reset()
{
    memset(m_v, 0, sizeof m_v);
    memset(&m_st, 0, sizeof m_st);
    m_tris.clear();
    m_triggers = 0;
}

static float as_float(uint32_t v)
{
    float f;
    memcpy(&f, &v, 4);
    return f;
}

void RagePro3D::decode(Vertex3D &v)
{
    v.s = as_float(v.raw[V3_S]);
    v.t = as_float(v.raw[V3_T]);
    v.w = as_float(v.raw[V3_W]);
    v.x4 = (int16_t)(v.raw[V3_X_Y] >> 16);
    v.y4 = (int16_t)(v.raw[V3_X_Y] & 0xFFFFu);
    v.z = v.raw[V3_Z];
    v.a = v.raw[V3_ARGB] >> 24; v.r = v.raw[V3_ARGB] >> 16; v.g = v.raw[V3_ARGB] >> 8; v.b = v.raw[V3_ARGB];
    uint32_t sp = v.raw[V3_SPEC_ARGB];
    v.sa = sp >> 24; v.sr = sp >> 16; v.sg = sp >> 8; v.sb = sp;
}

void RagePro3D::set_slot(int vtx, int slot, uint32_t val)
{
    m_v[vtx].raw[slot] = val;
    decode(m_v[vtx]);
}

bool RagePro3D::is_3d_reg(uint32_t off)
{
    off &= ~3u;
    switch (off) {
    case R3_Z_OFF_PITCH: case R3_Z_CNTL: case R3_ALPHA_TST_CNTL:
    case R3_SCALE_3D_CNTL: case R3_TEX_PALETTE_INDEX: case R3_STW_EXP:
    case R3_TEX_SIZE_PITCH: case R3_TEX_CNTL: case R3_SECONDARY_TEX_OFF:
    case R3_TEX_PALETTE: case R3_ONE_OVER_AREA_UC: case R3_SETUP_CNTL:
        return true;
    default:
        break;
    }
    if (off >= R3_TEX_0_OFF && off <= R3_TEX_10_OFF) return true;
    if (off >= R3_VERTEX_1_S && off <= R3_DUP_LAST) return true;      /* 0x190-0x1BF */
    if (off >= R3_VERTEX_1_SEC_S && off <= R3_VERTEX_2_SEC_W) return true;
    return false;
}

void RagePro3D::trigger(uint32_t ooa, bool uc, const uint32_t *regs)
{
    m_triggers++;
    if (m_st.setup_cntl & (SETUP_DONT_START_TRI | SETUP_DONT_START_ANY)) return;
    Tri3D t;
    for (int i = 0; i < 3; i++) t.v[i] = m_v[i];
    t.one_over_area = as_float(ooa);
    t.uc = uc;
    t.st = m_st;
    if (regs) {
        t.st.dst_off_pitch = regs[0x100 >> 2];
        t.st.dp_pix_width  = regs[0x2D0 >> 2];
        /* the combined SC_LEFT_RIGHT / SC_TOP_BOTTOM are write aliases: the
         * model keeps the four edges in SC_LEFT/RIGHT/TOP/BOTTOM */
        t.st.sc_left_right = (regs[0x2A0 >> 2] & 0xFFFFu) | (regs[0x2A4 >> 2] << 16);
        t.st.sc_top_bottom = (regs[0x2AC >> 2] & 0xFFFFu) | (regs[0x2B0 >> 2] << 16);
        t.st.fog_clr       = regs[R3_DP_FOG_CLR >> 2];
    }
    m_tris.push_back(t);
}

bool RagePro3D::write(uint32_t off, uint32_t val, const uint32_t *regs)
{
    off &= ~3u;
    if (!is_3d_reg(off)) return false;

    /* vertex windows: 3 x 8 dwords, slot 7 = ONE_OVER_AREA (stored only) */
    if (off >= R3_VERTEX_1_S && off < R3_VERTEX_3_SEC_S) {
        uint32_t i = (off - R3_VERTEX_1_S) >> 2;
        set_slot(i >> 3, i & 7, val);
        return true;
    }
    if (off >= R3_VERTEX_3_SEC_S && off < R3_DUP_FIRST) return true;   /* secondary STW (2nd texture): stored by the caller */
    if (off >= R3_DUP_FIRST && off <= R3_DUP_LAST) {
        /* idx 0x1AB..0x1BF: V1..V3 S,T,W (3 each), then SPEC, Z, ARGB, X_Y (one per vertex) */
        uint32_t i = ((off - R3_DUP_FIRST) >> 2);
        if (i < 9) set_slot(i / 3, V3_S + (i % 3), val);
        else {
            static const int slot[4] = { V3_SPEC_ARGB, V3_Z, V3_ARGB, V3_X_Y };
            i -= 9;
            set_slot(i % 3, slot[i / 3], val);
        }
        return true;
    }
    if (off >= R3_TEX_0_OFF && off <= R3_TEX_10_OFF) { m_st.tex_off[(off - R3_TEX_0_OFF) >> 2] = val; return true; }
    switch (off) {
    case R3_ONE_OVER_AREA_UC: trigger(val, true, regs); break;
    case R3_SETUP_CNTL:       m_st.setup_cntl = val; break;
    case R3_SCALE_3D_CNTL:    m_st.scale_3d_cntl = val; break;
    case R3_TEX_CNTL:         m_st.tex_cntl = val; break;
    case R3_TEX_SIZE_PITCH:   m_st.tex_size_pitch = val; break;
    case R3_SECONDARY_TEX_OFF: m_st.secondary_tex_off = val; break;
    case R3_Z_CNTL:           m_st.z_cntl = val; break;
    case R3_Z_OFF_PITCH:      m_st.z_off_pitch = val; break;
    case R3_ALPHA_TST_CNTL:   m_st.alpha_tst_cntl = val; break;
    default: break;           /* palette, STW_EXP, secondary: stored by the caller */
    }
    return true;
}

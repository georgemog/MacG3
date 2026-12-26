/*
 * MacG3 — ATI 3D Rage Pro software model, 3D register block (Phase 5b step 1)
 * sim/ragepro/ragepro_3d.h
 *
 * Decodes and stores the Rage Pro 3D engine registers the Mac OS ATI drivers
 * use (docs/phase5b.md section 2): the setup-engine vertex registers
 * (VERTEX_n_{S,T,W,SPEC_ARGB,Z,ARGB,X_Y}, their duplicate windows), the
 * triangle triggers ONE_OVER_AREA / ONE_OVER_AREA_UC, SETUP_CNTL, and the
 * pixel-pipe state SCALE_3D_CNTL, TEX_CNTL, TEX_SIZE_PITCH, TEX_n_OFF,
 * Z_CNTL, Z_OFF_PITCH, ALPHA_TST_CNTL, DP_FOG_CLR. A trigger that the
 * hardware would start (SETUP_CNTL DONT_START_TRI / DONT_START_ANY clear)
 * appends one Tri3D (three vertices + the state at the trigger) to tris().
 * Nothing is drawn yet: this is the register contract the RTL setup engine
 * will be checked against.
 *
 * Register offsets are the model's MM byte offsets (block 0 = 0x000-0x3FF,
 * block 1 = 0x400-0x7FF, i.e. dword index * 4), the same as ragepro.h.
 * Field layouts: XFree86/Mesa mach64 sources (mach64_reg.h, mach64_tris.c),
 * register names: atiregs.h. No ATI RRG text for the 3D chapter was at hand.
 *
 * Off by default: RagePro forwards register writes here only when
 * RagePro::set_3d(true) (or MACG3_RAGEPRO_3D=1 in the environment at init)
 * selects it, so the 2D card's behaviour is unchanged.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#pragma once

#include <cstdint>
#include <vector>

/* ---- 3D register MM byte offsets (index * 4) ---- */
#define R3_Z_OFF_PITCH          0x0148  /* idx 0x52 */
#define R3_Z_CNTL               0x014C  /* idx 0x53 */
#define R3_ALPHA_TST_CNTL       0x0150  /* idx 0x54 */
#define R3_TEX_0_OFF            0x01C0  /* idx 0x70..0x7A: TEX_0_OFF..TEX_10_OFF (mip levels) */
#define R3_TEX_10_OFF           0x01E8
#define R3_SCALE_3D_CNTL        0x01FC  /* idx 0x7F */
#define R3_DP_FOG_CLR           0x02C4  /* idx 0xB1, = DP_FRGD_CLR */
#define R3_TEX_PALETTE_INDEX    0x0340  /* idx 0xD0 */
#define R3_STW_EXP              0x0344  /* idx 0xD1 */
#define R3_TEX_SIZE_PITCH       0x0370  /* idx 0xDC */
#define R3_TEX_CNTL             0x0374  /* idx 0xDD */
#define R3_SECONDARY_TEX_OFF    0x0378  /* idx 0xDE */
#define R3_TEX_PALETTE          0x037C  /* idx 0xDF */
/* setup engine, block 1 */
#define R3_VERTEX_1_S           0x0640  /* idx 0x190: S T W SPEC_ARGB Z ARGB X_Y ONE_OVER_AREA */
#define R3_VERTEX_2_S           0x0660  /* idx 0x198 */
#define R3_VERTEX_3_S           0x0680  /* idx 0x1A0 */
#define R3_VERTEX_3_SEC_S       0x06A0  /* idx 0x1A8..0x1AA: VERTEX_3_SECONDARY_S/T/W */
#define R3_DUP_FIRST            0x06AC  /* idx 0x1AB..0x1BF: grouped duplicates (S T W / SPEC / Z / ARGB / X_Y) */
#define R3_DUP_LAST             0x06FC
#define R3_ONE_OVER_AREA_UC     0x0700  /* idx 0x1C0 */
#define R3_SETUP_CNTL           0x0704  /* idx 0x1C1 */
#define R3_VERTEX_1_SEC_S       0x0728  /* idx 0x1CA..0x1CF: VERTEX_1/2_SECONDARY_S/T/W */
#define R3_VERTEX_2_SEC_W       0x073C

/* vertex register slots within one 8-dword vertex window */
enum { V3_S, V3_T, V3_W, V3_SPEC_ARGB, V3_Z, V3_ARGB, V3_X_Y, V3_OOA };

/* SETUP_CNTL */
#define SETUP_DONT_START_TRI    0x00000001u
#define SETUP_DONT_START_ANY    0x00000004u
#define SETUP_FLAT_SHADE(v)     (((v) >> 3) & 3u)     /* 0 off (Gouraud), 1..3 vertex n */
#define SETUP_SOLID_MODE        0x00000020u
#define SETUP_LOG_MAX_INC_ADJ   0x00000040u
#define SETUP_CONTINUE          0x80000000u

/* SCALE_3D_CNTL */
#define S3D_DITHER_EN           0x00000004u
#define S3D_FCN(v)              (((v) >> 6) & 3u)     /* 0 nop, 1 scale, 2 texture, 3 shade */
#define S3D_ALPHA_FOG(v)        (((v) >> 11) & 3u)    /* 0 off, 1 alpha, 2 fog */
#define S3D_BLEND_SRC(v)        (((v) >> 16) & 7u)
#define S3D_BLEND_DST(v)        (((v) >> 19) & 7u)
#define S3D_TEX_LIGHT(v)        (((v) >> 22) & 3u)    /* 0 replace, 1 modulate, 2 alpha decal */
#define S3D_BILINEAR            0x02000000u
#define S3D_TEX_MAP_AEN         0x40000000u

/* Z_CNTL */
#define Z3_EN                   0x00000001u
#define Z3_TEST(v)              (((v) >> 4) & 7u)     /* never < <= == >= > != always */
#define Z3_MASK_EN              0x00000100u           /* Z write enable */

/* ALPHA_TST_CNTL */
#define AT3_EN                  0x00000001u
#define AT3_TEST(v)             (((v) >> 4) & 7u)
#define AT3_REF(v)              (((v) >> 16) & 0xFFu)

struct Vertex3D {
    uint32_t raw[8];            /* the register words as written, slot V3_* */
    /* decoded */
    float    s, t, w;           /* IEEE single as written (S,T premultiplied by W in TEX_ST_MULT_W mode) */
    int32_t  x4, y4;            /* X_Y: signed 14.2 fixed, X in [31:16], Y in [15:0] */
    uint32_t z;                 /* Z: unsigned 16.15 (Mesa writes depth16 << 15) */
    uint8_t  a, r, g, b;        /* ARGB 8888 */
    uint8_t  sa, sr, sg, sb;    /* SPEC_ARGB: specular RGB, A = fog factor */
};

struct State3D {
    uint32_t setup_cntl;
    uint32_t scale_3d_cntl;
    uint32_t tex_cntl;
    uint32_t tex_size_pitch;
    uint32_t tex_off[11];
    uint32_t secondary_tex_off;
    uint32_t z_cntl, z_off_pitch;
    uint32_t alpha_tst_cntl;
    uint32_t fog_clr;
    uint32_t dst_off_pitch;     /* the 2D destination the 3D engine draws into */
    uint32_t dp_pix_width;
    uint32_t sc_left_right, sc_top_bottom;
};

struct Tri3D {
    Vertex3D v[3];
    float    one_over_area;
    bool     uc;                /* triggered by ONE_OVER_AREA_UC */
    State3D  st;
};

class RagePro3D {
public:
    RagePro3D() { reset(); }
    void reset();

    /* A full-dword register write at MM byte offset `off`. Returns true
     * when the offset belongs to the 3D block (it is decoded/stored here;
     * the caller still keeps its own register file copy). `regs` is the
     * caller's register file (512 dwords) for the 2D state latched at a
     * trigger (DST_OFF_PITCH, DP_PIX_WIDTH, scissors). */
    bool write(uint32_t off, uint32_t val, const uint32_t *regs);

    /* Offset belongs to the 3D register set (decoded here). */
    static bool is_3d_reg(uint32_t off);

    const Vertex3D &vertex(int n) const { return m_v[n]; }
    const State3D  &state() const { return m_st; }
    const std::vector<Tri3D> &tris() const { return m_tris; }
    void clear_tris() { m_tris.clear(); }
    uint64_t triggers() const { return m_triggers; }      /* incl. suppressed ones */

    static void decode(Vertex3D &v);

private:
    Vertex3D m_v[3];
    State3D  m_st;
    std::vector<Tri3D> m_tris;
    uint64_t m_triggers;

    void set_slot(int vtx, int slot, uint32_t val);
    void trigger(uint32_t ooa, bool uc, const uint32_t *regs);
};

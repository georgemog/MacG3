/*
 * MacG3 — ATI 3D Rage Pro: software triangle rasteriser
 * sim/ragepro/ragepro_3d_draw.cc — see ragepro_3d_draw.h.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#include "ragepro_3d_draw.h"

namespace {

struct Plane {              /* value(px, py) = base + dx * px + dy * py, pixel units, fixed point */
    int64_t base, dx, dy;
};

/* Plane through the three vertex values a[i] (scaled by `one`), from the
 * edge-function weights: value = sum(E_i * a_i) / area2. Evaluated at
 * pixel (x, y) by the caller as base + x*dx + y*dy. Vertex positions in
 * quarter pixels; pixel centre (x, y) = (4x+2, 4y+2). */
Plane make_plane(const int32_t vx[3], const int32_t vy[3], const double a[3], double one)
{
    const double x0 = vx[0], y0 = vy[0];
    const double x1 = vx[1] - x0, y1 = vy[1] - y0, x2 = vx[2] - x0, y2 = vy[2] - y0;
    const double d1 = a[1] - a[0], d2 = a[2] - a[0];
    const double area = x1 * y2 - x2 * y1;
    /* gradients per quarter pixel */
    const double gx = (d1 * y2 - d2 * y1) / area;
    const double gy = (d2 * x1 - d1 * x2) / area;
    /* value at pixel centre (0,0) = quarter coords (2, 2) */
    const double v00 = a[0] + gx * (2 - x0) + gy * (2 - y0);
    Plane p;
    p.base = (int64_t)(v00 * one + (v00 >= 0 ? 0.5 : -0.5));
    p.dx = (int64_t)(gx * 4 * one + (gx >= 0 ? 0.5 : -0.5));
    p.dy = (int64_t)(gy * 4 * one + (gy >= 0 ? 0.5 : -0.5));
    return p;
}

inline int clamp8(int64_t v16)
{
    int64_t v = v16 >> 16;
    return v < 0 ? 0 : v > 255 ? 255 : (int)v;
}

inline bool ztest(uint32_t fn, uint32_t z, uint32_t zb)
{
    switch (fn) {
    case 0: return false;
    case 1: return z < zb;
    case 2: return z <= zb;
    case 3: return z == zb;
    case 4: return z >= zb;
    case 5: return z > zb;
    case 6: return z != zb;
    default: return true;
    }
}

} // namespace

uint32_t r3d_draw_tri(const Tri3D &t, uint8_t *vram, uint32_t vram_sz, uint32_t disp_width, R3DStats *stats)
{
    const State3D &st = t.st;

    /* destination format */
    uint32_t bpp;
    const uint32_t fmt = st.dp_pix_width & 0xFu;
    switch (fmt) {
    case 2: bpp = 1; break;
    case 3: case 4: bpp = 2; break;
    case 6: bpp = 4; break;
    default: return 0;
    }
    uint32_t dpitch = ((st.dst_off_pitch >> 22) & 0x3FFu) * 8u;
    if (!dpitch) dpitch = disp_width;
    const uint32_t dbase = (st.dst_off_pitch & 0xFFFFFu) * 8u;
    const bool zen = (st.z_cntl & Z3_EN) != 0;
    const uint32_t zfn = Z3_TEST(st.z_cntl);
    const bool zwr = (st.z_cntl & Z3_MASK_EN) != 0;
    uint32_t zpitch = ((st.z_off_pitch >> 22) & 0x3FFu) * 8u;
    if (!zpitch) zpitch = disp_width;
    const uint32_t zbase = (st.z_off_pitch & 0xFFFFFu) * 8u;

    /* vertices, counter-clockwise in edge-function sense (area > 0) */
    int32_t vx[3], vy[3];
    int order[3] = { 0, 1, 2 };
    for (int i = 0; i < 3; i++) { vx[i] = t.v[i].x4; vy[i] = t.v[i].y4; }
    int64_t area = (int64_t)(vx[1] - vx[0]) * (vy[2] - vy[0]) - (int64_t)(vx[2] - vx[0]) * (vy[1] - vy[0]);
    if (area == 0) return 0;
    if (area < 0) {
        order[1] = 2; order[2] = 1;
        int32_t tx = vx[1], ty = vy[1];
        vx[1] = vx[2]; vy[1] = vy[2]; vx[2] = tx; vy[2] = ty;
        area = -area;
    }

    /* bounding box in pixels (centre 4x+2 inside [min, max]) */
    int32_t minx = vx[0], maxx = vx[0], miny = vy[0], maxy = vy[0];
    for (int i = 1; i < 3; i++) {
        if (vx[i] < minx) minx = vx[i];
        if (vx[i] > maxx) maxx = vx[i];
        if (vy[i] < miny) miny = vy[i];
        if (vy[i] > maxy) maxy = vy[i];
    }
    /* first pixel with 4x+2 >= min: x >= (min-2)/4 rounded up */
    auto ceil_div4 = [](int32_t v) { return v >= 0 ? (v + 3) / 4 : -((-v) / 4); };
    auto floor_div4 = [](int32_t v) { return v >= 0 ? v / 4 : -((-v + 3) / 4); };
    int32_t x0 = ceil_div4(minx - 2), x1 = floor_div4(maxx - 2);
    int32_t y0 = ceil_div4(miny - 2), y1 = floor_div4(maxy - 2);
    const int32_t scl = st.sc_left_right & 0x1FFFu, scr = (st.sc_left_right >> 16) & 0x1FFFu;
    const int32_t sct = st.sc_top_bottom & 0x7FFFu, scb = (st.sc_top_bottom >> 16) & 0x7FFFu;
    if (x0 < scl) x0 = scl;
    if (x1 > scr) x1 = scr;
    if (y0 < sct) y0 = sct;
    if (y1 > scb) y1 = scb;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x0 > x1 || y0 > y1) return 0;

    /* edge functions E_i (edge opposite vertex i: a = v[(i+1)%3] -> b = v[(i+2)%3]):
     * E(p) = dx*(py - ay) - dy*(px - ax); inside: E >= 0, E == 0 only on a
     * top or left edge (dy < 0, or dy == 0 and dx > 0) */
    int64_t e_row[3], e_sx[3], e_sy[3];
    for (int i = 0; i < 3; i++) {
        const int a = (i + 1) % 3, b = (i + 2) % 3;
        const int64_t dx = vx[b] - vx[a], dy = vy[b] - vy[a];
        const bool tl = dy < 0 || (dy == 0 && dx > 0);
        const int64_t px = 4 * (int64_t)x0 + 2, py = 4 * (int64_t)y0 + 2;
        e_row[i] = dx * (py - vy[a]) - dy * (px - vx[a]) - (tl ? 0 : 1);
        e_sx[i] = -dy * 4;
        e_sy[i] = dx * 4;
    }

    /* attribute planes (in the reordered vertex order) */
    const Vertex3D *v[3] = { &t.v[order[0]], &t.v[order[1]], &t.v[order[2]] };
    const uint32_t flat = SETUP_FLAT_SHADE(st.setup_cntl);
    Plane pc[4];            /* A R G B, 16.16 */
    for (int c = 0; c < 4; c++) {
        double a[3];
        for (int i = 0; i < 3; i++) {
            const Vertex3D *s = flat ? &t.v[flat - 1] : v[i];
            a[i] = c == 0 ? s->a : c == 1 ? s->r : c == 2 ? s->g : s->b;
        }
        pc[c] = make_plane(vx, vy, a, 65536.0);
    }
    Plane pz;
    {
        double a[3];
        for (int i = 0; i < 3; i++) a[i] = (double)(v[i]->z >> 15);
        pz = make_plane(vx, vy, a, 4096.0);
    }

    uint32_t written = 0;
    uint64_t covered = 0;
    for (int32_t y = y0; y <= y1; y++) {
        int64_t e0 = e_row[0], e1 = e_row[1], e2 = e_row[2];
        int64_t ca = pc[0].base + pc[0].dx * x0 + pc[0].dy * y;
        int64_t cr = pc[1].base + pc[1].dx * x0 + pc[1].dy * y;
        int64_t cg = pc[2].base + pc[2].dx * x0 + pc[2].dy * y;
        int64_t cb = pc[3].base + pc[3].dx * x0 + pc[3].dy * y;
        int64_t zz = pz.base + pz.dx * x0 + pz.dy * y;
        const uint32_t drow = dbase + (uint32_t)y * dpitch * bpp;
        const uint32_t zrow = zbase + (uint32_t)y * zpitch * 2u;
        for (int32_t x = x0; x <= x1; x++) {
            if ((e0 | e1 | e2) >= 0) {
                covered++;
                bool pass = true;
                uint32_t za = 0, zv = 0;
                if (zen) {
                    za = zrow + (uint32_t)x * 2u;
                    zv = zz < 0 ? 0u : (zz >> 12) > 0xFFFF ? 0xFFFFu : (uint32_t)(zz >> 12);
                    if (za + 2 > vram_sz) pass = false;
                    else pass = ztest(zfn, zv, (uint32_t)vram[za] | (uint32_t)vram[za + 1] << 8);
                }
                const uint32_t da = drow + (uint32_t)x * bpp;
                if (pass && da + bpp <= vram_sz) {
                    const int A = clamp8(ca), R = clamp8(cr), G = clamp8(cg), B = clamp8(cb);
                    uint8_t *d = vram + da;
                    switch (fmt) {
                    case 2: d[0] = (uint8_t)((R & 0xE0) | ((G >> 3) & 0x1C) | (B >> 6)); break;
                    case 3: { uint32_t p = ((A >> 7) << 15) | ((R >> 3) << 10) | ((G >> 3) << 5) | (B >> 3);
                              d[0] = (uint8_t)p; d[1] = (uint8_t)(p >> 8); break; }
                    case 4: { uint32_t p = ((R >> 3) << 11) | ((G >> 2) << 5) | (B >> 3);
                              d[0] = (uint8_t)p; d[1] = (uint8_t)(p >> 8); break; }
                    default: d[0] = (uint8_t)B; d[1] = (uint8_t)G; d[2] = (uint8_t)R; d[3] = (uint8_t)A; break;
                    }
                    if (zen && zwr) { vram[za] = (uint8_t)zv; vram[za + 1] = (uint8_t)(zv >> 8); }
                    written++;
                }
            }
            e0 += e_sx[0]; e1 += e_sx[1]; e2 += e_sx[2];
            ca += pc[0].dx; cr += pc[1].dx; cg += pc[2].dx; cb += pc[3].dx; zz += pz.dx;
        }
        e_row[0] += e_sy[0]; e_row[1] += e_sy[1]; e_row[2] += e_sy[2];
    }
    if (stats) { stats->tris++; stats->covered += covered; stats->written += written; }
    return written;
}

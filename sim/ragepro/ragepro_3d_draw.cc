/*
 * MacG3 — ATI 3D Rage Pro: software triangle rasteriser
 * sim/ragepro/ragepro_3d_draw.cc — see ragepro_3d_draw.h.
 *
 * Per row, the covered span [xs, xe] is solved exactly from the three edge
 * functions (64-bit, three divisions a row), so the pixel loop does no edge
 * tests; it steps 32-bit attribute accumulators started at xs (inside the
 * triangle, so they stay in range) and is instantiated per destination
 * format and Z mode. Written for the HPS (Cortex-A9): no 64-bit work and no
 * switches per pixel.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#include "ragepro_3d_draw.h"
#include <cstring>

namespace {

struct Plane {              /* value(x, y) = base + dx * x + dy * y at pixel centres, fixed point */
    int64_t base, dx, dy;
    int32_t at(int32_t x, int32_t y) const
    {
        int64_t v = base + dx * x + dy * y;
        return v > INT32_MAX ? INT32_MAX : v < INT32_MIN ? INT32_MIN : (int32_t)v;
    }
};

/* Plane through the three vertex values a[i] (scaled by `one`). Vertex
 * positions in quarter pixels; pixel centre (x, y) = (4x+2, 4y+2). */
Plane make_plane(const int32_t vx[3], const int32_t vy[3], const double a[3], double one)
{
    const double x0 = vx[0], y0 = vy[0];
    const double x1 = vx[1] - x0, y1 = vy[1] - y0, x2 = vx[2] - x0, y2 = vy[2] - y0;
    const double d1 = a[1] - a[0], d2 = a[2] - a[0];
    const double area = x1 * y2 - x2 * y1;
    const double gx = (d1 * y2 - d2 * y1) / area;          /* per quarter pixel */
    const double gy = (d2 * x1 - d1 * x2) / area;
    const double v00 = a[0] + gx * (2 - x0) + gy * (2 - y0);
    Plane p;
    p.base = (int64_t)(v00 * one + (v00 >= 0 ? 0.5 : -0.5));
    p.dx = (int64_t)(gx * 4 * one + (gx >= 0 ? 0.5 : -0.5));
    p.dy = (int64_t)(gy * 4 * one + (gy >= 0 ? 0.5 : -0.5));
    return p;
}

inline uint32_t clamp8(int32_t v16)
{
    int32_t v = v16 >> 16;
    return v < 0 ? 0u : v > 255 ? 255u : (uint32_t)v;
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

/* floor / ceil of a / b, b > 0 */
inline int64_t fdiv(int64_t a, int64_t b) { return a >= 0 ? a / b : -((-a + b - 1) / b); }
inline int64_t cdiv(int64_t a, int64_t b) { return a >= 0 ? (a + b - 1) / b : -((-a) / b); }

struct Span {               /* one row: pixels xs..xe, attributes at xs, Z/colour row addresses */
    uint8_t *vram;
    uint32_t vram_sz, drow, zrow;
    int32_t xs, xe;
    int32_t c[4], dc[4];    /* A R G B, 16.16 */
    int32_t z, dz;          /* 20.12 */
    uint32_t zfn;
    bool zwr;
};

/* Span buffers: the HPS maps VRAM uncached (strongly ordered through
 * /dev/mem), where every access is a bus transaction. So a span is drawn
 * in cached memory: the Z span is read with one memcpy (wide loads), the
 * pixels are formed here, and the colour is written back as runs of
 * passing pixels, the Z span with one memcpy. A failing pixel keeps its
 * old colour and Z. Not reentrant (one drawing thread). */
const int32_t SPAN_MAX = 8192;
uint8_t  g_cbuf[SPAN_MAX * 4];
uint16_t g_zbuf[SPAN_MAX];

template <int FMT, bool ZEN>
uint32_t span(const Span &s)
{
    const uint32_t bpp = FMT == 6 ? 4 : FMT == 2 ? 1 : 2;
    int32_t ca = s.c[0], cr = s.c[1], cg = s.c[2], cb = s.c[3], z = s.z;
    uint8_t *const v = s.vram;
    const uint32_t da = s.drow + (uint32_t)s.xs * bpp, za = s.zrow + (uint32_t)s.xs * 2u;
    /* pixels whose colour (and Z) bytes lie in VRAM: a prefix of the span */
    int32_t n = s.xe - s.xs + 1;
    if (n > SPAN_MAX) n = SPAN_MAX;
    if (da >= s.vram_sz) return 0;
    if ((uint32_t)n > (s.vram_sz - da) / bpp) n = (int32_t)((s.vram_sz - da) / bpp);
    if (ZEN) {
        if (za >= s.vram_sz) return 0;
        if ((uint32_t)n > (s.vram_sz - za) / 2u) n = (int32_t)((s.vram_sz - za) / 2u);
        memcpy(g_zbuf, v + za, (size_t)n * 2u);
    }
    uint32_t written = 0;
    int32_t run = -1;                   /* first pixel of the current run of passing pixels */
    for (int32_t i = 0; i < n; i++) {
        bool pass = true;
        if (ZEN) {
            const uint32_t zv = z < 0 ? 0u : (z >> 12) > 0xFFFF ? 0xFFFFu : (uint32_t)(z >> 12);
            pass = ztest(s.zfn, zv, g_zbuf[i]);
            if (pass && s.zwr) g_zbuf[i] = (uint16_t)zv;
        }
        if (pass) {
            const uint32_t R = clamp8(cr), G = clamp8(cg), B = clamp8(cb);
            if (FMT == 2) {
                g_cbuf[i] = (uint8_t)((R & 0xE0) | ((G >> 3) & 0x1C) | (B >> 6));
            } else if (FMT == 3) {
                const uint16_t p = (uint16_t)(((clamp8(ca) >> 7) << 15) | ((R >> 3) << 10) | ((G >> 3) << 5) | (B >> 3));
                memcpy(g_cbuf + 2 * i, &p, 2);      /* little-endian host (x86, ARM) = VRAM byte order */
            } else if (FMT == 4) {
                const uint16_t p = (uint16_t)(((R >> 3) << 11) | ((G >> 2) << 5) | (B >> 3));
                memcpy(g_cbuf + 2 * i, &p, 2);
            } else {
                const uint32_t p = (clamp8(ca) << 24) | (R << 16) | (G << 8) | B;
                memcpy(g_cbuf + 4 * i, &p, 4);
            }
            if (run < 0) run = i;
            written++;
        } else if (run >= 0) {
            memcpy(v + da + (uint32_t)run * bpp, g_cbuf + (uint32_t)run * bpp, (size_t)(i - run) * bpp);
            run = -1;
        }
        ca += s.dc[0]; cr += s.dc[1]; cg += s.dc[2]; cb += s.dc[3]; z += s.dz;
    }
    if (run >= 0) memcpy(v + da + (uint32_t)run * bpp, g_cbuf + (uint32_t)run * bpp, (size_t)(n - run) * bpp);
    if (ZEN && s.zwr && written) memcpy(v + za, g_zbuf, (size_t)n * 2u);
    return written;
}

typedef uint32_t (*SpanFn)(const Span &);

SpanFn pick(uint32_t fmt, bool zen)
{
    switch (fmt) {
    case 2: return zen ? span<2, true> : span<2, false>;
    case 3: return zen ? span<3, true> : span<3, false>;
    case 4: return zen ? span<4, true> : span<4, false>;
    case 6: return zen ? span<6, true> : span<6, false>;
    default: return nullptr;
    }
}

} // namespace

uint32_t r3d_draw_tri(const Tri3D &t, uint8_t *vram, uint32_t vram_sz, uint32_t disp_width, R3DStats *stats)
{
    const State3D &st = t.st;

    const uint32_t fmt = st.dp_pix_width & 0xFu;
    const bool zen = (st.z_cntl & Z3_EN) != 0;
    const SpanFn fn = pick(fmt, zen);
    if (!fn) return 0;
    const uint32_t bpp = fmt == 6 ? 4 : fmt == 2 ? 1 : 2;
    uint32_t dpitch = ((st.dst_off_pitch >> 22) & 0x3FFu) * 8u;
    if (!dpitch) dpitch = disp_width;
    const uint32_t dbase = (st.dst_off_pitch & 0xFFFFFu) * 8u;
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
    }

    /* bounding box in pixels (centre 4x+2 inside [min, max]), clipped to the scissor and >= 0 */
    int32_t minx = vx[0], maxx = vx[0], miny = vy[0], maxy = vy[0];
    for (int i = 1; i < 3; i++) {
        if (vx[i] < minx) minx = vx[i];
        if (vx[i] > maxx) maxx = vx[i];
        if (vy[i] < miny) miny = vy[i];
        if (vy[i] > maxy) maxy = vy[i];
    }
    int32_t x0 = (int32_t)cdiv(minx - 2, 4), x1 = (int32_t)fdiv(maxx - 2, 4);
    int32_t y0 = (int32_t)cdiv(miny - 2, 4), y1 = (int32_t)fdiv(maxy - 2, 4);
    const int32_t scl = st.sc_left_right & 0x1FFFu, scr = (st.sc_left_right >> 16) & 0x1FFFu;
    const int32_t sct = st.sc_top_bottom & 0x7FFFu, scb = (st.sc_top_bottom >> 16) & 0x7FFFu;
    if (x0 < scl) x0 = scl;
    if (x1 > scr) x1 = scr;
    if (y0 < sct) y0 = sct;
    if (y1 > scb) y1 = scb;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x0 > x1 || y0 > y1) return 0;

    /* edge functions E_i (edge opposite vertex i: a = v[(i+1)%3] -> b = v[(i+2)%3]) at pixel (x0, y):
     * E = dx*(py - ay) - dy*(px - ax); inside: E >= 0, E == 0 only on a top or left edge
     * (dy < 0, or dy == 0 and dx > 0): the others get a -1 bias. Per pixel in x: + sx = -4 dy. */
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

    Span s;
    s.vram = vram; s.vram_sz = vram_sz; s.zfn = Z3_TEST(st.z_cntl); s.zwr = (st.z_cntl & Z3_MASK_EN) != 0;
    for (int c = 0; c < 4; c++) s.dc[c] = (int32_t)pc[c].dx;
    s.dz = (int32_t)pz.dx;
    uint32_t written = 0;
    uint64_t covered = 0;
    for (int32_t y = y0; y <= y1; y++) {
        /* span: for each edge, E(x) = e + sx * (x - x0) >= 0 */
        int64_t lo = x0, hi = x1;
        for (int i = 0; i < 3 && lo <= hi; i++) {
            const int64_t e = e_row[i], sx = e_sx[i];
            if (sx > 0) { if (e < 0) { int64_t k = x0 + cdiv(-e, sx); if (k > lo) lo = k; } }
            else if (sx < 0) { int64_t k = x0 + fdiv(e, -sx); if (k < hi) hi = k; }
            else if (e < 0) hi = lo - 1;
        }
        e_row[0] += e_sy[0]; e_row[1] += e_sy[1]; e_row[2] += e_sy[2];
        if (lo > hi) continue;
        s.xs = (int32_t)lo; s.xe = (int32_t)hi;
        s.drow = dbase + (uint32_t)y * dpitch * bpp;
        s.zrow = zbase + (uint32_t)y * zpitch * 2u;
        for (int c = 0; c < 4; c++) s.c[c] = pc[c].at(s.xs, y);
        s.z = pz.at(s.xs, y);
        covered += (uint64_t)(hi - lo + 1);
        written += fn(s);
    }
    if (stats) { stats->tris++; stats->covered += covered; stats->written += written; }
    return written;
}

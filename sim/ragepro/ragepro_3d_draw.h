/*
 * MacG3 — ATI 3D Rage Pro: software triangle rasteriser (docs/ragepro_3d.md §8)
 * sim/ragepro/ragepro_3d_draw.h
 *
 * Draws one Tri3D (the setup-engine triangle the decoder in ragepro_3d.h
 * records at an ONE_OVER_AREA_UC trigger) into a VRAM byte array. This is
 * the drawing engine chosen for the card: it runs on the HPS (ARM, the same
 * source, built with the Linaro toolchain: sim/ragepro/hps/) against the
 * DDR that backs VRAM, and in the C++ model for tests.
 *
 * Coverage: pixel centres (4x+2, 4y+2) in the 14.2 vertex coordinates,
 * exact integer edge functions, top-left fill rule (a pixel on an edge
 * belongs to the triangle whose left or top edge it is), so triangles that
 * share an edge cover each pixel once. Either winding; a zero-area triangle
 * draws nothing. Bounding box clipped to SC_LEFT..SC_RIGHT x
 * SC_TOP..SC_BOTTOM (inclusive) and to x, y >= 0.
 *
 * Colour: Gouraud (ARGB planes in 16.16 fixed, stepped per pixel, clamped
 * to 0..255) or flat (SETUP_CNTL[4:3] = vertex 1..3). Depth: Z_CNTL Z_EN,
 * test [6:4] (never < <= == >= > != always), write enable bit 8; 16-bit Z
 * buffer at Z_OFF_PITCH (same offset/pitch encoding as DST_OFF_PITCH), Z
 * value = vertex Z (16.15) >> 15, plane in 20.12 fixed.
 * Destination: DST_OFF_PITCH ([19:0] offset / 8 bytes, [31:22] pitch / 8
 * pixels, 0 = display width), DP_PIX_WIDTH[3:0] 2 = RGB332, 3 = ARGB1555,
 * 4 = RGB565, 6 = ARGB8888 (others: nothing drawn). Pixels little-endian
 * in VRAM, as the CRTC reads them. A pixel (colour or Z) that does not fit
 * in VRAM is skipped. Each span is formed in a cached buffer and copied to
 * VRAM with memcpy (the HPS maps VRAM uncached): see ragepro_3d_draw.cc.
 *
 * Not modelled yet (drawn as plain shaded colour): textures
 * (SCALE_3D_CNTL fcn 2 / TEX_MAP_AEN), alpha blend, alpha test, fog,
 * specular, dither, write mask. The exact Rage Pro arithmetic (rounding,
 * sub-pixel bias, LOG_MAX_INC_ADJ) is not known: no golden vectors exist
 * yet (docs/ragepro_3d.md §6 step 2).
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#pragma once

#include <cstdint>
#include "ragepro_3d.h"

struct R3DStats {
    uint64_t tris;          /* triangles drawn (non-zero area, format known) */
    uint64_t covered;       /* pixels inside the triangle and the scissor */
    uint64_t written;       /* pixels that passed the Z test and were written */
};

/* Draw `t` into vram[0..vram_sz). disp_width: pixels, used when the DST
 * (or Z) pitch is 0. Returns the number of pixels written. */
uint32_t r3d_draw_tri(const Tri3D &t, uint8_t *vram, uint32_t vram_sz, uint32_t disp_width,
                      R3DStats *stats = nullptr);

/*
 * tb_ps2adb.cpp -- bench for the board core's ADB input path: hps_io PS/2
 * keyboard/mouse through fpga/rtl/macg3_ps2adb.v, merged with seam
 * G3SEAM_ADB_KEY (0x6C) / G3SEAM_ADB_MOUSE (0x70) writes over LW AXI3.
 * Checks key make/break, E0 keys, unmapped codes, mouse deltas (sign,
 * saturation, overflow), buttons, and seam/PS/2 collisions at every phase.
 * make -C sim tb_ps2adb
 */
#include <cstdio>
#include <cstdint>
#include <vector>
#include "Vtb_ps2adb_top.h"
#include "verilated.h"

static Vtb_ps2adb_top *t;
static int fails = 0, checks = 0;
static std::vector<uint8_t>  keys;      /* adb_kbd_code per strobe */
static std::vector<uint32_t> mice;      /* {btn, dy, dx} per strobe */
static int kcol = 0, mcol = 0, kstall = 0;

/* scheduled PS/2 events, applied before the clock edge they are due on */
static int k_due = -1, m_due = -1, k2_due = -1;
static uint16_t k_next, k2_next; static uint32_t m_next;

static void tick()
{
    if (k_due == 0) t->ps2_key = k_next;
    if (k2_due == 0) t->ps2_key = k2_next;
    if (m_due == 0) t->ps2_mouse = m_next;
    if (k_due >= 0) --k_due;
    if (k2_due >= 0) --k2_due;
    if (m_due >= 0) --m_due;
    t->clk = 0; t->eval();
    kstall += t->kbd_stall;               /* state seen by this edge */
    t->clk = 1; t->eval();
    if (t->adb_kbd_stb) keys.push_back(t->adb_kbd_code);
    if (t->adb_mouse_stb) mice.push_back(t->adb_mouse_dx | (uint32_t)t->adb_mouse_dy << 8 | (uint32_t)t->adb_mouse_btn << 16);
    kcol += t->kbd_collide;
    mcol += t->mouse_collide;
}
static void ticks(int n) { while (n--) tick(); }
static void flush() { while (k_due >= 0 || k2_due >= 0 || m_due >= 0) tick(); }   /* scheduled events applied */

static void check(bool ok, const char *what, uint64_t got = 0, uint64_t want = 0)
{
    ++checks;
    if (!ok) { ++fails; printf("FAIL %s: got %llx want %llx\n", what, (unsigned long long)got, (unsigned long long)want); }
}

static void axi_write(uint32_t a, uint32_t d)
{
    t->awaddr = a; t->awlen = 0; t->awid = 0x5A; t->awvalid = 1;
    int g = 0;
    do { tick(); } while (!t->awready && ++g < 1000);
    t->awvalid = 0;
    t->wdata = d; t->wstrb = 0xF; t->wlast = 1; t->wvalid = 1;
    t->eval();
    g = 0;
    while (!t->wready && ++g < 1000) tick();
    tick();
    t->wvalid = 0; t->wlast = 0;
    t->bready = 1;
    g = 0;
    while (!t->bvalid && ++g < 1000) tick();
    tick();
    t->bready = 0;
}

/* hps_io encodings */
static uint16_t ktog = 0;
static uint16_t kev(bool pressed, bool ext, uint8_t scan)
{
    ktog ^= 1;
    return (uint16_t)(ktog << 10 | (pressed ? 1 : 0) << 9 | (ext ? 1 : 0) << 8 | scan);
}
static uint32_t mtog = 0;
static uint32_t mev(int dx, int dy, int btns, bool xovf = false, bool yovf = false)
{
    mtog ^= 1;
    uint32_t st = (yovf ? 0x80 : 0) | (xovf ? 0x40 : 0) | (dy < 0 ? 0x20 : 0) | (dx < 0 ? 0x10 : 0) | 0x08 | (btns & 7);
    /* hps_io: PS/2 packet bytes in order, status [7:0], X [15:8], Y [23:16] */
    return mtog << 24 | (uint32_t)(dy & 0xFF) << 16 | (uint32_t)(dx & 0xFF) << 8 | st;
}

static void key(bool pressed, bool ext, uint8_t scan)
{
    t->ps2_key = kev(pressed, ext, scan);
    ticks(4);
}
static void mouse(int dx, int dy, int btns, bool xo = false, bool yo = false)
{
    t->ps2_mouse = mev(dx, dy, btns, xo, yo);
    ticks(4);
}
static uint32_t mw(int dx, int dy, int btn) { return (uint8_t)dx | (uint32_t)(uint8_t)dy << 8 | (uint32_t)btn << 16; }

int main(int argc, char **argv)
{
    Verilated::commandArgs(argc, argv);
    t = new Vtb_ps2adb_top;
    /* hps_io's toggles survive a core reset: start with them set */
    ktog = 1; mtog = 1;
    t->ps2_key = 1 << 10; t->ps2_mouse = 1u << 24;
    t->rst_n = 0; tick(); tick(); t->rst_n = 1; ticks(4);
    check(keys.empty() && mice.empty(), "no event from toggles after reset", keys.size() + mice.size(), 0);

    /* ---- mouse: literal hps_io words, independent of mev() ----
     * hps_io sys/hps_io.sv: PS/2 byte 1 (status) -> [7:0], byte 2 (X) ->
     * [15:8], byte 3 (Y) -> [23:16]. 2026-11-24: the translator had status
     * and X/Y swapped (horizontal moved the Mac pointer vertically, Y bits
     * acted as the button). */
    mice.clear();
    mtog ^= 1; t->ps2_mouse = mtog << 24 | 0x03u << 16 | 0x05u << 8 | 0x09u;   /* L, X +5, Y up 3 */
    ticks(4);
    check(mice.size() == 1 && mice[0] == mw(5, -3, 1), "raw word: X+5 up3 L", mice.empty() ? 0xFFFFFFFF : mice[0], mw(5, -3, 1));
    mice.clear();
    mtog ^= 1; t->ps2_mouse = mtog << 24 | 0xFEu << 16 | 0x00u << 8 | 0x28u;   /* Y sign: down 2, no button */
    ticks(4);
    check(mice.size() == 1 && mice[0] == mw(0, 2, 0), "raw word: down 2", mice.empty() ? 0xFFFFFFFF : mice[0], mw(0, 2, 0));
    mice.clear();
    mtog ^= 1; t->ps2_mouse = mtog << 24 | 0x00u << 16 | 0xF9u << 8 | 0x1Au;   /* X sign: left 7, right button */
    ticks(4);
    check(mice.size() == 1 && mice[0] == mw(-7, 0, 1), "raw word: left 7 R", mice.empty() ? 0xFFFFFFFF : mice[0], mw(-7, 0, 1));
    mice.clear();

    /* ---- keyboard: make/break, map spot checks ---- */
    struct { bool ext; uint8_t scan; uint8_t adb; const char *n; } km[] = {
        {false, 0x5A, 0x24, "Return"}, {false, 0x1C, 0x00, "A"},  {false, 0x29, 0x31, "Space"},
        {false, 0x66, 0x33, "Backspace"}, {false, 0x76, 0x35, "Esc"}, {false, 0x0E, 0x32, "`"},
        {false, 0x12, 0x38, "L-Shift"}, {false, 0x59, 0x7B, "R-Shift"}, {false, 0x14, 0x36, "L-Ctrl"},
        {false, 0x11, 0x3A, "L-Alt"},  {false, 0x58, 0x39, "Caps"},   {false, 0x05, 0x7A, "F1"},
        {false, 0x83, 0x62, "F7"},     {false, 0x07, 0x6F, "F12"},    {false, 0x70, 0x52, "KP0"},
        {false, 0x7D, 0x5C, "KP9"},    {false, 0x77, 0x47, "NumLock"}, {false, 0x61, 0x0A, "ISO"},
        {true,  0x75, 0x3E, "Up"},     {true,  0x72, 0x3D, "Down"},   {true,  0x6B, 0x3B, "Left"},
        {true,  0x74, 0x3C, "Right"},  {true,  0x1F, 0x37, "L-GUI"},  {true,  0x27, 0x37, "R-GUI"},
        {true,  0x14, 0x7D, "R-Ctrl"}, {true,  0x11, 0x7C, "R-Alt"},  {true,  0x5A, 0x4C, "KP Enter"},
        {true,  0x4A, 0x4B, "KP /"},   {true,  0x71, 0x75, "Fwd Del"}, {true,  0x6C, 0x73, "Home"},
        {true,  0x7C, 0x69, "PrtScr"}, {true,  0x77, 0x71, "Pause"},
    };
    for (auto &k : km) {
        keys.clear();
        key(true, k.ext, k.scan);
        key(false, k.ext, k.scan);
        bool ok = keys.size() == 2 && keys[0] == k.adb && keys[1] == (0x80 | k.adb);
        if (!ok) printf("  key %s: n=%zu %02x %02x\n", k.n, keys.size(), keys.size() > 0 ? keys[0] : 0, keys.size() > 1 ? keys[1] : 0);
        check(ok, k.n, keys.size() > 0 ? keys[0] : 0xFFF, k.adb);
    }
    /* E0 changes the meaning of the same scan code */
    keys.clear();
    key(true, false, 0x75); key(true, true, 0x75);
    check(keys.size() == 2 && keys[0] == 0x5B && keys[1] == 0x3E, "KP8 vs Up", keys.size(), 2);
    /* unmapped codes: nothing, but the toggle is consumed (next key fine) */
    keys.clear();
    key(true, false, 0x00); key(true, true, 0x12); key(true, false, 0x1C);
    check(keys.size() == 1 && keys[0] == 0x00, "unmapped ignored", keys.size(), 1);
    /* one strobe, one clock */
    keys.clear();
    t->ps2_key = kev(true, false, 0x1C);
    int stb = 0;
    for (int i = 0; i < 6; ++i) { tick(); stb += t->adb_kbd_stb; }
    check(stb == 1, "single strobe per toggle", stb, 1);

    /* ---- mouse: deltas, sign (+dy down), saturation, overflow, buttons ---- */
    struct { int dx, dy, b; bool xo, yo; uint32_t want; const char *n; } mm[] = {
        {  5,    0, 0, false, false, mw(5, 0, 0),      "right 5"},
        { -5,    0, 0, false, false, mw(-5, 0, 0),     "left 5"},
        {  0,   10, 0, false, false, mw(0, -10, 0),    "PS/2 up 10 -> ADB dy -10"},
        {  0,  -10, 0, false, false, mw(0, 10, 0),     "PS/2 down 10 -> ADB dy +10"},
        {  200,   0, 0, false, false, mw(127, 0, 0),   "dx +200 saturates"},
        { -200,   0, 0, false, false, mw(-128, 0, 0),  "dx -200 saturates"},
        {  0,  128, 0, false, false, mw(0, -128, 0),   "PS/2 dy +128 -> -128"},
        {  0, -128, 0, false, false, mw(0, 127, 0),    "PS/2 dy -128 -> +127"},
        {  0,  200, 0, false, false, mw(0, -128, 0),   "PS/2 dy +200 saturates"},
        { 10,   0, 0, true,  false, mw(127, 0, 0),     "x overflow +"},
        {-10,   0, 0, true,  false, mw(-128, 0, 0),    "x overflow -"},
        {  0,  10, 0, false, true,  mw(0, -128, 0),    "y overflow up"},
        {  0, -10, 0, false, true,  mw(0, 127, 0),     "y overflow down"},
        {  0,   0, 1, false, false, mw(0, 0, 1),       "left button"},
        {  3,  -3, 1, false, false, mw(3, 3, 1),       "drag"},
        {  0,   0, 0, false, false, mw(0, 0, 0),       "release"},
        {  0,   0, 2, false, false, mw(0, 0, 1),       "right button = button"},
        {  0,   0, 4, false, false, mw(0, 0, 0),       "middle ignored"},
    };
    for (auto &m : mm) {
        mice.clear();
        mouse(m.dx, m.dy, m.b, m.xo, m.yo);
        check(mice.size() == 1 && mice[0] == m.want, m.n, mice.empty() ? 0xFFFFFFFF : mice[0], m.want);
    }

    /* ---- seam path unchanged (g3core adb) ---- */
    keys.clear(); mice.clear();
    axi_write(0x6C, 0x24); axi_write(0x6C, 0xA4); axi_write(0x70, 0x1FB05);
    check(keys.size() == 2 && keys[0] == 0x24 && keys[1] == 0xA4, "seam keys", keys.size(), 2);
    check(mice.size() == 1 && mice[0] == 0x1FB05, "seam mouse", mice.empty() ? 0 : mice[0], 0x1FB05);

    /* ---- collisions: PS/2 event at every phase of a seam write ---- */
    for (int d = 0; d < 12; ++d) {
        keys.clear(); mice.clear();
        k_next = kev(true, false, 0x1C); k_due = d;              /* PS/2 'A' down */
        m_next = mev(7, -7, 1);          m_due = d;              /* PS/2 dx 7, down 7, button */
        axi_write(0x6C, 0x0B);                                   /* seam 'B' down */
        axi_write(0x70, (uint32_t)(uint8_t)-3 | 2u << 8);        /* seam dx -3 dy 2 */
        flush(); ticks(4);
        bool ka = false, kb = false;
        for (uint8_t c : keys) { ka |= c == 0x00; kb |= c == 0x0B; }
        check(keys.size() == 2 && ka && kb, "collision: both keys", keys.size(), 2);
        bool ma = false, mb = false;
        for (uint32_t w : mice) { ma |= w == mw(7, 7, 1); mb |= w == mw(-3, 2, 0); }
        check(mice.size() == 2 && ma && mb, "collision: both mouse events", mice.size(), 2);
    }
    check(kcol > 0 && mcol > 0, "collision phase hit", kcol, mcol);

    /* PS/2 toggles while the slot is held behind a seam strobe: the edge waits */
    {
        keys.clear();
        int k0 = kcol;
        for (int d = 0; d < 12; ++d) {
            k_next = kev(false, false, 0x1C); k_due = d;
            axi_write(0x6C, 0x8B);
            flush(); ticks(1);
            k_next = kev(true, true, 0x75); k_due = 0;            /* next PS/2 event right behind */
            ticks(4);
            k_next = kev(false, true, 0x75); k_due = 0;
            ticks(4);
            k_next = kev(true, false, 0x1C); k_due = 0;
            ticks(4);
        }
        int a_up = 0, b_up = 0, up = 0, upr = 0, a_dn = 0;
        for (uint8_t c : keys) { a_up += c == 0x80; b_up += c == 0x8B; up += c == 0x3E; upr += c == 0xBE; a_dn += c == 0x00; }
        check(a_up == 12 && b_up == 12 && up == 12 && upr == 12 && a_dn == 12 && keys.size() == 60,
              "interleaved stream, nothing lost", keys.size(), 60);
        (void)k0;
    }

    /* two PS/2 events one clock apart around a seam strobe: the second toggle
       arrives while the slot is full and blocked, and must wait, not vanish */
    for (int d = 0; d < 12; ++d) {
        keys.clear();
        k_next  = kev(true, false, 0x0E); k_due  = d;      /* ` down */
        k2_next = kev(true, false, 0x0D); k2_due = d + 1;  /* Tab down */
        axi_write(0x6C, 0x35);                             /* seam Esc down */
        flush(); ticks(4);
        bool a = false, b = false, c = false;
        for (uint8_t x : keys) { a |= x == 0x32; b |= x == 0x30; c |= x == 0x35; }
        check(keys.size() == 3 && a && b && c, "back-to-back PS/2 + seam", keys.size(), 3);
    }
    check(kstall > 0, "blocked-slot path hit", kstall, 1);

    printf("tb_ps2adb: %d/%d checks passed (collisions: kbd %d, mouse %d; blocked toggles %d)\n", checks - fails, checks, kcol, mcol, kstall);
    delete t;
    return fails ? 1 : 0;
}

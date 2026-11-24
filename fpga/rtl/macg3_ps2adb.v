/*
 * macg3_ps2adb.v -- MiSTer PS/2 keyboard + mouse -> ADB events, merged with
 * the seam (Linux, `g3core adb`) ADB events into macg3_top's adb_* ports.
 *
 * Inputs (hps_io encoding, sys/hps_io.sv):
 *   ps2_key[10:0]   = {toggle, pressed, extended, scan[7:0]} (set 2; toggle
 *                     flips once per make/break; PrtScr = E0 7C, Pause = E0 77)
 *   ps2_mouse[24:0] = {toggle, Y[7:0], X[7:0], status[7:0]}: the PS/2 packet
 *                     bytes in order (hps_io: byte 1 -> [7:0], 2 -> [15:8],
 *                     3 -> [23:16]); status = {yovf, xovf, ysign, xsign, 1,
 *                     mid, right, left}; X/Y are 9-bit two's complement
 *                     {sign, byte}, PS/2 +Y = up. (Until 2026-11-24 this file
 *                     read [23:16] as status and [7:0] as X: horizontal motion
 *                     moved the Mac pointer vertically, the status byte became
 *                     dx and Y bits 0/1 acted as the button.)
 *   s_*             = seam ADB events (macg3_seam G3SEAM_ADB_KEY / _MOUSE)
 *
 * Outputs (rtl/cuda_via.v conventions):
 *   adb_kbd_code    = {released, ADB key code[6:0]}, adb_kbd_stb 1 clock
 *   adb_mouse_dx/dy = signed counts, +dx = right, +dy = down; adb_mouse_btn
 *                     (1 = pressed) on a 1-clock adb_mouse_stb
 *
 * Merge: Cuda takes one keyboard and one mouse event per clock. A seam strobe
 * always passes straight through; a PS/2 event waits in a one-entry slot and
 * goes out on the first clock without a seam strobe of the same kind. While
 * the slot is full the next hps_io toggle is not taken (its edge stays
 * pending), so no event of either source is lost. hps_io toggles at most once
 * per HPS command and the seam strobes at most once per LW AXI write, both far
 * apart in clk_sys cycles, so the slot drains in a clock or two.
 *
 * Key map: PC Ctrl -> Control, Alt -> Option, Win/GUI -> Command; right-hand
 * modifiers send the ADB right codes (0x7B-0x7D), which Cuda folds to the left
 * ones for handler 2. Unmapped scan codes send nothing. Mouse: left or right
 * button = the ADB button (one-button Mac); middle and wheel are ignored.
 */
module macg3_ps2adb (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [10:0] ps2_key,
    input  wire [24:0] ps2_mouse,

    input  wire [7:0]  s_kbd_code,
    input  wire        s_kbd_stb,
    input  wire [7:0]  s_mouse_dx,
    input  wire [7:0]  s_mouse_dy,
    input  wire        s_mouse_btn,
    input  wire        s_mouse_stb,

    output reg  [7:0]  adb_kbd_code,
    output reg         adb_kbd_stb,
    output reg  [7:0]  adb_mouse_dx,
    output reg  [7:0]  adb_mouse_dy,
    output reg         adb_mouse_btn,
    output reg         adb_mouse_stb
);

/* PS/2 set 2 -> ADB key code; 8'hFF = unmapped */
function [7:0] ps2_to_adb(input ext, input [7:0] scan);
    if (!ext) begin
        case (scan)
            8'h1C: ps2_to_adb = 8'h00;  /* A */
            8'h1B: ps2_to_adb = 8'h01;  /* S */
            8'h23: ps2_to_adb = 8'h02;  /* D */
            8'h2B: ps2_to_adb = 8'h03;  /* F */
            8'h33: ps2_to_adb = 8'h04;  /* H */
            8'h34: ps2_to_adb = 8'h05;  /* G */
            8'h1A: ps2_to_adb = 8'h06;  /* Z */
            8'h22: ps2_to_adb = 8'h07;  /* X */
            8'h21: ps2_to_adb = 8'h08;  /* C */
            8'h2A: ps2_to_adb = 8'h09;  /* V */
            8'h61: ps2_to_adb = 8'h0A;  /* ISO \| (non-US 102nd key) */
            8'h32: ps2_to_adb = 8'h0B;  /* B */
            8'h15: ps2_to_adb = 8'h0C;  /* Q */
            8'h1D: ps2_to_adb = 8'h0D;  /* W */
            8'h24: ps2_to_adb = 8'h0E;  /* E */
            8'h2D: ps2_to_adb = 8'h0F;  /* R */
            8'h35: ps2_to_adb = 8'h10;  /* Y */
            8'h2C: ps2_to_adb = 8'h11;  /* T */
            8'h16: ps2_to_adb = 8'h12;  /* 1 */
            8'h1E: ps2_to_adb = 8'h13;  /* 2 */
            8'h26: ps2_to_adb = 8'h14;  /* 3 */
            8'h25: ps2_to_adb = 8'h15;  /* 4 */
            8'h36: ps2_to_adb = 8'h16;  /* 6 */
            8'h2E: ps2_to_adb = 8'h17;  /* 5 */
            8'h55: ps2_to_adb = 8'h18;  /* = */
            8'h46: ps2_to_adb = 8'h19;  /* 9 */
            8'h3D: ps2_to_adb = 8'h1A;  /* 7 */
            8'h4E: ps2_to_adb = 8'h1B;  /* - */
            8'h3E: ps2_to_adb = 8'h1C;  /* 8 */
            8'h45: ps2_to_adb = 8'h1D;  /* 0 */
            8'h5B: ps2_to_adb = 8'h1E;  /* ] */
            8'h44: ps2_to_adb = 8'h1F;  /* O */
            8'h3C: ps2_to_adb = 8'h20;  /* U */
            8'h54: ps2_to_adb = 8'h21;  /* [ */
            8'h43: ps2_to_adb = 8'h22;  /* I */
            8'h4D: ps2_to_adb = 8'h23;  /* P */
            8'h5A: ps2_to_adb = 8'h24;  /* Return */
            8'h4B: ps2_to_adb = 8'h25;  /* L */
            8'h3B: ps2_to_adb = 8'h26;  /* J */
            8'h52: ps2_to_adb = 8'h27;  /* ' */
            8'h42: ps2_to_adb = 8'h28;  /* K */
            8'h4C: ps2_to_adb = 8'h29;  /* ; */
            8'h5D: ps2_to_adb = 8'h2A;  /* \ */
            8'h41: ps2_to_adb = 8'h2B;  /* , */
            8'h4A: ps2_to_adb = 8'h2C;  /* / */
            8'h31: ps2_to_adb = 8'h2D;  /* N */
            8'h3A: ps2_to_adb = 8'h2E;  /* M */
            8'h49: ps2_to_adb = 8'h2F;  /* . */
            8'h0D: ps2_to_adb = 8'h30;  /* Tab */
            8'h29: ps2_to_adb = 8'h31;  /* Space */
            8'h0E: ps2_to_adb = 8'h32;  /* ` */
            8'h66: ps2_to_adb = 8'h33;  /* Backspace -> Delete */
            8'h76: ps2_to_adb = 8'h35;  /* Esc */
            8'h14: ps2_to_adb = 8'h36;  /* L-Ctrl -> Control */
            8'h12: ps2_to_adb = 8'h38;  /* L-Shift */
            8'h58: ps2_to_adb = 8'h39;  /* Caps Lock */
            8'h11: ps2_to_adb = 8'h3A;  /* L-Alt -> Option */
            8'h59: ps2_to_adb = 8'h7B;  /* R-Shift */
            /* keypad */
            8'h71: ps2_to_adb = 8'h41;  /* KP . */
            8'h7C: ps2_to_adb = 8'h43;  /* KP * */
            8'h79: ps2_to_adb = 8'h45;  /* KP + */
            8'h77: ps2_to_adb = 8'h47;  /* Num Lock -> Clear */
            8'h7B: ps2_to_adb = 8'h4E;  /* KP - */
            8'h70: ps2_to_adb = 8'h52;  /* KP 0 */
            8'h69: ps2_to_adb = 8'h53;  /* KP 1 */
            8'h72: ps2_to_adb = 8'h54;  /* KP 2 */
            8'h7A: ps2_to_adb = 8'h55;  /* KP 3 */
            8'h6B: ps2_to_adb = 8'h56;  /* KP 4 */
            8'h73: ps2_to_adb = 8'h57;  /* KP 5 */
            8'h74: ps2_to_adb = 8'h58;  /* KP 6 */
            8'h6C: ps2_to_adb = 8'h59;  /* KP 7 */
            8'h75: ps2_to_adb = 8'h5B;  /* KP 8 */
            8'h7D: ps2_to_adb = 8'h5C;  /* KP 9 */
            /* function keys */
            8'h05: ps2_to_adb = 8'h7A;  /* F1 */
            8'h06: ps2_to_adb = 8'h78;  /* F2 */
            8'h04: ps2_to_adb = 8'h63;  /* F3 */
            8'h0C: ps2_to_adb = 8'h76;  /* F4 */
            8'h03: ps2_to_adb = 8'h60;  /* F5 */
            8'h0B: ps2_to_adb = 8'h61;  /* F6 */
            8'h83: ps2_to_adb = 8'h62;  /* F7 */
            8'h0A: ps2_to_adb = 8'h64;  /* F8 */
            8'h01: ps2_to_adb = 8'h65;  /* F9 */
            8'h09: ps2_to_adb = 8'h6D;  /* F10 */
            8'h78: ps2_to_adb = 8'h67;  /* F11 */
            8'h07: ps2_to_adb = 8'h6F;  /* F12 */
            8'h7E: ps2_to_adb = 8'h6B;  /* Scroll Lock -> F14 */
            default: ps2_to_adb = 8'hFF;
        endcase
    end else begin
        case (scan)
            8'h14: ps2_to_adb = 8'h7D;  /* R-Ctrl -> right Control */
            8'h11: ps2_to_adb = 8'h7C;  /* R-Alt -> right Option */
            8'h1F: ps2_to_adb = 8'h37;  /* L-GUI -> Command */
            8'h27: ps2_to_adb = 8'h37;  /* R-GUI -> Command */
            8'h2F: ps2_to_adb = 8'h37;  /* Menu -> Command */
            8'h4A: ps2_to_adb = 8'h4B;  /* KP / */
            8'h5A: ps2_to_adb = 8'h4C;  /* KP Enter */
            8'h7C: ps2_to_adb = 8'h69;  /* Print Screen -> F13 */
            8'h77: ps2_to_adb = 8'h71;  /* Pause -> F15 */
            8'h70: ps2_to_adb = 8'h72;  /* Insert -> Help */
            8'h6C: ps2_to_adb = 8'h73;  /* Home */
            8'h7D: ps2_to_adb = 8'h74;  /* Page Up */
            8'h71: ps2_to_adb = 8'h75;  /* Delete -> Forward Delete */
            8'h69: ps2_to_adb = 8'h77;  /* End */
            8'h7A: ps2_to_adb = 8'h79;  /* Page Down */
            8'h6B: ps2_to_adb = 8'h3B;  /* Left */
            8'h74: ps2_to_adb = 8'h3C;  /* Right */
            8'h72: ps2_to_adb = 8'h3D;  /* Down */
            8'h75: ps2_to_adb = 8'h3E;  /* Up */
            default: ps2_to_adb = 8'hFF;
        endcase
    end
endfunction

/* 9-bit two's complement -> 8-bit signed, saturating; overflow saturates
   towards the sign */
function [7:0] sat8(input ovf, input [8:0] v);
    if (ovf)                         sat8 = v[8] ? 8'h80 : 8'h7F;
    else if (v[8] && !v[7])          sat8 = 8'h80;          /* < -128 */
    else if (!v[8] && v[7])          sat8 = 8'h7F;          /* > 127  */
    else                             sat8 = v[7:0];
endfunction

/* -(9-bit) -> 8-bit signed, saturating */
function [7:0] negsat8(input ovf, input [8:0] v);
    reg [9:0] n;
    begin
        n = 10'd0 - {v[8], v};
        if (ovf)                     negsat8 = v[8] ? 8'h7F : 8'h80;
        else if (n[9] && !(&n[8:7])) negsat8 = 8'h80;
        else if (!n[9] && (|n[8:7])) negsat8 = 8'h7F;
        else                         negsat8 = n[7:0];
    end
endfunction

wire [7:0] k_adb = ps2_to_adb(ps2_key[8], ps2_key[7:0]);
wire [8:0] m_x   = {ps2_mouse[4], ps2_mouse[15:8]};
wire [8:0] m_y   = {ps2_mouse[5], ps2_mouse[23:16]};

reg        primed;                /* toggles sampled once after reset */
reg        k_tog, m_tog;          /* last toggle taken */
reg        k_full, m_full;        /* PS/2 event waiting */
reg  [7:0] k_code;
reg  [7:0] m_dx, m_dy;
reg        m_btn;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        primed <= 1'b0;
        k_tog <= 1'b0; m_tog <= 1'b0;
        k_full <= 1'b0; m_full <= 1'b0;
        k_code <= 8'h0; m_dx <= 8'h0; m_dy <= 8'h0; m_btn <= 1'b0;
        adb_kbd_code <= 8'h0; adb_kbd_stb <= 1'b0;
        adb_mouse_dx <= 8'h0; adb_mouse_dy <= 8'h0; adb_mouse_btn <= 1'b0; adb_mouse_stb <= 1'b0;
    end else if (!primed) begin
        /* a core reset keeps hps_io's toggles: take their state, no event */
        primed <= 1'b1;
        k_tog  <= ps2_key[10];
        m_tog  <= ps2_mouse[24];
    end else begin
        /* ---- keyboard ---- */
        adb_kbd_stb <= 1'b0;
        if (s_kbd_stb) begin
            adb_kbd_code <= s_kbd_code;
            adb_kbd_stb  <= 1'b1;
        end else if (k_full) begin
            adb_kbd_code <= k_code;
            adb_kbd_stb  <= 1'b1;
            k_full       <= 1'b0;
        end
        if (ps2_key[10] != k_tog && (!k_full || !s_kbd_stb)) begin
            /* slot free, or draining this clock */
            k_tog <= ps2_key[10];
            if (k_adb != 8'hFF) begin
                k_code <= {~ps2_key[9], k_adb[6:0]};
                k_full <= 1'b1;
            end
        end

        /* ---- mouse ---- */
        adb_mouse_stb <= 1'b0;
        if (s_mouse_stb) begin
            adb_mouse_dx  <= s_mouse_dx;
            adb_mouse_dy  <= s_mouse_dy;
            adb_mouse_btn <= s_mouse_btn;
            adb_mouse_stb <= 1'b1;
        end else if (m_full) begin
            adb_mouse_dx  <= m_dx;
            adb_mouse_dy  <= m_dy;
            adb_mouse_btn <= m_btn;
            adb_mouse_stb <= 1'b1;
            m_full        <= 1'b0;
        end
        if (ps2_mouse[24] != m_tog && (!m_full || !s_mouse_stb)) begin
            m_tog  <= ps2_mouse[24];
            m_dx   <= sat8(ps2_mouse[6], m_x);
            m_dy   <= negsat8(ps2_mouse[7], m_y);
            m_btn  <= ps2_mouse[0] | ps2_mouse[1];
            m_full <= 1'b1;
        end
    end
end

endmodule

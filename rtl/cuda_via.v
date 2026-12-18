/*
 * cuda_via.v -- 6522 VIA + Cuda (68HC05 ADB/PRAM/RTC/I2C microcontroller)
 * Heathrow +0x16000, VIA registers at a 0x200 stride (addr[12:9]).
 *
 * VIA (6522 cell as used by Apple):
 *   - Port B: bit 3 TREQ (input from Cuda, active low), bit 4 BYTEACK
 *     (host output), bit 5 TIP (host output, active low). Other input
 *     bits read 0. Port A is not wired on the Beige (reads ORA & DDRA).
 *   - T1: write T1CL/T1LL -> latch low; T1CH -> latch high, counter =
 *     latch, clear IFR.T1, start; T1LH -> latch high and clear IFR.T1
 *     (Apple VIA cell). On underflow IFR.T1 is set; ACR bit 6 = free
 *     run (reload from latch), otherwise one-shot (flag once, counter
 *     keeps running). Reading T1CL clears IFR.T1.
 *   - T2 (timed mode only): T2CL write -> latch low; T2CH write ->
 *     counter, clear IFR.T2, arm. Counting through 0 sets IFR.T2 once.
 *     Reading T2CL clears IFR.T2.
 *   - Timers count at the VIA clock, 783.36 kHz = bus clock / VIA_DIV
 *     (66.82 MHz / 85, 0.4 % off; the guest calibrates against TB).
 *   - SR: plain register; Cuda owns the shifting. Reading or writing SR
 *     clears IFR.SR. ACR bit 4 = direction (1: host -> Cuda).
 *   - IFR bit 7 = OR of enabled flags; IER reads with bit 7 set.
 *
 * Cuda (behaviour from the protocol in Linux drivers/macintosh/
 * via-cuda.c and Apple's Cuda ERS as summarised by public emulators;
 * written from the protocol, no code taken):
 *   - Acts on changes of (TIP, BYTEACK) in port B while DDRB[5:3] =
 *     3'b110.
 *   - TIP negated, BYTEACK high: idle. TREQ negated; if bytes were
 *     received, the packet is processed and TREQ is asserted ~13 us
 *     later to announce the response.
 *   - TIP negated, BYTEACK low: attention/sync: TREQ asserted, counts
 *     reset.
 *   - Either idle case: SR interrupt after ~61 us (dummy byte).
 *   - TIP asserted (or BYTEACK toggled while asserted): one byte moves.
 *     ACR.4 = 1: host -> Cuda, SR is appended to the input packet, SR
 *     interrupt after ~71 us. ACR.4 = 0: Cuda -> host, the next
 *     response byte is put in SR, SR interrupt after ~88 us; TREQ is
 *     negated when the last byte of a fixed-length response is loaded.
 *   - Responses: [type, flag, cmd, data...]; open-ended responses
 *     (READ_PRAM, READ_MCU_MEM in PRAM, I2C reads) keep streaming
 *     PRAM / I2C bytes until the host ends the transaction.
 *   - Pseudo commands: WARM_START, START_STOP_AUTOPOLL, READ_MCU_MEM,
 *     GET_REAL_TIME, READ_PRAM, WRITE_MCU_MEM, SET_REAL_TIME,
 *     WRITE_PRAM, FILE_SERVER_FLAG, SET/GET_AUTOPOLL_RATE,
 *     SET/GET_DEVICE_BITMAP, ONE_SECOND_MODE (sends one-second packets),
 *     SET_POWER_MESSAGES,
 *     READ_WRITE_I2C, TOGGLE_WAKEUP, TIMER_TICKLE, COMB_FMT_I2C,
 *     OUT_PB0, SET_POWER_UPTIME, MONO_STABLE_RESET -> ack; others ->
 *     error packet [2, 2, type, cmd]. RESTART_SYSTEM / POWER_DOWN:
 *     no response (a real Cuda cuts the power / resets the board right
 *     away); sticky pwr_restart / pwr_off outputs (cleared by rst_n) tell
 *     the host, which stops or restarts the guest (seam POWER register).
 *     From then on Cuda is silent (no SR interrupt, TREQ, autopoll or
 *     one-second packets) until rst_n, as a powered-off Cuda would be.
 *   - ADB: keyboard (address 2, handler 2 = extended keyboard) and
 *     one-button mouse (address 3, handler 1, 100 cpi standard
 *     protocol). Response [0, 0x80, cmd, data...], no answer to a Talk
 *     -> [0, 0x82, cmd]. SendReset resets both, Flush is accepted.
 *     Keyboard: Talk R0 = two key events (bit 7 = released; 0xFF when
 *     only one is queued; right Shift/Option/Control reported as the
 *     left ones), 16-event queue, SRQ set by the first queued event and
 *     cleared when the queue empties (R3 reads 0x4x 02 after reset as in
 *     DingusPPC); Talk/Listen R2 = modifier state and
 *     LEDs; R3 = address/handler (Listen R3 handler 1/2 switch it, 0 =
 *     new address + SRQ enable, 0xFE = new address). Mouse: Talk R0 =
 *     [~button | dY, 1 | dX], 7-bit two's complement, clamped (the rest
 *     carries over); only when moved or the button changed. Talk R3
 *     random address bits as the real devices (collision detection).
 *     Autopoll (START_STOP_AUTOPOLL): every poll_rate ms, when idle, the
 *     mouse then the keyboard is polled; data -> unsolicited packet
 *     [0, 0xC0, Talk R0 cmd, data] with TREQ + SR interrupt (preempts
 *     one-second packets). Behaviour from DingusPPC's AdbBus/AdbKeyboard/
 *     AdbMouse/ViaCuda (reference only, nothing copied).
 *     Input: adb_kbd_code/stb (bit 7 = key up, ADB key codes),
 *     adb_mouse_dx/dy (signed, +dy = down) + adb_mouse_btn on
 *     adb_mouse_stb; fed by the HPS on the board, by sim_top in the sim.
 *   - PRAM: 256 bytes, Cuda memory 0x100-0x1FF. RTC: seconds since
 *     1904, advanced by the VIA clock (783360 ticks per second).
 *     Battery-backed as on a real Cuda: rst_n (chipset reset, i.e. a guest
 *     Restart or start-up) leaves both alone; they power up at FPGA
 *     configuration (2002-12-05, PRAM zero) and the host saves/restores
 *     them through the backdoor (seam v3.6 PRAM window).
 *   - I2C (Cuda-attached on Gossamer): SPD EEPROMs of the RAM DIMMs at
 *     0x57/0x56/0x55 (DIMM1 = the guest RAM size from ram_size, 32/64/
 *     128/256 MB; ram_size 0 = DIMM1_MB; others empty; Open Firmware sizes
 *     the guest's memory from this SPD, not by probing), Athens clock
 *     generator at 0x28 (register file), personality-card ID EEPROM at
 *     0x53 (Whisper card), TDA7433 audio processor at 0x45 (sub-address +
 *     7 registers; POST programs it once the Screamer is seen). Absent
 *     devices -> error packet [2, 5, ...].
 *
 * Backdoor port (bd_*): HPS / sim access to PRAM (0x000-0x0FF) and the
 * RTC (0x100-0x103, big-endian) for save/restore of the battery-backed
 * state. bd_we writes on the clock edge; bd_rdata is combinational.
 */
`include "macg3_bus.vh"

module cuda_via #(
    parameter integer VIA_DIV  = 85,    /* bus clocks per VIA clock */
    parameter integer DIMM1_MB = 128    /* DIMM in slot 1 (SPD 0x57) */
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [31:0] ram_size,     /* guest RAM bytes (seam RAM_SIZE); 0 = DIMM1_MB */

    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,

    output wire        irq_via,

    /* backdoor: PRAM / RTC */
    input  wire [8:0]  bd_addr,
    input  wire        bd_we,
    input  wire [7:0]  bd_wdata,
    output wire [7:0]  bd_rdata,

    /* ADB input events */
    input  wire [7:0]  adb_kbd_code,     /* bit 7 = released, 6:0 ADB key code */
    input  wire        adb_kbd_stb,
    input  wire [7:0]  adb_mouse_dx,     /* signed counts, + = right */
    input  wire [7:0]  adb_mouse_dy,     /* signed counts, + = down */
    input  wire        adb_mouse_btn,    /* 1 = pressed */
    input  wire        adb_mouse_stb,

    /* Power control (sticky until rst_n): Cuda POWER_DOWN / RESTART_SYSTEM
       were received. A real Cuda cuts the power supply / pulses the system
       reset; here the host (seam POWER register) acts on them. */
    output wire        pwr_off,
    output wire        pwr_restart
);

/* ------------------------------------------------------------------ */
/* Constants                                                            */
/* ------------------------------------------------------------------ */
localparam [7:0] PB_TREQ = 8'h08, PB_ACK = 8'h10, PB_TIP = 8'h20;

/* Delays in VIA clocks (1.2766 us each) */
localparam [7:0] D_IDLE_SR = 8'd48;   /* 61 us */
localparam [7:0] D_IN_SR   = 8'd56;   /* 71 us */
localparam [7:0] D_OUT_SR  = 8'd69;   /* 88 us */
localparam [7:0] D_TREQ    = 8'd10;   /* 13 us */

localparam [7:0] PKT_ADB = 8'd0, PKT_PSEUDO = 8'd1, PKT_ERROR = 8'd2, PKT_TICK = 8'd3;
localparam [7:0] D_ASYNC_SR = 8'd23;  /* 30 us: SR int announcing an unsolicited packet */

localparam [1:0] TAIL_ZERO = 2'd0, TAIL_PRAM = 2'd1, TAIL_I2C = 2'd2;

/* ------------------------------------------------------------------ */
/* VIA registers                                                        */
/* ------------------------------------------------------------------ */
reg [7:0]  orb, ora, ddrb, ddra, sr, acr, pcr, ier;
reg [6:0]  ifr;
reg [6:0]  ifr_set, ifr_ack, ifr_arm;   /* per-clock IFR sets / acks / re-arms (merged at the end of the clock) */
reg [15:0] t1_cnt, t1_latch, t2_cnt;
reg [7:0]  t2_latch_lo;
reg        t1_armed, t2_armed;
reg [7:0]  via_div;
wire       via_tick = (via_div == 8'd0);

/* Cuda-driven port B input */
reg        treq_n;
wire [7:0] portb_in   = treq_n ? PB_TREQ : 8'h00;
wire [7:0] portb_read = (orb & ddrb) | (portb_in & ~ddrb);

wire       irq_any = |(ifr & ier[6:0]);
assign     irq_via = irq_any;

/* ------------------------------------------------------------------ */
/* Cuda state                                                           */
/* ------------------------------------------------------------------ */
reg        old_tip, old_ack;          /* last seen port B levels */
reg [7:0]  in_buf [0:31];
reg [5:0]  in_count;
reg [7:0]  out_buf [0:15];
reg [4:0]  out_count, out_pos;
reg        open_ended;
reg [1:0]  tail;
reg [7:0]  pram_ptr;
reg        process_pending;           /* packet complete, process next clock */

reg [7:0]  sr_timer;                  /* VIA clocks until SR int, 0 = off */
reg [7:0]  treq_timer;                /* VIA clocks until TREQ assert, 0 = off */

reg [7:0]  pram [0:255];              /* battery-backed: no reset (see main block) */
reg [31:0] rtc;
integer ip;
initial begin                          /* power-up = FPGA configuration (core load) */
    rtc = 32'hBA000000;                /* 2002-12-05; the host sets the real time */
    for (ip = 0; ip < 256; ip = ip + 1) pram[ip] = 8'h00;
end
reg [19:0] rtc_div;

reg        autopoll, file_server, power_msgs;
reg        pwr_off_r, pwr_restart_r;
assign pwr_off = pwr_off_r;
assign pwr_restart = pwr_restart_r;
reg [7:0]  poll_rate, one_sec_mode;
reg        sec_tick;                  /* RTC second elapsed, one-second packet due */
reg        sec_full;                  /* next one-second packet carries the time */
reg [15:0] dev_bitmap;

/* ADB devices */
reg [7:0]  kq [0:15];                 /* keyboard event queue */
reg [3:0]  kq_wr, kq_rd;
reg [4:0]  kq_n;
reg [3:0]  kbd_addr, ms_addr;
reg [7:0]  kbd_handler, ms_handler;
reg        kbd_srq, ms_srq;
reg [2:0]  kbd_led;
reg [15:0] kbd_mods;                  /* R2 bits of held modifier keys */
reg signed [15:0] ms_dx, ms_dy;
reg        ms_btn, ms_changed;
reg [15:0] poll_timer;                /* VIA clocks to the next autopoll */
reg        poll_due;
reg        adb_ans;

/* I2C */
reg [6:0]  i2c_dev;                   /* current device (7-bit) */
reg [7:0]  i2c_pos;                   /* current sub-address / pointer */
reg [7:0]  athens [0:7];
reg [7:0]  tda [0:7];                 /* TDA7433 audio processor @0x45 */

/* ------------------------------------------------------------------ */
/* I2C device model: presence and read data                             */
/* ------------------------------------------------------------------ */
/* DIMM in slot 1: the guest RAM size, rounded down to a size the SPD below describes */
wire [8:0] dimm_mb = (ram_size == 32'h0)       ? DIMM1_MB[8:0] :
                     (ram_size >= 32'h10000000) ? 9'd256 :
                     (ram_size >= 32'h08000000) ? 9'd128 :
                     (ram_size >= 32'h04000000) ? 9'd64  :
                     (ram_size >= 32'h02000000) ? 9'd32  : 9'd0;

function i2c_present(input [6:0] dev);
    i2c_present = (dev == 7'h57 && dimm_mb != 9'd0) ||
                  (dev == 7'h28) || (dev == 7'h53) || (dev == 7'h45);
endfunction

/* JEDEC PC100 SDRAM SPD for one single-row DIMM of dimm_mb. */
function [7:0] spd_byte(input [7:0] a);
    reg [7:0] cols, dens;
    begin
        case (dimm_mb)
            32:      begin cols = 8'd8;  dens = 8'h08; end
            64:      begin cols = 8'd9;  dens = 8'h10; end
            256:     begin cols = 8'd11; dens = 8'h40; end
            default: begin cols = 8'd10; dens = 8'h20; end   /* 128 */
        endcase
        case (a)
            8'd0:  spd_byte = 8'h80;  /* bytes written */
            8'd1:  spd_byte = 8'h08;  /* 256-byte device */
            8'd2:  spd_byte = 8'h04;  /* SDRAM */
            8'd3:  spd_byte = 8'd12;  /* row address bits */
            8'd4:  spd_byte = cols;   /* column address bits */
            8'd5:  spd_byte = 8'h01;  /* module rows */
            8'd6:  spd_byte = 8'h40;  /* data width 64 */
            8'd7:  spd_byte = 8'h00;
            8'd8:  spd_byte = 8'h01;  /* LVTTL */
            8'd9:  spd_byte = 8'hA0;  /* tCK 10 ns */
            8'd10: spd_byte = 8'h60;  /* tAC 6 ns */
            8'd11: spd_byte = 8'h00;  /* non-ECC */
            8'd12: spd_byte = 8'h80;  /* refresh 15.625 us, self */
            8'd13: spd_byte = 8'h08;  /* x8 parts */
            8'd14: spd_byte = 8'h00;
            8'd15: spd_byte = 8'h01;  /* tCCD 1 clk */
            8'd16: spd_byte = 8'h8F;  /* bursts 1,2,4,8,page */
            8'd17: spd_byte = 8'h04;  /* 4 internal banks */
            8'd18: spd_byte = 8'h06;  /* CAS 2,3 */
            8'd19: spd_byte = 8'h01;
            8'd20: spd_byte = 8'h01;
            8'd21: spd_byte = 8'h00;
            8'd22: spd_byte = 8'h0E;
            8'd23: spd_byte = 8'hA0;  /* tCK at CL-1 */
            8'd24: spd_byte = 8'h60;
            8'd27: spd_byte = 8'h14;  /* tRP 20 ns */
            8'd28: spd_byte = 8'h0F;  /* tRRD 15 ns */
            8'd29: spd_byte = 8'h14;  /* tRCD 20 ns */
            8'd30: spd_byte = 8'h2D;  /* tRAS 45 ns */
            8'd31: spd_byte = dens;   /* row density */
            8'd32: spd_byte = 8'h20;
            8'd33: spd_byte = 8'h10;
            8'd34: spd_byte = 8'h20;
            8'd35: spd_byte = 8'h10;
            8'd62: spd_byte = 8'h12;  /* SPD rev 1.2 */
            8'd63: spd_byte = spd_csum(cols, dens);
            default: spd_byte = 8'h00;
        endcase
    end
endfunction

function [7:0] spd_csum(input [7:0] cols, input [7:0] dens);
    spd_csum = 8'h80 + 8'h08 + 8'h04 + 8'd12 + cols + 8'h01 + 8'h40 + 8'h01 +
               8'hA0 + 8'h60 + 8'h80 + 8'h08 + 8'h01 + 8'h8F + 8'h04 + 8'h06 +
               8'h01 + 8'h01 + 8'h0E + 8'hA0 + 8'h60 + 8'h14 + 8'h0F + 8'h14 +
               8'h2D + dens + 8'h20 + 8'h10 + 8'h20 + 8'h10 + 8'h12;
endfunction

/* Whisper personality card ID EEPROM (256 bytes) */
function [7:0] perch_byte(input [7:0] a);
    case (a)
        8'd0:  perch_byte = 8'h0F; 8'd1:  perch_byte = 8'hAA;
        8'd2:  perch_byte = 8'h55; 8'd3:  perch_byte = 8'hAA;
        8'd4:  perch_byte = "W";   8'd5:  perch_byte = "h";
        8'd6:  perch_byte = "i";   8'd7:  perch_byte = "s";
        8'd8:  perch_byte = "p";   8'd9:  perch_byte = "e";
        8'd10: perch_byte = "r";   8'd15: perch_byte = 8'h02;
        default: perch_byte = (a >= 8'd32 && a != 8'd255) ? 8'hFF : 8'h00;
    endcase
endfunction

function [7:0] i2c_read(input [6:0] dev, input [7:0] pos);
    case (dev)
        7'h57:   i2c_read = spd_byte(pos);
        7'h53:   i2c_read = perch_byte(pos);
        7'h28:   i2c_read = athens[pos[2:0]];
        7'h45:   i2c_read = (pos[3:0] <= 4'd6) ? tda[pos[2:0]] : 8'hFF;
        default: i2c_read = 8'hFF;
    endcase
endfunction

/* ------------------------------------------------------------------ */
/* Backdoor                                                             */
/* ------------------------------------------------------------------ */
assign bd_rdata = bd_addr[8] ? (bd_addr[1:0] == 2'd0 ? rtc[31:24] :
                                bd_addr[1:0] == 2'd1 ? rtc[23:16] :
                                bd_addr[1:0] == 2'd2 ? rtc[15:8]  : rtc[7:0])
                             : pram[bd_addr[7:0]];

/* ------------------------------------------------------------------ */
/* Response helpers (blocking, used inside the clocked block)           */
/* ------------------------------------------------------------------ */
task resp_header(input [7:0] typ, input [7:0] flag);
    begin
        out_buf[0] = typ;
        out_buf[1] = flag;
        out_buf[2] = in_buf[1];
        out_count  = 5'd3;
        out_pos    = 5'd0;
        open_ended = 1'b0;
        tail       = TAIL_ZERO;
    end
endtask

task resp_error(input [7:0] code);
    begin
        out_buf[0] = PKT_ERROR;
        out_buf[1] = code;
        out_buf[2] = in_buf[0];
        out_buf[3] = in_buf[1];
        out_count  = 5'd4;
        out_pos    = 5'd0;
        open_ended = 1'b0;
        tail       = TAIL_ZERO;
    end
endtask

task append(input [7:0] b);
    begin
        out_buf[out_count[3:0]] = b;
        out_count = out_count + 5'd1;
    end
endtask

/*
 * Writes of in_buf[first..in_count-1] (PRAM, I2C) run one byte per clock
 * in the write engine below instead of a 28-way loop in one clock (FPGA
 * size: 28 write ports into the 256-byte PRAM). They finish within 32
 * clocks, long before the host can see the reply or send the next packet.
 */
reg       wq_on;
reg       wq_i2c;          /* 0: PRAM, 1: I2C */
reg [5:0] wq_k, wq_end, wq_first;
reg [7:0] wq_base;         /* PRAM: address of in_buf[4] */

task i2c_write_bytes(input [5:0] first);
    begin
        wq_on = 1'b1; wq_i2c = 1'b1; wq_k = first; wq_first = first; wq_end = in_count;
    end
endtask

task pram_write_bytes(input [7:0] base);
    begin
        wq_on = 1'b1; wq_i2c = 1'b0; wq_k = 6'd4; wq_first = 6'd4; wq_end = in_count; wq_base = base;
    end
endtask

/* one byte of the write engine */
task wq_step;
    reg [7:0] b;
    begin
        if (wq_k < wq_end && wq_k < 6'd32) begin
            b = in_buf[wq_k[4:0]];
            if (!wq_i2c)
                pram[wq_base + {2'b00, wq_k} - 8'd4] = b;
            else begin
                if (i2c_dev == 7'h28) athens[i2c_pos[2:0]] = b;
                if (i2c_dev == 7'h45) begin
                    /* first byte = sub-address (bit 4 = auto-increment) */
                    if (wq_k == wq_first) i2c_pos = {4'h0, b[3:0]};
                    else if (i2c_pos[3:0] <= 4'd6) tda[i2c_pos[2:0]] = b;
                    if (wq_k == wq_first) i2c_pos = i2c_pos - 8'd1;
                end
                i2c_pos = i2c_pos + 8'd1;
            end
            wq_k = wq_k + 6'd1;
        end else
            wq_on = 1'b0;
    end
endtask

/* ------------------------------------------------------------------ */
/* ADB devices                                                          */
/* ------------------------------------------------------------------ */
function [15:0] kmod(input [6:0] k);          /* Talk R2 bit of a modifier key */
    case (k)
        7'h33:        kmod = 16'h4000;        /* Delete */
        7'h39:        kmod = 16'h2000;        /* Caps Lock */
        7'h7F:        kmod = 16'h1000;        /* Power */
        7'h36, 7'h7D: kmod = 16'h0800;        /* Control */
        7'h38, 7'h7B: kmod = 16'h0400;        /* Shift */
        7'h3A, 7'h7C: kmod = 16'h0200;        /* Option */
        7'h37:        kmod = 16'h0100;        /* Command */
        7'h47:        kmod = 16'h0080;        /* keypad Clear */
        7'h6B:        kmod = 16'h0040;        /* F14 / Scroll Lock */
        default:      kmod = 16'h0000;
    endcase
endfunction

function [7:0] kcode(input [7:0] e);           /* right modifiers as left ones */
    case (e[6:0])
        7'h7B:   kcode = {e[7], 7'h38};
        7'h7C:   kcode = {e[7], 7'h3A};
        7'h7D:   kcode = {e[7], 7'h36};
        default: kcode = e;
    endcase
endfunction

function signed [15:0] clamp7(input signed [15:0] v);
    clamp7 = (v < -16'sd64) ? -16'sd64 : (v > 16'sd63) ? 16'sd63 : v;
endfunction

task kbd_reset;
    begin
        kbd_addr = 4'd2; kbd_handler = 8'd2; kbd_srq = 1'b0; kbd_led = 3'd7;
        kq_wr = 4'd0; kq_rd = 4'd0; kq_n = 5'd0; kbd_mods = 16'h0;
    end
endtask

task ms_reset;
    begin
        ms_addr = 4'd3; ms_handler = 8'd1; ms_srq = 1'b1;
        ms_dx = 16'sd0; ms_dy = 16'sd0; ms_btn = 1'b0; ms_changed = 1'b0;
    end
endtask

/* Talk to the keyboard (dev 0) or mouse (dev 1): appends the data, adb_ans = answered */
task adb_talk(input dev, input [1:0] r);
    reg signed [15:0] cx, cy;
    reg [15:0] r2;
    begin
        adb_ans = 1'b0;
        if (r == 2'd3) begin
            adb_ans = 1'b1;
            append({1'b0, 1'b1, dev ? ms_srq : kbd_srq, 1'b0, rtc_div[3:0]});
            append(dev ? ms_handler : kbd_handler);
        end else if (dev) begin
            if (r == 2'd0 && (ms_dx != 16'sd0 || ms_dy != 16'sd0 || ms_changed)) begin
                adb_ans = 1'b1;
                cx = clamp7(ms_dx);
                cy = clamp7(ms_dy);
                append({~ms_btn, cy[6:0]});
                append({1'b1, cx[6:0]});
                ms_dx = ms_dx - cx;
                ms_dy = ms_dy - cy;
                ms_changed = 1'b0;
            end
        end else begin
            if (r == 2'd0 && kq_n != 5'd0) begin
                adb_ans = 1'b1;
                append(kcode(kq[kq_rd]));
                kq_rd = kq_rd + 4'd1;
                kq_n  = kq_n - 5'd1;
                if (kq_n != 5'd0) begin
                    append(kcode(kq[kq_rd]));
                    kq_rd = kq_rd + 4'd1;
                    kq_n  = kq_n - 5'd1;
                end else
                    append(8'hFF);
                if (kq_n == 5'd0) kbd_srq = 1'b0;
            end else if (r == 2'd2) begin
                adb_ans = 1'b1;
                r2 = (16'hFFF8 | {13'h0, kbd_led}) & ~kbd_mods;
                append(r2[15:8]);
                append(r2[7:0]);
            end
        end
    end
endtask

/* Listen R3 (new address / handler), data in in_buf[2..3] */
task adb_listen3(input dev);
    begin
        case (in_buf[3])
            8'h00: if (dev) begin ms_addr = in_buf[2][3:0]; ms_srq = in_buf[2][5]; end
                   else begin kbd_addr = in_buf[2][3:0]; kbd_srq = in_buf[2][5]; end
            8'hFE: if (dev) ms_addr = in_buf[2][3:0]; else kbd_addr = in_buf[2][3:0];
            8'h01, 8'h02: if (dev) ms_handler = in_buf[3]; else kbd_handler = in_buf[3];
            default: ;                    /* keyboard 3, mouse 4 (extended): not supported */
        endcase
    end
endtask

task adb_command;
    reg [7:0] c;
    reg [3:0] a;
    begin
        c = in_buf[1];
        a = c[7:4];
        resp_header(PKT_ADB, 8'h80);
        if (c[3:0] == 4'h0) begin             /* SendReset */
            kbd_reset;
            ms_reset;
        end else if (c[3:2] == 2'b10) begin   /* Listen */
            if (in_count >= 6'd4) begin
                if (a == ms_addr && c[1:0] == 2'd3) adb_listen3(1'b1);
                else if (a == kbd_addr && c[1:0] == 2'd3) adb_listen3(1'b0);
                else if (a == kbd_addr && c[1:0] == 2'd2) kbd_led = in_buf[3][2:0];
            end
        end else if (c[3:2] == 2'b11) begin   /* Talk */
            if (a == ms_addr) adb_talk(1'b1, c[1:0]);
            else if (a == kbd_addr) adb_talk(1'b0, c[1:0]);
            else adb_ans = 1'b0;
            if (!adb_ans) out_buf[1] = 8'h82;
        end                                   /* Flush, others: ok */
    end
endtask

task process_packet;
    integer k;
    reg [15:0] a16;
    begin
        a16 = {in_buf[2], in_buf[3]};
        if (in_count < 6'd2) begin
            out_buf[1] = 8'd0; /* keep lint quiet about partial init */
            resp_error(8'd3);
        end else if (in_buf[0] == PKT_ADB) begin
            adb_command;
        end else if (in_buf[0] == PKT_PSEUDO) begin
            case (in_buf[1])
                8'h00: begin autopoll = 1'b0; one_sec_mode = 8'd0; resp_header(PKT_PSEUDO, 8'd0); end
                8'h01: begin autopoll = (in_buf[2] != 8'd0); resp_header(PKT_PSEUDO, 8'd0); end
                8'h02: begin /* READ_MCU_MEM */
                    resp_header(PKT_PSEUDO, 8'd0);
                    open_ended = 1'b1;
                    if (a16 >= 16'h0100 && a16 <= 16'h01FF) begin
                        pram_ptr = a16[7:0];
                        tail     = TAIL_PRAM;
                    end else if (a16 >= 16'h0F00) begin
                        /* Cuda firmware header: no copyright, 0x0019, version 2.29 */
                        append(8'h00); append(8'h00); append(8'h19);
                        append(8'h00); append(8'h02); append(8'h00); append(8'h29);
                    end
                end
                8'h03: begin /* GET_REAL_TIME */
                    resp_header(PKT_PSEUDO, 8'd0);
                    append(rtc[31:24]); append(rtc[23:16]); append(rtc[15:8]); append(rtc[7:0]);
                end
                8'h07: begin /* READ_PRAM */
                    if (a16 <= 16'h00FF) begin
                        resp_header(PKT_PSEUDO, 8'd0);
                        pram_ptr   = a16[7:0];
                        tail       = TAIL_PRAM;
                        open_ended = 1'b1;
                    end else resp_error(8'd4);
                end
                8'h08: begin /* WRITE_MCU_MEM */
                    if (a16 >= 16'h0100 && a16 <= 16'h01FF)
                        pram_write_bytes(a16[7:0]);
                    resp_header(PKT_PSEUDO, 8'd0);
                end
                8'h09: begin /* SET_REAL_TIME */
                    resp_header(PKT_PSEUDO, 8'd0);
                    rtc     = {in_buf[2], in_buf[3], in_buf[4], in_buf[5]};
                    rtc_div = 20'd0;
                end
                8'h0C: begin /* WRITE_PRAM */
                    if (a16 <= 16'h00FF) begin
                        pram_write_bytes(a16[7:0]);
                        resp_header(PKT_PSEUDO, 8'd0);
                    end else resp_error(8'd4);
                end
                8'h13: begin file_server = (in_buf[2] != 8'd0); resp_header(PKT_PSEUDO, 8'd0); end
                8'h14: begin poll_rate = in_buf[2]; resp_header(PKT_PSEUDO, 8'd0); end
                8'h16: begin resp_header(PKT_PSEUDO, 8'd0); append(poll_rate); end
                8'h19: begin dev_bitmap = a16; resp_header(PKT_PSEUDO, 8'd0); end
                8'h1A: begin resp_header(PKT_PSEUDO, 8'd0); append(dev_bitmap[15:8]); append(dev_bitmap[7:0]); end
                8'h1B: begin one_sec_mode = in_buf[2]; sec_full = 1'b1; sec_tick = 1'b0; resp_header(PKT_PSEUDO, 8'd0); end
                8'h21: begin power_msgs = (in_buf[2] != 8'd0); resp_header(PKT_PSEUDO, 8'd0); end
                8'h22: begin /* READ_WRITE_I2C: [1,22,addr,data...] */
                    if (!i2c_present(in_buf[2][7:1])) resp_error(8'd5);
                    else begin
                        resp_header(PKT_PSEUDO, 8'd0);
                        i2c_dev = in_buf[2][7:1];
                        i2c_pos = 8'd0;
                        i2c_write_bytes(6'd3);
                        if (in_buf[2][0]) begin
                            open_ended = 1'b1;
                            tail       = TAIL_I2C;
                        end
                    end
                end
                8'h25: begin /* COMB_FMT_I2C: [1,25,addr,sub,addr1,data...] */
                    if (in_count < 6'd5 || (in_buf[2][7:1] != in_buf[4][7:1]) ||
                        !i2c_present(in_buf[2][7:1])) resp_error(8'd5);
                    else begin
                        resp_header(PKT_PSEUDO, 8'd0);
                        i2c_dev = in_buf[2][7:1];
                        i2c_pos = in_buf[3];
                        if (in_buf[4][0]) begin
                            open_ended = 1'b1;
                            tail       = TAIL_I2C;
                        end else
                            i2c_write_bytes(6'd5);
                    end
                end
                8'h0A, 8'h11: begin /* POWER_DOWN / RESTART: no reply (a real
                    Cuda drops the power / resets the board at once); latch the
                    request for the host */
                    if (in_buf[1] == 8'h0A) pwr_off_r = 1'b1;
                    else                    pwr_restart_r = 1'b1;
                    out_count  = 5'd0;
                    out_pos    = 5'd0;
                    open_ended = 1'b0;
                end
                8'h0B, 8'h0D, 8'h23, 8'h24, 8'h26:
                    resp_header(PKT_PSEUDO, 8'd0);
                default: resp_error(8'd2);
            endcase
        end else
            resp_error(8'd1);
    end
endtask

/* Next byte Cuda -> host. Returns via sr / treq_n (blocking temps). */
reg [7:0] nb;
reg       nb_last;
task next_out_byte;
    begin
        nb      = sr;
        nb_last = 1'b0;
        if (out_pos < out_count) begin
            nb      = out_buf[out_pos[3:0]];
            out_pos = out_pos + 5'd1;
            if (!open_ended && out_pos >= out_count) nb_last = 1'b1;
        end else if (open_ended) begin
            case (tail)
                TAIL_PRAM: begin nb = pram[pram_ptr]; pram_ptr = pram_ptr + 8'd1; end
                TAIL_I2C:  begin nb = i2c_read(i2c_dev, i2c_pos); i2c_pos = i2c_pos + 8'd1; end
                default:   nb = 8'h00;
            endcase
        end else begin
            out_count = 5'd0;
            nb_last   = 1'b1;
        end
    end
endtask

/* ------------------------------------------------------------------ */
/* Port B change -> Cuda reaction (evaluated on the new port B value)   */
/* ------------------------------------------------------------------ */
wire [7:0] orb_next  = (we && addr[12:9] == 4'h0) || (we && addr[12:9] == 4'hF)
                       ? wdata[7:0] : orb;
wire [7:0] pb_out    = orb_next & ddrb;
wire       new_tip   = pb_out[5];      /* 1 = TIP negated */
wire       new_ack   = pb_out[4];
wire       cuda_live = (ddrb[5:3] == 3'b110);
/* After POWER_DOWN / RESTART_SYSTEM a real Cuda has cut the power / reset the
 * board, so the host never sees another Cuda event. Here the CPU keeps running
 * until the host (g3core powerwatch, 100 ms poll) stops it, so Cuda goes
 * silent: no SR interrupt, no TREQ, no unsolicited packets, handshake
 * ignored. Without this, the idle SR interrupt that ends the host -> Cuda
 * transaction came with TREQ negated and no reply queued; Mac OS X 10.1
 * AppleCuda (xnu iokit/Drivers/platform/drvAppleCuda, cuda_poll in
 * CUDA_STATE_ATTN_EXPECTED) reads port B state 0x38 (kCudaIllegalState) and
 * panics "CUDA - TODO CHECK FOR TRANSACTION TYPE AND ERROR" right after
 * "CPU halted" on every Shut Down (docs/osx_shutdown.md). */
wire       cuda_dead = pwr_off_r | pwr_restart_r;

/* ------------------------------------------------------------------ */
/* Main clocked block                                                   */
/* ------------------------------------------------------------------ */
integer i;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        orb <= 8'h00; ora <= 8'h00; ddrb <= 8'h00; ddra <= 8'h00;
        sr <= 8'h00; acr <= 8'h00; pcr <= 8'h00; ier <= 8'h00; ifr <= 7'h00;
        t1_cnt <= 16'hFFFF; t1_latch <= 16'hFFFF; t2_cnt <= 16'hFFFF;
        t2_latch_lo <= 8'hFF; t1_armed <= 1'b0; t2_armed <= 1'b0;
        via_div <= 8'd0;
        rdata <= 32'h0; ack <= 1'b0;
        treq_n <= 1'b1;
        old_tip <= 1'b1; old_ack <= 1'b1;
        in_count = 6'd0; out_count = 5'd0; out_pos = 5'd0;
        open_ended = 1'b0; tail = TAIL_ZERO; pram_ptr = 8'd0;
        process_pending = 1'b0;
        wq_on = 1'b0; wq_i2c = 1'b0; wq_k = 6'd0; wq_end = 6'd0; wq_first = 6'd0; wq_base = 8'd0;
        sr_timer <= 8'd0; treq_timer <= 8'd0;
        /* rtc and pram are battery-backed on a real Cuda: not reset here (chipset
           reset = guest Restart / start-up), only set at FPGA configuration (initial
           below) and by the backdoor (host save/restore, seam v3.6) */
        rtc_div = 20'd0;
        autopoll = 1'b0; file_server = 1'b0; power_msgs = 1'b0;
        pwr_off_r = 1'b0; pwr_restart_r = 1'b0;
        poll_rate = 8'd11; one_sec_mode = 8'd0; dev_bitmap = 16'h0000;
        sec_tick = 1'b0; sec_full = 1'b1;
        kbd_reset;
        ms_reset;
        for (i = 0; i < 16; i = i + 1) kq[i] = 8'h00;
        poll_timer = 16'd0; poll_due = 1'b0; adb_ans = 1'b0;
        i2c_dev = 7'h00; i2c_pos = 8'd0;
        for (i = 0; i < 8; i = i + 1) begin athens[i] = 8'h00; tda[i] = 8'h00; end
        athens[1] = 8'd2; athens[2] = 8'd2; athens[6] = 8'h62;
        for (i = 0; i < 16; i = i + 1) out_buf[i] = 8'h00;
        for (i = 0; i < 32; i = i + 1) in_buf[i] = 8'h00;
    end else begin
        ack <= 1'b0;
        /* IFR: every set and clear of this clock is collected and merged once,
           after the bus access: ifr <= ((ifr & ~ack) | set) & ~arm. A flag set
           in the same clock as an ack (IFR write, T1CL/T2CL read, T1LH write,
           SR access) survives, so the interrupt is not lost (it was: the bus
           assignment came last and won). A timer re-arm write (T1CH, T2CH)
           still clears unconditionally: it loads a new count, so an expiry of
           the old count in the same clock is stale. */
        ifr_set = 7'h00; ifr_ack = 7'h00; ifr_arm = 7'h00;

        /* ---------------- VIA clock ---------------- */
        via_div <= via_tick ? VIA_DIV[7:0] - 8'd1 : via_div - 8'd1;

        if (via_tick) begin
            /* T1 */
            if (t1_cnt == 16'h0000) begin
                if (t1_armed) ifr_set[6] = 1'b1;
                if (acr[6]) t1_cnt <= t1_latch;
                else begin t1_cnt <= 16'hFFFF; t1_armed <= 1'b0; end
            end else
                t1_cnt <= t1_cnt - 16'd1;
            /* T2 (timed mode) */
            if (t2_cnt == 16'h0000) begin
                if (t2_armed && !acr[5]) ifr_set[5] = 1'b1;
                t2_armed <= 1'b0;
            end
            if (!acr[5]) t2_cnt <= t2_cnt - 16'd1;

            /* RTC */
            if (rtc_div == 20'd783359) begin
                rtc_div = 20'd0;
                rtc     = rtc + 32'd1;
                if (one_sec_mode != 8'd0) begin
                    if (sec_tick) sec_full = 1'b1;    /* previous one missed */
                    sec_tick = 1'b1;
                end
            end else
                rtc_div = rtc_div + 20'd1;

            /* autopoll interval (poll_rate ms of 783 VIA clocks) */
            if (poll_timer == 16'd0) begin
                poll_timer = {8'h0, (poll_rate == 8'd0) ? 8'd1 : poll_rate} * 16'd783;
                poll_due   = 1'b1;
            end else
                poll_timer = poll_timer - 16'd1;

            /* Cuda timers */
            if (sr_timer != 8'd0) begin
                if (sr_timer == 8'd1 && !cuda_dead) ifr_set[2] = 1'b1;
                sr_timer <= sr_timer - 8'd1;
            end
            if (treq_timer != 8'd0) begin
                if (treq_timer == 8'd1 && !cuda_dead) treq_n <= 1'b0;
                treq_timer <= treq_timer - 8'd1;
            end
        end

        /* ---------------- backdoor (HPS / sim save-restore) ---------------- */
        if (bd_we) begin
            if (bd_addr[8]) begin
                case (bd_addr[1:0])
                    2'd0: rtc[31:24] = bd_wdata;
                    2'd1: rtc[23:16] = bd_wdata;
                    2'd2: rtc[15:8]  = bd_wdata;
                    default: rtc[7:0] = bd_wdata;
                endcase
            end else
                pram[bd_addr[7:0]] = bd_wdata;
        end

        /* ---------------- ADB input events ---------------- */
        if (adb_kbd_stb) begin
            if (kq_n != 5'd16) begin
                if (kq_n == 5'd0) kbd_srq = 1'b1;   /* service request with the first event */
                kq[kq_wr] = adb_kbd_code;
                kq_wr = kq_wr + 4'd1;
                kq_n  = kq_n + 5'd1;
            end
            if (adb_kbd_code[7]) kbd_mods = kbd_mods & ~kmod(adb_kbd_code[6:0]);
            else                 kbd_mods = kbd_mods |  kmod(adb_kbd_code[6:0]);
        end
        if (adb_mouse_stb) begin
            ms_dx = ms_dx + {{8{adb_mouse_dx[7]}}, adb_mouse_dx};
            ms_dy = ms_dy + {{8{adb_mouse_dy[7]}}, adb_mouse_dy};
            if (adb_mouse_btn != ms_btn) ms_changed = 1'b1;
            ms_btn = adb_mouse_btn;
        end

        /* ---------------- PRAM / I2C write engine ---------------- */
        if (wq_on) wq_step;

        /* ---------------- packet processing ---------------- */
        if (process_pending) begin
            process_pending = 1'b0;
            process_packet;
            in_count = 6'd0;
            if (out_count != 5'd0) treq_timer <= D_TREQ;
        end

        /* Unsolicited packets (autopoll, one-second) start only once the host
         * has read SR after the previous SR interrupt (!ifr[2]). Otherwise, at
         * the end of a transaction, the idle dummy flag and the new packet's
         * flag can both be set before a slow host reads SR once (ROM Cuda
         * Manager ffc0a1dc..ffc0a1e4, an interrupt in between): that read
         * clears both, TREQ stays asserted with no SR interrupt, and the next
         * send waits for TREQ forever (9.2.2 board stall, docs/debug_922_crash.md
         * section 14). */
        /* ---------------- ADB autopoll (unsolicited) ----------------
         * When idle like the one-second packets, and before them: mouse,
         * then keyboard; a device with data answers Talk R0 in a
         * [0, 0xC0, cmd, data] packet. */
        if (poll_due && cuda_live && !cuda_dead && old_tip && treq_n && treq_timer == 8'd0 &&
            sr_timer == 8'd0 && !ifr[2] && out_count == 5'd0 && in_count == 6'd0 && !process_pending) begin
            poll_due = 1'b0;
            if (autopoll) begin
                out_buf[0] = PKT_ADB;
                out_buf[1] = 8'hC0;
                out_count  = 5'd3;
                out_pos    = 5'd0;
                open_ended = 1'b0;
                tail       = TAIL_ZERO;
                adb_ans    = 1'b0;
                if (ms_srq) begin
                    out_buf[2] = {ms_addr, 4'hC};
                    adb_talk(1'b1, 2'd0);
                end
                if (!adb_ans && kbd_srq) begin
                    out_count  = 5'd3;
                    out_buf[2] = {kbd_addr, 4'hC};
                    adb_talk(1'b0, 2'd0);
                end
                if (adb_ans) begin
                    treq_n   <= 1'b0;
                    sr_timer <= D_ASYNC_SR;
                end else
                    out_count = 5'd0;
            end
        end

        /* ---------------- one-second packets (unsolicited) ----------------
         * Cuda ERS, as summarised by DingusPPC's ViaCuda::autopoll_handler:
         * only when idle (TIP negated, no response pending). Mode 1, the first
         * packet after ONE_SECOND_MODE, a missed tick or every 4th second:
         * [1, 0, 3, rtc]; mode 2: [1, 0, 3]; mode 3: [3] (tick). TREQ is
         * asserted and an SR interrupt draws the host's attention. */
        if (sec_tick && cuda_live && !cuda_dead && old_tip && treq_n && treq_timer == 8'd0 &&
            sr_timer == 8'd0 && !ifr[2] && out_count == 5'd0 && in_count == 6'd0 && !process_pending) begin
            sec_tick   = 1'b0;
            out_pos    = 5'd0;
            open_ended = 1'b0;
            tail       = TAIL_ZERO;
            if (sec_full || rtc[1:0] == 2'd0 || one_sec_mode == 8'd1) begin
                out_buf[0] = PKT_PSEUDO; out_buf[1] = 8'd0; out_buf[2] = 8'h03;
                out_buf[3] = rtc[31:24]; out_buf[4] = rtc[23:16];
                out_buf[5] = rtc[15:8];  out_buf[6] = rtc[7:0];
                out_count  = 5'd7;
            end else if (one_sec_mode == 8'd2) begin
                out_buf[0] = PKT_PSEUDO; out_buf[1] = 8'd0; out_buf[2] = 8'h03;
                out_count  = 5'd3;
            end else begin
                out_buf[0] = PKT_TICK;
                out_count  = 5'd1;
            end
            sec_full = 1'b0;
            treq_n   <= 1'b0;
            sr_timer <= D_ASYNC_SR;
        end

        /* ---------------- bus access ---------------- */
        if (we || re) begin
            ack <= 1'b1;
            case (addr[12:9])
                4'h0, 4'hF: begin               /* ORB (handshake / no handshake) */
                    if (re) rdata <= {24'h0, portb_read};
                    if (we) orb <= wdata[7:0];
                end
                4'h1: begin
                    if (re) rdata <= {24'h0, ora & ddra};
                    if (we) ora <= wdata[7:0];
                end
                4'h2: begin if (re) rdata <= {24'h0, ddrb}; if (we) ddrb <= wdata[7:0]; end
                4'h3: begin if (re) rdata <= {24'h0, ddra}; if (we) ddra <= wdata[7:0]; end
                4'h4: begin                     /* T1CL */
                    if (re) begin rdata <= {24'h0, t1_cnt[7:0]}; ifr_ack[6] = 1'b1; end
                    if (we) t1_latch[7:0] <= wdata[7:0];
                end
                4'h5: begin                     /* T1CH */
                    if (re) rdata <= {24'h0, t1_cnt[15:8]};
                    if (we) begin
                        t1_latch[15:8] <= wdata[7:0];
                        t1_cnt   <= {wdata[7:0], t1_latch[7:0]};
                        t1_armed <= 1'b1;
                        ifr_arm[6] = 1'b1;
                    end
                end
                4'h6: begin
                    if (re) rdata <= {24'h0, t1_latch[7:0]};
                    if (we) t1_latch[7:0] <= wdata[7:0];
                end
                4'h7: begin
                    if (re) rdata <= {24'h0, t1_latch[15:8]};
                    if (we) begin t1_latch[15:8] <= wdata[7:0]; ifr_ack[6] = 1'b1; end
                end
                4'h8: begin                     /* T2CL */
                    if (re) begin rdata <= {24'h0, t2_cnt[7:0]}; ifr_ack[5] = 1'b1; end
                    if (we) t2_latch_lo <= wdata[7:0];
                end
                4'h9: begin                     /* T2CH */
                    if (re) rdata <= {24'h0, t2_cnt[15:8]};
                    if (we) begin
                        t2_cnt   <= {wdata[7:0], t2_latch_lo};
                        t2_armed <= 1'b1;
                        ifr_arm[5] = 1'b1;
                    end
                end
                4'hA: begin                     /* SR */
                    if (re) rdata <= {24'h0, sr};
                    if (we) sr <= wdata[7:0];
                    ifr_ack[2] = 1'b1;
                end
                4'hB: begin if (re) rdata <= {24'h0, acr}; if (we) acr <= wdata[7:0]; end
                4'hC: begin if (re) rdata <= {24'h0, pcr}; if (we) pcr <= wdata[7:0]; end
                4'hD: begin                     /* IFR */
                    if (re) rdata <= {24'h0, irq_any, ifr};
                    if (we) ifr_ack = ifr_ack | wdata[6:0];
                end
                4'hE: begin                     /* IER */
                    if (re) rdata <= {24'h0, 1'b1, ier[6:0]};
                    if (we) begin
                        if (wdata[7]) ier <= {1'b0, ier[6:0] | wdata[6:0]};
                        else          ier <= {1'b0, ier[6:0] & ~wdata[6:0]};
                    end
                end
                default: if (re) rdata <= 32'h0;
            endcase
        end
        ifr <= ((ifr & ~ifr_ack) | ifr_set) & ~ifr_arm;

        /* ---------------- Cuda handshake ---------------- */
        if (cuda_live && !cuda_dead && (new_tip != old_tip || new_ack != old_ack)) begin
            old_tip <= new_tip;
            old_ack <= new_ack;
            if (new_tip) begin
                /* TIP negated */
                if (new_ack) begin
                    treq_n <= 1'b1;
                    if (in_count != 6'd0) process_pending = 1'b1;
                    else begin
                        /* end of a Cuda -> host transaction: response done */
                        out_count  = 5'd0;
                        out_pos    = 5'd0;
                        open_ended = 1'b0;
                    end
                end else begin
                    /* attention / sync */
                    treq_n     <= 1'b0;
                    treq_timer <= 8'd0;
                    in_count   = 6'd0;
                    out_count  = 5'd0;
                    out_pos    = 5'd0;
                    open_ended = 1'b0;
                end
                sr_timer <= D_IDLE_SR;
            end else if (acr[4]) begin
                /* host -> Cuda */
                if (in_count < 6'd32) begin
                    in_buf[in_count[4:0]] = (we && addr[12:9] == 4'hA) ? wdata[7:0] : sr;
                    in_count = in_count + 6'd1;
                end
                sr_timer <= D_IN_SR;
            end else begin
                /* Cuda -> host */
                next_out_byte;
                sr <= nb;
                if (nb_last) treq_n <= 1'b1;
                sr_timer <= D_OUT_SR;
            end
        end
    end
end

endmodule

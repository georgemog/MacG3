/*
 * swim3.v -- Apple SWIM3 floppy controller + one 1.44 MB SuperDrive (Heathrow +0x15000)
 *
 * Sector-level model (no flux): the drive holds a raw MFM image (2880 sectors = 1.44 MB HD, or
 * 1440 = 720 KB DD; 800 KB GCR is not supported) served by the host through a block-device port
 * (one 512-byte sector per request, the rtl/ata.v protocol). docs/swim3.md has the full story.
 *
 * Registers: one byte every 16 bytes (reg = addr[7:4]); names and bit meanings follow MAME's
 * swim3.cpp (Olivier Galibert) and Linux drivers/block/swim3.c (reference only, nothing copied):
 *   0 data      r: pop a read byte (PIO), w: push a write byte
 *   1 timer     counts down at 1 MHz, TIMER_DONE (intr bit 0) when it reaches 0
 *   2 error     read clears (0x80 data CRC, 0x40 address CRC, 0x04 overrun, 0x01 underrun)
 *   3 param     precompensation (stored, 0x77 at reset)
 *   4 phases    bits 2:0 CA0-CA2, bit 3 LSTRB (drive command on the rising edge)
 *   5 setup     bit 2 GCR (no IDs are found while set: the image is MFM)
 *   6 mode      w: clear bits, r: mode       7 w: set mode bits, r: status (handshake)
 *   8 intr      read clears: 0x20 error, 0x10 sense, 0x08 transfer done, 0x04 ID seen,
 *               0x02 step done, 0x01 timer done
 *   9 step      step count for DO_SEEK      10 ctrack  r: cylinder | head << 7 of the last ID
 *   11 csect    r: sector of the last ID, bit 7 = ID valid (cleared once the data field starts)
 *   12 gap/fmt  w: gap3, r: size code of the last ID (2)
 *   13 sect1    first sector to transfer; bit 6 = any sector, bit 7 = none (ID scan only)
 *   14 xfer     sectors to transfer         15 imask  interrupt enable (intr bits)
 * mode: 0x80 DO_SEEK (step `step` times in the drive's direction, then intr 0x02), 0x40 FORMAT,
 *   0x20 head select (SEL line, also bit 3 of the drive register index), 0x10 WRITE, 0x08 GO,
 *   0x04 drive 2 enable (no drive 2), 0x02 drive 1 enable, 0x01 interrupt enable (not gating).
 * status (reg 7 read): 0x80/0x40 FIFO bytes, 0x20 error, 0x10 a drive enabled, 0x08 + 0x04 sense
 *   line high, 0x02 interrupt pending.
 *
 * Drive (Sony/Apple 3.5" drive register file, index {SEL, CA2, CA1, CA0}):
 *   sense: 0 dir, 1 step done (1), 2 motor off, 3 disk switched (eject seen), 4/12 index (low
 *   during the index pulse), 5 SuperDrive (1), 6 double sided (1), 7 no drive (0), 8 no disk,
 *   9 not write protected, 10 not track 0, 11 tachometer, 13 MFM mode, 14 not ready, 15 DD media (low for
 *   HD: Mac OS reads 1.44 MB disks with 720 KB geometry if it is high)
 *   commands on LSTRB: 0 dir +, 4 dir -, 1 step, 2 motor on, 6 motor off, 7 eject, 9 MFM mode,
 *   13 GCR mode, 12 clear disk switched.
 * Only drive 1 (mode bit 1) answers; with it disabled the sense line reads high (no drive).
 *
 * Rotation: while the motor runs with a disk in, the sector under the head advances every
 * SECT_US (runtime: ctl_speed * 100 us, 0 = 1 ms; a real HD disk is ~11 ms). GO looks for IDs:
 * each sector boundary presents ID (ctrack, csect) with intr 0x04; when it matches sect1 a read
 * fetches the sector from the host and streams its 512 bytes to DBDMA channel 1 (or the data
 * register), then the next physical sectors follow directly (as MAME) until xfer reaches 0
 * (intr 0x08, GO cleared). A write takes the DBDMA byte stream through the SWIM3 escape code
 * ($99 $A1/$C2 mark, $99 $04 CRC, $99 $08 end, $99 $0F 512 raw bytes): the 512 data bytes after a
 * data address mark (A1 FB) are the sector, written to the host; $99 $08 ends the sector. FORMAT
 * + GO parses a whole track the same way, taking the sector number from each ID field (A1 FE).
 *
 * Trace (debug, seam TRACE): after trc_arm, the first 8192 register accesses go into a ring buffer (an access
 * equal to the previous one is not stored again), plus one entry per host request:
 *   access: [31] 0, [30] write, [29:26] reg, [25:18] data, [17:0] time in 16 us units (wraps every 4.2 s)
 *   request: [31] 1, [30] write, [29:18] LBA, [17:0] time
 *
 * Media: img_mounted (pulse) with img_sectors 2880 / 1440 inserts the disk; any other size, or
 * 0, removes it. Mounted or unmounted while a disk is in (OSD swap / eject): the disk goes out and the
 * drive stays empty until the guest ejects (command 7), then the mounted image goes in SWAP_US (2 s)
 * later. ctl_eject / ctl_insert (seam) eject / re-insert the mounted image (and drop mhold).
 */
`include "macg3_bus.vh"

module swim3 #(
    parameter integer SWAP_US = 2000000,      /* OSD swap: after the guest's eject, the new disk goes in this much later */
    parameter integer CLK_HZ = 66666667
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,
    output wire        irq,

    /* DBDMA channel 1: input = read data, output = write stream (rtl/ata.v conventions) */
    output wire        dma_ready,
    input  wire        dma_stb,
    input  wire [31:0] dma_wdata,
    input  wire [2:0]  dma_nbytes,
    output wire [31:0] dma_rdata,

    /* media (host) */
    input  wire        img_mounted,
    input  wire [31:0] img_sectors,
    input  wire        img_wp,
    input  wire        ctl_eject,
    input  wire        ctl_insert,
    input  wire [7:0]  ctl_speed,
    output wire [31:0] dbg,
    output wire [31:0] dbg_cnt,
    /* access trace (debug): arm clears and starts it; pop steps the read pointer */
    input  wire        trc_arm,
    input  wire        trc_pop,
    output reg  [31:0] trc_q,
    output wire [13:0] trc_n,

    /* block-device port, one sector per request */
    output reg         blk_req,
    output reg         blk_write,
    output reg  [31:0] blk_lba,
    input  wire        blk_ack,
    input  wire [11:0] blk_buf_addr,
    input  wire [15:0] blk_buf_wdata,
    input  wire        blk_buf_we,
    output wire [15:0] blk_buf_rdata
);

localparam integer US_DIV = CLK_HZ / 1000000;        /* clocks per microsecond */
localparam integer STEP_US = 100;                    /* per step pulse of DO_SEEK */
localparam integer TACH_US = 1667;                   /* 60 Hz tachometer square wave (300 rpm) */
localparam integer DRAIN_US = 100;                   /* read: wait for the DBDMA to take the tail */

localparam [3:0] ST_IDLE = 4'd0, ST_STEP = 4'd1, ST_IDW = 4'd2, ST_RFETCH = 4'd3,
                 ST_RSTREAM = 4'd4, ST_RDRAIN = 4'd5, ST_WPARSE = 4'd6, ST_WCOMMIT = 4'd7,
                 ST_ABORT = 4'd8;

/* ---------------- sector buffer ----------------
   The host (blk_buf_*, while a request is out) and the controller (b_*, while streaming or parsing)
   never use it at the same time, so one write port and one registered read port, each muxed, make
   a plain simple dual-port M10K (two write ports did not infer: 7.6 k ALMs of flip-flops). */
reg  [15:0] sbuf [0:255];
reg  [7:0]  b_addr;
reg         b_we;
reg  [15:0] b_wd;
reg  [15:0] buf_q;
wire        b_side;                 /* the controller owns the read port (defined below) */
wire [15:0] b_rd = buf_q;
assign blk_buf_rdata = buf_q;
wire [7:0]  w_addr = b_we ? b_addr : blk_buf_addr[7:0];
wire [15:0] w_data = b_we ? b_wd : blk_buf_wdata;
wire [7:0]  r_addr = b_side ? b_addr : blk_buf_addr[7:0];
always @(posedge clk) begin
    if (b_we || blk_buf_we) sbuf[w_addr] <= w_data;
    buf_q <= sbuf[r_addr];
end

/* ---------------- controller registers ---------------- */
reg  [7:0]  mode, setup, param, intr, imask, stepn, ctrack, csect, gap, sect1, xfer, err, timer;
reg  [3:0]  phases;
reg  [3:0]  st;

/* drive */
reg  [6:0]  cyl;
reg         dir, motor, disk_in, dskchg_n, mfm, mounted, hd, wp;
localparam [20:0] SWAP_N = SWAP_US;
reg  [20:0] swap_us;                 /* > 0: insert the mounted image when it reaches 1 */
reg         mhold;                    /* the host took the disk out under the guest: wait for its eject */
wire        drv1 = mode[1];
wire        head = mode[5];
wire [4:0]  spt  = hd ? 5'd18 : 5'd9;

/* timebase */
reg  [6:0]  us_cnt;
wire        us_tick = (us_cnt == US_DIV - 1);
reg  [15:0] rot_us;                 /* microseconds into the current sector */
reg  [4:0]  pos;                    /* sector index under the head, 0..spt-1 */
reg         sec_tick;               /* one clock: the next sector boundary passed */
wire [15:0] sect_us = (ctl_speed == 8'd0) ? 16'd1000 : {ctl_speed, 6'h0} + {ctl_speed, 5'h0} + {ctl_speed, 2'h0};
reg  [10:0] tach_us;
reg         tach;
reg  [7:0]  wait_us;                /* step / drain delays */
wire        spinning = disk_in && motor;
wire        index_n  = !(spinning && pos == 5'd0 && rot_us < {2'b0, sect_us[15:2]});

/* drive register file */
wire [3:0]  dreg = {head, phases[2:0]};
reg         sense_v;
always @(*) begin
    case (dreg)
        4'h0: sense_v = dir;
        4'h1: sense_v = 1'b1;
        4'h2: sense_v = !motor;
        4'h3: sense_v = !dskchg_n;
        4'h4, 4'hC: sense_v = index_n;
        4'h5: sense_v = 1'b1;
        4'h6: sense_v = 1'b1;
        4'h7: sense_v = 1'b0;
        4'h8: sense_v = !disk_in;
        4'h9: sense_v = !(disk_in && wp);
        4'hA: sense_v = (cyl != 7'd0);
        4'hB: sense_v = spinning ? tach : 1'b0;
        4'hD: sense_v = mfm;
        4'hE: sense_v = !spinning;
        default: sense_v = disk_in && !hd;      /* 4'hF: high = DD (1 MB) media, low = HD or none (MAME is_2m) */
    endcase
end
wire sense = drv1 ? sense_v : 1'b1;

/* read stream queue (bytes left-justified) and write input queue */
reg  [47:0] q;                      /* up to 6 bytes: a 2-byte refill must fit on top of 3 */
reg  [2:0]  qn;
reg  [8:0]  rd_words;               /* buffer words still to move into q */
reg         rd_pend;
reg  [17:0] in_left;                /* read bytes the DBDMA may still take */
reg  [63:0] iq;
reg  [3:0]  iqn;

wire rd_go  = (st == ST_RSTREAM) || (st == ST_RFETCH) || (st == ST_RDRAIN);
assign b_side = (st == ST_RSTREAM);
assign dma_rdata = q[47:16];
assign dma_ready = !dma_stb &&
    ((rd_go && (qn >= 3'd4 || (qn != 3'd0 && {15'h0, qn} == in_left))) ||
     (st == ST_WPARSE && iqn <= 4'd4));

/* write parser */
reg         esc_pend, last_mark, id_mode, data_mode;
reg  [9:0]  esc_off;
reg  [1:0]  id_cnt;
reg  [9:0]  dcnt;
reg  [7:0]  hold;
reg  [5:0]  id_sec, wr_sec, rd_sec;
reg         fmt;

reg  [15:0] c_rd, c_wr;
assign dbg     = {mode, csect, 1'b0, cyl, st, wp, hd, motor, disk_in};
assign dbg_cnt = {c_wr, c_rd};

/* ---------------- access trace ---------------- */
reg  [31:0] tmem [0:8191];
reg  [13:0] t_wp;
reg  [12:0] t_rp;
reg  [17:0] t_time;
reg  [3:0]  t_div;
reg  [12:0] t_last;
reg         t_pw, t_pr, t_breq;
reg  [3:0]  t_reg;
reg  [7:0]  t_wd;
reg  [31:0] t_e;
reg         t_we;
reg  [12:0] t_wa;
assign trc_n = t_wp;
always @(posedge clk) begin
    if (t_we) tmem[t_wa] <= t_e;
    trc_q <= tmem[t_rp];
end
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        t_wp <= 14'h2000; t_rp <= 13'h0; t_time <= 18'h0; t_div <= 4'h0; t_last <= 13'h1FFF;
        t_pw <= 1'b0; t_pr <= 1'b0; t_breq <= 1'b0; t_reg <= 4'h0; t_wd <= 8'h0; t_e <= 32'h0; t_we <= 1'b0; t_wa <= 13'h0;
    end else begin
        t_we <= 1'b0;
        if (us_tick) begin
            t_div <= t_div + 4'h1;
            if (t_div == 4'hF) t_time <= t_time + 18'h1;
        end
        if (we || re) begin t_pw <= we; t_pr <= re; t_reg <= reg_ix; t_wd <= wdata[7:0]; end
        t_breq <= blk_req;
        if (trc_arm) begin
            t_wp <= 14'h0; t_rp <= 13'h0; t_last <= 13'h1FFF;
        end else if (trc_pop)
            t_rp <= t_rp + 13'h1;
        if (!trc_arm && !t_wp[13]) begin
            if (blk_req && !t_breq) begin
                t_e <= {1'b1, blk_write, blk_lba[11:0], t_time}; t_we <= 1'b1; t_wa <= t_wp[12:0]; t_wp <= t_wp + 14'h1;
            end else if (ack && (t_pw || t_pr)) begin
                if ({t_pw, t_reg, (t_pw ? t_wd : rdata[7:0])} != t_last[12:0]) begin
                    t_e  <= {1'b0, t_pw, t_reg, (t_pw ? t_wd : rdata[7:0]), t_time};
                    t_we <= 1'b1; t_wa <= t_wp[12:0]; t_wp <= t_wp + 14'h1;
                    t_last <= {t_pw, t_reg, (t_pw ? t_wd : rdata[7:0])};
                end
            end
        end
        if (ack) begin t_pw <= 1'b0; t_pr <= 1'b0; end
    end
end
assign irq     = |(intr & imask);

wire [3:0]  reg_ix = addr[7:4];

function [31:0] lba_of(input [6:0] c, input h, input [5:0] s, input dd);
    reg [7:0] trk;
    begin
        trk = {c, h};
        lba_of = dd ? ({24'h0, trk} * 32'd9 + {26'h0, s} - 32'd1)
                    : ({24'h0, trk} * 32'd18 + {26'h0, s} - 32'd1);
    end
endfunction

function sect_match(input [7:0] s1, input [5:0] s);
    sect_match = !s1[7] && (s1[6] || s1[5:0] == s);
endfunction

/* status (reg 7) */
wire [7:0] fifo_bits = (st == ST_WPARSE) ? ((iqn == 4'd0) ? 8'hC0 : (iqn == 4'd1) ? 8'h80 : 8'h00)
                                         : ((qn >= 3'd2) ? 8'hC0 : (qn == 3'd1) ? 8'h80 : 8'h00);
wire [7:0] hshake = fifo_bits | (err != 8'h0 ? 8'h20 : 8'h0) | ((mode & 8'h06) != 8'h0 ? 8'h10 : 8'h0) |
                    (sense ? 8'h0C : 8'h0) | ((intr & imask) != 8'h0 ? 8'h02 : 8'h0);

reg  [7:0]  mode_n, iset, xfer_n, b;
reg         iclr;
reg  [47:0] q_n;
reg  [2:0]  qn_n;
reg  [63:0] iq_n;
reg  [3:0]  iqn_n;
reg         emit, emit_mark, endsig;
reg  [7:0]  eb;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rdata <= 32'h0; ack <= 1'b0;
        mode <= 8'h0; setup <= 8'h0; param <= 8'h77; intr <= 8'h0; imask <= 8'h0; stepn <= 8'h0;
        ctrack <= 8'h0; csect <= 8'h0; gap <= 8'h0; sect1 <= 8'hFF; xfer <= 8'h0; err <= 8'h0;
        timer <= 8'h0; phases <= 4'h0; st <= ST_IDLE;
        cyl <= 7'd0; dir <= 1'b0; motor <= 1'b0; disk_in <= 1'b0; dskchg_n <= 1'b1; mfm <= 1'b0;
        mounted <= 1'b0; hd <= 1'b1; wp <= 1'b0; swap_us <= 21'd0; mhold <= 1'b0;
        us_cnt <= 7'd0; rot_us <= 16'd0; pos <= 5'd0; sec_tick <= 1'b0; tach_us <= 11'd0; tach <= 1'b0;
        wait_us <= 8'd0;
        q <= 48'h0; qn <= 3'd0; rd_words <= 9'd0; rd_pend <= 1'b0; in_left <= 18'd0;
        iq <= 64'h0; iqn <= 4'd0;
        esc_pend <= 1'b0; last_mark <= 1'b0; id_mode <= 1'b0; data_mode <= 1'b0; esc_off <= 10'd0;
        id_cnt <= 2'd0; dcnt <= 10'd0; hold <= 8'h0; id_sec <= 6'd1; wr_sec <= 6'd1; rd_sec <= 6'd1;
        fmt <= 1'b0;
        b_addr <= 8'h0; b_we <= 1'b0; b_wd <= 16'h0;
        blk_req <= 1'b0; blk_write <= 1'b0; blk_lba <= 32'h0;
        c_rd <= 16'h0; c_wr <= 16'h0;
    end else begin
        ack  <= 1'b0;
        b_we <= 1'b0;
        mode_n = mode; iset = 8'h0; iclr = 1'b0; xfer_n = xfer;
        q_n = q; qn_n = qn; iq_n = iq; iqn_n = iqn;

        /* ---- timebase ---- */
        us_cnt   <= us_tick ? 7'd0 : us_cnt + 7'd1;
        sec_tick <= 1'b0;
        if (us_tick) begin
            if (spinning) begin
                if (rot_us + 16'd1 >= sect_us) begin
                    rot_us   <= 16'd0;
                    pos      <= (pos + 5'd1 >= spt) ? 5'd0 : pos + 5'd1;
                    sec_tick <= 1'b1;
                end else
                    rot_us <= rot_us + 16'd1;
            end
            if (tach_us == TACH_US - 1) begin tach_us <= 11'd0; tach <= !tach; end
            else tach_us <= tach_us + 11'd1;
            if (wait_us != 8'd0) wait_us <= wait_us - 8'd1;
            if (timer != 8'h0) begin
                timer <= timer - 8'h1;
                if (timer == 8'h1) iset = iset | 8'h01;
            end
        end

        /* ---- media ---- */
        /* A host mount or unmount while a disk is in (OSD swap / OSD eject): the disk goes out and the drive
         * stays empty (mhold) until the guest has seen it empty (a status read with disk-in-place selected) or
         * ejects (drive command 7); SWAP_US later the mounted image goes in. Mac OS does not poll a
         * mounted drive for removal, so a timed gap is not enough: on MiSTer2 (2026-12-01/02) the old
         * volume's next header flush went into the newly inserted image. */
        if (img_mounted) begin
            mounted  <= (img_sectors == 32'd2880) || (img_sectors == 32'd1440);
            hd       <= (img_sectors != 32'd1440);
            wp       <= img_wp;
            swap_us  <= 21'd0;
            if (disk_in || mhold) begin
                disk_in  <= 1'b0;
                dskchg_n <= 1'b0;
                mhold     <= 1'b1;
            end else
                disk_in  <= (img_sectors == 32'd2880) || (img_sectors == 32'd1440);
        end else if (ctl_eject) begin
            disk_in <= 1'b0; dskchg_n <= 1'b0; swap_us <= 21'd0; mhold <= 1'b0;
        end else if (ctl_insert && mounted) begin
            disk_in <= 1'b1; swap_us <= 21'd0; mhold <= 1'b0;
        end else if (us_tick && swap_us != 21'd0) begin
            swap_us <= swap_us - 21'd1;
            if (swap_us == 21'd1 && mounted && !mhold) disk_in <= 1'b1;
        end

        /* ---- DBDMA side of the queues ---- */
        if (dma_stb && rd_go) begin
            q_n     = q_n << (8 * dma_nbytes);
            qn_n    = qn_n - dma_nbytes;
            in_left <= in_left - {15'h0, dma_nbytes};
        end
        if (dma_stb && st == ST_WPARSE) begin
            iq_n  = iq_n | ({dma_wdata, 32'h0} >> (8 * iqn_n));
            iqn_n = iqn_n + {1'b0, dma_nbytes};
        end

        /* ---- register access ---- */
        if (we || re) begin
            ack <= 1'b1;
            if (re) begin
                case (reg_ix)
                    4'h0: begin
                        rdata <= {24'h0, q_n[47:40]};
                        if (qn_n != 3'd0 && rd_go) begin
                            q_n = q_n << 8; qn_n = qn_n - 3'd1; in_left <= in_left - 18'd1;
                        end
                    end
                    4'h1: rdata <= {24'h0, timer};
                    4'h2: begin rdata <= {24'h0, err}; err <= 8'h0; end
                    4'h3: rdata <= {24'h0, param};
                    4'h4: rdata <= {28'h0, phases};
                    4'h5: rdata <= {24'h0, setup};
                    4'h6: rdata <= {24'h0, mode};
                    4'h7: begin
                        rdata <= {24'h0, hshake};
                        /* the guest reads disk-in-place and sees the drive empty: it has noticed the host's
                         * removal, so the held image may go in (the other release is its eject command) */
                        if (mhold && drv1 && dreg == 4'h8 && !disk_in) begin mhold <= 1'b0; swap_us <= SWAP_N; end
                    end
                    4'h8: begin rdata <= {24'h0, intr}; iclr = 1'b1; end
                    4'h9: rdata <= {24'h0, stepn};
                    4'hA: rdata <= {24'h0, ctrack};
                    4'hB: rdata <= {24'h0, csect};
                    4'hC: rdata <= {24'h0, 8'h02};
                    4'hD: rdata <= {24'h0, sect1};
                    4'hE: rdata <= {24'h0, xfer};
                    default: rdata <= {24'h0, imask};
                endcase
            end else begin
                case (reg_ix)
                    4'h0: if (st == ST_WPARSE && iqn_n < 4'd8) begin
                        iq_n  = iq_n | ({wdata[7:0], 56'h0} >> (8 * iqn_n));
                        iqn_n = iqn_n + 4'd1;
                    end
                    4'h1: timer <= wdata[7:0];
                    4'h3: param <= wdata[7:0];
                    4'h4: begin
                        phases <= wdata[3:0];
                        if (wdata[3] && !phases[3] && drv1) begin
                            case ({head, wdata[2:0]})
                                4'h0: dir <= 1'b0;
                                4'h4: dir <= 1'b1;
                                4'h1: if (!dir && cyl != 7'd79) cyl <= cyl + 7'd1;
                                      else if (dir && cyl != 7'd0) cyl <= cyl - 7'd1;
                                4'h2: motor <= 1'b1;
                                4'h6: motor <= 1'b0;
                                4'h7: begin
                                    disk_in <= 1'b0; dskchg_n <= 1'b0; motor <= 1'b0;
                                    if (mhold) begin mhold <= 1'b0; swap_us <= SWAP_N; end  /* the guest let go: insert the mounted image */
                                end
                                4'h9: mfm <= 1'b1;
                                4'hD: mfm <= 1'b0;
                                4'hC: dskchg_n <= 1'b1;
                                default: ;
                            endcase
                        end
                    end
                    4'h5: setup <= wdata[7:0];
                    4'h6: mode_n = mode_n & ~wdata[7:0];
                    4'h7: mode_n = mode_n | wdata[7:0];
                    4'h9: stepn <= wdata[7:0];
                    4'hC: gap <= wdata[7:0];
                    4'hD: sect1 <= wdata[7:0];
                    4'hE: xfer_n = wdata[7:0];
                    4'hF: imask <= wdata[7:0];
                    default: ;
                endcase
            end
        end

        /* ---- read queue refill from the buffer (port B, one word per two clocks) ---- */
        if (st == ST_RSTREAM) begin
            if (rd_pend) begin
                q_n  = q_n | ({b_rd, 32'h0} >> (8 * qn_n));
                qn_n = qn_n + 3'd2;
                rd_pend  <= 1'b0;
                rd_words <= rd_words - 9'd1;
                b_addr   <= b_addr + 8'd1;
            end else if (rd_words != 9'd0 && qn_n <= 3'd4)
                rd_pend <= 1'b1;
        end

        /* ---- write stream parser: one byte per clock ---- */
        emit = 1'b0; emit_mark = 1'b0; endsig = 1'b0; eb = 8'h0;
        if (st == ST_WPARSE && iqn_n != 4'd0) begin
            b     = iq_n[63:56];
            iq_n  = iq_n << 8;
            iqn_n = iqn_n - 4'd1;
            if (esc_off != 10'd0) begin
                esc_off <= esc_off - 10'd1;
                emit = 1'b1; eb = b;
            end else if (esc_pend) begin
                esc_pend <= 1'b0;
                case (b)
                    8'h04: last_mark <= 1'b0;                       /* CRC: nothing to store */
                    8'h08: endsig = 1'b1;
                    8'h0F: begin
                        esc_off <= 10'd512;
                        if (!data_mode) begin data_mode <= 1'b1; dcnt <= 10'd0; end
                        last_mark <= 1'b0;
                    end
                    8'hA1: emit_mark = 1'b1;
                    8'hC2: last_mark <= 1'b0;
                    default: begin emit = 1'b1; eb = b; end
                endcase
            end else if (b == 8'h99)
                esc_pend <= 1'b1;
            else begin
                emit = 1'b1; eb = b;
            end

            if (emit_mark)
                last_mark <= 1'b1;
            else if (emit) begin
                last_mark <= 1'b0;
                if (data_mode) begin
                    if (!dcnt[0]) hold <= eb;
                    else begin
                        b_addr <= dcnt[8:1];
                        b_wd   <= {hold, eb};
                        b_we   <= 1'b1;
                    end
                    dcnt <= dcnt + 10'd1;
                    if (dcnt == 10'd511) begin
                        data_mode <= 1'b0;
                        esc_off   <= 10'd0;
                        if (!wp) begin
                            blk_lba <= lba_of(cyl, head, fmt ? id_sec : wr_sec, !hd);
                            st      <= ST_WCOMMIT;
                        end
                    end
                end else if (id_mode) begin
                    id_cnt <= id_cnt + 2'd1;
                    if (id_cnt == 2'd2) id_sec <= eb[5:0];
                    if (id_cnt == 2'd3) id_mode <= 1'b0;
                end else if (last_mark && eb == 8'hFE) begin
                    id_mode <= 1'b1; id_cnt <= 2'd0;
                end else if (last_mark && (eb == 8'hFB || eb == 8'hF8)) begin
                    data_mode <= 1'b1; dcnt <= 10'd0;
                end
            end
        end

        /* ---- sequencer ---- */
        case (st)
        ST_IDLE: begin
            if (mode_n[7]) begin
                st <= ST_STEP;
                wait_us <= STEP_US;
            end else if (mode_n[3]) begin
                fmt <= mode_n[6];
                esc_pend <= 1'b0; esc_off <= 10'd0; last_mark <= 1'b0; id_mode <= 1'b0; data_mode <= 1'b0;
                iq_n = 64'h0; iqn_n = 4'd0; q_n = 48'h0; qn_n = 3'd0;
                in_left <= {xfer_n == 8'h0, xfer_n, 9'h0};
                st <= mode_n[6] ? ST_WPARSE : ST_IDW;
            end
        end

        ST_STEP: if (wait_us == 8'd0 && !us_tick) begin
            if (stepn == 8'h0) begin
                mode_n[7] = 1'b0;
                iset = iset | 8'h02;
                st <= ST_IDLE;
            end else begin
                if (drv1) begin
                    if (!dir && cyl != 7'd79) cyl <= cyl + 7'd1;
                    else if (dir && cyl != 7'd0) cyl <= cyl - 7'd1;
                end
                stepn   <= stepn - 8'h1;
                wait_us <= STEP_US;
            end
        end

        ST_IDW: if (sec_tick && drv1 && spinning && !setup[2] && cyl < 7'd80) begin
            ctrack <= {head, cyl};
            csect  <= {2'b10, 1'b0, pos + 5'd1};
            iset = iset | 8'h04;
            if (sect_match(sect1, {1'b0, pos} + 6'd1)) begin
                if (mode_n[4]) begin
                    wr_sec <= {1'b0, pos} + 6'd1;
                    st     <= ST_WPARSE;
                end else begin
                    rd_sec  <= {1'b0, pos} + 6'd1;
                    blk_lba <= lba_of(cyl, head, {1'b0, pos} + 6'd1, !hd);
                    st      <= ST_RFETCH;
                end
            end
        end

        ST_RFETCH: begin
            if (!blk_req) begin
                blk_req <= 1'b1; blk_write <= 1'b0;
            end else if (blk_ack) begin
                blk_req  <= 1'b0;
                csect    <= {2'b00, rd_sec};
                c_rd     <= c_rd + 16'h1;
                b_addr   <= 8'h0;
                rd_words <= 9'd256;
                rd_pend  <= 1'b0;
                st       <= ST_RSTREAM;
            end
        end

        ST_RSTREAM: if (rd_words == 9'd0) begin
            xfer_n = xfer_n - 8'h1;
            if (xfer_n == 8'h0) begin
                wait_us <= DRAIN_US;
                st      <= ST_RDRAIN;
            end else begin
                rd_sec  <= (rd_sec == {1'b0, spt}) ? 6'd1 : rd_sec + 6'd1;
                pos     <= (rd_sec == {1'b0, spt}) ? 5'd0 : rd_sec[4:0];
                blk_lba <= lba_of(cyl, head, (rd_sec == {1'b0, spt}) ? 6'd1 : rd_sec + 6'd1, !hd);
                st      <= ST_RFETCH;
            end
        end

        ST_RDRAIN: if (qn_n == 3'd0 || wait_us == 8'd0) begin
            iset = iset | 8'h08;
            mode_n[3] = 1'b0;
            q_n = 48'h0; qn_n = 3'd0;
            st <= ST_IDLE;
        end

        ST_WPARSE: if (endsig) begin
            if (fmt) begin
                iset = iset | 8'h08;
                mode_n[3] = 1'b0;
                iq_n = 64'h0; iqn_n = 4'd0;
                st <= ST_IDLE;
            end else begin
                xfer_n = xfer_n - 8'h1;
                data_mode <= 1'b0; id_mode <= 1'b0; last_mark <= 1'b0; esc_off <= 10'd0;
                if (xfer_n == 8'h0) begin
                    iset = iset | 8'h08;
                    mode_n[3] = 1'b0;
                    iq_n = 64'h0; iqn_n = 4'd0;
                    st <= ST_IDLE;
                end else
                    st <= ST_IDW;        /* the next ID; the stream waits in iq / the DBDMA */
            end
        end

        ST_WCOMMIT: begin
            /* No disk in (ejected, or an OSD swap in progress): drop the sector instead of writing it to the
             * host: the HPS slot may already hold the next image (2026-12-01: an OSD swap on MiSTer2 put
             * FDTWO's volume header into fdtest.img). Like pulling a real disk during a write. */
            if (!blk_req && !disk_in) begin
                st <= ST_WPARSE;
            end else if (!blk_req) begin
                blk_req <= 1'b1; blk_write <= 1'b1;
            end else if (blk_ack) begin
                blk_req <= 1'b0;
                c_wr    <= c_wr + 16'h1;
                st      <= ST_WPARSE;
            end
        end

        ST_ABORT: if (!blk_req || blk_ack) begin
            blk_req <= 1'b0;
            st <= ST_IDLE;
        end

        default: st <= ST_IDLE;
        endcase

        /* GO and DO_SEEK both off: stop whatever runs (the host request, if any, completes first) */
        if (!mode_n[7] && !mode_n[3] && st != ST_IDLE && st != ST_ABORT && st != ST_STEP) begin
            csect <= csect & 8'h7F;
            iq_n = 64'h0; iqn_n = 4'd0; q_n = 48'h0; qn_n = 3'd0;
            rd_pend <= 1'b0;
            st <= (blk_req && !blk_ack) ? ST_ABORT : ST_IDLE;
            if (blk_ack) blk_req <= 1'b0;
        end else if (!mode_n[7] && st == ST_STEP)
            st <= ST_IDLE;

        mode <= mode_n; intr <= (iclr ? 8'h0 : intr) | iset; xfer <= xfer_n;
        q <= q_n; qn <= qn_n; iq <= iq_n; iqn <= iqn_n;
    end
end

endmodule

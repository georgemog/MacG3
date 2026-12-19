/*
 * atapi_cd.v -- ATAPI CD-ROM drive on Heathrow ATA bus 1 (+0x21000)
 *
 * On a real Beige G3 the CD-ROM is an ATAPI drive on the IDE bus, and Apple's
 * Open Firmware 2.0f1 patch for Mac OS X (nvramrc: ide0/ide1 "reset-atapi-bus")
 * boots install CDs from there; OF's MESH driver cannot read a CD on SCSI
 * (docs/cdrom_boot.md). This drive answers on ATA bus 1 as the master device
 * (DEV = 1 selects an absent slave: status reads 0), with the same register
 * layout as ata.v (16-byte stride: 0x00 data ... 0x70 status/command, 0x160
 * alt status / device control, 0x200 timing config).
 *
 * The packet commands are run by a scsi_disk (IS_CD) engine through its byte
 * interface, so the CD command set, media handling (eject, NOT READY, UNIT
 * ATTENTION) and the block-device port are the SCSI CD-ROM's:
 *   PACKET (A0): DRQ with interrupt reason CoD (no interrupt: "accelerated
 *     DRQ", IDENTIFY word 0), the host writes 12 bytes; the engine is selected
 *     and gets the CDB (bytes past its CDB length are dropped). Data in: PIO
 *     in chunks of at most min(byte count limit, 2048) bytes (cylinder
 *     registers = chunk length, interrupt reason IO, DRQ, INTRQ per chunk), or
 *     with features bit 0 (DMA) through DBDMA channel 12 as one stream. Data
 *     out (MODE SELECT): PIO, length from the CDB. Then the status byte:
 *     interrupt reason IO|CoD, DRDY, ERR + error = sense key << 4 on CHECK
 *     CONDITION, INTRQ.
 *   A1 IDENTIFY PACKET DEVICE (512 bytes PIO), 08 DEVICE RESET and 90
 *   EXECUTE DIAGNOSTIC (signature), EF / E0-E7 / 00 accepted, anything
 *   else aborts.
 *   EC IDENTIFY DEVICE returns the same 512 bytes as A1 (word 0 = 0x85C0,
 *   an ATAPI device) instead of the ATA/ATAPI-4 abort with the signature.
 *   Mac OS 9.2.2's Iomega Driver 6.0.8 INIT asks the ATA Manager for
 *   DriveIdentify on every ATA unit at startup; for this one the Heathrow
 *   ATA plugin sends EC, and on the abort its error path dequeues the
 *   request but leaves its Time Manager timeout armed without completing
 *   it. The INIT waits synchronously, so the blue task never runs again,
 *   the timeout never fires and the Mac hangs on "Starting Up" (MiSTer1,
 *   2026-12-19, docs/cdrom_boot.md). With the identify data the request
 *   completes (Iomega Driver finds no Iomega drive and moves on). Drivers
 *   classify the drive by the reset signature (ROM, OF, 8.6/9.2.2 and
 *   OS X send A1 for EB14), which is unchanged.
 * The drive is on the bus whenever en = 1 (CD-ROM routed to IDE1), with or
 * without a disc; en = 0: an empty bus as before (everything reads 0).
 */
`include "macg3_bus.vh"

module atapi_cd (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        en,

    input  wire [11:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,

    output wire        irq,

    output wire        dma_ready,
    input  wire        dma_stb,
    input  wire [31:0] dma_wdata,
    input  wire [2:0]  dma_nbytes,
    output wire [31:0] dma_rdata,

    input  wire        disk_present,
    input  wire [31:0] disk_size,
    output wire        blk_req,
    output wire        blk_write,
    output wire [31:0] blk_lba,
    output wire [4:0]  blk_cnt,
    input  wire        blk_ack,
    input  wire [11:0] blk_buf_addr,
    input  wire [15:0] blk_buf_wdata,
    input  wire        blk_buf_we,
    output wire [15:0] blk_buf_rdata
);

localparam [7:0] S_BSY = 8'h80, S_DRDY = 8'h40, S_DSC = 8'h10, S_DRQ = 8'h08, S_ERR = 8'h01;
localparam [7:0] E_ABRT = 8'h04;
localparam [2:0] PH_DOUT = 3'b000, PH_DIN = 3'b001, PH_CMD = 3'b010, PH_STAT = 3'b011, PH_MSGIN = 3'b111;
localparam [11:0] CHUNK_MAX = 12'd2048;

localparam [3:0] W_IDLE = 4'd0, W_PKT = 4'd1, W_SEL = 4'd2, W_CMD = 4'd3, W_RUN = 4'd4, W_FILL = 4'd5,
                 W_DRQIN = 4'd6, W_DMA = 4'd7, W_DRQOUT = 4'd8, W_STAT = 4'd9, W_MSG = 4'd10, W_REL = 4'd11,
                 W_IDENT = 4'd12, W_PIOIN = 4'd13, W_DELAY = 4'd14;

/* ---------------- packet engine ---------------- */
reg         e_sel, e_reset, e_rel;
wire        e_conn, e_in_ready, e_out_valid, e_on_bus;
wire [2:0]  e_phase;
wire [7:0]  e_out_data;
wire [3:0]  e_skey;
wire        e_in_wr, e_out_rd;
wire [7:0]  e_in_data;

scsi_disk #(.IS_CD(1), .ALWAYS_ON(1)) u_eng (
    .clk          (clk),
    .rst_n        (rst_n),
    .disk_present (disk_present),
    .disk_size    (disk_size),
    .disk_wp      (1'b1),
    .sel          (e_sel),
    .sel_atn      (1'b0),
    .bus_reset    (e_reset),
    .release_bus  (e_rel),
    .connected    (e_conn),
    .phase        (e_phase),
    .on_bus       (e_on_bus),
    .sense_key    (e_skey),
    .in_ready     (e_in_ready),
    .in_wr        (e_in_wr),
    .in_data      (e_in_data),
    .in_last      (1'b0),
    .out_valid    (e_out_valid),
    .out_data     (e_out_data),
    .out_rd       (e_out_rd),
    .blk_req      (blk_req),
    .blk_write    (blk_write),
    .blk_lba      (blk_lba),
    .blk_cnt      (blk_cnt),
    .blk_ack      (blk_ack),
    .blk_buf_addr (blk_buf_addr),
    .blk_buf_wdata(blk_buf_wdata),
    .blk_buf_we   (blk_buf_we),
    .blk_buf_rdata(blk_buf_rdata)
);

/* ---------------- chunk buffer (PIO data in, IDENTIFY) ---------------- */
(* ramstyle = "M10K, no_rw_check" *) reg [15:0] cbuf [0:1023];
reg         c_we;
reg  [9:0]  c_waddr;
reg  [15:0] c_wdata;
reg  [9:0]  c_raddr;
reg  [15:0] c_q;
always @(posedge clk) begin
    if (c_we) cbuf[c_waddr] <= c_wdata;
    c_q <= cbuf[c_raddr];
end

/* ---------------- task file ---------------- */
reg [7:0]  r_feat, r_count, r_sec, r_cyl_lo, r_cyl_hi, r_dh, r_err, r_stat, r_ctl;
reg [31:0] r_tcfg;
reg        intrq;
reg [3:0]  w;
reg [7:0]  dly;
reg [7:0]  pkt [0:11];
reg [3:0]  pi;                     /* packet byte index (PIO in / feed out) */
reg        dma_cmd;
reg [11:0] cnt;                    /* bytes in the current chunk */
reg [11:0] lim;                    /* chunk limit */
reg [10:0] pw;                     /* PIO word index in the chunk */
reg [7:0]  hold;                   /* odd byte waiting for its pair (fill) */
reg [15:0] dout_left;              /* data-out bytes still expected (MODE SELECT) */
reg [15:0] ow;                     /* data-out word being fed */
reg [1:0]  on;                     /* data-out bytes of ow still to feed */
reg [7:0]  e_stat;
reg [7:0]  ik;
reg [1:0]  dk;                     /* W_DELAY end: 0 command done, 1 DEVICE RESET, 2 EXECUTE DIAGNOSTIC */

wire sel_master = !r_dh[4];
wire [7:0] reg_ix = addr[11:4];
wire wr_tf = we && en;
wire [15:0] bcl = {r_cyl_hi, r_cyl_lo};

/* DMA input queue: engine bytes -> DBDMA, left-justified */
reg [63:0] dq;
reg [3:0]  dqn;

/* engine strobes (combinational, see the header) */
wire [3:0] dqn_c = (dma_stb && w == W_DMA) ? dqn - {1'b0, dma_nbytes} : dqn;
assign e_in_wr   = (w == W_CMD && e_in_ready && e_phase == PH_CMD && pi != 4'd12) ||
                   (w == W_DRQOUT && on != 2'd0 && e_in_ready && e_phase == PH_DOUT);
assign e_in_data = (w == W_CMD) ? pkt[pi] : (on == 2'd2 ? ow[15:8] : ow[7:0]);
wire   fill_take = w == W_FILL && e_out_valid && e_phase == PH_DIN && cnt != lim;
wire   dma_take  = w == W_DMA && e_out_valid && e_phase == PH_DIN && dqn_c <= 4'd7;
assign e_out_rd  = fill_take || dma_take ||
                   (w == W_STAT && e_out_valid && e_phase == PH_STAT) ||
                   (w == W_MSG && e_out_valid && e_phase == PH_MSGIN);

assign irq       = intrq && !r_ctl[1] && en;
assign dma_rdata = dq[63:32];
assign dma_ready = en && w == W_DMA && !dma_stb && (dqn >= 4'd4 || (dqn != 4'd0 && e_phase != PH_DIN));

/* IDENTIFY PACKET DEVICE */
localparam [319:0] MODEL  = "MacG3 ATAPI CD-ROM                      ";
localparam [159:0] SERIAL = "MACG3CD0000000000001";
localparam [63:0]  FWREV  = "P5      ";
function [15:0] ident(input [7:0] i);
    begin
        ident = 16'h0;
        if (i >= 8'd27 && i <= 8'd46)
            ident = {MODEL[319 - 16 * (i - 27) -: 8], MODEL[311 - 16 * (i - 27) -: 8]};
        else if (i >= 8'd10 && i <= 8'd19)
            ident = {SERIAL[159 - 16 * (i - 10) -: 8], SERIAL[151 - 16 * (i - 10) -: 8]};
        else if (i >= 8'd23 && i <= 8'd26)
            ident = {FWREV[63 - 16 * (i - 23) -: 8], FWREV[55 - 16 * (i - 23) -: 8]};
        else case (i)
            8'd0:  ident = 16'h85C0;            /* ATAPI, CD-ROM, removable, accelerated DRQ, 12-byte packets */
            8'd49: ident = 16'h0300;            /* LBA, DMA */
            8'd51: ident = 16'h0200;
            8'd53: ident = 16'h0002;            /* words 64-70 valid */
            8'd63: ident = 16'h0407;            /* MW DMA 0-2, mode 2 selected */
            8'd64: ident = 16'h0003;            /* PIO 3, 4 */
            8'd65: ident = 16'd120;
            8'd66: ident = 16'd120;
            8'd67: ident = 16'd120;
            8'd68: ident = 16'd120;
            8'd80: ident = 16'h001E;
            default: ident = 16'h0;
        endcase
    end
endfunction

wire [15:0] idw = ident(ik);

task signature;
    begin
        r_count  <= 8'h01;
        r_sec    <= 8'h01;
        r_cyl_lo <= 8'h14;
        r_cyl_hi <= 8'hEB;
        r_dh     <= 8'h00;
        r_err    <= 8'h01;
    end
endtask

task done(input [7:0] st, input [7:0] er);
    begin
        r_stat <= st;
        r_err  <= er;
        intrq  <= 1'b1;
        w      <= W_IDLE;
    end
endtask

reg [63:0] q;
reg [3:0]  qn;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rdata <= 32'h0; ack <= 1'b0;
        r_feat <= 8'h0; r_ctl <= 8'h0; r_tcfg <= 32'h0;
        r_count <= 8'h01; r_sec <= 8'h01; r_cyl_lo <= 8'h14; r_cyl_hi <= 8'hEB;
        r_dh <= 8'h0; r_err <= 8'h01; r_stat <= 8'h00;
        intrq <= 1'b0; w <= W_IDLE; dly <= 8'h0; dk <= 2'd0;
        pi <= 4'h0; dma_cmd <= 1'b0; cnt <= 12'h0; lim <= 12'h0; pw <= 11'h0; hold <= 8'h0;
        dout_left <= 16'h0; ow <= 16'h0; on <= 2'd0; e_stat <= 8'h0; ik <= 8'h0;
        e_sel <= 1'b0; e_reset <= 1'b0; e_rel <= 1'b0;
        c_we <= 1'b0; c_waddr <= 10'h0; c_wdata <= 16'h0; c_raddr <= 10'h0;
        dq <= 64'h0; dqn <= 4'h0;
    end else begin
        ack <= 1'b0; c_we <= 1'b0;
        e_sel <= 1'b0; e_reset <= 1'b0; e_rel <= 1'b0;
        c_raddr <= pw[9:0];

        /* ---------- DMA queue: consume, then one engine byte ---------- */
        q = dq; qn = dqn;
        if (w == W_DMA && dma_stb) begin
            q  = q << (8 * dma_nbytes);
            qn = qn - {1'b0, dma_nbytes};
        end
        if (dma_take) begin
            q  = q | ({e_out_data, 56'h0} >> (8 * qn));
            qn = qn + 4'd1;
        end
        dq <= q; dqn <= qn;

        /* ---------- bus ---------- */
        if (re || we) ack <= 1'b1;
        if (re) begin
            rdata <= 32'h0;
            if (reg_ix == 8'h20)
                rdata <= r_tcfg;
            else if (en) begin
                case (reg_ix)
                8'h00: if ((w == W_DRQIN || w == W_PIOIN) && sel_master) begin
                           rdata <= {16'h0, c_q};
                           pw    <= pw + 11'd1;
                           if (w == W_PIOIN && pw == 11'd255) begin
                               r_stat <= S_DRDY | S_DSC;            /* PIO data in: no interrupt at the end (ata.v) */
                               w      <= W_IDLE;
                           end
                           else if (w == W_DRQIN && {pw + 11'd1, 1'b0} >= {1'b0, cnt}) begin
                               r_stat <= S_BSY | S_DRDY | S_DSC;
                               cnt    <= 12'h0;
                               w      <= W_FILL;
                           end
                       end else
                           rdata <= 32'h0000FFFF;
                8'h01: rdata <= sel_master ? {24'h0, r_err} : 32'h0;
                8'h02: rdata <= {24'h0, r_count};
                8'h03: rdata <= {24'h0, r_sec};
                8'h04: rdata <= {24'h0, r_cyl_lo};
                8'h05: rdata <= {24'h0, r_cyl_hi};
                8'h06: rdata <= {24'h0, r_dh};
                8'h07: begin
                           rdata <= sel_master ? {24'h0, r_stat} : 32'h0;
                           if (sel_master) intrq <= 1'b0;
                       end
                8'h16: rdata <= sel_master ? {24'h0, r_stat} : 32'h0;
                default: ;
                endcase
            end
        end

        if (we && reg_ix == 8'h20) r_tcfg <= wdata;

        if (wr_tf && reg_ix == 8'h16) begin
            r_ctl <= wdata[7:0];
            if (wdata[2]) begin                     /* SRST asserted */
                w       <= W_IDLE;
                r_stat  <= S_BSY;
                intrq   <= 1'b0;
                e_reset <= 1'b1;
            end else if (r_ctl[2]) begin            /* SRST released */
                signature;
                r_stat <= 8'h00;
            end
        end

        if (wr_tf && !r_stat[7] && !r_stat[3] && w == W_IDLE) begin
            case (reg_ix)
            8'h01: r_feat   <= wdata[7:0];
            8'h02: r_count  <= wdata[7:0];
            8'h03: r_sec    <= wdata[7:0];
            8'h04: r_cyl_lo <= wdata[7:0];
            8'h05: r_cyl_hi <= wdata[7:0];
            8'h06: r_dh     <= wdata[7:0];
            default: ;
            endcase
        end

        /* PIO data writes: the packet, or data-out bytes */
        if (wr_tf && reg_ix == 8'h00 && sel_master) begin
            if (w == W_PKT) begin
                pkt[pi]        <= wdata[15:8];
                pkt[pi + 4'd1] <= wdata[7:0];
                pi <= pi + 4'd2;
                if (pi == 4'd10) begin
                    r_stat <= S_BSY | S_DRDY | S_DSC;
                    w      <= W_SEL;
                end
            end else if (w == W_DRQOUT && on == 2'd0) begin
                ow <= (cnt == 12'd1) ? {8'h00, wdata[15:8]} : wdata[15:0];   /* odd tail: the first byte */
                on <= (cnt == 12'd1) ? 2'd1 : 2'd2;
            end
        end

        /* command */
        if (wr_tf && reg_ix == 8'h07 && !r_stat[7] && w == W_IDLE && (sel_master || wdata[7:0] == 8'h90)) begin
            intrq <= 1'b0;
            r_err <= 8'h00;
            casez (wdata[7:0])
            8'hA0: begin
                dma_cmd <= r_feat[0];
                pi      <= 4'h0;
                r_count <= 8'h01;                   /* CoD */
                r_stat  <= S_DRDY | S_DSC | S_DRQ;
                w       <= W_PKT;
            end
            8'hA1, 8'hEC: begin                     /* EC: as A1, not the ATAPI abort (header) */
                ik     <= 8'h0;
                r_stat <= S_BSY | S_DRDY | S_DSC;
                w      <= W_IDENT;
            end
            8'h08, 8'h90: begin
                signature;
                e_reset <= 1'b1;
                r_stat  <= S_BSY;
                dk  <= (wdata[7:0] == 8'h08) ? 2'd1 : 2'd2;
                dly <= 8'd32; w <= W_DELAY;
            end
            8'h00, 8'hEF, 8'hE0, 8'hE1, 8'hE2, 8'hE3, 8'hE5, 8'hE6, 8'hE7: begin
                r_stat <= S_BSY | S_DRDY | S_DSC;
                dk  <= 2'd0;
                dly <= 8'd16; w <= W_DELAY;
            end
            default: done(S_DRDY | S_DSC | S_ERR, E_ABRT);
            endcase
        end

        /* ---------- engine ---------- */
        case (w)
        W_DELAY: begin
            if (dly != 8'h0) dly <= dly - 8'h1;
            else begin
                r_stat <= (dk == 2'd0) ? (S_DRDY | S_DSC) : 8'h00;   /* after a reset: signature, status 0 */
                intrq  <= dk != 2'd1;                                 /* DEVICE RESET: no interrupt */
                w      <= W_IDLE;
            end
        end

        W_IDENT: begin
            c_we    <= 1'b1;
            c_waddr <= {2'b00, ik};
            c_wdata <= {idw[7:0], idw[15:8]};                  /* LE words, as ata.v */
            ik      <= ik + 8'h1;
            if (ik == 8'hFF) begin
                pw     <= 11'h0;
                r_stat <= S_DRDY | S_DSC | S_DRQ;
                intrq  <= 1'b1;
                w      <= W_PIOIN;
            end
        end

        W_SEL: begin
            if (!e_conn && !e_sel) e_sel <= 1'b1;
            else if (e_conn) begin pi <= 4'h0; w <= W_CMD; end
        end

        W_CMD: begin
            if (e_in_wr) pi <= pi + 4'h1;
            else if (e_phase != PH_CMD) begin
                dout_left <= (pkt[0] == 8'h15) ? {8'h0, pkt[4]} :
                             (pkt[0] == 8'h55) ? {pkt[7], pkt[8]} : 16'h0;
                w <= W_RUN;
            end
        end

        W_RUN: begin
            if (!e_conn)
                done(S_DRDY | S_DSC | S_ERR, E_ABRT);   /* engine went away (disc removed mid-command) */
            else case (e_phase)
            PH_DIN: begin
                cnt <= 12'h0;
                lim <= (bcl == 16'h0 || bcl > {4'h0, CHUNK_MAX}) ? CHUNK_MAX : {bcl[11:1], 1'b0};
                dq <= 64'h0; dqn <= 4'h0;
                w   <= dma_cmd ? W_DMA : W_FILL;
            end
            PH_DOUT: if (e_in_ready) begin
                cnt      <= (dout_left > {4'h0, CHUNK_MAX}) ? CHUNK_MAX : dout_left[11:0];
                r_cyl_lo <= (dout_left > {4'h0, CHUNK_MAX}) ? 8'h00 : dout_left[7:0];
                r_cyl_hi <= (dout_left > {4'h0, CHUNK_MAX}) ? 8'h08 : dout_left[15:8];
                on       <= 2'd0;
                if (dout_left == 16'h0) begin            /* data out the CDB did not announce: give up */
                    e_reset <= 1'b1;
                    done(S_DRDY | S_DSC | S_ERR, E_ABRT);
                end else begin
                    r_count <= 8'h00;                    /* data out */
                    r_stat  <= S_DRDY | S_DSC | S_DRQ;
                    intrq   <= 1'b1;
                    w       <= W_DRQOUT;
                end
            end
            PH_STAT: w <= W_STAT;
            default: ;
            endcase
        end

        W_FILL: begin
            if (fill_take) begin
                if (!cnt[0]) hold <= e_out_data;
                else begin
                    c_we    <= 1'b1;
                    c_waddr <= cnt[10:1];
                    c_wdata <= {hold, e_out_data};
                end
                cnt <= cnt + 12'd1;
            end else if (cnt == lim || (e_phase != PH_DIN && cnt != 12'h0)) begin
                if (cnt[0]) begin                        /* odd tail: pad */
                    c_we    <= 1'b1;
                    c_waddr <= cnt[10:1];
                    c_wdata <= {hold, 8'h00};
                end
                pw       <= 11'h0;
                r_cyl_lo <= cnt[7:0];
                r_cyl_hi <= {4'h0, cnt[11:8]};
                r_count  <= 8'h02;                       /* IO */
                r_stat   <= S_DRDY | S_DSC | S_DRQ;
                intrq    <= 1'b1;
                w        <= W_DRQIN;
            end else if (e_phase != PH_DIN)
                w <= W_RUN;
        end

        W_DMA: begin
            if (e_phase != PH_DIN && qn == 4'd0) w <= W_RUN;
        end

        W_DRQOUT: begin
            if (e_in_wr) begin
                on  <= on - 2'd1;
                cnt <= cnt - 12'd1;
                dout_left <= dout_left - 16'd1;
                if (on == 2'd1 && cnt == 12'd1) begin
                    r_stat <= S_BSY | S_DRDY | S_DSC;
                    w      <= W_RUN;
                end
            end else if (on != 2'd0 && e_phase != PH_DOUT) begin
                on <= 2'd0;                              /* engine done early: drop the rest */
                r_stat <= S_BSY | S_DRDY | S_DSC;
                w <= W_RUN;
            end
        end

        W_STAT: if (e_out_rd) begin e_stat <= e_out_data; w <= W_MSG; end

        W_MSG: if (e_out_rd) w <= W_REL;

        W_REL: begin
            if (e_conn) e_rel <= 1'b1;
            else begin
                r_count <= 8'h03;                        /* IO | CoD: status */
                if (e_stat == 8'h02) done(S_DRDY | S_DSC | S_ERR, {e_skey, 4'h0});
                else                 done(S_DRDY | S_DSC, 8'h00);
            end
        end
        default: ;
        endcase

        if (!en) begin
            w      <= W_IDLE;
            intrq  <= 1'b0;
            r_stat <= 8'h00;
        end
    end
end

endmodule

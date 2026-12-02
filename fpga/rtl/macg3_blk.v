/*
 * macg3_blk.v -- block-device server for the HPS (docs/phase3.md section 6)
 *
 * Serves the three block-device ports of macg3_top (unit 0 = ATA IDE0,
 * unit 1 = SCSI disk ID 0, unit 2 = CD-ROM ID 3; protocol in rtl/ata.v) to
 * a Linux helper (sw/g3cpu/tools/g3disk) on the LW bridge. The helper polls
 * PENDING, copies the sectors between the image file and the unit's sector
 * buffer through the data window, then writes ACK.
 *
 * Window (bk_addr = byte offset inside LW 0x10000..0x1FFFF, LE 32-bit words):
 *   0x0000 + u*0x2000 + 4k   data, k = 0..2047: bytes 4k..4k+3 of the
 *                            unit's 8 KB buffer, byte 4k in lane 0
 *                            (buffer words {byte 2i, byte 2i+1})
 *   0x8000 + u*0x20          unit registers:
 *     +0x00 CFG   rw  bit0 present, bit1 write protect (unit 1 only)
 *     +0x04 SIZE  rw  sectors
 *     +0x08 REQ   ro  bit31 req pending, bit8 write, [4:0] sectors
 *     +0x0C LBA   ro
 *     +0x10 ACK   wo  any write: one-clock blk_ack (ignored without req)
 *     +0x14 NREQ  ro  requests acked since reset, by either host (LW or hps_io)
 *     +0x18 DSIZE ro  size the drive sees (LW SIZE or the hps_io mount)
 *     +0x1C SVC   ro  clocks / 64 with the drive's request up (service time
 *                     by either host, since reset; v3.9)
 *   0x8060 ID        0x424C4B31 ("1KLB" LE bytes)
 *   0x8064 PENDING   [2:0] req per unit (LW-owned units), [10:8] write per unit
 *   0x8068 DRIVES    [2:0] present as the drives see it, [6:4] LW-owned,
 *                    [10:8] hps_io request in flight, [14:12] any request
 *   0x806C DDRBASE   rw [31:16] host PA of the disk DDR buffer (64 KB
 *                    aligned), bit0 enable (seam v3.9, docs/disk_ddr.md)
 *   0x8070 DDRSTAT   ro [15:0] engine copies, [31:16] AXI error responses
 *
 * DDR data path (DDRBASE enabled): unit u's slot is DDRBASE + u*0x2000,
 * raw disk bytes in order. An ACK write with bit 1 set on a read request
 * makes the engine copy the request's sectors slot -> unit buffer through
 * macg3_acp (bx_*), then blk_ack. A write request is first copied unit
 * buffer -> slot and only then shown in PENDING; the helper acks it with
 * a plain ACK write. PENDING hides a unit from an ACK|2 until its request
 * drops. While the engine runs it owns the buffer port: LW data window
 * accesses read 0 / are dropped.
 *
 * bk_req is a one-clock strobe; bk_ack answers it 1..4 clocks later. All
 * configuration is on the bridge reset (survives a chipset reset). Unit
 * buffer ports read with one clock of latency (rtl/ata.v).
 */
module macg3_blk (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        bk_req,
    input  wire        bk_we,
    input  wire [15:0] bk_addr,
    input  wire [31:0] bk_wdata,
    output reg         bk_ack,
    output reg  [31:0] bk_rdata,

    output reg  [2:0]  present,
    output reg         wp,
    output reg  [31:0] size0,
    output reg  [31:0] size1,
    output reg  [31:0] size2,

    input  wire [2:0]  req,
    input  wire [2:0]  wr,
    input  wire [31:0] lba0,
    input  wire [31:0] lba1,
    input  wire [31:0] lba2,
    input  wire [4:0]  cnt0,
    input  wire [4:0]  cnt1,
    input  wire [4:0]  cnt2,
    output reg  [2:0]  ack,

    output reg  [11:0] buf_addr,       /* shared by the three units */
    output reg  [15:0] buf_wdata,
    output reg  [2:0]  buf_we,
    input  wire [15:0] rdata0,
    input  wire [15:0] rdata1,
    input  wire [15:0] rdata2,

    /* what the drives see (macg3_hpsdisk), for status only */
    input  wire [2:0]  dev_present,
    input  wire [95:0] dev_size,
    input  wire [2:0]  dev_req,
    input  wire [2:0]  dev_ack,
    input  wire [2:0]  hps_busy,

    /* block engine -> macg3_acp (8-beat bursts) */
    output reg         bx_req,
    output reg         bx_we,
    output wire [31:0] bx_addr,
    output wire [31:0] bx_wdata,
    output wire        bx_wvalid,
    input  wire        bx_wtake,
    input  wire [31:0] bx_rdata,
    input  wire        bx_rbeat,
    output wire        bx_rready,
    input  wire        bx_done,
    input  wire        bx_err
);

localparam [2:0] B_IDLE = 3'd0, B_W2 = 3'd1, B_R1 = 3'd2, B_R2 = 3'd3, B_R3 = 3'd4;
reg [2:0]  st;
integer    i;
reg [1:0]  unit;
reg [15:0] wsave;
reg [15:0] lo;
reg [31:0] nreq0, nreq1, nreq2;
reg [31:0] svc0, svc1, svc2;
reg [5:0]  svc_pre;

/* DDR block engine */
reg  [15:0] ddr_base;
reg         ddr_en;
reg  [15:0] e_copies, e_errs;
reg  [2:0]  rdq;          /* ACK|2 seen: copy slot -> buffer, then ack */
reg  [2:0]  hide;         /* hidden from PENDING until the request drops */
reg  [2:0]  wdone;        /* write request's data is in the slot */
reg         e_act;        /* engine running */
reg         e_dir;        /* 1 = buffer -> slot (write request) */
reg  [1:0]  e_unit;
reg  [8:0]  e_nb;         /* bursts in this copy (16 per sector) */
reg  [8:0]  e_bi;         /* bursts issued/done */
reg  [10:0] e_beat;       /* beats moved (read: written to the buffer) */
reg         e_ph;         /* read: high half of the beat pending */
reg  [15:0] e_hi;
reg         e_fin;        /* read: last beat written, ack next clock */
/* write prefetch: f_st 0 addr lo, 1 addr hi, 2 sample lo, 3 sample hi, 4 word ready */
reg  [2:0]  f_st;
reg  [10:0] f_beat;
reg  [15:0] f_lo;
reg  [31:0] f_word;

assign bx_addr   = {ddr_base, 1'b0, e_unit, e_bi[7:0], 5'b00000};
assign bx_wdata  = f_word;
assign bx_wvalid = e_act && e_dir && (f_st == 3'd4);
assign bx_rready = !e_ph;

function [4:0] nsect(input [4:0] c);
    nsect = (c == 5'd0) ? 5'd1 : (c > 5'd16) ? 5'd16 : c;
endfunction
reg [4:0] cnt_u [0:2];
always @(*) begin cnt_u[0] = cnt0; cnt_u[1] = cnt1; cnt_u[2] = cnt2; end

wire [2:0] wneed = req & wr & ~wdone & {3{ddr_en}};
wire [2:0] pend  = req & ~hide & (~(wr & {3{ddr_en}}) | wdone);
wire [2:0] rreq  = rdq & req;
wire [1:0] r_sel = rreq[0] ? 2'd0 : rreq[1] ? 2'd1 : 2'd2;
wire [1:0] w_sel = wneed[0] ? 2'd0 : wneed[1] ? 2'd1 : 2'd2;

wire        is_reg = bk_addr[15];
wire [1:0]  du     = bk_addr[14:13];         /* data window unit */
wire [1:0]  ru     = bk_addr[6:5];           /* register unit */
wire [2:0]  ri     = bk_addr[4:2];

reg [15:0] rsel;
always @(*) case (e_act ? e_unit : unit)
    2'd0: rsel = rdata0;
    2'd1: rsel = rdata1;
    default: rsel = rdata2;
endcase

function [31:0] regrd(input [1:0] u, input [2:0] r);
    reg [31:0] v;
    begin
        v = 32'h0;
        case (u)
        2'd0: case (r)
            3'd0: v = {31'h0, present[0]};
            3'd1: v = size0;
            3'd2: v = {req[0], 22'h0, wr[0], 3'h0, cnt0};
            3'd3: v = lba0;
            3'd5: v = nreq0;
            3'd6: v = dev_size[31:0];
            3'd7: v = svc0;
            default: ;
        endcase
        2'd1: case (r)
            3'd0: v = {30'h0, wp, present[1]};
            3'd1: v = size1;
            3'd2: v = {req[1], 22'h0, wr[1], 3'h0, cnt1};
            3'd3: v = lba1;
            3'd5: v = nreq1;
            3'd6: v = dev_size[63:32];
            3'd7: v = svc1;
            default: ;
        endcase
        2'd2: case (r)
            3'd0: v = {31'h0, present[2]};
            3'd1: v = size2;
            3'd2: v = {req[2], 22'h0, wr[2], 3'h0, cnt2};
            3'd3: v = lba2;
            3'd5: v = nreq2;
            3'd6: v = dev_size[95:64];
            3'd7: v = svc2;
            default: ;
        endcase
        default: case (r)
            3'd0: v = 32'h424C4B31;
            3'd1: v = {21'h0, wr & pend, 5'h0, pend};
            3'd2: v = {17'h0, dev_req, 1'b0, hps_busy, 1'b0, present, 1'b0, dev_present};
            3'd3: v = {ddr_base, 15'h0, ddr_en};
            3'd4: v = {e_errs, e_copies};
            default: ;
        endcase
        endcase
        regrd = v;
    end
endfunction

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        st <= B_IDLE; unit <= 2'd0; wsave <= 16'h0; lo <= 16'h0;
        bk_ack <= 1'b0; bk_rdata <= 32'h0;
        present <= 3'b000; wp <= 1'b0;
        size0 <= 32'h0; size1 <= 32'h0; size2 <= 32'h0;
        ack <= 3'b000;
        buf_addr <= 12'h0; buf_wdata <= 16'h0; buf_we <= 3'b000;
        nreq0 <= 32'h0; nreq1 <= 32'h0; nreq2 <= 32'h0;
        svc0 <= 32'h0; svc1 <= 32'h0; svc2 <= 32'h0; svc_pre <= 6'd0;
        ddr_base <= 16'h0; ddr_en <= 1'b0; e_copies <= 16'h0; e_errs <= 16'h0;
        rdq <= 3'b000; hide <= 3'b000; wdone <= 3'b000;
        e_act <= 1'b0; e_dir <= 1'b0; e_unit <= 2'd0; e_nb <= 9'd0; e_bi <= 9'd0;
        e_beat <= 11'd0; e_ph <= 1'b0; e_hi <= 16'h0; e_fin <= 1'b0;
        f_st <= 3'd0; f_beat <= 11'd0; f_lo <= 16'h0; f_word <= 32'h0;
        bx_req <= 1'b0; bx_we <= 1'b0;
    end else begin
        bk_ack <= 1'b0;
        ack    <= 3'b000;
        buf_we <= 3'b000;
        if (dev_ack[0]) nreq0 <= nreq0 + 32'd1;
        if (dev_ack[1]) nreq1 <= nreq1 + 32'd1;
        if (dev_ack[2]) nreq2 <= nreq2 + 32'd1;
        svc_pre <= svc_pre + 6'd1;
        if (svc_pre == 6'd63) begin
            if (dev_req[0]) svc0 <= svc0 + 32'd1;
            if (dev_req[1]) svc1 <= svc1 + 32'd1;
            if (dev_req[2]) svc2 <= svc2 + 32'd1;
        end

        case (st)
        B_IDLE: if (bk_req) begin
            if (is_reg) begin
                bk_ack   <= 1'b1;
                bk_rdata <= regrd(ru, ri);
                if (bk_we && ru == 2'd3 && ri == 3'd3) begin
                    ddr_base <= bk_wdata[31:16];
                    ddr_en   <= bk_wdata[0];
                end
                if (bk_we && ru != 2'd3) case (ri)
                    3'd0: begin
                        present[ru] <= bk_wdata[0];
                        if (ru == 2'd1) wp <= bk_wdata[1];
                    end
                    3'd1: case (ru)
                        2'd0: size0 <= bk_wdata;
                        2'd1: size1 <= bk_wdata;
                        default: size2 <= bk_wdata;
                    endcase
                    3'd4: if (req[ru] && !hide[ru]) begin
                        if (bk_wdata[1] && ddr_en && !wr[ru]) begin
                            rdq[ru]  <= 1'b1;     /* engine copies, then acks */
                            hide[ru] <= 1'b1;
                        end else
                            ack[ru] <= 1'b1;
                    end
                    default: ;
                endcase
            end else if (du == 2'd3 || e_act) begin
                bk_ack   <= 1'b1;             /* no unit 3: reads 0, writes dropped */
                bk_rdata <= 32'h0;
            end else begin
                unit     <= du;
                buf_addr <= {bk_addr[12:2], 1'b0};
                if (bk_we) begin
                    buf_wdata  <= {bk_wdata[7:0], bk_wdata[15:8]};
                    buf_we[du] <= 1'b1;
                    wsave      <= {bk_wdata[23:16], bk_wdata[31:24]};
                    st         <= B_W2;
                end else
                    st <= B_R1;
            end
        end

        B_W2: begin
            buf_addr     <= {buf_addr[11:1], 1'b1};
            buf_wdata    <= wsave;
            buf_we[unit] <= 1'b1;
            bk_ack       <= 1'b1;
            st           <= B_IDLE;
        end

        /* addr 2k set in IDLE; the unit latches word 2k on the B_R1 edge */
        B_R1: begin buf_addr <= {buf_addr[11:1], 1'b1}; st <= B_R2; end
        B_R2: begin lo <= rsel; st <= B_R3; end
        B_R3: begin
            bk_rdata <= {rsel[7:0], rsel[15:8], lo[7:0], lo[15:8]};
            bk_ack   <= 1'b1;
            st       <= B_IDLE;
        end

        default: st <= B_IDLE;
        endcase

        /* ---- DDR block engine ---- */
        for (i = 0; i < 3; i = i + 1)
            if (!req[i]) begin hide[i] <= 1'b0; wdone[i] <= 1'b0; rdq[i] <= 1'b0; end

        if (!e_act) begin
            /* start: only between LW data window accesses */
            if (st == B_IDLE && !(bk_req && !is_reg) && (|(rdq & req) || |wneed)) begin
                e_act  <= 1'b1;
                e_bi   <= 9'd0;
                e_beat <= 11'd0;
                e_ph   <= 1'b0;
                e_fin  <= 1'b0;
                f_st   <= 3'd0;
                f_beat <= 11'd0;
                bx_req <= 1'b1;
                if (|(rdq & req)) begin
                    e_dir       <= 1'b0;
                    bx_we       <= 1'b0;
                    e_unit      <= r_sel;
                    e_nb        <= {nsect(cnt_u[r_sel]), 4'b0000};
                    rdq[r_sel]  <= 1'b0;
                end else begin
                    e_dir       <= 1'b1;
                    bx_we       <= 1'b1;
                    e_unit      <= w_sel;
                    e_nb        <= {nsect(cnt_u[w_sel]), 4'b0000};
                end
            end
        end else begin
            if (bx_err) e_errs <= e_errs + 16'd1;
            if (bx_done) begin
                e_bi <= e_bi + 9'd1;
                if (e_bi + 9'd1 == e_nb) bx_req <= 1'b0;
            end
            if (!e_dir) begin
                /* slot -> buffer: two buffer writes per beat */
                if (bx_rbeat) begin
                    buf_addr       <= {e_beat, 1'b0};
                    buf_wdata      <= {bx_rdata[7:0], bx_rdata[15:8]};
                    buf_we[e_unit] <= 1'b1;
                    e_hi           <= {bx_rdata[23:16], bx_rdata[31:24]};
                    e_ph           <= 1'b1;
                end else if (e_ph) begin
                    buf_addr       <= {e_beat, 1'b1};
                    buf_wdata      <= e_hi;
                    buf_we[e_unit] <= 1'b1;
                    e_ph           <= 1'b0;
                    e_beat         <= e_beat + 11'd1;
                    if ({1'b0, e_beat} + 12'd1 == {e_nb, 3'b000})
                        e_fin <= 1'b1;
                end
                if (e_fin) begin
                    if (req[e_unit]) ack[e_unit] <= 1'b1;
                    e_copies <= e_copies + 16'd1;
                    e_act    <= 1'b0;
                    e_fin    <= 1'b0;
                end
            end else begin
                /* buffer -> slot: prefetch one beat (4 clocks), hand it over */
                case (f_st)
                3'd0: begin buf_addr <= {f_beat, 1'b0}; f_st <= 3'd1; end
                3'd1: begin buf_addr <= {f_beat, 1'b1}; f_st <= 3'd2; end
                3'd2: begin f_lo <= rsel; f_st <= 3'd3; end
                3'd3: begin f_word <= {rsel[7:0], rsel[15:8], f_lo[7:0], f_lo[15:8]}; f_st <= 3'd4; end
                default: if (bx_wtake) begin
                    f_beat <= f_beat + 11'd1;
                    f_st   <= 3'd0;
                end
                endcase
                if (bx_done && e_bi + 9'd1 == e_nb) begin
                    wdone[e_unit] <= req[e_unit];
                    e_copies <= e_copies + 16'd1;
                    e_act    <= 1'b0;
                end
            end
        end
    end
end

endmodule

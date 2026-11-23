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
 *   0x8060 ID        0x424C4B31 ("1KLB" LE bytes)
 *   0x8064 PENDING   [2:0] req per unit (LW-owned units), [10:8] write per unit
 *   0x8068 DRIVES    [2:0] present as the drives see it, [6:4] LW-owned,
 *                    [10:8] hps_io request in flight, [14:12] any request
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
    input  wire [2:0]  hps_busy
);

localparam [2:0] B_IDLE = 3'd0, B_W2 = 3'd1, B_R1 = 3'd2, B_R2 = 3'd3, B_R3 = 3'd4;
reg [2:0]  st;
reg [1:0]  unit;
reg [15:0] wsave;
reg [15:0] lo;
reg [31:0] nreq0, nreq1, nreq2;

wire        is_reg = bk_addr[15];
wire [1:0]  du     = bk_addr[14:13];         /* data window unit */
wire [1:0]  ru     = bk_addr[6:5];           /* register unit */
wire [2:0]  ri     = bk_addr[4:2];

reg [15:0] rsel;
always @(*) case (unit)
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
            default: ;
        endcase
        2'd1: case (r)
            3'd0: v = {30'h0, wp, present[1]};
            3'd1: v = size1;
            3'd2: v = {req[1], 22'h0, wr[1], 3'h0, cnt1};
            3'd3: v = lba1;
            3'd5: v = nreq1;
            3'd6: v = dev_size[63:32];
            default: ;
        endcase
        2'd2: case (r)
            3'd0: v = {31'h0, present[2]};
            3'd1: v = size2;
            3'd2: v = {req[2], 22'h0, wr[2], 3'h0, cnt2};
            3'd3: v = lba2;
            3'd5: v = nreq2;
            3'd6: v = dev_size[95:64];
            default: ;
        endcase
        default: case (r)
            3'd0: v = 32'h424C4B31;
            3'd1: v = {21'h0, wr & req, 5'h0, req};
            3'd2: v = {17'h0, dev_req, 1'b0, hps_busy, 1'b0, present, 1'b0, dev_present};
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
    end else begin
        bk_ack <= 1'b0;
        ack    <= 3'b000;
        buf_we <= 3'b000;
        if (dev_ack[0]) nreq0 <= nreq0 + 32'd1;
        if (dev_ack[1]) nreq1 <= nreq1 + 32'd1;
        if (dev_ack[2]) nreq2 <= nreq2 + 32'd1;

        case (st)
        B_IDLE: if (bk_req) begin
            if (is_reg) begin
                bk_ack   <= 1'b1;
                bk_rdata <= regrd(ru, ri);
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
                    3'd4: if (req[ru]) ack[ru] <= 1'b1;
                    default: ;
                endcase
            end else if (du == 2'd3) begin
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
    end
end

endmodule

/*
 * macg3_hpsdisk.v -- the drives' block-device ports (rtl/ata.v protocol)
 * served by Main_MiSTer through hps_io (sd_* / img_*, WIDE=1, BLKSZ=512),
 * with the LW block server (macg3_blk.v, Linux helper g3disk) as a per-unit
 * override. docs/phase3.md section 6.
 *
 * Units: 0 ATA IDE0, 1 SCSI ID 0, 2 CD-ROM ID 3 (the hps_io slot order is
 * mapped in MacG3.sv). A unit belongs to the LW server while its LW CFG
 * present bit is set, otherwise to hps_io: present/size/write protect come
 * from the last img_mounted for that unit (size 0 = unmounted).
 *
 * hps_io handshake per request: sd_rd/sd_wr with sd_lba / sd_blk_cnt
 * (sectors - 1) held until sd_ack rises; the HPS moves the data while
 * sd_ack is high (read: sd_buff_wr words into the unit's sector buffer;
 * write: sd_buff_din = buffer word at sd_buff_addr, one clock of latency as
 * an altsyncram); sd_ack falling = done -> one-clock blk_ack. Main_MiSTer's
 * 16-bit words carry the first byte in bits 7:0; the drives' buffer words
 * are {byte 2i, byte 2i+1}, hence the byte swaps.
 */
module macg3_hpsdisk (
    input  wire        clk,
    input  wire        rst_n,

    /* drives (flattened per unit: unit u in bits [u*W +: W]) */
    input  wire [2:0]  dev_req,
    input  wire [2:0]  dev_wr,
    input  wire [95:0] dev_lba,
    input  wire [14:0] dev_cnt,
    input  wire [47:0] dev_rdata,
    output wire [2:0]  dev_present,
    output wire        dev_wp,
    output wire [95:0] dev_size,
    output wire [2:0]  dev_ack,
    output wire [35:0] dev_buf_addr,
    output wire [47:0] dev_buf_wdata,
    output wire [2:0]  dev_buf_we,

    /* LW block server (macg3_blk) */
    input  wire [2:0]  lw_present,
    input  wire [2:0]  lw_blip,            /* one-clock media change from the LW server (CFG bit2) */
    input  wire        lw_wp,
    input  wire [95:0] lw_size,
    output wire [2:0]  lw_req,             /* dev_req of the LW-owned units */
    input  wire [2:0]  lw_ack,
    input  wire [11:0] lw_buf_addr,
    input  wire [15:0] lw_buf_wdata,
    input  wire [2:0]  lw_buf_we,

    /* hps_io */
    input  wire [2:0]  img_mounted,
    input  wire        img_readonly,
    input  wire [63:0] img_size,
    output reg  [95:0] sd_lba,
    output reg  [17:0] sd_blk_cnt,
    output reg  [2:0]  sd_rd,
    output reg  [2:0]  sd_wr,
    input  wire [2:0]  sd_ack,
    input  wire [12:0] sd_buff_addr,
    input  wire [15:0] sd_buff_dout,
    input  wire        sd_buff_wr,
    output wire [47:0] sd_buff_din,
    output wire [2:0]  hps_busy          /* hps_io request in flight */
);

reg  [2:0]  h_present;
reg         h_wp;
reg  [95:0] h_size;
reg  [2:0]  h_ack;
reg  [2:0]  ack_q;                 /* sd_ack of the previous clock */
reg         cd_blip;               /* CD-ROM (unit 2) remounted: present low for one clock = media change (scsi_disk.v) */

wire [2:0] lw_own = lw_present;
assign lw_req      = dev_req & lw_own;
/* lw_blip: g3disk's media change (macg3_blk CFG bit2) while it keeps the unit */
assign dev_present = (lw_present & ~lw_blip) | (h_present & ~lw_own & {~cd_blip, 2'b11});
assign dev_wp      = lw_own[1] ? lw_wp : h_wp;
assign dev_ack     = (lw_ack & lw_own) | (h_ack & ~lw_own);

wire [15:0] h_wdata = {sd_buff_dout[7:0], sd_buff_dout[15:8]};

genvar u;
generate for (u = 0; u < 3; u = u + 1) begin : g_unit
    assign dev_size[u*32 +: 32]      = lw_own[u] ? lw_size[u*32 +: 32] : h_size[u*32 +: 32];
    assign dev_buf_addr[u*12 +: 12]  = lw_own[u] ? lw_buf_addr  : sd_buff_addr[11:0];
    assign dev_buf_wdata[u*16 +: 16] = lw_own[u] ? lw_buf_wdata : h_wdata;
    assign dev_buf_we[u]             = lw_own[u] ? lw_buf_we[u] : (sd_buff_wr && sd_ack[u]);
    assign sd_buff_din[u*16 +: 16]   = {dev_rdata[u*16 +: 8], dev_rdata[u*16 + 8 +: 8]};
end endgenerate

/* per-unit request state: 0 idle, 1 waiting for sd_ack, 2 transfer, 3 acked */
reg [5:0] st;
assign hps_busy = {|st[5:4], |st[3:2], |st[1:0]};
integer i;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        h_present <= 3'b000; h_wp <= 1'b0; h_size <= 96'h0;
        h_ack <= 3'b000; ack_q <= 3'b000; st <= 6'h0; cd_blip <= 1'b0;
        sd_lba <= 96'h0; sd_blk_cnt <= 18'h0; sd_rd <= 3'b000; sd_wr <= 3'b000;
    end else begin
        ack_q <= sd_ack;
        h_ack <= 3'b000;
        cd_blip <= img_mounted[2];
        for (i = 0; i < 3; i = i + 1) begin
            if (img_mounted[i]) begin
                h_present[i] <= img_size != 64'h0;
                h_size[i*32 +: 32] <= (|img_size[63:41]) ? 32'hFFFFFFFF : img_size[40:9];
                if (i == 1) h_wp <= img_readonly;
            end
            case (st[i*2 +: 2])
            2'd0: if (dev_req[i] && !lw_own[i] && h_present[i]) begin
                sd_lba[i*32 +: 32]   <= dev_lba[i*32 +: 32];
                sd_blk_cnt[i*6 +: 6] <= (dev_cnt[i*5 +: 5] == 5'd0) ? 6'd0 : {1'b0, dev_cnt[i*5 +: 5]} - 6'd1;
                sd_rd[i] <= !dev_wr[i];
                sd_wr[i] <= dev_wr[i];
                st[i*2 +: 2] <= 2'd1;
            end
            2'd1: if (sd_ack[i]) begin
                sd_rd[i] <= 1'b0;
                sd_wr[i] <= 1'b0;
                st[i*2 +: 2] <= 2'd2;
            end
            2'd2: if (ack_q[i] && !sd_ack[i]) begin
                h_ack[i] <= 1'b1;
                st[i*2 +: 2] <= 2'd3;
            end
            default: st[i*2 +: 2] <= 2'd0;   /* the drive drops blk_req the clock after blk_ack */
            endcase
        end
    end
end

endmodule

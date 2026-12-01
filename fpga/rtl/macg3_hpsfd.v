/*
 * macg3_hpsfd.v -- the SWIM3 floppy image on hps_io slot 3 (OSD "SC3", Main_MiSTer sd_* / img_*,
 * WIDE=1, BLKSZ=512); docs/swim3.md. Separate from macg3_hpsdisk.v (units 0-2) on purpose.
 *
 * Media: img_mounted (this slot) latches the image size in sectors (0 = unmounted) and write
 * protect, and sends swim3 an insert pulse. The pulse is sent again when the chipset leaves reset
 * (core load, seam CTRL bit 0, a guest Restart), since swim3's drive state is reset with it: an
 * image mounted in the OSD is in the drive at every boot. Ejecting in the guest leaves it mounted
 * (seam FLOPPY bit 1 or re-selecting it in the OSD puts it back).
 *
 * A mount (img_mounted) while a request still waits for sd_ack cancels that request (completed to swim3
 * without HPS access), so an old-disk request is never served from the newly mounted file.
 *
 * Requests: one sector each (sd_blk_cnt 0), the macg3_hpsdisk handshake: sd_rd/sd_wr with sd_lba
 * held until sd_ack rises, data moves while sd_ack is high, sd_ack falling = done -> one-clock
 * fd_ack. Main_MiSTer's words carry the first byte in bits 7:0, the drive buffer {byte 2i,
 * byte 2i+1}: byte swaps both ways.
 */
module macg3_hpsfd (
    input  wire        clk,
    input  wire        rst_n,          /* bridges (MiSTer reset) */
    input  wire        chip_rst_n,     /* chipset reset: re-insert after it */

    /* swim3 (macg3_top fd_*) */
    output reg         fd_mounted,
    output reg  [31:0] fd_sectors,
    output reg         fd_wp,
    input  wire        fd_req,
    input  wire        fd_write,
    input  wire [31:0] fd_lba,
    output reg         fd_ack,
    output wire [11:0] fd_buf_addr,
    output wire [15:0] fd_buf_wdata,
    output wire        fd_buf_we,
    input  wire [15:0] fd_buf_rdata,

    /* hps_io slot 3 */
    input  wire        img_mounted,
    input  wire        img_readonly,
    input  wire [63:0] img_size,
    output reg  [31:0] sd_lba,
    output reg         sd_rd,
    output reg         sd_wr,
    input  wire        sd_ack,
    input  wire [12:0] sd_buff_addr,
    input  wire [15:0] sd_buff_dout,
    input  wire        sd_buff_wr,
    output wire [15:0] sd_buff_din
);

assign fd_buf_addr  = {4'h0, sd_buff_addr[7:0]};
assign fd_buf_wdata = {sd_buff_dout[7:0], sd_buff_dout[15:8]};
assign fd_buf_we    = sd_buff_wr && sd_ack;
assign sd_buff_din  = {fd_buf_rdata[7:0], fd_buf_rdata[15:8]};

reg  [1:0]  st;
reg         ack_q;
reg  [2:0]  crst;                   /* chip_rst_n history: insert a few clocks after it rises */

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        fd_mounted <= 1'b0; fd_sectors <= 32'h0; fd_wp <= 1'b0; fd_ack <= 1'b0;
        sd_lba <= 32'h0; sd_rd <= 1'b0; sd_wr <= 1'b0; st <= 2'd0; ack_q <= 1'b0; crst <= 3'b000;
    end else begin
        fd_mounted <= 1'b0;
        fd_ack     <= 1'b0;
        ack_q      <= sd_ack;
        crst       <= {crst[1:0], chip_rst_n};
        if (img_mounted) begin
            fd_sectors <= (|img_size[63:41]) ? 32'h0 : img_size[40:9];
            fd_wp      <= img_readonly;
            fd_mounted <= 1'b1;
        end else if (crst[2:1] == 2'b01 && fd_sectors != 32'h0)
            fd_mounted <= 1'b1;

        case (st)
        2'd0: if (fd_req && fd_sectors != 32'h0) begin
            sd_lba <= fd_lba;
            sd_rd  <= !fd_write;
            sd_wr  <= fd_write;
            st     <= 2'd1;
        end else if (fd_req) begin
            fd_ack <= 1'b1;               /* no image: complete at once (swim3 never asks then) */
            st     <= 2'd3;
        end
        2'd1: if (img_mounted && !sd_ack) begin
            /* a new image is mounted while this request still waits for the HPS: cancel it, so Main_MiSTer
             * never serves an old-disk request from the new file (swim3 has taken the disk out by now) */
            sd_rd <= 1'b0; sd_wr <= 1'b0;
            fd_ack <= 1'b1;
            st    <= 2'd3;
        end else if (sd_ack) begin
            sd_rd <= 1'b0; sd_wr <= 1'b0;
            st    <= 2'd2;
        end
        2'd2: if (ack_q && !sd_ack) begin
            fd_ack <= 1'b1;
            st     <= 2'd3;
        end
        default: st <= 2'd0;              /* swim3 drops fd_req the clock after fd_ack */
        endcase
    end
end

endmodule

/*
 * heathrow_top.v -- Apple Heathrow MacIO ASIC top (BAR = 0xF3000000)
 *
 * Decodes accesses in the Heathrow BAR window [0xF3000000, 0xF4000000)
 * and routes them to sub-blocks.  The BAR base is passed in as a
 * parameter from macg3_top (it reflects what Grackle programmed).
 *
 * Sub-block memory map (offsets from heathrow BAR):
 *   +0x00000..+0x07FFF  PIC, feature control, misc system registers
 *     +0x000  Device registers (Media Bay, etc.)
 *     +0x020..+0x03F  PIC group 1 (IntEvents1/Mask1/Clear1/Levels1)
 *     +0x030..+0x03F  PIC group 2 (IntEvents2/Mask2/Clear2/Levels2)
 *     +0x038  Feature Control Register (FCR)
 *   +0x08000..+0x0FFFF  DBDMA (8 channels × 0x200)
 *   +0x10000..+0x12FFF  (reserved / VIA-related aux)
 *   +0x13000..+0x13FFF  ESCC Z85C30 serial
 *   +0x14000..+0x14FFF  AWACS sound codec interface
 *   +0x15000..+0x15FFF  SWIM3 floppy (stub)
 *   +0x16000..+0x16FFF  Cuda / 6522 VIA
 *   +0x18000..+0x1BFFF  MESH SCSI (stub)
 *   +0x60000..+0x7FFFF  NVRAM (8 KB, byte-mapped every 16 bytes)
 *
 * Feature Control Register (+0x38):
 *   Various device enable bits; Phase 2 just stores the value.
 *   Bit layout per Apple Feature Control spec (Heathrow):
 *   bits 2:0 = media bay mode; bit 25 = IDE/ATA enable; etc.
 */
`include "macg3_bus.vh"

module heathrow_top (
    input  wire        clk,
    input  wire        rst_n,

    /* bus slave; full 32-bit guest address */
    input  wire [31:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,
    output reg         err,

    /* IRQ output (combined from all sub-blocks) */
    output wire        irq_out,

    /* ESCC channel A TX (console output in sim) */
    output wire [7:0]  escc_tx_char,
    output wire        escc_tx_valid
);

/* Offset within heathrow window */
wire [23:0] h_off = addr[23:0];

/* Sub-block chip-selects */
wire cs_pic   = (h_off[23:8] == 16'h0000);        /* +0x00000..+0x000FF */
wire cs_dbdma = (h_off[23:13] == 11'h004);         /* +0x08000..+0x09FFF */
wire cs_escc  = (h_off[23:12] == 12'h013);         /* +0x13000..+0x13FFF */
wire cs_awacs = (h_off[23:12] == 12'h014);         /* +0x14000..+0x14FFF */
wire cs_swim3 = (h_off[23:12] == 12'h015);         /* +0x15000..+0x15FFF */
wire cs_via   = (h_off[23:13] == 11'h00B);          /* +0x16000..+0x17FFF (VIA regs span 8 KB) */
wire cs_mesh  = (h_off[23:14] == 10'h006);         /* +0x18000..+0x1BFFF */
wire cs_nvram = (h_off[23:17] == 7'h03);            /* +0x60000..+0x7FFFF */

/* Feature Control Register (+0x038) */
reg [31:0] fcr;
wire cs_fcr = cs_pic && (h_off[7:0] == 8'h38);

/* PIC sub-block */
wire [31:0] pic_rdata;
wire        pic_ack;
wire        irq_pic;
wire        via_irq;

heathrow_pic u_pic (
    .clk    (clk),
    .rst_n  (rst_n),
    .addr   (h_off[23:0]),
    .wdata  (wdata),
    .rdata  (pic_rdata),
    .we     (we && cs_pic && !cs_fcr),
    .re     (re && cs_pic && !cs_fcr),
    .ack    (pic_ack),
    .src1   (32'h0),   /* Phase 2: no hardware IRQ sources */
    .src2   (32'h0),
    .irq_out(irq_pic)
);

/* DBDMA sub-block */
wire [31:0] dbdma_rdata;
wire        dbdma_ack;

dbdma u_dbdma (
    .clk    (clk),
    .rst_n  (rst_n),
    .addr   (h_off[23:0]),
    .wdata  (wdata),
    .rdata  (dbdma_rdata),
    .we     (we && cs_dbdma),
    .re     (re && cs_dbdma),
    .ack    (dbdma_ack)
);

/* ESCC sub-block */
wire [31:0] escc_rdata;
wire        escc_ack;
wire [7:0]  escc_tx_char_w;
wire        escc_tx_valid_w;

escc u_escc (
    .clk      (clk),
    .rst_n    (rst_n),
    .addr     (h_off[23:0]),
    .wdata    (wdata),
    .rdata    (escc_rdata),
    .we       (we && cs_escc),
    .re       (re && cs_escc),
    .ack      (escc_ack),
    .tx_char  (escc_tx_char_w),
    .tx_valid (escc_tx_valid_w),
    .tx_ready (1'b1)
);

/* AWACS sub-block */
wire [31:0] awacs_rdata;
wire        awacs_ack;

awacs u_awacs (
    .clk    (clk),
    .rst_n  (rst_n),
    .addr   (h_off[23:0]),
    .wdata  (wdata),
    .rdata  (awacs_rdata),
    .we     (we && cs_awacs),
    .re     (re && cs_awacs),
    .ack    (awacs_ack)
);

/* SWIM3 stub */
wire [31:0] swim3_rdata;
wire        swim3_ack;

swim3_stub u_swim3 (
    .clk    (clk),
    .rst_n  (rst_n),
    .addr   (h_off[23:0]),
    .wdata  (wdata),
    .rdata  (swim3_rdata),
    .we     (we && cs_swim3),
    .re     (re && cs_swim3),
    .ack    (swim3_ack)
);

/* Cuda/VIA sub-block */
wire [31:0] via_rdata;
wire        via_ack;

cuda_via u_via (
    .clk    (clk),
    .rst_n  (rst_n),
    .addr   (h_off[23:0]),
    .wdata  (wdata),
    .rdata  (via_rdata),
    .we     (we && cs_via),
    .re     (re && cs_via),
    .ack    (via_ack),
    .irq_via(via_irq)
);

/* MESH stub */
wire [31:0] mesh_rdata;
wire        mesh_ack;

mesh_stub u_mesh (
    .clk    (clk),
    .rst_n  (rst_n),
    .addr   (h_off[23:0]),
    .wdata  (wdata),
    .rdata  (mesh_rdata),
    .we     (we && cs_mesh),
    .re     (re && cs_mesh),
    .ack    (mesh_ack)
);

/* NVRAM sub-block */
wire [31:0] nvram_rdata;
wire        nvram_ack;

nvram u_nvram (
    .clk    (clk),
    .rst_n  (rst_n),
    .addr   (h_off[23:0]),
    .wdata  (wdata),
    .rdata  (nvram_rdata),
    .we     (we && cs_nvram),
    .re     (re && cs_nvram),
    .ack    (nvram_ack)
);

/* IRQ output: PIC out */
assign irq_out = irq_pic;

/* FCR access and read-data/ack mux */
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        fcr   <= 32'h3AFF3E03;  /* typical reset default from ROM trace */
        rdata <= 32'h0;
        ack   <= 1'b0;
        err   <= 1'b0;
    end else begin
        ack <= 1'b0;
        err <= 1'b0;

        if (cs_fcr && (we || re)) begin
            ack <= 1'b1;
            if (re) rdata <= fcr;
            if (we) fcr   <= wdata;
        end else if (we || re) begin
            /* Only propagate sub-block acks when this heathrow is actively
               selected.  Without this guard, via_ack from tick N persists
               into the bus-idle tick N+1 and injects stale rdata into the
               next transaction. */
            if      (pic_ack)   begin ack <= 1'b1; rdata <= pic_rdata;   end
            else if (dbdma_ack) begin ack <= 1'b1; rdata <= dbdma_rdata; end
            else if (escc_ack)  begin ack <= 1'b1; rdata <= escc_rdata;  end
            else if (awacs_ack) begin ack <= 1'b1; rdata <= awacs_rdata; end
            else if (swim3_ack) begin ack <= 1'b1; rdata <= swim3_rdata; end
            else if (via_ack)   begin ack <= 1'b1; rdata <= via_rdata;   end
            else if (mesh_ack)  begin ack <= 1'b1; rdata <= mesh_rdata;  end
            else if (nvram_ack) begin ack <= 1'b1; rdata <= nvram_rdata; end
        end
    end
end

/* Export ESCC TX to top-level ports */
assign escc_tx_char  = escc_tx_char_w;
assign escc_tx_valid = escc_tx_valid_w;

endmodule

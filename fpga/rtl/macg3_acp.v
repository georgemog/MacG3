/*
 * macg3_acp.v -- F2H AXI3 master (32-bit) into the A9 ACP
 *
 * Two clients, single beats, one transaction outstanding:
 *   1. IRQ mirror (priority): writes irq ? 1 : 0 (LE word) to IRQ_ADDR
 *      whenever irq changes and every REFRESH clocks while enabled.
 *   2. DBDMA memory master of macg3_top: word accesses in PPC
 *      significance (dma_be[3] / dma_wdata[31:24] = byte at dma_addr+0).
 *      Guest RAM is big-endian in DDR, so that byte goes to lane 0.
 *   3. Block engine of macg3_blk (docs/disk_ddr.md phase 2): 8-beat INCR
 *      bursts (32 B, bx_addr 32 B aligned host PA, no translation) to and
 *      from the disk DDR buffer. bx_req is held until the one-clock
 *      bx_done. Write bursts pull beats with bx_wvalid / bx_wtake (taken on
 *      the clock bx_wtake is high); read bursts push beats on bx_rbeat
 *      (bx_rdata = rdata), throttled by bx_rready. Alternates with DBDMA
 *      (one DBDMA access, one burst) when both wait; the IRQ mirror goes
 *      first. Engine bursts are NON-cacheable, non-bufferable (AxCACHE
 *      0000): the helper writes the buffer through an uncached /dev/mem
 *      mapping, which bypasses the PL310, so a cacheable (allocating) ACP
 *      read leaves stale lines in L2 that later reads hit (seen on the
 *      board, 2026-12-02: scattered 32-byte-granular differences). Not
 *      gated by dma_en (the block
 *      server has its own enable, DDRBASE).
 *
 * Address translation of the DBDMA port (guest PA -> host PA):
 *   PA <  ram_size                      -> ram_base + PA
 *   PA >= 2^32 - rom_size (ROM window)  -> rom_base + PA - (2^32 - rom_size),
 *                                          reads only (writes dropped,
 *                                          counted on romwr_stb, not as an
 *                                          error: the POST chime runs a DBDMA
 *                                          command list held in ROM and the
 *                                          engine writes the status words
 *                                          back, which real hardware ignores)
 *   anything else                       -> reads 0xFFFFFFFF, writes dropped
 * Host PA goes out as 0x80000000 | PA (the L3 ACP window, ID-mapper page
 * 0). AxCACHE = 1111 and AxUSER = 00001 make it a coherent, shareable,
 * write-back access, snooped by the SCU against both A9 L1s.
 *
 * Nothing is issued while dma_en / irq_en are 0 (reset state): the core
 * does not touch the carve-out unless the g3cpu firmware asked for it.
 */
module macg3_acp #(
    parameter integer REFRESH = 66667     /* ~1 ms at 66.67 MHz */
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        dma_en,
    input  wire        irq_en,
    input  wire [31:0] ram_base,
    input  wire [31:0] ram_size,
    input  wire [31:0] rom_base,
    input  wire [31:0] rom_size,
    input  wire [31:0] irq_addr,

    input  wire        irq,

    /* macg3_top DBDMA master */
    input  wire [31:0] dma_addr,
    input  wire        dma_req,
    input  wire        dma_we,
    input  wire [31:0] dma_wdata,
    input  wire [3:0]  dma_be,
    output reg  [31:0] dma_rdata,
    output reg         dma_ack,

    /* macg3_blk block engine (bursts) */
    input  wire        bx_req,
    input  wire        bx_we,
    input  wire [31:0] bx_addr,
    input  wire [31:0] bx_wdata,
    input  wire        bx_wvalid,
    output wire        bx_wtake,
    output wire [31:0] bx_rdata,
    output wire        bx_rbeat,
    input  wire        bx_rready,
    output reg         bx_done,
    output reg         bx_err,

    /* AXI3 master (to cyclonev_hps_interface_fpga2hps, 32-bit) */
    output wire [7:0]  awid,
    output reg  [31:0] awaddr,
    output wire [3:0]  awlen,
    output wire [2:0]  awsize,
    output wire [1:0]  awburst,
    output wire [1:0]  awlock,
    output wire [3:0]  awcache,
    output wire [2:0]  awprot,
    output reg         awvalid,
    input  wire        awready,
    output wire [4:0]  awuser,
    output wire [7:0]  wid,
    output reg  [31:0] wdata,
    output reg  [3:0]  wstrb,
    output reg         wlast,
    output reg         wvalid,
    input  wire        wready,
    input  wire [7:0]  bid,
    input  wire [1:0]  bresp,
    input  wire        bvalid,
    output wire        bready,
    output wire [7:0]  arid,
    output reg  [31:0] araddr,
    output wire [3:0]  arlen,
    output wire [2:0]  arsize,
    output wire [1:0]  arburst,
    output wire [1:0]  arlock,
    output wire [3:0]  arcache,
    output wire [2:0]  arprot,
    output reg         arvalid,
    input  wire        arready,
    output wire [4:0]  aruser,
    input  wire [7:0]  rid,
    input  wire [31:0] rdata,
    input  wire [1:0]  rresp,
    input  wire        rlast,
    input  wire        rvalid,
    output wire        rready,

    output reg         dma_stb,     /* DBDMA access done */
    output reg         err_stb,     /* outside RAM/ROM or AXI error response */
    output reg         romwr_stb,   /* write into the ROM window, dropped */
    output reg         irqwr_stb    /* IRQ mirror write done */
);

localparam [2:0] S_IDLE = 3'd0, S_W = 3'd1, S_B = 3'd2, S_R = 3'd3, S_ACK = 3'd4,
                 S_BW = 3'd5, S_BR = 3'd6;
reg [2:0] st;
reg cur_bx;            /* current transaction is a block-engine burst */
reg [3:0] bx_n;        /* beats loaded into wdata in this write burst */
reg       bx_e;        /* error response in this burst */
reg       last_bx;     /* the last DBDMA/engine grant went to the engine */

assign awid    = 8'h00;
assign awlen   = cur_bx ? 4'd7 : 4'd0;
assign awsize  = 3'd2;
assign awburst = 2'b01;
assign awlock  = 2'b00;
assign awcache = cur_bx ? 4'b0000 : 4'b1111;   /* engine: see header */
assign awprot  = 3'b000;
assign awuser  = 5'b00001;
assign wid     = 8'h00;
assign bready  = 1'b1;
assign arid    = 8'h00;
assign arlen   = cur_bx ? 4'd7 : 4'd0;
assign arsize  = 3'd2;
assign arburst = 2'b01;
assign arlock  = 2'b00;
assign arcache = cur_bx ? 4'b0000 : 4'b1111;
assign arprot  = 3'b000;
assign aruser  = 5'b00001;
assign rready  = (st == S_BR) ? bx_rready : 1'b1;

/* block engine beats */
wire bx_load = (st == S_BW) && bx_wvalid && !bx_n[3] && (!wvalid || wready);
assign bx_wtake = bx_load;
assign bx_rdata = rdata;
assign bx_rbeat = (st == S_BR) && rvalid && bx_rready;

/* DBDMA address decode */
wire [31:0] pa       = {dma_addr[31:2], 2'b00};
wire [31:0] rom_pa0  = 32'h0 - rom_size;
wire        in_ram   = pa < ram_size;
wire        in_rom   = (rom_size != 32'h0) && (pa >= rom_pa0);
wire [31:0] host_pa  = in_ram ? ram_base + pa : rom_base + (pa - rom_pa0);
wire [31:0] swap_w   = {dma_wdata[7:0], dma_wdata[15:8], dma_wdata[23:16], dma_wdata[31:24]};
wire [3:0]  swap_be  = {dma_be[0], dma_be[1], dma_be[2], dma_be[3]};

/* IRQ mirror request */
reg        irq_sent;
reg        irq_dirty;
reg [16:0] refresh_cnt;

reg       cur_irq;     /* current transaction is the IRQ mirror */
reg       aw_done, w_done;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        st          <= S_IDLE;
        awaddr      <= 32'h0;
        awvalid     <= 1'b0;
        wdata       <= 32'h0;
        wstrb       <= 4'h0;
        wvalid      <= 1'b0;
        wlast       <= 1'b1;
        cur_bx      <= 1'b0;
        bx_n        <= 4'd0;
        bx_e        <= 1'b0;
        last_bx     <= 1'b0;
        bx_done     <= 1'b0;
        bx_err      <= 1'b0;
        araddr      <= 32'h0;
        arvalid     <= 1'b0;
        dma_rdata   <= 32'h0;
        dma_ack     <= 1'b0;
        cur_irq     <= 1'b0;
        aw_done     <= 1'b0;
        w_done      <= 1'b0;
        irq_sent    <= 1'b0;
        irq_dirty   <= 1'b1;
        refresh_cnt <= 17'd0;
        dma_stb     <= 1'b0;
        err_stb     <= 1'b0;
        romwr_stb   <= 1'b0;
        irqwr_stb   <= 1'b0;
    end else begin
        dma_ack   <= 1'b0;
        dma_stb   <= 1'b0;
        err_stb   <= 1'b0;
        romwr_stb <= 1'b0;
        irqwr_stb <= 1'b0;
        bx_done   <= 1'b0;
        bx_err    <= 1'b0;

        if (irq != irq_sent) irq_dirty <= 1'b1;
        if (!irq_en) begin
            irq_dirty   <= 1'b1;        /* first write as soon as enabled */
            refresh_cnt <= 17'd0;
        end else if (refresh_cnt == REFRESH[16:0]) begin
            irq_dirty   <= 1'b1;
            refresh_cnt <= 17'd0;
        end else
            refresh_cnt <= refresh_cnt + 17'd1;

        case (st)
        S_IDLE: begin
            if (irq_en && irq_dirty) begin
                cur_irq   <= 1'b1;
                cur_bx    <= 1'b0;
                wlast     <= 1'b1;
                irq_sent  <= irq;
                irq_dirty <= 1'b0;
                awaddr    <= 32'h80000000 | {2'b00, irq_addr[29:2], 2'b00};
                awvalid   <= 1'b1;
                wdata     <= {31'h0, irq};
                wstrb     <= 4'hF;
                wvalid    <= 1'b1;
                aw_done   <= 1'b0;
                w_done    <= 1'b0;
                st        <= S_W;
            end else if (dma_req && !dma_ack && !(bx_req && !bx_done && !last_bx)) begin
                cur_irq <= 1'b0;
                cur_bx  <= 1'b0;
                last_bx <= 1'b0;
                wlast   <= 1'b1;
                if (!dma_en || !(in_ram || in_rom) || (dma_we && !in_ram)) begin
                    /* outside the windows (or DMA off): complete locally */
                    dma_rdata <= 32'hFFFFFFFF;
                    dma_ack   <= 1'b1;
                    dma_stb   <= 1'b1;
                    if (dma_en && in_rom && dma_we) romwr_stb <= 1'b1;
                    else                            err_stb   <= 1'b1;
                    st        <= S_ACK;
                end else if (dma_we) begin
                    awaddr  <= 32'h80000000 | {2'b00, host_pa[29:2], 2'b00};
                    awvalid <= 1'b1;
                    wdata   <= swap_w;
                    wstrb   <= swap_be;
                    wvalid  <= 1'b1;
                    aw_done <= 1'b0;
                    w_done  <= 1'b0;
                    st      <= S_W;
                end else begin
                    araddr  <= 32'h80000000 | {2'b00, host_pa[29:2], 2'b00};
                    arvalid <= 1'b1;
                    st      <= S_R;
                end
            end else if (bx_req && !bx_done) begin
                cur_irq <= 1'b0;
                cur_bx  <= 1'b1;
                last_bx <= 1'b1;
                bx_e    <= 1'b0;
                if (bx_we) begin
                    awaddr  <= 32'h80000000 | {2'b00, bx_addr[29:5], 5'b00000};
                    awvalid <= 1'b1;
                    wstrb   <= 4'hF;
                    bx_n    <= 4'd0;
                    st      <= S_BW;
                end else begin
                    araddr  <= 32'h80000000 | {2'b00, bx_addr[29:5], 5'b00000};
                    arvalid <= 1'b1;
                    st      <= S_BR;
                end
            end
        end

        /* block engine write burst: AW, 8 W beats pulled from the engine, then S_B */
        S_BW: begin
            if (awvalid && awready) awvalid <= 1'b0;
            if (bx_load) begin
                wdata  <= bx_wdata;
                wvalid <= 1'b1;
                wlast  <= (bx_n == 4'd7);
                bx_n   <= bx_n + 4'd1;
            end else if (wvalid && wready) begin
                wvalid <= 1'b0;
                if (wlast) st <= S_B;
            end
        end

        /* block engine read burst: AR, 8 R beats pushed to the engine */
        S_BR: begin
            if (arvalid && arready) arvalid <= 1'b0;
            if (rvalid && bx_rready) begin
                if (rresp != 2'b00) bx_e <= 1'b1;
                if (rlast) begin
                    bx_done <= 1'b1;
                    bx_err  <= bx_e || (rresp != 2'b00);
                    st      <= S_ACK;
                end
            end
        end

        S_W: begin
            if (awvalid && awready) begin awvalid <= 1'b0; aw_done <= 1'b1; end
            if (wvalid && wready)   begin wvalid  <= 1'b0; w_done  <= 1'b1; end
            if ((aw_done || (awvalid && awready)) && (w_done || (wvalid && wready)))
                st <= S_B;
        end

        S_B: begin
          if (awvalid && awready) awvalid <= 1'b0;
          if (bvalid) begin
            if (cur_bx) begin
                bx_done <= 1'b1;
                bx_err  <= (bresp != 2'b00);
                st      <= S_ACK;
            end else if (cur_irq) begin
                err_stb   <= (bresp != 2'b00);
                irqwr_stb <= 1'b1;
                st        <= S_IDLE;
            end else begin
                err_stb <= (bresp != 2'b00);
                dma_ack <= 1'b1;
                dma_stb <= 1'b1;
                st      <= S_ACK;
            end
          end
        end

        S_R: begin
            if (arvalid && arready) arvalid <= 1'b0;
            if (rvalid) begin
                dma_rdata <= {rdata[7:0], rdata[15:8], rdata[23:16], rdata[31:24]};
                err_stb   <= (rresp != 2'b00);
                dma_ack   <= 1'b1;
                dma_stb   <= 1'b1;
                st        <= S_ACK;
            end
        end

        /* one clock for the master to drop dma_req / bx_req after the ack */
        S_ACK: st <= S_IDLE;

        default: st <= S_IDLE;
        endcase
    end
end

endmodule

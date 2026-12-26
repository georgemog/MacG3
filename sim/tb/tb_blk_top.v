/*
 * tb_blk_top.v -- bench top for the block-device hosts: macg3_seam +
 * macg3_blk (LW server) + macg3_hpsdisk (hps_io adapter) (fpga/rtl) with
 * three stand-in units that behave like the
 * block-device port of rtl/ata.v / rtl/scsi_disk.v (buffer 4096 x 16, port
 * B read with one clock of latency, blk_req held until a one-clock blk_ack).
 * Driven by sim/tb/tb_blk.cpp (make -C sim tb_blk).
 * DDR data path (docs/disk_ddr.md phase 2): macg3_blk's block engine goes
 * through macg3_acp (with a bench-driven DBDMA client beside it) into
 * tb_acp_mem, a 128 KB AXI3 stand-in for the ACP at host PA 0x3A000000.
 */
module tb_blk_top (
    input  wire        clk,
    input  wire        rst_n,

    /* LW AXI3 slave (seam) */
    input  wire [11:0] awid,
    input  wire [20:0] awaddr,
    input  wire [3:0]  awlen,
    input  wire        awvalid,
    output wire        awready,
    input  wire [31:0] wdata,
    input  wire [3:0]  wstrb,
    input  wire        wlast,
    input  wire        wvalid,
    output wire        wready,
    output wire [11:0] bid,
    output wire [1:0]  bresp,
    output wire        bvalid,
    input  wire        bready,
    input  wire [11:0] arid,
    input  wire [20:0] araddr,
    input  wire [3:0]  arlen,
    input  wire        arvalid,
    output wire        arready,
    output wire [11:0] rid,
    output wire [31:0] rdata,
    output wire [1:0]  rresp,
    output wire        rlast,
    output wire        rvalid,
    input  wire        rready,

    /* H2F access strobe + guest PA into the seam counters (ATA_CNT) */
    input  wire        m_stb,
    input  wire [31:0] m_pa,

    /* Cuda power request into the seam (POWER, STATUS bits 3/4) */
    input  wire        p_off,
    input  wire        p_restart,

    /* stand-in units: start a request */
    input  wire [2:0]  t_go,
    input  wire        t_wr,
    input  wire [31:0] t_lba,
    input  wire [4:0]  t_cnt,
    output reg  [2:0]  t_req,
    output reg  [31:0] t_acks0,
    output reg  [31:0] t_acks1,
    output reg  [31:0] t_acks2,
    output wire [2:0]  t_present,
    output reg  [7:0]  t_cd_rise,       /* unit 2 present rising edges (media changes the drive sees) */
    output wire        t_wp,
    output wire [31:0] t_size0,
    output wire [31:0] t_size1,
    output wire [31:0] t_size2,

    /* bench access to the unit buffers (port A) */
    input  wire [1:0]  pa_unit,
    input  wire [11:0] pa_addr,
    input  wire        pa_we,
    input  wire [15:0] pa_wdata,
    output wire [15:0] pa_rdata,

    /* hps_io side (unit order) */
    input  wire [2:0]  img_mounted,
    input  wire        img_readonly,
    input  wire [63:0] img_size,
    output wire [95:0] sd_lba,
    output wire [17:0] sd_blk_cnt,
    output wire [2:0]  sd_rd,
    output wire [2:0]  sd_wr,
    input  wire [2:0]  sd_ack,
    input  wire [12:0] sd_buff_addr,
    input  wire [15:0] sd_buff_dout,
    input  wire        sd_buff_wr,
    output wire [47:0] sd_buff_din,

    /* ACP side: memory (word index from PA 0x3A000000), jitter, error injection */
    input  wire        x_jitter,
    input  wire        x_err,
    input  wire [14:0] x_addr,
    input  wire        x_we,
    input  wire [31:0] x_wdata,
    output wire [31:0] x_rdata,
    output wire [15:0] x_perr,
    output wire [15:0] x_wbursts,
    output wire [15:0] x_rbursts,
    output wire [15:0] x_wbeats,
    output wire [15:0] x_rbeats,
    /* DBDMA client of macg3_acp (guest PA; RAM at host 0x3A010000, 64 KB) */
    input  wire        d_req,
    input  wire        d_we,
    input  wire [31:0] d_addr,
    input  wire [31:0] d_wdata,
    output wire [31:0] d_rdata,
    output wire        d_ack,

    output wire [7:0]  adb_kbd_code,
    output wire        adb_kbd_stb,
    output wire [7:0]  adb_mouse_dx,
    output wire [7:0]  adb_mouse_dy,
    output wire        adb_mouse_btn,
    output wire        adb_mouse_stb
);

wire        bk_req, bk_we, bk_ack;
wire [15:0] bk_addr;
wire [31:0] bk_wdata, bk_rdata;

/* stand-in for the cuda_via backdoor: 260 bytes, write on the clock, read combinational */
wire [8:0] bd_addr;
wire       bd_we;
wire [7:0] bd_wdata;
reg  [7:0] bd_mem [0:511];
wire [7:0] bd_rdata = bd_mem[bd_addr];
always @(posedge clk) if (bd_we) bd_mem[bd_addr] <= bd_wdata;

macg3_seam u_seam (
    .clk(clk), .rst_n(rst_n),
    .awid(awid), .awaddr(awaddr), .awlen(awlen), .awvalid(awvalid), .awready(awready),
    .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready),
    .bid(bid), .bresp(bresp), .bvalid(bvalid), .bready(bready),
    .arid(arid), .araddr(araddr), .arlen(arlen), .arvalid(arvalid), .arready(arready),
    .rid(rid), .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid), .rready(rready),
    .chip_reset(), .dma_en(), .irq_en(),
    .ram_base(), .ram_size(), .rom_base(), .rom_size(), .irq_addr(),
    .irq(1'b0), .escc_rx_ready(1'b0), .uart_tx_empty(1'b1),
    .pwr_off(p_off), .pwr_restart(p_restart),
    .bd_addr(bd_addr), .bd_we(bd_we), .bd_wdata(bd_wdata), .bd_rdata(bd_rdata),
    .mmio_stb(m_stb), .mmio_tmo_stb(1'b0), .mmio_pa(m_pa),
    .dma_stb(1'b0), .dma_err_stb(1'b0), .audio_stb(1'b0), .irqwr_stb(1'b0),
    .dma_err_pa(32'h0), .dma_err_we(1'b0), .dma_err_be(4'h0), .dma_romwr_stb(1'b0),
    .uart_rx_stb(1'b0), .uart_ovr_stb(1'b0), .escc_take_stb(1'b0),
    .con_char(8'h0), .con_stb(1'b0),
    .rx_char(), .rx_stb(),
    .adb_kbd_code(adb_kbd_code), .adb_kbd_stb(adb_kbd_stb),
    .adb_mouse_dx(adb_mouse_dx), .adb_mouse_dy(adb_mouse_dy), .adb_mouse_btn(adb_mouse_btn),
    .adb_mouse_stb(adb_mouse_stb),
    .bk_req(bk_req), .bk_sel(), .bk_we(bk_we), .bk_addr(bk_addr), .bk_wdata(bk_wdata),
    .bk_ack(bk_ack), .bk_rdata(bk_rdata),
    .fd_eject(), .fd_insert(), .fd_speed(), .fd_dbg(32'h0), .fd_dbg_cnt(32'h0),
    .fd_trc_arm(), .fd_trc_pop(), .fd_trc_q(32'h0), .fd_trc_n(14'h0),
    .osd_status(32'h000000A5),
    .cfg()
);

wire [2:0]  ack, bwe, lw_present, lw_blip, lw_req, lw_ack, lw_bwe;
wire        lw_wp;
wire [31:0] lw_size0, lw_size1, lw_size2;
wire [11:0] lw_baddr;
wire [15:0] lw_bwdata;
wire [35:0] baddr;
wire [47:0] bwdata;
wire [95:0] dsize;
wire [2:0]  hps_busy;
reg  [15:0] rd0, rd1, rd2;
reg  [2:0]  wrq;
reg  [31:0] lba [0:2];
reg  [4:0]  cnt [0:2];

macg3_blk u_blk (
    .clk(clk), .rst_n(rst_n),
    .bk_req(bk_req), .bk_we(bk_we), .bk_addr(bk_addr), .bk_wdata(bk_wdata),
    .bk_ack(bk_ack), .bk_rdata(bk_rdata),
    .present(lw_present), .blip(lw_blip), .wp(lw_wp), .size0(lw_size0), .size1(lw_size1), .size2(lw_size2),
    .req(lw_req), .wr(wrq), .lba0(lba[0]), .lba1(lba[1]), .lba2(lba[2]),
    .cnt0(cnt[0]), .cnt1(cnt[1]), .cnt2(cnt[2]), .ack(lw_ack),
    .buf_addr(lw_baddr), .buf_wdata(lw_bwdata), .buf_we(lw_bwe),
    .rdata0(rd0), .rdata1(rd1), .rdata2(rd2),
    .dev_present(t_present), .dev_size(dsize), .dev_req(t_req), .dev_ack(ack), .hps_busy(hps_busy),
    .bx_req(bx_req), .bx_we(bx_we), .bx_addr(bx_addr), .bx_wdata(bx_wdata), .bx_wvalid(bx_wvalid),
    .bx_wtake(bx_wtake), .bx_rdata(bx_rdata), .bx_rbeat(bx_rbeat), .bx_rready(bx_rready),
    .bx_done(bx_done), .bx_err(bx_err)
);

wire        bx_req, bx_we, bx_wvalid, bx_wtake, bx_rbeat, bx_rready, bx_done, bx_err;
wire [31:0] bx_addr, bx_wdata, bx_rdata;
wire [31:0] f_awaddr, f_araddr, f_wdata, f_rdata;
wire [3:0]  f_awlen, f_arlen, f_wstrb, f_awcache, f_arcache;
wire [1:0]  f_bresp, f_rresp;
wire        f_awvalid, f_awready, f_wlast, f_wvalid, f_wready, f_bvalid, f_bready;
wire        f_arvalid, f_arready, f_rlast, f_rvalid, f_rready;

macg3_acp u_acp (
    .clk(clk), .rst_n(rst_n),
    .dma_en(1'b1), .irq_en(1'b0),
    .ram_base(32'h3A010000), .ram_size(32'h00010000), .rom_base(32'h0), .rom_size(32'h0),
    .irq_addr(32'h0), .irq(1'b0),
    .dma_addr(d_addr), .dma_req(d_req), .dma_we(d_we), .dma_wdata(d_wdata), .dma_be(4'hF),
    .dma_rdata(d_rdata), .dma_ack(d_ack),
    .bx_req(bx_req), .bx_we(bx_we), .bx_addr(bx_addr), .bx_wdata(bx_wdata), .bx_wvalid(bx_wvalid),
    .bx_wtake(bx_wtake), .bx_rdata(bx_rdata), .bx_rbeat(bx_rbeat), .bx_rready(bx_rready),
    .bx_done(bx_done), .bx_err(bx_err),
    .awid(), .awaddr(f_awaddr), .awlen(f_awlen), .awsize(), .awburst(), .awlock(), .awcache(f_awcache), .awprot(),
    .awvalid(f_awvalid), .awready(f_awready), .awuser(),
    .wid(), .wdata(f_wdata), .wstrb(f_wstrb), .wlast(f_wlast), .wvalid(f_wvalid), .wready(f_wready),
    .bid(8'h0), .bresp(f_bresp), .bvalid(f_bvalid), .bready(f_bready),
    .arid(), .araddr(f_araddr), .arlen(f_arlen), .arsize(), .arburst(), .arlock(), .arcache(f_arcache), .arprot(),
    .arvalid(f_arvalid), .arready(f_arready), .aruser(),
    .rid(8'h0), .rdata(f_rdata), .rresp(f_rresp), .rlast(f_rlast), .rvalid(f_rvalid), .rready(f_rready),
    .dma_stb(), .err_stb(), .romwr_stb(), .irqwr_stb()
);

tb_acp_mem #(.BASE(32'h3A000000)) u_mem (
    .clk(clk), .rst_n(rst_n), .jitter(x_jitter), .err_inj(x_err),
    .awaddr(f_awaddr), .awlen(f_awlen), .awcache(f_awcache), .awvalid(f_awvalid), .awready(f_awready),
    .wdata(f_wdata), .wstrb(f_wstrb), .wlast(f_wlast), .wvalid(f_wvalid), .wready(f_wready),
    .bresp(f_bresp), .bvalid(f_bvalid), .bready(f_bready),
    .araddr(f_araddr), .arlen(f_arlen), .arcache(f_arcache), .arvalid(f_arvalid), .arready(f_arready),
    .rdata(f_rdata), .rresp(f_rresp), .rlast(f_rlast), .rvalid(f_rvalid), .rready(f_rready),
    .m_addr(x_addr), .m_we(x_we), .m_wdata(x_wdata), .m_rdata(x_rdata),
    .perr(x_perr), .n_wbursts(x_wbursts), .n_rbursts(x_rbursts), .n_wbeats(x_wbeats), .n_rbeats(x_rbeats)
);

reg cd_pq;
always @(posedge clk or negedge rst_n)
    if (!rst_n) begin cd_pq <= 1'b0; t_cd_rise <= 8'h0; end
    else begin cd_pq <= t_present[2]; if (t_present[2] && !cd_pq) t_cd_rise <= t_cd_rise + 8'h1; end

macg3_hpsdisk u_hd (
    .clk(clk), .rst_n(rst_n),
    .dev_req(t_req), .dev_wr(wrq), .dev_lba({lba[2], lba[1], lba[0]}), .dev_cnt({cnt[2], cnt[1], cnt[0]}),
    .dev_rdata({rd2, rd1, rd0}),
    .dev_present(t_present), .dev_wp(t_wp), .dev_size(dsize), .dev_ack(ack),
    .dev_buf_addr(baddr), .dev_buf_wdata(bwdata), .dev_buf_we(bwe),
    .lw_present(lw_present), .lw_blip(lw_blip), .lw_wp(lw_wp), .lw_size({lw_size2, lw_size1, lw_size0}), .lw_req(lw_req),
    .lw_ack(lw_ack), .lw_buf_addr(lw_baddr), .lw_buf_wdata(lw_bwdata), .lw_buf_we(lw_bwe),
    .img_mounted(img_mounted), .img_readonly(img_readonly), .img_size(img_size),
    .sd_lba(sd_lba), .sd_blk_cnt(sd_blk_cnt), .sd_rd(sd_rd), .sd_wr(sd_wr), .sd_ack(sd_ack),
    .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
    .sd_buff_din(sd_buff_din), .hps_busy(hps_busy)
);
assign t_size0 = dsize[31:0];
assign t_size1 = dsize[63:32];
assign t_size2 = dsize[95:64];

reg [15:0] b0 [0:4095];
reg [15:0] b1 [0:4095];
reg [15:0] b2 [0:4095];

always @(posedge clk) begin
    rd0 <= b0[baddr[11:0]]; rd1 <= b1[baddr[23:12]]; rd2 <= b2[baddr[35:24]];
    if (bwe[0]) b0[baddr[11:0]]  <= bwdata[15:0];
    if (bwe[1]) b1[baddr[23:12]] <= bwdata[31:16];
    if (bwe[2]) b2[baddr[35:24]] <= bwdata[47:32];
    if (pa_we && pa_unit == 2'd0) b0[pa_addr] <= pa_wdata;
    if (pa_we && pa_unit == 2'd1) b1[pa_addr] <= pa_wdata;
    if (pa_we && pa_unit == 2'd2) b2[pa_addr] <= pa_wdata;
end
assign pa_rdata = pa_unit == 2'd0 ? b0[pa_addr] : pa_unit == 2'd1 ? b1[pa_addr] : b2[pa_addr];

integer u;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        t_req <= 3'b000; wrq <= 3'b000;
        t_acks0 <= 0; t_acks1 <= 0; t_acks2 <= 0;
        for (u = 0; u < 3; u = u + 1) begin lba[u] <= 32'h0; cnt[u] <= 5'h0; end
    end else begin
        if (ack[0]) t_acks0 <= t_acks0 + 1;
        if (ack[1]) t_acks1 <= t_acks1 + 1;
        if (ack[2]) t_acks2 <= t_acks2 + 1;
        for (u = 0; u < 3; u = u + 1) begin
            if (ack[u]) t_req[u] <= 1'b0;
            else if (t_go[u]) begin
                t_req[u] <= 1'b1; wrq[u] <= t_wr; lba[u] <= t_lba; cnt[u] <= t_cnt;
            end
        end
    end
end

endmodule

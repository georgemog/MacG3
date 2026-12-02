/*
 * tb_pcix.v -- macg3_top's PCI memory path when the CPU-side master gives
 * up on an access (make -C sim tb_pcix).
 *
 * On the board the H2F bridge (fpga/rtl/macg3_h2f.v) drops cpu_re/cpu_we
 * after its timeout. The Rage Pro still finishes the access later. Before
 * the 2026-11-24 fix the next CPU access was started at once: it replaced
 * px_addr/px_we under the busy card (and was never sent to it) and was
 * completed by the old access's pci_ack, with the old access's data (the
 * 9.2.2 VBL handler read CRTC_INT_CNTL as 0 and wrote 0 back:
 * docs/phase3.md 7.1).
 *
 * Fake card: answers after `lat` clocks; a read returns 0xA0000000 | addr
 * low bits; logs every request it takes. Checks:
 *   1. normal read and write complete with the card's data;
 *   2. a slow write (card busy 400 clocks) abandoned after 50 clocks, then
 *      a read at another address: the read is not acked before the card has
 *      finished the write, gets its own data (not the write's 0), and the
 *      card sees both requests, the read with the read's address;
 *   3. the same with the read abandoned too (master gives up again): no
 *      stray ack arrives in a following idle period, and a third access
 *      still works.
 */
`timescale 1ns/1ps
module tb_pcix;

reg clk = 0, rst_n = 0;
always #5 clk = ~clk;

reg  [31:0] cpu_addr = 0, cpu_wdata = 0;
reg         cpu_we = 0, cpu_re = 0;
wire [31:0] cpu_rdata;
wire        cpu_ack, cpu_err;

wire        pci_req, pci_cfg, pci_io, pci_we;
wire [31:0] pci_addr, pci_wdata;
wire [1:0]  pci_size;
reg  [31:0] pci_rdata = 0;
reg         pci_ack = 0, pci_devsel = 0;

macg3_top #(.RAGEPRO_PRESENT(1)) dut (
    .clk(clk), .rst_n(rst_n),
    .cpu_addr(cpu_addr), .cpu_wdata(cpu_wdata), .cpu_rdata(cpu_rdata),
    .cpu_we(cpu_we), .cpu_re(cpu_re), .cpu_size(2'd2), .cpu_ack(cpu_ack), .cpu_err(cpu_err),
    .irq_out(), .escc_tx_char(), .escc_tx_valid(), .escc_tx_ready(1'b1),
    .escc_rx_char(8'd0), .escc_rx_valid(1'b0), .escc_rx_ready(),
    .bd_addr(9'd0), .bd_we(1'b0), .bd_wdata(8'd0), .bd_rdata(),
    .adb_kbd_code(8'd0), .adb_kbd_stb(1'b0), .adb_mouse_dx(8'd0), .adb_mouse_dy(8'd0),
    .adb_mouse_btn(1'b0), .adb_mouse_stb(1'b0),
    .dma_addr(), .dma_req(), .dma_we(), .dma_wdata(), .dma_be(), .dma_rdata(32'd0), .dma_ack(1'b0),
    .disk_present(1'b0), .disk_size(32'd0), .disk_req(), .disk_write(), .disk_lba(), .disk_cnt(),
    .disk_ack(1'b0), .disk_buf_addr(12'd0), .disk_buf_wdata(16'd0), .disk_buf_we(1'b0), .disk_buf_rdata(),
    .scsi_present(1'b0), .scsi_size(32'd0), .scsi_wp(1'b0), .scsi_req(), .scsi_write(), .scsi_lba(),
    .scsi_cnt(), .scsi_ack(1'b0), .scsi_buf_addr(12'd0), .scsi_buf_wdata(16'd0), .scsi_buf_we(1'b0),
    .scsi_buf_rdata(),
    .cd_present(1'b0), .cd_size(32'd0), .cd_req(), .cd_write(), .cd_lba(), .cd_cnt(), .cd_ack(1'b0),
    .cd_buf_addr(12'd0), .cd_buf_wdata(16'd0), .cd_buf_we(1'b0), .cd_buf_rdata(),
    .audio_l(), .audio_r(), .audio_stb(), .audio_rate(),
    .pci_req(pci_req), .pci_cfg(pci_cfg), .pci_io(pci_io), .pci_we(pci_we), .pci_addr(pci_addr),
    .pci_wdata(pci_wdata), .pci_size(pci_size), .pci_rdata(pci_rdata), .pci_ack(pci_ack),
    .pci_devsel(pci_devsel), .pci_irq(1'b0),
    .net_rst_n(rst_n), .net_req(1'b0), .net_we(1'b0), .net_addr(16'h0), .net_wdata(32'h0),
    .net_ack(), .net_rdata()
);

/* ---- fake card: takes a request, answers after lat clocks (one-clock pci_ack) ---- */
integer lat = 4;
integer cnt = 0;
reg     busy = 0;
reg     c_we;
reg [31:0] c_addr;
integer nreq = 0;
reg [31:0] req_addr [0:15];
reg        req_we   [0:15];
always @(posedge clk) begin
    pci_ack <= 1'b0;
    if (!busy && pci_req && !pci_ack) begin
        busy <= 1'b1; cnt <= lat; c_we <= pci_we; c_addr <= pci_addr;
        req_addr[nreq] <= pci_addr; req_we[nreq] <= pci_we; nreq <= nreq + 1;
    end else if (busy) begin
        if (cnt == 0) begin
            busy <= 1'b0; pci_ack <= 1'b1; pci_devsel <= 1'b1;
            pci_rdata <= c_we ? 32'd0 : (32'hA0000000 | (c_addr & 32'hFFFF));
        end else cnt <= cnt - 1;
    end
end

integer errors = 0, checks = 0;
task check(input ok, input [8*48-1:0] what);
    begin
        checks = checks + 1;
        if (!ok) begin errors = errors + 1; $display("FAIL: %0s", what); end
    end
endtask

/* one access; give up after `give_up` clocks (0 = never). ack_seen / data out */
reg        ack_seen;
reg [31:0] got;
integer    waited;
task access(input we, input [31:0] a, input [31:0] d, input integer give_up);
    begin
        @(negedge clk);
        cpu_addr = a; cpu_wdata = d; cpu_we = we; cpu_re = !we;
        ack_seen = 0; waited = 0;
        while (!ack_seen && (give_up == 0 || waited < give_up)) begin
            @(posedge clk); #1;
            waited = waited + 1;
            if (cpu_ack) begin ack_seen = 1; got = cpu_rdata; end
        end
        @(negedge clk);
        cpu_we = 0; cpu_re = 0;
        @(negedge clk);                 /* response phase: master idle a clock */
    end
endtask

integer stray;
initial begin
    repeat (4) @(posedge clk);
    rst_n = 1;
    repeat (4) @(posedge clk);

    /* 1. normal */
    lat = 4;
    access(0, 32'h827FFC18, 0, 0);
    check(ack_seen && got == 32'hA000FC18, "normal read");
    access(1, 32'h827FFD80, 32'h12345678, 0);
    check(ack_seen, "normal write acked");

    /* 2. slow write abandoned, then a read */
    nreq = 0;
    lat = 400;
    access(1, 32'h827FFD80, 32'hDEADBEEF, 50);
    check(!ack_seen, "slow write: master gave up (no ack in 50)");
    lat = 4;
    access(0, 32'h827FFC18, 0, 0);
    check(ack_seen, "read after abandoned write completes");
    check(got == 32'hA000FC18, "read gets its own data, not the write's");
    check(waited > 300, "read waits for the card to finish the write");
    check(nreq == 2, "card saw both requests");
    check(req_we[0] == 1 && req_addr[0] == 32'h827FFD80, "card: first = the write");
    check(req_we[1] == 0 && req_addr[1] == 32'h827FFC18, "card: second = the read");

    /* 3. abandoned twice, then idle (no stray ack), then a normal access */
    nreq = 0;
    lat = 300;
    access(1, 32'h827FFD84, 32'h1, 20);
    check(!ack_seen, "second slow write abandoned");
    access(0, 32'h827FFC1C, 0, 20);
    check(!ack_seen, "read abandoned too (card still busy)");
    stray = 0;
    repeat (1000) begin @(posedge clk); #1; if (cpu_ack) stray = stray + 1; end
    check(stray == 0, "no stray cpu_ack while idle");
    lat = 4;
    access(0, 32'h827FFC20, 0, 0);
    check(ack_seen && got == 32'hA000FC20, "access after two abandoned ones");

    $display("tb_pcix: %0d/%0d checks passed", checks - errors, checks);
    if (errors) $fatal(1, "tb_pcix FAILED");
    $finish;
end

initial begin #2000000; $display("tb_pcix: TIMEOUT"); $fatal(1, "timeout"); end

endmodule

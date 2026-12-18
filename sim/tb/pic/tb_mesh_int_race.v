`timescale 1ns/1ps
// mesh int_stat set/ack race ("Interrupt race fixes", docs/net_wget_stress.md).
// A CMD_DONE/EXCEPTION raised by the engine in the same clock as an
// InterruptStatus ack write was lost (the bus clear came last).
// Run: iverilog -g2012 -I rtl -o /tmp/tbmesh sim/tb/pic/tb_mesh_int_race.v rtl/mesh.v rtl/scsi_disk.v && vvp /tmp/tbmesh
module tb;
reg clk = 0, rst_n = 0; always #5 clk = ~clk;
reg [23:0] addr = 0; reg [31:0] wdata = 0; reg we = 0, re = 0; reg disk = 0;
wire [31:0] rdata; wire ack, irq;
integer errs = 0;
mesh #(.SEL_DELAY(16'd40), .SEL_OK(16'd20)) u (.clk(clk), .rst_n(rst_n), .addr(addr), .wdata(wdata), .rdata(rdata),
  .we(we), .re(re), .ack(ack), .irq(irq), .dma_s(), .dma_ready(), .dma_stb(1'b0), .dma_wdata(32'h0), .dma_nbytes(3'h0),
  .dma_rdata(), .disk_present(disk), .disk_size(32'd2048), .disk_wp(1'b0), .blk_req(), .blk_write(), .blk_lba(),
  .blk_cnt(), .blk_ack(1'b0), .blk_buf_addr(12'h0), .blk_buf_wdata(16'h0), .blk_buf_we(1'b0), .blk_buf_rdata(),
  .cd_present(1'b0), .cd_size(32'h0), .cd_req(), .cd_write(), .cd_lba(), .cd_cnt(), .cd_ack(1'b0),
  .cd_buf_addr(12'h0), .cd_buf_wdata(16'h0), .cd_buf_we(1'b0), .cd_buf_rdata());
localparam [23:0] SEQ = 24'h30, MASK = 24'h90, ISTAT = 24'hA0, DST = 24'hC0;
task wr(input [23:0] a, input [7:0] v); begin @(negedge clk); addr = a; wdata = v; we = 1; @(negedge clk); we = 0; end endtask
task ack_when_sel_to(input [7:0] v); begin
  @(negedge clk); while (u.sel_timer != 16'h1) @(negedge clk);
  addr = ISTAT; wdata = v; we = 1; @(negedge clk); we = 0; end endtask
task ack_when_sel_ok(input [7:0] v); begin
  @(negedge clk); while (u.selok_timer != 16'h1) @(negedge clk);
  addr = ISTAT; wdata = v; we = 1; @(negedge clk); we = 0; end endtask
task chk(input [7:0] ist, input [7:0] ex, input ir, input [8*48-1:0] what); begin
  @(negedge clk);
  if (u.int_stat !== ist || u.exc !== ex || irq !== ir) begin errs = errs + 1;
    $display("FAIL %0s: int_stat=%02x exc=%02x irq=%0d want %02x %02x %0d", what, u.int_stat, u.exc, irq, ist, ex, ir); end
  else $display("ok   %0s: int_stat=%02x exc=%02x irq=%0d", what, u.int_stat, u.exc, irq); end endtask
initial begin
  #22 rst_n = 1;
  wr(MASK, 8'h07);
  wr(ISTAT, 8'h07); chk(8'h00, 8'h00, 0, "clean");
  // selection timeout (no disk): EXCEPTION|CMD_DONE, exc SEL_TO
  wr(DST, 8'h00); wr(SEQ, 8'h02); repeat (60) @(negedge clk); chk(8'h03, 8'h01, 1, "select timeout");
  wr(ISTAT, 8'h03); chk(8'h00, 8'h00, 0, "ack");
  // driver acks a stale CMD_DONE (left set) in the clock the timeout fires
  wr(SEQ, 8'h02); ack_when_sel_to(8'h03); chk(8'h03, 8'h01, 1, "timeout + ack same clock");
  wr(ISTAT, 8'h03); chk(8'h00, 8'h00, 0, "ack");
  // successful selection (disk present): CMD_DONE after SEL_OK
  disk = 1; wr(SEQ, 8'h02); ack_when_sel_ok(8'h01); chk(8'h01, 8'h00, 1, "select ok + ack same clock");
  wr(ISTAT, 8'h01); chk(8'h00, 8'h00, 0, "ack");
  if (errs) $display("RESULT: %0d FAILURES", errs); else $display("RESULT: PASS");
  $finish;
end
endmodule

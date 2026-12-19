`timescale 1ns/1ps
// heathrow_pic DMA set/clear race check (docs/net_wget_stress.md).
// A DBDMA interrupt pulse in the same clock as the driver's IntClear of that
// bit used to leave the latched DMA level at 1 with the event cleared, so in
// native mode (OS X) no edge ever followed and the interrupt was dead.
// Run: iverilog -g2012 -o /tmp/tbpic sim/tb/pic/tb_pic_race.v rtl/heathrow_pic.v && vvp /tmp/tbpic
module tb;
reg clk = 0, rst_n = 0; always #5 clk = ~clk;
reg [23:0] addr = 0; reg [31:0] wdata = 0; reg we = 0, re = 0;
reg [1:0] d2 = 0; reg [10:0] d1 = 0;
wire [31:0] rdata; wire ack, irq;
integer errs = 0, i, k, seed = 1;
heathrow_pic u (.clk(clk), .rst_n(rst_n), .addr(addr), .wdata(wdata), .rdata(rdata), .we(we), .re(re), .ack(ack),
  .src1(32'h0), .src2(32'h0), .dma1_set(d1), .dma2_set(d2), .irq_out(irq));
function [31:0] bs(input [31:0] v); bs = {v[7:0], v[15:8], v[23:16], v[31:24]}; endfunction
task wr(input [23:0] a, input [31:0] v); begin @(negedge clk); addr = a; wdata = bs(v); we = 1; @(negedge clk); we = 0; end endtask
task pulse2; begin @(negedge clk); d2 = 2'b10; @(negedge clk); d2 = 0; end endtask
task pulse1; begin @(negedge clk); d1 = 11'h004; @(negedge clk); d1 = 0; end endtask   // IDE 0
task clr_pulse(input [23:0] a, input [31:0] bit_, input g); begin
  @(negedge clk); addr = a; wdata = bs(bit_); we = 1; if (g) d2 = 2'b10; else d1 = 11'h004;
  @(negedge clk); we = 0; d2 = 0; d1 = 0; end endtask
reg macos = 0;
// driver ack of one DMA bit; in Mac OS mode the level drop is itself a
// (falling-edge) event, so the NanoKernel's clear-all follows, as in Mac OS
task dack(input [23:0] a, input [31:0] v); begin
  wr(a, v); if (macos) wr(24'h28, 32'h80000000); end endtask
task chk(input exp, input [8*40-1:0] what); begin
  repeat (2) @(negedge clk);
  if (irq !== exp) begin errs = errs + 1; $display("FAIL %0s: irq=%0d want %0d", what, irq, exp); end
  else $display("ok   %0s: irq=%0d", what, irq); end endtask
task phase(input mode); begin
  macos = mode;
  wr(24'h24, mode ? 32'h80000004 : 32'h00000004);   // IntMode, unmask group 1 bit 2
  wr(24'h14, 32'h2);                                  // unmask group 2 bit 1
  dack(24'h18, 32'h2); dack(24'h28, 32'h4); chk(0, "start clean");
  pulse2; chk(1, "g2 pulse");
  dack(24'h18, 32'h2); chk(0, "g2 clear");
  pulse2; chk(1, "g2 next pulse");
  clr_pulse(24'h18, 32'h2, 1); chk(1, "g2 clear+pulse same clock");
  dack(24'h18, 32'h2); chk(0, "g2 clear after race");
  pulse2; chk(1, "g2 pulse after race");
  dack(24'h18, 32'h2); chk(0, "g2 clear");
  pulse1; chk(1, "g1 pulse");
  dack(24'h28, 32'h4); chk(0, "g1 clear");
  pulse1; chk(1, "g1 next pulse");
  clr_pulse(24'h28, 32'h4, 0); chk(1, "g1 clear+pulse same clock");
  dack(24'h28, 32'h4); chk(0, "g1 clear after race");
  pulse1; chk(1, "g1 pulse after race");
  dack(24'h28, 32'h4); chk(0, "g1 clear");
end endtask
// Random: pulses and clears at random offsets; after each clear+settle,
// a pulse that was not strictly followed by a clear must still be requesting.
task fuzz(input mode); reg pend; begin
  wr(24'h24, mode ? 32'h80000000 : 32'h0); wr(24'h14, 32'h2); wr(24'h18, 32'h2);
  pend = 0;
  for (i = 0; i < 20000; i = i + 1) begin
    @(negedge clk);
    k = $random(seed) & 7;
    we = (k == 0 || k == 1); addr = 24'h18; wdata = bs(32'h2);
    d2 = ((k == 1 || k == 2) ? 2'b10 : 2'b00);
    if (d2[1]) pend = 1; else if (we) pend = 0;
    @(negedge clk); we = 0; d2 = 0;
    if (pend && !irq) begin errs = errs + 1; if (errs < 10) $display("FAIL fuzz mode %0d iter %0d: pulse pending, irq=0", mode, i); end
  end
  $display("fuzz mode %0d done", mode);
end endtask
initial begin
  #22 rst_n = 1;
  $display("-- native mode (OS X)"); phase(0);
  $display("-- Mac OS mode"); phase(1);
  fuzz(0); fuzz(1);
  if (errs) $display("RESULT: %0d FAILURES", errs); else $display("RESULT: PASS");
  $finish;
end
endmodule

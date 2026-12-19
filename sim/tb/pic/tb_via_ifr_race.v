`timescale 1ns/1ps
// cuda_via IFR set/ack race (docs/net_wget_stress.md, "Interrupt race fixes").
// A T1/T2/SR flag raised in the same clock as an ack (IFR write, T1CL/T2CL
// read, SR access) was lost: the bus clear came last in the always block.
// Timer re-arm writes (T1CH) still clear unconditionally (stale expiry).
// Run: iverilog -g2012 -I rtl -o /tmp/tbvia sim/tb/pic/tb_via_ifr_race.v rtl/cuda_via.v && vvp /tmp/tbvia
module tb;
reg clk = 0, rst_n = 0; always #5 clk = ~clk;
reg [23:0] addr = 0; reg [31:0] wdata = 0; reg we = 0, re = 0;
wire [31:0] rdata; wire ack, irq;
integer errs = 0;
cuda_via #(.VIA_DIV(4)) u (.clk(clk), .rst_n(rst_n), .ram_size(32'h0), .addr(addr), .wdata(wdata), .rdata(rdata),
  .we(we), .re(re), .ack(ack), .irq_via(irq), .bd_addr(9'h0), .bd_we(1'b0), .bd_wdata(8'h0), .bd_rdata(),
  .adb_kbd_code(8'h0), .adb_kbd_stb(1'b0), .adb_mouse_dx(8'h0), .adb_mouse_dy(8'h0), .adb_mouse_btn(1'b0),
  .adb_mouse_stb(1'b0), .pwr_off(), .pwr_restart());
localparam [23:0] T1CL = 24'h4 << 9, T1CH = 24'h5 << 9, T2CL = 24'h8 << 9, T2CH = 24'h9 << 9,
                  SR = 24'hA << 9, IFR = 24'hD << 9, IER = 24'hE << 9;
task wr(input [23:0] a, input [7:0] v); begin @(negedge clk); addr = a; wdata = v; we = 1; @(negedge clk); we = 0; end endtask
task rd(input [23:0] a); begin @(negedge clk); addr = a; re = 1; @(negedge clk); re = 0; end endtask
// bus access driven in exactly the clock whose edge raises the flag
task at_t1(input [23:0] a, input w, input [7:0] v); begin
  @(negedge clk); while (!(u.via_tick && u.t1_cnt == 16'h0 && u.t1_armed)) @(negedge clk);
  addr = a; wdata = v; we = w; re = !w; @(negedge clk); we = 0; re = 0; end endtask
task at_t2(input [23:0] a, input w, input [7:0] v); begin
  @(negedge clk); while (!(u.via_tick && u.t2_cnt == 16'h0 && u.t2_armed)) @(negedge clk);
  addr = a; wdata = v; we = w; re = !w; @(negedge clk); we = 0; re = 0; end endtask
task at_sr(input [23:0] a, input w, input [7:0] v); begin
  @(negedge clk); while (!(u.via_tick && u.sr_timer == 8'd1)) @(negedge clk);
  addr = a; wdata = v; we = w; re = !w; @(negedge clk); we = 0; re = 0; end endtask
task chk(input [6:0] bitm, input exp, input [8*44-1:0] what); begin
  @(negedge clk);
  if (((u.ifr & bitm) != 0) !== exp || irq !== exp) begin errs = errs + 1; $display("FAIL %0s: ifr=%02x irq=%0d want %0d", what, u.ifr, irq, exp); end
  else $display("ok   %0s: ifr=%02x irq=%0d", what, u.ifr, irq); end endtask
initial begin
  #22 rst_n = 1;
  wr(IER, 8'hE4);                                     // enable T1, T2, SR
  // T1
  wr(T1CL, 8'd6); wr(T1CH, 8'd0); repeat (60) @(negedge clk); chk(7'h40, 1, "T1 expiry");
  wr(IFR, 8'h40); chk(7'h40, 0, "IFR write ack");
  wr(T1CH, 8'd0); at_t1(IFR, 1, 8'h40); chk(7'h40, 1, "T1 expiry + IFR write same clock");
  rd(T1CL); chk(7'h40, 0, "T1CL read ack");
  wr(T1CH, 8'd0); at_t1(T1CL, 0, 8'h0); chk(7'h40, 1, "T1 expiry + T1CL read same clock");
  rd(T1CL); chk(7'h40, 0, "T1CL read ack");
  wr(T1CH, 8'd0); at_t1(T1CH, 1, 8'd0); chk(7'h40, 0, "T1 expiry + T1CH re-arm (re-arm wins)");
  repeat (60) @(negedge clk); chk(7'h40, 1, "re-armed T1 expiry");
  rd(T1CL);
  // T2
  wr(T2CL, 8'd5); wr(T2CH, 8'd0); at_t2(T2CL, 0, 8'h0); chk(7'h20, 1, "T2 expiry + T2CL read same clock");
  rd(T2CL); chk(7'h20, 0, "T2CL read ack");
  wr(T2CH, 8'd0); at_t2(IFR, 1, 8'h20); chk(7'h20, 1, "T2 expiry + IFR write same clock");
  wr(IFR, 8'h20); chk(7'h20, 0, "IFR write ack");
  // SR (Cuda shift timer; forced here)
  @(negedge clk); u.sr_timer = 8'd3; at_sr(SR, 0, 8'h0); chk(7'h04, 1, "SR flag + SR read same clock");
  rd(SR); chk(7'h04, 0, "SR read ack");
  @(negedge clk); u.sr_timer = 8'd3; at_sr(IFR, 1, 8'h04); chk(7'h04, 1, "SR flag + IFR write same clock");
  wr(IFR, 8'h04); chk(7'h04, 0, "IFR write ack");
  if (errs) $display("RESULT: %0d FAILURES", errs); else $display("RESULT: PASS");
  $finish;
end
endmodule

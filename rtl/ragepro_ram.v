/*
 * ragepro_ram.v -- RAM building blocks for the ATI Rage Pro RTL
 *
 *   ragepro_ram_be  simple dual-port RAM, one write port with byte enables,
 *                   one registered read port (M10K / MLAB in Quartus).
 *   ragepro_fifo    first-word-fall-through FIFO on a ragepro_ram_be.
 *
 * Contents start at zero (Quartus: power-up value / initial block; the
 * register file overrides a few words with its own reset values).
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */

module ragepro_ram_be #(
    parameter AW = 9,
    parameter NB = 4                 /* bytes per word */
) (
    input  wire              clk,
    input  wire              we,
    input  wire [AW-1:0]     waddr,
    input  wire [NB*8-1:0]   wdata,
    input  wire [NB-1:0]     wbe,
    input  wire              re,
    input  wire [AW-1:0]     raddr,
    output wire [NB*8-1:0]   rdata
);

/* one plain 8-bit simple dual-port RAM per byte lane (the template Quartus
   infers as M10K; a byte-enable loop over one wide array is not inferred) */
genvar g;
generate
    for (g = 0; g < NB; g = g + 1) begin : lane
        reg [7:0] mem [0:(1<<AW)-1];
        reg [7:0] q;
        integer i;
        initial begin
            for (i = 0; i < (1 << AW); i = i + 1) mem[i] = 8'd0;
            q = 8'd0;
        end
        always @(posedge clk) begin
            if (we && wbe[g]) mem[waddr] <= wdata[g*8 +: 8];
            if (re) q <= mem[raddr];
        end
        assign rdata[g*8 +: 8] = q;
    end
endgenerate

endmodule


/* First-word-fall-through FIFO: dout/empty describe the head entry; pop
   (rd) takes it. Depth 2**AW - 1 usable entries plus the output register. */
module ragepro_fifo #(
    parameter AW = 4,
    parameter W  = 32
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          clr,            /* synchronous flush */
    input  wire          wr,
    input  wire [W-1:0]  din,
    output wire          full,
    output wire [AW:0]   count,          /* entries held, incl. the head */
    input  wire          rd,
    output reg  [W-1:0]  dout,
    output reg           empty
);

reg  [W-1:0] mem [0:(1<<AW)-1];
reg  [AW-1:0] wp, rp;
reg  [AW:0]   n_ram;                     /* entries in RAM, not yet in dout */
reg  [W-1:0]  rd_q;
reg           rd_valid;                  /* rd_q loaded last clock */

integer i;
initial for (i = 0; i < (1 << AW); i = i + 1) mem[i] = {W{1'b0}};

wire take = rd && !empty;
/* fetch the next RAM entry when the head is free (or being taken) and
   no fetch is in flight that would fill it */
wire head_free_next = (empty && !rd_valid) || (take && !rd_valid);
wire fetch = head_free_next && (n_ram != 0);

assign full  = (n_ram >= (1 << AW) - 1);
assign count = n_ram + (empty ? 1'b0 : 1'b1) + (rd_valid ? 1'b1 : 1'b0);

always @(posedge clk) begin
    if (wr && !full) mem[wp] <= din;
    rd_q <= mem[rp];
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        wp <= 0; rp <= 0; n_ram <= 0; rd_valid <= 1'b0; empty <= 1'b1; dout <= {W{1'b0}};
    end else if (clr) begin
        wp <= 0; rp <= 0; n_ram <= 0; rd_valid <= 1'b0; empty <= 1'b1;
    end else begin
        if (wr && !full) wp <= wp + 1'b1;
        if (fetch) rp <= rp + 1'b1;
        n_ram <= n_ram + ((wr && !full) ? 1'b1 : 1'b0) - (fetch ? 1'b1 : 1'b0);
        rd_valid <= fetch;
        if (rd_valid) begin
            dout  <= rd_q;
            empty <= 1'b0;
        end else if (take)
            empty <= 1'b1;
    end
end

endmodule

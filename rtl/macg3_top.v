/*
 * macg3_top.v -- MacG3 FPGA top (sim version)
 *
 * Top-level module for the Verilator co-sim.  Provides a simple
 * synchronous 32-bit bus interface driven by sim_top.cpp / bus_verilator.cc.
 *
 * Address decoder:
 *   0xFEC00000           Grackle CONFIG_ADDR
 *   0xFEE00000           Grackle CONFIG_DATA
 *   heathrow_bar +0..+FFFFFF  Heathrow MacIO (BAR default 0xF3000000)
 *   any other            master abort: rdata=0xFFFFFFFF, no exception
 *
 * ROM and guest RAM are NOT decoded here: the CPU core accesses them
 * directly through host pointers (bypass path in ppc_mmu.cc).
 *
 * Bus protocol:
 *   - Hold addr/wdata/we/re/size stable.
 *   - Assert we or re for one clock.
 *   - ack is combinatorial: data/ack are valid one cycle after the
 *     registered access (see registered_ack below).
 *   - err: address not decoded (master-abort).
 *
 * Ports:
 *   clk, rst_n
 *   cpu_addr[31:0]      guest physical address
 *   cpu_wdata[31:0]     write data (PPC significance: MSB at addr+0)
 *   cpu_rdata[31:0]     read data
 *   cpu_we, cpu_re      write/read enable (not both simultaneously)
 *   cpu_size[1:0]       0=byte, 1=halfword, 2=word
 *   cpu_ack             access complete (registered: valid next cycle)
 *   cpu_err             not-decoded (registered)
 *   irq_out             combined IRQ from all blocks
 *   escc_tx_char[7:0]   ESCC channel A TX byte (console)
 *   escc_tx_valid       one-cycle strobe when escc_tx_char is valid
 */
`include "macg3_bus.vh"

module macg3_top (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [31:0] cpu_addr,
    input  wire [31:0] cpu_wdata,
    output reg  [31:0] cpu_rdata,
    input  wire        cpu_we,
    input  wire        cpu_re,
    input  wire [1:0]  cpu_size,
    output reg         cpu_ack,
    output reg         cpu_err,

    output wire        irq_out,
    output wire [7:0]  escc_tx_char,
    output wire        escc_tx_valid
);

/* ------------------------------------------------------------------ */
/* Grackle                                                              */
/* ------------------------------------------------------------------ */
wire [31:0] grackle_heathrow_bar;

wire cs_grackle = (cpu_addr == 32'hFEC00000) ||
                  (cpu_addr == 32'hFEE00000);

wire [31:0] grackle_rdata;
wire        grackle_ack;
wire        grackle_err;

grackle u_grackle (
    .clk          (clk),
    .rst_n        (rst_n),
    .addr         (cpu_addr),
    .wdata        (cpu_wdata),
    .rdata        (grackle_rdata),
    .we           (cpu_we && cs_grackle),
    .re           (cpu_re && cs_grackle),
    .size         (cpu_size),
    .ack          (grackle_ack),
    .err          (grackle_err),
    .heathrow_bar (grackle_heathrow_bar),
    .rom_space    ()
);

/* ------------------------------------------------------------------ */
/* Heathrow                                                             */
/* ------------------------------------------------------------------ */
/* Heathrow BAR defaults to 0xF3000000; decode the upper byte.
   After the ROM programs the BAR, grackle_heathrow_bar reflects it.
   The window is 16 MB (BAR + 0..0xFFFFFF).                            */
wire cs_heathrow = (cpu_addr[31:24] == grackle_heathrow_bar[31:24]) &&
                   (grackle_heathrow_bar != 32'h0);

wire [31:0] heathrow_rdata;
wire        heathrow_ack;
wire        heathrow_err;
wire        heathrow_irq;

heathrow_top u_heathrow (
    .clk          (clk),
    .rst_n        (rst_n),
    .addr         (cpu_addr),
    .wdata        (cpu_wdata),
    .rdata        (heathrow_rdata),
    .we           (cpu_we && cs_heathrow),
    .re           (cpu_re && cs_heathrow),
    .ack          (heathrow_ack),
    .err          (heathrow_err),
    .irq_out      (heathrow_irq),
    .escc_tx_char (escc_tx_char),
    .escc_tx_valid(escc_tx_valid)
);

/* ------------------------------------------------------------------ */
/* IRQ output                                                           */
/* ------------------------------------------------------------------ */
assign irq_out = heathrow_irq;

/* ------------------------------------------------------------------ */
/* Bus result mux + ack/err                                             */
/* ------------------------------------------------------------------ */
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        cpu_rdata <= 32'h0;
        cpu_ack   <= 1'b0;
        cpu_err   <= 1'b0;
    end else begin
        cpu_ack   <= 1'b0;
        cpu_err   <= 1'b0;
        cpu_rdata <= 32'hFFFFFFFF;

        if (grackle_ack) begin
            cpu_ack   <= 1'b1;
            cpu_rdata <= grackle_rdata;
            cpu_err   <= grackle_err;
        end else if (heathrow_ack) begin
            cpu_ack   <= 1'b1;
            cpu_rdata <= heathrow_rdata;
            cpu_err   <= heathrow_err;
        end else if (cpu_we || cpu_re) begin
            /* No block decoded: master abort (all-ones, not an exception) */
            cpu_ack   <= 1'b1;
            cpu_rdata <= 32'hFFFFFFFF;
        end
    end
end

endmodule

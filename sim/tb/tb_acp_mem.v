/*
 * tb_acp_mem.v -- AXI3 slave stand-in for the HPS F2H/ACP port (32-bit),
 * for the macg3_acp benches. 128 KB of memory at host PA BASE (seen on the
 * bus as 0x80000000 | PA, the ACP window), one read and one write
 * transaction at a time, INCR bursts. Pseudo-random ready / valid gaps
 * and response latency (LFSR) when jitter = 1. Protocol checks counted in
 * perr: wlast on the wrong beat, a burst crossing 4 KB, an address outside
 * the window, AW/AR while one is open, a burst (len > 0: the block
 * engine's) that is cacheable (AxCACHE != 0000: it must not allocate in
 * L2, docs/disk_ddr.md). err_inj = 1 answers SLVERR.
 */
module tb_acp_mem #(
    parameter [31:0] BASE = 32'h3A000000
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        jitter,
    input  wire        err_inj,

    input  wire [31:0] awaddr,
    input  wire [3:0]  awlen,
    input  wire [3:0]  awcache,
    input  wire        awvalid,
    output reg         awready,
    input  wire [31:0] wdata,
    input  wire [3:0]  wstrb,
    input  wire        wlast,
    input  wire        wvalid,
    output reg         wready,
    output reg  [1:0]  bresp,
    output reg         bvalid,
    input  wire        bready,
    input  wire [31:0] araddr,
    input  wire [3:0]  arlen,
    input  wire [3:0]  arcache,
    input  wire        arvalid,
    output reg         arready,
    output reg  [31:0] rdata,
    output reg  [1:0]  rresp,
    output reg         rlast,
    output reg         rvalid,
    input  wire        rready,

    /* bench port (word address inside the 128 KB) */
    input  wire [14:0] m_addr,
    input  wire        m_we,
    input  wire [31:0] m_wdata,
    output wire [31:0] m_rdata,

    output reg  [15:0] perr,
    output reg  [15:0] n_wbursts,
    output reg  [15:0] n_rbursts,
    output reg  [15:0] n_wbeats,
    output reg  [15:0] n_rbeats
);

reg [31:0] mem [0:32767];
assign m_rdata = mem[m_addr];

reg [15:0] lfsr;
wire       rnd = jitter ? lfsr[0] : 1'b1;      /* ready/valid this clock */
always @(posedge clk or negedge rst_n)
    if (!rst_n) lfsr <= 16'hACE1;
    else        lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};

function in_win(input [31:0] a);
    in_win = a[31:30] == 2'b10 && {2'b00, a[29:0]} >= BASE && {2'b00, a[29:0]} < BASE + 32'h20000;
endfunction
function [14:0] widx(input [31:0] a);
    widx = ({2'b00, a[29:0]} - BASE) >> 2;
endfunction

/* write channel */
reg        w_open, w_resp;
reg [31:0] w_a;
reg [3:0]  w_len, w_n;
reg [3:0]  w_lat;
/* read channel */
reg        r_open;
reg [31:0] r_a;
reg [3:0]  r_len, r_n;
reg [3:0]  r_lat;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        awready <= 1'b0; wready <= 1'b0; bvalid <= 1'b0; bresp <= 2'b00;
        arready <= 1'b0; rvalid <= 1'b0; rlast <= 1'b0; rdata <= 32'h0; rresp <= 2'b00;
        w_open <= 1'b0; w_resp <= 1'b0; w_a <= 32'h0; w_len <= 4'h0; w_n <= 4'h0; w_lat <= 4'h0;
        r_open <= 1'b0; r_a <= 32'h0; r_len <= 4'h0; r_n <= 4'h0; r_lat <= 4'h0;
        perr <= 16'h0; n_wbursts <= 16'h0; n_rbursts <= 16'h0; n_wbeats <= 16'h0; n_rbeats <= 16'h0;
    end else begin
        if (m_we) mem[m_addr] <= m_wdata;

        /* AW */
        awready <= !w_open && rnd && !(awvalid && awready);
        if (awvalid && awready) begin
            if (w_open) perr <= perr + 16'd1;
            if (!in_win(awaddr) || ((awaddr[11:2] + awlen) >> 10) != 0 || (awlen != 0 && awcache != 4'b0000))
                perr <= perr + 16'd1;
            w_open <= 1'b1; w_a <= awaddr; w_len <= awlen; w_n <= 4'h0;
            n_wbursts <= n_wbursts + 16'd1;
        end
        /* W (beats may arrive before AW is taken: held off by wready until it is) */
        wready <= w_open && !w_resp && rnd && !(wvalid && wready && wlast);
        if (wvalid && wready) begin
            if (in_win(w_a)) begin
                if (wstrb[0]) mem[widx(w_a + {w_n, 2'b00})][7:0]   <= wdata[7:0];
                if (wstrb[1]) mem[widx(w_a + {w_n, 2'b00})][15:8]  <= wdata[15:8];
                if (wstrb[2]) mem[widx(w_a + {w_n, 2'b00})][23:16] <= wdata[23:16];
                if (wstrb[3]) mem[widx(w_a + {w_n, 2'b00})][31:24] <= wdata[31:24];
            end
            if (wlast != (w_n == w_len)) perr <= perr + 16'd1;
            w_n <= w_n + 4'd1;
            n_wbeats <= n_wbeats + 16'd1;
            if (wlast) begin w_resp <= 1'b1; w_lat <= jitter ? lfsr[7:4] : 4'd2; wready <= 1'b0; end
        end
        /* B */
        if (w_resp && !bvalid) begin
            if (w_lat == 4'd0) begin bvalid <= 1'b1; bresp <= err_inj ? 2'b10 : 2'b00; end
            else w_lat <= w_lat - 4'd1;
        end
        if (bvalid && bready) begin bvalid <= 1'b0; w_resp <= 1'b0; w_open <= 1'b0; end

        /* AR */
        arready <= !r_open && rnd && !(arvalid && arready);
        if (arvalid && arready) begin
            if (r_open) perr <= perr + 16'd1;
            if (!in_win(araddr) || ((araddr[11:2] + arlen) >> 10) != 0 || (arlen != 0 && arcache != 4'b0000))
                perr <= perr + 16'd1;
            r_open <= 1'b1; r_a <= araddr; r_len <= arlen; r_n <= 4'h0;
            r_lat <= jitter ? lfsr[11:8] : 4'd3;
            n_rbursts <= n_rbursts + 16'd1;
        end
        /* R */
        if (r_open) begin
            if (rvalid && rready) begin
                rvalid <= 1'b0;
                n_rbeats <= n_rbeats + 16'd1;
                if (rlast) r_open <= 1'b0;
                else r_n <= r_n + 4'd1;
            end else if (!rvalid && r_lat != 4'd0) r_lat <= r_lat - 4'd1;
            else if (!rvalid && rnd && !(arvalid && arready)) begin
                rvalid <= 1'b1;
                rdata  <= in_win(r_a) ? mem[widx(r_a + {r_n, 2'b00})] : 32'hDEADBEEF;
                rresp  <= err_inj ? 2'b10 : 2'b00;
                rlast  <= (r_n == r_len);
            end
        end
    end
end

endmodule

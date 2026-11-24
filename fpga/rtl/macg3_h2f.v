/*
 * macg3_h2f.v -- H2F AXI3 slave (32-bit) -> macg3_top CPU bus
 *
 * Core #1 reaches the chipset through the HPS-to-FPGA bridge at
 * 0xC0000000. Guest MMIO PA >= 0xC4000000 is mapped 1:1 at
 * PA - 0x04000000, i.e. bridge offset = PA - 0xC4000000; this module adds
 * 0xC4000000 back (docs/phase3.md section 2). The first 64 MB of the
 * window (bridge offset < 0x04000000, which would be the unused guest
 * PCI memory 0xC4000000-0xC7FFFFFF) instead carry guest PCI memory
 * 0x80000000-0x83FFFFFF, where Open Firmware puts the Rage Pro BARs:
 * guest PA = 0x80000000 + offset (docs/phase5.md "Board").
 *
 * Value contract: the value of a 1/2/4-byte access is the little-endian
 * integer held in the byte lanes of that access (wdata >> 8*addr[1:0]).
 * macg3_top takes it right-justified (PPC significance for words, as the
 * sim's bus_verilator passes it).
 *
 * One access at a time, single beats (strongly ordered ldr/str). A burst
 * is answered beat for beat so the master never hangs: reads repeat the
 * first beat's data, writes perform only the first beat. Reads and writes
 * alternate when both are pending.
 *
 * No cpu_ack within TIMEOUT clocks (PCI_TIMEOUT for the PCI memory window,
 * guest 0x80000000-0x83FFFFFF): read data 0xFFFFFFFF, OKAY response
 * (the sim's master abort); tmo_stb pulses. SLVERR is never returned: an
 * external abort would take down core #1.
 */
module macg3_h2f #(
    parameter integer TIMEOUT = 4194303,   /* ~63 ms (ROM-range / unmapped writes cost this each) */
    /* ~1 s: a Rage Pro access waits for its 2D engine (reads) or for room in
     * its command FIFO (writes); a long blit took > 63 ms on the board and the
     * guest then lost accesses (9.2.2 VBL off at the Finder, phase3.md 7.1).
     * A real card would hold the bus (PCI retry) the same way. */
    parameter integer PCI_TIMEOUT = 67108863
) (
    input  wire        clk,
    input  wire        rst_n,

    /* AXI3 slave (from cyclonev_hps_interface_hps2fpga, 32-bit) */
    input  wire [11:0] awid,
    input  wire [29:0] awaddr,
    input  wire [3:0]  awlen,
    input  wire [2:0]  awsize,
    input  wire        awvalid,
    output reg         awready,
    input  wire [31:0] wdata,
    input  wire [3:0]  wstrb,
    input  wire        wlast,
    input  wire        wvalid,
    output reg         wready,
    output reg  [11:0] bid,
    output wire [1:0]  bresp,
    output reg         bvalid,
    input  wire        bready,
    input  wire [11:0] arid,
    input  wire [29:0] araddr,
    input  wire [3:0]  arlen,
    input  wire [2:0]  arsize,
    input  wire        arvalid,
    output reg         arready,
    output reg  [11:0] rid,
    output reg  [31:0] rdata,
    output wire [1:0]  rresp,
    output reg         rlast,
    output reg         rvalid,
    input  wire        rready,

    /* macg3_top CPU bus */
    output reg  [31:0] cpu_addr,
    output reg  [31:0] cpu_wdata,
    input  wire [31:0] cpu_rdata,
    output reg         cpu_we,
    output reg         cpu_re,
    output reg  [1:0]  cpu_size,
    input  wire        cpu_ack,

    output reg         acc_stb,     /* one per access started */
    output reg         tmo_stb      /* access timed out */
);

assign bresp = 2'b00;
assign rresp = 2'b00;

localparam [2:0] S_IDLE = 3'd0, S_WDATA = 3'd1, S_WBUS = 3'd2, S_WDRAIN = 3'd3,
                 S_BRESP = 3'd4, S_RBUS = 3'd5, S_RDATA = 3'd6;
reg [2:0]  st;
reg [1:0]  lane;          /* addr[1:0] of the access */
reg [3:0]  beats;         /* remaining beats after the current one */
reg [25:0] tmo;
reg [25:0] tlim;                           /* this access's timeout */
function [31:0] guest_pa(input [29:0] off);
    guest_pa = (off[29:26] == 4'd0) ? {6'b100000, off[25:0]} : {2'b00, off} + 32'hC4000000;
endfunction
reg        prefer_rd;

/* size from AXI size, clamped to a word */
function [1:0] sz(input [2:0] s);
    sz = (s >= 3'd2) ? 2'd2 : s[1:0];
endfunction

/* right-justify the lane value (LE integer of the accessed lanes) */
function [31:0] lanes_to_val(input [31:0] d, input [1:0] l, input [1:0] s);
    reg [31:0] sh;
    begin
        sh = d >> {l, 3'b000};
        case (s)
            2'd0:    lanes_to_val = {24'h0, sh[7:0]};
            2'd1:    lanes_to_val = {16'h0, sh[15:0]};
            default: lanes_to_val = d;
        endcase
    end
endfunction

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        st        <= S_IDLE;
        awready   <= 1'b0;
        wready    <= 1'b0;
        bvalid    <= 1'b0;
        bid       <= 12'h0;
        arready   <= 1'b0;
        rvalid    <= 1'b0;
        rlast     <= 1'b0;
        rid       <= 12'h0;
        rdata     <= 32'h0;
        cpu_addr  <= 32'h0;
        cpu_wdata <= 32'h0;
        cpu_we    <= 1'b0;
        cpu_re    <= 1'b0;
        cpu_size  <= 2'd2;
        lane      <= 2'd0;
        beats     <= 4'd0;
        tmo       <= 26'd0;
        tlim      <= 26'd0;
        prefer_rd <= 1'b0;
        acc_stb   <= 1'b0;
        tmo_stb   <= 1'b0;
    end else begin
        awready <= 1'b0;
        arready <= 1'b0;
        acc_stb <= 1'b0;
        tmo_stb <= 1'b0;

        case (st)
        S_IDLE: begin
            if (arvalid && (!awvalid || prefer_rd)) begin
                arready   <= 1'b1;
                rid       <= arid;
                beats     <= arlen;
                lane      <= araddr[1:0];
                cpu_addr  <= guest_pa(araddr);
                tlim      <= (araddr[29:26] == 4'd0) ? PCI_TIMEOUT[25:0] : TIMEOUT[25:0];
                cpu_size  <= sz(arsize);
                cpu_re    <= 1'b1;
                tmo       <= 26'd0;
                acc_stb   <= 1'b1;
                prefer_rd <= 1'b0;
                st        <= S_RBUS;
            end else if (awvalid) begin
                awready   <= 1'b1;
                bid       <= awid;
                beats     <= awlen;
                lane      <= awaddr[1:0];
                cpu_addr  <= guest_pa(awaddr);
                tlim      <= (awaddr[29:26] == 4'd0) ? PCI_TIMEOUT[25:0] : TIMEOUT[25:0];
                cpu_size  <= sz(awsize);
                wready    <= 1'b1;
                prefer_rd <= 1'b1;
                st        <= S_WDATA;
            end
        end

        S_WDATA: if (wvalid) begin
            wready    <= 1'b0;
            cpu_wdata <= lanes_to_val(wdata, lane, cpu_size);
            if (wstrb == 4'h0) begin
                /* no lanes enabled: nothing to do */
                st <= (beats == 4'd0) ? S_BRESP : S_WDRAIN;
                if (beats == 4'd0) bvalid <= 1'b1;
                else wready <= 1'b1;
            end else begin
                cpu_we  <= 1'b1;
                tmo     <= 26'd0;
                acc_stb <= 1'b1;
                st      <= S_WBUS;
            end
        end

        S_WBUS: begin
            tmo <= tmo + 26'd1;
            if (cpu_ack || tmo == tlim) begin
                cpu_we  <= 1'b0;
                tmo_stb <= !cpu_ack;
                if (beats == 4'd0) begin
                    bvalid <= 1'b1;
                    st     <= S_BRESP;
                end else begin
                    wready <= 1'b1;
                    st     <= S_WDRAIN;
                end
            end
        end

        S_WDRAIN: if (wvalid) begin          /* extra burst beats: accepted, dropped */
            if (wlast || beats == 4'd1) begin
                wready <= 1'b0;
                bvalid <= 1'b1;
                st     <= S_BRESP;
            end
            beats <= beats - 4'd1;
        end

        S_BRESP: if (bready) begin
            bvalid <= 1'b0;
            st     <= S_IDLE;
        end

        S_RBUS: begin
            tmo <= tmo + 26'd1;
            if (cpu_ack || tmo == tlim) begin
                cpu_re  <= 1'b0;
                tmo_stb <= !cpu_ack;
                rdata   <= cpu_ack ? (cpu_rdata << {lane, 3'b000}) : 32'hFFFFFFFF;
                rvalid  <= 1'b1;
                rlast   <= (beats == 4'd0);
                st      <= S_RDATA;
            end
        end

        S_RDATA: if (rready) begin
            if (beats == 4'd0) begin
                rvalid <= 1'b0;
                rlast  <= 1'b0;
                st     <= S_IDLE;
            end else begin
                beats <= beats - 4'd1;
                rlast <= (beats == 4'd1);
            end
        end

        default: st <= S_IDLE;
        endcase
    end
end

endmodule

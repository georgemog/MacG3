/*
 * bmac.v -- Heathrow BMac Ethernet (+0x11000..+0x11FFF), no cable plugged in
 *
 * A minimal BigMac that behaves like the Beige G3's on-board 10BASE-T port
 * with nothing connected: the drivers find the chip, read a station address,
 * see the link down, and their transmit rings drain; nothing is ever
 * received. No real networking.
 *
 * Behaviour per Apple's BMacEnet driver (AppleBMacEthernet-1.3, APSL, read
 * for reference) and Linux drivers/net/ethernet/apple/bmac.c (read for
 * reference); nothing copied.
 *
 * Registers: 16-bit, little-endian on the chip, one every 0x10 bytes
 * (offsets 0x000..0x7F0, mirrored at +0x800). The drivers use byte-reversed
 * halfword accesses (lhbrx/sthbrx), so on the bus (PPC significance,
 * sub-word right-justified) a halfword at the register offset carries
 * {v[7:0], v[15:8]}; a word access carries the register in bits 31:16, the
 * byte at +0 is v[7:0], +1 is v[15:8]. Every register reads back what was
 * written (128 x 16 bits in block RAM), except:
 *   0x160 XCVRIF   bit 8 (link status, 1 = link fail) reads 1: no cable.
 *                  BMacEnet without a PHY reports the link from this bit
 *                  (0 = 10 Mb/s link up); it read 0 when the cell was
 *                  unmodelled, so Mac OS X saw en0 up.
 *   0x170 CHIPID   0x00B0 (Heathrow BMac; Paddington BMac+ is 0xC0/0xC4).
 *   0x180 MIFCSR   bit 3 (MDIO in) reads 1: no MII PHY answers (the line
 *                  floats high), so the drivers use the XCVRIF link bit.
 *   0x190 SROMCSR  bit 2 = serial EEPROM data out (93C46-style, see below).
 *   0x200 STAT     interrupt status; reading it clears it.
 *   0x210 INTDISABLE  1 = source masked (reset value 0xFFFF).
 *   0x420 TXRST    bit 0 (tx reset) reads 0: the reset completes at once.
 *
 * Serial EEPROM (SROMCSR: bit 0 chip select, bit 1 clock, bit 3 data in,
 * bit 2 data out): start bit 1, opcode 10 (read), 6 address bits, then 16
 * data bits MSB first, one per rising clock (a dummy 0 after the last
 * address bit). Words 10..12 hold the station address with each byte
 * bit-reversed (both drivers read it so); every other word reads 0.
 *
 * Transmit: DBDMA channel 2 (+0x8200). tx_ready is always 1, so OUTPUT
 * descriptors complete and the ring drains (the bytes are dropped). A
 * frame counts as sent when the channel has been quiet for TXDONE_CLKS
 * clocks after its last byte: STAT bit 8 (FrameSent) is set then, after
 * the descriptor's trailing LOAD_QUAD of STAT (which reads, and so clears,
 * STAT) has run. Receive: DBDMA channel 3 has no data (handled in
 * heathrow_top), its INPUT descriptors stay ACTIVE.
 *
 * irq (PIC source, see heathrow_top) = any STAT bit not disabled.
 */
`include "macg3_bus.vh"

module bmac #(
    parameter [47:0] MAC_ADDR    = 48'h0005_024D_4733,   /* 00:05:02:4D:47:33 */
    parameter        TXDONE_CLKS = 1024
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    input  wire [1:0]  size,
    output reg         ack,

    /* DBDMA channel 2 (transmit) device side */
    output wire        tx_ready,
    input  wire        tx_stb,

    output wire        irq
);

localparam [6:0] R_XCVRIF = 7'h16, R_CHIPID = 7'h17, R_MIFCSR = 7'h18, R_SROMCSR = 7'h19,
                 R_STAT = 7'h20, R_INTDIS = 7'h21, R_TXRST = 7'h42;
localparam [15:0] ST_FRAME_SENT = 16'h0100;

function [7:0] rev8(input [7:0] b);
    rev8 = {b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]};
endfunction

/* EEPROM word for the station address, as the drivers decode it */
function [15:0] srom_word(input [5:0] a);
    case (a)
        6'd10:   srom_word = {rev8(MAC_ADDR[39:32]), rev8(MAC_ADDR[47:40])};
        6'd11:   srom_word = {rev8(MAC_ADDR[23:16]), rev8(MAC_ADDR[31:24])};
        6'd12:   srom_word = {rev8(MAC_ADDR[7:0]),   rev8(MAC_ADDR[15:8])};
        default: srom_word = 16'h0;
    endcase
endfunction

/* ---- register storage: two 128 x 8 block RAMs (low / high byte) ---- */
reg [7:0] ram_lo [0:127];
reg [7:0] ram_hi [0:127];
integer k;
initial for (k = 0; k < 128; k = k + 1) begin ram_lo[k] = 8'h0; ram_hi[k] = 8'h0; end

wire [6:0] idx   = addr[10:4];
wire       hit   = (addr[3:2] == 2'b00);         /* the register's own 4 bytes */
/* byte lanes of this access that land on the register (lo = v[7:0] at +0) */
wire       w_lo  = hit && ((size == 2'd0) ? (addr[1:0] == 2'd0) : (size == 2'd1) ? !addr[1] : 1'b1);
wire       w_hi  = hit && ((size == 2'd0) ? (addr[1:0] == 2'd1) : (size == 2'd1) ? !addr[1] : 1'b1);
wire [7:0] wd_lo = (size == 2'd0) ? wdata[7:0] : (size == 2'd1) ? wdata[15:8] : wdata[31:24];
wire [7:0] wd_hi = (size == 2'd0) ? wdata[7:0] : (size == 2'd1) ? wdata[7:0]  : wdata[23:16];

reg [7:0] q_lo, q_hi;
always @(posedge clk) begin
    if (we && w_lo) ram_lo[idx] <= wd_lo;
    if (we && w_hi) ram_hi[idx] <= wd_hi;
    q_lo <= ram_lo[idx];
    q_hi <= ram_hi[idx];
end

/* ---- live registers ---- */
reg [15:0] stat, intdis;
reg [3:0]  srom_csr;                 /* written SROMCSR bits 3:0 (DO not stored) */
reg        srom_do, srom_on;
reg [3:0]  srom_n;                   /* bits clocked in after the start bit; 8 = data out */
reg [7:0]  srom_in;                  /* opcode + address bits 5..1 */
reg [15:0] srom_q;                   /* data word being shifted out */
reg [11:0] tx_quiet;                 /* clocks since the last transmit byte */
reg        tx_pend;

assign tx_ready = 1'b1;
assign irq      = |(stat & ~intdis);

/* access pipeline: strobe -> RAM read -> compose + ack */
reg        p_go, p_re;
reg [6:0]  p_idx;
reg [1:0]  p_size, p_lane;
reg        p_hit;

/* SROMCSR value after this write (byte writes merge with the old bits) */
wire [3:0] srom_wv = w_lo ? wd_lo[3:0] : srom_csr;
wire       srom_wr = we && (idx == R_SROMCSR) && w_lo;
wire       srom_rise = srom_wr && srom_wv[0] && srom_wv[1] && !srom_csr[1];

/* register value as read */
wire [15:0] ram_v = {q_hi, q_lo};
reg  [15:0] v;
always @(*) begin
    case (p_idx)
        R_XCVRIF:  v = ram_v | 16'h0100;
        R_CHIPID:  v = 16'h00B0;
        R_MIFCSR:  v = ram_v | 16'h0008;
        R_SROMCSR: v = {ram_v[15:3], srom_do, ram_v[1:0]};
        R_STAT:    v = stat;
        R_INTDIS:  v = intdis;
        R_TXRST:   v = ram_v & 16'hFFFE;
        default:   v = ram_v;
    endcase
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rdata    <= 32'h0;
        ack      <= 1'b0;
        p_go     <= 1'b0;
        p_re     <= 1'b0;
        p_idx    <= 7'h0;
        p_size   <= 2'd0;
        p_lane   <= 2'd0;
        p_hit    <= 1'b0;
        stat     <= 16'h0;
        intdis   <= 16'hFFFF;
        srom_csr <= 4'h0;
        srom_do  <= 1'b0;
        srom_on  <= 1'b0;
        srom_n   <= 4'd0;
        srom_in  <= 8'h0;
        srom_q   <= 16'h0;
        tx_quiet <= 12'd0;
        tx_pend  <= 1'b0;
    end else begin
        ack  <= 1'b0;
        p_go <= we || re;
        if (we || re) begin
            p_re   <= re;
            p_idx  <= idx;
            p_size <= size;
            p_lane <= addr[1:0];
            p_hit  <= hit;
        end

        /* writes with side effects */
        if (we && idx == R_INTDIS) begin
            if (w_lo) intdis[7:0]  <= wd_lo;
            if (w_hi) intdis[15:8] <= wd_hi;
        end
        if (srom_wr) begin
            srom_csr <= srom_wv;
            if (!srom_wv[0]) begin                       /* deselect: idle */
                srom_on <= 1'b0;
                srom_n  <= 4'd0;
                srom_do <= 1'b0;
            end else if (srom_rise) begin
                if (!srom_on) begin
                    srom_on <= srom_wv[3];               /* wait for the start bit */
                    srom_n  <= 4'd0;
                end else if (srom_n < 4'd7) begin        /* opcode, address bits 5..1 */
                    srom_in <= {srom_in[6:0], srom_wv[3]};
                    srom_n  <= srom_n + 4'd1;
                end else if (srom_n == 4'd7) begin       /* address bit 0: dummy 0 out */
                    srom_q  <= (srom_in[6:5] == 2'b10) ? srom_word({srom_in[4:0], srom_wv[3]}) : 16'h0;
                    srom_do <= 1'b0;
                    srom_n  <= 4'd8;
                end else begin                           /* data out, MSB first */
                    srom_do <= srom_q[15];
                    srom_q  <= {srom_q[14:0], 1'b0};
                end
            end
        end

        /* transmit: a frame is sent once the channel has been quiet */
        if (tx_stb) begin
            tx_pend  <= 1'b1;
            tx_quiet <= 12'd0;
        end else if (tx_pend) begin
            if (tx_quiet == TXDONE_CLKS - 1) tx_pend <= 1'b0;
            tx_quiet <= tx_quiet + 12'd1;
        end

        /* compose the read, ack; reading STAT clears it */
        if (p_go) begin
            ack <= 1'b1;
            if (p_re) begin
                if (!p_hit)               rdata <= 32'h0;
                else if (p_size == 2'd2)  rdata <= {v[7:0], v[15:8], 16'h0};
                else if (p_size == 2'd1)  rdata <= p_lane[1] ? 32'h0 : {16'h0, v[7:0], v[15:8]};
                else                      rdata <= (p_lane == 2'd0) ? {24'h0, v[7:0]} :
                                                   (p_lane == 2'd1) ? {24'h0, v[15:8]} : 32'h0;
            end
        end
        stat <= (p_go && p_re && p_hit && p_idx == R_STAT ? 16'h0 : stat) |
                ((tx_pend && !tx_stb && tx_quiet == TXDONE_CLKS - 1) ? ST_FRAME_SENT : 16'h0);
    end
end

endmodule

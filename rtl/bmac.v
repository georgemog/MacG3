/*
 * bmac.v -- Heathrow BMac Ethernet (+0x11000..+0x11FFF) with a frame path
 * to the HPS
 *
 * The Beige G3's on-board 10BASE-T port. The guest side behaves like the
 * BMac as Apple's BMacEnet driver (AppleBMacEthernet-1.3, APSL) and Linux
 * drivers/net/ethernet/apple/bmac.c use it (both read for reference;
 * nothing copied). Frames go to and come from a host (the HPS daemon
 * macg3_net, or the sim) through a window of frame slots in block RAM.
 *
 * Guest registers: 16-bit, little-endian on the chip, one every 0x10 bytes
 * (offsets 0x000..0x7F0, mirrored at +0x800). The drivers use byte-reversed
 * halfword accesses (lhbrx/sthbrx), so on the bus (PPC significance,
 * sub-word right-justified) a halfword at the register offset carries
 * {v[7:0], v[15:8]}; a word access carries the register in bits 31:16, the
 * byte at +0 is v[7:0], +1 is v[15:8]. Every register reads back what was
 * written (128 x 16 bits in block RAM), except:
 *   0x160 XCVRIF   bit 8 (link status, 1 = link fail) = !host link. The
 *                  Beige G3's BMac has its own 10BASE-T transceiver (no MII
 *                  PHY); BMacEnet then takes the link from this bit.
 *   0x170 CHIPID   0x00B0 (Heathrow BMac; Paddington BMac+ is 0xC0/0xC4).
 *   0x180 MIFCSR   bit 3 (MDIO in) reads 1: no MII PHY answers.
 *   0x190 SROMCSR  bit 2 = serial EEPROM data out (93C46-style, see below).
 *   0x200 STAT     interrupt status; reading it clears it. Bit 0
 *                  RxFrameReceived, bit 8 TxFrameSent.
 *   0x210 INTDISABLE  1 = source masked (reset value 0xFFFF).
 *   0x420 TXRST    bit 0 (tx reset) reads 0: the reset completes at once.
 * Live copies (used by the frame path, readable by the host): TXCFG 0x430
 * (bit 0 TxMACEnable), RXCFG 0x630 (bit 0 RxMACEnable, 0x40 promiscuous,
 * 0x100 keep the FCS), MADD2..0 0x660..0x680, BHASH3..0 0x700..0x730.
 *
 * Serial EEPROM (SROMCSR: bit 0 chip select, bit 1 clock, bit 3 data in,
 * bit 2 data out): start bit 1, opcode 10 (read), 6 address bits, then 16
 * data bits MSB first, one per rising clock (a dummy 0 after the last
 * address bit). Words 10..12 hold the station address (host MAC register,
 * default MAC_ADDR) with each byte bit-reversed (both drivers read it so).
 *
 * Transmit (DBDMA channel 2, +0x8200): the bytes of each OUTPUT_* unit go
 * into the current tx slot; the unit flagged tx_last (end of an
 * OUTPUT_LAST) commits the frame: TXLEN[slot] = length, TX_PUT += 1, if
 * the MAC is enabled (TXCFG bit 0) and the host is attached (CTRL bit 1);
 * otherwise the frame is dropped (counted). tx_ready is low while both
 * slots wait for the host, which stalls the channel. Device status S5 of
 * the channel (BMacEnet's descriptors wait while S5 is clear) is 1 when no
 * frame bytes are pending. TxFrameSent is set TXDONE_CLKS after each frame
 * (after the descriptor's trailing LOAD_QUAD of STAT, which reads and so
 * clears STAT, has run, as with the wire time on the real port).
 *
 * Receive (channel 3, +0x8300): the host fills a slot and posts it
 * (RXLEN[slot], RX_PUT += 1). With RxMACEnable the frame is streamed into
 * the channel's INPUT descriptors as data, then 4 zero bytes for the FCS
 * when RXCFG bit 8 is set (both drivers set it), then the BMac's 2-byte
 * status, big-endian: [13:0] = bytes before it (frame + FCS), bit 15
 * abort (never set). The descriptor holding the last byte completes early
 * (resCount = the rest), and device status S6 is 1 from the end of a frame
 * to the first byte of the next: BMacEnet's rx program branches and
 * interrupts on S6 to skip the entry's second buffer. Without RxMACEnable
 * posted frames are dropped. Address filtering is the host's job (it can
 * read RXCFG, MADD and the hash).
 *
 * Host window (h_addr = byte offset in LW 0x20000..0x2FFFF on the board,
 * 32-bit LE words; byte 4k of a slot in lane 0):
 *   0x0000 + s*0x800   rx slot s = 0..3 (rw)
 *   0x2000 + s*0x800   tx slot s = 0..1 (ro)
 *   0x3000 ID      0x424D4E31 ("1NMB" LE bytes)
 *   0x3004 CTRL    rw bit0 link up, bit1 host attached
 *   0x3008 MAC_HI  rw [15:0] station address bytes 0..1 (byte 0 in 15:8)
 *   0x300C MAC_LO  rw [31:0] bytes 2..5 (byte 2 in 31:24)
 *   0x3010 TX_PUT  ro [3:0] frames committed (mod 16)
 *   0x3014 TX_GET  rw [3:0] frames the host has taken
 *   0x3018 TXLEN0  ro, 0x301C TXLEN1 ro  [11:0] bytes
 *   0x3020 RX_PUT  rw [3:0] frames the host has posted
 *   0x3024 RX_GET  ro [3:0] frames delivered or dropped
 *   0x3028..0x3034 RXLEN0..3 rw [10:0] bytes (14..2040)
 *   0x3040 RXCFG ro, 0x3044 TXCFG ro
 *   0x3048 {MADD1, MADD0} ro, 0x304C MADD2 ro
 *   0x3050 {BHASH2, BHASH3} (hash bits 31:0) ro, 0x3054 {BHASH0, BHASH1} ro
 *   0x3058 TX_FRAMES, 0x305C RX_FRAMES, 0x3060 RX_DROP, 0x3064 TX_DROP ro
 *   0x3068 STATE ro [15:0] guest STAT|INTDIS view: {INTDISABLE, STAT}
 * h_req is a one-clock strobe, h_ack answers it two clocks later. The host
 * side (window, indices, MAC) is on host_rst_n so a chipset reset never
 * leaves a host access unanswered.
 *
 * irq (PIC source, see heathrow_top) = any STAT bit not disabled.
 */
`include "macg3_bus.vh"

module bmac #(
    parameter [47:0] MAC_ADDR    = 48'h0005_024D_4733,   /* 00:05:02:4D:47:33 */
    parameter        TXDONE_CLKS = 1024
) (
    input  wire        clk,
    input  wire        rst_n,          /* chipset reset */
    input  wire        host_rst_n,     /* host-side reset (bridge) */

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
    input  wire [31:0] tx_data,        /* left-justified */
    input  wire [2:0]  tx_nbytes,
    input  wire        tx_last,
    output wire        tx_s5,

    /* DBDMA channel 3 (receive) device side */
    output wire        rx_ready,
    output wire [31:0] rx_data,        /* left-justified */
    output reg         rx_eof,
    output reg  [2:0]  rx_rcnt,
    input  wire        rx_stb,
    input  wire [2:0]  rx_nbytes,
    output reg         rx_s6,

    /* host window */
    input  wire        h_req,
    input  wire        h_we,
    input  wire [15:0] h_addr,
    input  wire [31:0] h_wdata,
    output reg         h_ack,
    output reg  [31:0] h_rdata,

    output wire        irq
);

localparam [6:0] R_XCVRIF = 7'h16, R_CHIPID = 7'h17, R_MIFCSR = 7'h18, R_SROMCSR = 7'h19,
                 R_STAT = 7'h20, R_INTDIS = 7'h21, R_TXRST = 7'h42, R_TXCFG = 7'h43,
                 R_RXRST = 7'h62, R_RXCFG = 7'h63, R_MADD2 = 7'h66, R_MADD1 = 7'h67, R_MADD0 = 7'h68,
                 R_HASH3 = 7'h70, R_HASH2 = 7'h71, R_HASH1 = 7'h72, R_HASH0 = 7'h73;
localparam [15:0] ST_RX_FRAME = 16'h0001, ST_FRAME_SENT = 16'h0100;

function [7:0] rev8(input [7:0] b);
    rev8 = {b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]};
endfunction

/* ================= host-side state (host_rst_n) ================= */
reg        link_up, attached;
reg [47:0] mac;
reg [3:0]  tx_put, tx_get, rx_put, rx_get;
reg [11:0] txlen0, txlen1;
reg [10:0] rxlen0, rxlen1, rxlen2, rxlen3;
reg [31:0] c_txf, c_rxf, c_rxd, c_txd;

/* EEPROM word for the station address, as the drivers decode it */
function [15:0] srom_word(input [5:0] a, input [47:0] m);
    case (a)
        6'd10:   srom_word = {rev8(m[39:32]), rev8(m[47:40])};
        6'd11:   srom_word = {rev8(m[23:16]), rev8(m[31:24])};
        6'd12:   srom_word = {rev8(m[7:0]),   rev8(m[15:8])};
        default: srom_word = 16'h0;
    endcase
endfunction

/* ---- guest register storage: two 128 x 8 block RAMs (low / high byte) ---- */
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

/* ---- live guest registers ---- */
reg [15:0] stat, intdis, txcfg, rxcfg, madd0, madd1, madd2, hash0, hash1, hash2, hash3;
reg [3:0]  srom_csr;                 /* written SROMCSR bits 3:0 (DO not stored) */
reg        srom_do, srom_on;
reg [3:0]  srom_n;                   /* bits clocked in after the start bit; 8 = data out */
reg [7:0]  srom_in;                  /* opcode + address bits 5..1 */
reg [15:0] srom_q;                   /* data word being shifted out */
reg [11:0] tx_quiet;                 /* clocks since the last frame was committed */
reg        tx_pend;

assign irq = |(stat & ~intdis);

/* a 16-bit register write: merged value */
function [15:0] merge16(input [15:0] old);
    merge16 = {w_hi ? wd_hi : old[15:8], w_lo ? wd_lo : old[7:0]};
endfunction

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
        R_XCVRIF:  v = {ram_v[15:9], !link_up, ram_v[7:0]};
        R_CHIPID:  v = 16'h00B0;
        R_MIFCSR:  v = ram_v | 16'h0008;
        R_SROMCSR: v = {ram_v[15:3], srom_do, ram_v[1:0]};
        R_STAT:    v = stat;
        R_INTDIS:  v = intdis;
        R_TXRST:   v = ram_v & 16'hFFFE;
        default:   v = ram_v;
    endcase
end

/* ================= transmit ================= */
/* tx slots: 2 x 2 KB as four byte lanes of 1024 entries ({slot, word}) */
reg [7:0]  txm0 [0:1023];
reg [7:0]  txm1 [0:1023];
reg [7:0]  txm2 [0:1023];
reg [7:0]  txm3 [0:1023];
reg [31:0] th_q;                     /* bytes of the unit being written, left-justified */
reg [2:0]  th_n;
reg        th_last;
reg [11:0] tx_pos;                   /* bytes of the frame so far (clipped at 2048) */
wire       tx_slot = tx_put[0];
wire [3:0] tx_used = tx_put - tx_get;
wire       tx_free = (tx_used < 4'd2);

assign tx_ready = tx_free && (th_n == 3'd0) && !th_last && !tx_stb;
assign tx_s5    = (th_n == 3'd0) && !th_last;

wire       t_wr   = (th_n != 3'd0) && !tx_pos[11];
wire [9:0] t_wa   = {tx_slot, tx_pos[10:2]};
always @(posedge clk) begin
    if (t_wr) case (tx_pos[1:0])
        2'd0: txm0[t_wa] <= th_q[31:24];
        2'd1: txm1[t_wa] <= th_q[31:24];
        2'd2: txm2[t_wa] <= th_q[31:24];
        default: txm3[t_wa] <= th_q[31:24];
    endcase
end

/* ================= receive ================= */
/* rx slots: 4 x 2 KB as four byte lanes of 2048 entries ({slot, word}) */
reg [7:0]  rxm0 [0:2047];
reg [7:0]  rxm1 [0:2047];
reg [7:0]  rxm2 [0:2047];
reg [7:0]  rxm3 [0:2047];
reg [63:0] fifo;                     /* left-justified bytes ready for the channel */
reg [3:0]  fifo_n;
reg        r_act;                    /* a frame is being streamed */
reg [9:0]  r_fw;                     /* next stream word to fetch */
reg        r_pend;                   /* a word read is in flight */
reg [9:0]  r_pw;                     /* the word in flight */
reg        r_first;                  /* no byte of this frame taken yet */
wire [1:0] r_slot = rx_get[1:0];
/* frame geometry, computed when the frame starts and kept in registers (timing: these
   used to feed rx_eof -> the DBDMA channel pick in the same clock) */
wire [10:0] s_len  = (r_slot == 2'd0) ? rxlen0 : (r_slot == 2'd1) ? rxlen1 :
                     (r_slot == 2'd2) ? rxlen2 : rxlen3;
wire [11:0] s_dlen = {1'b0, s_len} + (rxcfg[8] ? 12'd4 : 12'd0);  /* data + FCS */
wire [11:0] s_tot  = s_dlen + 12'd2;                               /* + status */
reg  [10:0] r_len;
reg  [11:0] r_dlen, r_tot;
reg  [9:0]  r_nw;                                                  /* stream words */
reg         rx_rdy;                                                /* registered readiness */
wire        r_done_fetch = (r_fw == r_nw);
wire        rx_avail = (rx_put != rx_get);

reg [7:0]  rq0, rq1, rq2, rq3;
always @(posedge clk) begin
    rq0 <= rxm0[{r_slot, r_fw[8:0]}];
    rq1 <= rxm1[{r_slot, r_fw[8:0]}];
    rq2 <= rxm2[{r_slot, r_fw[8:0]}];
    rq3 <= rxm3[{r_slot, r_fw[8:0]}];
end

/* stream byte i of the frame: data, FCS zeros, status (big-endian) */
function [7:0] sbyte(input [11:0] i, input [7:0] d, input [11:0] len, input [11:0] dlen);
    if (i < len)                   sbyte = d;
    else if (i < dlen)             sbyte = 8'h00;
    else if (i == dlen)            sbyte = {4'h0, dlen[11:8]};       /* status[15:8]: abort 0 */
    else                           sbyte = dlen[7:0];
endfunction

wire [11:0] pb0 = {r_pw, 2'b00};
wire [31:0] r_word = {sbyte(pb0,          rq0, {1'b0, r_len}, r_dlen),
                      sbyte(pb0 + 12'd1,  rq1, {1'b0, r_len}, r_dlen),
                      sbyte(pb0 + 12'd2,  rq2, {1'b0, r_len}, r_dlen),
                      sbyte(pb0 + 12'd3,  rq3, {1'b0, r_len}, r_dlen)};
wire [11:0] r_left = r_tot - pb0;                                   /* bytes from this word on */
wire [2:0]  r_wn   = (r_left >= 12'd4) ? 3'd4 : r_left[2:0];
/* only the word's valid bytes: the fifo is OR-merged, so bytes past the frame end must be 0
   (2026-12-02 board bug: they carried the status byte into the next frame's first bytes) */
wire [31:0] r_wmask = (r_wn == 3'd1) ? 32'hFF000000 : (r_wn == 3'd2) ? 32'hFFFF0000 :
                      (r_wn == 3'd3) ? 32'hFFFFFF00 : 32'hFFFFFFFF;

assign rx_data  = fifo[63:32];
/* low on the clock a unit is being taken: the engine may pick again before it is consumed */
/* rx_rdy / rx_eof / rx_rcnt are registered from the next state (guest always block) */
assign rx_ready = rx_rdy && !rx_stb;

/* ================= host window ================= */
wire        h_rx  = (h_addr[15:13] == 3'b000);                     /* 0x0000..0x1FFF */
wire        h_tx  = (h_addr[15:12] == 4'h2);                        /* 0x2000..0x2FFF */
wire        h_reg = (h_addr[15:12] == 4'h3);
wire [10:0] h_rw  = h_addr[12:2];                                   /* rx {slot, word} */
wire [9:0]  h_tw  = h_addr[11:2];
reg  [31:0] h_rxq, h_txq;
always @(posedge clk) begin
    if (h_req && h_we && h_rx) begin
        rxm0[h_rw] <= h_wdata[7:0];
        rxm1[h_rw] <= h_wdata[15:8];
        rxm2[h_rw] <= h_wdata[23:16];
        rxm3[h_rw] <= h_wdata[31:24];
    end
    h_rxq <= {rxm3[h_rw], rxm2[h_rw], rxm1[h_rw], rxm0[h_rw]};
    h_txq <= {txm3[h_tw], txm2[h_tw], txm1[h_tw], txm0[h_tw]};
end

function [31:0] hreg(input [5:0] a);
    case (a)
        6'h00: hreg = 32'h424D4E31;
        6'h01: hreg = {30'h0, attached, link_up};
        6'h02: hreg = {16'h0, mac[47:32]};
        6'h03: hreg = mac[31:0];
        6'h04: hreg = {28'h0, tx_put};
        6'h05: hreg = {28'h0, tx_get};
        6'h06: hreg = {20'h0, txlen0};
        6'h07: hreg = {20'h0, txlen1};
        6'h08: hreg = {28'h0, rx_put};
        6'h09: hreg = {28'h0, rx_get};
        6'h0A: hreg = {21'h0, rxlen0};
        6'h0B: hreg = {21'h0, rxlen1};
        6'h0C: hreg = {21'h0, rxlen2};
        6'h0D: hreg = {21'h0, rxlen3};
        6'h10: hreg = {16'h0, rxcfg};
        6'h11: hreg = {16'h0, txcfg};
        6'h12: hreg = {madd1, madd0};
        6'h13: hreg = {16'h0, madd2};
        6'h14: hreg = {hash2, hash3};
        6'h15: hreg = {hash0, hash1};
        6'h16: hreg = c_txf;
        6'h17: hreg = c_rxf;
        6'h18: hreg = c_rxd;
        6'h19: hreg = c_txd;
        6'h1A: hreg = {intdis, stat};
        default: hreg = 32'h0;
    endcase
endfunction

reg       h_p1, h_p2;
reg [1:0] h_sel;                     /* 0 rx slot, 1 tx slot, 2 register */
reg [5:0] h_ra;

/* events from the guest side to the host-side counters */
wire tx_commit = (th_n == 3'd0) && th_last;                         /* frame complete */
wire tx_post   = tx_commit && txcfg[0] && attached && tx_free;
wire rx_take   = rx_stb && r_act;
wire [3:0] f_after = fifo_n - {1'b0, rx_nbytes};
wire rx_end    = rx_take && r_done_fetch && !r_pend && (f_after == 4'd0);
wire rx_drop   = !r_act && rx_avail && !rxcfg[0];
reg  rx_abort;                       /* RxMACEnable cleared / RXRST: drop the frame in progress */

always @(posedge clk or negedge host_rst_n) begin
    if (!host_rst_n) begin
        h_ack    <= 1'b0;
        h_rdata  <= 32'h0;
        h_p1     <= 1'b0;
        h_p2     <= 1'b0;
        h_sel    <= 2'd0;
        h_ra     <= 6'h0;
        link_up  <= 1'b0;
        attached <= 1'b0;
        mac      <= MAC_ADDR;
        tx_put   <= 4'h0;
        tx_get   <= 4'h0;
        rx_put   <= 4'h0;
        rx_get   <= 4'h0;
        txlen0   <= 12'h0;
        txlen1   <= 12'h0;
        rxlen0   <= 11'h0;
        rxlen1   <= 11'h0;
        rxlen2   <= 11'h0;
        rxlen3   <= 11'h0;
        c_txf    <= 32'h0;
        c_rxf    <= 32'h0;
        c_rxd    <= 32'h0;
        c_txd    <= 32'h0;
    end else begin
        h_ack <= 1'b0;
        h_p1  <= h_req;
        h_p2  <= h_p1;
        if (h_req) begin
            h_sel <= h_rx ? 2'd0 : h_tx ? 2'd1 : 2'd2;
            h_ra  <= h_addr[7:2];
            if (h_we && h_reg) case (h_addr[7:2])
                6'h01: begin link_up <= h_wdata[0]; attached <= h_wdata[1]; end
                6'h02: mac[47:32] <= h_wdata[15:0];
                6'h03: mac[31:0]  <= h_wdata;
                6'h05: tx_get <= h_wdata[3:0];
                6'h08: rx_put <= h_wdata[3:0];
                6'h0A: rxlen0 <= h_wdata[10:0];
                6'h0B: rxlen1 <= h_wdata[10:0];
                6'h0C: rxlen2 <= h_wdata[10:0];
                6'h0D: rxlen3 <= h_wdata[10:0];
                default: ;
            endcase
        end
        if (h_p2) begin
            h_ack   <= 1'b1;
            h_rdata <= (h_sel == 2'd0) ? h_rxq : (h_sel == 2'd1) ? h_txq : hreg(h_ra);
        end

        if (tx_post) begin
            if (tx_slot) txlen1 <= tx_pos; else txlen0 <= tx_pos;
            tx_put <= tx_put + 4'd1;
            c_txf  <= c_txf + 32'd1;
        end else if (tx_commit)
            c_txd  <= c_txd + 32'd1;
        if (rx_end) begin
            rx_get <= rx_get + 4'd1;
            c_rxf  <= c_rxf + 32'd1;
        end else if (rx_drop || rx_abort) begin
            rx_get <= rx_get + 4'd1;
            c_rxd  <= c_rxd + 32'd1;
        end
    end
end

/* ================= guest side (chipset reset) ================= */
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
        txcfg    <= 16'h0;
        rxcfg    <= 16'h0;
        madd0    <= 16'h0; madd1 <= 16'h0; madd2 <= 16'h0;
        hash0    <= 16'h0; hash1 <= 16'h0; hash2 <= 16'h0; hash3 <= 16'h0;
        srom_csr <= 4'h0;
        srom_do  <= 1'b0;
        srom_on  <= 1'b0;
        srom_n   <= 4'd0;
        srom_in  <= 8'h0;
        srom_q   <= 16'h0;
        tx_quiet <= 12'd0;
        tx_pend  <= 1'b0;
        th_q     <= 32'h0;
        th_n     <= 3'd0;
        th_last  <= 1'b0;
        tx_pos   <= 12'd0;
        fifo     <= 64'h0;
        fifo_n   <= 4'd0;
        r_act    <= 1'b0;
        r_fw     <= 10'd0;
        r_pend   <= 1'b0;
        r_pw     <= 10'd0;
        r_first  <= 1'b1;
        rx_s6    <= 1'b0;
        rx_abort <= 1'b0;
        r_len    <= 11'd0;
        r_dlen   <= 12'd0;
        r_tot    <= 12'd0;
        r_nw     <= 10'd0;
        rx_rdy   <= 1'b0;
        rx_eof   <= 1'b0;
        rx_rcnt  <= 3'd0;
    end else begin
        ack  <= 1'b0;
        p_go <= we || re;
        rx_abort <= 1'b0;
        if (we || re) begin
            p_re   <= re;
            p_idx  <= idx;
            p_size <= size;
            p_lane <= addr[1:0];
            p_hit  <= hit;
        end

        /* writes with side effects / live copies */
        if (we && (w_lo || w_hi)) case (idx)
            R_INTDIS: intdis <= merge16(intdis);
            R_TXCFG:  txcfg  <= merge16(txcfg);
            R_RXCFG:  begin
                rxcfg <= merge16(rxcfg);
                if (w_lo && !wd_lo[0] && r_act) rx_abort <= 1'b1;
            end
            R_RXRST:  if (r_act) rx_abort <= 1'b1;
            R_MADD0:  madd0 <= merge16(madd0);
            R_MADD1:  madd1 <= merge16(madd1);
            R_MADD2:  madd2 <= merge16(madd2);
            R_HASH0:  hash0 <= merge16(hash0);
            R_HASH1:  hash1 <= merge16(hash1);
            R_HASH2:  hash2 <= merge16(hash2);
            R_HASH3:  hash3 <= merge16(hash3);
            default: ;
        endcase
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
                    srom_q  <= (srom_in[6:5] == 2'b10) ? srom_word({srom_in[4:0], srom_wv[3]}, mac) : 16'h0;
                    srom_do <= 1'b0;
                    srom_n  <= 4'd8;
                end else begin                           /* data out, MSB first */
                    srom_do <= srom_q[15];
                    srom_q  <= {srom_q[14:0], 1'b0};
                end
            end
        end

        /* ---- transmit: unit -> holding register -> one byte per clock ---- */
        if (tx_stb) begin
            th_q    <= tx_data;
            th_n    <= tx_nbytes;
            th_last <= tx_last;
        end else if (th_n != 3'd0) begin
            th_q   <= {th_q[23:0], 8'h00};
            th_n   <= th_n - 3'd1;
            if (!tx_pos[11]) tx_pos <= tx_pos + 12'd1;
        end else if (th_last) begin                      /* tx_commit */
            th_last  <= 1'b0;
            tx_pos   <= 12'd0;
            tx_pend  <= 1'b1;
            tx_quiet <= 12'd0;
        end
        if (tx_pend && !tx_commit) begin
            if (tx_quiet == TXDONE_CLKS - 1) tx_pend <= 1'b0;
            tx_quiet <= tx_quiet + 12'd1;
        end

        /* ---- receive: stream the posted frame into channel 3 ---- */
        begin : rxs
            reg [63:0] f;
            reg [3:0]  n;
            reg        act, pend;
            reg [9:0]  fw;
            f = fifo; n = fifo_n; act = r_act; pend = r_pend; fw = r_fw;
            if (rx_abort) begin
                act = 1'b0; pend = 1'b0; n = 4'd0; f = 64'h0;
            end else if (!r_act) begin
                if (rx_avail && rxcfg[0]) begin
                    act = 1'b1; fw = 10'd0; pend = 1'b0; n = 4'd0; f = 64'h0;
                    r_first <= 1'b1;
                    r_len   <= s_len;
                    r_dlen  <= s_dlen;
                    r_tot   <= s_tot;
                    r_nw    <= s_tot[11:2] + {9'h0, (s_tot[1:0] != 2'd0)};
                end
            end else begin
                /* consume, then append the word that arrived (it lands behind what is left) */
                if (rx_stb) begin
                    f = f << (8 * rx_nbytes);
                    n = n - {1'b0, rx_nbytes};
                    if (r_first) rx_s6 <= 1'b0;
                    r_first <= 1'b0;
                end
                if (r_pend) begin
                    f = f | ({r_word & r_wmask, 32'h0} >> (8 * n));
                    n = n + {1'b0, r_wn};
                end
                if (rx_end) begin
                    act = 1'b0;
                    rx_s6 <= 1'b1;
                end
                pend = 1'b0;
                if (!r_pend && !r_done_fetch && fifo_n <= 4'd4) begin
                    r_pw <= r_fw;
                    fw   = r_fw + 10'd1;
                    pend = 1'b1;
                end
            end
            fifo   <= f;
            fifo_n <= n;
            r_act  <= act;
            r_pend <= pend;
            r_fw   <= fw;
            /* next-state readiness for the channel (r_nw is only stale on the start clock, when n = 0) */
            rx_rdy  <= act && ((n >= 4'd4) || (n != 4'd0 && fw == r_nw && !pend));
            rx_eof  <= act && fw == r_nw && !pend && (n != 4'd0) && (n <= 4'd4);
            rx_rcnt <= n[2:0] | {n[2], 2'b00};                 /* 1..4 */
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
                ((tx_pend && !tx_commit && tx_quiet == TXDONE_CLKS - 1) ? ST_FRAME_SENT : 16'h0) |
                (rx_end ? ST_RX_FRAME : 16'h0);
    end
end

endmodule

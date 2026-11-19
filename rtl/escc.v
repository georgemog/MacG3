/*
 * escc.v -- Zilog Z85C30 ESCC cell of Heathrow (+0x12000..+0x13FFF)
 *
 * One SCC, two register windows (DingusPPC maciotwo/escc for reference):
 *
 *   Legacy ("compatible") addressing, +0x12000:
 *     +0x0 ch B control  +0x2 ch A control  +0x4 ch B data  +0x6 ch A data
 *     +0x8 ch B enhanced +0xA ch A enhanced   (byte offset bit 0 ignored)
 *     +0x0C..+0x5F       ack, reads 0, no effect
 *     +0x60..+0xFF       fall through to the MacRISC decode below
 *   MacRISC addressing, +0x13000 (register = offset bits 7:4):
 *     +0x00 ch B control  +0x10 ch B data  +0x20 ch A control  +0x30 ch A data
 *     +0x40 ch B enhanced +0x50 ch A enhanced
 *     +0x80 LocalTalk recovery count, +0x90 start A, +0xA0 start B,
 *     +0xB0 detect A/B
 *   Both windows repeat every 0x100 bytes.
 *
 * Register access:
 *   - One register pointer shared by both channels. A control write with
 *     the pointer at 0 is WR0: bits 2:0 select the next register, command
 *     001 (bits 5:3) adds 8. The next control access (read or write) uses
 *     the pointer, which then returns to 0.
 *   - WR0 commands: 001 point high, 101 reset Tx interrupt pending; the
 *     others are accepted and ignored.
 *   - WR2 (interrupt vector) and WR9 (master interrupt control) are shared.
 *     WR9 bits 7:6: 01 channel B reset, 10 channel A reset, 11 hardware
 *     reset. Other write registers are stored per channel; WR1 (interrupt
 *     enables) is the only one with an effect besides WR9.
 *   - WR8 (control pointer 8) or a data-port write transmits.
 *   - Read registers:
 *       RR0  {0, Tx underrun 1, CTS 0, 0, DCD 0, Tx empty 1, 0, Rx avail}
 *            (= 44 idle, nothing attached; DingusPPC with no backend)
 *       RR1  07 (all sent, residue 011)
 *       RR2  ch A: WR2; ch B: WR2 with the status bits of the highest
 *            pending interrupt (WR9 bit 4 picks bits 6:4 or 3:1)
 *       RR3  ch A: interrupt pending bits; ch B: 0
 *       RR8  receive data (same as the data port)
 *       RR10 0; RR12/RR13/RR15 read back WR12/WR13/WR15
 *       RR4-7 = RR0-3, RR9 = RR13, RR11 = RR15, RR14 = RR10 (Z85C30
 *       without the extended read option)
 *
 * Transmission is instant. Channel A data writes go out on tx_char /
 * tx_valid (console). Channel A has a one-byte receive buffer loaded from
 * rx_char / rx_valid (rx_ready = empty); a data read returns it and
 * empties it. Channel B transmit is discarded and it never receives.
 *
 * Interrupts (Heathrow has one line per channel: SCC A = source 15,
 * SCC B = source 16): Rx pending = byte in the buffer and WR1 bits 4:3
 * not 00; Tx pending is set when a byte is sent with WR1 bit 1 on (the
 * buffer empties at once) and cleared by WR0 "reset Tx int pending", a
 * channel reset or WR1 bit 1 going off. irq_x = WR9 bit 3 (MIE) and a
 * pending interrupt of that channel. No external/status or special
 * receive interrupts, no DMA.
 */
`include "macg3_bus.vh"

module escc (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [23:0] addr,          /* Heathrow offset; bit 12: 0 legacy, 1 MacRISC */
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,

    output reg  [7:0]  tx_char,
    output reg         tx_valid,
    input  wire        tx_ready,

    input  wire [7:0]  rx_char,
    input  wire        rx_valid,
    output wire        rx_ready,

    output wire        irq_a,
    output wire        irq_b
);

/* ---- address decode to a MacRISC register index ---- */
localparam [3:0] R_BCMD = 4'h0, R_BDATA = 4'h1, R_ACMD = 4'h2, R_ADATA = 4'h3,
                 R_ENHB = 4'h4, R_ENHA  = 4'h5, R_REC  = 4'h8, R_STA   = 4'h9,
                 R_STB  = 4'hA, R_DET   = 4'hB;

wire legacy     = !addr[12];
wire leg_regs   = legacy && (addr[7:0] < 8'h0C);
wire leg_hole   = legacy && !leg_regs && (addr[7:0] < 8'h60);

reg [3:0] idx;
always @(*) begin
    if (leg_regs)
        case (addr[3:1])
            3'd0: idx = R_BCMD;
            3'd1: idx = R_ACMD;
            3'd2: idx = R_BDATA;
            3'd3: idx = R_ADATA;
            3'd4: idx = R_ENHB;
            default: idx = R_ENHA;
        endcase
    else
        idx = addr[7:4];
end

wire is_cmd  = (idx == R_BCMD)  || (idx == R_ACMD);
wire is_data = (idx == R_BDATA) || (idx == R_ADATA);
wire chn_a   = (idx == R_ACMD)  || (idx == R_ADATA) || (idx == R_ENHA);

/* ---- state ---- */
reg [3:0] ptr;
reg [7:0] wr_a [0:15];
reg [7:0] wr_b [0:15];
reg [7:0] wr2, wr9;
reg [7:0] enh_a, enh_b;
reg [7:0] rec_count;
reg       start_a, start_b;
reg [1:0] detect_ab;
reg [7:0] rx_buf;
reg       rx_full;
reg       txip_a, txip_b;

assign rx_ready = !rx_full;

wire rxip_a = rx_full && (wr_a[1][4:3] != 2'b00);
wire rxip_b = 1'b0;
wire mie    = wr9[3];
assign irq_a = mie && (rxip_a || txip_a);
assign irq_b = mie && (rxip_b || txip_b);

wire [7:0] rr3 = {2'b00, rxip_a, txip_a, 1'b0, rxip_b, txip_b, 1'b0};

/* RR2 status code of the highest-priority pending interrupt
   (A Rx > A Tx > A ext > B Rx > B Tx > B ext; none = 011) */
wire [2:0] vcode = rxip_a ? 3'b110 : txip_a ? 3'b100 :
                   rxip_b ? 3'b010 : txip_b ? 3'b000 : 3'b011;
wire [7:0] rr2_b = wr9[4] ? {wr2[7], vcode[0], vcode[1], vcode[2], wr2[3:0]}
                          : {wr2[7:4], vcode, wr2[0]};

function [7:0] rr(input [3:0] n, input a, input full, input txe,
                  input [7:0] w12, input [7:0] w13, input [7:0] w15);
    case (n)
        4'd0, 4'd4:   rr = {5'b01000, txe, 1'b0, full};
        4'd1, 4'd5:   rr = 8'h07;
        4'd2, 4'd6:   rr = a ? wr2 : rr2_b;
        4'd3, 4'd7:   rr = a ? rr3 : 8'h00;
        4'd12:        rr = w12;
        4'd13, 4'd9:  rr = w13;
        4'd15, 4'd11: rr = w15;
        default:      rr = 8'h00;     /* RR10, RR14; RR8 handled by caller */
    endcase
endfunction

/* channel reset (WR9 reset command or hardware reset), DingusPPC values */
task ch_reset_a;
    begin
        wr_a[1]  <= wr_a[1] & 8'h24;
        wr_a[3]  <= wr_a[3] & 8'hFE;
        wr_a[4]  <= wr_a[4] | 8'h04;
        wr_a[5]  <= wr_a[5] & 8'h61;
        wr_a[15] <= 8'hF8;
        txip_a   <= 1'b0;
    end
endtask
task ch_reset_b;
    begin
        wr_b[1]  <= wr_b[1] & 8'h24;
        wr_b[3]  <= wr_b[3] & 8'hFE;
        wr_b[4]  <= wr_b[4] | 8'h04;
        wr_b[5]  <= wr_b[5] & 8'h61;
        wr_b[15] <= 8'hF8;
        txip_b   <= 1'b0;
    end
endtask

/* transmit one byte on a channel */
task send(input a, input [7:0] b);
    begin
        if (a) begin
            if (tx_ready) begin
                tx_char  <= b;
                tx_valid <= 1'b1;
            end
            if (wr_a[1][1]) txip_a <= 1'b1;
        end else if (wr_b[1][1])
            txip_b <= 1'b1;
    end
endtask

wire [3:0] rd_ptr = ptr;
wire [7:0] wb = wdata[7:0];

integer i;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rdata     <= 32'h0;
        ack       <= 1'b0;
        tx_char   <= 8'h0;
        tx_valid  <= 1'b0;
        ptr       <= 4'h0;
        wr2       <= 8'h0;
        wr9       <= 8'h0;
        enh_a     <= 8'h0;
        enh_b     <= 8'h0;
        rec_count <= 8'h0;
        start_a   <= 1'b0;
        start_b   <= 1'b0;
        detect_ab <= 2'b0;
        rx_buf    <= 8'h0;
        rx_full   <= 1'b0;
        txip_a    <= 1'b0;
        txip_b    <= 1'b0;
        for (i = 0; i < 16; i = i + 1) begin wr_a[i] <= 8'h0; wr_b[i] <= 8'h0; end
        wr_a[4]  <= 8'h04; wr_b[4]  <= 8'h04;
        wr_a[11] <= 8'h08; wr_b[11] <= 8'h08;
        wr_a[14] <= 8'h20; wr_b[14] <= 8'h20;
        wr_a[15] <= 8'hF8; wr_b[15] <= 8'hF8;
    end else begin
        ack      <= 1'b0;
        tx_valid <= 1'b0;

        if (rx_valid && !rx_full) begin
            rx_buf  <= rx_char;
            rx_full <= 1'b1;
        end

        if (we || re) begin
            ack   <= 1'b1;
            rdata <= 32'h0;
            if (leg_hole) begin
                /* legacy +0x0C..+0x5F: nothing there */
            end else if (is_data) begin
                if (re && chn_a) begin
                    rdata   <= {24'h0, rx_buf};
                    rx_full <= 1'b0;
                end
                if (we) send(chn_a, wb);
            end else if (is_cmd) begin
                if (re) begin
                    if (rd_ptr == 4'd8) begin
                        if (chn_a) begin
                            rdata   <= {24'h0, rx_buf};
                            rx_full <= 1'b0;
                        end
                    end else
                        rdata <= {24'h0, chn_a ? rr(rd_ptr, 1'b1, rx_full, tx_ready, wr_a[12], wr_a[13], wr_a[15])
                                               : rr(rd_ptr, 1'b0, 1'b0,    1'b1,     wr_b[12], wr_b[13], wr_b[15])};
                    ptr <= 4'h0;
                end else if (ptr == 4'h0) begin
                    /* WR0 */
                    ptr <= {wb[5:3] == 3'b001, wb[2:0]};
                    if (wb[5:3] == 3'b101) begin
                        if (chn_a) txip_a <= 1'b0; else txip_b <= 1'b0;
                    end
                end else begin
                    ptr <= 4'h0;
                    case (ptr)
                        4'd2: wr2 <= wb;
                        4'd8: send(chn_a, wb);
                        4'd9: begin
                            case (wb[7:6])
                                2'b01: ch_reset_b;
                                2'b10: ch_reset_a;
                                2'b11: begin
                                    ch_reset_a;
                                    ch_reset_b;
                                    wr_a[10] <= 8'h00; wr_b[10] <= 8'h00;
                                    wr_a[11] <= 8'h08; wr_b[11] <= 8'h08;
                                    wr_a[14] <= 8'h20; wr_b[14] <= 8'h20;
                                end
                                default: ;
                            endcase
                            wr9 <= {2'b00, wb[5:0]};
                        end
                        default: begin
                            if (chn_a) wr_a[ptr] <= wb; else wr_b[ptr] <= wb;
                            if (ptr == 4'd1 && !wb[1]) begin
                                if (chn_a) txip_a <= 1'b0; else txip_b <= 1'b0;
                            end
                        end
                    endcase
                end
            end else begin
                case (idx)
                    R_ENHB: begin if (re) rdata <= {24'h0, enh_b}; if (we) enh_b <= wb & 8'h10; end
                    R_ENHA: begin if (re) rdata <= {24'h0, enh_a}; if (we) enh_a <= wb & 8'h10; end
                    R_REC:  begin if (re) rdata <= {24'h0, rec_count}; if (we) rec_count <= wb; end
                    R_STA:  begin
                        if (re) rdata <= {31'h0, start_a};
                        if (we) begin start_a <= wb[0]; detect_ab[1] <= wb[0]; end
                    end
                    R_STB:  begin
                        if (re) rdata <= {31'h0, start_b};
                        if (we) begin start_b <= wb[0]; detect_ab[0] <= wb[0]; end
                    end
                    R_DET:  begin if (re) rdata <= {30'h0, detect_ab}; end
                    default: ;
                endcase
            end
        end
    end
end

endmodule

/*
 * macg3_uart.v -- ESCC channel A console as 8N1 serial on the MiSTer UART
 *
 * MiSTer's sys_top wires emu UART_TXD/UART_RXD to the HPS UART1, so the
 * console shows up on Linux as /dev/ttyS1 (stty -F /dev/ttyS1 115200 raw).
 * TX: 2 KB FIFO; tx_ready (FIFO not full) back-pressures the ESCC's RR0
 * Tx-empty bit. RX: one byte per stop bit into a 64-byte FIFO; the head
 * is handed to the ESCC receiver (rx_stb held until rx_ack). The ESCC
 * holds one received byte and OF echoes each key with a ~10-byte line-
 * editor sequence at the same baud rate, so without the FIFO a pasted
 * line lost characters. Bytes arriving while the FIFO is full are dropped
 * (rx_ovr pulses).
 */
module macg3_uart #(
    parameter integer CLK_HZ = 66666667,
    parameter integer BAUD   = 115200
) (
    input  wire       clk,
    input  wire       rst_n,

    input  wire [7:0] tx_char,
    input  wire       tx_stb,
    output wire       tx_ready,
    output wire       tx_empty,
    output reg        txd,

    input  wire       rxd,
    output wire [7:0] rx_char,
    output wire       rx_stb,
    input  wire       rx_ack,
    output reg        rx_ovr,
    output reg        rx_byte_stb     /* a byte with a valid stop bit was received */
);

localparam integer DIV = (CLK_HZ + BAUD / 2) / BAUD;

/* ---- TX FIFO ---- */
reg  [7:0]  fifo [0:2047];
reg  [10:0] wp, rp;
wire        empty = (wp == rp);
wire        full  = (wp + 11'd1 == rp);
assign tx_ready = !full;
assign tx_empty = empty;
reg  [7:0]  q;
always @(posedge clk) begin
    if (tx_stb && !full) fifo[wp] <= tx_char;
    q <= fifo[rp];
end

reg [15:0] tdiv;
reg [3:0]  tbit;       /* 0 idle, 1 = start, 2..9 data, 10 stop */
reg [7:0]  tsh;
reg [1:0]  tpre;       /* FIFO read latency */

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        wp <= 0; rp <= 0; txd <= 1'b1; tdiv <= 0; tbit <= 0; tsh <= 0; tpre <= 0;
    end else begin
        if (tx_stb && !full) wp <= wp + 11'd1;
        if (tbit == 4'd0) begin
            txd <= 1'b1;
            if (!empty) begin
                if (tpre == 2'd2) begin
                    tsh  <= q;
                    rp   <= rp + 11'd1;
                    tbit <= 4'd1;
                    tdiv <= DIV[15:0] - 16'd1;
                    txd  <= 1'b0;
                    tpre <= 2'd0;
                end else
                    tpre <= tpre + 2'd1;
            end
        end else if (tdiv != 16'd0)
            tdiv <= tdiv - 16'd1;
        else begin
            tdiv <= DIV[15:0] - 16'd1;
            if (tbit == 4'd10) begin
                tbit <= 4'd0;
                txd  <= 1'b1;
            end else if (tbit == 4'd9) begin
                tbit <= 4'd10;
                txd  <= 1'b1;            /* stop bit */
            end else begin
                txd  <= tsh[0];
                tsh  <= {1'b0, tsh[7:1]};
                tbit <= tbit + 4'd1;
            end
        end
    end
end

/* ---- RX ---- */
reg [2:0]  rsync;
reg [15:0] rdiv;
reg [3:0]  rbit;
reg [7:0]  rsh;
wire       rin = rsync[2];

/* RX FIFO: 64 x 8 in registers, combinational head (show-ahead) */
(* ramstyle = "logic" *) reg [7:0] rfifo [0:63];   /* async read: keep it out of block RAM */
reg  [5:0] rwp, rrp;
wire       rempty = (rwp == rrp);
wire       rfull  = (rwp + 6'd1 == rrp);
reg        rpush;
reg  [7:0] rbyte;
assign rx_char = rfifo[rrp];
assign rx_stb  = !rempty;

always @(posedge clk) if (rpush && !rfull) rfifo[rwp] <= rbyte;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rsync <= 3'b111; rdiv <= 0; rbit <= 0; rsh <= 0; rwp <= 0; rrp <= 0;
        rpush <= 1'b0; rbyte <= 8'h0; rx_ovr <= 1'b0; rx_byte_stb <= 1'b0;
    end else begin
        rsync <= {rsync[1:0], rxd};
        rpush <= 1'b0;
        rx_ovr <= 1'b0;
        rx_byte_stb <= 1'b0;
        if (rpush) begin
            if (!rfull) rwp <= rwp + 6'd1;
            else rx_ovr <= 1'b1;
        end
        if (!rempty && rx_ack) rrp <= rrp + 6'd1;
        if (rbit == 4'd0) begin
            if (!rin) begin                       /* start edge: sample mid-bit */
                rbit <= 4'd1;
                rdiv <= DIV[15:0] / 16'd2;
            end
        end else if (rdiv != 16'd0)
            rdiv <= rdiv - 16'd1;
        else begin
            rdiv <= DIV[15:0] - 16'd1;
            if (rbit == 4'd1) begin
                rbit <= rin ? 4'd0 : 4'd2;        /* false start */
            end else if (rbit == 4'd10) begin
                rbit <= 4'd0;
                if (rin) begin              /* valid stop bit */
                    rbyte <= rsh;
                    rpush <= 1'b1;
                    rx_byte_stb <= 1'b1;
                end
            end else begin
                rsh  <= {rin, rsh[7:1]};
                rbit <= rbit + 4'd1;
            end
        end
    end
end

endmodule

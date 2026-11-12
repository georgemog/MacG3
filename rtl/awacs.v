/*
 * awacs.v -- AWACS sound codec interface (Heathrow +0x14000)
 *
 * The AWACS codec sits behind a Heathrow control/status register pair.
 * The ROM:
 *   1. Reads status at +0x14020 (codec ready check)
 *   2. Writes codec control at +0x14010 (send a codec command)
 *   3. Polls +0x14010 waiting for the BUSY bit to clear
 *
 * AWACS control register layout (all PPC significance):
 *   +0x14000  AWACS_SOUND_CTRL    sound control DMA mode
 *   +0x14010  AWACS_CODEC_CTRL    codec command register
 *             [23:22] = output mux
 *             [21]    = busy (1=command pending, ROM polls this)
 *             [19:12] = codec data
 *             [11: 8] = codec address
 *             [7:0]   = codec write strobe/misc
 *   +0x14014  ?
 *   +0x14020  AWACS_CODEC_STATUS  codec status (read)
 *             [25:22] = status bits (phase 2: return 0 = ready)
 *
 * Phase 2: implement just enough to prevent the ROM from spinning:
 *   - CODEC_CTRL: accept writes; BUSY bit clears after ~4 clocks.
 *   - CODEC_STATUS: always returns 0 (codec ready, no errors).
 *   - SOUND_CTRL: read/write register, no effect.
 */
module awacs (
    input  wire        clk,
    input  wire        rst_n,

    /* bus slave; addr is offset from heathrow BAR (so we see +0x14000..) */
    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack
);

reg [31:0] sound_ctrl;
reg [31:0] codec_ctrl;    /* bit 21 = busy */
reg [3:0]  busy_cnt;      /* countdown to clear busy */

localparam BUSY_CYCLES = 4'd4;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        sound_ctrl <= 32'h0;
        codec_ctrl <= 32'h0;
        busy_cnt   <= 4'h0;
        rdata      <= 32'h0;
        ack        <= 1'b0;
    end else begin
        ack <= 1'b0;

        /* Auto-clear busy bit after BUSY_CYCLES clocks */
        if (busy_cnt != 4'h0) begin
            busy_cnt <= busy_cnt - 4'h1;
            if (busy_cnt == 4'h1)
                codec_ctrl[21] <= 1'b0;  /* bit 21 = busy */
        end

        if (we || re) begin
            ack <= 1'b1;
            case (addr[7:0])
                8'h00: begin  /* SOUND_CTRL (+0x14000) */
                    if (re) rdata <= sound_ctrl;
                    if (we) sound_ctrl <= wdata;
                end
                8'h10: begin  /* CODEC_CTRL (+0x14010) */
                    if (re) rdata <= codec_ctrl;
                    if (we) begin
                        codec_ctrl <= wdata | 32'h00200000; /* set busy */
                        busy_cnt   <= BUSY_CYCLES;
                    end
                end
                8'h14: begin  /* +0x14014: ignore */
                    if (re) rdata <= 32'h0;
                end
                8'h20: begin  /* CODEC_STATUS (+0x14020) */
                    /* return 0: codec ready, no errors */
                    if (re) rdata <= 32'h0;
                end
                default: begin
                    if (re) rdata <= 32'h0;
                end
            endcase
        end
    end
end

endmodule

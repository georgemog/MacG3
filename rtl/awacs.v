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
 *   +0x14050  AWACS_FRAME_COUNT   output frame counter (Screamer; DingusPPC
 *             AWAC_FRAME_COUNT): 32-bit, little-endian like the others (the
 *             CPU sees it byte-swapped), read/write; counts every sample frame
 *             the output DMA delivers to the codec (audio_stb). Mac OS 9.2.2's
 *             sound-out DBDMA program reads it with a key-6 LOAD_QUAD from
 *             F3014050 at each start (Heathrow serves DBDMA accesses inside
 *             its window from the register bus). DingusPPC stores it and never
 *             advances it.
 *
 * Values below are as the CPU loads/stores them (PPC significance).
 *   - CODEC_STATUS = 0x00314000: Screamer (rev 3), Crystal (maker 1),
 *     "valid data" 0x40. POST reads it at fff042e0 and only then programs
 *     the codec and the TDA7433 over I2C (P2-3 diff against DingusPPC, whose
 *     Gossamer has a Screamer; with 0 the ROM skipped sound init entirely).
 *   - CODEC_CTRL: reads back what was written; the busy bit (0x01000000)
 *     clears after BUSY_CYCLES clocks (DingusPPC: never busy).
 *   - SOUND_CTRL: read/write; bits 10:8 of the LE register (bus bits
 *     18:16) select the sample rate: 0..7 = 44100, 29400, 22050, 17640,
 *     14700, 11025, 8820, 7350 Hz (Screamer). POST writes 11020000
 *     (22050 Hz) before it starts the chime.
 *
 * Output DMA (DBDMA channel 8): dma_ready asks for data once per sample
 * frame (rate above, at the 66.82 MHz bus clock); each dma_stb delivers
 * dma_nbytes bytes left-justified in dma_data. Frames are 16-bit big-
 * endian stereo, left first; a complete frame appears on audio_l/audio_r
 * with a one-clock audio_stb. No data in time = the previous frame repeats
 * on the output (underrun), nothing is caught up.
 *
 * Input DMA (DBDMA channel 9): no capture source is modelled, but the codec
 * still delivers one 4-byte frame of silence per sample period, as the real
 * chip does with nothing plugged in. in_ready holds while frame bytes are
 * owed (at most two frames banked); each in_stb takes in_nbytes of them.
 * Without this an INPUT_MORE never completes, so a channel program that
 * stops on a branch-on-S0 never stops (Mac OS 9.2.2's sound input driver
 * spins on ACTIVE, docs/debug_922_crash.md section 11).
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
    output reg         ack,

    /* output DMA (DBDMA channel 8) */
    output reg         dma_ready,
    input  wire        dma_stb,
    input  wire [31:0] dma_data,
    input  wire [2:0]  dma_nbytes,

    /* input DMA (DBDMA channel 9): silence */
    output wire        in_ready,
    input  wire        in_stb,
    input  wire [2:0]  in_nbytes,
    output wire [31:0] in_data,

    /* audio out */
    output reg  [15:0] audio_l,
    output reg  [15:0] audio_r,
    output reg         audio_stb,
    output wire [2:0]  audio_rate
);

reg [31:0] sound_ctrl;
reg [31:0] codec_ctrl;    /* bit 24 = busy */
reg [3:0]  busy_cnt;      /* countdown to clear busy */
reg [31:0] frames;        /* FRAME_COUNT, host (LE register) order */
wire [31:0] wdata_sw = {wdata[7:0], wdata[15:8], wdata[23:16], wdata[31:24]};

localparam BUSY_CYCLES = 4'd4;

/* sample frame period in bus clocks (66.82 MHz / rate) */
assign audio_rate = sound_ctrl[18:16];
reg [13:0] period;
always @* begin
    case (audio_rate)
        3'd0: period = 14'd1515;   /* 44100 */
        3'd1: period = 14'd2273;   /* 29400 */
        3'd2: period = 14'd3030;   /* 22050 */
        3'd3: period = 14'd3788;   /* 17640 */
        3'd4: period = 14'd4545;   /* 14700 */
        3'd5: period = 14'd6061;   /* 11025 */
        3'd6: period = 14'd7576;   /*  8820 */
        default: period = 14'd9091; /* 7350 */
    endcase
end
reg [13:0] frame_cnt;
reg [31:0] acc;                 /* frame being assembled, left-justified */
reg [2:0]  acc_n;
wire [3:0] acc_tot = {1'b0, acc_n} + {1'b0, dma_nbytes};

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        frame_cnt <= 14'd0;
        dma_ready <= 1'b0;
        acc       <= 32'h0;
        acc_n     <= 3'd0;
        audio_l   <= 16'h0;
        audio_r   <= 16'h0;
        audio_stb <= 1'b0;
    end else begin
        audio_stb <= 1'b0;
        if (frame_cnt == 14'd0) begin
            frame_cnt <= period - 14'd1;
            dma_ready <= 1'b1;
        end else
            frame_cnt <= frame_cnt - 14'd1;
        if (dma_stb) begin
            if (acc_tot >= 4'd4) begin
                {audio_l, audio_r} <= acc | (dma_data >> (8 * acc_n));
                audio_stb <= 1'b1;
                dma_ready <= 1'b0;
                acc       <= dma_data << (8 * (3'd4 - acc_n));
                acc_n     <= acc_tot[2:0] - 3'd4;
            end else begin
                acc   <= acc | (dma_data >> (8 * acc_n));
                acc_n <= acc_tot[2:0];
            end
        end
    end
end

/* capture side: 4 bytes of silence owed per frame, at most 8 banked */
reg [3:0] in_owed;
assign in_ready = (in_owed != 4'd0);
assign in_data  = 32'h0;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n)
        in_owed <= 4'd0;
    else begin : cap
        reg [4:0] o;
        o = {1'b0, in_owed};
        if (in_stb) o = (o > {2'b0, in_nbytes}) ? o - {2'b0, in_nbytes} : 5'd0;
        if (frame_cnt == 14'd0) o = (o + 5'd4 > 5'd8) ? 5'd8 : o + 5'd4;
        in_owed <= o[3:0];
    end
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        sound_ctrl <= 32'h0;
        codec_ctrl <= 32'h0;
        busy_cnt   <= 4'h0;
        frames     <= 32'h0;
        rdata      <= 32'h0;
        ack        <= 1'b0;
    end else begin
        ack <= 1'b0;
        if (audio_stb) frames <= frames + 32'd1;

        /* Auto-clear busy bit after BUSY_CYCLES clocks */
        if (busy_cnt != 4'h0) begin
            busy_cnt <= busy_cnt - 4'h1;
            if (busy_cnt == 4'h1)
                codec_ctrl[24] <= 1'b0;  /* bit 24 = busy */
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
                        codec_ctrl <= wdata;
                        busy_cnt   <= BUSY_CYCLES;
                    end
                end
                8'h14: begin  /* +0x14014: ignore */
                    if (re) rdata <= 32'h0;
                end
                8'h20: begin  /* CODEC_STATUS (+0x14020) */
                    if (re) rdata <= 32'h00314000;   /* Screamer, Crystal, valid */
                end
                8'h50: begin  /* FRAME_COUNT (+0x14050), LE register */
                    if (re) rdata <= {frames[7:0], frames[15:8], frames[23:16], frames[31:24]};
                    if (we) frames <= wdata_sw;
                end
                default: begin
                    if (re) rdata <= 32'h0;
                end
            endcase
        end
    end
end

endmodule

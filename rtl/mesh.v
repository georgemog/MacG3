/*
 * mesh.v -- MESH SCSI cell of Heathrow (+0x10000), one hard disk target
 *
 * The MESH sequencer as the Mac OS SCSI Manager drives it, with two targets
 * (scsi_disk.v): a hard disk at SCSI ID TGT_ID and a CD-ROM at CD_ID, each
 * present when the host has an image for it; every other ID times out on
 * selection as before.
 *
 * Registers (byte wide, one per 16 bytes; offsets from +0x10000):
 *   0x00 count lo   0x10 count hi   0x20 FIFO       0x30 sequence
 *   0x40 bus stat0  0x50 bus stat1  0x60 FIFO count 0x70 exception
 *   0x80 error      0x90 int mask   0xA0 interrupt  0xB0 source ID
 *   0xC0 dest ID    0xD0 sync parms 0xE0 MESH ID    0xF0 sel timeout
 *
 * Sequencer (low nibble of a sequence write; bit 7 = DMA, bit 5 = ATN for
 * Select):
 *   ResetMesh (0xE)   reset state, CMD_DONE (the target stays connected)
 *   Arbitrate (0x1)   always won, CMD_DONE
 *   Select    (0x2)   TGT_ID with a disk: target connects after SEL_OK
 *                     clocks, CMD_DONE (ATN -> MESSAGE OUT phase); otherwise
 *                     SEL_TIMEOUT exception after SEL_DELAY clocks
 *   Command (3), MessageOut (7), DataOut (5): count bytes from the FIFO
 *                     (CPU writes, or the DBDMA for DMA DataOut) go to the
 *                     target; CMD_DONE once all are taken
 *   DataIn (6):       count bytes (0 = 65536) from the target into the
 *                     16-byte FIFO (PIO; CMD_DONE when the count is done and
 *                     the FIFO drained) or to DBDMA channel 0 (DMA; CMD_DONE
 *                     when the DBDMA has taken them all)
 *   Status (4), MessageIn (8): count bytes (0 = 1, as DingusPPC) into the FIFO, CMD_DONE;
 *                     after MessageIn the initiator holds ACK
 *   BusFree (0x9)     target in MESSAGE IN (ACK held or not): it disconnects,
 *                     CMD_DONE; target still connected otherwise: PHASE_MM
 *                     exception (INT_EXCEPTION only); bus free: CMD_DONE
 *   Ena/DisReselect (0xC/0xD) CMD_DONE; Ena/DisParity, NoOp: nothing;
 *   FlushFIFO (0xF)   empties the FIFO
 *   a phase command whose phase the target is not in (or no target):
 *                     PHASE_MM exception, INT_EXCEPTION | CMD_DONE
 * Count registers read the bytes still to move. Bus status 0 reads the
 * target's REQ (DATA IN/OUT, STATUS, MESSAGE OUT), ACK held after a
 * message, ATN and the phase lines while connected; bus status 1 adds BSY.
 * Writing RST in bus status 1 resets the target. Writing 1s to the
 * interrupt register clears those bits; irq = any (interrupt & int mask),
 * to Heathrow PIC source 12. MESH ID 4 = the MESH cell in Heathrow.
 * DBDMA channel 0 status bits (dma_s, S7..S5): S5 = command in progress
 * (CMD_DONE clear), S6 = no exception, S7 = no error, from the raw
 * interrupt register (not the mask). Mac OS X's AppleMesh drives MESH from a
 * DBDMA channel program: STORE_QUADs into these registers, then "wait while
 * S5" and "branch to the error exit unless S6 & S7" (its gDescriptorList,
 * read from the 10.1 kext; polarity follows from that program). S6/S7 may
 * be swapped on the real chip; the program tests them only together.
 * Behaviour follows DingusPPC's MeshController / ScsiBusController and the
 * MMIO trace of its pmg3dt run with a disk on MESH (reference only,
 * nothing copied).
 */
`include "macg3_bus.vh"

module mesh #(
    parameter [15:0] SEL_DELAY = 16'd4096,  /* bus clocks, ~61 us at 66.8 MHz */
    parameter [15:0] SEL_OK    = 16'd64,
    parameter [2:0]  TGT_ID    = 3'd0,  /* hard disk */
    parameter [2:0]  CD_ID     = 3'd3   /* CD-ROM */
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,
    output wire        irq,
    output wire [7:0]  dma_s,      /* DBDMA channel 0 status S7..S0 (S7..S5 driven) */

    /* DBDMA channel 0 device stream */
    output wire        dma_ready,
    input  wire        dma_stb,
    input  wire [31:0] dma_wdata,
    input  wire [2:0]  dma_nbytes,
    output wire [31:0] dma_rdata,

    /* block device for the target (see ata.v / scsi_disk.v) */
    input  wire        disk_present,
    input  wire [31:0] disk_size,
    input  wire        disk_wp,
    output wire        blk_req,
    output wire        blk_write,
    output wire [31:0] blk_lba,
    output wire [4:0]  blk_cnt,
    input  wire        blk_ack,
    input  wire [11:0] blk_buf_addr,
    input  wire [15:0] blk_buf_wdata,
    input  wire        blk_buf_we,
    output wire [15:0] blk_buf_rdata,

    /* block device for the CD-ROM target (2048-byte blocks = 4 sectors) */
    input  wire        cd_present,
    input  wire [31:0] cd_size,
    output wire        cd_req,
    output wire        cd_write,
    output wire [31:0] cd_lba,
    output wire [4:0]  cd_cnt,
    input  wire        cd_ack,
    input  wire [11:0] cd_buf_addr,
    input  wire [15:0] cd_buf_wdata,
    input  wire        cd_buf_we,
    output wire [15:0] cd_buf_rdata
);

localparam [7:0] INT_CMD_DONE = 8'h01, INT_EXCEPTION = 8'h02, INT_ERROR = 8'h04;
localparam [7:0] EXC_SEL_TO = 8'h01, EXC_PHASE_MM = 8'h02;
localparam [2:0] PH_DOUT = 3'b000, PH_DIN = 3'b001, PH_CMD = 3'b010, PH_STAT = 3'b011,
                 PH_MSGOUT = 3'b110, PH_MSGIN = 3'b111;

reg [7:0]  seq, bs0, bs1, exc, int_mask, int_stat, src_id, dst_id, sync, sel_to;
reg [15:0] sel_timer, selok_timer;
reg [16:0] cnt;                    /* count register: bytes still to move (live) */
reg        act;                    /* phase command in progress */
reg [3:0]  kind;
reg        kdma;
reg        ack_held, atn;
reg [7:0]  fifo [0:15];
reg [4:0]  fcnt;
/* DMA in queue (target -> DBDMA) and out queue (DBDMA -> target) */
reg [63:0] dq;
reg [3:0]  dqn;
reg [17:0] dacc;                   /* DMA out: bytes the DBDMA may still hand over */

wire [7:0] wb  = wdata[7:0];
wire [3:0] reg_sel = addr[7:4];

/* targets: 0 = hard disk (TGT_ID), 1 = CD-ROM (CD_ID); one connected at a time.
   tsel picks the one being selected / connected; the t_* signals are the
   connected target's. */
reg         tsel;
wire        t0_conn, t0_in_ready, t0_out_valid, t1_conn, t1_in_ready, t1_out_valid;
wire [2:0]  t0_phase, t1_phase;
wire [7:0]  t0_out_data, t1_out_data;
wire        t_conn      = tsel ? t1_conn      : t0_conn;
wire        t_in_ready  = tsel ? t1_in_ready  : t0_in_ready;
wire        t_out_valid = tsel ? t1_out_valid : t0_out_valid;
wire [2:0]  t_phase     = tsel ? t1_phase     : t0_phase;
wire [7:0]  t_out_data  = tsel ? t1_out_data  : t0_out_data;
reg         t_sel, t_sel_atn, t_reset, t_release, t_in_wr, t_in_last, t_out_rd;
reg  [7:0]  t_in_data;

wire        cd_on_bus;                 /* CD drive answers selection (disc in, or had one: scsi_disk.v) */
scsi_disk #(.IS_CD(1)) u_cd (
    .clk          (clk),
    .rst_n        (rst_n),
    .disk_present (cd_present),
    .disk_size    (cd_size),
    .disk_wp      (1'b1),
    .sel          (t_sel && tsel),
    .sel_atn      (t_sel_atn),
    .bus_reset    (t_reset),
    .release_bus  (t_release && tsel),
    .connected    (t1_conn),
    .phase        (t1_phase),
    .on_bus       (cd_on_bus),
    .sense_key    (),
    .in_ready     (t1_in_ready),
    .in_wr        (t_in_wr && tsel),
    .in_data      (t_in_data),
    .in_last      (t_in_last),
    .out_valid    (t1_out_valid),
    .out_data     (t1_out_data),
    .out_rd       (t_out_rd && tsel),
    .blk_req      (cd_req),
    .blk_write    (cd_write),
    .blk_lba      (cd_lba),
    .blk_cnt      (cd_cnt),
    .blk_ack      (cd_ack),
    .blk_buf_addr (cd_buf_addr),
    .blk_buf_wdata(cd_buf_wdata),
    .blk_buf_we   (cd_buf_we),
    .blk_buf_rdata(cd_buf_rdata)
);

scsi_disk u_disk (
    .clk          (clk),
    .rst_n        (rst_n),
    .disk_present (disk_present),
    .disk_size    (disk_size),
    .disk_wp      (disk_wp),
    .sel          (t_sel && !tsel),
    .sel_atn      (t_sel_atn),
    .bus_reset    (t_reset),
    .release_bus  (t_release && !tsel),
    .connected    (t0_conn),
    .phase        (t0_phase),
    .on_bus       (),
    .sense_key    (),
    .in_ready     (t0_in_ready),
    .in_wr        (t_in_wr && !tsel),
    .in_data      (t_in_data),
    .in_last      (t_in_last),
    .out_valid    (t0_out_valid),
    .out_data     (t0_out_data),
    .out_rd       (t_out_rd && !tsel),
    .blk_req      (blk_req),
    .blk_write    (blk_write),
    .blk_lba      (blk_lba),
    .blk_cnt      (blk_cnt),
    .blk_ack      (blk_ack),
    .blk_buf_addr (blk_buf_addr),
    .blk_buf_wdata(blk_buf_wdata),
    .blk_buf_we   (blk_buf_we),
    .blk_buf_rdata(blk_buf_rdata)
);

function [2:0] want_phase(input [3:0] k);
    case (k)
        4'h3: want_phase = PH_CMD;
        4'h4: want_phase = PH_STAT;
        4'h5: want_phase = PH_DOUT;
        4'h6: want_phase = PH_DIN;
        4'h7: want_phase = PH_MSGOUT;
        default: want_phase = PH_MSGIN;
    endcase
endfunction

wire k_out  = kind == 4'h3 || kind == 4'h5 || kind == 4'h7;      /* initiator -> target */
wire on_ph  = t_conn && t_phase == want_phase(kind);
wire dma_in_act  = act && kdma && kind == 4'h6;
wire dma_out_act = act && kdma && kind == 4'h5;
wire t_req  = t_conn && (t_phase == PH_DIN || t_phase == PH_DOUT || t_phase == PH_STAT || t_phase == PH_MSGOUT);
wire [7:0] bs0_rd = t_conn ? {2'b00, t_req, ack_held, atn | bs0[3], t_phase} : bs0;
wire [7:0] bs1_rd = (bs1 & 8'hA0) | (t_conn ? 8'h40 : 8'h00);

assign dma_rdata = dq[63:32];
assign dma_ready = !dma_stb &&
    ((dma_in_act && (dqn >= 4'd4 || (dqn != 4'd0 && cnt == 17'h0))) ||
     (dma_out_act && dacc != 18'h0 && fcnt <= 5'd12));

reg [63:0] q;
reg [3:0]  qn;
reg [4:0]  fc;
reg        pop_cpu;
reg [7:0]  ist_set, exc_set;     /* int_stat / exc bits set by the engine this clock */
integer    i;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rdata      <= 32'h0;
        ack        <= 1'b0;
        seq        <= 8'h0;
        bs0        <= 8'h0;
        bs1        <= 8'h0;
        exc        <= 8'h0;
        int_mask   <= 8'h0;
        int_stat   <= 8'h0;
        src_id     <= 8'd7;
        dst_id     <= 8'h0;
        sync       <= 8'h02;
        sel_to     <= 8'h0;
        sel_timer  <= 16'h0;
        selok_timer <= 16'h0;
        cnt        <= 17'h0;
        act        <= 1'b0;
        kind       <= 4'h0;
        kdma       <= 1'b0;
        ack_held   <= 1'b0;
        atn        <= 1'b0;
        fcnt       <= 5'h0;
        dq         <= 64'h0;
        dqn        <= 4'h0;
        dacc       <= 18'h0;
        tsel <= 1'b0;
        t_sel <= 1'b0; t_sel_atn <= 1'b0; t_reset <= 1'b0; t_release <= 1'b0;
        t_in_wr <= 1'b0; t_in_last <= 1'b0; t_out_rd <= 1'b0; t_in_data <= 8'h0;
    end else begin
        ack       <= 1'b0;
        t_sel     <= 1'b0;
        t_reset   <= 1'b0;
        t_release <= 1'b0;
        t_in_wr   <= 1'b0;
        t_in_last <= 1'b0;
        t_out_rd  <= 1'b0;
        fc = fcnt;
        pop_cpu = 1'b0;
        /* engine sets of this clock, so an InterruptStatus ack write in the
           same clock clears only the bits it saw (set wins; see 0xA below) */
        ist_set = 8'h0; exc_set = 8'h0;

        /* selection */
        if (sel_timer != 16'h0) begin
            sel_timer <= sel_timer - 16'h1;
            if (sel_timer == 16'h1) begin
                exc      <= exc | EXC_SEL_TO;
                int_stat <= int_stat | INT_EXCEPTION | INT_CMD_DONE;
                exc_set = exc_set | EXC_SEL_TO; ist_set = ist_set | INT_EXCEPTION | INT_CMD_DONE;
            end
        end
        if (selok_timer != 16'h0) begin
            selok_timer <= selok_timer - 16'h1;
            if (selok_timer == 16'h1) begin
                t_sel    <= 1'b1;
                int_stat <= int_stat | INT_CMD_DONE;
                ist_set = ist_set | INT_CMD_DONE;
            end
        end

        /* ---------- data movement (one byte per clock each way) ---------- */
        q = dq; qn = dqn;
        if (dma_in_act && dma_stb) begin
            q  = q << (8 * dma_nbytes);
            qn = qn - {1'b0, dma_nbytes};
        end
        if (act && !k_out && on_ph && cnt != 17'h0 && t_out_valid && !t_out_rd) begin
            if (kdma) begin
                if (qn <= 4'd7) begin
                    q  = q | ({t_out_data, 56'h0} >> (8 * qn));
                    qn = qn + 4'd1;
                    t_out_rd <= 1'b1;
                    cnt <= cnt - 17'h1;
                end
            end else if (fc != 5'd16) begin
                fifo[fc[3:0]] <= t_out_data;
                fc = fc + 5'h1;
                t_out_rd <= 1'b1;
                cnt <= cnt - 17'h1;
            end
        end
        dq <= q; dqn <= qn;

        /* DMA out: DBDMA bytes into the FIFO */
        if (dma_out_act && dma_stb) begin
            for (i = 0; i < 4; i = i + 1)
                if (i < dma_nbytes) fifo[fc[3:0] + i] <= dma_wdata[31 - 8 * i -: 8];
            fc   = fc + {2'b00, dma_nbytes};
            dacc <= dacc - {15'h0, dma_nbytes};
        end

        /* FIFO -> target (Command, MessageOut, DataOut) */
        if (act && k_out && on_ph && cnt != 17'h0 && fcnt != 5'h0 && t_in_ready && !t_in_wr) begin
            t_in_wr   <= 1'b1;
            t_in_data <= fifo[0];
            t_in_last <= cnt == 17'h1;
            cnt       <= cnt - 17'h1;
            pop_cpu   = 1'b1;
            if (kind == 4'h7 && cnt == 17'h1) atn <= 1'b0;
        end

        /* completion */
        if (act) begin
            if (!t_conn || (t_phase != want_phase(kind) && cnt != 17'h0 && !(k_out && t_in_wr))) begin
                if (!(t_out_rd || t_in_wr)) begin
                    exc      <= exc | EXC_PHASE_MM;
                    int_stat <= int_stat | INT_EXCEPTION | INT_CMD_DONE;
                    exc_set = exc_set | EXC_PHASE_MM; ist_set = ist_set | INT_EXCEPTION | INT_CMD_DONE;
                    act      <= 1'b0;
                end
            end else if (cnt == 17'h0 && !t_out_rd && !t_in_wr) begin
                if (k_out || kind == 4'h4 || kind == 4'h8 ||
                    (kind == 4'h6 && (kdma ? dqn == 4'h0 : fcnt == 5'h0))) begin
                    int_stat <= int_stat | INT_CMD_DONE;
                    ist_set = ist_set | INT_CMD_DONE;
                    act      <= 1'b0;
                    if (kind == 4'h8) ack_held <= 1'b1;
                end
            end
        end

        if (we || re) begin
            ack <= 1'b1;
            if (re) begin
                case (reg_sel)
                    4'h0: rdata <= {24'h0, cnt[7:0]};
                    4'h1: rdata <= {24'h0, cnt[15:8]};
                    4'h2: begin
                        rdata <= {24'h0, fifo[0]};
                        if (fcnt != 5'h0) pop_cpu = 1'b1;
                    end
                    4'h3: rdata <= {24'h0, seq};
                    4'h4: rdata <= {24'h0, bs0_rd};
                    4'h5: rdata <= {24'h0, bs1_rd};
                    4'h6: rdata <= {27'h0, fcnt};
                    4'h7: rdata <= {24'h0, exc};
                    4'h9: rdata <= {24'h0, int_mask};
                    4'hA: rdata <= {24'h0, int_stat};
                    4'hB: rdata <= {24'h0, src_id};
                    4'hC: rdata <= {24'h0, dst_id};
                    4'hD: rdata <= {24'h0, sync};
                    4'hE: rdata <= 32'd4;                   /* Heathrow MESH */
                    4'hF: rdata <= {24'h0, sel_to};
                    default: rdata <= 32'h0;                /* error */
                endcase
            end
            if (we) begin
                case (reg_sel)
                    4'h0: if (!act) cnt[7:0]  <= wb;
                    4'h1: if (!act) cnt[16:8] <= {1'b0, wb};
                    4'h2: if (fc != 5'd16) begin
                        fifo[fc[3:0]] <= wb;
                        fc = fc + 5'h1;
                    end
                    4'h3: begin
                        seq <= wb;
                        case (wb[3:0])
                            4'hE: begin                     /* ResetMesh */
                                exc       <= 8'h0;
                                int_mask  <= 8'h0;
                                src_id    <= 8'd7;
                                cnt       <= 17'h0;
                                sel_timer <= 16'h0;
                                selok_timer <= 16'h0;
                                act       <= 1'b0;
                                fc        = 5'h0;
                                int_stat  <= INT_CMD_DONE;
                            end
                            4'h1: begin                     /* Arbitrate: won */
                                exc      <= 8'h0;
                                int_stat <= (int_stat & ~INT_CMD_DONE) | INT_CMD_DONE;
                            end
                            4'h2: begin                     /* Select */
                                exc       <= exc & ~EXC_SEL_TO;
                                int_stat  <= int_stat & ~INT_CMD_DONE;
                                atn       <= wb[5];
                                t_sel_atn <= wb[5];
                                ack_held  <= 1'b0;
                                if (!t0_conn && !t1_conn && dst_id[2:0] == TGT_ID && disk_present) begin
                                    tsel        <= 1'b0;
                                    selok_timer <= SEL_OK;
                                end else if (!t0_conn && !t1_conn && dst_id[2:0] == CD_ID && cd_on_bus) begin
                                    tsel        <= 1'b1;
                                    selok_timer <= SEL_OK;
                                end else
                                    sel_timer <= SEL_DELAY;
                            end
                            4'h3, 4'h4, 4'h5, 4'h6, 4'h7, 4'h8: begin
                                int_stat <= int_stat & ~INT_CMD_DONE;
                                if (!t_conn || t_phase != want_phase(wb[3:0])) begin
                                    exc      <= exc | EXC_PHASE_MM;
                                    int_stat <= int_stat | INT_EXCEPTION | INT_CMD_DONE;
                                end else begin
                                    act  <= 1'b1;
                                    kind <= wb[3:0];
                                    kdma <= wb[7];
                                    /* count 0: 65536 for DataOut/DataIn; one byte for Status/MessageIn
                                       (DingusPPC moves one byte whatever the count; OF 2.0f1's MESH
                                       driver writes count 0 before both, docs/boards.md 4a) */
                                    cnt  <= (cnt[15:0] == 16'h0 && (wb[3:0] == 4'h5 || wb[3:0] == 4'h6))
                                            ? 17'h10000
                                          : (cnt[15:0] == 16'h0 && (wb[3:0] == 4'h4 || wb[3:0] == 4'h8))
                                            ? 17'h1 : {1'b0, cnt[15:0]};
                                    dacc <= (cnt[15:0] == 16'h0) ? 18'h10000 : {2'b00, cnt[15:0]};
                                    if (wb[7] && wb[3:0] == 4'h6) begin dq <= 64'h0; dqn <= 4'h0; end
                                end
                            end
                            4'h9: begin                     /* BusFree */
                                if (!t_conn)
                                    int_stat <= int_stat | INT_CMD_DONE;
                                else if (t_phase == PH_MSGIN) begin   /* ACK held or not (OF skips MessageIn) */
                                    t_release <= 1'b1;
                                    ack_held  <= 1'b0;
                                    int_stat  <= int_stat | INT_CMD_DONE;
                                end else begin
                                    exc      <= exc | EXC_PHASE_MM;
                                    int_stat <= (int_stat & ~INT_CMD_DONE) | INT_EXCEPTION;
                                end
                            end
                            4'hC, 4'hD:                     /* Ena/DisReselect */
                                int_stat <= int_stat | INT_CMD_DONE;
                            4'hF: fc = 5'h0;                /* FlushFIFO */
                            default: ;                      /* NoOp, parity */
                        endcase
                    end
                    4'h4: bs0      <= wb;
                    4'h5: begin
                        bs1 <= wb;
                        if (wb[7]) begin                    /* SCSI bus reset */
                            t_reset  <= 1'b1;
                            act      <= 1'b0;
                            ack_held <= 1'b0;
                        end
                    end
                    4'h9: int_mask <= wb;
                    4'hA: begin                         /* InterruptStatus: write 1s to ack */
                        /* set wins: a CMD_DONE/EXCEPTION (and its exc bits) that the
                           engine raises in this same clock is kept, not lost. The
                           Sequence writes above keep command-wins on purpose: a new
                           command (or ResetMesh) supersedes the previous one, and the
                           driver issues it only after that one's CMD_DONE. */
                        int_stat <= (int_stat & ~(wb & (INT_CMD_DONE | INT_EXCEPTION | INT_ERROR))) | ist_set;
                        if (wb & INT_EXCEPTION) exc <= exc_set;
                    end
                    4'hB: src_id   <= wb;
                    4'hC: dst_id   <= wb;
                    4'hD: sync     <= wb;
                    4'hF: sel_to   <= wb;
                    default: ;
                endcase
            end
        end

        /* FIFO pop (CPU read or byte to the target): shift down */
        if (pop_cpu) begin
            for (i = 0; i < 15; i = i + 1) fifo[i] <= fifo[i + 1];
            /* a byte written in this same clock lands one slot lower */
            if (we && reg_sel == 4'h2 && fcnt != 5'd16) fifo[fcnt[3:0] - 4'h1] <= wb;
            if (dma_out_act && dma_stb)
                for (i = 0; i < 4; i = i + 1)
                    if (i < dma_nbytes) fifo[fcnt[3:0] - 4'h1 + i] <= dma_wdata[31 - 8 * i -: 8];
            if (act && !k_out && on_ph && !kdma && cnt != 17'h0 && t_out_valid && !t_out_rd && fcnt != 5'd16)
                fifo[fcnt[3:0] - 4'h1] <= t_out_data;
            fc = fc - 5'h1;
        end
        fcnt <= fc;
    end
end

assign irq = |(int_stat & int_mask & (INT_CMD_DONE | INT_EXCEPTION | INT_ERROR));
assign dma_s = {~int_stat[2], ~int_stat[1], ~int_stat[0], 5'b00000};

endmodule

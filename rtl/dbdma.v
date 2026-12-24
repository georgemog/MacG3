/*
 * dbdma.v -- Apple DBDMA (descriptor-based DMA) for Heathrow (+0x8000..+0x8FFF)
 *
 * 16 channels, 0x100 apart (Heathrow: +0x8000 MESH SCSI, +0x8100 floppy,
 * +0x8200/+0x8300 Ethernet tx/rx, +0x8400..+0x8700 ESCC A tx/rx, B tx/rx,
 * +0x8800 audio out, +0x8900 audio in, +0x8B00/+0x8C00 IDE 0/1).
 *
 * Channel registers (little-endian on the chip; the bus carries PPC
 * significance, so every register is byte-swapped here):
 *   +0x00  ChannelControl  write only (reads 0): bits 31:16 = mask,
 *                          15:0 = value. RUN 15, PAUSE 14, FLUSH 13,
 *                          WAKE 12, S7..S0 7:0
 *   +0x04  ChannelStatus   read only: RUN, PAUSE, WAKE, DEAD 11, ACTIVE 10,
 *                          S7..S0 (BT 8 only appears in xferStatus)
 *   +0x0C  CommandPtrLo    writable only while not ACTIVE; reads the
 *                          current command address
 *   +0x10  InterruptSelect, +0x14 BranchSelect, +0x18 WaitSelect
 *                          (mask 23:16, value 7:0; stored & 0x00FF00FF)
 *   +0x08  CommandPtrHi, +0x1C: read 0, writes ignored
 *
 * Command descriptor (16 bytes, little-endian, in guest memory):
 *   +0 reqCount(16) command(16) | +4 address | +8 cmdDep | +12 resCount(16)
 *   xferStatus(16). command: cmd 15:12, key 10:8, i 5:4, b 3:2, w 1:0.
 *   cmd 0/1 OUTPUT_MORE/LAST, 2/3 INPUT_MORE/LAST (key 0 only), 4 STORE_QUAD,
 *   5 LOAD_QUAD, 6 NOP, 7 STOP; anything else -> DEAD.
 *   i/b/w: 0 never, 1 if condition true, 2 if false, 3 always; condition =
 *   (status[7:0] & sel[23:16]) == (sel[7:0] & sel[23:16]).
 *   Completion order (as DingusPPC's DMAChannel, the behavioural reference;
 *   nothing copied): wait test (stay on the descriptor while it holds),
 *   branch test (BT, cmdPtr = cmdDep), write back xferStatus = status |
 *   ACTIVE (| BT) and resCount (NOP: xferStatus only), advance cmdPtr by 16
 *   unless branched, then the interrupt test. STOP clears ACTIVE without
 *   advancing; WAKE (or RUN again) refetches the same descriptor.
 *
 * Engine: one sequencer shared by all channels, round-robin. Each visit to
 * a channel does one step (fetch + decode, one data unit of at most one
 * aligned word, or completion) and commits it atomically: if the CPU writes
 * that channel's control or CommandPtr during the step, the step is dropped
 * and redone on a later visit (memory writes already issued are harmless,
 * they are redone with the same values).
 *
 * Memory master (m_*): word-aligned 32-bit accesses in PPC significance
 * (byte at m_addr+0 in bits 31:24, m_be[3] enables it). Addresses are PCI
 * addresses = guest physical (Grackle maps PCI memory 1:1). m_req is held
 * until m_ack (one clock); the sim serves it from guest RAM/ROM, the board
 * will serve it through F2H -> ACP. Writes to ROM are dropped there.
 *
 * Device side, per channel: dev_ready[c] = the device takes (output) or has
 * (input) data now. One unit per dev_stb[c] pulse: dev_nbytes bytes, left-
 * justified in dev_wdata (output) or taken from dev_rdata[c] (input).
 * dev_last: high with dev_stb when the unit is the last byte(s) of an
 * OUTPUT_LAST descriptor (the end of a frame, for BMac transmit).
 * Input end of frame: while dev_eof[c] is set, the device has only
 * dev_rcnt[c*3+:3] (1..4) bytes left (left-justified in dev_rdata[c]); the
 * unit is clipped to them, and once the engine has taken them the input
 * descriptor completes early (resCount = what is left of reqCount), as the
 * BMac receiver ends a descriptor at the end of each frame.
 * irq[c]: one-clock pulse when a descriptor's interrupt test fires (and on
 * RUN cleared with a descriptor in progress); heathrow_top latches it into
 * the PIC.
 *
 * Device status bits: where dev_s_en[c*8+n] is set, status bit Sn of channel
 * c is driven by the device (dev_s[c*8+n]) instead of the ChannelControl
 * register, for the wait/branch/interrupt tests, the status read and the
 * xferStatus write-back. Heathrow's MESH drives S5..S7 of channel 0
 * (Mac OS X's AppleMesh channel program waits on S5 and branches on S6&S7).
 *
 * Memory master addresses inside the Heathrow window (STORE_QUAD /
 * LOAD_QUAD into device registers, as AppleMesh's program does) are routed
 * by heathrow_top to its own register bus; the engine does not care.
 */
`include "macg3_bus.vh"

module dbdma #(
    parameter NCH = 16
) (
    input  wire        clk,
    input  wire        rst_n,

    /* bus slave; addr is offset from heathrow BAR */
    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,

    /* memory master */
    output reg  [31:0] m_addr,
    output reg         m_req,
    output reg         m_we,
    output reg  [31:0] m_wdata,
    output reg  [3:0]  m_be,
    input  wire [31:0] m_rdata,
    input  wire        m_ack,

    /* device streams */
    input  wire [NCH-1:0]    dev_ready,
    output reg  [NCH-1:0]    dev_stb,
    output reg  [31:0]       dev_wdata,
    output reg  [2:0]        dev_nbytes,
    output reg               dev_last,
    input  wire [NCH*32-1:0] dev_rdata,
    input  wire [NCH-1:0]    dev_eof,
    input  wire [NCH*3-1:0]  dev_rcnt,
    input  wire [NCH*8-1:0]  dev_s,
    input  wire [NCH*8-1:0]  dev_s_en,

    output reg  [NCH-1:0]    irq
);

localparam [15:0] ST_RUN = 16'h8000, ST_PAUSE = 16'h4000, ST_FLUSH = 16'h2000,
                  ST_WAKE = 16'h1000, ST_DEAD = 16'h0800, ST_ACTIVE = 16'h0400,
                  ST_BT = 16'h0100;
localparam [1:0]  PH_FETCH = 2'd0, PH_XFER = 2'd1, PH_FIN = 2'd2, PH_WAIT = 2'd3;
localparam [3:0]  C_OUT_MORE = 4'd0, C_OUT_LAST = 4'd1, C_IN_MORE = 4'd2, C_IN_LAST = 4'd3,
                  C_STORE_Q = 4'd4, C_LOAD_Q = 4'd5, C_NOP = 4'd6, C_STOP = 4'd7;
localparam [3:0]  E_PICK = 4'd0, E_FETCH = 4'd1, E_DEC = 4'd2, E_XRD = 4'd3, E_XWR = 4'd4,
                  E_FIN = 4'd5, E_WB = 4'd6, E_QST = 4'd7, E_QLD = 4'd8, E_QWB = 4'd9,
                  E_FLUSH = 4'd10, E_GO = 4'd11;

function [31:0] bswap(input [31:0] v);
    bswap = {v[7:0], v[15:8], v[23:16], v[31:24]};
endfunction

function cond_true(input [31:0] sel, input [15:0] s);
    cond_true = ((s[7:0] & sel[23:16]) == (sel[7:0] & sel[23:16]));
endfunction

/* i/b/w field: 0 never, 1 if cond, 2 if !cond, 3 always */
function bits_cond(input [1:0] f, input c);
    case (f)
        2'd0: bits_cond = 1'b0;
        2'd1: bits_cond = c;
        2'd2: bits_cond = !c;
        default: bits_cond = 1'b1;
    endcase
endfunction

/* channel status with the device-driven S bits */
function [15:0] st_eff(input [15:0] st, input [7:0] d, input [7:0] en);
    st_eff = {st[15:8], (st[7:0] & ~en) | (d & en)};
endfunction

function is_input(input [15:0] cmd);
    is_input = (cmd[15:12] == C_IN_MORE) || (cmd[15:12] == C_IN_LAST);
endfunction

/* bytes in the next unit: up to the end of the aligned word, at most rem */
function [2:0] unit_len(input [1:0] off, input [15:0] rem);
    reg [2:0] avail;
    begin
        avail = 3'd4 - {1'b0, off};
        unit_len = (rem < {13'h0, avail}) ? rem[2:0] : avail;
    end
endfunction

function [3:0] lane_mask(input [2:0] n);      /* n bytes from lane 0 */
    case (n)
        3'd1: lane_mask = 4'b1000;
        3'd2: lane_mask = 4'b1100;
        3'd3: lane_mask = 4'b1110;
        default: lane_mask = 4'b1111;
    endcase
endfunction

/* ---------------- per-channel state ---------------- */
reg [15:0] stat  [0:NCH-1];
reg [31:0] cptr  [0:NCH-1];
reg [31:0] isel  [0:NCH-1];
reg [31:0] bsel  [0:NCH-1];
reg [31:0] wsel  [0:NCH-1];
reg [1:0]  ph    [0:NCH-1];
reg [15:0] d_cmd [0:NCH-1];
reg [15:0] d_req [0:NCH-1];
reg [15:0] d_done[0:NCH-1];
reg [31:0] d_addr[0:NCH-1];
reg [31:0] d_dep [0:NCH-1];
reg [NCH-1:0] flush_pend, paused;

/* ---------------- register decode ---------------- */
wire [3:0]  rch    = addr[11:8];
wire        rch_ok = !addr[12];             /* +0x9000..+0x9FFF: no channels */
wire [2:0]  rreg   = addr[4:2];
wire [31:0] wle    = bswap(wdata);
wire [15:0] wmask  = wle[31:16];
wire [15:0] wval   = wle[15:0];
wire        cpu_ctl = we && rch_ok && (rreg == 3'd0 || rreg == 3'd3);

/* ---------------- engine working set ---------------- */
reg [3:0]  e_st;
reg [3:0]  e_c;
reg [3:0]  rr;
reg        touched;
reg [1:0]  e_n;
reg [31:0] f0, f1, f2;
reg [15:0] w_cmd, w_req, w_done;
reg [31:0] w_addr, w_dep, w_ptr;
reg [31:0] e_newptr;
reg [2:0]  e_nb;
reg [1:0]  e_j;
reg [2:0]  e_qsz;
reg        e_eof;             /* this input unit ends the device's frame */

wire cpu_hit = cpu_ctl && (rch == e_c);
wire ok      = !touched && !cpu_hit;

/* PH_WAIT: the wait condition no longer holds (registered: one clock late,
   keeps the condition logic out of the channel pick) */
reg [NCH-1:0] wait_off;
integer kw;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) wait_off <= {NCH{1'b0}};
    else for (kw = 0; kw < NCH; kw = kw + 1)
        wait_off[kw] <= !bits_cond(d_cmd[kw][1:0],
                            cond_true(wsel[kw], st_eff(stat[kw], dev_s[kw*8 +: 8], dev_s_en[kw*8 +: 8])));
end

/* ---------------- channel pick (round robin) ---------------- */
reg [NCH-1:0] elig;
reg [3:0]     pick_c;
reg           pick_ok;
integer k;
always @* begin
    for (k = 0; k < NCH; k = k + 1) begin
        elig[k] = ((stat[k] & (ST_RUN | ST_ACTIVE | ST_DEAD | ST_PAUSE)) == (ST_RUN | ST_ACTIVE)) &&
                  (flush_pend[k] ||
                   ph[k] == PH_FETCH || ph[k] == PH_FIN ||
                   (ph[k] == PH_XFER && dev_ready[k]) ||
                   (ph[k] == PH_WAIT && wait_off[k]));
    end
    pick_ok = 1'b0;
    pick_c  = 4'd0;
    for (k = 1; k <= NCH; k = k + 1) begin
        if (!pick_ok && elig[(rr + k) % NCH]) begin
            pick_ok = 1'b1;
            pick_c  = (rr + k) % NCH;
        end
    end
end

/* next input unit for the picked channel. The unit length and frame tail are
   worked out for every channel in parallel with the pick and only the 3-bit
   result is muxed (by e_c, in E_GO): a subtract + compare behind the round-robin mux
   missed timing at 66.67 MHz (2026-12-07, -0.4 / -0.7 ns on two seeds). */
reg  [2:0]  c_ni   [0:NCH-1];
reg  [NCH-1:0] c_eof;
integer kn;
always @* begin
    for (kn = 0; kn < NCH; kn = kn + 1) begin : per_ch
        reg [2:0] n;
        reg [2:0] rc;
        n  = unit_len(d_addr[kn][1:0], d_req[kn] - d_done[kn]);
        rc = dev_rcnt[kn * 3 +: 3];
        c_eof[kn] = dev_eof[kn] && (rc <= n);   /* the unit takes the frame's tail */
        c_ni[kn]  = c_eof[kn] ? rc : n;
    end
end
wire [15:0] p_rem  = d_req[e_c] - d_done[e_c];
wire [1:0]  p_off  = d_addr[e_c][1:0];
wire [31:0] p_din  = dev_rdata[e_c * 32 +: 32];
wire        p_eof  = c_eof[e_c];
wire [2:0]  p_ni   = c_ni[e_c];

/* output unit for the current channel */
wire [15:0] w_rem  = w_req - w_done;
wire [2:0]  w_n    = unit_len(w_addr[1:0], w_rem);

/* decode of the fetched descriptor */
wire [31:0] f0le   = bswap(f0);
wire [15:0] f_cmd  = f0le[31:16];
wire [15:0] f_req  = f0le[15:0];
wire [31:0] f_addr = bswap(f1);
wire [31:0] f_dep  = bswap(f2);
wire [2:0]  f_qsz  = f_req[2] ? 3'd4 : f_req[1] ? 3'd2 : 3'd1;
wire [31:0] f_qa   = f_addr & ~({29'h0, f_qsz} - 32'd1);

reg [15:0] s;              /* scratch for status updates */
reg [15:0] xs;
reg        br;
reg [NCH-1:0] irq_n;
reg [31:0] qv;
integer i;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rdata <= 32'h0;
        ack   <= 1'b0;
        m_addr <= 32'h0; m_req <= 1'b0; m_we <= 1'b0; m_wdata <= 32'h0; m_be <= 4'h0;
        dev_stb <= {NCH{1'b0}}; dev_wdata <= 32'h0; dev_nbytes <= 3'd0; dev_last <= 1'b0;
        e_eof <= 1'b0;
        irq <= {NCH{1'b0}};
        flush_pend <= {NCH{1'b0}};
        paused <= {NCH{1'b0}};
        e_st <= E_PICK; e_c <= 4'd0; rr <= 4'd0; touched <= 1'b0; e_n <= 2'd0;
        f0 <= 32'h0; f1 <= 32'h0; f2 <= 32'h0;
        w_cmd <= 16'h0; w_req <= 16'h0; w_done <= 16'h0;
        w_addr <= 32'h0; w_dep <= 32'h0; w_ptr <= 32'h0; e_newptr <= 32'h0;
        e_nb <= 3'd0; e_j <= 2'd0; e_qsz <= 3'd0;
        for (i = 0; i < NCH; i = i + 1) begin
            stat[i] <= 16'h0; cptr[i] <= 32'h0; isel[i] <= 32'h0; bsel[i] <= 32'h0;
            wsel[i] <= 32'h0; ph[i] <= PH_FETCH; d_cmd[i] <= 16'h0; d_req[i] <= 16'h0;
            d_done[i] <= 16'h0; d_addr[i] <= 32'h0; d_dep[i] <= 32'h0;
        end
    end else begin
        ack     <= 1'b0;
        dev_stb <= {NCH{1'b0}};
        irq_n    = {NCH{1'b0}};
        if (cpu_hit) touched <= 1'b1;

        /* ================= engine ================= */
        case (e_st)
        /* E_PICK only registers the round-robin winner; E_GO does the
           per-channel muxes (cptr / d_* / dev_rdata by the registered e_c).
           Pick and mux in one clock was the clk_sys critical path on every
           build (SWIM3/MESH dma_ready -> elig -> pick_c -> m_addr). */
        E_PICK: if (pick_ok) begin
            e_c     <= pick_c;
            rr      <= pick_c;
            touched <= cpu_ctl && (rch == pick_c);
            e_st    <= E_GO;
        end

        E_GO: begin
            w_cmd   <= d_cmd[e_c];
            w_req   <= d_req[e_c];
            w_done  <= d_done[e_c];
            w_addr  <= d_addr[e_c];
            w_dep   <= d_dep[e_c];
            w_ptr   <= cptr[e_c];
            e_st    <= E_PICK;
            if (touched) begin
                /* CPU wrote this channel's control/CommandPtr during the pick:
                   the step would be dropped anyway, redo it on a later visit */
            end else if (flush_pend[e_c]) begin
                flush_pend[e_c] <= 1'b0;
                if (ph[e_c] == PH_XFER && is_input(d_cmd[e_c])) begin
                    m_addr  <= cptr[e_c] + 32'd12;
                    m_wdata <= bswap({stat[e_c] | ST_ACTIVE | ST_FLUSH, p_rem});
                    m_be    <= 4'hF;
                    m_we    <= 1'b1;
                    m_req   <= 1'b1;
                    e_st    <= E_FLUSH;
                end
            end else begin
                case (ph[e_c])
                PH_FETCH: begin
                    m_addr <= cptr[e_c];
                    m_we   <= 1'b0;
                    m_be   <= 4'hF;
                    m_req  <= 1'b1;
                    e_n    <= 2'd0;
                    e_st   <= E_FETCH;
                end
                PH_XFER: begin
                    if (!is_input(d_cmd[e_c])) begin
                        /* readiness is re-checked at E_XRD's m_ack */
                        m_addr <= {d_addr[e_c][31:2], 2'b00};
                        m_we   <= 1'b0;
                        m_be   <= 4'hF;
                        m_req  <= 1'b1;
                        e_st   <= E_XRD;
                    end else if (dev_ready[e_c]) begin
                        /* input data, unit length and frame tail are taken
                           here, in the same clock as this ready check (the
                           pick saw ready one clock earlier) */
                        m_addr  <= {d_addr[e_c][31:2], 2'b00};
                        m_wdata <= p_din >> (8 * p_off);
                        m_be    <= lane_mask(p_ni) >> p_off;
                        m_we    <= 1'b1;
                        m_req   <= 1'b1;
                        e_nb    <= p_ni;
                        e_eof   <= p_eof;
                        e_st    <= E_XWR;
                    end
                end
                default: e_st <= E_FIN;          /* PH_FIN, PH_WAIT (condition now false) */
                endcase
            end
        end

        E_FETCH: if (m_ack) begin
            case (e_n)
                2'd0: f0 <= m_rdata;
                2'd1: f1 <= m_rdata;
                default: f2 <= m_rdata;
            endcase
            if (e_n == 2'd2) begin
                m_req <= 1'b0;
                e_st  <= E_DEC;
            end else begin
                m_addr <= m_addr + 32'd4;
                e_n    <= e_n + 2'd1;
            end
        end

        E_DEC: begin
            w_cmd  <= f_cmd;
            w_req  <= f_req;
            w_addr <= f_addr;
            w_dep  <= f_dep;
            w_done <= 16'h0;
            case (f_cmd[15:12])
            C_OUT_MORE, C_OUT_LAST, C_IN_MORE, C_IN_LAST: begin
                if (f_cmd[10:8] != 3'd0) begin
                    if (ok) stat[e_c] <= (stat[e_c] & ~(ST_ACTIVE | ST_WAKE)) | ST_DEAD;
                    e_st <= E_PICK;
                end else if (f_req == 16'h0) begin
                    e_st <= E_FIN;
                end else begin
                    if (ok) begin
                        stat[e_c]   <= stat[e_c] & ~ST_WAKE;
                        ph[e_c]     <= PH_XFER;
                        d_cmd[e_c]  <= f_cmd;
                        d_req[e_c]  <= f_req;
                        d_done[e_c] <= 16'h0;
                        d_addr[e_c] <= f_addr;
                        d_dep[e_c]  <= f_dep;
                    end
                    e_st <= E_PICK;
                end
            end
            C_STORE_Q: begin
                m_addr  <= {f_qa[31:2], 2'b00};
                m_wdata <= bswap(f_dep) >> (8 * f_qa[1:0]);
                m_be    <= lane_mask(f_qsz) >> f_qa[1:0];
                m_we    <= 1'b1;
                m_req   <= 1'b1;
                e_st    <= E_QST;
            end
            C_LOAD_Q: begin
                m_addr <= {f_qa[31:2], 2'b00};
                m_we   <= 1'b0;
                m_be   <= 4'hF;
                m_req  <= 1'b1;
                e_j    <= f_qa[1:0];
                e_qsz  <= f_qsz;
                e_st   <= E_QLD;
            end
            C_NOP: e_st <= E_FIN;
            C_STOP: begin
                if (ok) begin
                    stat[e_c] <= stat[e_c] & ~(ST_ACTIVE | ST_WAKE);
                    ph[e_c]   <= PH_FETCH;
                end
                e_st <= E_PICK;
            end
            default: begin
                if (ok) stat[e_c] <= (stat[e_c] & ~(ST_ACTIVE | ST_WAKE)) | ST_DEAD;
                e_st <= E_PICK;
            end
            endcase
        end

        E_XRD: if (m_ack) begin
            m_req <= 1'b0;
            if (ok && dev_ready[e_c]) begin
                dev_wdata     <= m_rdata << (8 * w_addr[1:0]);
                dev_nbytes    <= w_n;
                dev_last      <= (w_cmd[15:12] == C_OUT_LAST) && (w_done + {13'h0, w_n} == w_req);
                dev_stb[e_c]  <= 1'b1;
                d_addr[e_c]   <= w_addr + {29'h0, w_n};
                d_done[e_c]   <= w_done + {13'h0, w_n};
                if (w_done + {13'h0, w_n} == w_req) ph[e_c] <= PH_FIN;
            end
            e_st <= E_PICK;
        end

        E_XWR: if (m_ack) begin
            m_req <= 1'b0;
            m_we  <= 1'b0;
            if (ok) begin
                dev_nbytes    <= e_nb;
                dev_stb[e_c]  <= 1'b1;
                d_addr[e_c]   <= w_addr + {29'h0, e_nb};
                d_done[e_c]   <= w_done + {13'h0, e_nb};
                if (w_done + {13'h0, e_nb} == w_req || e_eof) ph[e_c] <= PH_FIN;
            end
            e_st <= E_PICK;
        end

        E_QST: if (m_ack) begin
            m_req <= 1'b0;
            m_we  <= 1'b0;
            e_st  <= E_FIN;                      /* resCount = reqCount (w_done = 0) */
        end

        E_QLD: if (m_ack) begin
            qv = bswap(m_rdata << (8 * e_j));
            if (e_qsz == 3'd1) qv = qv & 32'h000000FF;
            else if (e_qsz == 3'd2) qv = qv & 32'h0000FFFF;
            m_addr  <= w_ptr + 32'd8;            /* result into the descriptor's cmdDep */
            m_wdata <= bswap(qv);
            m_be    <= 4'hF;
            m_we    <= 1'b1;
            e_st    <= E_QWB;
        end

        E_QWB: if (m_ack) begin
            m_req <= 1'b0;
            m_we  <= 1'b0;
            e_st  <= E_FIN;
        end

        E_FIN: begin
            s = st_eff(stat[e_c], dev_s[e_c*8 +: 8], dev_s_en[e_c*8 +: 8]);
            if (bits_cond(w_cmd[1:0], cond_true(wsel[e_c], s))) begin
                /* wait: stay on this descriptor until the condition clears */
                if (ok) begin
                    ph[e_c]     <= PH_WAIT;
                    d_cmd[e_c]  <= w_cmd;
                    d_req[e_c]  <= w_req;
                    d_done[e_c] <= w_done;
                    d_addr[e_c] <= w_addr;
                    d_dep[e_c]  <= w_dep;
                end
                e_st <= E_PICK;
            end else begin
                s  = s & ~(ST_BT | ST_WAKE);
                br = bits_cond(w_cmd[3:2], cond_true(bsel[e_c], s));
                xs = s | ST_ACTIVE | (br ? ST_BT : 16'h0);
                e_newptr <= br ? w_dep : w_ptr + 32'd16;
                m_addr   <= w_ptr + 32'd12;
                m_wdata  <= bswap({xs, w_req - w_done});
                m_be     <= (w_cmd[15:12] == C_NOP) ? 4'b0011 : 4'b1111;
                m_we     <= 1'b1;
                m_req    <= 1'b1;
                e_st     <= E_WB;
            end
        end

        E_WB: if (m_ack) begin
            m_req <= 1'b0;
            m_we  <= 1'b0;
            if (ok) begin
                s = stat[e_c] & ~(ST_BT | ST_FLUSH | ST_WAKE);
                stat[e_c] <= s;
                cptr[e_c] <= e_newptr;
                ph[e_c]   <= PH_FETCH;
                if (bits_cond(w_cmd[5:4], cond_true(isel[e_c],
                        st_eff(s, dev_s[e_c*8 +: 8], dev_s_en[e_c*8 +: 8])))) irq_n[e_c] = 1'b1;
            end
            e_st <= E_PICK;
        end

        E_FLUSH: if (m_ack) begin
            m_req <= 1'b0;
            m_we  <= 1'b0;
            e_st  <= E_PICK;
        end

        default: e_st <= E_PICK;
        endcase

        /* ================= CPU register access ================= */
        if (we || re) ack <= 1'b1;
        if (re) begin
            if (!rch_ok) rdata <= 32'h0;
            else case (rreg)
                3'd1:    rdata <= bswap({16'h0, st_eff(stat[rch], dev_s[rch*8 +: 8], dev_s_en[rch*8 +: 8])});
                3'd3:    rdata <= bswap(cptr[rch]);
                3'd4:    rdata <= bswap(isel[rch]);
                3'd5:    rdata <= bswap(bsel[rch]);
                3'd6:    rdata <= bswap(wsel[rch]);
                default: rdata <= 32'h0;          /* control, CommandPtrHi, reserved */
            endcase
        end
        if (we && rch_ok) begin
            case (rreg)
            3'd0: begin
                s = stat[rch];
                if (wmask[7:0] != 8'h0)
                    s = (s & ~{8'h0, wmask[7:0]}) | {8'h0, wval[7:0] & wmask[7:0]};
                if (wmask[13] && wval[13] && (s & ST_ACTIVE) != 0 && !(s & ST_DEAD) &&
                    ph[rch] == PH_XFER && is_input(d_cmd[rch]))
                    flush_pend[rch] <= 1'b1;
                if (wmask[15]) begin
                    if (wval[15]) begin
                        if (wmask[14] && !wval[14]) s = s & ~ST_PAUSE;
                        if (!(s & ST_ACTIVE)) begin
                            s = s | ST_ACTIVE | ST_RUN;
                            if (s & ST_PAUSE) s = s & ~ST_ACTIVE;
                            ph[rch]         <= PH_FETCH;
                            paused[rch]     <= 1'b0;
                            flush_pend[rch] <= 1'b0;
                        end
                    end else begin
                        if ((s & ST_ACTIVE) && ph[rch] != PH_FETCH &&
                            bits_cond(d_cmd[rch][5:4], cond_true(isel[rch], s)))
                            irq_n[rch] = 1'b1;
                        s = s & ~(ST_RUN | ST_ACTIVE | ST_DEAD);
                        ph[rch]         <= PH_FETCH;
                        paused[rch]     <= 1'b0;
                        flush_pend[rch] <= 1'b0;
                    end
                end else if (wmask[14]) begin
                    if (wval[14]) begin
                        if (s & ST_ACTIVE) paused[rch] <= 1'b1;
                        s = (s | ST_PAUSE) & ~ST_ACTIVE;
                    end else begin
                        s = s & ~ST_PAUSE;
                        if (!(s & ST_ACTIVE) && paused[rch]) begin
                            paused[rch] <= 1'b0;
                            s = s | ST_ACTIVE;
                        end
                    end
                end else if (wmask[12]) begin
                    if (wval[12] && (s & ST_RUN) && !(s & ST_ACTIVE))
                        s = s | ST_ACTIVE | ST_WAKE;
                end
                stat[rch] <= s;
            end
            3'd3: if (!(stat[rch] & ST_ACTIVE)) cptr[rch] <= wle;
            3'd4: isel[rch] <= wle & 32'h00FF00FF;
            3'd5: bsel[rch] <= wle & 32'h00FF00FF;
            3'd6: wsel[rch] <= wle & 32'h00FF00FF;
            default: ;                            /* status read-only, CommandPtrHi ignored */
            endcase
        end
        irq <= irq_n;
    end
end

endmodule

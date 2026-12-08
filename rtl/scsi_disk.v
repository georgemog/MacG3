/*
 * scsi_disk.v -- SCSI direct-access target (hard disk) for the MESH bus
 *
 * Byte-level target used by mesh.v: the controller selects it, moves bytes
 * to it (MESSAGE OUT, COMMAND, DATA OUT) and from it (DATA IN, STATUS,
 * MESSAGE IN), and releases it after the final message. No disconnect /
 * reselect, no synchronous transfers, LUN 0 only.
 *
 * Phases ({MSG, C/D, I/O}): DATA OUT 000, DATA IN 001, COMMAND 010,
 * STATUS 011, MESSAGE OUT 110, MESSAGE IN 111.
 * Selection with ATN -> MESSAGE OUT (IDENTIFY and any other messages are
 * taken and ignored; the controller marks the last byte), then COMMAND.
 *
 * Commands: 00 TEST UNIT READY, 03 REQUEST SENSE, 08/28 READ(6/10),
 * 0A/2A WRITE(6/10), A8 READ(12) (16-bit count), 12 INQUIRY, 15/55 MODE SELECT (data ignored),
 * 1A/5A MODE SENSE (header + one block descriptor), 25 READ CAPACITY,
 * 01/04/0B/16/17/1B/1E/2B/2F/35 accepted with GOOD status. Anything else:
 * CHECK CONDITION, sense ILLEGAL REQUEST / 20 (invalid opcode); past the end:
 * ILLEGAL REQUEST / 21; LUN != 0: INQUIRY qualifier 7F, others / 25.
 * Status byte 00 GOOD or 02 CHECK CONDITION, then message 00 COMMAND
 * COMPLETE. Behaviour checked against the DingusPPC ScsiHardDisk run of the
 * same ROM (reference only; nothing copied).
 *
 * Data comes through a sector buffer and the same block-device port as
 * ata.v (blk_req / blk_ack, buffer words = {byte 2i, byte 2i+1}).
 *
 * CD-ROM media handling (IS_CD, 2026-12-08): before the first disc the drive
 * is off the bus (selection timeout, as before). Once a disc has been in it
 * stays on the bus (on_bus) like a real drive with an empty tray:
 *   - START STOP UNIT with LoEj and not Start ejects (the disc is ignored
 *     until the host mounts one again); LoEj + Start reloads a present disc.
 *   - no disc (none mounted, or ejected): TEST UNIT READY, READ(6/10), READ
 *     CAPACITY and READ TOC give CHECK CONDITION, NOT READY / 3A.
 *   - a media change (disk_present rising again, i.e. a new mount; the host
 *     drops disk_present for a clock on every mount, macg3_hpsdisk.v) or a
 *     reload sets UNIT ATTENTION / 28: the next command other than INQUIRY
 *     gets CHECK CONDITION 6/28 (REQUEST SENSE returns it), once.
 * A disk_present drop aborts the command in progress (bus free).
 */
`include "macg3_bus.vh"

module scsi_disk #(
    parameter BUF_SECTORS = 16,
    parameter IS_CD       = 0,      /* 1: CD-ROM (type 5, removable, 2048-byte blocks, read only) */
    parameter ALWAYS_ON   = 0       /* CD: on the bus from reset, disc or not (ATAPI drive, atapi_cd.v) */
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        disk_present,
    input  wire [31:0] disk_size,
    input  wire        disk_wp,      /* write protected (CD-ROMs always are) */

    input  wire        sel,          /* pulse: selected */
    input  wire        sel_atn,
    input  wire        bus_reset,    /* pulse */
    input  wire        release_bus,  /* pulse: message accepted, go bus free */
    output reg         connected,
    output wire [2:0]  phase,
    output wire        on_bus,       /* answers selection: disk_present, or a CD drive that has had a disc */
    output wire [3:0]  sense_key,    /* current sense key (ATAPI error register) */

    /* initiator -> target */
    output wire        in_ready,
    input  wire        in_wr,
    input  wire [7:0]  in_data,
    input  wire        in_last,      /* last byte of a MESSAGE OUT */

    /* target -> initiator */
    output wire        out_valid,
    output wire [7:0]  out_data,
    input  wire        out_rd,

    /* block device (host) */
    output reg         blk_req,
    output reg         blk_write,
    output reg  [31:0] blk_lba,
    output reg  [4:0]  blk_cnt,
    input  wire        blk_ack,
    input  wire [11:0] blk_buf_addr,
    input  wire [15:0] blk_buf_wdata,
    input  wire        blk_buf_we,
    output reg  [15:0] blk_buf_rdata
);

localparam BUFW = BUF_SECTORS * 256;

localparam [3:0] T_FREE = 4'd0, T_MSGOUT = 4'd1, T_CMD = 4'd2, T_EXEC = 4'd3, T_FETCH = 4'd4,
                 T_DIN = 4'd5, T_DOUT = 4'd6, T_STORE = 4'd7, T_STAT = 4'd8, T_MSGIN = 4'd9,
                 T_WAITFREE = 4'd10, T_GEN = 4'd11, T_DISCARD = 4'd12;
localparam [2:0] PH_DOUT = 3'b000, PH_DIN = 3'b001, PH_CMD = 3'b010, PH_STAT = 3'b011,
                 PH_MSGOUT = 3'b110, PH_MSGIN = 3'b111;
localparam [2:0] G_INQ = 3'd0, G_SENSE = 3'd1, G_MS6 = 3'd2, G_MS10 = 3'd3, G_CAP = 3'd4, G_TOC = 3'd5;

/* ---------------- sector buffer ---------------- */
(* ramstyle = "M10K, no_rw_check" *) reg [15:0] sbuf [0:BUFW-1];
wire [11:0] a_addr;
reg  [15:0] a_q;
reg  [12:0] a_qaddr;
reg         a_we;
reg  [11:0] a_waddr;
reg  [15:0] a_wdata;

/* Two ports with one address each (true dual-port M10K on the FPGA; with a
   separate port-A read and write address the buffer is built from logic).
   Port A: drive side, a write takes the port for that clock and the read
   is skipped (a_qaddr bit 12 = no valid a_q; the readers check a_qaddr).
   Port B: block-device host. */
wire [11:0] a_port = a_we ? a_waddr : a_addr;     /* the one port-A address */
always @(posedge clk) begin
    if (a_we) begin
        sbuf[a_port] <= a_wdata;
        a_q          <= a_wdata;
    end else
        a_q <= sbuf[a_port];
    a_qaddr <= {a_we, a_addr};
end
always @(posedge clk) begin
    if (blk_buf_we) begin
        sbuf[blk_buf_addr] <= blk_buf_wdata;
        blk_buf_rdata      <= blk_buf_wdata;     /* new data: M10K TDP read-during-write */
    end else
        blk_buf_rdata <= sbuf[blk_buf_addr];
end

reg [3:0]  st;
reg [7:0]  cdb [0:11];
reg [3:0]  ci;
reg [7:0]  stat_byte;
reg [3:0]  s_key;
reg [7:0]  s_asc;
reg [3:0]  rs_key;                 /* sense being returned by REQUEST SENSE */
reg [7:0]  rs_asc;
reg [31:0] cur_lba;
reg [18:0] left;                   /* image sectors still to fetch / store */
reg        bs2k;                   /* CD-ROM: logical block = 2048 bytes (MODE SELECT can set 512) */
reg [15:0] dpos;                   /* MODE SELECT parameter byte index */
reg        pg30;                   /* MODE SENSE(6) asked for Apple vendor page 0x30 */
reg        toc_msf;
reg        pg2a;                                   /* MODE SENSE: CD capabilities page, no block descriptor */
reg [1:0]  toc_fmt;
/* CD-ROM size in 2048-byte blocks and the lead-out MSF (computed when a disc appears) */
reg [29:0] cd_n;
reg [31:0] msf_rem;
reg [7:0]  msf_m, msf_s;
reg        msf_done, present_q;
reg [4:0]  nblk;
reg [12:0] bi;                     /* byte index in the block (DIN / DOUT) */
reg [7:0]  hi_byte;
reg        is_write;
reg [2:0]  gk;                     /* generated data kind */
reg [7:0]  gi, glen;
reg        lun_bad;
reg [15:0] disc;                   /* MODE SELECT bytes to discard */
reg        seen;                   /* CD: a disc has been in the drive since reset (drive stays on the bus) */
reg        ejected;                /* CD: ejected by START STOP UNIT until the next mount / load */
reg        ua;                     /* CD: UNIT ATTENTION 28 (medium may have changed) pending */
wire       has_disc = disk_present && !ejected;
assign on_bus = disk_present || (IS_CD && (seen || ALWAYS_ON));
assign sense_key = s_key;

assign a_addr = bi[12:1];

function [3:0] cdb_len(input [7:0] op);
    case (op[7:5])
        3'd0:       cdb_len = 4'd6;
        3'd1, 3'd2: cdb_len = 4'd10;
        3'd5:       cdb_len = 4'd12;
        default:    cdb_len = 4'd6;
    endcase
endfunction

/* generated DATA IN bytes */
localparam [63:0]  VENDOR  = "MACG3   ";
localparam [127:0] PRODUCT = IS_CD ? "SIM SCSI CD-ROM " : "SIM SCSI DISK   ";
localparam [31:0]  REV     = "P2  ";
localparam [175:0] APPLE_PG = "APPLE COMPUTER, INC   ";   /* vendor mode page 0x30 */
wire        wprot = IS_CD || disk_wp;
wire [31:0] last_lba = bs2k ? {2'b00, cd_n} - 32'd1 : disk_size - 32'd1;
/* READ TOC: format 0 = track 1 (data) + lead-out, format 1 = first session;
   addresses as LBA or MSF (lead-out MSF from cd_n + 150 frames) */
function [7:0] toc_byte(input [7:0] i);
    reg [31:0] lo;
    begin
        lo = {2'b00, cd_n};
        toc_byte = 8'h00;
        if (toc_fmt == 2'd2) begin
            /* full TOC (format 2, always MSF): header + A0, A1, A2, track 1 descriptors of 11 bytes */
            case (i)
                8'd1: toc_byte = 8'h2E;
                8'd2, 8'd3: toc_byte = 8'h01;
                8'd4, 8'd15, 8'd26, 8'd37: toc_byte = 8'h01;          /* session */
                8'd5, 8'd16, 8'd27, 8'd38: toc_byte = 8'h14;          /* ADR 1, data track */
                8'd7:  toc_byte = 8'hA0;
                8'd18: toc_byte = 8'hA1;
                8'd29: toc_byte = 8'hA2;
                8'd40: toc_byte = 8'h01;
                8'd12, 8'd23: toc_byte = 8'h01;                        /* first / last track */
                8'd34: toc_byte = msf_m;                               /* lead-out */
                8'd35: toc_byte = msf_s;
                8'd36: toc_byte = msf_rem[7:0];
                8'd46: toc_byte = 8'h02;                               /* track 1 at 00:02:00 */
                default: ;
            endcase
        end else if (toc_fmt == 2'd1) begin
            case (i)
                8'd1: toc_byte = 8'h0A;
                8'd2, 8'd3, 8'd6: toc_byte = 8'h01;
                8'd5: toc_byte = 8'h14;
                8'd10: toc_byte = toc_msf ? 8'h02 : 8'h00;
                default: ;
            endcase
        end else begin
            case (i)
                8'd1: toc_byte = 8'h12;
                8'd2, 8'd3, 8'd6: toc_byte = 8'h01;
                8'd5, 8'd13: toc_byte = 8'h14;
                8'd10: toc_byte = toc_msf ? 8'h02 : 8'h00;
                8'd14: toc_byte = 8'hAA;
                8'd16: toc_byte = toc_msf ? 8'h00 : lo[31:24];
                8'd17: toc_byte = toc_msf ? msf_m : lo[23:16];
                8'd18: toc_byte = toc_msf ? msf_s : lo[15:8];
                8'd19: toc_byte = toc_msf ? msf_rem[7:0] : lo[7:0];
                default: ;
            endcase
        end
    end
endfunction

/* MMC CD capabilities and mechanical status page (0x2A, 20 bytes): CD-ROM reader, audio play, multi-session,
   lockable tray with eject, 16x read */
function [7:0] cap_byte(input [7:0] i);
    case (i)
        8'd0:  cap_byte = 8'h2A;
        8'd1:  cap_byte = 8'h12;
        8'd4:  cap_byte = 8'h71;
        8'd5:  cap_byte = 8'h03;
        8'd6:  cap_byte = 8'h29;
        8'd7:  cap_byte = 8'h03;
        8'd8:  cap_byte = 8'h0B;
        8'd9:  cap_byte = 8'h06;
        8'd10: cap_byte = 8'h01;
        8'd13: cap_byte = 8'h80;
        8'd14: cap_byte = 8'h0B;
        8'd15: cap_byte = 8'h06;
        default: cap_byte = 8'h00;
    endcase
endfunction

function [7:0] gen_byte(input [2:0] k, input [7:0] i, input lunb, input [3:0] key, input [7:0] asc,
                        input [31:0] last);
    begin
        gen_byte = 8'h00;
        case (k)
        G_INQ: begin
            if (i == 0)                gen_byte = lunb ? 8'h7F : (IS_CD ? 8'h05 : 8'h00);
            else if (i == 1)           gen_byte = IS_CD ? 8'h80 : 8'h00;
            else if (i == 2 || i == 3) gen_byte = 8'h02;
            else if (i == 4)           gen_byte = 8'd31;
            else if (i >= 8 && i < 16)  gen_byte = VENDOR[63 - 8 * (i - 8) -: 8];
            else if (i >= 16 && i < 32) gen_byte = PRODUCT[127 - 8 * (i - 16) -: 8];
            else if (i >= 32 && i < 36) gen_byte = REV[31 - 8 * (i - 32) -: 8];
        end
        G_SENSE: begin
            if (i == 0)       gen_byte = 8'h70;
            else if (i == 2)  gen_byte = {4'h0, key};
            else if (i == 7)  gen_byte = 8'd10;
            else if (i == 12) gen_byte = asc;
        end
        G_MS6: begin                    /* header 4 + block descriptor 8 [+ page 0x30] | header 4 + page 0x2A */
            if (pg2a) gen_byte = (i == 0) ? 8'd23 : (i >= 4) ? cap_byte(i - 8'd4) : 8'h00;
            else if (i == 0)  gen_byte = pg30 ? 8'd35 : 8'd11;
            else if (i == 2)  gen_byte = wprot ? 8'h80 : 8'h00;     /* device-specific: WP */
            else if (pg30 && i == 12) gen_byte = 8'h30;
            else if (pg30 && i == 13) gen_byte = 8'h16;
            else if (pg30 && i >= 14 && i < 36) gen_byte = APPLE_PG[175 - 8 * (i - 14) -: 8];
            else if (i == 3)  gen_byte = 8'd8;
            else if (i >= 5 && i <= 7) gen_byte = last[31 - 8 * (i - 4) -: 8];
            else if (i == 10) gen_byte = bs2k ? 8'h08 : 8'h02;
        end
        G_MS10: begin                   /* header 8 + block descriptor 8 | header 8 + page 0x2A */
            if (pg2a) gen_byte = (i == 1) ? 8'd26 : (i >= 8) ? cap_byte(i - 8'd8) : 8'h00;
            else if (i == 1)  gen_byte = 8'd14;
            else if (i == 3)  gen_byte = wprot ? 8'h80 : 8'h00;
            else if (i == 7)  gen_byte = 8'd8;
            else if (i >= 9 && i <= 11) gen_byte = last[31 - 8 * (i - 8) -: 8];
            else if (i == 14) gen_byte = bs2k ? 8'h08 : 8'h02;
        end
        G_TOC:
            gen_byte = toc_byte(i);
        default: begin                  /* READ CAPACITY */
            if (i < 4)        gen_byte = last[31 - 8 * i -: 8];
            else if (i == 6)  gen_byte = bs2k ? 8'h08 : 8'h02;
        end
        endcase
    end
endfunction

function [4:0] min5(input [18:0] a, input [4:0] b);
    min5 = (a < {14'h0, b}) ? a[4:0] : b;
endfunction

assign phase = (st == T_MSGOUT)                 ? PH_MSGOUT :
               (st == T_CMD || st == T_EXEC)     ? PH_CMD :
               (st == T_DIN || st == T_GEN || (st == T_FETCH && !is_write)) ? PH_DIN :
               (st == T_DOUT || st == T_STORE || st == T_DISCARD) ? PH_DOUT :
               (st == T_STAT)                    ? PH_STAT :
               (st == T_MSGIN || st == T_WAITFREE) ? PH_MSGIN : PH_CMD;

wire buf_valid = st == T_DIN && a_qaddr == {1'b0, bi[12:1]};
assign out_valid = buf_valid || st == T_GEN || st == T_STAT || st == T_MSGIN;
assign out_data  = (st == T_GEN)  ? gen_byte(gk, gi, lun_bad, rs_key, rs_asc, last_lba) :
                   (st == T_STAT) ? stat_byte :
                   (st == T_MSGIN) ? 8'h00 :
                   (bi[0] ? a_q[7:0] : a_q[15:8]);
assign in_ready  = st == T_MSGOUT || st == T_CMD || st == T_DOUT || st == T_DISCARD;

wire [7:0]  op    = cdb[0];
wire [31:0] lba6  = {11'h0, cdb[1][4:0], cdb[2], cdb[3]};
wire [31:0] lba10 = {cdb[2], cdb[3], cdb[4], cdb[5]};
wire [16:0] cnt6  = (cdb[4] == 8'h0) ? 17'd256 : {9'h0, cdb[4]};
wire [16:0] cnt10 = (op == 8'hA8) ? {1'b0, cdb[8], cdb[9]} : {1'b0, cdb[7], cdb[8]};   /* READ(12): low 16 bits */
wire        g0    = op[7:5] == 3'd0;
wire [31:0] x_lba = g0 ? lba6 : lba10;
wire [16:0] x_cnt = g0 ? cnt6 : cnt10;
wire        rdcd  = IS_CD && op == 8'hBE;                         /* READ CD: always 2048-byte user data */
wire        x_wr  = op[1] && !rdcd;                               /* WRITE(6/10) (READ CD has bit 1 set too) */
wire [33:0] xs_lba = (bs2k || rdcd) ? {x_lba, 2'b00} : {2'b00, x_lba};      /* in image sectors */
wire [18:0] xs_cnt = (bs2k || rdcd) ? {x_cnt, 2'b00} : {2'b00, x_cnt};
wire        x_bad  = xs_lba + {15'h0, xs_cnt} > {2'b00, disk_size};

task check(input [3:0] key, input [7:0] asc);
    begin
        s_key <= key; s_asc <= asc; stat_byte <= 8'h02; st <= T_STAT;
    end
endtask

task gen(input [2:0] k, input [7:0] n, input [7:0] alloc);
    begin
        gk <= k; gi <= 8'h0;
        glen <= (alloc < n) ? alloc : n;
        stat_byte <= 8'h00;
        st <= (alloc == 8'h0) ? T_STAT : T_GEN;
    end
endtask

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        st <= T_FREE; connected <= 1'b0; ci <= 4'h0;
        stat_byte <= 8'h0; s_key <= 4'h0; s_asc <= 8'h0; rs_key <= 4'h0; rs_asc <= 8'h0;
        bs2k <= IS_CD; dpos <= 16'h0; pg30 <= 1'b0; pg2a <= 1'b0; toc_msf <= 1'b0; toc_fmt <= 2'd0;
        cd_n <= 30'h0; msf_rem <= 32'h0; msf_m <= 8'h0; msf_s <= 8'h0; msf_done <= 1'b0; present_q <= 1'b0;
        cur_lba <= 32'h0; left <= 19'h0; nblk <= 5'h0; bi <= 13'h0; hi_byte <= 8'h0;
        is_write <= 1'b0; gk <= 3'h0; gi <= 8'h0; glen <= 8'h0; lun_bad <= 1'b0; disc <= 16'h0;
        blk_req <= 1'b0; blk_write <= 1'b0; blk_lba <= 32'h0; blk_cnt <= 5'h0;
        a_we <= 1'b0; a_waddr <= 12'h0; a_wdata <= 16'h0;
        seen <= 1'b0; ejected <= 1'b0; ua <= 1'b0;
    end else begin
        a_we <= 1'b0;

        /* CD size in 2048-byte blocks and lead-out MSF, by repeated subtraction */
        present_q <= disk_present;
        if (disk_present && !present_q) begin
            cd_n     <= disk_size[31:2];
            msf_rem  <= {2'b00, disk_size[31:2]} + 32'd150;
            msf_m    <= 8'h0;
            msf_s    <= 8'h0;
            msf_done <= 1'b0;
            bs2k     <= IS_CD;
            seen     <= 1'b1;
            ejected  <= 1'b0;
            if (IS_CD && seen) ua <= 1'b1;         /* a new disc (not the first since reset) */
        end else if (present_q && !msf_done) begin
            if (msf_rem >= 32'd4500)    begin msf_rem <= msf_rem - 32'd4500; msf_m <= msf_m + 8'h1; end
            else if (msf_rem >= 32'd75) begin msf_rem <= msf_rem - 32'd75;   msf_s <= msf_s + 8'h1; end
            else msf_done <= 1'b1;
        end

        case (st)
        T_FREE: if (sel && on_bus) begin
            connected <= 1'b1;
            ci <= 4'h0;
            st <= sel_atn ? T_MSGOUT : T_CMD;
        end

        T_MSGOUT: if (in_wr && in_last) st <= T_CMD;

        T_CMD: if (in_wr) begin
            cdb[ci] <= in_data;
            ci <= ci + 4'h1;
            if (ci + 4'h1 == cdb_len(ci == 4'h0 ? in_data : cdb[0])) st <= T_EXEC;
        end

        T_EXEC: begin
            lun_bad   <= cdb[1][7:5] != 3'h0;
            stat_byte <= 8'h00;
            if (cdb[1][7:5] != 3'h0 && op != 8'h12 && op != 8'h03)
                check(4'h5, 8'h25);
            else if (IS_CD && ua && op != 8'h12 && op != 8'h03) begin
                ua <= 1'b0;
                check(4'h6, 8'h28);                 /* UNIT ATTENTION: medium may have changed */
            end else if (IS_CD && !has_disc && (op == 8'h00 || op == 8'h08 || op == 8'h28 || op == 8'hA8 ||
                                               op == 8'h25 || op == 8'h43 || op == 8'hBE))
                check(4'h2, 8'h3A);                 /* NOT READY: medium not present */
            else case (op)
            8'h00, 8'h01, 8'h04, 8'h0B, 8'h16, 8'h17, 8'h1E, 8'h2B, 8'h2F, 8'h35:
                st <= T_STAT;
            8'h1B: begin                        /* START STOP UNIT: byte 4 bit 1 LoEj, bit 0 Start */
                if (IS_CD && cdb[4][1]) begin
                    if (!cdb[4][0]) ejected <= 1'b1;
                    else if (ejected && disk_present) begin ejected <= 1'b0; ua <= 1'b1; end
                end
                st <= T_STAT;
            end
            8'h03: begin
                gen(G_SENSE, 8'd18, cdb[4]);
                if (IS_CD && ua && s_key == 4'h0) begin   /* pending UNIT ATTENTION is the sense */
                    rs_key <= 4'h6; rs_asc <= 8'h28; ua <= 1'b0;
                end else begin
                    rs_key <= s_key; rs_asc <= s_asc;
                end
                s_key <= 4'h0; s_asc <= 8'h0;    /* sense is cleared once read */
            end
            8'h12: gen(G_INQ, 8'd36, cdb[4]);
            8'h1A: begin
                pg30 <= cdb[2][5:0] == 6'h30;
                pg2a <= IS_CD && cdb[2][5:0] == 6'h2A;
                gen(G_MS6, (cdb[2][5:0] == 6'h30) ? 8'd36 :
                           (IS_CD && cdb[2][5:0] == 6'h2A) ? 8'd24 : 8'd12, cdb[4]);
            end
            8'h5A: begin
                pg2a <= IS_CD && cdb[2][5:0] == 6'h2A;
                gen(G_MS10, (IS_CD && cdb[2][5:0] == 6'h2A) ? 8'd28 : 8'd16,
                    (cdb[7] != 8'h0) ? 8'hFF : cdb[8]);
            end
            8'h25: gen(G_CAP, 8'd8, 8'd8);
            8'h43: if (!IS_CD) check(4'h5, 8'h20);
                   else begin
                       toc_msf <= cdb[1][1];
                       toc_fmt <= (cdb[9][7:6] == 2'd2 || cdb[2][3:0] == 4'd2) ? 2'd2 :
                                  (cdb[9][7:6] == 2'd1 || cdb[2][3:0] == 4'd1) ? 2'd1 : 2'd0;
                       gen(G_TOC, (cdb[9][7:6] == 2'd2 || cdb[2][3:0] == 4'd2) ? 8'd48 :
                                  (cdb[9][7:6] == 2'd1 || cdb[2][3:0] == 4'd1) ? 8'd12 : 8'd20,
                           (cdb[7] != 8'h0) ? 8'hFF : cdb[8]);
                   end
            8'hBB: if (IS_CD) st <= T_STAT; else check(4'h5, 8'h20);
            8'h15, 8'h55: begin
                disc <= (op == 8'h15) ? {8'h0, cdb[4]} : {cdb[7], cdb[8]};
                dpos <= (op == 8'h15) ? 16'd0 : 16'hFFFC;        /* (10): 4 more header bytes */
                st   <= ((op == 8'h15) ? (cdb[4] == 8'h0) : ({cdb[7], cdb[8]} == 16'h0)) ? T_STAT : T_DISCARD;
            end
            8'h08, 8'h28, 8'h0A, 8'h2A, 8'hA8, 8'hBE: begin
                /* READ CD (MMC, the Mac ROM's ATAPI boot read): only user data without sync/header/subchannel
                   (byte 9 = 0x10), any or Mode 1 expected sector type */
                if (op == 8'hBE && (!IS_CD || cdb[9][7:3] != 5'h02 || cdb[10][2:0] != 3'h0)) check(4'h5, 8'h24);
                else if (x_cnt == 17'h0) st <= T_STAT;
                else if (wprot && x_wr) check(4'h7, 8'h27);          /* write protected */
                else if (x_bad) check(4'h5, 8'h21);
                else begin
                    cur_lba  <= xs_lba[31:0];
                    left     <= xs_cnt;
                    is_write <= x_wr;
                    bi       <= 13'h0;
                    if (x_wr) begin
                        nblk <= min5(xs_cnt, BUF_SECTORS);
                        st   <= T_DOUT;
                    end else
                        st   <= T_FETCH;
                end
            end
            default: check(4'h5, 8'h20);
            endcase
        end

        T_GEN: if (out_rd) begin
            gi <= gi + 8'h1;
            if (gi + 8'h1 == glen) st <= T_STAT;
        end

        T_DISCARD: if (in_wr) begin
            disc <= disc - 16'h1;
            dpos <= dpos + 16'h1;
            /* block descriptor block length, middle byte: 08 = 2048, 02 = 512 */
            if (IS_CD && dpos == 16'd10) begin
                if (in_data == 8'h08) bs2k <= 1'b1;
                else if (in_data == 8'h02) bs2k <= 1'b0;
            end
            if (disc == 16'h1) st <= T_STAT;
        end

        T_FETCH: begin
            if (!blk_req) begin
                blk_req   <= 1'b1;
                blk_write <= 1'b0;
                blk_lba   <= cur_lba;
                blk_cnt   <= min5(left, BUF_SECTORS);
                nblk      <= min5(left, BUF_SECTORS);
            end else if (blk_ack) begin
                blk_req <= 1'b0;
                cur_lba <= cur_lba + {27'h0, nblk};
                left    <= left - {14'h0, nblk};
                bi      <= 13'h0;
                st      <= T_DIN;
            end
        end

        T_DIN: if (out_rd) begin
            bi <= bi + 13'h1;
            if (bi + 13'h1 == {nblk, 9'h0}) st <= (left != 19'h0) ? T_FETCH : T_STAT;
        end

        T_DOUT: if (in_wr) begin
            if (!bi[0]) hi_byte <= in_data;
            else begin
                a_we    <= 1'b1;
                a_waddr <= bi[12:1];
                a_wdata <= {hi_byte, in_data};
            end
            bi <= bi + 13'h1;
            if (bi + 13'h1 == {nblk, 9'h0}) st <= T_STORE;
        end

        T_STORE: begin
            if (!blk_req) begin
                blk_req   <= 1'b1;
                blk_write <= 1'b1;
                blk_lba   <= cur_lba;
                blk_cnt   <= nblk;
            end else if (blk_ack) begin
                blk_req <= 1'b0;
                cur_lba <= cur_lba + {27'h0, nblk};
                left    <= left - {14'h0, nblk};
                bi      <= 13'h0;
                if (left == {14'h0, nblk}) st <= T_STAT;
                else begin
                    nblk <= min5(left - {14'h0, nblk}, BUF_SECTORS);
                    st   <= T_DOUT;
                end
            end
        end

        T_STAT:  if (out_rd) st <= T_MSGIN;
        T_MSGIN: if (out_rd) st <= T_WAITFREE;
                 else if (release_bus) begin    /* BusFree without MessageIn (OF 2.0f1), as DingusPPC */
                     connected <= 1'b0;
                     st <= T_FREE;
                 end
        T_WAITFREE: if (release_bus) begin
            connected <= 1'b0;
            st <= T_FREE;
        end
        default: st <= T_FREE;
        endcase

        if (bus_reset || (present_q && !disk_present) || !on_bus) begin
            st <= T_FREE;
            connected <= 1'b0;
            blk_req <= 1'b0;
        end
    end
end

endmodule

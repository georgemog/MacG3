/*
 * ata.v -- Heathrow IDE channel with one ATA hard disk (master)
 *
 * One 4 KB Heathrow cell (+0x20000 IDE0 / +0x21000 IDE1). Registers are one
 * byte each at offset reg << 4 (PPC accesses them with lbz/stb):
 *   0x000 data (16 bit)   0x010 error / features   0x020 sector count
 *   0x030 sector / LBA 7:0   0x040 cyl lo / LBA 15:8   0x050 cyl hi / LBA 23:16
 *   0x060 device/head (bit 4 DEV, bit 6 LBA)   0x070 status / command
 *   0x160 alt status / device control (nIEN bit 1, SRST bit 2)
 *   0x200 Apple timing configuration (32 bit, stored, read back)
 * Anything else in the cell acks and reads 0.
 *
 * Data register byte order: a 16-bit read returns sector bytes 2i (bits
 * 15:8) and 2i+1 (bits 7:0), i.e. the disk byte stream in memory order for
 * a PPC lhz (IDENTIFY words, which are little-endian, read byte-swapped).
 * DMA moves the same byte stream. Behaviour checked against the DingusPPC
 * pmg3dt trace (reference only; nothing copied): ROM probe of the reset
 * signature, IDENTIFY, INITIALIZE DEVICE PARAMETERS, PIO READ of block 0.
 *
 * Device: master only (DEV = 1 selects an absent slave: status reads 0,
 * commands other than EXECUTE DIAGNOSTIC are ignored). Reset signature
 * count 1, sector 1, cylinder 0, error 01, status 50. LBA28 and CHS
 * (translation from IDENTIFY defaults: 16 heads, 63 sectors, or what
 * INITIALIZE DEVICE PARAMETERS set). Commands:
 *   20/21 READ SECTORS, 30/31 WRITE SECTORS (one sector per DRQ block)
 *   C4 READ MULTIPLE, C5 WRITE MULTIPLE (SET MULTIPLE C6: 0/1/2/4/8/16)
 *   C8/C9 READ DMA, CA/CB WRITE DMA (multiword DMA through DBDMA)
 *   EC IDENTIFY DEVICE, 91 INITIALIZE DEVICE PARAMETERS, EF SET FEATURES,
 *   40/41 READ VERIFY, 1x RECALIBRATE, 7x SEEK, 90 EXECUTE DIAGNOSTIC,
 *   E0-E3/E6/94-99 power, E5 CHECK POWER MODE (count FF), E7/EA FLUSH;
 *   anything else (A0/A1 packet commands too) aborts (ERR, error 04).
 * Out-of-range sectors: IDNF (error 10). INTRQ: set at each PIO data block
 * (read), after each written block / at command end, cleared by reading
 * status or writing a command; irq = INTRQ & !nIEN.
 *
 * Sector buffer: BUF_SECTORS x 512 bytes as 16-bit words; port A = drive
 * (PIO, DMA, IDENTIFY), port B = block-device host. One DRQ / DMA block is
 * at most BUF_SECTORS sectors.
 *
 * Block-device port (sd_* style; the sim serves it from an image file, the
 * board from the HPS): the drive raises blk_req with blk_write, blk_lba and
 * blk_cnt (1..BUF_SECTORS) and holds it until a one-clock blk_ack.
 *   read:  host writes blk_cnt * 256 words into the buffer (blk_buf_addr =
 *          word index, blk_buf_wdata, blk_buf_we), then acks.
 *   write: host reads the words (blk_buf_rdata = word at the blk_buf_addr
 *          of the previous clock), then acks.
 * disk_present / disk_size (sectors) come from the host; no disk = the
 * task file reads 0 (as the empty channel did before this model).
 *
 * DBDMA device side (channel 11 / 12): input = disk read (dma_rdata holds
 * the next 4 stream bytes left-justified, dma_stb consumes dma_nbytes);
 * output = disk write (dma_wdata left-justified, dma_nbytes appended).
 */
`include "macg3_bus.vh"

module ata #(
    parameter BUF_SECTORS = 16
) (
    input  wire        clk,
    input  wire        rst_n,

    /* bus slave; addr = offset inside the 4 KB cell */
    input  wire [11:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,

    output wire        irq,

    /* DBDMA device stream */
    output wire        dma_ready,
    input  wire        dma_stb,
    input  wire [31:0] dma_wdata,
    input  wire [2:0]  dma_nbytes,
    output wire [31:0] dma_rdata,

    /* block device (host) */
    input  wire        disk_present,
    input  wire [31:0] disk_size,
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

localparam BUFW = BUF_SECTORS * 256;          /* words */

/* status bits */
localparam [7:0] S_BSY = 8'h80, S_DRDY = 8'h40, S_DSC = 8'h10, S_DRQ = 8'h08, S_ERR = 8'h01;
localparam [7:0] E_ABRT = 8'h04, E_IDNF = 8'h10;

localparam [3:0] ST_IDLE = 4'd0, ST_DELAY = 4'd1, ST_IDENT = 4'd2, ST_FETCH = 4'd3,
                 ST_PIO_IN = 4'd4, ST_DMA_IN = 4'd5, ST_PIO_OUT = 4'd6, ST_DMA_OUT = 4'd7,
                 ST_STORE = 4'd8, ST_GEOM = 4'd9;

/* ---------------- sector buffer ---------------- */
(* ramstyle = "M10K, no_rw_check" *) reg [15:0] sbuf [0:BUFW-1];
reg [11:0] a_addr;                 /* port A read address (combinational mux) */
reg [15:0] a_q;                    /* sbuf[a_addr] of the previous clock */
reg [12:0] a_qaddr;
reg        a_we;
reg [11:0] a_waddr;
reg [15:0] a_wdata;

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

/* ---------------- task file ---------------- */
reg [7:0]  r_feat, r_count, r_sec, r_cyl_lo, r_cyl_hi, r_dh, r_err, r_stat, r_ctl;
reg [31:0] r_tcfg;
reg        intrq;
reg [3:0]  st;
reg [7:0]  dly;

/* geometry: default 16 heads x 63 sectors, cylinders = size / 1008 (max 16383),
   computed by repeated subtraction when a disk appears */
reg [15:0] g_cyls;
reg [31:0] g_rem;
reg        g_done;
reg [4:0]  l_heads;                /* translation in use (INIT DEVICE PARAMS) */
reg [7:0]  l_spt;
reg [4:0]  mult;                   /* READ/WRITE MULTIPLE block size, 0 = off */
reg        present_q;

/* command state */
reg [31:0] cur_lba;
reg [8:0]  left;                   /* sectors still to fetch / store */
reg [4:0]  nblk;                   /* sectors in the current block */
reg [12:0] pw;                     /* PIO word index in the block */
reg [7:0]  ik;                     /* IDENTIFY fill index */
reg        cmd_dma, cmd_wr, cmd_mult;

/* DMA input prefetch queue (disk -> DBDMA), runs across blocks */
reg [63:0] dq;
reg [3:0]  dqn;
reg [12:0] rd_wp;                  /* next buffer word to queue */
reg [12:0] rd_end;                 /* words in the current block */
reg [17:0] in_left;                /* bytes not yet taken by the DBDMA */
reg        dma_in;
/* DMA output assembler (DBDMA -> disk) */
reg [63:0] wq;
reg [3:0]  wqn;
reg [12:0] wr_wp;
reg [17:0] out_left;               /* bytes still expected from the DBDMA */
reg        dma_out;

wire sel_master = !r_dh[4];
wire [7:0] reg_ix = addr[11:4];
wire [15:0] blk_words = {nblk, 8'h00};

assign irq = intrq && !r_ctl[1] && disk_present;
assign dma_rdata = dq[63:32];
assign dma_ready = !dma_stb &&
    ((dma_in && (dqn >= 4'd4 || (dqn != 4'd0 && {14'h0, dqn} == in_left))) ||
     (dma_out && st == ST_DMA_OUT && out_left != 18'h0 && wqn < 4'd2));

always @(*) begin
    if (st == ST_PIO_IN) a_addr = pw[11:0];
    else                 a_addr = rd_wp[11:0];
end

/* IDENTIFY DEVICE data */
localparam [319:0] MODEL  = "MacG3 sim ATA disk                      ";
localparam [159:0] SERIAL = "MACG3000000000000001";
localparam [63:0]  FWREV  = "P2      ";
function [15:0] ident(input [7:0] i, input [15:0] cyl, input [31:0] size, input [4:0] mul,
                      input [4:0] hd, input [7:0] spt, input [31:0] ccap);
    begin
        ident = 16'h0;
        if (i >= 8'd27 && i <= 8'd46)
            ident = {MODEL[319 - 16 * (i - 27) -: 8], MODEL[311 - 16 * (i - 27) -: 8]};
        else if (i >= 8'd10 && i <= 8'd19)
            ident = {SERIAL[159 - 16 * (i - 10) -: 8], SERIAL[151 - 16 * (i - 10) -: 8]};
        else if (i >= 8'd23 && i <= 8'd26)
            ident = {FWREV[63 - 16 * (i - 23) -: 8], FWREV[55 - 16 * (i - 23) -: 8]};
        else case (i)
            8'd0:  ident = 16'h0040;            /* fixed disk */
            8'd1:  ident = cyl;
            8'd3:  ident = 16'd16;
            8'd6:  ident = 16'd63;
            8'd47: ident = 16'h8000 | BUF_SECTORS; /* max multiple */
            8'd49: ident = 16'h0300;            /* LBA, DMA */
            8'd51: ident = 16'h0200;            /* PIO mode 2 timing */
            8'd53: ident = 16'h0003;            /* words 54-58 and 64-70 valid */
            8'd54: ident = cyl;                 /* current translation (OF 2.0f1's */
            8'd55: ident = {11'h0, hd};         /* ata-disk sizes the disk from */
            8'd56: ident = {8'h0, spt};         /* the current capacity, 57-58) */
            8'd57: ident = ccap[15:0];
            8'd58: ident = ccap[31:16];
            8'd59: ident = (mul != 5'd0) ? {8'h01, 3'b000, mul} : 16'h0000;
            8'd60: ident = size[15:0];
            8'd61: ident = size[31:16];
            8'd63: ident = 16'h0407;            /* MW DMA 0-2, mode 2 selected */
            8'd64: ident = 16'h0003;            /* PIO 3, 4 */
            8'd65: ident = 16'd120;
            8'd66: ident = 16'd120;
            8'd67: ident = 16'd120;
            8'd68: ident = 16'd120;
            8'd80: ident = 16'h001E;            /* ATA-1..4 */
            default: ident = 16'h0;
        endcase
    end
endfunction

function [15:0] bswap16(input [15:0] v); bswap16 = {v[7:0], v[15:8]}; endfunction

/* CHS -> LBA with the current translation and the range check, computed
   continuously from the task file in three registered stages (two
   multiplies and a 33-bit compare do not fit one 66 MHz clock). A command
   runs CMD_LAT clocks after its command-register write (BSY meanwhile, as on
   a drive), by which time the task file written before it has propagated. */
reg  [20:0] lp_ch;                 /* cyl * heads + head */
reg  [31:0] lp_lba, cmd_lba;
reg         lp_chs_bad, cmd_range_bad;
wire [8:0]  cmd_cnt = (r_count == 8'h0) ? 9'd256 : {1'b0, r_count};
always @(posedge clk) begin
    lp_ch      <= {r_cyl_hi, r_cyl_lo} * l_heads + {17'h0, r_dh[3:0]};
    lp_chs_bad <= !r_dh[6] && (r_sec == 8'h0 || r_sec > l_spt || {4'h0, r_dh[3:0]} >= {3'h0, l_heads});
    lp_lba     <= r_dh[6] ? {4'h0, r_dh[3:0], r_cyl_hi, r_cyl_lo, r_sec}
                          : {11'h0, lp_ch} * l_spt + {24'h0, r_sec} - 32'd1;
    cmd_lba       <= lp_lba;
    cmd_range_bad <= lp_chs_bad || ({1'b0, lp_lba} + {24'h0, cmd_cnt} > {1'b0, disk_size});
end
localparam [2:0] CMD_LAT = 3'd5;
reg  [7:0] cw;                     /* command byte being started */
reg  [2:0] cmd_wait;

function [4:0] min5(input [8:0] a, input [4:0] b);
    min5 = (a < {4'h0, b}) ? a[4:0] : b;
endfunction

/* task file write targets */
wire wr_tf  = we && disk_present;

reg [63:0] q, wqv;
reg [3:0]  qn, wn;
reg [17:0] il, ol;
reg        take;

task finish_ok;
    begin
        r_stat <= S_DRDY | S_DSC;
        intrq  <= 1'b1;
        st     <= ST_IDLE;
        dma_in <= 1'b0;
        dma_out <= 1'b0;
    end
endtask

task finish_err(input [7:0] e);
    begin
        r_err  <= e;
        r_stat <= S_DRDY | S_DSC | S_ERR;
        intrq  <= 1'b1;
        st     <= ST_IDLE;
        dma_in <= 1'b0;
        dma_out <= 1'b0;
    end
endtask

task signature;
    begin
        r_count  <= 8'h01;
        r_sec    <= 8'h01;
        r_cyl_lo <= 8'h00;
        r_cyl_hi <= 8'h00;
        r_dh     <= 8'h00;
        r_err    <= 8'h01;
        r_stat   <= S_DRDY | S_DSC;
    end
endtask

/* current capacity (IDENTIFY words 57-58) = cylinders x current heads x sectors, registered */
reg [31:0] cur_cap;
always @(posedge clk) cur_cap <= g_cyls * l_heads * l_spt;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rdata <= 32'h0; ack <= 1'b0;
        r_feat <= 8'h0; r_ctl <= 8'h0; r_tcfg <= 32'h0;
        r_count <= 8'h01; r_sec <= 8'h01; r_cyl_lo <= 8'h0; r_cyl_hi <= 8'h0;
        r_dh <= 8'h0; r_err <= 8'h01; r_stat <= S_DRDY | S_DSC;
        intrq <= 1'b0; st <= ST_IDLE; dly <= 8'h0;
        g_cyls <= 16'h0; g_rem <= 32'h0; g_done <= 1'b0; present_q <= 1'b0;
        l_heads <= 5'd16; l_spt <= 8'd63; mult <= 5'd0;
        cur_lba <= 32'h0; left <= 9'h0; nblk <= 5'h0; pw <= 13'h0; ik <= 8'h0;
        cmd_dma <= 1'b0; cmd_wr <= 1'b0; cmd_mult <= 1'b0;
        dq <= 64'h0; dqn <= 4'h0; rd_wp <= 13'h0; rd_end <= 13'h0; in_left <= 18'h0; dma_in <= 1'b0;
        wq <= 64'h0; wqn <= 4'h0; wr_wp <= 13'h0; out_left <= 18'h0; dma_out <= 1'b0;
        blk_req <= 1'b0; blk_write <= 1'b0; blk_lba <= 32'h0; blk_cnt <= 5'h0;
        a_we <= 1'b0; a_waddr <= 12'h0; a_wdata <= 16'h0;
        cw <= 8'h0; cmd_wait <= 3'd0;
    end else begin
        ack  <= 1'b0;
        a_we <= 1'b0;
        if (cmd_wait != 3'd0) cmd_wait <= cmd_wait - 3'd1;

        /* geometry when a disk appears */
        present_q <= disk_present;
        if (disk_present && !present_q) begin
            g_cyls <= 16'h0; g_rem <= disk_size; g_done <= 1'b0;
            l_heads <= 5'd16; l_spt <= 8'd63;
        end else if (!g_done && present_q) begin
            if (g_rem >= 32'd1008 && g_cyls != 16'd16383) begin
                g_rem  <= g_rem - 32'd1008;
                g_cyls <= g_cyls + 16'd1;
            end else
                g_done <= 1'b1;
        end

        /* ---------- DMA input queue (consume, then refill) ---------- */
        q = dq; qn = dqn; il = in_left;
        if (dma_in && dma_stb) begin
            q  = q << (8 * dma_nbytes);
            qn = qn - {1'b0, dma_nbytes};
            il = il - {15'h0, dma_nbytes};
        end
        take = dma_in && st == ST_DMA_IN && rd_wp != rd_end && a_qaddr == {1'b0, rd_wp[11:0]} && qn <= 4'd6;
        if (take) begin
            q  = q | ({a_q, 48'h0} >> (8 * qn));
            qn = qn + 4'd2;
            rd_wp <= rd_wp + 13'd1;
        end
        dq <= q; dqn <= qn; in_left <= il;

        /* ---------- DMA output assembler (append, then drain) ---------- */
        wqv = wq; wn = wqn; ol = out_left;
        if (dma_out && dma_stb) begin
            wqv = wqv | ({dma_wdata, 32'h0} >> (8 * wn));
            wn  = wn + {1'b0, dma_nbytes};
            ol  = ol - {15'h0, dma_nbytes};
        end
        if (dma_out && st == ST_DMA_OUT && wn >= 4'd2 && wr_wp != {nblk, 8'h00}) begin
            a_we    <= 1'b1;
            a_waddr <= wr_wp[11:0];
            a_wdata <= wqv[63:48];
            wqv = wqv << 16;
            wn  = wn - 4'd2;
            wr_wp <= wr_wp + 13'd1;
        end
        wq <= wqv; wqn <= wn; out_left <= ol;

        /* ---------- bus ---------- */
        if (re || we) ack <= 1'b1;
        if (re) begin
            rdata <= 32'h0;
            if (reg_ix == 8'h20)
                rdata <= r_tcfg;
            else if (disk_present) begin
                case (reg_ix)
                8'h00: if (st == ST_PIO_IN && sel_master) begin
                           rdata <= {16'h0, a_q};
                           if (pw + 13'd1 == blk_words[12:0]) begin
                               if (left != 9'h0) begin
                                   r_stat <= S_BSY | S_DRDY | S_DSC;
                                   st     <= ST_FETCH;
                               end else begin
                                   r_stat <= S_DRDY | S_DSC;
                                   st     <= ST_IDLE;
                               end
                           end
                           pw <= pw + 13'd1;
                       end else
                           rdata <= 32'h0000FFFF;
                8'h01: rdata <= {24'h0, r_err};
                8'h02: rdata <= {24'h0, r_count};
                8'h03: rdata <= {24'h0, r_sec};
                8'h04: rdata <= {24'h0, r_cyl_lo};
                8'h05: rdata <= {24'h0, r_cyl_hi};
                8'h06: rdata <= {24'h0, r_dh};
                8'h07: begin
                           rdata <= sel_master ? {24'h0, r_stat} : 32'h0;
                           if (sel_master) intrq <= 1'b0;
                       end
                8'h16: rdata <= sel_master ? {24'h0, r_stat} : 32'h0;
                default: ;
                endcase
            end
        end

        if (we && reg_ix == 8'h20) r_tcfg <= wdata;

        if (wr_tf && reg_ix == 8'h16) begin
            r_ctl <= wdata[7:0];
            if (wdata[2]) begin                     /* SRST asserted */
                st      <= ST_IDLE;
                r_stat  <= S_BSY;
                intrq   <= 1'b0;
                dma_in  <= 1'b0;
                dma_out <= 1'b0;
                blk_req <= 1'b0;
                cmd_wait <= 3'd0;                   /* drop a command not yet started */
            end else if (r_ctl[2]) begin            /* SRST released */
                signature;
                mult    <= 5'd0;
                l_heads <= 5'd16;
                l_spt   <= 8'd63;
            end
        end

        if (wr_tf && !r_stat[7] && st == ST_IDLE) begin
            case (reg_ix)
            8'h01: r_feat   <= wdata[7:0];
            8'h02: r_count  <= wdata[7:0];
            8'h03: r_sec    <= wdata[7:0];
            8'h04: r_cyl_lo <= wdata[7:0];
            8'h05: r_cyl_hi <= wdata[7:0];
            8'h06: r_dh     <= wdata[7:0];
            default: ;
            endcase
        end

        /* PIO data write */
        if (wr_tf && reg_ix == 8'h00 && st == ST_PIO_OUT && sel_master) begin
            a_we    <= 1'b1;
            a_waddr <= pw[11:0];
            a_wdata <= wdata[15:0];
            pw      <= pw + 13'd1;
            if (pw + 13'd1 == blk_words[12:0]) begin
                r_stat <= S_BSY | S_DRDY | S_DSC;
                st     <= ST_STORE;
            end
        end

        /* command */
        if (wr_tf && reg_ix == 8'h07 && !r_stat[7] && st == ST_IDLE &&
            (sel_master || wdata[7:0] == 8'h90)) begin
            intrq    <= 1'b0;
            cw       <= wdata[7:0];
            r_stat   <= S_BSY | S_DRDY | S_DSC;
            cmd_wait <= CMD_LAT;
        end
        if (cmd_wait == 3'd1) begin
            r_err <= 8'h00;
            cmd_dma  <= 1'b0;
            cmd_wr   <= 1'b0;
            cmd_mult <= 1'b0;
            casez (cw[7:0])
            8'hEC: begin
                r_stat <= S_BSY | S_DRDY | S_DSC;
                ik <= 8'h0;
                st <= ST_IDENT;
            end
            8'h20, 8'h21, 8'hC4, 8'hC8, 8'hC9,
            8'h30, 8'h31, 8'hC5, 8'hCA, 8'hCB: begin
                if ((cw[7:0] == 8'hC4 || cw[7:0] == 8'hC5) && mult == 5'd0)
                    finish_err(E_ABRT);
                else if (cmd_range_bad)
                    finish_err(E_IDNF);
                else begin
                    cur_lba  <= cmd_lba;
                    left     <= cmd_cnt;
                    cmd_dma  <= cw[7:4] == 4'hC && cw[3];
                    cmd_wr   <= cw[7:4] == 4'h3 || cw[7:0] == 8'hC5 || cw[7:0] == 8'hCA || cw[7:0] == 8'hCB;
                    cmd_mult <= cw[7:0] == 8'hC4 || cw[7:0] == 8'hC5;
                    if (cw[7:4] == 4'hC && cw[3]) begin
                        /* DMA: whole command through the DBDMA stream */
                        if (cw[1]) begin
                            dma_out  <= 1'b1;
                            out_left <= {cmd_cnt, 9'h0};
                            wq <= 64'h0; wqn <= 4'h0; wr_wp <= 13'h0;
                            nblk     <= min5(cmd_cnt, BUF_SECTORS);
                            r_stat   <= S_BSY | S_DRDY | S_DSC;
                            st       <= ST_DMA_OUT;
                        end else begin
                            dma_in  <= 1'b1;
                            in_left <= {cmd_cnt, 9'h0};
                            dq <= 64'h0; dqn <= 4'h0;
                            r_stat  <= S_BSY | S_DRDY | S_DSC;
                            st      <= ST_FETCH;
                        end
                    end else if (cw[7:4] == 4'h3 || cw[7:0] == 8'hC5) begin
                        /* PIO write: first block needs no interrupt */
                        nblk   <= min5(cmd_cnt, (cw[7:0] == 8'hC5) ? mult : 5'd1);
                        pw     <= 13'h0;
                        r_stat <= S_DRDY | S_DSC | S_DRQ;
                        st     <= ST_PIO_OUT;
                    end else begin
                        r_stat <= S_BSY | S_DRDY | S_DSC;
                        st     <= ST_FETCH;
                    end
                end
            end
            8'h91: begin
                l_heads <= {1'b0, r_dh[3:0]} + 5'd1;
                l_spt   <= r_count;
                r_stat  <= S_BSY | S_DRDY | S_DSC;
                dly <= 8'd16; st <= ST_DELAY;
            end
            8'hC6: begin
                if (r_count == 8'd0 || r_count == 8'd1 || r_count == 8'd2 || r_count == 8'd4 ||
                    r_count == 8'd8 || r_count == 8'd16) begin
                    mult   <= r_count[4:0];
                    r_stat <= S_BSY | S_DRDY | S_DSC;
                    dly <= 8'd16; st <= ST_DELAY;
                end else
                    finish_err(E_ABRT);
            end
            8'h40, 8'h41: begin
                if (cmd_range_bad) finish_err(E_IDNF);
                else begin r_stat <= S_BSY | S_DRDY | S_DSC; dly <= 8'd16; st <= ST_DELAY; end
            end
            8'h90: begin
                signature;
                r_stat <= S_BSY;
                dly <= 8'd32; st <= ST_DELAY;
            end
            8'hE5: begin
                r_count <= 8'hFF;
                r_stat <= S_BSY | S_DRDY | S_DSC; dly <= 8'd16; st <= ST_DELAY;
            end
            8'h1?, 8'h7?, 8'hEF, 8'hE0, 8'hE1, 8'hE2, 8'hE3, 8'hE6, 8'hE7, 8'hEA,
            8'h94, 8'h95, 8'h96, 8'h97, 8'h98, 8'h99: begin
                r_stat <= S_BSY | S_DRDY | S_DSC; dly <= 8'd16; st <= ST_DELAY;
            end
            default: finish_err(E_ABRT);
            endcase
        end

        /* ---------- command engine ---------- */
        case (st)
        ST_DELAY: begin
            if (dly != 8'h0) dly <= dly - 8'h1;
            else             finish_ok;
        end

        ST_IDENT: begin
            if (g_done) begin
                a_we    <= 1'b1;
                a_waddr <= {4'h0, ik};
                a_wdata <= bswap16(ident(ik, g_cyls, disk_size, mult, l_heads, l_spt, cur_cap));   /* LE words */
                ik      <= ik + 8'h1;
                if (ik == 8'hFF) begin
                    nblk   <= 5'd1;
                    left   <= 9'h0;
                    pw     <= 13'h0;
                    r_stat <= S_DRDY | S_DSC | S_DRQ;
                    intrq  <= 1'b1;
                    st     <= ST_PIO_IN;
                end
            end
        end

        ST_FETCH: begin
            if (!blk_req) begin
                blk_req   <= 1'b1;
                blk_write <= 1'b0;
                blk_lba   <= cur_lba;
                blk_cnt   <= min5(left, cmd_dma ? BUF_SECTORS : cmd_mult ? mult : 5'd1);
                nblk      <= min5(left, cmd_dma ? BUF_SECTORS : cmd_mult ? mult : 5'd1);
            end else if (blk_ack) begin
                blk_req <= 1'b0;
                cur_lba <= cur_lba + {27'h0, nblk};
                left    <= left - {4'h0, nblk};
                if (cmd_dma) begin
                    rd_wp  <= 13'h0;
                    rd_end <= {nblk, 8'h00};
                    st     <= ST_DMA_IN;
                end else begin
                    pw     <= 13'h0;
                    r_stat <= S_DRDY | S_DSC | S_DRQ;
                    intrq  <= 1'b1;
                    st     <= ST_PIO_IN;
                end
            end
        end

        ST_DMA_IN: begin
            if (il == 18'h0)
                finish_ok;
            else if (rd_wp == rd_end && !take && left != 9'h0)
                st <= ST_FETCH;
        end

        ST_DMA_OUT: begin
            if (wr_wp == {nblk, 8'h00})
                st <= ST_STORE;
        end

        ST_STORE: begin
            if (!blk_req) begin
                blk_req   <= 1'b1;
                blk_write <= 1'b1;
                blk_lba   <= cur_lba;
                blk_cnt   <= nblk;
            end else if (blk_ack) begin
                blk_req <= 1'b0;
                cur_lba <= cur_lba + {27'h0, nblk};
                left    <= left - {4'h0, nblk};
                if (left == {4'h0, nblk})
                    finish_ok;
                else if (cmd_dma) begin
                    nblk  <= min5(left - {4'h0, nblk}, BUF_SECTORS);
                    wr_wp <= 13'h0;
                    st    <= ST_DMA_OUT;
                end else begin
                    nblk   <= min5(left - {4'h0, nblk}, cmd_mult ? mult : 5'd1);
                    pw     <= 13'h0;
                    r_stat <= S_DRDY | S_DSC | S_DRQ;
                    intrq  <= 1'b1;
                    st     <= ST_PIO_OUT;
                end
            end
        end

        default: ;
        endcase

        if (!disk_present) begin
            st      <= ST_IDLE;
            blk_req <= 1'b0;
            dma_in  <= 1'b0;
            dma_out <= 1'b0;
            intrq   <= 1'b0;
        end
    end
end

endmodule

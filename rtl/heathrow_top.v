/*
 * heathrow_top.v -- Apple Heathrow MacIO ASIC top (BAR = 0xF3000000)
 *
 * Decodes accesses in the Heathrow BAR window [0xF3000000, 0xF4000000)
 * and routes them to sub-blocks.  The BAR base is passed in as a
 * parameter from macg3_top (it reflects what Grackle programmed).
 *
 * Sub-block memory map (offsets from heathrow BAR):
 *   +0x00000..+0x000FF  system registers
 *     +0x010..+0x02F  PIC (heathrow_pic)
 *     +0x034  ID, +0x038 Feature Control, +0x03C Aux Control
 *   +0x08000..+0x08FFF  DBDMA (16 channels x 0x100; engine, memory master)
 *   +0x10000..+0x10FFF  MESH SCSI (mesh.v: disk ID 0 + CD-ROM ID 3, DBDMA channel 0)
 *   +0x11000..+0x11FFF  BMac Ethernet (bmac.v: frames to/from the host window; DBDMA tx 2 / rx 3,
 *                       PIC group 2: 10 BMac, 0/1 tx/rx DMA)
 *   +0x12000..+0x12FFF  ESCC Z85C30, legacy (compatible) addressing
 *   +0x13000..+0x13FFF  ESCC Z85C30, MacRISC addressing (same cell, escc.v)
 *   +0x14000..+0x14FFF  AWACS sound codec interface
 *   +0x15000..+0x15FFF  SWIM3 floppy (swim3.v: one 1.44 MB drive, DBDMA channel 1, PIC source 19)
 *   +0x16000..+0x17FFF  Cuda / 6522 VIA
 *   +0x20000..+0x20FFF  ATA 0 (ata.v: one ATA disk, DBDMA channel 11)
 *   +0x21000..+0x21FFF  ATA 1 (atapi_cd.v: the CD-ROM as an ATAPI drive when cd_atapi = 1,
 *                       DBDMA channel 12, PIC source 14; else an empty bus, reads 0)
 *   +0x60000..+0x7FFFF  NVRAM (8 KB, byte-mapped every 16 bytes)
 *   anything else in the window: ack, reads 0 (no bus timeouts)
 *
 * Register bus: the CPU and the DBDMA engine share it. A DBDMA memory access
 * whose address falls in the Heathrow window (bar) is a device-register
 * access (Mac OS X's AppleMesh writes MESH registers with STORE_QUAD) and is
 * served here instead of going out on dma_* (to RAM). One access at a time;
 * a CPU strobe that arrives while the DBDMA holds the bus waits (the CPU
 * holds addr/wdata until ack), the CPU wins ties. DBDMA data is word-wide in
 * PPC significance with byte enables; the sub-blocks see sub-word accesses
 * right-justified, as CPU byte/halfword accesses.
 *
 * Feature Control Register (+0x38):
 *   Various device enable bits; Phase 2 just stores the value.
 *   Bit layout per Apple Feature Control spec (Heathrow):
 *   bits 2:0 = media bay mode; bit 25 = IDE/ATA enable; etc.
 */
`include "macg3_bus.vh"

module heathrow_top (
    input  wire        clk,
    input  wire        rst_n,

    /* bus slave; full 32-bit guest address */
    input  wire [31:0] bar,       /* Heathrow BAR (window = bar[31:19]) */
    input  wire [31:0] addr,
    input  wire [31:0] wdata,
    output wire [31:0] rdata,
    input  wire        we,
    input  wire        re,
    input  wire [1:0]  size,      /* 0=byte, 1=halfword, 2=word (ID register lanes) */
    output wire        ack,
    output wire        err,

    /* IRQ output (combined from all sub-blocks) */
    output wire        irq_out,
    input  wire        pci_irq,      /* onboard Rage Pro (CRTC_INT_CNTL), PIC source 22 */

    /* ESCC channel A TX (console output in sim) */
    output wire [7:0]  escc_tx_char,
    output wire        escc_tx_valid,
    input  wire        escc_tx_ready,    /* console sink can take a byte (RR0 Tx empty, ch A) */
    input  wire [7:0]  escc_rx_char,
    input  wire        escc_rx_valid,
    output wire        escc_rx_ready,

    /* Cuda PRAM/RTC backdoor (HPS / sim save-restore) */
    input  wire [8:0]  bd_addr,
    input  wire        bd_we,
    input  wire [31:0] ram_size,     /* guest RAM bytes, for the DIMM SPD (cuda_via.v) */
    input  wire        cd_atapi,     /* CD-ROM block unit on IDE1 (ATAPI) instead of MESH ID 3 */
    input  wire [7:0]  bd_wdata,
    output wire [7:0]  bd_rdata,

    /* ADB input events (Cuda keyboard/mouse) */
    input  wire [7:0]  adb_kbd_code,
    input  wire        adb_kbd_stb,
    input  wire [7:0]  adb_mouse_dx,
    input  wire [7:0]  adb_mouse_dy,
    input  wire        adb_mouse_btn,
    input  wire        adb_mouse_stb,

    /* Cuda power control (sticky until rst_n) */
    output wire        pwr_off,
    output wire        pwr_restart,

    /* ATA disk on IDE0: block device served by the host (see ata.v) */
    input  wire        disk_present,
    input  wire [31:0] disk_size,
    output wire        disk_req,
    output wire        disk_write,
    output wire [31:0] disk_lba,
    output wire [4:0]  disk_cnt,
    input  wire        disk_ack,
    input  wire [11:0] disk_buf_addr,
    input  wire [15:0] disk_buf_wdata,
    input  wire        disk_buf_we,
    output wire [15:0] disk_buf_rdata,

    /* SCSI disk on MESH: block device served by the host (see scsi_disk.v) */
    input  wire        scsi_present,
    input  wire [31:0] scsi_size,
    input  wire        scsi_wp,
    output wire        scsi_req,
    output wire        scsi_write,
    output wire [31:0] scsi_lba,
    output wire [4:0]  scsi_cnt,
    input  wire        scsi_ack,
    input  wire [11:0] scsi_buf_addr,
    input  wire [15:0] scsi_buf_wdata,
    input  wire        scsi_buf_we,
    output wire [15:0] scsi_buf_rdata,

    /* SCSI CD-ROM on MESH (ID 3), same protocol */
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
    output wire [15:0] cd_buf_rdata,

    /* floppy (SWIM3): image from the host, one sector per request (see swim3.v) */
    input  wire        fd_mounted,
    input  wire [31:0] fd_sectors,
    input  wire        fd_wp,
    input  wire        fd_eject,
    input  wire        fd_insert,
    input  wire [7:0]  fd_speed,
    output wire [31:0] fd_dbg,
    output wire [31:0] fd_dbg_cnt,
    input  wire        fd_trc_arm,
    input  wire        fd_trc_pop,
    output wire [31:0] fd_trc_q,
    output wire [13:0] fd_trc_n,
    output wire        fd_req,
    output wire        fd_write,
    output wire [31:0] fd_lba,
    input  wire        fd_ack,
    input  wire [11:0] fd_buf_addr,
    input  wire [15:0] fd_buf_wdata,
    input  wire        fd_buf_we,
    output wire [15:0] fd_buf_rdata,

    /* DBDMA memory master (guest physical, see dbdma.v) */
    output wire [31:0] dma_addr,
    output wire        dma_req,
    output wire        dma_we,
    output wire [31:0] dma_wdata,
    output wire [3:0]  dma_be,
    input  wire [31:0] dma_rdata,
    input  wire        dma_ack,

    /* sound out (AWACS) */
    output wire [15:0] audio_l,
    output wire [15:0] audio_r,
    output wire        audio_stb,
    output wire [2:0]  audio_rate,

    /* BMac host window (see bmac.v; the board's LW 0x20000-0x2FFFF, macg3_net) */
    input  wire        net_rst_n,
    input  wire        net_req,
    input  wire        net_we,
    input  wire [15:0] net_addr,
    input  wire [31:0] net_wdata,
    output wire        net_ack,
    output wire [31:0] net_rdata
);

/* ---------------- register bus arbitration (CPU / DBDMA) ---------------- */
wire [31:0] m_addr, m_wdata;
wire        m_req, m_we;
wire [3:0]  m_be;
wire        io_hit = (m_addr[31:19] == bar[31:19]) && (bar != 32'h0);
reg         ib_busy, ib_dma, c_pend, c_pwe, io_cool;
reg  [31:0] ib_rdata;
reg         ib_ack, ib_err;
wire        cpu_stb  = we || re;
wire        cpu_go   = (cpu_stb || c_pend) && !ib_busy;
wire        dma_go   = m_req && io_hit && !ib_busy && !io_cool && !cpu_stb && !c_pend;
wire        sel_dma  = ib_busy ? ib_dma : dma_go;
/* DBDMA word access -> sub-word, right-justified */
wire [1:0]  m_lane  = m_be[3] ? 2'd0 : m_be[2] ? 2'd1 : m_be[1] ? 2'd2 : 2'd3;
wire [1:0]  m_size  = (m_be == 4'b1111) ? 2'd2 :
                      (m_be == 4'b1100 || m_be == 4'b0011) ? 2'd1 : 2'd0;
wire [31:0] m_wsub  = (m_size == 2'd2) ? m_wdata :
                      (m_size == 2'd1) ? {16'h0, m_be[3] ? m_wdata[31:16] : m_wdata[15:0]} :
                                         {24'h0, m_wdata[31 - 8 * m_lane -: 8]};
wire [31:0] i_addr  = sel_dma ? {m_addr[31:2], m_lane} : addr;
wire [31:0] i_wdata = sel_dma ? m_wsub : wdata;
wire [1:0]  i_size  = sel_dma ? m_size : size;
wire        i_we    = cpu_go ? (cpu_stb ? we : c_pwe) : (dma_go && m_we);
wire        i_re    = cpu_go ? (cpu_stb ? re : !c_pwe) : (dma_go && !m_we);
wire        i_ack;                 /* sub-block / local ack of the access in flight */
wire [31:0] i_rdata;
wire        i_err;
assign ack   = i_ack && !ib_dma;
assign rdata = i_rdata;
assign err   = i_err;
wire        io_ack = i_ack && ib_dma;
wire [31:0] io_rdata = (m_size == 2'd2) ? i_rdata :
                       (m_size == 2'd1) ? (m_be[3] ? {i_rdata[15:0], 16'h0} : {16'h0, i_rdata[15:0]}) :
                                          ({i_rdata[7:0], 24'h0} >> (8 * m_lane));
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        ib_busy <= 1'b0; ib_dma <= 1'b0; c_pend <= 1'b0; c_pwe <= 1'b0; io_cool <= 1'b0;
    end else begin
        io_cool <= io_ack;          /* the engine drops m_req the clock after m_ack */
        if (cpu_stb && (ib_busy || c_pend)) begin
            c_pend <= 1'b1;
            c_pwe  <= we;
        end
        if (cpu_go) begin
            ib_busy <= 1'b1; ib_dma <= 1'b0;
            if (!cpu_stb) c_pend <= 1'b0;
        end else if (dma_go) begin
            ib_busy <= 1'b1; ib_dma <= 1'b1;
        end
        if (i_ack) ib_busy <= 1'b0;
    end
end

/* DBDMA memory master: Heathrow-window addresses stay here, the rest go out */
assign dma_addr  = m_addr;
assign dma_req   = m_req && !io_hit;
assign dma_we    = m_we;
assign dma_wdata = m_wdata;
assign dma_be    = m_be;
wire        m_ack   = io_hit ? io_ack : dma_ack;
wire [31:0] m_rdata = io_hit ? io_rdata : dma_rdata;

/* Offset within heathrow window */
wire [23:0] h_off = i_addr[23:0];

/* Sub-block chip-selects */
wire cs_pic   = (h_off[23:8] == 16'h0000);        /* +0x00000..+0x000FF */
wire cs_dbdma = (h_off[23:13] == 11'h004);         /* +0x08000..+0x09FFF (channels in +0x8xxx) */
wire cs_escc  = (h_off[23:13] == 11'h009);         /* +0x12000..+0x13FFF (legacy + MacRISC) */
wire cs_awacs = (h_off[23:12] == 12'h014);         /* +0x14000..+0x14FFF */
wire cs_swim3 = (h_off[23:12] == 12'h015);         /* +0x15000..+0x15FFF */
wire cs_via   = (h_off[23:13] == 11'h00B);          /* +0x16000..+0x17FFF (VIA regs span 8 KB) */
wire cs_mesh  = (h_off[23:12] == 12'h010);         /* +0x10000..+0x10FFF */
wire cs_nvram = (h_off[23:17] == 7'h03);            /* +0x60000..+0x7FFFF */
wire cs_ata0  = (h_off[23:12] == 12'h020);         /* +0x20000..+0x20FFF */
wire cs_ata1  = (h_off[23:12] == 12'h021);         /* +0x21000..+0x21FFF */
wire cs_bmac  = (h_off[23:12] == 12'h011);         /* +0x11000..+0x11FFF */
wire cs_known = cs_pic || cs_dbdma || cs_escc || cs_awacs || cs_swim3 ||
                cs_via || cs_mesh || cs_nvram || cs_ata0 || cs_ata1 || cs_bmac;

/* Misc system registers handled here (little-endian on the chip; kept
   as raw bus values, byte-swapped where the value is defined):
   +0x34 ID (cpu/media-bay/monitor/flat-panel IDs, read-only)
   +0x38 Feature Control, +0x3C Aux Control (stored) */
reg [31:0] fcr, aux_ctrl;
wire cs_id  = cs_pic && (h_off[7:2] == 6'h0D);
wire cs_fcr = cs_pic && (h_off[7:2] == 6'h0E);
wire cs_aux = cs_pic && (h_off[7:2] == 6'h0F);
wire cs_sys = cs_id || cs_fcr || cs_aux;
/* ID: cpu_id 0xF0 (CPUID0-3 pulled up), media bay 0x70, monitor 0x10,
   flat panel 0x70; LE register 0x701070F0 -> PPC-order bytes F0 70 10 70 */
localparam [31:0] HEATHROW_ID_BE = 32'hF0701070;
/* sub-word reads of the ID register, right-justified like other byte cells
   (POST/OF read the byte at +0x35) */
wire [31:0] id_rdata =
    (i_size == 2'd0) ? {24'h0, HEATHROW_ID_BE[31 - 8 * h_off[1:0] -: 8]} :
    (i_size == 2'd1) ? {16'h0, h_off[1] ? HEATHROW_ID_BE[15:0] : HEATHROW_ID_BE[31:16]} :
                     HEATHROW_ID_BE;

/* PIC sub-block */
wire [31:0] pic_rdata;
wire        pic_ack;
wire        irq_pic;
wire        via_irq;
wire        mesh_irq;
wire        ata0_irq;
wire        ata1_irq;
wire        escc_irq_a, escc_irq_b;
wire        bmac_irq;
wire        swim3_irq;
wire [15:0] dma_irq;              /* DBDMA interrupt pulses, by channel */

heathrow_pic u_pic (
    .clk    (clk),
    .rst_n  (rst_n),
    .addr   (h_off[23:0]),
    .wdata  (i_wdata),
    .rdata  (pic_rdata),
    .we     (i_we && cs_pic && !cs_sys),
    .re     (i_re && cs_pic && !cs_sys),
    .ack    (pic_ack),
    .src1   ({9'h0, pci_irq, 2'h0, swim3_irq, via_irq, 1'b0, escc_irq_b, escc_irq_a, ata1_irq, ata0_irq, mesh_irq, 12'h0}),
                                     /* 22 = Rage Pro (OF AAPL,interrupts 0x16), 19 = SWIM3, 18 = VIA/Cuda,
                                        16/15 = SCC B/A, 14 = IDE1, 13 = IDE0, 12 = MESH */
    .src2   ({21'h0, bmac_irq, 10'h0}),  /* 42 = BMac (group 2 bit 10) */
    .dma1_set({1'b0, dma_irq[9:4], dma_irq[12:11], dma_irq[1:0]}),  /* 9..4 audio/ESCC, 3/2 IDE, 1 floppy, 0 MESH */
    .dma2_set(dma_irq[3:2]),                                   /* Ethernet rx/tx */
    .irq_out(irq_pic)
);

/* DBDMA sub-block. Device streams: MESH (channel 0), floppy (1), BMac transmit (2)
   and receive (3), audio out (8), audio in (9, silence) and IDE0 (11); the other
   channels stay ACTIVE on a data descriptor. */
wire [31:0] dbdma_rdata;
wire        dbdma_ack;
wire [15:0] dma_dev_stb;
wire [31:0] dma_dev_wdata;
wire [2:0]  dma_dev_nbytes;
wire        awacs_dma_ready;
wire        awacs_in_ready;
wire [31:0] awacs_in_data;
wire        ata0_dma_ready;
wire [31:0] ata0_dma_rdata;
wire        ata1_dma_ready;
wire [31:0] ata1_dma_rdata;
wire        mesh_dma_ready;
wire [31:0] mesh_dma_rdata;
wire [7:0]  mesh_dma_s;
wire        bmac_tx_ready, bmac_tx_s5;
wire        bmac_rx_ready, bmac_rx_eof, bmac_rx_s6;
wire [31:0] bmac_rx_data;
wire [2:0]  bmac_rx_rcnt;
wire        dma_dev_last;
wire        swim3_dma_ready;
wire [31:0] swim3_dma_rdata;

dbdma u_dbdma (
    .clk       (clk),
    .rst_n     (rst_n),
    .addr      (h_off[23:0]),
    .wdata     (i_wdata),
    .rdata     (dbdma_rdata),
    .we        (i_we && cs_dbdma),
    .re        (i_re && cs_dbdma),
    .ack       (dbdma_ack),
    .m_addr    (m_addr),
    .m_req     (m_req),
    .m_we      (m_we),
    .m_wdata   (m_wdata),
    .m_be      (m_be),
    .m_rdata   (m_rdata),
    .m_ack     (m_ack),
    .dev_ready ({3'h0, ata1_dma_ready, ata0_dma_ready, 1'b0, awacs_in_ready, awacs_dma_ready, 4'h0, bmac_rx_ready, bmac_tx_ready, swim3_dma_ready, mesh_dma_ready}),
    .dev_stb   (dma_dev_stb),
    .dev_wdata (dma_dev_wdata),
    .dev_nbytes(dma_dev_nbytes),
    .dev_last  (dma_dev_last),
    .dev_rdata ({{3{32'h0}}, ata1_dma_rdata, ata0_dma_rdata, 32'h0, awacs_in_data, {5{32'h0}}, bmac_rx_data, 32'h0, swim3_dma_rdata, mesh_dma_rdata}),
    .dev_eof   ({12'h0, bmac_rx_eof, 3'b000}),
    .dev_rcnt  ({{12{3'b000}}, bmac_rx_rcnt, {3{3'b000}}}),
    .dev_s     ({{12{8'h00}}, 1'b0, bmac_rx_s6, 6'h00, 2'b00, bmac_tx_s5, 5'h00, 8'h00, mesh_dma_s}),
    .dev_s_en  ({{12{8'h00}}, 8'h40, 8'h20, 8'h00, 8'hE0}),
    .irq       (dma_irq)
);

/* ESCC sub-block */
wire [31:0] escc_rdata;
wire        escc_ack;
wire [7:0]  escc_tx_char_w;
wire        escc_tx_valid_w;

escc u_escc (
    .clk      (clk),
    .rst_n    (rst_n),
    .addr     (h_off[23:0]),
    .wdata    (i_wdata),
    .rdata    (escc_rdata),
    .we       (i_we && cs_escc),
    .re       (i_re && cs_escc),
    .ack      (escc_ack),
    .tx_char  (escc_tx_char_w),
    .tx_valid (escc_tx_valid_w),
    .tx_ready (escc_tx_ready),
    .rx_char  (escc_rx_char),
    .rx_valid (escc_rx_valid),
    .rx_ready (escc_rx_ready),
    .irq_a    (escc_irq_a),
    .irq_b    (escc_irq_b)
);

/* AWACS sub-block */
wire [31:0] awacs_rdata;
wire        awacs_ack;

awacs u_awacs (
    .clk    (clk),
    .rst_n  (rst_n),
    .addr   (h_off[23:0]),
    .wdata  (i_wdata),
    .rdata  (awacs_rdata),
    .we     (i_we && cs_awacs),
    .re     (i_re && cs_awacs),
    .ack    (awacs_ack),
    .dma_ready (awacs_dma_ready),
    .dma_stb   (dma_dev_stb[8]),
    .dma_data  (dma_dev_wdata),
    .dma_nbytes(dma_dev_nbytes),
    .in_ready  (awacs_in_ready),
    .in_stb    (dma_dev_stb[9]),
    .in_nbytes (dma_dev_nbytes),
    .in_data   (awacs_in_data),
    .audio_l   (audio_l),
    .audio_r   (audio_r),
    .audio_stb (audio_stb),
    .audio_rate(audio_rate)
);

/* SWIM3 floppy controller + drive, DBDMA channel 1, PIC source 19 */
wire [31:0] swim3_rdata;
wire        swim3_ack;

swim3 u_swim3 (
    .clk          (clk),
    .rst_n        (rst_n),
    .addr         (h_off[23:0]),
    .wdata        (i_wdata),
    .rdata        (swim3_rdata),
    .we           (i_we && cs_swim3),
    .re           (i_re && cs_swim3),
    .ack          (swim3_ack),
    .irq          (swim3_irq),
    .dma_ready    (swim3_dma_ready),
    .dma_stb      (dma_dev_stb[1]),
    .dma_wdata    (dma_dev_wdata),
    .dma_nbytes   (dma_dev_nbytes),
    .dma_rdata    (swim3_dma_rdata),
    .img_mounted  (fd_mounted),
    .img_sectors  (fd_sectors),
    .img_wp       (fd_wp),
    .ctl_eject    (fd_eject),
    .ctl_insert   (fd_insert),
    .ctl_speed    (fd_speed),
    .dbg          (fd_dbg),
    .dbg_cnt      (fd_dbg_cnt),
    .trc_arm      (fd_trc_arm),
    .trc_pop      (fd_trc_pop),
    .trc_q        (fd_trc_q),
    .trc_n        (fd_trc_n),
    .blk_req      (fd_req),
    .blk_write    (fd_write),
    .blk_lba      (fd_lba),
    .blk_ack      (fd_ack),
    .blk_buf_addr (fd_buf_addr),
    .blk_buf_wdata(fd_buf_wdata),
    .blk_buf_we   (fd_buf_we),
    .blk_buf_rdata(fd_buf_rdata)
);

/* Cuda/VIA sub-block */
wire [31:0] via_rdata;
wire        via_ack;

cuda_via u_via (
    .clk    (clk),
    .rst_n  (rst_n),
    .ram_size(ram_size),
    .addr   (h_off[23:0]),
    .wdata  (i_wdata),
    .rdata  (via_rdata),
    .we     (i_we && cs_via),
    .re     (i_re && cs_via),
    .ack    (via_ack),
    .irq_via(via_irq),
    .bd_addr (bd_addr),
    .bd_we   (bd_we),
    .bd_wdata(bd_wdata),
    .bd_rdata(bd_rdata),
    .adb_kbd_code (adb_kbd_code),
    .adb_kbd_stb  (adb_kbd_stb),
    .adb_mouse_dx (adb_mouse_dx),
    .adb_mouse_dy (adb_mouse_dy),
    .adb_mouse_btn(adb_mouse_btn),
    .adb_mouse_stb(adb_mouse_stb),
    .pwr_off      (pwr_off),
    .pwr_restart  (pwr_restart)
);

/* CD-ROM block unit wires (MESH ID 3 or IDE1 ATAPI, mux below) */
wire        m_cd_req, m_cd_write, a_cd_req, a_cd_write;
wire [31:0] m_cd_lba, a_cd_lba;
wire [4:0]  m_cd_cnt, a_cd_cnt;
wire [15:0] m_cd_buf_rdata, a_cd_buf_rdata;

/* MESH SCSI, one disk target */
wire [31:0] mesh_rdata;
wire        mesh_ack;

mesh u_mesh (
    .clk    (clk),
    .rst_n  (rst_n),
    .addr   (h_off[23:0]),
    .wdata  (i_wdata),
    .rdata  (mesh_rdata),
    .we     (i_we && cs_mesh),
    .re     (i_re && cs_mesh),
    .ack    (mesh_ack),
    .irq    (mesh_irq),
    .dma_s  (mesh_dma_s),
    .dma_ready    (mesh_dma_ready),
    .dma_stb      (dma_dev_stb[0]),
    .dma_wdata    (dma_dev_wdata),
    .dma_nbytes   (dma_dev_nbytes),
    .dma_rdata    (mesh_dma_rdata),
    .disk_present (scsi_present),
    .disk_size    (scsi_size),
    .disk_wp      (scsi_wp),
    .blk_req      (scsi_req),
    .blk_write    (scsi_write),
    .blk_lba      (scsi_lba),
    .blk_cnt      (scsi_cnt),
    .blk_ack      (scsi_ack),
    .blk_buf_addr (scsi_buf_addr),
    .blk_buf_wdata(scsi_buf_wdata),
    .blk_buf_we   (scsi_buf_we),
    .blk_buf_rdata(scsi_buf_rdata),
    .cd_present   (cd_present && !cd_atapi),
    .cd_size      (cd_size),
    .cd_req       (m_cd_req),
    .cd_write     (m_cd_write),
    .cd_lba       (m_cd_lba),
    .cd_cnt       (m_cd_cnt),
    .cd_ack       (cd_ack && !cd_atapi),
    .cd_buf_addr  (cd_buf_addr),
    .cd_buf_wdata (cd_buf_wdata),
    .cd_buf_we    (cd_buf_we && !cd_atapi),
    .cd_buf_rdata (m_cd_buf_rdata)
);

/* CD-ROM block unit: MESH ID 3 or the ATAPI drive on IDE1 (cd_atapi) */
assign cd_req       = cd_atapi ? a_cd_req       : m_cd_req;
assign cd_write     = cd_atapi ? a_cd_write     : m_cd_write;
assign cd_lba       = cd_atapi ? a_cd_lba       : m_cd_lba;
assign cd_cnt       = cd_atapi ? a_cd_cnt       : m_cd_cnt;
assign cd_buf_rdata = cd_atapi ? a_cd_buf_rdata : m_cd_buf_rdata;

/* ATA 1: the CD-ROM as an ATAPI drive (master), DBDMA channel 12, PIC source 14 */
wire [31:0] ata1_rdata;
wire        ata1_ack;

atapi_cd u_ata1 (
    .clk          (clk),
    .rst_n        (rst_n),
    .en           (cd_atapi),
    .addr         (h_off[11:0]),
    .wdata        (i_wdata),
    .rdata        (ata1_rdata),
    .we           (i_we && cs_ata1),
    .re           (i_re && cs_ata1),
    .ack          (ata1_ack),
    .irq          (ata1_irq),
    .dma_ready    (ata1_dma_ready),
    .dma_stb      (dma_dev_stb[12]),
    .dma_wdata    (dma_dev_wdata),
    .dma_nbytes   (dma_dev_nbytes),
    .dma_rdata    (ata1_dma_rdata),
    .disk_present (cd_present && cd_atapi),
    .disk_size    (cd_size),
    .blk_req      (a_cd_req),
    .blk_write    (a_cd_write),
    .blk_lba      (a_cd_lba),
    .blk_cnt      (a_cd_cnt),
    .blk_ack      (cd_ack && cd_atapi),
    .blk_buf_addr (cd_buf_addr),
    .blk_buf_wdata(cd_buf_wdata),
    .blk_buf_we   (cd_buf_we && cd_atapi),
    .blk_buf_rdata(a_cd_buf_rdata)
);

/* ATA 0: one disk (master), DBDMA channel 11, PIC source 13 */
wire [31:0] ata0_rdata;
wire        ata0_ack;

ata u_ata0 (
    .clk          (clk),
    .rst_n        (rst_n),
    .addr         (h_off[11:0]),
    .wdata        (i_wdata),
    .rdata        (ata0_rdata),
    .we           (i_we && cs_ata0),
    .re           (i_re && cs_ata0),
    .ack          (ata0_ack),
    .irq          (ata0_irq),
    .dma_ready    (ata0_dma_ready),
    .dma_stb      (dma_dev_stb[11]),
    .dma_wdata    (dma_dev_wdata),
    .dma_nbytes   (dma_dev_nbytes),
    .dma_rdata    (ata0_dma_rdata),
    .disk_present (disk_present),
    .disk_size    (disk_size),
    .blk_req      (disk_req),
    .blk_write    (disk_write),
    .blk_lba      (disk_lba),
    .blk_cnt      (disk_cnt),
    .blk_ack      (disk_ack),
    .blk_buf_addr (disk_buf_addr),
    .blk_buf_wdata(disk_buf_wdata),
    .blk_buf_we   (disk_buf_we),
    .blk_buf_rdata(disk_buf_rdata)
);

/* BMac Ethernet, no cable: transmit drains into DBDMA channel 2's sink */
wire [31:0] bmac_rdata;
wire        bmac_ack;

bmac u_bmac (
    .clk     (clk),
    .rst_n   (rst_n),
    .addr    (h_off[23:0]),
    .wdata   (i_wdata),
    .rdata   (bmac_rdata),
    .we      (i_we && cs_bmac),
    .re      (i_re && cs_bmac),
    .size    (i_size),
    .ack     (bmac_ack),
    .host_rst_n(net_rst_n),
    .tx_ready(bmac_tx_ready),
    .tx_stb  (dma_dev_stb[2]),
    .tx_data (dma_dev_wdata),
    .tx_nbytes(dma_dev_nbytes),
    .tx_last (dma_dev_last),
    .tx_s5   (bmac_tx_s5),
    .rx_ready(bmac_rx_ready),
    .rx_data (bmac_rx_data),
    .rx_eof  (bmac_rx_eof),
    .rx_rcnt (bmac_rx_rcnt),
    .rx_stb  (dma_dev_stb[3]),
    .rx_nbytes(dma_dev_nbytes),
    .rx_s6   (bmac_rx_s6),
    .h_req   (net_req),
    .h_we    (net_we),
    .h_addr  (net_addr),
    .h_wdata (net_wdata),
    .h_ack   (net_ack),
    .h_rdata (net_rdata),
    .irq     (bmac_irq)
);

/* NVRAM sub-block */
wire [31:0] nvram_rdata;
wire        nvram_ack;

nvram u_nvram (
    .clk    (clk),
    .rst_n  (rst_n),
    .addr   (h_off[23:0]),
    .wdata  (i_wdata),
    .rdata  (nvram_rdata),
    .we     (i_we && cs_nvram),
    .re     (i_re && cs_nvram),
    .ack    (nvram_ack)
);

/* IRQ output: PIC out */
assign irq_out = irq_pic;

/* FCR access and read-data/ack mux (one access in flight, see above) */
assign i_ack = ib_ack, i_rdata = ib_rdata, i_err = ib_err;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        fcr      <= 32'h0;
        aux_ctrl <= 32'h0;
        ib_rdata <= 32'h0;
        ib_ack   <= 1'b0;
        ib_err   <= 1'b0;
    end else begin
        ib_ack <= 1'b0;
        ib_err <= 1'b0;

        if (cs_sys && (i_we || i_re)) begin
            ib_ack <= 1'b1;
            if (i_re) ib_rdata <= cs_id ? id_rdata : cs_fcr ? fcr : aux_ctrl;
            if (i_we && cs_fcr) fcr      <= i_wdata;
            if (i_we && cs_aux) aux_ctrl <= i_wdata;
        end else if (!cs_known && (i_we || i_re)) begin
            /* unmodelled cell: complete the access, read 0 */
            ib_ack   <= 1'b1;
            ib_rdata <= 32'h0;
        end else begin
            /* we/re are one-clock strobes (macg3_top), so a sub-block ack
               is a one-clock pulse belonging to the current access. */
            if      (pic_ack)   begin ib_ack <= 1'b1; ib_rdata <= pic_rdata;   end
            else if (dbdma_ack) begin ib_ack <= 1'b1; ib_rdata <= dbdma_rdata; end
            else if (escc_ack)  begin ib_ack <= 1'b1; ib_rdata <= escc_rdata;  end
            else if (awacs_ack) begin ib_ack <= 1'b1; ib_rdata <= awacs_rdata; end
            else if (swim3_ack) begin ib_ack <= 1'b1; ib_rdata <= swim3_rdata; end
            else if (via_ack)   begin ib_ack <= 1'b1; ib_rdata <= via_rdata;   end
            else if (mesh_ack)  begin ib_ack <= 1'b1; ib_rdata <= mesh_rdata;  end
            else if (nvram_ack) begin ib_ack <= 1'b1; ib_rdata <= nvram_rdata; end
            else if (ata0_ack)  begin ib_ack <= 1'b1; ib_rdata <= ata0_rdata;  end
            else if (ata1_ack)  begin ib_ack <= 1'b1; ib_rdata <= ata1_rdata;  end
            else if (bmac_ack)  begin ib_ack <= 1'b1; ib_rdata <= bmac_rdata;  end
        end
    end
end

/* Export ESCC TX to top-level ports */
assign escc_tx_char  = escc_tx_char_w;
assign escc_tx_valid = escc_tx_valid_w;

endmodule

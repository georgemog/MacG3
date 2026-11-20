/*
 * macg3_top.v -- MacG3 FPGA top (sim version)
 *
 * Top-level module for the Verilator co-sim.  Provides a simple
 * synchronous 32-bit bus interface driven by sim_top.cpp / bus_verilator.cc.
 *
 * Address decoder:
 *   0xFEC00000           Grackle CONFIG_ADDR
 *   0xFEE00000           Grackle CONFIG_DATA
 *   heathrow_bar +0..+FFFFFF  Heathrow MacIO (BAR default 0xF3000000)
 *   any other            master abort: rdata=0xFFFFFFFF, no exception
 *
 * ROM and guest RAM are NOT decoded here: the CPU core accesses them
 * directly through host pointers (bypass path in ppc_mmu.cc).
 *
 * Bus protocol:
 *   - Hold addr/wdata/we/re/size stable.
 *   - Assert we or re for one clock.
 *   - ack is combinatorial: data/ack are valid one cycle after the
 *     registered access (see registered_ack below).
 *   - err: address not decoded (master-abort).
 *
 * Ports:
 *   clk, rst_n
 *   cpu_addr[31:0]      guest physical address
 *   cpu_wdata[31:0]     write data (PPC significance: MSB at addr+0)
 *   cpu_rdata[31:0]     read data
 *   cpu_we, cpu_re      write/read enable (not both simultaneously); held
 *                       by the master until cpu_ack. Internally turned
 *                       into a one-clock request strobe (req_we/req_re)
 *                       so every access has exactly one side effect.
 *   cpu_size[1:0]       0=byte, 1=halfword, 2=word
 *   cpu_ack             access complete (registered: valid next cycle)
 *   cpu_err             not-decoded (registered)
 *   irq_out             combined IRQ from all blocks
 *   escc_tx_char[7:0]   ESCC channel A TX byte (console)
 *   escc_tx_valid       one-cycle strobe when escc_tx_char is valid
 */
`include "macg3_bus.vh"

module macg3_top (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [31:0] cpu_addr,
    input  wire [31:0] cpu_wdata,
    output reg  [31:0] cpu_rdata,
    input  wire        cpu_we,
    input  wire        cpu_re,
    input  wire [1:0]  cpu_size,
    output reg         cpu_ack,
    output reg         cpu_err,

    output wire        irq_out,
    output wire [7:0]  escc_tx_char,
    output wire        escc_tx_valid,
    input  wire [7:0]  escc_rx_char,     /* console input, ch A */
    input  wire        escc_rx_valid,
    output wire        escc_rx_ready,

    /* Cuda PRAM (0x000-0x0FF) / RTC (0x100-0x103) backdoor */
    input  wire [8:0]  bd_addr,
    input  wire        bd_we,
    input  wire [7:0]  bd_wdata,
    output wire [7:0]  bd_rdata,

    /* ADB input events (Cuda keyboard/mouse; see cuda_via.v: code bit 7 = key up, +dy = down) */
    input  wire [7:0]  adb_kbd_code,
    input  wire        adb_kbd_stb,
    input  wire [7:0]  adb_mouse_dx,
    input  wire [7:0]  adb_mouse_dy,
    input  wire        adb_mouse_btn,
    input  wire        adb_mouse_stb,

    /* DBDMA memory master: word accesses to guest RAM/ROM (PPC
       significance, dma_be[3] = byte at dma_addr+0). dma_req is held until
       a one-clock dma_ack; reads return data with the ack. Served by
       sim_top.cpp in the sim, by F2H -> ACP on the board. */
    output wire [31:0] dma_addr,
    output wire        dma_req,
    output wire        dma_we,
    output wire [31:0] dma_wdata,
    output wire [3:0]  dma_be,
    input  wire [31:0] dma_rdata,
    input  wire        dma_ack,

    /* sound out: one stereo frame per audio_stb; audio_rate = AWACS rate id */
    /* ATA disk on IDE0 (block device, see ata.v); the sim serves it from an
       image file, the board from the HPS */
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
    /* SCSI disk on MESH (same block-device protocol, see scsi_disk.v) */
    input  wire        scsi_present,
    input  wire [31:0] scsi_size,
    input  wire        scsi_wp,       /* SCSI disk write protected */
    output wire        scsi_req,
    output wire        scsi_write,
    output wire [31:0] scsi_lba,
    output wire [4:0]  scsi_cnt,
    input  wire        scsi_ack,
    input  wire [11:0] scsi_buf_addr,
    input  wire [15:0] scsi_buf_wdata,
    input  wire        scsi_buf_we,
    output wire [15:0] scsi_buf_rdata,
    /* SCSI CD-ROM on MESH (ID 3; 2048-byte blocks served as 4 sectors) */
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
    output wire [15:0] audio_l,
    output wire [15:0] audio_r,
    output wire        audio_stb,
    output wire [2:0]  audio_rate
);

/* ------------------------------------------------------------------ */
/* Request strobe: one clock per access                                */
/* ------------------------------------------------------------------ */
reg  req_busy;
wire req_start = (cpu_re || cpu_we) && !req_busy;
wire req_we    = cpu_we && req_start;
wire req_re    = cpu_re && req_start;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n)          req_busy <= 1'b0;
    else if (req_start)  req_busy <= 1'b1;
    else if (cpu_ack || !(cpu_re || cpu_we)) req_busy <= 1'b0;
end

/* ------------------------------------------------------------------ */
/* Gossamer machine ID / system register (0xFF000004, 16-bit, r/o)      */
/*   bit 15 SWIM3 floppy, 14 burst ROM present (0), 13:8 PCI PRSNT     */
/*   pulled up, 7:5 PID = 1 (CPU:cache 2:1), 4 no all-in-one card,     */
/*   3:1 bus speed 6 = 66.82 MHz, 0 no Bose module.                    */
/* ------------------------------------------------------------------ */
localparam [15:0] GOSSAMER_ID = 16'hBF3D;
wire cs_mid = (cpu_addr[31:12] == 20'hFF000);
reg  mid_ack;
reg  [31:0] mid_rdata;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        mid_ack   <= 1'b0;
        mid_rdata <= 32'h0;
    end else begin
        mid_ack <= (req_re || req_we) && cs_mid;
        mid_rdata <= (cpu_addr[11:0] == 12'h004 && cpu_size == 2'd1) ? {16'h0, GOSSAMER_ID} : 32'h0;
    end
end

/* ------------------------------------------------------------------ */
/* Grackle                                                              */
/* ------------------------------------------------------------------ */
wire [31:0] grackle_heathrow_bar;

wire cs_grackle = (cpu_addr[31:20] == 12'hFEC) || (cpu_addr[31:20] == 12'hFED) ||
                  (cpu_addr[31:20] == 12'hFEE);

wire [31:0] grackle_rdata;
wire        grackle_ack;
wire        grackle_err;

grackle u_grackle (
    .clk          (clk),
    .rst_n        (rst_n),
    .addr         (cpu_addr),
    .wdata        (cpu_wdata),
    .rdata        (grackle_rdata),
    .we           (req_we && cs_grackle),
    .re           (req_re && cs_grackle),
    .size         (cpu_size),
    .ack          (grackle_ack),
    .err          (grackle_err),
    .heathrow_bar (grackle_heathrow_bar),
    .rom_space    ()
);

/* ------------------------------------------------------------------ */
/* Heathrow                                                             */
/* ------------------------------------------------------------------ */
/* Heathrow BAR (Grackle config dev 0x10, BAR0) defaults to 0xF3000000;
   the ROM reprograms it. The window is 512 KB.                        */
wire cs_heathrow = (cpu_addr[31:19] == grackle_heathrow_bar[31:19]) &&
                   (grackle_heathrow_bar != 32'h0);   /* 512 KB window */

wire [31:0] heathrow_rdata;
wire        heathrow_ack;
wire        heathrow_err;
wire        heathrow_irq;

heathrow_top u_heathrow (
    .clk          (clk),
    .rst_n        (rst_n),
    .addr         (cpu_addr),
    .wdata        (cpu_wdata),
    .rdata        (heathrow_rdata),
    .size         (cpu_size),
    .we           (req_we && cs_heathrow),
    .re           (req_re && cs_heathrow),
    .ack          (heathrow_ack),
    .err          (heathrow_err),
    .irq_out      (heathrow_irq),
    .escc_tx_char (escc_tx_char),
    .escc_tx_valid(escc_tx_valid),
    .escc_rx_char (escc_rx_char),
    .escc_rx_valid(escc_rx_valid),
    .escc_rx_ready(escc_rx_ready),
    .bd_addr      (bd_addr),
    .bd_we        (bd_we),
    .bd_wdata     (bd_wdata),
    .bd_rdata     (bd_rdata),
    .adb_kbd_code (adb_kbd_code),
    .adb_kbd_stb  (adb_kbd_stb),
    .adb_mouse_dx (adb_mouse_dx),
    .adb_mouse_dy (adb_mouse_dy),
    .adb_mouse_btn(adb_mouse_btn),
    .adb_mouse_stb(adb_mouse_stb),
    .disk_present (disk_present),
    .disk_size    (disk_size),
    .disk_req     (disk_req),
    .disk_write   (disk_write),
    .disk_lba     (disk_lba),
    .disk_cnt     (disk_cnt),
    .disk_ack     (disk_ack),
    .disk_buf_addr(disk_buf_addr),
    .disk_buf_wdata(disk_buf_wdata),
    .disk_buf_we  (disk_buf_we),
    .disk_buf_rdata(disk_buf_rdata),
    .scsi_present   (scsi_present),
    .scsi_size      (scsi_size),
    .scsi_wp       (scsi_wp),
    .scsi_req       (scsi_req),
    .scsi_write     (scsi_write),
    .scsi_lba       (scsi_lba),
    .scsi_cnt       (scsi_cnt),
    .scsi_ack       (scsi_ack),
    .scsi_buf_addr  (scsi_buf_addr),
    .scsi_buf_wdata (scsi_buf_wdata),
    .scsi_buf_we    (scsi_buf_we),
    .scsi_buf_rdata (scsi_buf_rdata),
    .cd_present     (cd_present),
    .cd_size        (cd_size),
    .cd_req         (cd_req),
    .cd_write       (cd_write),
    .cd_lba         (cd_lba),
    .cd_cnt         (cd_cnt),
    .cd_ack         (cd_ack),
    .cd_buf_addr    (cd_buf_addr),
    .cd_buf_wdata   (cd_buf_wdata),
    .cd_buf_we      (cd_buf_we),
    .cd_buf_rdata   (cd_buf_rdata),
    .dma_addr     (dma_addr),
    .dma_req      (dma_req),
    .dma_we       (dma_we),
    .dma_wdata    (dma_wdata),
    .dma_be       (dma_be),
    .dma_rdata    (dma_rdata),
    .dma_ack      (dma_ack),
    .audio_l      (audio_l),
    .audio_r      (audio_r),
    .audio_stb    (audio_stb),
    .audio_rate   (audio_rate)
);

/* ------------------------------------------------------------------ */
/* IRQ output                                                           */
/* ------------------------------------------------------------------ */
assign irq_out = heathrow_irq;

/* ------------------------------------------------------------------ */
/* Bus result mux + ack/err                                             */
/* ------------------------------------------------------------------ */
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        cpu_rdata <= 32'h0;
        cpu_ack   <= 1'b0;
        cpu_err   <= 1'b0;
    end else begin
        cpu_ack   <= 1'b0;
        cpu_err   <= 1'b0;
        cpu_rdata <= 32'hFFFFFFFF;

        if (grackle_ack) begin
            cpu_ack   <= 1'b1;
            cpu_rdata <= grackle_rdata;
            cpu_err   <= grackle_err;
        end else if (mid_ack) begin
            cpu_ack   <= 1'b1;
            cpu_rdata <= mid_rdata;
        end else if (heathrow_ack) begin
            cpu_ack   <= 1'b1;
            cpu_rdata <= heathrow_rdata;
            cpu_err   <= heathrow_err;
        end
        /* No early master-abort: sub-block acks take 2-3 registered cycles.
           sim_top.cpp MAX_WAIT_CLOCKS timeout handles truly unmapped addresses. */
    end
end

endmodule

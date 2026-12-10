/*
 * macg3_seam.v -- LW-H2F AXI3 slave: seam control/status registers
 *
 * Register map (byte offsets, 32-bit little-endian words; docs/phase3.md):
 *   0x00 ID        0x4D473353            0x04 VERSION
 *   0x08 CTRL      bit0 chipset reset, bit1 DMA enable, bit2 IRQ mirror
 *   0x0C STATUS    bit0 irq, bit1 ESCC RX ready, bit2 UART TX FIFO empty,
 *                  bit3 power-down, bit4 restart (= POWER, v3.5)
 *   0x10 RAM_BASE  0x14 RAM_SIZE  0x18 ROM_BASE  0x1C ROM_SIZE
 *   0x20 IRQ_ADDR
 *   0x24 MMIO_CNT  0x28 MMIO_TMO  0x2C DMA_CNT  0x30 DMA_ERR
 *   0x34 AUDIO_CNT 0x38 IRQ_WR    0x3C LAST_PA
 *   0x40 CON_TX    read pops: bit8 valid, [7:0] byte (console tap FIFO)
 *   0x44 CON_RX    write [7:0]: byte to ESCC ch A RX; read bit0 = ready
 *   0x48 CYCLES    free-running clk counter
 *   0x4C SCRATCH
 *   0x50 IRQ       bit0 = irq_out only (zero otherwise): a word the CPU can
 *                  poll directly as its IRQ word (fallback to the ACP mirror)
 *   0x54 DMA_ERR_PA    guest PA of the first DBDMA access counted in DMA_ERR
 *   0x58 DMA_ERR_INFO  bit31 valid, bit8 write, [3:0] byte enables
 *                  (both latch the first error after a counter clear)
 *   0x5C DMA_ROMWR DBDMA writes into the ROM window (dropped; not errors)
 *   0x60 UART_RX   bytes received on UART_RXD (valid stop bit)
 *   0x64 UART_OVR  bytes dropped because the UART RX FIFO was full
 *   0x68 ESCC_RX   bytes taken by the ESCC ch A receiver (UART + CON_RX)
 *   0x6C ADB_KEY   write: [7:0] ADB key code (bit7 = up) to Cuda   (v3.3)
 *   0x70 ADB_MOUSE write: [7:0] dx, [15:8] dy (signed), bit16 button
 *   0x74 ATA_CNT   guest CPU (H2F) accesses to IDE0, PA 0xF3020000-0xF3020FFF
 *                  (reads + writes, counted as issued like MMIO_CNT)  (v3.4)
 *   0x78 POWER     read-only: bit0 Cuda POWER_DOWN received, bit1 Cuda
 *                  RESTART_SYSTEM received (sticky in cuda_via, cleared by
 *                  the chipset reset, CTRL bit0); not cleared by writes  (v3.5)
 *   0x7C PRAM_ADDR [8:0] Cuda backdoor address: 0x000-0x0FF PRAM, 0x100-0x103
 *                  RTC (big-endian seconds since 1904)                   (v3.6)
 *   0x80 PRAM_DATA read: [7:0] byte at PRAM_ADDR; write: [7:0] to it (ignored
 *                  while the chipset is in reset); both PRAM_ADDR += 1
 *   0x84 FLOPPY    read: swim3 state {mode, csect, cyl, seq state, wp, hd, motor, disk in}
 *                  (rtl/swim3.v dbg); write: bit0 eject, bit1 insert the mounted image
 *                  again, bit8 set the speed from [23:16] (sector period in 100 us
 *                  units, 0 = 1 ms)                                     (v3.7)
 *   0x88 FLOPPY_CNT read: [31:16] sectors written, [15:0] sectors read since the
 *                  chipset reset
 *   0x8C FLOPPY_TRC read: next SWIM3 trace entry (rtl/swim3.v "Trace"), write bit0: clear and start it
 *   0x90 FLOPPY_TRN read: trace entries stored (0x2000 = full; stopped until started)
 *   0x94 OSD       read-only: Main_MiSTer OSD status[31:0] (hps_io; [4:3] monitor, [5] boot from
 *                  CD-ROM, [7:6] RAM 0 128 / 1 256 / 2 64 MB, [8] CD-ROM on IDE1; v3.12 OSD
 *                  layout, docs/osd_menu.md: [10:9] Mac OS auto/8-9/X, [12:11] CPU auto/750/7400,
 *                  [14] no autostart, [19:18] Ethernet eth0/eth1/tun/Off; [13], [2:1] and [0]
 *                  unused);
 *                  Main_MiSTer loads it from config/MacG3.CFG at the core load  (v3.10)
 *   0x98 CFG       read/write: bit0 CD-ROM on IDE1 as an ATAPI drive instead of SCSI ID 3
 *                  (or OSD status[8]); not touched by the chipset reset   (v3.11)
 *   0x10000-0x1FFFF block-device server (macg3_blk.v, bk_* port)  (v3.3)
 *   0x20000-0x2FFFF BMac host window (rtl/bmac.v h_*, the same bk_* port
 *                  with bk_sel = 1; daemon macg3_net)                (v3.8)
 *                  block server DDRBASE / DDRSTAT at 0x1806C / 0x18070,
 *                  ACK bit 1: disk data through the DDR buffer       (v3.9)
 *   (0x30000-0x3FFFF aliases the block window, as before)
 * Counters clear on any write. Seam registers: single beats, bursts
 * answered beat for beat; block window: INCR bursts, one word per beat.
 * The seam registers alias in LW 0x00000-0x0FFFF (address bits 7:2).
 */
module macg3_seam #(
    parameter [31:0] VERSION = 32'h0003000C   /* v3.12: OSD tidy-up (docs/osd_menu.md) */
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [11:0] awid,
    input  wire [20:0] awaddr,
    input  wire [3:0]  awlen,
    input  wire        awvalid,
    output reg         awready,
    input  wire [31:0] wdata,
    input  wire [3:0]  wstrb,
    input  wire        wlast,
    input  wire        wvalid,
    output reg         wready,
    output reg  [11:0] bid,
    output wire [1:0]  bresp,
    output reg         bvalid,
    input  wire        bready,
    input  wire [11:0] arid,
    input  wire [20:0] araddr,
    input  wire [3:0]  arlen,
    input  wire        arvalid,
    output reg         arready,
    output reg  [11:0] rid,
    output reg  [31:0] rdata,
    output wire [1:0]  rresp,
    output reg         rlast,
    output reg         rvalid,
    input  wire        rready,

    output reg         chip_reset,
    output reg         dma_en,
    output reg         irq_en,
    output reg  [31:0] ram_base,
    output reg  [31:0] ram_size,
    output reg  [31:0] rom_base,
    output reg  [31:0] rom_size,
    output reg  [31:0] irq_addr,

    input  wire        irq,
    input  wire        escc_rx_ready,
    input  wire        uart_tx_empty,
    input  wire        pwr_off,
    input  wire        pwr_restart,

    input  wire        mmio_stb,
    input  wire        mmio_tmo_stb,
    input  wire [31:0] mmio_pa,
    input  wire        dma_stb,
    input  wire        dma_err_stb,
    input  wire        dma_romwr_stb,
    input  wire        uart_rx_stb,
    input  wire        uart_ovr_stb,
    input  wire        escc_take_stb,
    input  wire [31:0] dma_err_pa,
    input  wire        dma_err_we,
    input  wire [3:0]  dma_err_be,
    input  wire        audio_stb,
    input  wire        irqwr_stb,

    /* console tap (ESCC ch A TX copy) */
    input  wire [7:0]  con_char,
    input  wire        con_stb,
    /* console input to the ESCC */
    output reg  [7:0]  rx_char,
    output reg         rx_stb,

    /* ADB input to Cuda (one-clock strobes) */
    output reg  [7:0]  adb_kbd_code,
    output reg         adb_kbd_stb,
    output reg  [7:0]  adb_mouse_dx,
    output reg  [7:0]  adb_mouse_dy,
    output reg         adb_mouse_btn,
    output reg         adb_mouse_stb,

    /* Cuda PRAM / RTC backdoor (cuda_via bd_*) */
    output reg  [8:0]  bd_addr,
    output reg         bd_we,
    output reg  [7:0]  bd_wdata,
    input  wire [7:0]  bd_rdata,

    /* block-device server window (LW 0x10000-0x1FFFF) */
    output reg         bk_req,
    output reg         bk_sel,         /* 1: BMac window (LW 0x20000-0x2FFFF) */
    output reg         bk_we,
    output wire [15:0] bk_addr,
    output reg  [31:0] bk_wdata,
    input  wire        bk_ack,
    input  wire [31:0] bk_rdata,

    /* SWIM3 floppy (FLOPPY / FLOPPY_CNT) */
    output reg         fd_eject,
    output reg         fd_insert,
    output reg  [7:0]  fd_speed,
    input  wire [31:0] fd_dbg,
    input  wire [31:0] fd_dbg_cnt,
    output reg         fd_trc_arm,
    output reg         fd_trc_pop,
    input  wire [31:0] fd_trc_q,
    input  wire [13:0] fd_trc_n,

    /* OSD status (v3.10), same clock (clk_sys) */
    input  wire [31:0] osd_status,
    /* CFG (v3.11) */
    output reg  [31:0] cfg
);

assign bresp = 2'b00;

reg [31:0] osd_r;   /* registered: the status word is quasi-static */
always @(posedge clk) osd_r <= osd_status;
assign rresp = 2'b00;

/* ---- console tap FIFO, 1 KB, drops when full ---- */
reg  [7:0] con_mem [0:1023];
reg  [9:0] con_wp, con_rp;
wire       con_empty = (con_wp == con_rp);
wire       con_full  = (con_wp + 10'd1 == con_rp);
reg  [7:0] con_q;
reg        con_pop;
always @(posedge clk) begin
    if (con_stb && !con_full) con_mem[con_wp] <= con_char;
    con_q <= con_mem[con_rp];
end

/* ---- counters ---- */
reg [31:0] c_mmio, c_tmo, c_dma, c_derr, c_audio, c_irqwr, last_pa, cycles, scratch;
reg [31:0] derr_pa, c_romwr, c_urx, c_uovr, c_erx, c_ata;
reg        derr_valid, derr_we;
reg [3:0]  derr_be;
reg        clr;

/* ---- AXI ---- */
localparam [2:0] S_IDLE = 3'd0, S_W = 3'd1, S_B = 3'd2, S_RW0 = 3'd3, S_RWAIT = 3'd4, S_R = 3'd5,
                 S_WBK = 3'd6, S_RBK = 3'd7;
reg [2:0] st;
reg [5:0] reg_a;       /* word index */
reg [3:0] beats;
reg [13:0] bk_a;       /* block window word address */
reg        blk;        /* current transaction is in the block window */
assign bk_addr = {bk_a, 2'b00};

wire       rx_ready = escc_rx_ready && !rx_stb;

function [31:0] rd(input [5:0] a);
    case (a)
        6'h00: rd = 32'h4D473353;
        6'h01: rd = VERSION;
        6'h02: rd = {29'h0, irq_en, dma_en, chip_reset};
        6'h03: rd = {27'h0, pwr_restart, pwr_off, uart_tx_empty, escc_rx_ready, irq};
        6'h04: rd = ram_base;
        6'h05: rd = ram_size;
        6'h06: rd = rom_base;
        6'h07: rd = rom_size;
        6'h08: rd = irq_addr;
        6'h09: rd = c_mmio;
        6'h0A: rd = c_tmo;
        6'h0B: rd = c_dma;
        6'h0C: rd = c_derr;
        6'h0D: rd = c_audio;
        6'h0E: rd = c_irqwr;
        6'h0F: rd = last_pa;
        6'h11: rd = {31'h0, rx_ready};
        6'h12: rd = cycles;
        6'h13: rd = scratch;
        6'h14: rd = {31'h0, irq};
        6'h15: rd = derr_pa;
        6'h16: rd = {derr_valid, 22'h0, derr_we, 4'h0, derr_be};
        6'h17: rd = c_romwr;
        6'h18: rd = c_urx;
        6'h19: rd = c_uovr;
        6'h1A: rd = c_erx;
        6'h1D: rd = c_ata;
        6'h1E: rd = {30'h0, pwr_restart, pwr_off};
        6'h1F: rd = {23'h0, bd_addr};
        6'h20: rd = {24'h0, bd_rdata};
        6'h21: rd = fd_dbg;
        6'h22: rd = fd_dbg_cnt;
        6'h23: rd = fd_trc_q;
        6'h24: rd = {18'h0, fd_trc_n};
        6'h25: rd = osd_r;
        6'h26: rd = cfg;
        default: rd = 32'h0;
    endcase
endfunction

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        st         <= S_IDLE;
        awready    <= 1'b0;
        wready     <= 1'b0;
        bvalid     <= 1'b0;
        bid        <= 12'h0;
        arready    <= 1'b0;
        rvalid     <= 1'b0;
        rlast      <= 1'b0;
        rid        <= 12'h0;
        rdata      <= 32'h0;
        reg_a      <= 6'h0;
        beats      <= 4'h0;
        chip_reset <= 1'b0;
        dma_en     <= 1'b0;
        irq_en     <= 1'b0;
        ram_base   <= 32'h28000000;
        ram_size   <= 32'h04000000;
        cfg        <= 32'h0;
        rom_base   <= 32'h27000000;
        rom_size   <= 32'h00400000;
        irq_addr   <= 32'h27800000;
        con_wp     <= 10'h0;
        con_rp     <= 10'h0;
        con_pop    <= 1'b0;
        rx_char    <= 8'h0;
        rx_stb     <= 1'b0;
        clr        <= 1'b0;
        scratch    <= 32'h0;
        adb_kbd_code <= 8'h0; adb_kbd_stb <= 1'b0;
        adb_mouse_dx <= 8'h0; adb_mouse_dy <= 8'h0; adb_mouse_btn <= 1'b0; adb_mouse_stb <= 1'b0;
        bk_req     <= 1'b0;
        bk_we      <= 1'b0;
        bk_wdata   <= 32'h0;
        bk_a       <= 14'h0;
        blk        <= 1'b0;
        bk_sel     <= 1'b0;
        bd_addr    <= 9'h0;
        bd_we      <= 1'b0;
        bd_wdata   <= 8'h0;
        fd_eject   <= 1'b0;
        fd_insert  <= 1'b0;
        fd_speed   <= 8'h0;
        fd_trc_arm <= 1'b0;
        fd_trc_pop <= 1'b0;
    end else begin
        awready <= 1'b0;
        arready <= 1'b0;
        bk_req  <= 1'b0;
        adb_kbd_stb   <= 1'b0;
        adb_mouse_stb <= 1'b0;
        fd_eject  <= 1'b0;
        fd_insert <= 1'b0;
        fd_trc_arm <= 1'b0;
        fd_trc_pop <= 1'b0;
        con_pop <= 1'b0;
        clr     <= 1'b0;
        /* PRAM window: the address moves on the clock after the write strobe */
        bd_we   <= 1'b0;
        if (bd_we) bd_addr <= bd_addr + 9'd1;
        if (rx_stb && escc_rx_ready) rx_stb <= 1'b0;   /* held until taken */
        if (con_stb && !con_full) con_wp <= con_wp + 10'd1;

        case (st)
        S_IDLE: begin
            if (arvalid) begin
                arready <= 1'b1;
                rid     <= arid;
                reg_a   <= araddr[7:2];
                bk_a    <= araddr[15:2];
                blk     <= araddr[16] | araddr[17];
                bk_sel  <= araddr[17] & ~araddr[16];
                beats   <= arlen;
                st      <= S_RW0;
            end else if (awvalid) begin
                awready <= 1'b1;
                bid     <= awid;
                reg_a   <= awaddr[7:2];
                bk_a    <= awaddr[15:2];
                blk     <= awaddr[16] | awaddr[17];
                bk_sel  <= awaddr[17] & ~awaddr[16];
                beats   <= awlen;
                wready  <= 1'b1;
                st      <= S_W;
            end
        end

        S_W: if (wvalid && blk) begin
            /* block window: one bk_* cycle per beat, wready low meanwhile */
            wready   <= 1'b0;
            bk_req   <= 1'b1;
            bk_we    <= (wstrb != 4'h0);
            bk_wdata <= wdata;
            if (wlast) beats <= 4'h0;
            st       <= S_WBK;
        end else if (wvalid) begin
            if (beats == 4'h0 || wlast) begin
                wready <= 1'b0;
                bvalid <= 1'b1;
                st     <= S_B;
            end
            beats <= beats - 4'h1;
            if (wstrb != 4'h0) begin
                case (reg_a)
                    6'h02: begin chip_reset <= wdata[0]; dma_en <= wdata[1]; irq_en <= wdata[2]; end
                    6'h04: ram_base <= wdata;
                    6'h05: ram_size <= wdata;
                    6'h06: rom_base <= wdata;
                    6'h07: rom_size <= wdata;
                    6'h08: irq_addr <= wdata;
                    6'h09, 6'h0A, 6'h0B, 6'h0C, 6'h0D, 6'h0E, 6'h17, 6'h18, 6'h19, 6'h1A, 6'h1D: clr <= 1'b1;
                    6'h11: if (!rx_stb) begin rx_char <= wdata[7:0]; rx_stb <= 1'b1; end
                    6'h13: scratch <= wdata;
                    6'h26: cfg <= wdata;
                    6'h1F: bd_addr <= wdata[8:0];
                    6'h21: begin
                        fd_eject  <= wdata[0];
                        fd_insert <= wdata[1];
                        if (wdata[8]) fd_speed <= wdata[23:16];
                    end
                    6'h23: fd_trc_arm <= wdata[0];
                    6'h20: begin bd_wdata <= wdata[7:0]; bd_we <= 1'b1; end
                    6'h1B: begin adb_kbd_code <= wdata[7:0]; adb_kbd_stb <= 1'b1; end
                    6'h1C: begin
                        adb_mouse_dx  <= wdata[7:0];
                        adb_mouse_dy  <= wdata[15:8];
                        adb_mouse_btn <= wdata[16];
                        adb_mouse_stb <= 1'b1;
                    end
                    default: ;
                endcase
            end
        end

        S_B: if (bready) begin
            bvalid <= 1'b0;
            st     <= S_IDLE;
        end

        /* a write with no strobes still gets a (read) cycle: answered, dropped */
        S_WBK: if (bk_ack) begin
            if (beats == 4'h0) begin
                bvalid <= 1'b1;
                st     <= S_B;
            end else begin
                beats  <= beats - 4'h1;
                bk_a   <= bk_a + 14'd1;
                wready <= 1'b1;
                st     <= S_W;
            end
        end

        /* two clocks: a byte written while the FIFO was empty is in con_q */
        S_RW0: if (blk) begin
            bk_req <= 1'b1;
            bk_we  <= 1'b0;
            st     <= S_RBK;
        end else
            st <= S_RWAIT;

        S_RBK: if (bk_ack) begin
            rdata  <= bk_rdata;
            rvalid <= 1'b1;
            rlast  <= (beats == 4'h0);
            st     <= S_R;
        end
        S_RWAIT: begin
            rdata  <= (reg_a == 6'h10) ? {23'h0, !con_empty, con_q} : rd(reg_a);
            if (reg_a == 6'h10 && !con_empty) con_rp <= con_rp + 10'd1;
            if (reg_a == 6'h20) bd_addr <= bd_addr + 9'd1;
            if (reg_a == 6'h23) fd_trc_pop <= 1'b1;
            rvalid <= 1'b1;
            rlast  <= (beats == 4'h0);
            st     <= S_R;
        end

        S_R: if (rready) begin
            if (beats == 4'h0) begin
                rvalid <= 1'b0;
                rlast  <= 1'b0;
                st     <= S_IDLE;
            end else if (blk) begin
                rvalid <= 1'b0;
                beats  <= beats - 4'h1;
                bk_a   <= bk_a + 14'd1;
                st     <= S_RW0;
            end else begin
                beats <= beats - 4'h1;
                rlast <= (beats == 4'h1);
            end
        end

        default: st <= S_IDLE;
        endcase
    end
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        c_mmio <= 0; c_tmo <= 0; c_dma <= 0; c_derr <= 0; c_audio <= 0; c_irqwr <= 0;
        last_pa <= 0; cycles <= 0;
        derr_pa <= 0; derr_valid <= 1'b0; derr_we <= 1'b0; derr_be <= 4'h0; c_romwr <= 0;
        c_urx <= 0; c_uovr <= 0; c_erx <= 0; c_ata <= 0;
    end else begin
        cycles <= cycles + 32'd1;
        if (mmio_stb) last_pa <= mmio_pa;
        if (clr) begin
            c_mmio <= 0; c_tmo <= 0; c_dma <= 0; c_derr <= 0; c_audio <= 0; c_irqwr <= 0;
            derr_valid <= 1'b0;
            c_romwr    <= 0;
            c_urx <= 0; c_uovr <= 0; c_erx <= 0; c_ata <= 0;
        end else begin
            if (dma_romwr_stb) c_romwr <= c_romwr + 32'd1;
            if (uart_rx_stb)   c_urx   <= c_urx + 32'd1;
            if (uart_ovr_stb)  c_uovr  <= c_uovr + 32'd1;
            if (escc_take_stb) c_erx   <= c_erx + 32'd1;
            if (dma_err_stb && !derr_valid) begin
                derr_valid <= 1'b1;
                derr_pa    <= dma_err_pa;
                derr_we    <= dma_err_we;
                derr_be    <= dma_err_be;
            end
            if (mmio_stb)     c_mmio  <= c_mmio  + 32'd1;
            /* IDE0 = Heathrow (BAR 0xF3000000) +0x20000..+0x20FFF */
            if (mmio_stb && mmio_pa[31:12] == 20'hF3020) c_ata <= c_ata + 32'd1;
            if (mmio_tmo_stb) c_tmo   <= c_tmo   + 32'd1;
            if (dma_stb)      c_dma   <= c_dma   + 32'd1;
            if (dma_err_stb)  c_derr  <= c_derr  + 32'd1;
            if (audio_stb)    c_audio <= c_audio + 32'd1;
            if (irqwr_stb)    c_irqwr <= c_irqwr + 32'd1;
        end
    end
end

endmodule

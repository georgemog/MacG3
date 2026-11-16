/*
 * mesh.v -- MESH SCSI cell of Heathrow (+0x10000), empty bus
 *
 * Enough of the MESH sequencer for the Mac OS SCSI Manager to scan the
 * bus and find nothing: every command completes, a selection times out.
 * No targets, no data phases, no DMA.
 *
 * Registers (byte wide, one per 16 bytes; offsets from +0x10000):
 *   0x00 count lo   0x10 count hi   0x20 FIFO       0x30 sequence
 *   0x40 bus stat0  0x50 bus stat1  0x60 FIFO count 0x70 exception
 *   0x80 error      0x90 int mask   0xA0 interrupt  0xB0 source ID
 *   0xC0 dest ID    0xD0 sync parms 0xE0 MESH ID    0xF0 sel timeout
 *
 * Sequencer (low nibble of a sequence write; bit 7 = DMA, ignored):
 *   ResetMesh (0xE)   reset state, CMD_DONE
 *   Arbitrate (0x1)   always won, CMD_DONE
 *   Select    (0x2)   no target answers: after SEL_DELAY clocks
 *                     exception SEL_TIMEOUT, INT_EXCEPTION | CMD_DONE
 *   BusFree   (0x9)   bus is free, CMD_DONE
 *   Ena/DisReselect (0xC/0xD) CMD_DONE
 *   Ena/DisParity (0xA/0xB), FlushFIFO (0xF), NoOp: no interrupt
 *   phase commands (0x3..0x8): nobody is connected, so phase mismatch:
 *                     exception PHASE_MM, INT_EXCEPTION | CMD_DONE
 * Writing 1s to the interrupt register clears those bits. irq = any
 * (interrupt & int mask), to Heathrow PIC source 12. Bus status reads
 * back the lines the initiator drives (BS1: RST/BSY/SEL only).
 * MESH ID 4 = the MESH cell in Heathrow. Behaviour follows DingusPPC's
 * MeshController (behavioural reference only, nothing copied).
 */
`include "macg3_bus.vh"

module mesh #(
    parameter [15:0] SEL_DELAY = 16'd4096   /* bus clocks, ~61 us at 66.8 MHz */
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,
    output wire        irq
);

localparam [7:0] INT_CMD_DONE = 8'h01, INT_EXCEPTION = 8'h02, INT_ERROR = 8'h04;
localparam [7:0] EXC_SEL_TO = 8'h01, EXC_PHASE_MM = 8'h02;

reg [15:0] xfer_count;
reg [7:0]  seq, bs0, bs1, exc, int_mask, int_stat, src_id, dst_id, sync, sel_to;
reg [15:0] sel_timer;
wire [7:0] wb  = wdata[7:0];
wire [3:0] reg_sel = addr[7:4];

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rdata      <= 32'h0;
        ack        <= 1'b0;
        xfer_count <= 16'h0;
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
    end else begin
        ack <= 1'b0;
        /* selection in progress: nobody answers */
        if (sel_timer != 16'h0) begin
            sel_timer <= sel_timer - 16'h1;
            if (sel_timer == 16'h1) begin
                exc      <= exc | EXC_SEL_TO;
                int_stat <= int_stat | INT_EXCEPTION | INT_CMD_DONE;
            end
        end
        if (we || re) begin
            ack <= 1'b1;
            if (re) begin
                case (reg_sel)
                    4'h0: rdata <= {24'h0, xfer_count[7:0]};
                    4'h1: rdata <= {24'h0, xfer_count[15:8]};
                    4'h3: rdata <= {24'h0, seq};
                    4'h4: rdata <= {24'h0, bs0};
                    4'h5: rdata <= {24'h0, bs1 & 8'hE0};
                    4'h7: rdata <= {24'h0, exc};
                    4'h9: rdata <= {24'h0, int_mask};
                    4'hA: rdata <= {24'h0, int_stat};
                    4'hB: rdata <= {24'h0, src_id};
                    4'hC: rdata <= {24'h0, dst_id};
                    4'hD: rdata <= {24'h0, sync};
                    4'hE: rdata <= 32'd4;                   /* Heathrow MESH */
                    4'hF: rdata <= {24'h0, sel_to};
                    default: rdata <= 32'h0;                /* FIFO, FIFO count, error */
                endcase
            end
            if (we) begin
                case (reg_sel)
                    4'h0: xfer_count[7:0]  <= wb;
                    4'h1: xfer_count[15:8] <= wb;
                    4'h3: begin
                        seq <= wb;
                        case (wb[3:0])
                            4'hE: begin                     /* ResetMesh */
                                exc       <= 8'h0;
                                int_mask  <= 8'h0;
                                src_id    <= 8'd7;
                                xfer_count <= 16'h0;
                                sel_timer <= 16'h0;
                                int_stat  <= INT_CMD_DONE;
                            end
                            4'h1: begin                     /* Arbitrate: won */
                                exc      <= 8'h0;
                                int_stat <= (int_stat & ~INT_CMD_DONE) | INT_CMD_DONE;
                            end
                            4'h2: begin                     /* Select: times out */
                                exc       <= exc & ~EXC_SEL_TO;
                                int_stat  <= int_stat & ~INT_CMD_DONE;
                                sel_timer <= SEL_DELAY;
                            end
                            4'h3, 4'h4, 4'h5, 4'h6, 4'h7, 4'h8: begin
                                exc      <= exc | EXC_PHASE_MM;
                                int_stat <= int_stat | INT_EXCEPTION | INT_CMD_DONE;
                            end
                            4'h9, 4'hC, 4'hD:               /* BusFree, Ena/DisReselect */
                                int_stat <= int_stat | INT_CMD_DONE;
                            default: ;                      /* NoOp, parity, FlushFIFO */
                        endcase
                    end
                    4'h4: bs0      <= wb;
                    4'h5: bs1      <= wb;
                    4'h9: int_mask <= wb;
                    4'hA: begin
                        int_stat <= int_stat & ~(wb & (INT_CMD_DONE | INT_EXCEPTION | INT_ERROR));
                        if (wb & INT_EXCEPTION) exc <= 8'h0;
                    end
                    4'hB: src_id   <= wb;
                    4'hC: dst_id   <= wb;
                    4'hD: sync     <= wb;
                    4'hF: sel_to   <= wb;
                    default: ;
                endcase
            end
        end
    end
end

assign irq = |(int_stat & int_mask & (INT_CMD_DONE | INT_EXCEPTION | INT_ERROR));

endmodule

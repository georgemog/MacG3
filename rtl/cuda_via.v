/*
 * cuda_via.v -- Cuda / 6522 VIA combined model (Heathrow +0x16000)
 *
 * Models the 6522 VIA register file and the Cuda 68HC05 microcontroller
 * via its shift-register / Port B handshake interface.
 *
 * VIA register layout (each register at base + reg_num * 0x200):
 *   reg 0  0x0000  ORB   Output Register B (Port B with handshake)
 *   reg 1  0x0200  ORA   Output Register A
 *   reg 2  0x0400  DDRB  Data Direction Register B (1=output)
 *   reg 3  0x0600  DDRA  Data Direction Register A
 *   reg 4  0x0800  T1CL  Timer 1 counter low  (read clears IFR T1)
 *   reg 5  0x0A00  T1CH  Timer 1 counter high
 *   reg 6  0x0C00  T1LL  Timer 1 latch low
 *   reg 7  0x0E00  T1LH  Timer 1 latch high
 *   reg 8  0x1000  T2CL  Timer 2 counter low
 *   reg 9  0x1200  T2CH  Timer 2 counter high
 *   reg A  0x1400  SR    Shift Register
 *   reg B  0x1600  ACR   Auxiliary Control Register
 *   reg C  0x1800  PCR   Peripheral Control Register
 *   reg D  0x1A00  IFR   Interrupt Flag Register (read; write clears bits)
 *   reg E  0x1C00  IER   Interrupt Enable Register
 *   reg F  0x1E00  ORBnh Output Register B (no handshake)
 *
 * Port B bits (Beige G3 / Cuda):
 *   bit 3  TREQ  Cuda Transfer Request (output from Cuda, active LOW)
 *   bit 4  TIP   Transfer In Progress (output from host, active LOW)
 *   bit 5  TACK  Transfer Acknowledge (output from host, toggles per byte)
 *
 * Cuda state machine (Phase 2 implementation):
 *   - Cuda starts in IDLE.  TREQ=1 (not requesting).
 *   - When the host sends a "start transfer" (TIP=0) and shifts bytes via
 *     SR, the Cuda receives each byte.
 *   - After a complete command packet, Cuda queues a response (if any).
 *   - TREQ goes low when a response is queued; host reads it via SR.
 *   - Phase 2 supports:
 *     Pseudo packet 0x00 RESET     → ACK only
 *     Pseudo packet 0x08 ADB_RESET → ACK only
 *     Pseudo packet 0x01..0x0E misc → ACK with minimal data
 *     ADB packet             → ACK (no real ADB devices)
 *     PRAM read/write        → 256-byte PRAM array
 *     RTC read/write         → 32-bit seconds counter
 *
 * References:
 *   Linux drivers/macintosh/via-cuda.c
 *   PearPC sw/g3cpu/pearpc/src/io/cuda/cuda.cc (behavioural spec)
 *   Apple Technical Note HW07, HW26
 */
`include "macg3_bus.vh"

module cuda_via (
    input  wire        clk,
    input  wire        rst_n,

    /* bus slave; addr is offset from heathrow BAR (we see +0x16000..) */
    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,

    /* IRQ to heathrow PIC (Cuda VIA interrupt) */
    output wire        irq_via
);

/* ------------------------------------------------------------------ */
/* VIA register file                                                    */
/* ------------------------------------------------------------------ */
reg [7:0] orb;      /* Port B output  */
reg [7:0] ora;
reg [7:0] ddrb;     /* 1=output */
reg [7:0] ddra;
reg [7:0] sr;       /* Shift Register */
reg [7:0] acr;      /* Auxiliary Control */
reg [7:0] pcr;
reg [7:0] ifr;      /* Interrupt flags */
reg [7:0] ier;      /* Interrupt enables */

/* Timer 1 */
reg [15:0] t1_counter;
reg [15:0] t1_latch;
/* Timer 2 */
reg [15:0] t2_counter;

/* tick_div / startup_ctr removed: startup now fires on IER SR-enable write */

/* ------------------------------------------------------------------ */
/* Port B with Cuda handshake signals                                   */
/* ------------------------------------------------------------------ */
/* Bits in Port B visible to the host:
 *   bit 3: TREQ = cuda_treq_n (from Cuda side, active low)
 *   bit 4: TIP  = tip_n driven by host
 *   bit 5: TACK = tack driven by host
 * The host "reads" ORB and sees: orb with bit 3 replaced by !cuda_treq_n
 */
reg  cuda_treq_n;  /* Cuda's TREQ output: 0=Cuda wants to send */

wire tip_n  = ~orb[5];  /* host: TIP active-low (bit5); 0=transfer in progress */
wire tack   =  orb[4];  /* host: TACK per byte (bit4) */

/* Combinatorial TREQ: deassert in the same cycle the last byte is acknowledged.
 * Without this, the host reads bit3=0 (TREQ asserted) in the same posedge
 * where all_sent fires, because cuda_treq_n is a register and its NBA update
 * is not visible until the next cycle. */
wire treq_all_sent = (cuda_state == CS_SEND) & (resp_ptr >= resp_len) & (tack != tack_prev);
wire treq_out      = cuda_treq_n | treq_all_sent;

/* Bit 3 is Cuda's TREQ_N — always driven by Cuda side, NOT part of
   the float-high term (exclude 8'h08 from the input mask). */
wire [7:0] portb_read = (orb & ddrb) |           /* host outputs */
           ({7'h0, treq_out} << 3) |              /* bit3=TREQ from Cuda */
           (~ddrb & 8'hF7);                        /* other input bits float high */

/* IFR bits:
 *   bit 0: CA2 (not used)
 *   bit 1: CA1 (not used)
 *   bit 2: SR  (shift register complete)
 *   bit 3: CB2 (not used)
 *   bit 4: CB1 (Cuda clock, not used directly)
 *   bit 5: T2  (timer 2 timeout)
 *   bit 6: T1  (timer 1 timeout)
 *   bit 7: ANY (= OR of enabled flags)
 */
wire ifr_any = |(ifr[6:0] & ier[6:0]);

/* ------------------------------------------------------------------ */
/* Cuda packet state machine                                            */
/* ------------------------------------------------------------------ */
/* Cuda packet types (first nibble of first byte) */
localparam PKT_ADB    = 4'h0;
localparam PKT_PSEUDO = 4'h1;

/* Cuda pseudo-commands */
localparam PSEUDO_CUDA_RESET    = 8'h00;
localparam PSEUDO_REBOOT        = 8'h11;
localparam PSEUDO_SET_RTC       = 8'h09;
localparam PSEUDO_GET_RTC       = 8'h03;
localparam PSEUDO_SET_PRAM      = 8'h1A;
localparam PSEUDO_READ_PRAM     = 8'h1B;
localparam PSEUDO_COMBINED_RESET= 8'h11;
localparam PSEUDO_WAKEUP_TIMER  = 8'h08;

/* Cuda FSM states */
localparam CS_IDLE      = 4'd0;  /* Cuda idle, TREQ=1 */
localparam CS_RECV_WAIT = 4'd1;  /* waiting for host to bring TIP=0 */
localparam CS_RECV      = 4'd2;  /* receiving command bytes from host */
localparam CS_PROCESS   = 4'd3;  /* processing command (1 cycle) */
localparam CS_SEND_REQ  = 4'd4;  /* Cuda asserts TREQ=0, waits for host */
localparam CS_SEND      = 4'd5;  /* sending response bytes to host */
localparam CS_DONE      = 4'd6;  /* transfer complete */

reg [3:0]  cuda_state;
reg [7:0]  cmd_buf [0:15];  /* command bytes received */
reg [3:0]  cmd_len;         /* number of bytes received */
reg [7:0]  resp_buf [0:15]; /* response bytes to send */
reg [3:0]  resp_len;        /* total response bytes */
reg [3:0]  resp_ptr;        /* current send index */
reg        sr_pending;      /* SR byte ready to shift in/out */
reg [7:0]  sr_next;         /* next byte for SR */
reg        tack_prev;       /* previous TACK state for edge detect */

/* startup_done: set when host enables SR interrupt (IER SR bit).
   Gates IDLE→RECV: Cuda stays in CS_IDLE until startup packet is
   launched, since orb reset=0xFF (bit5=1=TIP) would otherwise push
   Cuda into CS_RECV immediately at reset. */
reg        startup_done;

/* PRAM: 256 bytes.  Sensible defaults for boot. */
reg [7:0]  pram [0:255];
/* RTC: 32-bit seconds since Jan 1 1904 */
reg [31:0] rtc_secs;

/* ------------------------------------------------------------------ */
/* Command processor                                                    */
/* ------------------------------------------------------------------ */
/* Called (combinatorially prepared, registered on CS_PROCESS) when a  */
/* complete packet has been received.  Sets resp_buf/resp_len.          */

task process_cmd;
    integer i;
    reg [7:0] pkt_type;
    reg [7:0] cmd;
    reg [7:0] addr_b;
    begin
        pkt_type = {4'h0, cmd_buf[0][7:4]}; /* upper nibble = type */
        cmd      = {4'h0, cmd_buf[0][3:0]}; /* lower nibble varies */

        resp_len  = 4'd0;
        resp_ptr  = 4'd0;

        if (pkt_type == {4'h0, PKT_PSEUDO}) begin
            case (cmd_buf[1])
                PSEUDO_CUDA_RESET: begin
                    /* ACK: echo header byte */
                    resp_buf[0] = 8'h00;
                    resp_len    = 4'd1;
                end
                PSEUDO_GET_RTC: begin
                    resp_buf[0] = 8'h01; /* packet type = Pseudo reply */
                    resp_buf[1] = PSEUDO_GET_RTC;
                    resp_buf[2] = rtc_secs[31:24];
                    resp_buf[3] = rtc_secs[23:16];
                    resp_buf[4] = rtc_secs[15:8];
                    resp_buf[5] = rtc_secs[7:0];
                    resp_len    = 4'd6;
                end
                PSEUDO_SET_RTC: begin
                    if (cmd_len >= 4'd6) begin
                        rtc_secs = {cmd_buf[2], cmd_buf[3],
                                    cmd_buf[4], cmd_buf[5]};
                    end
                    resp_buf[0] = 8'h01;
                    resp_buf[1] = PSEUDO_SET_RTC;
                    resp_len    = 4'd2;
                end
                PSEUDO_READ_PRAM: begin
                    addr_b = cmd_buf[2];
                    resp_buf[0] = 8'h01;
                    resp_buf[1] = PSEUDO_READ_PRAM;
                    resp_buf[2] = pram[addr_b];
                    resp_len    = 4'd3;
                end
                PSEUDO_SET_PRAM: begin
                    addr_b = cmd_buf[2];
                    if (cmd_len >= 4'd4)
                        pram[addr_b] = cmd_buf[3];
                    resp_buf[0] = 8'h01;
                    resp_buf[1] = PSEUDO_SET_PRAM;
                    resp_len    = 4'd2;
                end
                default: begin
                    /* Generic ACK */
                    resp_buf[0] = 8'h01;
                    resp_buf[1] = cmd_buf[1];
                    resp_len    = 4'd2;
                end
            endcase
        end else begin
            /* ADB packet: return empty ADB response (no device) */
            resp_buf[0] = 8'h00;  /* ADB reply, no data */
            resp_buf[1] = cmd_buf[0];
            resp_len    = 4'd2;
        end
    end
endtask

/* ------------------------------------------------------------------ */
/* VIA bus access handler                                               */
/* ------------------------------------------------------------------ */
always @(posedge clk or negedge rst_n) begin : via_bus
    integer i;
    if (!rst_n) begin
        orb         <= 8'hFF;
        ora         <= 8'hFF;
        ddrb        <= 8'h00;
        ddra        <= 8'h00;
        sr          <= 8'h00;
        acr         <= 8'h00;
        pcr         <= 8'h00;
        ifr         <= 8'h00;
        ier         <= 8'h00;
        t1_counter  <= 16'hFFFF;
        t1_latch    <= 16'hFFFF;
        t2_counter  <= 16'hFFFF;
        rdata       <= 32'h0;
        ack         <= 1'b0;
        cuda_state  <= CS_IDLE;
        cuda_treq_n <= 1'b1;
        cmd_len     <= 4'h0;
        resp_len    <= 4'h0;
        resp_ptr    <= 4'h0;
        sr_pending  <= 1'b0;
        tack_prev   <= 1'b0;
        startup_done <= 1'b0;
        rtc_secs    <= 32'hB68E0100; /* ~2004-01-01 as a rough default */
        for (i = 0; i < 256; i = i + 1)
            pram[i] <= 8'h00;
        /* PRAM byte 0xE2 bit 2 = "ignore commands" = 0 by default */
        /* Boot PRAM: typical Beige G3 defaults */
        pram[8'h4A] <= 8'h01; /* parameter RAM version */
        for (i = 0; i < 16; i = i + 1) begin
            resp_buf[i] <= 8'h00;
            cmd_buf[i]  <= 8'h00;
        end
    end else begin
        ack <= 1'b0;

        /* Timer 1 (free-run or one-shot per ACR) */
        if (t1_counter == 16'h0) begin
            t1_counter <= t1_latch;
            ifr[6] <= 1'b1;  /* T1 timeout */
        end else
            t1_counter <= t1_counter - 16'h1;

        if (t2_counter == 16'h0)
            ifr[5] <= 1'b1;
        else
            t2_counter <= t2_counter - 16'h1;

        /* IFR bit 7 = any enabled flag */
        ifr[7] <= ifr_any;

        /* ---------------------------------------------------------- */
        /* Startup trigger: fire device-initiated exchange when host  */
        /* enables SR interrupt (IER write bit7=1, bit2=1).          */
        /* This fires at fff052d0 (IER=0x84), 2 cycles before the    */
        /* BootROM reads ORB at fff052dc to check TREQ.               */
        /* ---------------------------------------------------------- */
        if (!startup_done && we && (addr[12:9] == 4'hE)
                          && wdata[7] && wdata[2]) begin
            $display("CUDA startup: IER SR-enable write, launching exchange");
            resp_buf[0] <= 8'h01;
            resp_buf[1] <= 8'h00;
            resp_len    <= 4'd2;
            resp_ptr    <= 4'd0;
            startup_done <= 1'b1;
            cuda_state   <= CS_SEND_REQ;
        end

        /* ---------------------------------------------------------- */
        /* Cuda state machine                                           */
        /* ---------------------------------------------------------- */
        tack_prev <= tack;

        case (cuda_state)
            CS_IDLE: begin
                /* Nothing to do; TREQ=1 */
                cuda_treq_n <= 1'b1;
            end

            CS_SEND_REQ: begin
                /* Assert TREQ, preload first byte, enter CS_SEND immediately.
                 * TREQ stays asserted through CS_SEND until all bytes sent.
                 * BootROM's fff052f0 delay (3333 reads) gives us time to hold
                 * TREQ before it checks bit3 at fff052f8. */
                $display("CUDA CS_SEND_REQ: startup exchange, sr=%02x", resp_buf[0]);
                cuda_treq_n <= 1'b0;
                sr          <= resp_buf[0];
                resp_ptr    <= 4'd1;
                ifr[2]      <= 1'b1;
                cuda_state  <= CS_SEND;
            end

            CS_SEND: begin
                /* On each TACK toggle, advance to next byte */
                if (tack != tack_prev) begin
                    if (resp_ptr < resp_len) begin
                        $display("CUDA CS_SEND: TACK toggle, advance ptr=%0d->%0d sr=0x%02x->0x%02x",
                                 resp_ptr, resp_ptr+1, sr, resp_buf[resp_ptr]);
                        sr       <= resp_buf[resp_ptr];
                        resp_ptr <= resp_ptr + 4'd1;
                        ifr[2]   <= 1'b1;
                    end else begin
                        $display("CUDA CS_SEND: all_sent ptr=%0d len=%0d treq_n=>1",
                                 resp_ptr, resp_len);
                        cuda_treq_n <= 1'b1;
                        cuda_state  <= CS_IDLE;
                    end
                end else if (tip_n) begin
                    /* Host ended transfer early */
                    cuda_treq_n <= 1'b1;
                    cuda_state  <= CS_IDLE;
                end
            end

            CS_RECV: begin
                /* On each TACK toggle, the host is sending us a byte via SR */
                if (tack != tack_prev) begin
                    if (cmd_len < 4'd15) begin
                        cmd_buf[cmd_len] <= sr; /* SR has the byte host wrote */
                        cmd_len <= cmd_len + 4'd1;
                        ifr[2]  <= 1'b1; /* SR interrupt */
                    end
                end
                /* When host releases TIP, command is complete */
                if (tip_n && cmd_len > 4'd0) begin
                    cuda_state <= CS_PROCESS;
                end
            end

            CS_PROCESS: begin
                process_cmd;
                cmd_len <= 4'd0;
                if (resp_len > 4'd0)
                    cuda_state <= CS_SEND_REQ;
                else begin
                    cuda_treq_n <= 1'b1;  /* no response: release TREQ */
                    cuda_state  <= CS_IDLE;
                end
            end

            default: cuda_state <= CS_IDLE;
        endcase

        /* When host asserts TIP (bit5=1, tip_n=0), start receiving (only
           after startup packet sent; prevents orb=0xFF reset value from
           immediately pushing Cuda into CS_RECV before the startup timer
           fires).  Assert TREQ=0 to acknowledge the transfer start. */
        if (!tip_n && cuda_state == CS_IDLE && startup_done) begin
            cmd_len      <= 4'd0;
            cuda_state   <= CS_RECV;
            cuda_treq_n  <= 1'b0;   /* ack: host transfer started */
            tack_prev    <= tack;   /* snapshot: ignore TACK change that accompanied
                                       the TIP assertion (ORB write sets both bits) */
        end

        /* ---------------------------------------------------------- */
        /* Bus access                                                   */
        /* ---------------------------------------------------------- */
        if (we || re) begin
            ack <= 1'b1;
            /* Register select: addr[12:9] picks the VIA register */
            case (addr[12:9])
                4'h0: begin   /* ORB / ORBnh (0x0000, 0x1E00) */
                    if (re) begin
                        $display("DBG ORB_READ: orb=%02x ddrb=%02x treq_n=%b treq_all_sent=%b treq_out=%b portb=%02x cs=%0d resp_ptr=%0d resp_len=%0d tack=%b tack_prev=%b",
                                 orb, ddrb, cuda_treq_n, treq_all_sent, treq_out, portb_read,
                                 cuda_state, resp_ptr, resp_len, tack, tack_prev);
                        rdata <= {24'h0, portb_read};
                    end
                    if (we) begin
                        orb <= wdata[7:0];
                    end
                end
                4'h1: begin   /* ORA */
                    if (re) rdata <= {24'h0, ora};
                    if (we) ora <= wdata[7:0];
                end
                4'h2: begin   /* DDRB */
                    if (re) rdata <= {24'h0, ddrb};
                    if (we) ddrb <= wdata[7:0];
                end
                4'h3: begin   /* DDRA */
                    if (re) rdata <= {24'h0, ddra};
                    if (we) ddra <= wdata[7:0];
                end
                4'h4: begin   /* T1CL - reading clears T1 flag */
                    if (re) begin
                        rdata   <= {24'h0, t1_counter[7:0]};
                        ifr[6]  <= 1'b0;
                    end
                    if (we) t1_latch[7:0] <= wdata[7:0];
                end
                4'h5: begin   /* T1CH */
                    if (re) rdata <= {24'h0, t1_counter[15:8]};
                    if (we) begin
                        t1_latch[15:8] <= wdata[7:0];
                        t1_counter     <= {wdata[7:0], t1_latch[7:0]};
                        ifr[6]         <= 1'b0;
                    end
                end
                4'h6: begin   /* T1LL */
                    if (re) rdata <= {24'h0, t1_latch[7:0]};
                    if (we) t1_latch[7:0] <= wdata[7:0];
                end
                4'h7: begin   /* T1LH */
                    if (re) rdata <= {24'h0, t1_latch[15:8]};
                    if (we) t1_latch[15:8] <= wdata[7:0];
                end
                4'h8: begin   /* T2CL */
                    if (re) begin
                        rdata   <= {24'h0, t2_counter[7:0]};
                        ifr[5]  <= 1'b0;
                    end
                    if (we) t2_counter[7:0] <= wdata[7:0];
                end
                4'h9: begin   /* T2CH */
                    if (re) rdata <= {24'h0, t2_counter[15:8]};
                    if (we) begin
                        t2_counter[15:8] <= wdata[7:0];
                        ifr[5]           <= 1'b0;
                    end
                end
                4'hA: begin   /* SR - Shift Register */
                    if (re) begin
                        rdata  <= {24'h0, sr};
                        ifr[2] <= 1'b0;  /* 6522: reading SR clears SR interrupt */
                    end
                    if (we) begin
                        sr    <= wdata[7:0];
                        ifr[2] <= 1'b0;  /* writing SR also clears SR flag */
                    end
                end
                4'hB: begin   /* ACR */
                    if (re) rdata <= {24'h0, acr};
                    if (we) acr <= wdata[7:0];
                end
                4'hC: begin   /* PCR */
                    if (re) rdata <= {24'h0, pcr};
                    if (we) pcr <= wdata[7:0];
                end
                4'hD: begin   /* IFR (write clears bits) */
                    if (re) rdata <= {24'h0, ifr};
                    if (we) ifr <= ifr & ~wdata[7:0];
                end
                4'hE: begin   /* IER */
                    if (re) rdata <= {24'h0, ier | 8'h80};
                    if (we) begin
                        if (wdata[7])    /* bit 7 = set enables */
                            ier <= ier | {1'b0, wdata[6:0]};
                        else             /* bit 7 = 0: clear enables */
                            ier <= ier & ~{1'b0, wdata[6:0]};
                    end
                end
                4'hF: begin   /* ORBnh (alias of ORB, no handshake) */
                    if (re) rdata <= {24'h0, portb_read};
                    if (we) orb <= wdata[7:0];
                end
                default: begin
                    if (re) rdata <= 32'hFFFFFFFF;
                end
            endcase
        end
    end
end

assign irq_via = ifr_any;

endmodule

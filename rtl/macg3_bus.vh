/*
 * macg3_bus.vh -- internal sim bus signal definitions
 *
 * Simple synchronous 32-bit bus between the top-level address
 * decoder and the peripheral blocks. The CPU side is driven by
 * sim_top.cpp / bus_verilator.cc; the peripheral side is each
 * RTL module's slave port.
 *
 * Values are in PPC (big-endian) significance on the data lines.
 * Example: a 4-byte read of guest bytes [0x12,0x34,0x56,0x78]
 * returns rdata = 32'h12345678.
 *
 * size encoding: 0=byte(1), 1=halfword(2), 2=word(4), 3=dword(8)
 * be[3:0]: byte enables, be[3]=MSB byte, be[0]=LSB byte.
 *
 * Access protocol (1-cycle or multi-cycle):
 *   - hold addr/wdata/we/re/size/be stable
 *   - assert re or we for one clock
 *   - wait for ack (combinatorial or registered in peripheral)
 *   - rdata valid on same cycle as ack
 *   - err: address not decoded (master abort)
 */

// Shared by macg3_top.v and all peripheral modules via `include.
`ifndef MACG3_BUS_VH
`define MACG3_BUS_VH

// Bus width constants (for readability in peripheral code)
`define BUS_ADDR_W 32
`define BUS_DATA_W 32
`define BUS_SIZE_W 2

`endif

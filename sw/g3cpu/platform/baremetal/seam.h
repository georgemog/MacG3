/*
 * MacG3 Phase 3: seam register block of the MiSTer core on the LW-H2F
 * bridge (fpga/rtl/macg3_seam.v, docs/phase3.md section 2). Byte offsets,
 * 32-bit little-endian words. Plain C, shared by the firmware and the
 * g3core CLI.
 */
#ifndef MACG3_SEAM_H
#define MACG3_SEAM_H

#define G3SEAM_BASE		0xFF200000	/* LW-H2F bridge */
#define G3SEAM_ID_VALUE		0x4D473353u

#define G3SEAM_ID		0x00
#define G3SEAM_VERSION		0x04
#define G3SEAM_CTRL		0x08
#define  G3SEAM_CTRL_RESET	(1u << 0)	/* chipset held in reset */
#define  G3SEAM_CTRL_DMA	(1u << 1)	/* DBDMA -> ACP enabled */
#define  G3SEAM_CTRL_IRQ	(1u << 2)	/* IRQ mirror -> ACP enabled */
#define G3SEAM_STATUS		0x0C
#define  G3SEAM_ST_IRQ		(1u << 0)
#define  G3SEAM_ST_RXREADY	(1u << 1)
#define  G3SEAM_ST_TXEMPTY	(1u << 2)
#define G3SEAM_RAM_BASE		0x10
#define G3SEAM_RAM_SIZE		0x14
#define G3SEAM_ROM_BASE		0x18
#define G3SEAM_ROM_SIZE		0x1C
#define G3SEAM_IRQ_ADDR		0x20
#define G3SEAM_MMIO_CNT		0x24
#define G3SEAM_MMIO_TMO		0x28
#define G3SEAM_DMA_CNT		0x2C
#define G3SEAM_DMA_ERR		0x30
#define G3SEAM_AUDIO_CNT	0x34
#define G3SEAM_IRQ_WR		0x38
#define G3SEAM_LAST_PA		0x3C
#define G3SEAM_CON_TX		0x40	/* read pops: bit8 valid, [7:0] byte */
#define G3SEAM_CON_RX		0x44	/* write byte; read bit0 = can accept */
#define G3SEAM_CYCLES		0x48
#define G3SEAM_SCRATCH		0x4C
/* VERSION >= 0x00030002 */
#define G3SEAM_IRQ		0x50	/* bit0 = irq_out only: pollable as the IRQ word */
#define G3SEAM_DMA_ERR_PA	0x54	/* guest PA of the first DMA_ERR access */
#define G3SEAM_DMA_ERR_INFO	0x58	/* bit31 valid, bit8 write, [3:0] byte enables */
#define G3SEAM_DMA_ROMWR	0x5C	/* DBDMA writes into the ROM window (dropped, not errors) */
#define G3SEAM_UART_RX		0x60	/* bytes received on UART_RXD */
#define G3SEAM_UART_OVR		0x64	/* bytes dropped, UART RX FIFO full */
#define G3SEAM_ESCC_RX		0x68	/* bytes taken by the ESCC ch A receiver */
#define G3SEAM_VERSION_IRQREG	0x00030002u

/* guest MMIO through the H2F bridge: host = guest PA - G3H2F_SHIFT */
#define G3H2F_GUEST_MIN		0xC4000000u
#define G3H2F_SHIFT		0x04000000u

#endif

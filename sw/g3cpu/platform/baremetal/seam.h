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
#define  G3SEAM_ST_PWROFF	(1u << 3)	/* = POWER bit0 (v3.5) */
#define  G3SEAM_ST_RESTART	(1u << 4)	/* = POWER bit1 (v3.5) */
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
/* VERSION >= 0x00030003: ADB input, block-device server */
#define G3SEAM_ADB_KEY		0x6C	/* write [7:0] ADB key code, bit7 = released */
#define G3SEAM_ADB_MOUSE	0x70	/* write [7:0] dx, [15:8] dy (signed, + = down), bit16 button */
#define G3SEAM_VERSION_BLK	0x00030003u
/* VERSION >= 0x00030004 */
#define G3SEAM_ATA_CNT		0x74	/* guest CPU accesses to IDE0 (PA 0xF3020000-0xF3020FFF); write clears */
#define G3SEAM_VERSION_ATA	0x00030004u
/* VERSION >= 0x00030005: Cuda power control */
#define G3SEAM_POWER		0x78	/* read-only, sticky until the chipset reset (CTRL bit0) */
#define  G3SEAM_POWER_OFF	(1u << 0)	/* Cuda POWER_DOWN (pseudo 0x0A) received */
#define  G3SEAM_POWER_RESTART	(1u << 1)	/* Cuda RESTART_SYSTEM (pseudo 0x11) received */
#define G3SEAM_VERSION_POWER	0x00030005u
/* VERSION >= 0x00030006: Cuda PRAM / RTC backdoor (battery-backed state, host save/restore) */
#define G3SEAM_PRAM_ADDR	0x7C	/* [8:0]: 0x000-0x0FF PRAM, 0x100-0x103 RTC (BE secs since 1904) */
#define G3SEAM_PRAM_DATA	0x80	/* read/write [7:0] at PRAM_ADDR, then PRAM_ADDR += 1;
					   writes ignored while the chipset is in reset */
#define G3SEAM_PRAM_BYTES	260	/* file image: 256 PRAM + 4 RTC (as the sim's --bus-pram-file) */
#define G3SEAM_VERSION_PRAM	0x00030006u
/* VERSION >= 0x00030008: BMac host window at LW 0x20000-0x2FFFF (rtl/bmac.v, tools/macg3_net) */
#define G3SEAM_VERSION_NET	0x00030008u

/* block-device server (fpga/rtl/macg3_blk.v): LW offsets from G3SEAM_BASE */
#define G3BLK_DATA(u)		(0x10000 + (u) * 0x2000)	/* 8 KB, byte 4k in lane 0 */
#define G3BLK_REG(u, r)		(0x18000 + (u) * 0x20 + (r))
#define  G3BLK_CFG		0x00	/* bit0 present, bit1 write protect (unit 1) */
#define  G3BLK_CFG_CHANGE	0x4	/* CFG write: media change (present low one clock; macg3_blk) */
#define  G3BLK_SIZE		0x04	/* 512-byte sectors */
#define  G3BLK_REQ		0x08	/* bit31 pending, bit8 write, [4:0] sectors */
#define  G3BLK_LBA		0x0C
#define  G3BLK_ACK		0x10	/* write: done */
#define  G3BLK_NREQ		0x14	/* requests acked (either host) */
#define  G3BLK_DSIZE		0x18	/* size the drive sees (LW SIZE or hps_io mount) */
#define G3BLK_ID		0x18060	/* 0x424C4B31 */
#define G3BLK_ID_VALUE		0x424C4B31u
#define G3BLK_PENDING		0x18064	/* [2:0] req per unit, [10:8] write per unit */
#define G3BLK_DRIVES		0x18068	/* [2:0] present, [6:4] LW-owned, [10:8] hps_io busy, [14:12] req */
#define G3BLK_UNITS		3	/* 0 ATA IDE0, 1 SCSI ID 0, 2 CD-ROM ID 3 */
/* VERSION >= 0x00030009: disk data through a DDR buffer (docs/disk_ddr.md phase 2) */
#define G3SEAM_VERSION_DDRDISK	0x00030009u
#define G3BLK_DDRBASE		0x1806C	/* [31:16] host PA (64 KB aligned), bit0 enable */
#define G3BLK_DDRSTAT		0x18070	/* [15:0] engine copies, [31:16] AXI errors */
#define G3BLK_DDR_SLOT		0x2000	/* unit u's 8 KB slot at DDRBASE + u * 0x2000 */
#define G3BLK_ACK_DDR		0x2	/* ACK value: read data is in the slot, copy then ack */
#define G3BLK_MAP_SIZE		0x20000
/* VERSION >= 0x0003000A: Main_MiSTer OSD status[31:0], read only (run_main.sh: boot device, RAM size) */
#define G3SEAM_VERSION_OSD	0x0003000Au
#define G3SEAM_OSD		0x94
#define  G3OSD_BOOT_CD		(1u << 5)	/* "Boot from" CD-ROM */
#define  G3OSD_RAM(s)		(((s) >> 6) & 3)	/* 0 128 MB, 1 256 MB, 2 64 MB */
#define  G3OSD_CD_ATAPI		(1u << 8)	/* "CD-ROM bus" IDE1 (ATAPI) */
/* VERSION >= 0x0003000B: CFG, read/write, not touched by the chipset reset */
#define G3SEAM_VERSION_CFG	0x0003000Bu
#define G3SEAM_CFG		0x98
#define  G3CFG_CD_ATAPI		(1u << 0)	/* CD-ROM image on IDE1 as an ATAPI drive (rtl/atapi_cd.v), else SCSI ID 3 */

/* BMac host window (rtl/bmac.v): LW offsets from G3SEAM_BASE (VERSION >= 0x00030008) */
#define G3NET_RX_SLOT(s)	(0x20000 + (s) * 0x800)	/* 4 x 2 KB, rw, byte 4k in lane 0 */
#define G3NET_TX_SLOT(s)	(0x22000 + (s) * 0x800)	/* 2 x 2 KB, ro */
#define G3NET_RX_SLOTS		4
#define G3NET_TX_SLOTS		2
#define G3NET_ID		0x23000	/* 0x424D4E31 */
#define G3NET_ID_VALUE		0x424D4E31u
#define G3NET_CTRL		0x23004	/* bit0 link up, bit1 host attached */
#define G3NET_MAC_HI		0x23008	/* [15:0] station address bytes 0..1 (byte 0 in 15:8) */
#define G3NET_MAC_LO		0x2300C	/* bytes 2..5 (byte 2 in 31:24) */
#define G3NET_TX_PUT		0x23010	/* [3:0] frames committed by the guest */
#define G3NET_TX_GET		0x23014	/* [3:0] frames taken by the host */
#define G3NET_TXLEN(s)		(0x23018 + (s) * 4)
#define G3NET_RX_PUT		0x23020	/* [3:0] frames posted by the host */
#define G3NET_RX_GET		0x23024	/* [3:0] frames delivered or dropped */
#define G3NET_RXLEN(s)		(0x23028 + (s) * 4)
#define G3NET_RXCFG		0x23040	/* guest RXCFG: 0x1 enable, 0x40 promiscuous, 0x100 FCS, 0x200 reject own */
#define G3NET_TXCFG		0x23044
#define G3NET_MADD01		0x23048	/* {MADD1, MADD0} */
#define G3NET_MADD2		0x2304C
#define G3NET_HASH_LO		0x23050	/* hash bits 31:0 */
#define G3NET_HASH_HI		0x23054	/* hash bits 63:32 */
#define G3NET_TX_FRAMES		0x23058
#define G3NET_RX_FRAMES		0x2305C
#define G3NET_RX_DROP		0x23060
#define G3NET_TX_DROP		0x23064
#define G3NET_STATE		0x23068	/* {INTDISABLE, STAT} */
#define G3NET_MAP_SIZE		0x24000

/* guest MMIO through the H2F bridge: host = guest PA - G3H2F_SHIFT */
#define G3H2F_GUEST_MIN		0xC4000000u
#define G3H2F_SHIFT		0x04000000u

#endif

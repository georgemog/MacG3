/* MacG3 Phase 1b: firmware layout (docs/phase1b_plan.md section 2).
 * Linked and loaded at its physical address; runs 1:1 (VA = PA). */
ENTRY(_start)

MEMORY
{
	FW (rwx) : ORIGIN = 0x24000000, LENGTH = 4M
	HEAP (rw) : ORIGIN = 0x24500000, LENGTH = 43M	/* memmap.h G3_HEAP_SIZE (jit/0176) */
}

SECTIONS
{
	.text : {
		KEEP(*(.text.start))
		*(.text .text.*)
		*(.glue_7 .glue_7t .vfp11_veneer .v4_bx)
	} > FW
	.rodata : ALIGN(8) { *(.rodata .rodata.*) } > FW
	.ARM.exidx : { __exidx_start = .; *(.ARM.exidx*) __exidx_end = .; } > FW
	.init_array : ALIGN(4) {
		__init_array_start = .;
		KEEP(*(SORT(.init_array.*)))
		KEEP(*(.init_array))
		__init_array_end = .;
	} > FW
	.data : ALIGN(8) { *(.data .data.*) } > FW
	.bss (NOLOAD) : ALIGN(8) {
		__bss_start = .;
		*(.bss .bss.*) *(COMMON)
		. = ALIGN(8);
		__bss_end = .;
	} > FW
	__fw_end = .;

	/* stacks at the start of the stack+heap area, heap after them */
	.stacks (NOLOAD) : ALIGN(16) {
		. += 0x10000; __stack_svc_top = .;
		. += 0x1000;  __stack_abt_top = .;
		. += 0x1000;  __stack_und_top = .;
		. += 0x400;   __stack_irq_top = .;
		. += 0x400;   __stack_fiq_top = .;
		. = ALIGN(4096);
		__heap_start = .;
	} > HEAP
	__heap_end = ORIGIN(HEAP) + LENGTH(HEAP);

	/DISCARD/ : { *(.comment) *(.note*) *(.ARM.attributes) }
}

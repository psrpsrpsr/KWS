OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS {
 . = 0x1c008000;
 .text : { KEEP(*(.text.start)) *(.text*) }
 .rodata : { *(.rodata*) }
 .data : { *(.data*) *(.sdata*) }
 .bss (NOLOAD) : { *(.bss*) *(.sbss*) *(COMMON) }
 ASSERT(SIZEOF(.bss) == 0, "Acceptance image requires explicit BSS initialization if globals are added")
 ASSERT(. < 0x1c00e000, "Firmware overlaps reserved stack area")
}

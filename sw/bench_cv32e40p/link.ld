OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS {
  /DISCARD/ : { *(.eh_frame*) }
  . = 0x1c000080;
  .text : {
    KEEP(*(.text.start))
    *(.text*)
  }
  ASSERT(_start == 0x1c000080, "CV32E40P reset vector mismatch")
  .rodata : ALIGN(4) { *(.rodata*) }
  .data   : ALIGN(4) { *(.data*) *(.sdata*) }
  .bss (NOLOAD) : ALIGN(4) {
    __bss_start = .;
    *(.bss*) *(.sbss*) *(COMMON)
    . = ALIGN(4);
    __bss_end = .;
  }
  ASSERT(. < 0x1c01e000, "Benchmark image overlaps stack")
}

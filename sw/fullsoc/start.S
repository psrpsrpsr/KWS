.section .text.start,"ax",@progbits
.global _start
_start:
  li sp, 0x1c00fff0
  call main
1: j 1b

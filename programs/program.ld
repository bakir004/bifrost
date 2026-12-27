/* How every program is laid out. PROG_BASE (USER_BASE in the Makefile) is the
   same VIRTUAL address for every program: each one gets its own page table,
   so each sees its own memory there. */
ENTRY(_start)

SECTIONS
{
    . = PROG_BASE;
    .text : { KEEP(*(.text.start)) *(.text .text.*) }
    .rodata : { *(.rodata .rodata.*) }
    /* .bss goes INSIDE .data, so the flat binary contains its zeros too:
       nothing at runtime has to clear it. */
    .data : { *(.data .data.*) *(.bss .bss.*) *(COMMON) }
    /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }
}

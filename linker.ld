ENTRY(_start)

SECTIONS
{
    /* QEMU 'virt' machine: RAM starts at 0x40000000 */
    . = 0x40080000;

    .text : { KEEP(*(.text.boot)) *(.text .text.*) }
    .rodata : { *(.rodata .rodata.*) }
    .tbss : { *(.tbss .tbss.*) }      /* Odin's thread-local variables (not used: no threads) */
    .data : { *(.data .data.*) }
    .got : { *(.got .got.*) }         /* a small table of addresses the compiler asked for */

    .bss (NOLOAD) : ALIGN(16) {
        __bss_start = .;
        *(.bss .bss.*) *(COMMON)
        __bss_end = .;
    }

    /* The boot stack's RAM: 16 KB, the same size as every kernel stack. The kernel never uses it at this address:
       mmu_init maps it at the top of slot 0 of the kernel stack area
       (0x8000_0000, kernel/arch/mmu.odin), with nothing mapped below it. So
       the guard below every kernel stack is a hole in the ADDRESSES, and
       costs no RAM. The other tasks' stacks are pool pages, mapped there
       too. */
    . = ALIGN(4096);
    __boot_stack_ram = .;
    . += 0x4000;
    __kernel_end = .;       /* the kernel heap starts here ... */

    /* ... and ends where the page pool starts (POOL_BASE, from the Makefile).
       The pool, up to the end of RAM, is handed out as 4 KB pages: user
       programs' memory and their page tables (kernel/mem_pages.odin). */
    __pool_start = POOL_BASE;
    __pool_end   = POOL_BASE + POOL_SIZE;

    ASSERT(__kernel_end <= __pool_start, "kernel has grown into the page pool")

    /* Not loaded into memory: symbol tables, for llvm-objdump and debuggers. */
    .symtab   0 : { *(.symtab) }
    .strtab   0 : { *(.strtab) }
    .shstrtab 0 : { *(.shstrtab) }

    /* Thrown away. .eh_frame is stack-unwinding data (the kernel never unwinds):
       left unplaced, the linker put it INSIDE the user region, where programs
       could read it. The Makefile links with --orphan-handling=error, so any
       section not placed here stops the build instead of landing somewhere. */
    /DISCARD/ : { *(.eh_frame*) *(.comment) *(.note*) }
}

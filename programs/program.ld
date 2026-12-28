/* How every program is laid out. PROG_BASE (USER_BASE in the Makefile) is the
   same VIRTUAL address for every program: each one gets its own page table,
   so each sees its own memory there.

   PHDRS lists the program's SEGMENTS: what the kernel's ELF loader reads
   (kernel/user_elf.odin). Each is page-aligned, because permissions are set
   per 4 KB page:
     text    code             read + execute
     rodata  constants        read only
     data    globals + .bss   read + write (.bss: memsz > filesz, zeroed by the loader) */
ENTRY(_start)

PHDRS
{
    text   PT_LOAD FLAGS(5); /* R X  (flags: 4 = read, 2 = write, 1 = execute) */
    rodata PT_LOAD FLAGS(4); /* R    */
    data   PT_LOAD FLAGS(6); /* R W  */
    tls    PT_TLS;           /* thread-local variables (Odin's runtime has a few);
                                not a LOAD segment: the loader skips it */
}

SECTIONS
{
    . = PROG_BASE;
    .text : { KEEP(*(.text.start)) *(.text .text.*) } :text
    . = ALIGN(4096);
    .rodata : { *(.rodata .rodata.*) } :rodata
    /* The GOT: addresses the code looks up (e.g. a function's address). The
       linker fills it in and nothing changes it at run time: read only. */
    .got : { *(.got .got.*) } :rodata
    . = ALIGN(4096);
    .data : { *(.data .data.*) } :data
    .tdata : { *(.tdata .tdata.*) } :data :tls
    .tbss  : { *(.tbss .tbss.*) } :data :tls
    .bss  : { *(.bss .bss.*) *(COMMON) } :data
    /* Not loaded: symbol tables, for llvm-objdump (stripped from the .img). */
    .symtab   0 : { *(.symtab) }
    .strtab   0 : { *(.strtab) }
    .shstrtab 0 : { *(.shstrtab) }
    /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }
}

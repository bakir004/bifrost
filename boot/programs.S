// The user programs, included into the kernel image as plain read-only DATA:
// each one is an ELF file (stripped of symbols). They don't run from here:
// `run NAME` reads the ELF's segments and copies them into fresh pages in
// that program's own page table (kernel/user_elf.odin).
// Each program gets two labels: where its bytes start and where they end.
.macro program name
    .balign 16
    .global prog_\name\()_start
    .global prog_\name\()_end
prog_\name\()_start:
    .incbin "build/programs/\name\().img"
prog_\name\()_end:
.endm

.section .rodata.programs, "a"
program hello
program crashme
program sneaky
program spin
program counter
program peek
program heap
program oob
program ask
program selfmod
program child
program family
program format
program fstest
program sh

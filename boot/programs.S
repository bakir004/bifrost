// The user programs' bytes, included into the kernel image as plain read-only
// DATA. They don't run from here: `run NAME` copies a program into fresh pages
// and maps them at USER_BASE in that program's own page table.
// Each program gets two labels: where its bytes start and where they end.
.macro program name
    .balign 16
    .global prog_\name\()_start
    .global prog_\name\()_end
prog_\name\()_start:
    .incbin "build/programs/\name\().bin"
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

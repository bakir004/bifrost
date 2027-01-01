// The program's startup code and its system call routine (its "C runtime").
// Linked first into every program, so _start is at the program's base
// address: the kernel starts a program by jumping there, at EL0.

.section .text.start
.global _start
_start:
    // The kernel already set sp (SP_EL0) to this task's user stack.
    mov     x29, #0             // end of the backtrace
    adrp    x9, std_stdio       // x1: the region spawn shared with us (0 = none);
    str     x1, [x9, :lo12:std_stdio] // std reads it: a grid there = we're in a terminal
    bl      program_main        // the program's main (Odin, exported under this name)
    mov     x0, #0              // returned normally: exit(0)
    mov     x8, #3              // SYS_EXIT
    svc     #0
1:  b       1b                  // not reached

.section .text
// syscall(n, a, b, c, d, e): the Linux ARM64 convention. Number in x8,
// arguments in x0..x4, `svc #0`; the kernel's answer comes back in x0.
.global syscall
syscall:
    mov     x8, x0
    mov     x0, x1
    mov     x1, x2
    mov     x2, x3
    mov     x3, x4
    mov     x4, x5
    svc     #0
    ret

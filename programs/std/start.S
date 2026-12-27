// The program's startup code and its system call routine (its "C runtime").
// Linked first into every program, so _start is at the program's base
// address: the kernel starts a program by jumping there, at EL0.

.section .text.start
.global _start
_start:
    // The kernel already set sp (SP_EL0) to this task's user stack.
    mov     x29, #0             // end of the backtrace
    bl      program_main        // the program's main (Odin, exported under this name)
    mov     x0, #0              // returned normally: exit(0)
    mov     x8, #3              // SYS_EXIT
    svc     #0
1:  b       1b                  // not reached

.section .text
// syscall(n, a, b, c): the Linux ARM64 convention. Number in x8, arguments in
// x0..x2, `svc #0`; the kernel's answer comes back in x0.
.global syscall
syscall:
    mov     x8, x0
    mov     x0, x1
    mov     x1, x2
    mov     x2, x3
    svc     #0
    ret

// Tries something only the kernel may do: mask interrupts. At EL0 the CPU
// refuses and traps to the kernel instead (used by the `sneaky` program).
.global try_mask_irqs
try_mask_irqs:
    msr     daifset, #2
    ret

// entry.S: the places the CPU itself jumps to.
//   _start       QEMU starts the kernel here
//   vectors      the exception table: crashes and interrupts land here
//   irq_entry    saves/restores a task's registers around irq_handler
// Helpers that Odin calls are in cpu.S.

// Entry point. QEMU jumps here with the CPU in EL1 (or EL2), MMU off.
.section .text.boot
.global _start
_start:
    // Only core 0 continues; park the others.
    mrs     x0, mpidr_el1
    and     x0, x0, #0xFF
    cbnz    x0, park

    // Set up a stack (defined in linker.ld).
    ldr     x0, =__stack_top
    mov     sp, x0

    // Allow floating point / SIMD (Odin code may use these registers).
    mov     x0, #(3 << 20)
    msr     cpacr_el1, x0
    isb

    // Zero the .bss section.
    ldr     x0, =__bss_start
    ldr     x1, =__bss_end
1:  cmp     x0, x1
    b.hs    2f
    str     xzr, [x0], #8
    b       1b
2:
    // Install the exception table: on any crash, the CPU jumps into it.
    ldr     x0, =vectors
    msr     vbar_el1, x0
    isb

    bl      kmain           // jump into Odin

park:
    wfe
    b       park

// ---------------------------------------------------------------------------
// Exception vector table. 16 slots of 128 bytes; the CPU jumps into the slot
// that matches what happened. Must be 2 KB aligned.
//   slot 4 and 8 (synchronous: svc or crash) -> sync_entry
//   slot 5 and 9 (IRQ, from kernel or user)  -> irq_entry
//   every other slot puts its number in x0 and goes to exception_entry (crash)
//   slots 0-3:   from this level, using SP_EL0     (sync, irq, fiq, serror)
//   slots 4-7:   from this level, using SP_EL1     <- where our kernel runs
//   slots 8-11:  from a lower level (64-bit programs, later)
//   slots 12-15: from a lower level (32-bit programs)
// ---------------------------------------------------------------------------
.macro ventry n
    .balign 0x80
    mov     x0, #\n
    b       exception_entry
.endm

.section .text
.balign 0x800
.global vectors
vectors:
    ventry 0
    ventry 1
    ventry 2
    ventry 3
    .balign 0x80            // slot 4: synchronous, while the kernel is running (svc or crash)
    b       sync_entry
    .balign 0x80            // slot 5: an IRQ while the kernel is running
    b       irq_entry
    ventry 6
    ventry 7
    .balign 0x80            // slot 8: synchronous, from a user program (svc or crash)
    b       sync_entry
    .balign 0x80            // slot 9: an IRQ while a user program is running
    b       irq_entry
    ventry 10
    ventry 11
    ventry 12
    ventry 13
    ventry 14
    ventry 15

// Gather the registers that explain the exception and hand them to Odin:
//   exception_handler(slot, esr, far, elr)
exception_entry:
    mrs     x1, esr_el1     // why it happened
    mrs     x2, far_el1     // the address being accessed (for memory faults)
    mrs     x3, elr_el1     // the instruction that caused it
    bl      exception_handler
1:  wfe                     // the handler doesn't return, but just in case
    b       1b

// ---------------------------------------------------------------------------
// The trap frame: save_frame / restore_frame, used by irq_entry and sync_entry.
//
// An exception arrived in the middle of some kernel code (a task).
//
// The hardware saved only the PC (ELR_EL1) and the flags (SPSR_EL1). Every
// other register still holds the interrupted code's values, so we save them
// all on the stack, call Odin's irq_handler, put them all back, and `eret`.
// The interrupted code never notices it was paused.
//
// Stack frame (800 bytes, keeps sp 16-byte aligned):
//     0..247   x0..x30
//   248..263   ELR_EL1, SPSR_EL1
//   264..279   FPSR, FPCR
//   280..287   SP_EL0  (the user stack pointer, for tasks running at EL0)
//   288..799   q0..q31   (Odin uses SIMD registers for copies and floats)
// ---------------------------------------------------------------------------
.macro save_frame
    sub     sp, sp, #800
    stp     x0,  x1,  [sp, #0]
    stp     x2,  x3,  [sp, #16]
    stp     x4,  x5,  [sp, #32]
    stp     x6,  x7,  [sp, #48]
    stp     x8,  x9,  [sp, #64]
    stp     x10, x11, [sp, #80]
    stp     x12, x13, [sp, #96]
    stp     x14, x15, [sp, #112]
    stp     x16, x17, [sp, #128]
    stp     x18, x19, [sp, #144]
    stp     x20, x21, [sp, #160]
    stp     x22, x23, [sp, #176]
    stp     x24, x25, [sp, #192]
    stp     x26, x27, [sp, #208]
    stp     x28, x29, [sp, #224]
    str     x30,      [sp, #240]
    mrs     x0, elr_el1
    mrs     x1, spsr_el1
    stp     x0, x1,   [sp, #248]
    mrs     x0, fpsr
    mrs     x1, fpcr
    stp     x0, x1,   [sp, #264]
    mrs     x0, sp_el0      // a user program's stack pointer (unused by kernel tasks)
    str     x0,       [sp, #280]
    stp     q0,  q1,  [sp, #288]
    stp     q2,  q3,  [sp, #320]
    stp     q4,  q5,  [sp, #352]
    stp     q6,  q7,  [sp, #384]
    stp     q8,  q9,  [sp, #416]
    stp     q10, q11, [sp, #448]
    stp     q12, q13, [sp, #480]
    stp     q14, q15, [sp, #512]
    stp     q16, q17, [sp, #544]
    stp     q18, q19, [sp, #576]
    stp     q20, q21, [sp, #608]
    stp     q22, q23, [sp, #640]
    stp     q24, q25, [sp, #672]
    stp     q26, q27, [sp, #704]
    stp     q28, q29, [sp, #736]
    stp     q30, q31, [sp, #768]
.endm

.macro restore_frame
    ldp     q0,  q1,  [sp, #288]
    ldp     q2,  q3,  [sp, #320]
    ldp     q4,  q5,  [sp, #352]
    ldp     q6,  q7,  [sp, #384]
    ldp     q8,  q9,  [sp, #416]
    ldp     q10, q11, [sp, #448]
    ldp     q12, q13, [sp, #480]
    ldp     q14, q15, [sp, #512]
    ldp     q16, q17, [sp, #544]
    ldp     q18, q19, [sp, #576]
    ldp     q20, q21, [sp, #608]
    ldp     q22, q23, [sp, #640]
    ldp     q24, q25, [sp, #672]
    ldp     q26, q27, [sp, #704]
    ldp     q28, q29, [sp, #736]
    ldp     q30, q31, [sp, #768]
    ldp     x0, x1,   [sp, #264]
    msr     fpsr, x0
    msr     fpcr, x1
    ldr     x0,       [sp, #280]
    msr     sp_el0, x0
    ldp     x0, x1,   [sp, #248]
    msr     elr_el1, x0
    msr     spsr_el1, x1
    ldp     x0,  x1,  [sp, #0]
    ldp     x2,  x3,  [sp, #16]
    ldp     x4,  x5,  [sp, #32]
    ldp     x6,  x7,  [sp, #48]
    ldp     x8,  x9,  [sp, #64]
    ldp     x10, x11, [sp, #80]
    ldp     x12, x13, [sp, #96]
    ldp     x14, x15, [sp, #112]
    ldp     x16, x17, [sp, #128]
    ldp     x18, x19, [sp, #144]
    ldp     x20, x21, [sp, #160]
    ldp     x22, x23, [sp, #176]
    ldp     x24, x25, [sp, #192]
    ldp     x26, x27, [sp, #208]
    ldp     x28, x29, [sp, #224]
    ldr     x30,      [sp, #240]
    add     sp, sp, #800
.endm

// irq_entry: an interrupt (timer, keyboard). irq_handler returns the frame to
// restore: the same one (no switch), or another task's.
irq_entry:
    save_frame
    mov     x0, sp
    mov     x29, #0         // end debugger backtraces here
    bl      irq_handler     // kernel/trap_irq.odin
    mov     sp, x0          // <- the switch: from here on we restore THAT task
    restore_frame
    eret                    // jump back to ELR_EL1 with the flags from SPSR_EL1

// sync_entry: a synchronous exception, caused by the instruction that just ran.
// Either a system call (`svc`) or a crash; sync_handler tells them apart by
// reading ESR_EL1. A system call's arguments are the saved registers, and its
// result is written into the frame's x0, so restore_frame hands it back.
// Like irq_handler, it returns the frame to restore (sleep and exit switch tasks).
sync_entry:
    save_frame
    mov     x0, sp
    mov     x29, #0
    bl      sync_handler    // kernel/trap_syscall.odin
    mov     sp, x0
    restore_frame
    eret                    // continues after the `svc` (ELR already points there)

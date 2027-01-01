package arch

// =============================================================================
// The trap frame: every register of a paused task, exactly as irq_entry
// (boot/entry.S) pushes them on the task's stack, in the same order.
// =============================================================================
Trap_Frame :: struct {
	x:    [31]u64,    // x0..x30                          offset 0
	elr:  u64,        // where the task continues (PC)    offset 248
	spsr: u64,        // its flags: EL, IRQ mask          offset 256
	fpsr: u64,        //                                  offset 264
	fpcr: u64,        //                                  offset 272
	sp_el0: u64,      // user stack pointer (EL0 tasks)   offset 280
	q:    [32][2]u64, // q0..q31, 16 bytes each           offset 288
}
#assert(size_of(Trap_Frame) == 800) // must match `sub sp, sp, #800` in irq_entry

// Each field's offset must match where save_frame / restore_frame (boot/entry.S)
// store it. A size check alone wouldn't catch two same-sized fields swapped.
#assert(offset_of(Trap_Frame, x)      == 0)   // stp x0, x1, [sp, #0] ... str x30, [sp, #240]
#assert(offset_of(Trap_Frame, elr)    == 248) // stp x0, x1, [sp, #248]  (elr_el1, spsr_el1)
#assert(offset_of(Trap_Frame, spsr)   == 256)
#assert(offset_of(Trap_Frame, fpsr)   == 264) // stp x0, x1, [sp, #264]  (fpsr, fpcr)
#assert(offset_of(Trap_Frame, fpcr)   == 272)
#assert(offset_of(Trap_Frame, sp_el0) == 280) // str x0, [sp, #280]      (sp_el0)
#assert(offset_of(Trap_Frame, q)      == 288) // stp q0, q1, [sp, #288] ... [sp, #768]


// SPSR values for a frame that has never run: which level `eret` drops into.
// DAIF bits all 0 = interrupts unmasked once it runs.
SPSR_EL1H :: 0x5
SPSR_EL0T :: 0x0 // EL0, on SP_EL0, D/A/I/F all unmasked: a user program with interrupts on // EL1, using its own stack pointer (SP_EL1): a kernel task

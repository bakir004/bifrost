package arch

// =============================================================================
// The trap frame: every register of a paused task, exactly as irq_entry
// (boot/entry.S) pushes them on the task's stack, in the same order.
// =============================================================================
Trap_Frame :: struct {
	x:    [31]u64,    // x0..x30                          offset 0
	elr:  u64,        // where the task continues (PC)   offset 248
	spsr: u64,        // its flags: EL, IRQ mask          offset 256
	fpsr: u64,        //                                  offset 264
	fpcr: u64,        //                                  offset 272
	sp_el0: u64,      // user stack pointer (EL0 tasks)   offset 280
	q:    [32][2]u64, // q0..q31, 16 bytes each           offset 288
}
#assert(size_of(Trap_Frame) == 800) // must match `sub sp, sp, #800` in irq_entry

// SPSR values: which level `eret` drops into, with IRQs unmasked.
SPSR_EL1H :: 0x5 // EL1, using its own stack pointer (SP_EL1): a kernel task
SPSR_EL0T :: 0x0 // EL0, using SP_EL0: a user program

// Fill in the frame a brand-new task starts from: when irq_entry "restores"
// it, the task begins at `entry`, and if `entry` returns it goes to `on_return`.
init_trap_frame :: proc "contextless" (frame: ^Trap_Frame, entry, on_return: rawptr) {
	frame^ = {}                              // all registers 0...
	frame.elr   = u64(uintptr(entry))        // ...PC = start of entry
	frame.spsr  = SPSR_EL1H
	frame.x[30] = u64(uintptr(on_return))    // x30 = the return address
}

// The frame a user program starts from: `eret` drops to EL0 at `entry`, with
// `user_sp` as its stack pointer. (Its trap frames still go on its kernel
// stack, where it can't reach them.)
init_user_frame :: proc "contextless" (frame: ^Trap_Frame, entry: uintptr, user_sp: uintptr) {
	frame^ = {}
	frame.elr    = u64(entry)
	frame.spsr   = SPSR_EL0T
	frame.sp_el0 = u64(user_sp)
}

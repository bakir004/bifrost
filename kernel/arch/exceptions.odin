package arch

// Decoding what the CPU reports when it takes an exception. The handler that
// decides what to DO about it is in the core (kernel/trap_exceptions.odin).

// Which kind of vector slot it came through (slot % 4).
EXCEPTION_KINDS := [4]string{"synchronous", "IRQ", "FIQ", "SError"}

// The top 6 bits of ESR: the exception class.
exception_class :: proc "contextless" (esr: u64) -> u64 { return esr >> 26 }

EC_SVC :: 0x15 // exception class of `svc`: a system call
EC_BRK :: 0x3c // exception class of `brk`: a breakpoint (also how compilers trap)

is_abort :: proc "contextless" (ec: u64) -> bool {
	return ec == 0x24 || ec == 0x25 || ec == 0x20 || ec == 0x21 // data/instruction abort
}

exception_class_name :: proc "contextless" (ec: u64) -> string {
	switch ec {
	case 0x00:        return "unknown instruction"
	case 0x07:        return "floating point not enabled"
	case 0x15:        return "system call (svc)"
	case 0x18:        return "system register access"
	case 0x20, 0x21:  return "instruction abort (bad code address)"
	case 0x22:        return "PC not aligned"
	case 0x24, 0x25:  return "data abort (bad memory access)"
	case 0x26:        return "stack pointer not aligned"
	case 0x3c:        return "breakpoint (brk)"
	}
	return "other (look up ESR in the ARM manual)"
}

// The low 6 bits of ESR for aborts: the exact kind of memory fault.
fault_status_name :: proc "contextless" (fsc: u64) -> string {
	switch fsc {
	case 0x04 ..= 0x07: return "translation fault: address not mapped in the page tables"
	case 0x09 ..= 0x0b: return "access flag fault: page table entry missing the AF bit"
	case 0x0d ..= 0x0f: return "permission fault: mapped, but this access isn't allowed"
	case 0x10:          return "external abort: nothing at that physical address"
	case 0x21:          return "alignment fault: unaligned access to device memory"
	}
	return "other (look up the fault status code in the ARM manual)"
}

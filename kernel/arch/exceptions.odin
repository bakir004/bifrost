package arch

// Decoding what the CPU reports when it takes an exception. What to DO about
// it is decided in the core (kernel/traps.odin).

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
	case 0x20:        return "instruction abort from a user program (bad code address)"
	case 0x21:        return "instruction abort from the kernel (bad code address)"
	case 0x22:        return "PC not aligned"
	case 0x24:        return "data abort from a user program (bad memory access)"
	case 0x25:        return "data abort from the kernel (bad memory access)"
	case 0x26:        return "stack pointer not aligned"
	case 0x3c:        return "breakpoint (brk)"
	}
	return "other (look up ESR in the ARM manual)"
}

// For aborts, the low 6 bits of ESR: the exact kind of memory fault.
fault_status :: proc "contextless" (esr: u64) -> u64 { return esr & 0x3f }

fault_status_name :: proc "contextless" (fsc: u64) -> string {
	switch fsc {
	case 0x04 ..= 0x07: return "translation fault: no entry for this address in the page tables"
	case 0x09 ..= 0x0b: return "access flag fault: page table entry missing the AF bit"
	case 0x0d ..= 0x0f: return "permission fault: mapped, but this access isn't allowed"
	case 0x10:          return "external abort: nothing at that physical address"
	case 0x21:          return "alignment fault: unaligned access to device memory"
	}
	return "other (look up the fault status code in the ARM manual)"
}

// For translation, access flag and permission faults: the page-table level
// (0..3) at which the lookup stopped. The low 2 bits of the status code.
fault_has_level :: proc "contextless" (fsc: u64) -> bool { return fsc >= 0x04 && fsc <= 0x0f }
fault_level     :: proc "contextless" (fsc: u64) -> u64  { return fsc & 3 }

// For data aborts: bit 6 of ESR (WnR) is 1 if the access was a write.
is_write :: proc "contextless" (esr: u64) -> bool { return esr & (1 << 6) != 0 }

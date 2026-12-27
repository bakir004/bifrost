package kernel

import "kernel:arch"

// Called from exception_entry (boot/entry.S) whenever the CPU takes an
// exception other than an IRQ. For now every one is fatal: print what
// happened and stop. (arch/exceptions.odin decodes the registers.)
@(export, link_name = "exception_handler")
exception_handler :: proc "c" (slot: u64, esr: u64, far: u64, elr: u64) -> ! {
	ec := arch.exception_class(esr)

	print("\n#love[CRASH:] ")
	print(arch.EXCEPTION_KINDS[slot % 4])
	print(", ")
	print(arch.exception_class_name(ec))
	print("\n")

	print("  ESR ", uintptr(esr), "  (why)\n")
	print("  FAR ", uintptr(far), "  (address being accessed)\n")
	print("  ELR ", uintptr(elr), "  (instruction that did it)\n")

	if arch.is_abort(ec) {
		print("  fault: ", arch.fault_status_name(esr & 0x3f), "\n")
	}

	for {} // stop here
}

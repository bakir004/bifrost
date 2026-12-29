package kernel

import "kernel:arch"

// Called from exception_entry (boot/entry.S) whenever the CPU takes an
// exception other than an IRQ. For now every one is fatal: print what
// happened and stop. (arch/exceptions.odin decodes the registers.)
@(export, link_name = "exception_handler")
exception_handler :: proc "c" (slot: u64, esr: u64, far: u64, elr: u64, sp: uintptr) -> ! {
	ec := arch.exception_class(esr)

	print("\n#love[CRASH:] ")
	print(arch.EXCEPTION_KINDS[slot % 4])
	print(", ")
	print(arch.exception_class_name(ec))
	print("\n")

	print("  ESR ", uintptr(esr), "  (why)\n")
	print("  FAR ", uintptr(far), "  (address being accessed)\n")
	print("  ELR ", uintptr(elr), "  (instruction that did it)\n")

	print("  SP  ", sp, "  (stack pointer)\n")
	if arch.is_abort(ec) {
		print("  fault: ", arch.fault_status_name(esr & 0x3f), "\n")
	}
	if n, hit := arch.guard_of(uintptr(far)); arch.is_abort(ec) && hit {
		if n == CONSOLE_TASK {
			print("  #love[stack overflow:] the boot stack (console, task 0) grew past its 64 KB into the hole below it\n")
		} else {
			name := tasks[n].name if n < len(tasks) else "?"
			print("  #love[stack overflow:] task ", n, "'s kernel stack (", name,
			      ") grew past its 16 KB into the hole below it\n")
		}
	}

	for {} // stop here
}

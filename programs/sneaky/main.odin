package sneaky

import "programs:std"

// Tries to mask interrupts, so the timer could never take the CPU back.
// At EL0 that instruction is privileged: the CPU traps to the kernel instead.
@(export, link_name = "program_main")
main :: proc "c" () {
	std.printf("sneaky: trying to mask interrupts...\n")
	std.try_mask_irqs()
	std.printf("sneaky: interrupts masked: PROTECTION IS BROKEN\n")
	for {} // would hog the CPU forever
}

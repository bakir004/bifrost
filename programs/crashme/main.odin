package crashme

import "base:intrinsics"
import "programs:std"

// Reads kernel memory directly. At EL0 the MMU refuses: a permission fault.
// The kernel should end THIS program and keep everything else running.
@(export, link_name = "program_main")
main :: proc "c" () {
	addr := uintptr(0x4008_0000) // the kernel's first instruction
	std.printf("crashme: reading kernel memory at {}...\n", addr)
	v := intrinsics.volatile_load((^u32)(addr))
	std.printf("crashme: read {x}: PROTECTION IS BROKEN\n", v)
}

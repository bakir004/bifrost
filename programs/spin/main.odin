package spin

import "base:intrinsics"
import "programs:std"

// Never gives up the CPU on its own: no sleep, no exit. It can't mask
// interrupts at EL0, so the timer still takes the CPU away every time slice,
// and the rest of the system keeps running. End it with Ctrl+C.
@(export, link_name = "program_main")
main :: proc "c" () {
	std.printf("spin: busy forever (end me with Ctrl+C)\n")
	n: u64 = 0
	for {
		intrinsics.volatile_store(&n, n + 1) // real work the compiler can't remove
	}
}

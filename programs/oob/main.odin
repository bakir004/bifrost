package oob

import "programs:std"

// Reads one element past the end of a slice. Odin checks every index, so the
// read never happens: the check fails, std's assertion_failure sends Odin's
// message to the kernel (SYS_PANIC), and the kernel prints it and ends us.
@(export, link_name = "program_main")
main :: proc "c" () {
	context = std.default_context()
	nums := make([]u64, 10)
	i := len(nums) // one too far: valid indexes are 0..<10
	std.printf("oob: reading nums[10] of a 10-element slice...\n")
	std.printf("{}\n", nums[i])
	std.printf("oob: this line is never reached\n")
}

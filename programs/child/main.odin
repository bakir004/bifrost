package child

import "programs:std"

// Started by `family` with spawn. Reads a line (a child of the foreground
// program may use the keyboard too), then exits with code 7 for its
// parent's wait to collect.
@(export, link_name = "program_main")
main :: proc "c" () {
	buf: [64]u8
	std.printf("  child: what's your favourite color? ")
	color := std.read_line(buf[:])
	std.printf("  child: {} is a good one. Exiting with code 7.\n", color)
	std.exit(7)
}

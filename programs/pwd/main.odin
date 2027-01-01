package pwd

import "programs:std"

// Prints the current folder. We start in the folder of whoever started us
// (the shell), so it's the shell's folder too.

@(export, link_name = "program_main")
main :: proc "c" () {
	buf: [256]u8
	std.write(std.getcwd(buf[:]))
	std.write("\n")
}

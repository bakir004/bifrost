package hello

import "programs:std"

// The first program built by the toolchain instead of by hand. It runs at
// EL0: everything it does goes through system calls.
@(export, link_name = "program_main")
main :: proc "c" () {
	std.write("hello from an ELF program\n")
	// returning from main = exit(0) (see start.S)
}

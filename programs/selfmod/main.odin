package selfmod

import "programs:std"

// Tries to overwrite its own code. Its code pages are read + execute only
// (the ELF loader maps each segment with the segment's own permissions), so
// the CPU refuses the write and the kernel ends the program.
@(export, link_name = "program_main")
main :: proc "c" () {
	code := (^u32)(rawptr(main)) // the first instruction of this very function
	std.printf("selfmod: my code is at {}, overwriting it...\n", uintptr(code))
	code^ = 0xd503201f // a `nop`: with writable code this would succeed
	std.printf("selfmod: it worked?! code is writable\n")
}

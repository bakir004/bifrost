package shutdown

import "programs:std"

// Turns the machine off. Files are safe: the kernel writes every change to
// the disk at once (its block cache is write-through), so there's nothing
// to flush first.

@(export, link_name = "program_main")
main :: proc "c" () {
	std.write("Shutting down.\n")
	std.sleep(300) // long enough for the terminal to show the line
	std.poweroff()
}

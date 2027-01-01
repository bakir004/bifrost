package clear

import "programs:std"

// Empties our terminal and puts the cursor at the top left. The grid is
// shared with the terminal, so clearing it is just writing it.

@(export, link_name = "program_main")
main :: proc "c" () {
	if h := std.stdio(); h != nil { std.term_clear(h) }
}

package peek

import "base:intrinsics"
import "programs:std"

// Reads its OWN address space, but a part that has no page behind it: the gap
// between the program and its stack. Nothing is mapped there, so it's a
// translation fault ("no such memory"), not a permission fault. That's how
// other programs' memory looks to it too: it simply isn't there.
@(export, link_name = "program_main")
main :: proc "c" () {
	addr := uintptr(0x1_0008_0000) // USER_BASE + 512 KB: inside the gap
	std.printf("peek: reading {} (unmapped in my space)...\n", addr)
	v := intrinsics.volatile_load((^u32)(addr))
	std.printf("peek: read {x}: THERE SHOULD BE NOTHING HERE\n", v)
}

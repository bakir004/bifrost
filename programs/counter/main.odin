package counter

import "programs:std"

// A GLOBAL variable. Before paging, two copies of this program would have
// shared it (one copy of the program's memory for everyone). Now every copy
// has its own pages, so each counts 1 to 5 on its own, even though `count`
// is at the same address in all of them.
count: u64 = 0

@(export, link_name = "program_main")
main :: proc "c" () {
	for _ in 0 ..< 5 {
		count += 1
		std.printf("counter: count = {}   (at {})\n", count, rawptr(&count))
		std.sleep(500)
	}
}

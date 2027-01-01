package counter

import "lib:numfmt"
import "programs:std"

// Two copies of this run at once. Both are linked at the same addresses, so
// `counter` is at the same address in each, but every copy has its own pages:
// what one changes, the other never sees.

counter: u64 = 1000 // in .data: its starting value comes from the ELF file
steps:   u64        // in .bss: not in the file, the loader's zeroed page

@(export, link_name = "program_main")
main :: proc "c" (arg: u64) { // arg: the kernel's argument (x0 at start)
	id := arg
	if n, ok := number(std.args()); ok { id = n } // "counter 2": the number typed after it
	if id == 0 { id = 1 }
	for _ in 0 ..< 4 {
		counter += id   // copy 1 adds 1, copy 2 adds 2
		steps += 1
		buf: [128]u8
		std.write(numfmt.format(buf[:], "counter {}: counter = {} (at {x}), steps = {}\n",
			id, counter, uintptr(&counter), steps))
		std.sleep(200 * id) // copy 1 every 200 ms, copy 2 every 400 ms
	}
}

number :: proc "contextless" (s: string) -> (n: u64, ok: bool) {
	w, _ := std.next_word(s)
	if w == "" { return 0, false }
	for c in transmute([]u8)w {
		if c < '0' || c > '9' { return 0, false }
		n = n * 10 + u64(c - '0')
	}
	return n, true
}

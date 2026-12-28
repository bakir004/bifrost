package ask

import "programs:std"

// Reads what you type: the read system call. While it waits for a line it
// uses no CPU at all (its task is Blocked), and your typing goes to it
// instead of to the shell. Ctrl+C ends it.
@(export, link_name = "program_main")
main :: proc "c" () {
	buf: [128]u8

	std.printf("What's your name? ")
	name := std.read_line(buf[:])
	std.printf("Hello, {}!\n", name)

	// name points into buf, so keep a copy before reading into buf again.
	saved: [128]u8
	n := copy(saved[:], name)
	name = string(saved[:n])

	std.printf("Type numbers to add up, or an empty line to stop.\n")
	sum := 0
	for {
		std.printf("> ")
		line := std.read_line(buf[:])
		if line == "" { break }
		x, ok := parse_int(line)
		if !ok { std.printf("  not a number: {}\n", line); continue }
		sum += x
		std.printf("  total so far: {}\n", sum)
	}
	std.printf("Bye, {}. The total was {}.\n", name, sum)
}

parse_int :: proc "contextless" (s: string) -> (n: int, ok: bool) {
	if len(s) == 0 || len(s) > 18 { return 0, false }
	for c in transmute([]u8)s {
		if c < '0' || c > '9' { return 0, false }
		n = n * 10 + int(c - '0')
	}
	return n, true
}

package child

import "lib:numfmt"
import "programs:std"

// Started by `family`: sleeps `n` × 100 ms, then exits with code n × 10.
@(export, link_name = "program_main")
main :: proc "c" (n: u64) {
	buf: [96]u8
	std.sleep(n * 100)
	std.write(numfmt.format(buf[:], "  child {}: done after {} ms, exiting with {}\n", n, n * 100, n * 10))
	std.exit(n * 10)
}

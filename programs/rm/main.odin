package rm

import "lib:fs"
import "lib:numfmt"
import "programs:std"

// rm PATH...: remove files, and folders that are empty.

text: [128]u8

@(export, link_name = "program_main")
main :: proc "c" () {
	rest := std.args()
	if rest == "" { std.write("usage: rm PATH...\n"); std.exit(1) }
	code: u64
	for {
		path: string
		path, rest = std.next_word(rest)
		if path == "" { break }
		if err := std.remove(path); err != nil {
			std.write(numfmt.format(text[:], "rm: {}: {}\n", path, fs.error_text(err)))
			code = 1
		}
	}
	std.exit(code)
}

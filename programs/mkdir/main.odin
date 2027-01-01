package mkdir

import "lib:fs"
import "lib:numfmt"
import "programs:std"

// mkdir PATH...: a new, empty folder for each (its parent must exist).

text: [128]u8

@(export, link_name = "program_main")
main :: proc "c" () {
	rest := std.args()
	if rest == "" { std.write("usage: mkdir PATH...\n"); std.exit(1) }
	code: u64
	for {
		path: string
		path, rest = std.next_word(rest)
		if path == "" { break }
		if err := std.mkdir(path); err != nil {
			std.write(numfmt.format(text[:], "mkdir: {}: {}\n", path, fs.error_text(err)))
			code = 1
		}
	}
	std.exit(code)
}

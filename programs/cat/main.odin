package cat

import "lib:fs"
import "lib:numfmt"
import "programs:std"

// Prints files: open, then read 4 KB at a time until read says 0 (the end).
// cat never asks how big the file is.

buf:  [4096]u8 // a global: 4 KB is a lot of a program's stack
text: [128]u8

@(export, link_name = "program_main")
main :: proc "c" () {
	rest := std.args()
	if rest == "" {
		std.write("usage: cat FILE...\n")
		std.exit(1)
	}
	code: u64
	for {
		path: string
		path, rest = std.next_word(rest)
		if path == "" { break }
		if !cat(path) { code = 1 }
	}
	std.exit(code)
}

cat :: proc "contextless" (path: string) -> bool {
	fd, err := std.open(path)
	if err != nil { return fail(path, err) }
	defer std.close(fd)
	for {
		n, rerr := std.read(fd, buf[:])
		if rerr != nil { return fail(path, rerr) }
		if n == 0 { return true }
		std.write(string(buf[:n]))
	}
}

fail :: proc "contextless" (path: string, err: fs.Error) -> bool {
	std.write(numfmt.format(text[:], "cat: {}: {}\n", path, fs.error_text(err)))
	return false
}

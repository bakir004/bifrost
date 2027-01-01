package write

import "lib:fs"
import "lib:numfmt"
import "programs:std"

// write FILE TEXT: makes FILE hold TEXT and a newline. It creates the file
// if it's missing and empties it first if it isn't (OPEN_TRUNCATE).

text: [128]u8

@(export, link_name = "program_main")
main :: proc "c" () {
	path, rest := std.next_word(std.args())
	for len(rest) > 0 && rest[0] == ' ' { rest = rest[1:] } // TEXT keeps its own spaces
	if path == "" {
		std.write("usage: write FILE TEXT\n")
		std.exit(1)
	}
	fd, err := std.open(path, fs.OPEN_WRITE | fs.OPEN_CREATE | fs.OPEN_TRUNCATE)
	if err != nil { fail(path, err) }
	defer std.close(fd)
	if _, werr := std.fwrite(fd, transmute([]u8)rest); werr != nil { fail(path, werr) }
	nl := "\n"
	if _, werr := std.fwrite(fd, transmute([]u8)nl); werr != nil { fail(path, werr) }
}

fail :: proc "contextless" (path: string, err: fs.Error) -> ! {
	std.write(numfmt.format(text[:], "write: {}: {}\n", path, fs.error_text(err)))
	std.exit(1)
}

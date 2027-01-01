package ls

import "lib:fs"
import "lib:numfmt"
import "programs:std"

// Lists a folder: folders first as name/, then files with their sizes.
// Entries come from readdir, one per call, as fs.Dir_Info: a name, a type
// and a size. ls never sees inodes or blocks.

text: [128]u8

@(export, link_name = "program_main")
main :: proc "c" () {
	path, _ := std.next_word(std.args())
	if path == "" { path = "." }
	fd, err := std.open(path)
	if err != nil { fail(path, err) }
	defer std.close(fd)

	// Two passes over the folder would need a rewind; instead print folders
	// and files in the order they come, folders in blue.
	info: fs.Dir_Info
	count := 0
	for {
		more, rerr := std.readdir(fd, &info)
		if rerr == .Not_A_Folder { // a file: show just it
			std.write(numfmt.format(text[:], "{}\n", path))
			return
		}
		if rerr != nil { fail(path, rerr) }
		if !more { break }
		name := std.entry_name(&info)
		if name == "." || name == ".." { continue }
		count += 1
		if info.type == .Dir {
			std.set_color(0xc4, 0xa7, 0xe7) // Rosé Pine "iris", like the path in the prompt
			std.write(numfmt.format(text[:], "  {}/\n", name))
			std.set_color(0xe0, 0xde, 0xf4)
		} else {
			std.write(numfmt.format(text[:], "  {}", name))
			for i := len(name); i < 28; i += 1 { std.write(" ") }
			std.write(numfmt.format(text[:], "{} bytes\n", info.size))
		}
	}
	if count == 0 { std.write("  (empty)\n") }
}

fail :: proc "contextless" (path: string, err: fs.Error) -> ! {
	std.write(numfmt.format(text[:], "ls: {}: {}\n", path, fs.error_text(err)))
	std.exit(1)
}

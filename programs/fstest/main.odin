package fstest

import "lib:fs"
import "programs:std"

// Tests the file layer with a file big enough to use all three kinds of
// pointer: 5 MB = 1280 blocks, so direct[0..9] (40 KB), then everything the
// single pointer block reaches (4 MB), then the double's first pointer blocks.
// Writes a pattern, reads it all back and compares, then removes the file:
// `fs` before and after shows its blocks (and pointer blocks) coming back.

SIZE  :: 5 * 1024 * 1024
CHUNK :: 16 * 1024
PATH  :: "fstest.bin"

buf: [CHUNK]u8 // a global: 16 KB is the whole user stack

// The byte at offset o: different in every block and inside each block, so a
// block written to the wrong place, or read from the wrong place, shows up.
pattern :: proc "contextless" (o: int) -> u8 { return u8(o / fs.BLOCK_SIZE) ~ u8(o % 251) }

@(export, link_name = "program_main")
main :: proc "c" () {
	std.debug("fs")
	fd, err := std.open(PATH, fs.OPEN_WRITE | fs.OPEN_CREATE | fs.OPEN_TRUNCATE)
	if err != nil { std.printf("fstest: open: {}\n", fs.error_text(err)); std.exit(1) }
	t0 := std.time_us()
	for off := 0; off < SIZE; off += CHUNK {
		for i in 0 ..< CHUNK { buf[i] = pattern(off + i) }
		if _, werr := std.write_file(fd, buf[:]); werr != nil {
			std.printf("fstest: write at {}: {}\n", off, fs.error_text(werr)); std.exit(1)
		}
	}
	std.close(fd)
	t1 := std.time_us()
	std.printf("fstest: wrote {} MB in {} ms\n", SIZE >> 20, (t1 - t0) / 1000)
	std.debug("fs")

	fd, err = std.open(PATH)
	if err != nil { std.printf("fstest: reopen: {}\n", fs.error_text(err)); std.exit(1) }
	total, bad := 0, 0
	for {
		got, rerr := std.read_file(fd, buf[:])
		if rerr != nil { std.printf("fstest: read: {}\n", fs.error_text(rerr)); std.exit(1) }
		if got == 0 { break }
		for i in 0 ..< got {
			if buf[i] != pattern(total + i) {
				if bad < 3 { std.printf("fstest: byte {} is {}, should be {}\n", total + i, buf[i], pattern(total + i)) }
				bad += 1
			}
		}
		total += got
	}
	std.close(fd)
	std.printf("fstest: read back {} bytes in {} ms, {} wrong\n", total, (std.time_us() - t1) / 1000, bad)

	if rerr := std.remove(PATH); rerr != nil { std.printf("fstest: rm: {}\n", fs.error_text(rerr)); std.exit(1) }
	std.debug("fs")
	std.exit(0 if bad == 0 && total == SIZE else 1)
}

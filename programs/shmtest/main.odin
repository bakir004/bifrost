package shmtest

import "lib:numfmt"
import "programs:std"

// 16.3a's check: region records and counting, with one task.
// A (3 pages) and B (1 page) are created; A is closed (freed: nobody else maps
// it), closing it again is refused, then touching A faults, which ends the
// task; B is still open then, so ending must free it.
@(export, link_name = "program_main")
main :: proc "c" () {
	buf: [96]u8
	a := ([^]u8)(std.shm_create(10000))
	b := ([^]u8)(std.shm_create(100))
	std.write(numfmt.format(buf[:], "shmtest: A at {x}, B at {x}\n", u64(uintptr(a)), u64(uintptr(b))))
	a[0] = 1
	a[9999] = 2
	b[0] = 3
	std.write(numfmt.format(buf[:], "shmtest: close A -> {}\n", u64(1 if std.shm_close(a) else 0)))
	std.write(numfmt.format(buf[:], "shmtest: close A again -> {}\n", u64(1 if std.shm_close(a) else 0)))
	std.write("shmtest: touching A after closing it (should fault)\n")
	a[0] = 4
	std.write("shmtest: still alive?!\n")
}

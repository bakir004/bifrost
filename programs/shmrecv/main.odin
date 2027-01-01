package shmrecv

import "lib:numfmt"
import "programs:std"

// 16.3b's check, the accepting side: accept twice from anyone. The first
// offer is already waiting; the second isn't yet, so shm_accept blocks until
// shmsend offers it. Each region lands at this task's own next free spot.
@(export, link_name = "program_main")
main :: proc "c" () {
	buf: [96]u8
	for _ in 0 ..< 2 {
		p := ([^]u8)(std.shm_accept())
		if p == nil {
			std.write("shmrecv: accept refused\n")
			return
		}
		std.write(numfmt.format(buf[:], "shmrecv: accepted a region at {x}: ", u64(uintptr(p))))
		std.write(get(p))
		std.write("\n")
		if p[1] == '1' { put(p[4096:], "reply from shmrecv, written at its own address") }
	}
}

put :: proc "contextless" (p: [^]u8, s: string) {
	for i in 0 ..< len(s) { p[i] = s[i] }
	p[len(s)] = 0
}

get :: proc "contextless" (p: [^]u8) -> string {
	n := 0
	for n < 4096 && p[n] != 0 { n += 1 } // bounded: LLVM would turn an unbounded loop into strlen, which we don't have
	return string(p[:n])
}

package shmsend

import "lib:numfmt"
import "programs:std"

// 16.3b's check, the offering side. Two regions: R2 is offered before the
// receiver has run (it waits in the receiver's offer list); R1 is offered
// 300 ms later, while the receiver is blocked in shm_accept (it gets it at
// once). After the receiver ends, R1 must hold the reply it wrote.
@(export, link_name = "program_main")
main :: proc "c" () {
	buf: [96]u8
	r1 := ([^]u8)(std.shm_create(8192))
	r2 := ([^]u8)(std.shm_create(100))
	put(r1, "R1: hello from shmsend")
	put(r2, "R2: offered before shmrecv ran")
	pid := std.spawn("shmrecv")
	std.write(numfmt.format(buf[:], "shmsend: R1 at {x}, R2 at {x}; shmrecv is pid {}\n", u64(uintptr(r1)), u64(uintptr(r2)), pid))
	std.write(numfmt.format(buf[:], "shmsend: offer R2 -> {}\n", u64(1 if std.shm_offer(r2, pid) else 0)))
	std.sleep(300)
	std.write(numfmt.format(buf[:], "shmsend: offer R1 -> {}\n", u64(1 if std.shm_offer(r1, pid) else 0)))
	code := std.wait(pid)
	std.write(numfmt.format(buf[:], "shmsend: shmrecv ended ({}); R1 at 4096 now says: ", code))
	std.write(get(r1[4096:]))
	std.write("\n")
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

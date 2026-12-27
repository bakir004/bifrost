package std

import "base:runtime"

// =============================================================================
// The Odin context for a program, set up the way this OS wants it:
//   - make / new / append / free use the program's heap (heap.odin)
//   - when a runtime check fails (an index out of bounds, assert, panic),
//     the error message goes to the kernel, which prints it and ends the
//     program. Without this, a freestanding Odin program just traps with no
//     message at all.
//
// Use it as the first line of a program's main:
//     context = std.default_context()
// =============================================================================

default_context :: proc "contextless" () -> runtime.Context {
	c := runtime.default_context()
	c.allocator = heap_allocator()
	c.assertion_failure_proc = assertion_failure
	return c
}

// Odin calls this with e.g. prefix "Bounds check failed",
// message "10 is out of range 0..<10", and where in the source it happened.
// Builds one line of text and hands it to the kernel (SYS_PANIC).
assertion_failure :: proc(prefix, message: string, loc: runtime.Source_Code_Location) -> ! {
	buf: [512]u8
	n := 0
	add :: proc "contextless" (buf: []u8, n: ^int, s: string) {
		for i in 0 ..< len(s) {
			if n^ >= len(buf) { return }
			buf[n^] = s[i]
			n^ += 1
		}
	}
	add_int :: proc "contextless" (buf: []u8, n: ^int, v: i32) {
		digits: [12]u8
		i := len(digits)
		x := u32(v) if v >= 0 else u32(-v)
		for {
			i -= 1
			digits[i] = '0' + u8(x % 10)
			x /= 10
			if x == 0 { break }
		}
		if v < 0 { add(buf, n, "-") }
		add(buf, n, string(digits[i:]))
	}

	add(buf[:], &n, prefix)
	if len(message) > 0 { add(buf[:], &n, ": "); add(buf[:], &n, message) }
	add(buf[:], &n, "\n  at ")
	add(buf[:], &n, loc.file_path)
	add(buf[:], &n, "(")
	add_int(buf[:], &n, loc.line)
	add(buf[:], &n, ":")
	add_int(buf[:], &n, loc.column)
	add(buf[:], &n, ")")
	if len(loc.procedure) > 0 { add(buf[:], &n, " in "); add(buf[:], &n, loc.procedure) }

	syscall(SYS_PANIC, u64(uintptr(&buf[0])), u64(n), 0)
	for {} // not reached: the kernel never comes back to a panicked program
}

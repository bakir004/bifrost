package std

// =============================================================================
// std: what every program links with to talk to the kernel. Its standard
// library, the role libc plays for C programs.
//
// Programs are built and linked SEPARATELY from the kernel (see the Makefile),
// so nothing here can call kernel code or touch kernel memory. The only way
// in is `svc`, through syscall() in start.S. Numbers must match
// kernel/trap_syscall.odin.
// =============================================================================

SYS_WRITE :: 1
SYS_SLEEP :: 2
SYS_EXIT  :: 3
SYS_SBRK  :: 4
SYS_PANIC :: 5
SYS_READ  :: 6
SYS_SPAWN :: 7
SYS_WAIT  :: 8

STDIN  :: 0
STDOUT :: 1
ERROR  :: ~u64(0) // what a refused call returns (-1)

foreign {
	syscall :: proc "c" (n, a, b, c: u64) -> u64 --- // start.S: x8 = n, x0..x2 = a, b, c; svc #0
	try_mask_irqs :: proc "c" () ---                  // start.S: a privileged instruction (for testing)
}

// The write system call: `s` exactly as it is, no formatting.
// (std.print formats values and sends them through this.)
// Returns the number of bytes written, or ERROR.
write :: proc "contextless" (s: string) -> u64 {
	return syscall(SYS_WRITE, STDOUT, u64(uintptr(raw_data(s))), u64(len(s)))
}

// The read system call: wait until the user types a line and presses Enter,
// and store it in `buf`, the '\n' included. Returns the number of bytes
// stored, or -1 if the kernel refused (another program is reading, or `buf`
// isn't memory this program may write).
read :: proc "contextless" (buf: []u8) -> int {
	r := syscall(SYS_READ, STDIN, u64(uintptr(raw_data(buf))), u64(len(buf)))
	return -1 if r == ERROR else int(r)
}

// One typed line without its '\n', as a string that points into `buf`.
read_line :: proc "contextless" (buf: []u8) -> string {
	n := read(buf)
	if n <= 0 { return "" }
	if buf[n - 1] == '\n' { n -= 1 }
	return string(buf[:n])
}

// Start the program called `name` (as `run` would) as this program's child.
// Returns its task id, for wait, or -1 if there's no such program or no room.
spawn :: proc "contextless" (name: string) -> int {
	r := syscall(SYS_SPAWN, u64(uintptr(raw_data(name))), u64(len(name)), 0)
	return -1 if r == ERROR else int(r)
}

// Wait until child `id` has ended and return its exit code (255 if it
// crashed, panicked or was killed). ok = false if `id` isn't a child of ours
// or was already waited for.
wait :: proc "contextless" (id: int) -> (code: u64, ok: bool) {
	r := syscall(SYS_WAIT, u64(id), 0, 0)
	return r, r != ERROR
}

sleep :: proc "contextless" (ms: u64) { syscall(SYS_SLEEP, ms, 0, 0) }

exit :: proc "contextless" (code: u64) -> ! {
	syscall(SYS_EXIT, code, 0, 0)
	for {} // not reached: the kernel never switches back to an exited task
}

// Grow the heap by `n` bytes. Returns the start of the new bytes (zeroed), or
// nil if the kernel refused (out of memory, or it would run into the stack).
// sbrk(0) returns the current end of the heap.
sbrk :: proc "contextless" (n: uint) -> rawptr {
	r := syscall(SYS_SBRK, u64(n), 0, 0)
	return nil if r == ERROR else rawptr(uintptr(r))
}

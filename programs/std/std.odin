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
SYS_KILL  :: 9
SYS_TIME  :: 10
SYS_POWEROFF :: 11
SYS_DEBUG :: 12

STDIN  :: 0
STDOUT :: 1
STDOUT_STYLED :: 3 // write here and the kernel draws color markup: "#gold[hi]"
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

// Like write, but color markup is drawn: "#gold[gold text] plain". For text
// the program wrote itself; never pass it what a user typed (they could
// change the colors of everything after it).
write_styled :: proc "contextless" (s: string) -> u64 {
	return syscall(SYS_WRITE, STDOUT_STYLED, u64(uintptr(raw_data(s))), u64(len(s)))
}

// Start the program called `name` as this program's child. Returns its task
// id, for wait, or -1 if there's no such program or no room.
// detached: no parent: nobody can wait for it (or must), and it isn't part of
// the foreground job, so it can't read the keyboard (the shell's `&`).
// heap_limit: the most heap (sbrk) the program may use, in bytes, rounded up to
// whole pages; 0 = the kernel's default, 4 MB.
spawn :: proc "contextless" (name: string, detached := false, heap_limit := 0) -> int {
	flags := (u64(heap_limit) + 0xfff) &~ 0xfff // whole pages: the low 12 bits are free for flags
	if detached { flags |= 1 }
	r := syscall(SYS_SPAWN, u64(uintptr(raw_data(name))), u64(len(name)), flags)
	return -1 if r == ERROR else int(r)
}

// End task `id`. False if there's no such task, or it may not be ended (the
// console and idle tasks, or the caller itself: use exit).
kill :: proc "contextless" (id: int) -> bool { return syscall(SYS_KILL, u64(id), 0, 0) != ERROR }

// Microseconds since the machine was switched on.
time_us :: proc "contextless" () -> u64 { return syscall(SYS_TIME, 0, 0, 0) }

poweroff :: proc "contextless" () -> ! {
	syscall(SYS_POWEROFF, 0, 0, 0)
	for {}
}

// Ask the kernel to run one of its diagnostics ("mem", "tasks", "elf ask"):
// it prints the answer itself. False if it has no such diagnostic.
debug :: proc "contextless" (cmd: string) -> bool {
	return syscall(SYS_DEBUG, u64(uintptr(raw_data(cmd))), u64(len(cmd)), 0) != ERROR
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

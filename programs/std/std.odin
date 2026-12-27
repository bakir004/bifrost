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

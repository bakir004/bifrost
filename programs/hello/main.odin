package hello

import "programs:std"

// A first user program. It runs at EL0: everything it does goes through
// system calls, and the CPU won't let it touch the kernel.
@(export, link_name = "program_main")
main :: proc "c" () {
	for i in u64(1) ..= 5 {
		std.printf("hello from user mode ({} of 5)\n", i)
		std.sleep(1000)
	}

	// The kernel must refuse these, not follow them:
	kernel_ptr := std.syscall(std.SYS_WRITE, std.STDOUT, 0x4008_0000, 16) // kernel code: not ours
	nowhere    := std.syscall(std.SYS_WRITE, std.STDOUT, 0xdead_0000, 16) // no RAM at all
	unknown    := std.syscall(99, 0, 0, 0)                                // no such call
	verdict :: proc "contextless" (r: u64) -> string { return "refused" if r == std.ERROR else "ACCEPTED?!" }
	std.printf("write(kernel memory) -> {}\n", verdict(kernel_ptr))
	std.printf("write(bad address)   -> {}\n", verdict(nowhere))
	std.printf("unknown system call  -> {}\n", verdict(unknown))
	std.printf("hello is exiting\n")
	// returning from main = exit(0) (see start.S)
}

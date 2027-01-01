package kernel

import "base:runtime"
import "kernel:arch"
import "kernel:drivers/uart"
import "lib:numfmt"

// print("ESR {x} at {}", esr, name): format with lib/numfmt, then hand the
// text to context.logger. So it's the CONTEXT that decides where text goes:
// whoever sets up the context picks the output (serial now, the screen
// later), and code that prints doesn't need to know.
//
// The text is built in a 256-byte buffer on the stack; anything longer is cut
// off there.
//
// Sending is atomic: IRQs are masked while the text goes out, so a task
// switch can't land in the middle of a line and let another task's text in.
// Formatting happens before, with IRQs on: the buffer is this call's own.
print :: proc(template: string, args: ..any) {
	buf: [256]u8
	text := numfmt.format(buf[:], template, ..args)
	l := context.logger
	flags := arch.irq_save()
	l.procedure(l.data, .Info, text, l.options)
	arch.irq_restore(flags)
}

// The kernel's context: print goes to the serial port, and make/new/append
// allocate from the kernel heap (heap.odin). Every "c" entry point from
// assembly (kmain, the trap handlers) starts with no context at all, so it
// must set one up: `context = kernel_context()`.
kernel_context :: proc "contextless" () -> runtime.Context {
	c := runtime.default_context() // its logger throws text away, its allocator is nil: replace both
	c.logger = runtime.Logger{procedure = serial_logger, lowest_level = .Debug}
	c.allocator = kernel_allocator()
	return c
}

// A runtime.Logger_Proc: Odin's shape for "something that takes text".
// It ignores level, options and location: it just sends the bytes.
serial_logger :: proc(data: rawptr, level: runtime.Logger_Level, text: string,
                      options: runtime.Logger_Options, location := #caller_location) {
	uart.puts(text)
}

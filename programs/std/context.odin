package std

import "base:runtime"

// The Odin context for a program: make / new / append / free / delete use
// the program's own heap (heap.odin). Use it as the first line of main:
//     context = std.default_context()
default_context :: proc "contextless" () -> runtime.Context {
	c := runtime.default_context() // its allocator is nil (-default-to-nil-allocator): replace it
	c.allocator = heap_allocator()
	return c
}

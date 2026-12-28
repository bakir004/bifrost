package kernel

import "base:runtime"
import "core:mem"
import "kernel:arch"
import "lib:heap"

// The linker script defines __stack_top: the first address after the kernel
// and its stack. Everything from there to the end of RAM is free.
foreign {
	@(link_name = "__stack_top") stack_top: u8
}

// Hand all free RAM to your allocator: from the end of the kernel to the
// start of the user region (the last 2 MB, see user_programs.odin).
memory_init :: proc() {
	start := uintptr(&stack_top)
	heap.init(&kernel_heap, ([^]u8)(rawptr(start))[:pool_start() - start]) // up to the page pool
	pages_init()
}

// =============================================================================
// THE KERNEL HEAP
//
// Every make / new / append / free / delete in normal (non-contextless) kernel
// code ends up here. The free-list algorithm itself (first fit, sorted list,
// merging on free) is lib/heap, shared with the programs' heaps. This file
// adds what only the kernel needs: interrupt masking and Odin's plumbing.
// =============================================================================

kernel_heap: heap.Heap // a fixed range: no `grow`, it never gets more RAM

// Interrupt safety. heap.alloc and heap.free edit the free list in several
// steps. If the timer interrupted one halfway and switched to another task
// that also allocates, both would be editing the list at once and could
// corrupt it. So every call runs with IRQs masked: no task switch can happen
// inside it. Only the list editing is masked; zeroing and copying the
// caller's bytes run with IRQs on (by then the block belongs to the caller
// alone), so a big allocation doesn't hold off the timer and keyboard.
// (irq_save/irq_restore rather than off/on: safe even if IRQs were already masked.)
alloc_locked :: proc(size, alignment: int) -> rawptr {
	flags := arch.irq_save()
	defer arch.irq_restore(flags)
	return heap.alloc(&kernel_heap, size, alignment)
}

free_locked :: proc(ptr: rawptr) {
	flags := arch.irq_save()
	defer arch.irq_restore(flags)
	heap.free(&kernel_heap, ptr)
}

extend_locked :: proc(ptr: rawptr, size: int) -> bool {
	flags := arch.irq_save()
	defer arch.irq_restore(flags)
	return heap.extend(&kernel_heap, ptr, size)
}

kernel_allocator_proc :: proc(data: rawptr, mode: mem.Allocator_Mode,
                              size, alignment: int,
                              old_memory: rawptr, old_size: int,
                              loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		p := alloc_locked(size, alignment)
		if p == nil { return nil, .Out_Of_Memory }
		if mode == .Alloc { zero_bytes(p, size) } // make() promises zeroed memory
		return ([^]byte)(p)[:size], nil

	case .Free:
		if old_memory != nil { free_locked(old_memory) }
		return nil, nil

	case .Free_All:
		flags := arch.irq_save()
		heap.free_all(&kernel_heap)
		arch.irq_restore(flags)
		return nil, nil

	case .Resize, .Resize_Non_Zeroed:
		// append() uses this when an array is full: keep the block if it still
		// fits, grow it in place if the memory after it is free, and only
		// otherwise get a new one, copy, and free the old one.
		if old_memory == nil { return kernel_allocator_proc(data, .Alloc, size, alignment, nil, 0, loc) }
		if size == 0 { free_locked(old_memory); return nil, nil }
		old := heap.block_size(old_memory)
		if size <= old { return ([^]byte)(old_memory)[:size], nil }
		if extend_locked(old_memory, size) {
			if mode == .Resize { zero_bytes(rawptr(uintptr(old_memory) + uintptr(old)), size - old) }
			return ([^]byte)(old_memory)[:size], nil
		}
		p := alloc_locked(size, alignment)
		if p == nil { return nil, .Out_Of_Memory }
		copy_bytes(p, old_memory, old)
		if mode == .Resize { zero_bytes(rawptr(uintptr(p) + uintptr(old)), size - old) }
		free_locked(old_memory)
		return ([^]byte)(p)[:size], nil

	case .Query_Features, .Query_Info:
		return nil, .Mode_Not_Implemented
	}
	return nil, nil
}

custom_allocator :: proc() -> mem.Allocator {
	return mem.Allocator{ procedure = kernel_allocator_proc, data = nil }
}

// Byte-at-a-time loops instead of the runtime's copy/zero, which use 8-byte
// accesses that can be unaligned (and crash while the MMU is off).
zero_bytes :: proc(p: rawptr, n: int) {
	b := ([^]u8)(p)
	for i in 0 ..< n { b[i] = 0 }
}
copy_bytes :: proc(dst, src: rawptr, n: int) {
	d, s := ([^]u8)(dst), ([^]u8)(src)
	for i in 0 ..< n { d[i] = s[i] }
}

// =============================================================================
// Tests (shell commands mem / memtest)
// =============================================================================

// Show the free list: every free block's address and size.
show_alloc :: proc(what: string) {
	print("  ", what, " free list:")
	for b := kernel_heap.free_list; b != nil; b = b.next {
		print(" [", uintptr(b), ", ", b.size, " B]")
	}
	print("\n")
}

// Uses Odin's normal dynamic types. Not "contextless": it gets kmain's
// context, so make/append/delete go to your allocator.
// An Odin context that allocates with the kernel heap: for code that starts
// without one (system calls, new kernel tasks).
kernel_context :: proc "contextless" () -> runtime.Context {
	context = runtime.default_context() // custom_allocator itself needs one
	c := context
	c.allocator = custom_allocator()
	return c
}

memory_test :: proc() {
	print("#foam[allocator RAM starts at] ", uintptr(raw_data(kernel_heap.ram)))
	print(", size ", len(kernel_heap.ram), "\n")
	show_alloc("at start           ")

	squares := make([dynamic]int)
	for i in 1 ..= 10 { append(&squares, i * i) }
	print("  dynamic array: ")
	for n in squares { print(n, " ") }
	print("\n")
	show_alloc("after 10 appends   ")

	ages := make(map[string]int)
	ages["odin"] = 10
	print("  map: odin = ", ages["odin"], "\n")
	show_alloc("after map          ")

	// The free-list test: free a block, then ask for the same size again.
	a := make([]u8, 100)
	print("  make([]u8, 100) -> ", uintptr(raw_data(a)), "\n")
	delete(a)
	b := make([]u8, 100)
	print("  delete, make again -> ", uintptr(raw_data(b)))
	if raw_data(a) == raw_data(b) {
		print("  #foam[same address: freed memory was reused]\n")
	} else {
		print("  #gold[new address: freed memory was not reused]\n")
	}
	show_alloc("after free test    ")

	// Merge test: three neighbours, freed out of order, should become one block again.
	x := make([]u8, 100)
	y := make([]u8, 100)
	z := make([]u8, 100)
	show_alloc("x, y, z allocated  ")
	delete(x)
	delete(z)
	show_alloc("x and z freed      ")
	delete(y)
	show_alloc("y freed (merge!)   ")
}

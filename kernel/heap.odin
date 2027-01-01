package kernel

import "base:runtime"
import "kernel:arch"
import "lib:heap"

// =============================================================================
// THE KERNEL HEAP
//
// Every make / new / append / free / delete in kernel code that has the
// kernel's context (kernel_context, print.odin) ends up here. The free-list
// algorithm itself (first fit, sorted by address, merging on free) is
// lib/heap, a pure package tested on the Mac. This file adds what only the
// kernel needs: where its RAM is, interrupt masking, and Odin's plumbing.
//
// Its RAM: from the end of the kernel (__kernel_end in linker.ld: after .bss
// and the boot stack's RAM) to the page pool. A fixed range: it never grows.
// =============================================================================

foreign { @(link_name = "__kernel_end") kernel_end_sym: u8 }

kernel_heap: heap.Heap

heap_init :: proc "contextless" () {
	start := uintptr(&kernel_end_sym)
	heap.init(&kernel_heap, ([^]u8)(rawptr(start))[:pool_start() - start]) // up to the page pool
}

// Interrupt safety. heap.alloc and heap.free edit the free list in several
// steps. If an interrupt arrived halfway and its handler (or, later, another
// task) also allocated, both would edit the list at once and could corrupt
// it. So the list editing runs with IRQs masked. Zeroing and copying the
// caller's bytes run with IRQs on: by then the block belongs to the caller
// alone, so a big allocation doesn't hold off the timer.
// (irq_save/irq_restore rather than off/on: safe even if IRQs were already masked.)
alloc_locked :: proc "contextless" (size, alignment: int) -> rawptr {
	flags := arch.irq_save()
	defer arch.irq_restore(flags)
	return heap.alloc(&kernel_heap, size, alignment)
}

free_locked :: proc "contextless" (ptr: rawptr) {
	flags := arch.irq_save()
	defer arch.irq_restore(flags)
	heap.free(&kernel_heap, ptr)
}

extend_locked :: proc "contextless" (ptr: rawptr, size: int) -> bool {
	flags := arch.irq_save()
	defer arch.irq_restore(flags)
	return heap.extend(&kernel_heap, ptr, size)
}

// Odin's allocator interface: one procedure that make/new/append/delete call
// with a `mode` saying what they want.
kernel_allocator_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode,
                              size, alignment: int,
                              old_memory: rawptr, old_size: int,
                              loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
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

kernel_allocator :: proc "contextless" () -> runtime.Allocator {
	return runtime.Allocator{procedure = kernel_allocator_proc, data = nil}
}

// Byte-at-a-time loops instead of the runtime's copy/zero.
zero_bytes :: proc "contextless" (p: rawptr, n: int) {
	b := ([^]u8)(p)
	for i in 0 ..< n { b[i] = 0 }
}
copy_bytes :: proc "contextless" (dst, src: rawptr, n: int) {
	d, s := ([^]u8)(dst), ([^]u8)(src)
	for i in 0 ..< n { d[i] = s[i] }
}

// A copy of `s` on the heap (context.allocator), for keeping a string that
// someone else owns. Free it with delete(). Written here instead of using
// core:strings, which would double the kernel's code size.
clone_string :: proc(s: string) -> string {
	b := make([]u8, len(s))
	copy(b, s)
	return string(b)
}

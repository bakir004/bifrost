package std

import "base:intrinsics"
import "core:mem"
import "lib:heap"

// =============================================================================
// The program's allocator: what make / new / append / free / delete use.
//
// The free-list algorithm is lib/heap, the same code the kernel uses. The
// difference is where the memory comes from: the kernel's heap owns a fixed
// range of RAM; this one owns only the program's HEAP, and starts empty. When
// no free block fits, lib/heap calls `grow` (sbrk here) for more.
//
//   program's virtual memory:
//   [ image ][ heap: blocks in use and free blocks ][ ← grows with sbrk ]
//            ▲ heap_start                            ▲ brk (sbrk(0))
//
// Programs get it through std.default_context() (context.odin).
//
// No interrupt masking (unlike the kernel's): a program is a single task, and
// interrupts run kernel code, never this program's. Nothing else can be inside
// these procedures at the same time.
// =============================================================================

user_heap := heap.Heap{grow = grow_heap, release = release_heap}

released_pages: int // pages the kernel took back so far (for show)

release_heap :: proc "contextless" (addr: uintptr, n: uint) {
	r := syscall(SYS_RELEASE, u64(addr), u64(n), 0)
	if r != ERROR { released_pages += int(r) }
}

heap_bytes: int                          // how much the heap has grown in total (for show)
resized_in_place, resized_by_moving: int // how resizes were done (for show)

grow_heap :: proc "contextless" (n: uint) -> rawptr {
	p := sbrk(n)
	if p != nil { heap_bytes += int(n) }
	return p
}

// How many free blocks the heap has, and how many bytes they hold.
heap_stats :: proc "contextless" () -> (blocks, bytes: int) { return heap.stats(&user_heap) }

heap_allocator :: proc "contextless" () -> mem.Allocator {
	return {procedure = heap_proc, data = nil}
}

heap_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
                  old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	h := &user_heap
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		p := heap.alloc_or_grow(h, size, alignment)
		if p == nil { return nil, .Out_Of_Memory }
		// make() promises zeroed memory. Fresh heap pages are zero, but a
		// reused block still holds whatever was there before.
		if mode == .Alloc { intrinsics.mem_zero(p, size) }
		return ([^]byte)(p)[:size], nil

	case .Free:
		if old_memory != nil { heap.free(h, old_memory) }
		return nil, nil

	case .Resize, .Resize_Non_Zeroed:
		// append() uses this when an array is full: keep the block if it
		// still fits, grow it in place if the memory after it is free, and
		// only otherwise get a new one, copy, and free the old one.
		if old_memory == nil { return heap_proc(data, .Alloc, size, alignment, nil, 0, loc) }
		if size == 0 { heap.free(h, old_memory); return nil, nil }
		old := heap.block_size(old_memory)
		if size <= old { return ([^]byte)(old_memory)[:size], nil }
		if heap.extend(h, old_memory, size) {
			if mode == .Resize { intrinsics.mem_zero(rawptr(uintptr(old_memory) + uintptr(old)), size - old) }
			resized_in_place += 1
			return ([^]byte)(old_memory)[:size], nil
		}
		resized_by_moving += 1
		p := heap.alloc_or_grow(h, size, alignment)
		if p == nil { return nil, .Out_Of_Memory }
		intrinsics.mem_copy_non_overlapping(p, old_memory, old)
		if mode == .Resize { intrinsics.mem_zero(rawptr(uintptr(p) + uintptr(old)), size - old) }
		heap.free(h, old_memory)
		return ([^]byte)(p)[:size], nil

	case .Free_All, .Query_Features, .Query_Info:
		// Free_All would mean giving the heap back to the kernel: sbrk only grows.
		return nil, .Mode_Not_Implemented
	}
	return nil, nil
}

package std

import "base:intrinsics"
import "core:mem"

// =============================================================================
// The program's allocator: what make / new / append / free / delete use.
//
// The same algorithm as the kernel's my_alloc / my_free (kernel/mem_heap.odin):
// a free list sorted by address, first fit, neighbours merged on free. The
// difference is where the memory comes from. The kernel's allocator owns a
// fixed range of RAM; this one owns only the program's HEAP, and starts with
// nothing. When no free block fits, it asks the kernel for more (sbrk) and
// adds the new bytes to the list.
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

// In front of every block handed out.
Block_Header :: struct {
	size:  int,     // usable bytes after the header
	start: uintptr, // where this allocation's piece of the free block began
}
HEADER_SIZE :: size_of(Block_Header) // 16

// A free block, stored inside the free memory itself.
Free_Block :: struct {
	size: int,         // bytes in the whole free region, from this address
	next: ^Free_Block, // the next free block (higher address), or nil
}

GROW_MIN :: 16 * 1024 // ask the kernel for at least this much at a time: syscalls are slow

free_list: ^Free_Block // starts empty: the heap is empty until the first allocation
heap_bytes: int        // how much the heap has grown in total (for show)
resized_in_place, resized_by_moving: int // how resizes were done (for show)

// Round `p` up to a multiple of `a` (a power of two).
align_up :: proc "contextless" (p, a: uintptr) -> uintptr { return (p + a - 1) &~ (a - 1) }

header_of :: proc "contextless" (ptr: rawptr) -> ^Block_Header {
	return (^Block_Header)(uintptr(ptr) - HEADER_SIZE)
}

// First fit: take the first free block big enough; what's left after the
// allocation stays in the list as a smaller block (or is dropped if it's
// smaller than a header). Returns nil if nothing fits.
heap_alloc :: proc "contextless" (size, alignment: int) -> rawptr {
	prev: ^Free_Block = nil
	block := free_list
	for block != nil {
		block_start := uintptr(block)
		block_end   := block_start + uintptr(block.size)
		user := align_up(block_start + HEADER_SIZE, uintptr(max(alignment, 16)))
		end  := user + uintptr(size)

		if end <= block_end {
			rest_start := align_up(end, 16)
			rest := int(block_end - rest_start) if rest_start <= block_end else 0
			replacement := block.next
			if rest >= HEADER_SIZE {
				r := (^Free_Block)(rest_start)
				r.size = rest
				r.next = block.next
				replacement = r
			}
			if prev == nil { free_list = replacement } else { prev.next = replacement }

			h := header_of(rawptr(user))
			h.size  = size
			h.start = block_start
			return rawptr(user)
		}
		prev = block
		block = block.next
	}
	return nil
}

// Put the region [start, end) back into the free list, at its place by
// address, merging it with the blocks right before and after if they touch.
// Used by heap_free, and to add freshly grown heap memory.
heap_insert :: proc "contextless" (start, end: uintptr) {
	prev: ^Free_Block = nil
	next := free_list
	for next != nil && uintptr(next) < start {
		prev = next
		next = next.next
	}
	freed := (^Free_Block)(start)
	freed.size = int(end - start)
	freed.next = next
	if prev == nil { free_list = freed } else { prev.next = freed }

	if next != nil && end == uintptr(next) { // touches the block after
		freed.size += next.size
		freed.next = next.next
	}
	if prev != nil && uintptr(prev) + uintptr(prev.size) == start { // touches the block before
		prev.size += freed.size
		prev.next = freed.next
	}
}

heap_free :: proc "contextless" (ptr: rawptr) {
	h := header_of(ptr) // read before heap_insert may write over it
	start := h.start
	end   := align_up(uintptr(ptr) + uintptr(h.size), 16)
	heap_insert(start, end)
}

// Make room for an allocation of `size` bytes (header and alignment included)
// by asking the kernel for more heap, in whole multiples of 16 KB so small
// allocations don't each cost a system call. The new bytes follow the old end
// of the heap directly: if the last free block already reaches that end, it
// merges with them, so only the part that's MISSING has to be asked for.
heap_grow :: proc "contextless" (size: int) -> bool {
	want := size
	brk := uintptr(sbrk(0))
	last := free_list
	for last != nil && last.next != nil { last = last.next } // the list is sorted: the last is highest
	if last != nil && uintptr(last) + uintptr(last.size) == brk {
		want -= last.size
	}
	n := (max(want, GROW_MIN) + GROW_MIN - 1) &~ (GROW_MIN - 1)
	p := sbrk(uint(n))
	if p == nil { return false }
	heap_insert(uintptr(p), uintptr(p) + uintptr(n))
	heap_bytes += n
	return true
}

// Grow the block at `ptr` to `size` bytes WITHOUT moving it, if the memory
// right after it is free. That memory is either a free block that starts
// exactly where this block ends, or the end of the heap (which sbrk can push
// further). Returns false if something in use is in the way; then the caller
// has to move the block (allocate, copy, free).
//
//   before:  [hdr|block's bytes][ free block ......... ] ...
//   after:   [hdr|block's bytes + new bytes][ free ...  ] ...   (free block shrinks)
//
//   before:  [hdr|block's bytes] ← brk                         (block is last)
//   after:   [hdr|block's bytes + new bytes][rest] ← brk       (heap grown, then as above)
heap_extend :: proc "contextless" (ptr: rawptr, size: int) -> bool {
	h := header_of(ptr)
	end     := align_up(uintptr(ptr) + uintptr(h.size), 16) // where the block ends now
	new_end := align_up(uintptr(ptr) + uintptr(size), 16)   // where it has to end
	if new_end <= end { h.size = size; return true }        // the padding already covers it

	for attempt in 0 ..< 2 {
		// Find the free block that starts exactly at `end` (and the one before it, to relink).
		prev: ^Free_Block = nil
		f := free_list
		for f != nil && uintptr(f) < end {
			prev = f
			f = f.next
		}
		next_free := f if f != nil && uintptr(f) == end else nil

		if next_free != nil && uintptr(next_free) + uintptr(next_free.size) >= new_end {
			// Big enough: take its front part; the rest stays free (or is
			// dropped if too small to hold a Free_Block, as in heap_alloc).
			f_end := uintptr(next_free) + uintptr(next_free.size)
			rest := int(f_end - new_end)
			replacement := next_free.next
			if rest >= HEADER_SIZE {
				r := (^Free_Block)(new_end)
				r.size = rest
				r.next = next_free.next
				replacement = r
			}
			if prev == nil { free_list = replacement } else { prev.next = replacement }
			h.size = size
			return true
		}

		// Not enough room yet. Only if everything after the block is free up
		// to the end of the heap can growing the heap help; then try once more
		// (heap_grow merges the new memory into that free block, or makes one at `end`).
		brk := uintptr(sbrk(0))
		free_to_brk := end == brk || (next_free != nil && uintptr(next_free) + uintptr(next_free.size) == brk)
		if attempt == 1 || !free_to_brk { return false }
		if !heap_grow(int(new_end - end)) { return false }
	}
	return false
}

// Allocate; if nothing fits, grow the heap once and try again. The extra
// room covers the header and the worst-case alignment padding.
heap_alloc_or_grow :: proc "contextless" (size, alignment: int) -> rawptr {
	if p := heap_alloc(size, alignment); p != nil { return p }
	if !heap_grow(size + HEADER_SIZE + max(alignment, 16)) { return nil }
	return heap_alloc(size, alignment)
}

// =============================================================================
// Plumbing: connects Odin's make / free / append to the procedures above.
// =============================================================================

heap_allocator :: proc "contextless" () -> mem.Allocator {
	return {procedure = heap_proc, data = nil}
}

heap_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
                  old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		p := heap_alloc_or_grow(size, alignment)
		if p == nil { return nil, .Out_Of_Memory }
		// make() promises zeroed memory. Fresh heap pages are zero, but a
		// reused block still holds whatever was there before.
		if mode == .Alloc { intrinsics.mem_zero(p, size) }
		return ([^]byte)(p)[:size], nil

	case .Free:
		if old_memory != nil { heap_free(old_memory) }
		return nil, nil

	case .Resize, .Resize_Non_Zeroed:
		// append() uses this when an array is full: keep the block if it
		// still fits, grow it in place if the memory after it is free, and
		// only otherwise get a new one, copy, and free the old one.
		if old_memory == nil { return heap_proc(data, .Alloc, size, alignment, nil, 0, loc) }
		if size == 0 { heap_free(old_memory); return nil, nil }
		old := header_of(old_memory).size
		if size <= old { return ([^]byte)(old_memory)[:size], nil }
		if heap_extend(old_memory, size) {
			// Fresh heap memory is zero, but a reused free block may not be.
			if mode == .Resize { intrinsics.mem_zero(rawptr(uintptr(old_memory) + uintptr(old)), size - old) }
			resized_in_place += 1
			return ([^]byte)(old_memory)[:size], nil
		}
		resized_by_moving += 1
		p := heap_alloc_or_grow(size, alignment)
		if p == nil { return nil, .Out_Of_Memory }
		intrinsics.mem_copy_non_overlapping(p, old_memory, old)
		if mode == .Resize { intrinsics.mem_zero(rawptr(uintptr(p) + uintptr(old)), size - old) }
		heap_free(old_memory)
		return ([^]byte)(p)[:size], nil

	case .Free_All, .Query_Features, .Query_Info:
		// Free_All would mean giving the heap back to the kernel: sbrk only grows.
		return nil, .Mode_Not_Implemented
	}
	return nil, nil
}

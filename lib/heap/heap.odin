package heap

// =============================================================================
// The free-list allocator, shared by the kernel (kernel/mem_heap.odin) and by
// every program (programs/std/heap.odin). Pure: it only edits the memory it's
// given, so it also runs (and is tested) on the host (tests/).
//
// It doesn't know where memory comes from. The kernel hands it one fixed range
// of RAM (init). A program starts it empty and gives it a `grow` procedure
// (sbrk) that adds bytes at the end of its heap. The callers add what's
// specific to them: interrupt masking, zeroing, and Odin's allocator plumbing.
//
// Memory layout of every block it hands out:
//
//     ┌──────────────┬─────────────────────────────────┐
//     │ Block_Header │ the bytes the caller gets       │
//     │ (16 bytes)   │ ← alloc returns THIS address    │
//     └──────────────┴─────────────────────────────────┘
//
// Free memory is a list of Free_Blocks, sorted by address, stored INSIDE the
// free memory itself (so the list needs no memory of its own):
//
//     block address
//     ▼
//     ┌────────────┬──────────────────────────────────┐
//     │ Free_Block │ rest of the free space           │
//     └────────────┴──────────────────────────────────┘
//     ◀──────────────── size (whole region) ────────────▶
// =============================================================================

Heap :: struct {
	free_list: ^Free_Block, // first free block (lowest address), or nil
	ram:       []u8,        // the fixed range given to init (empty for a growing heap)
	// Like sbrk: add `n` bytes at the end of the heap and return where they
	// start; n = 0 only returns the current end. nil if it fails, or if the
	// heap can't grow (leave `grow` nil for that).
	grow:      proc "contextless" (n: uint) -> rawptr,
	// Optional: free memory in [addr, addr + n) won't be needed for a while,
	// so its whole pages may be given back to the system. Their contents are
	// lost (they come back as zeroes): only called on bytes no header lives in.
	release:   proc "contextless" (addr: uintptr, n: uint),
}

// In front of every block handed out.
Block_Header :: struct {
	size:  int,     // usable bytes after the header (what the caller asked for)
	start: uintptr, // where this allocation's piece of the free block began.
	                // Usually user - 16, but earlier if alignment pushed `user`
	                // forward. free gives back [start, end of block).
}
HEADER_SIZE :: size_of(Block_Header) // 16

Free_Block :: struct {
	size: int,         // bytes in the whole free region, counted from this block's address
	next: ^Free_Block, // the next free block (higher address), or nil
}

GROW_MIN :: 16 * 1024 // grow by at least this much: each grow is a system call

align_up :: proc "contextless" (p, a: uintptr) -> uintptr { return (p + a - 1) &~ (a - 1) }

header_of :: proc "contextless" (ptr: rawptr) -> ^Block_Header {
	return (^Block_Header)(uintptr(ptr) - HEADER_SIZE)
}

// How many bytes the block at `ptr` holds (what was asked for).
block_size :: proc "contextless" (ptr: rawptr) -> int { return header_of(ptr).size }

// Start with a single free block that covers all of `ram`.
init :: proc "contextless" (h: ^Heap, ram: []u8) {
	h.ram = ram
	h.free_list = nil
	if len(ram) == 0 { return }
	first := align_up(uintptr(raw_data(ram)), 16)
	end := uintptr(raw_data(ram)) + uintptr(len(ram))
	if end <= first + HEADER_SIZE { return }
	insert(h, first, end)
}

// Forget every allocation at once (only for a fixed-range heap).
free_all :: proc "contextless" (h: ^Heap) { init(h, h.ram) }

// -----------------------------------------------------------------------------
// Hand out `size` bytes whose address is a multiple of `alignment`.
// Return nil if no free block is big enough.
//
// Walks the free list and takes the first block that fits ("first fit").
// The front of that block is used; what's left behind becomes a smaller free
// block in the same place in the list:
//
//   before:  prev ──▶ [ block ................................ ] ──▶ next
//   after:   prev ──▶            [hdr|user's bytes][ new block ... ] ──▶ next
//                                                  ▲ starts at end, rounded up to 16
//
// If what's left is smaller than HEADER_SIZE, it's too small to ever be used,
// so it's dropped from the list: prev points straight to next.
// -----------------------------------------------------------------------------
alloc :: proc "contextless" (h: ^Heap, size, alignment: int) -> rawptr {
	if size < 0 { return nil }
	prev: ^Free_Block = nil
	block := h.free_list
	for block != nil {
		block_start := uintptr(block)
		block_end   := block_start + uintptr(block.size)
		user := align_up(block_start + HEADER_SIZE, uintptr(max(alignment, 16)))
		end  := user + uintptr(size)

		if end <= block_end && end >= user { // (end >= user: no wrap-around for huge sizes)
			rest_start := align_up(end, 16)
			rest := int(block_end - rest_start) if rest_start <= block_end else 0
			replacement := block.next
			if rest >= HEADER_SIZE {
				r := (^Free_Block)(rest_start)
				r.size = rest
				r.next = block.next
				replacement = r
			}
			if prev == nil { h.free_list = replacement } else { prev.next = replacement }

			hd := header_of(rawptr(user))
			hd.size  = size
			hd.start = block_start
			return rawptr(user)
		}
		prev = block
		block = block.next
	}
	return nil
}

// Put the region [start, end) back into the free list, at its place by
// address, merging it with the blocks right before and after if they touch.
// Returns the free block [start, end) ended up in.
insert :: proc "contextless" (h: ^Heap, start, end: uintptr) -> ^Free_Block {
	prev: ^Free_Block = nil
	next := h.free_list
	for next != nil && uintptr(next) < start {
		prev = next
		next = next.next
	}
	freed := (^Free_Block)(start)
	freed.size = int(end - start)
	freed.next = next
	if prev == nil { h.free_list = freed } else { prev.next = freed }

	if next != nil && end == uintptr(next) { // touches the block after
		freed.size += next.size
		freed.next = next.next
	}
	if prev != nil && uintptr(prev) + uintptr(prev.size) == start { // touches the block before
		prev.size += freed.size
		prev.next = freed.next
		return prev
	}
	return freed
}

// Take back a block that alloc handed out. The region to give back is
// [header.start, ptr + size rounded up to 16).
free :: proc "contextless" (h: ^Heap, ptr: rawptr) {
	hd := header_of(ptr) // read first: insert may write a Free_Block over it
	start := hd.start
	end   := align_up(uintptr(ptr) + uintptr(hd.size), 16)
	b := insert(h, start, end)
	// Freed at least a page's worth: let its pages go. Not the first bytes of
	// the free block it's now part of: that's where the block's own header is,
	// and the free list must stay readable.
	if h.release != nil && end - start >= RELEASE_MIN {
		lo := max(start, uintptr(b) + size_of(Free_Block))
		h.release(lo, uint(end - lo))
	}
}

RELEASE_MIN :: 4096 // smaller frees can't hold a whole page: not worth asking

// Make room for `size` more bytes (header and alignment included) by growing
// the heap, in multiples of GROW_MIN. If the last free block already reaches
// the end of the heap, the new bytes merge with it, so only what's MISSING
// is asked for. False if the heap can't grow.
grow :: proc "contextless" (h: ^Heap, size: int) -> bool {
	if h.grow == nil { return false }
	want := size
	brk := uintptr(h.grow(0))
	last := h.free_list
	for last != nil && last.next != nil { last = last.next } // sorted: the last is highest
	if last != nil && uintptr(last) + uintptr(last.size) == brk { want -= last.size }
	n := (max(want, GROW_MIN) + GROW_MIN - 1) &~ (GROW_MIN - 1)
	p := h.grow(uint(n))
	if p == nil { return false }
	insert(h, uintptr(p), uintptr(p) + uintptr(n))
	return true
}

// alloc; if nothing fits, grow once and try again. The extra room covers
// the header and the worst-case alignment padding.
alloc_or_grow :: proc "contextless" (h: ^Heap, size, alignment: int) -> rawptr {
	if p := alloc(h, size, alignment); p != nil { return p }
	if !grow(h, size + HEADER_SIZE + max(alignment, 16)) { return nil }
	return alloc(h, size, alignment)
}

// Grow the block at `ptr` to `size` bytes WITHOUT moving it, if the memory
// right after it is free: a free block that starts exactly where this block
// ends, or the end of a growing heap. False if something in use is in the
// way; then the caller has to move it (allocate, copy, free).
//
//   before:  [hdr|block's bytes][ free block ......... ] ...
//   after:   [hdr|block's bytes + new bytes][ free ...  ] ...   (free block shrinks)
extend :: proc "contextless" (h: ^Heap, ptr: rawptr, size: int) -> bool {
	hd := header_of(ptr)
	end     := align_up(uintptr(ptr) + uintptr(hd.size), 16) // where the block ends now
	new_end := align_up(uintptr(ptr) + uintptr(size), 16)   // where it has to end
	if new_end < uintptr(ptr) { return false }              // size so big it wraps around
	if new_end <= end { hd.size = size; return true }       // the padding already covers it

	for attempt in 0 ..< 2 {
		prev: ^Free_Block = nil
		f := h.free_list
		for f != nil && uintptr(f) < end {
			prev = f
			f = f.next
		}
		next_free := f if f != nil && uintptr(f) == end else nil

		if next_free != nil && uintptr(next_free) + uintptr(next_free.size) >= new_end {
			f_end := uintptr(next_free) + uintptr(next_free.size)
			rest := int(f_end - new_end)
			replacement := next_free.next
			if rest >= HEADER_SIZE {
				r := (^Free_Block)(new_end)
				r.size = rest
				r.next = next_free.next
				replacement = r
			}
			if prev == nil { h.free_list = replacement } else { prev.next = replacement }
			hd.size = size
			return true
		}

		// Not enough room. Growing helps only if everything after the block is
		// free up to the end of the heap; then try once more.
		if attempt == 1 || h.grow == nil { return false }
		brk := uintptr(h.grow(0))
		free_to_brk := end == brk || (next_free != nil && uintptr(next_free) + uintptr(next_free.size) == brk)
		if !free_to_brk || !grow(h, int(new_end - end)) { return false }
	}
	return false
}

// Walk the free list: how many blocks, and how many bytes in total.
stats :: proc "contextless" (h: ^Heap) -> (blocks, bytes: int) {
	for b := h.free_list; b != nil; b = b.next {
		blocks += 1
		bytes += b.size
	}
	return
}

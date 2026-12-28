package kernel

import "base:runtime"
import "core:mem"
import "kernel:arch"

// The linker script defines __stack_top: the first address after the kernel
// and its stack. Everything from there to the end of RAM is free.
foreign {
	@(link_name = "__stack_top") stack_top: u8
}

// Hand all free RAM to your allocator: from the end of the kernel to the
// start of the user region (the last 2 MB, see user_programs.odin).
memory_init :: proc() {
	start := uintptr(&stack_top)
	allocator_init(&my_allocator, ([^]u8)(rawptr(start))[:pool_start() - start]) // up to the page pool
	pages_init()
}

// =============================================================================
// YOUR ALLOCATOR
//
// Every make / new / append / free / delete in normal (non-contextless) code
// ends up in my_alloc or my_free below. You decide how memory is handed out
// and taken back.
//
// Memory layout of every block this allocator hands out:
//
//     ┌──────────────┬─────────────────────────────────┐
//     │ Block_Header │ the bytes the caller gets       │
//     │ (16 bytes)   │ ← my_alloc returns THIS address │
//     └──────────────┴─────────────────────────────────┘
//
// The header remembers the block's size, because free(ptr) only tells you the
// address. To find the header of a block: header_of(ptr).
// =============================================================================

My_Allocator :: struct {
	ram:       []u8,        // all the free RAM (set by memory_init)
	free_list: ^Free_Block, // first free block; starts as ONE block covering all of ram
	// add anything else you want to keep track of here
}

// In front of every block handed out by my_alloc.
Block_Header :: struct {
	size:  int,     // usable bytes after the header (what the caller asked for)
	start: uintptr, // where this allocation's piece of the free block began.
	                // Usually user - 16, but earlier if alignment pushed `user`
	                // forward. my_free can give back [start, end of block).
}
HEADER_SIZE :: size_of(Block_Header) // 16

// A free block. It lives INSIDE the free memory itself (at its start), so the
// free list needs no memory of its own.
//
//     block address
//     ▼
//     ┌────────────┬──────────────────────────────────┐
//     │ Free_Block │ rest of the free space           │
//     └────────────┴──────────────────────────────────┘
//     ◀──────────────── size (whole region) ────────────▶
Free_Block :: struct {
	size: int,         // bytes in the whole free region, counted from this block's address
	next: ^Free_Block, // the next free block, or nil
}

my_allocator: My_Allocator

header_of :: proc(ptr: rawptr) -> ^Block_Header {
	return (^Block_Header)(uintptr(ptr) - HEADER_SIZE)
}

// Start with a single free block that covers all of the RAM.
allocator_init :: proc(a: ^My_Allocator, ram: []u8) {
	a.ram = ram
	first := mem.align_forward_uintptr(uintptr(raw_data(ram)), 16)
	block := (^Free_Block)(first)
	block.size = int(uintptr(raw_data(ram)) + uintptr(len(ram)) - first)
	block.next = nil
	a.free_list = block
}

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
my_alloc :: proc(a: ^My_Allocator, size, alignment: int) -> rawptr {
	prev: ^Free_Block = nil
	block := a.free_list

	for block != nil {
		block_start := uintptr(block)
		block_end   := block_start + uintptr(block.size)

		user := mem.align_forward_uintptr(block_start + HEADER_SIZE, uintptr(max(alignment, 16)))
		end  := user + uintptr(size)

		if end <= block_end {
			next := block.next

			rest_start := mem.align_forward_uintptr(end, 16)
			rest := int(block_end - rest_start) if rest_start <= block_end else 0

			replacement: ^Free_Block
			if rest >= HEADER_SIZE {
				replacement = (^Free_Block)(rest_start)
				replacement.size = rest
				replacement.next = next
			} else {
				replacement = next
			}

			if prev == nil {
				a.free_list = replacement
			} else {
				prev.next = replacement
			}

			header := header_of(rawptr(user))
			header.size  = size
			header.start = block_start
			return rawptr(user)
		}

		prev = block
		block = block.next
	}
	return nil
}

// -----------------------------------------------------------------------------
// Take back a block that my_alloc handed out. `ptr` is the address the caller
// got. From its header:
//   header_of(ptr).start  where the region began
//   header_of(ptr).size   the caller's bytes, which end at ptr + size
// So the region to give back is [start, ptr + size rounded up to 16).
//
// The free list is kept sorted by address, so the freed region's neighbours
// are the blocks just before and after its position. If they touch, they're
// merged into one bigger block.
// -----------------------------------------------------------------------------
my_free :: proc(a: ^My_Allocator, ptr: rawptr) {
	// Read the header first: the new Free_Block may be written over it.
	header := header_of(ptr)
	start := header.start
	end   := mem.align_forward_uintptr(uintptr(ptr) + uintptr(header.size), 16)

	// Find the region's place in the list (sorted by address): between prev and next.
	prev: ^Free_Block = nil
	next := a.free_list
	for next != nil && uintptr(next) < start {
		prev = next
		next = next.next
	}

	// Turn the region into a free block and link it in there.
	freed := (^Free_Block)(start)
	freed.size = int(end - start)
	freed.next = next
	if prev == nil { a.free_list = freed } else { prev.next = freed }

	// Merge with the block after, if they touch.
	if next != nil && end == uintptr(next) {
		freed.size += next.size
		freed.next = next.next
	}
	// Merge with the block before, if they touch.
	if prev != nil && uintptr(prev) + uintptr(prev.size) == start {
		prev.size += freed.size
		prev.next = freed.next
	}
}

// -----------------------------------------------------------------------------
// Forget every allocation at once.
// -----------------------------------------------------------------------------
my_free_all :: proc(a: ^My_Allocator) {
	allocator_init(a, a.ram) // back to one block covering all RAM
}

// =============================================================================
// PLUMBING: connects Odin's make/free/append to the functions above.
// You shouldn't need to change anything below.
// =============================================================================

// Interrupt safety. my_alloc and my_free edit the free list in several steps.
// If the timer interrupted one halfway and switched to another task that also
// allocates, both would be editing the list at once and could corrupt it.
// So every call runs with IRQs masked: no task switch can happen inside it.
// Only the list editing is masked; zeroing and copying the caller's bytes run
// with IRQs on (by then the block belongs to the caller alone), so a big
// allocation doesn't hold off the timer and keyboard.
// (irq_save/irq_restore rather than off/on: safe even if IRQs were already masked.)
alloc_locked :: proc(a: ^My_Allocator, size, alignment: int) -> rawptr {
	flags := arch.irq_save()
	defer arch.irq_restore(flags)
	return my_alloc(a, size, alignment)
}

free_locked :: proc(a: ^My_Allocator, ptr: rawptr) {
	flags := arch.irq_save()
	defer arch.irq_restore(flags)
	my_free(a, ptr)
}

free_all_locked :: proc(a: ^My_Allocator) {
	flags := arch.irq_save()
	defer arch.irq_restore(flags)
	my_free_all(a)
}

my_allocator_proc :: proc(data: rawptr, mode: mem.Allocator_Mode,
                          size, alignment: int,
                          old_memory: rawptr, old_size: int,
                          loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	a := (^My_Allocator)(data)

	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		p := alloc_locked(a, size, alignment)
		if p == nil { return nil, .Out_Of_Memory }
		if mode == .Alloc { zero_bytes(p, size) } // make() promises zeroed memory
		return ([^]byte)(p)[:size], nil

	case .Free:
		if old_memory != nil { free_locked(a, old_memory) }
		return nil, nil

	case .Free_All:
		free_all_locked(a)
		return nil, nil

	case .Resize, .Resize_Non_Zeroed:
		// append() uses this when an array is full. Done with my_alloc/my_free:
		// the block still fits -> keep it; otherwise get a new one, copy, free the old.
		if old_memory == nil { return my_allocator_proc(data, .Alloc, size, alignment, nil, 0, loc) }
		if size == 0 { free_locked(a, old_memory); return nil, nil }
		if size <= header_of(old_memory).size {
			return ([^]byte)(old_memory)[:size], nil
		}
		p := alloc_locked(a, size, alignment)
		if p == nil { return nil, .Out_Of_Memory }
		old := header_of(old_memory).size
		copy_bytes(p, old_memory, old)
		if mode == .Resize { zero_bytes(rawptr(uintptr(p) + uintptr(old)), size - old) }
		free_locked(a, old_memory)
		return ([^]byte)(p)[:size], nil

	case .Query_Features, .Query_Info:
		return nil, .Mode_Not_Implemented
	}
	return nil, nil
}

custom_allocator :: proc() -> mem.Allocator {
	return mem.Allocator{ procedure = my_allocator_proc, data = &my_allocator }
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
	for b := my_allocator.free_list; b != nil; b = b.next {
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
	print("#foam[allocator RAM starts at] ", uintptr(raw_data(my_allocator.ram)))
	print(", size ", len(my_allocator.ram), "\n")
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
		print("  #gold[new address: freed memory not reused yet (my_free is a TODO)]\n")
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

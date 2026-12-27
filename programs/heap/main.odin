package heap

import "programs:std"

// Uses Odin's make / append / free, which go to std.heap_allocator: a free
// list inside this program's own heap, grown with sbrk when it's full.
@(export, link_name = "program_main")
main :: proc "c" () {
	context = std.default_context() // heap allocator + error messages through the kernel

	std.printf("heap: starts at {}\n", std.sbrk(0))

	// 1. A dynamic array that grows past several pages. It's the last block in
	//    the heap, so every time it's full it simply grows in place.
	squares := make([dynamic]u64)
	for i in 0 ..< 3000 { append(&squares, u64(i * i)) }
	sum: u64
	for s in squares { sum += s }
	std.printf("heap: 3000 squares in a [dynamic]u64, sum = {}\n", sum)
	std.printf("      heap grew to {} KB for a 24 KB array; the array grew {}x in place, moved {}x\n",
	           std.heap_bytes / 1024, std.resized_in_place, std.resized_by_moving)

	// 1b. Two arrays growing in turns: each one is in the other's way, so some
	//     resizes have to move the block (allocate, copy, free the old one).
	before_in, before_moved := std.resized_in_place, std.resized_by_moving
	evens := make([dynamic]u64)
	odds  := make([dynamic]u64)
	for i in 0 ..< 1000 { append(&evens, u64(2 * i)); append(&odds, u64(2 * i + 1)) }
	ok := true
	for i in 0 ..< 1000 { if evens[i] != u64(2 * i) || odds[i] != u64(2 * i + 1) { ok = false } }
	std.printf("heap: two arrays growing in turns: {}, {}x in place, moved {}x\n",
	           "contents correct" if ok else "CONTENTS WRONG",
	           std.resized_in_place - before_in, std.resized_by_moving - before_moved)
	delete(evens); delete(odds)

	// 2. Freed memory is reused: free a block, allocate the same size, same address.
	a := new([100]u64)
	b := new([100]u64)
	where_a := uintptr(a)
	free(a)
	c := new([100]u64)
	std.printf("heap: freed a block at {}, the next one of that size went to {} ({})\n",
	           where_a, rawptr(c), "reused" if uintptr(c) == where_a else "NOT reused")
	free(b); free(c)

	// 3. Free everything: the freed blocks merge back into one.
	delete(squares)
	n := 0
	for f := std.free_list; f != nil; f = f.next { n += 1 }
	std.printf("heap: after freeing everything, the free list has {} block(s), {} KB\n", n, std.free_list.size / 1024)

	// 4. More than there's room for before the stack: the kernel refuses.
	if std.sbrk(64 * 1024 * 1024) == nil {
		std.printf("heap: asking for 64 MB more was refused (it would run into the stack)\n")
	}
}

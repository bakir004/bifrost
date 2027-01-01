package heaptest

import "core:mem"
import "lib:numfmt"
import "programs:std"

// The program heap: lib/heap's free list in the program, growing through
// sbrk, which maps fresh pages in the program's own table.
@(export, link_name = "program_main")
main :: proc "c" () {
	context = std.default_context()
	buf: [160]u8
	say :: proc(buf: []u8, template: string, args: ..any) { std.write(numfmt.format(buf, template, ..args)) }

	start := uintptr(std.sbrk(0))
	say(buf[:], "heaptest: heap starts at {x}\n", start)

	// 1. A growing array: append asks for bigger blocks; lib/heap grows the heap.
	nums: [dynamic]u64
	for i in u64(0) ..< 10_000 { append(&nums, i) }
	sum: u64
	for n in nums { sum += n }
	say(buf[:], "heaptest: 10000 numbers, sum {}, heap end {x} ({} KB)\n",
		sum, uintptr(std.sbrk(0)), (uintptr(std.sbrk(0)) - start) / 1024)

	// 2. Freed memory is reused: free the array, allocate the same size again.
	old := raw_data(nums)
	delete(nums)
	again := make([]u64, 10_000)
	say(buf[:], "heaptest: freed and allocated again: same block? {}\n", raw_data(again) == old)
	delete(again)

	// 2b. Pages go back: 512 KB, all written (make zeroes it), then freed.
	big := make([]u8, 512 * 1024)
	before := std.released_pages
	delete(big)
	say(buf[:], "heaptest: freed 512 KB: the kernel took back {} pages\n", std.released_pages - before)

	// 3. The limit: take 1 MB blocks until the kernel says no. Not zeroed, and
	// never written: with demand paging they cost (almost) no pages.
	got := 0
	last: []u8
	for {
		b, err := mem.alloc_bytes_non_zeroed(1024 * 1024)
		if err != nil { break }
		last = b
		got += 1
	}
	// 4. Touch the last byte of the last one: a page fault, which the kernel
	// answers with a fresh page; then hand a never-touched page to write().
	last[len(last) - 1] = 42
	say(buf[:], "heaptest: wrote {} into a fresh page\n", last[len(last) - 1])
	untouched := last[len(last) / 2:][:1]
	r := std.write(string(untouched))
	say(buf[:], "\nheaptest: write() of an untouched heap page -> {}\n", "refused" if r == std.ERROR else "accepted")
	say(buf[:], "heaptest: got {} blocks of 1 MB before sbrk refused; heap end {x}\n",
		got, uintptr(std.sbrk(0)))
}

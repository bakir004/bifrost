package tests

// Host tests for lib/heap, copied from the original: plain byte arrays stand
// in for RAM.

import "core:testing"
import "lib:heap"

// ---- heap -------------------------------------------------------------------

@(test)
heap_alloc_free_merge :: proc(t: ^testing.T) {
	ram: [4096]u8
	h: heap.Heap
	heap.init(&h, ram[:])
	blocks0, bytes0 := heap.stats(&h)
	testing.expect_value(t, blocks0, 1)

	x := heap.alloc(&h, 100, 16)
	y := heap.alloc(&h, 100, 16)
	z := heap.alloc(&h, 100, 16)
	testing.expect(t, x != nil && y != nil && z != nil)
	testing.expect(t, uintptr(x) < uintptr(y) && uintptr(y) < uintptr(z), "first fit hands out in address order")

	heap.free(&h, x)
	heap.free(&h, z)
	blocks, _ := heap.stats(&h)
	testing.expect_value(t, blocks, 2) // x's hole, and z merged with the rest

	heap.free(&h, y) // the middle one: everything merges back
	blocks1, bytes := heap.stats(&h)
	testing.expect_value(t, blocks1, 1)
	testing.expect_value(t, bytes, bytes0)
}

@(test)
heap_reuses_freed_block :: proc(t: ^testing.T) {
	ram: [4096]u8
	h: heap.Heap
	heap.init(&h, ram[:])
	a := heap.alloc(&h, 64, 16)
	_ = heap.alloc(&h, 64, 16)
	heap.free(&h, a)
	testing.expect_value(t, heap.alloc(&h, 64, 16), a)
}

@(test)
heap_alignment :: proc(t: ^testing.T) {
	ram: [8192]u8
	h: heap.Heap
	heap.init(&h, ram[:])
	for align in ([]int{16, 64, 256, 1024}) {
		p := heap.alloc(&h, 10, align)
		testing.expect(t, p != nil)
		testing.expectf(t, uintptr(p) % uintptr(align) == 0, "aligned to %d", align)
	}
}

@(test)
heap_refuses_too_big :: proc(t: ^testing.T) {
	ram: [1024]u8
	h: heap.Heap
	heap.init(&h, ram[:])
	testing.expect(t, heap.alloc(&h, 2048, 16) == nil)
	testing.expect(t, heap.alloc(&h, max(int) - 8, 16) == nil, "a huge size must not wrap around")
	testing.expect(t, heap.alloc(&h, -1, 16) == nil)
	testing.expect(t, !heap.grow(&h, 100), "a fixed heap can't grow")
}

@(test)
heap_extend_in_place :: proc(t: ^testing.T) {
	ram: [4096]u8
	h: heap.Heap
	heap.init(&h, ram[:])
	a := heap.alloc(&h, 32, 16)
	testing.expect(t, heap.extend(&h, a, 500), "free memory follows: grows in place")
	testing.expect_value(t, heap.block_size(a), 500)

	b := heap.alloc(&h, 32, 16) // now right after a
	testing.expect(t, !heap.extend(&h, a, 2000), "b is in the way")
	heap.free(&h, b)
	testing.expect(t, heap.extend(&h, a, 2000), "b freed: room again")
}

// A fake sbrk over a byte array, like a program's heap growing.
fake_mem:  [64 * 1024]u8
fake_used: uint
fake_sbrk :: proc "contextless" (n: uint) -> rawptr {
	if fake_used + n > len(fake_mem) { return nil }
	p := rawptr(uintptr(&fake_mem[0]) + uintptr(fake_used)) // the current end
	fake_used += n
	return p
}

@(test)
heap_grows_with_sbrk :: proc(t: ^testing.T) {
	fake_used = 0
	h := heap.Heap{grow = fake_sbrk}
	testing.expect(t, heap.alloc(&h, 100, 16) == nil, "starts empty")

	p := heap.alloc_or_grow(&h, 100, 16)
	testing.expect(t, p != nil)
	testing.expect_value(t, fake_used, uint(heap.GROW_MIN))

	q := heap.alloc_or_grow(&h, 20_000, 16) // more than what's left: grows again
	testing.expect(t, q != nil)
	testing.expect(t, heap.alloc_or_grow(&h, 1 << 20, 16) == nil, "sbrk refuses past its limit")
}

// release: called only for frees of at least a page, never over the header of
// the free block the memory ends up in (the free list must stay readable).
released_lo, released_n, release_calls: int

@(test)
heap_release_skips_headers :: proc(t: ^testing.T) {
	ram: [64 * 1024]u8
	h: heap.Heap
	heap.init(&h, ram[:])
	h.release = proc "contextless" (addr: uintptr, n: uint) {
		released_lo, released_n = int(addr), int(n)
		release_calls += 1
	}
	release_calls = 0

	small := heap.alloc(&h, 100, 16)
	big   := heap.alloc(&h, 32 * 1024, 16)
	heap.free(&h, small) // too small to hold a page: no call
	testing.expect_value(t, release_calls, 0)

	heap.free(&h, big) // merges with small's hole before it: that block's header is at ram[0]
	testing.expect_value(t, release_calls, 1)
	first := uintptr(h.free_list)
	testing.expect(t, uintptr(released_lo) >= first + size_of(heap.Free_Block), "the header stays")
	testing.expect(t, uintptr(released_lo) + uintptr(released_n) <= uintptr(&ram[0]) + len(ram), "inside the heap")
	testing.expect(t, h.free_list.next == nil, "everything merged into one block")
}

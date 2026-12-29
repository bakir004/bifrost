package tests

// Host tests for the pure packages in lib/. They run on the Mac, not in QEMU:
//     make test
// Each test gets plain memory (a byte array) instead of RAM or a disk.

import "core:testing"
import "lib:elf"
import "lib:fs"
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

// ---- elf --------------------------------------------------------------------

LO   :: u64(0x1_0000_0000)
HI   :: LO + 0x80000
PAGE :: u64(4096)

// A minimal valid program: a header, one program header, one code segment.
Test_Image :: struct #packed {
	header:  elf.Header,
	segment: elf.Segment,
	code:    [16]u8,
}

make_image :: proc() -> Test_Image {
	img: Test_Image
	img.header.ident = {0x7f, 'E', 'L', 'F', 2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0}
	img.header.type = elf.ET_EXEC
	img.header.machine = elf.EM_AARCH64
	img.header.entry = LO
	img.header.phoff = size_of(elf.Header)
	img.header.phentsize = size_of(elf.Segment)
	img.header.phnum = 1
	img.segment = {type = elf.PT_LOAD, flags = elf.PF_R | elf.PF_X, offset = u64(offset_of(Test_Image, code)),
	               vaddr = LO, filesz = 16, memsz = 16}
	return img
}

check :: proc(img: ^Test_Image) -> string {
	_, err := elf.check(([^]u8)(img)[:size_of(Test_Image)], LO, HI, PAGE)
	return err
}

@(test)
elf_accepts_valid :: proc(t: ^testing.T) {
	img := make_image()
	info, err := elf.check(([^]u8)(&img)[:size_of(Test_Image)], LO, HI, PAGE)
	testing.expect_value(t, err, "")
	testing.expect_value(t, info.entry, uintptr(LO))
	testing.expect_value(t, info.brk, uintptr(LO + PAGE))
}

@(test)
elf_rejects_bad_files :: proc(t: ^testing.T) {
	cases := []struct { name: string, change: proc(img: ^Test_Image) } {
		{"bad magic",          proc(i: ^Test_Image) { i.header.ident[1] = 'X' }},
		{"wrong machine",      proc(i: ^Test_Image) { i.header.machine = 62 }}, // x86-64
		{"segment past file",  proc(i: ^Test_Image) { i.segment.filesz = 1 << 20; i.segment.memsz = 1 << 20 }},
		{"offset overflows",   proc(i: ^Test_Image) { i.segment.offset = max(u64) - 4 }},
		{"below the range",    proc(i: ^Test_Image) { i.segment.vaddr = LO - PAGE; i.header.entry = LO - PAGE }},
		{"into the stack",     proc(i: ^Test_Image) { i.segment.memsz = HI }},
		{"vaddr wraps",        proc(i: ^Test_Image) { i.segment.vaddr = max(u64) &~ (PAGE - 1) }},
		{"writable + exec",    proc(i: ^Test_Image) { i.segment.flags |= elf.PF_W }},
		{"not page aligned",   proc(i: ^Test_Image) { i.segment.vaddr = LO + 8; i.header.entry = LO + 8 }},
		{"entry not in code",  proc(i: ^Test_Image) { i.header.entry = LO + PAGE }},
		{"entry in data",      proc(i: ^Test_Image) { i.segment.flags = elf.PF_R | elf.PF_W }},
		{"too many headers",   proc(i: ^Test_Image) { i.header.phnum = 1000 }},
		{"filesz > memsz",     proc(i: ^Test_Image) { i.segment.memsz = 8 }},
	}
	for c in cases {
		img := make_image()
		c.change(&img)
		testing.expectf(t, check(&img) != "", "%s: should be rejected", c.name)
	}
	short := make_image()
	_, err := elf.check(([^]u8)(&short)[:10], LO, HI, PAGE)
	testing.expect(t, err != "", "a truncated file is rejected")
}

// ---- fs (the on-disk layout) -------------------------------------------------

@(test)
fs_layout_32mb :: proc(t: ^testing.T) {
	sb, ok := fs.layout(8192) // 32 MB
	testing.expect(t, ok)
	testing.expect_value(t, sb.inode_count, 2048)       // one per 16 KB
	testing.expect_value(t, sb.inode_bitmap, 1)
	testing.expect_value(t, sb.block_bitmap, 2)
	testing.expect_value(t, sb.inode_table, 3)
	testing.expect_value(t, sb.inode_table_blocks, 32)  // 2048 / 64
	testing.expect_value(t, sb.data_start, 35)
	_, tiny_ok := fs.layout(3)
	testing.expect(t, !tiny_ok, "3 blocks can't hold the metadata")
}

@(test)
fs_format_a_small_disk :: proc(t: ^testing.T) {
	// "Format" a 100-block disk in memory, then read it back the way a kernel would.
	disk := make([]u8, 100 * fs.BLOCK_SIZE)
	defer delete(disk)
	sb, ok := fs.layout(100)
	testing.expect(t, ok)
	for n in 0 ..< fs.format_block_count(sb) {
		fs.format_block(sb, n, disk[n * fs.BLOCK_SIZE:][:fs.BLOCK_SIZE])
	}
	block :: proc(disk: []u8, n: u32) -> []u8 { return disk[n * fs.BLOCK_SIZE:][:fs.BLOCK_SIZE] }

	back, back_ok := fs.read_superblock(block(disk, 0))
	testing.expect(t, back_ok)
	testing.expect_value(t, back, sb)

	bb := block(disk, sb.block_bitmap)
	testing.expect(t, fs.get_bit(bb, sb.data_start), "the root folder's block is used")
	testing.expect(t, !fs.get_bit(bb, sb.data_start + 1), "the next one is free")
	testing.expect(t, fs.get_bit(bb, 100), "past the end of the disk counts as used")

	ib := block(disk, sb.inode_bitmap)
	testing.expect(t, fs.get_bit(ib, 0) && fs.get_bit(ib, fs.ROOT_INODE))
	testing.expect(t, !fs.get_bit(ib, 2))

	root := (^fs.Inode)(&block(disk, sb.inode_table)[fs.ROOT_INODE * fs.INODE_SIZE])^
	testing.expect_value(t, root.type, fs.Inode_Type.Dir)
	testing.expect_value(t, root.direct[0], sb.data_start)

	entries := ([^]fs.Dir_Entry)(raw_data(block(disk, root.direct[0])))
	testing.expect_value(t, entries[0].inode, fs.ROOT_INODE)
	testing.expect_value(t, string(entries[1].name[:2]), "..")
	testing.expect_value(t, entries[2].inode, fs.NO_INODE)
}

@(test)
fs_pointer_path_boundaries :: proc(t: ^testing.T) {
	// The edges between the levels: where off-by-one bugs live.
	cases := [?]struct { i: u32, depth: int, a, b: u32 }{
		{0, 0, 0, 0}, {9, 0, 9, 0},                 // the last direct pointer
		{10, 1, 0, 0}, {1033, 1, 1023, 0},          // the first and last of single
		{1034, 2, 0, 0}, {1034 + 1023, 2, 0, 1023}, // the double's first pointer block
		{1034 + 1024, 2, 1, 0},                     // ...and its second
		{fs.MAX_FILE_BLOCKS - 1, 2, 1023, 1023},    // the very last block
	}
	for c in cases {
		p, ok := fs.pointer_path(c.i)
		testing.expectf(t, ok && p.depth == c.depth && p.slot == {c.a, c.b}, "block %d: got %v", c.i, p)
	}
	_, ok := fs.pointer_path(fs.MAX_FILE_BLOCKS)
	testing.expect(t, !ok, "one past the largest file")
}

@(test)
fs_names :: proc(t: ^testing.T) {
	testing.expect(t, fs.name_ok("notes.txt"))
	testing.expect(t, !fs.name_ok(""))
	testing.expect(t, !fs.name_ok("a/b"))
	testing.expect(t, !fs.name_ok(".."))
	long := "0123456789012345678901234567890123456789012345678901234567890" // 61
	testing.expect(t, !fs.name_ok(long))
	testing.expect(t, fs.name_ok(long[:60]))
}

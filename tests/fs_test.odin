package tests

// Host tests for lib/fs, copied from the original: the on-disk layout,
// formatting, the pointer path through a file's blocks, and names.

import "core:testing"
import "lib:fs"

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

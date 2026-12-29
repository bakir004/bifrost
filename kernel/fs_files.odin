package kernel

import "base:intrinsics"
import "kernel:drivers/disk"
import "lib:fs"

// =============================================================================
// The file system, part 1: blocks, inodes and the bytes of a file.
//
//   mount            read the superblock: is there a file system, and where is everything
//   alloc_block      take a free block (block bitmap), zeroed
//   alloc_inode      take a free inode (inode bitmap)
//   read/write_inode inode n is at block inode_table + n/64, byte (n%64)*64
//   block_of         THE TRANSLATION: file block i -> disk block, through the
//                    inode's direct / single / double pointers (lib/fs
//                    pointer_path), allocating missing blocks if asked
//   file_read/write  any bytes at any offset: split into blocks, copy the parts
//   file_truncate    give all of a file's blocks back
//
// Folders and paths are in fs_dirs.odin, the system calls in fs_syscalls.odin.
// The disk layout itself (the structs, the math) is lib/fs.
// =============================================================================

fs_mounted: bool
fs_sb:      fs.Superblock

// Look for a file system on the disk. Called at boot, and again after a raw
// disk write (format) may have changed everything.
fs_mount :: proc "contextless" () -> bool {
	cache_forget()
	fs_mounted = false
	if !disk.present() { return false }
	b, err := bread(0)
	if err != nil { return false }
	sb, ok := fs.read_superblock(b)
	// Don't trust it blindly: it must fit on this disk.
	if !ok || u64(sb.block_count) > disk.blocks || sb.data_start >= sb.block_count { return false }
	fs_sb, fs_mounted = sb, true
	return true
}

// ---- The bitmaps ---------------------------------------------------------------

// Find a 0 bit among the `count` bits of the bitmap starting at block `first`,
// set it, and write that bitmap block back. Returns the bit's number.
@(private="file")
take_bit :: proc "contextless" (first, blocks, count: u32) -> (n: u32, ok: bool, err: fs.Error) {
	for bb in 0 ..< blocks {
		b := bread(first + bb) or_return
		for byte_i in 0 ..< u32(fs.BLOCK_SIZE) {
			if b[byte_i] == 0xff { continue } // all 8 taken: skip them at once
			for bit in u32(0) ..< 8 {
				if b[byte_i] & (1 << bit) != 0 { continue }
				n = bb * fs.BITS_PER_BLOCK + byte_i * 8 + bit
				if n >= count { return 0, false, nil }
				b[byte_i] |= 1 << bit
				return n, true, bwrite(first + bb)
			}
		}
	}
	return 0, false, nil
}

@(private="file")
clear_bit :: proc "contextless" (first, n: u32) -> fs.Error {
	blk := first + n / fs.BITS_PER_BLOCK
	b := bread(blk) or_return
	i := n % fs.BITS_PER_BLOCK
	b[i / 8] &~= 1 << (i % 8)
	return bwrite(blk)
}

// A free data block, filled with zeros (on the disk too): a new pointer block
// must read as "no pointers", a new folder block as "no entries".
alloc_block :: proc "contextless" () -> (n: u32, err: fs.Error) {
	got: bool
	n, got = take_bit(fs_sb.block_bitmap, fs_sb.block_bitmap_blocks, fs_sb.block_count) or_return
	if !got { return 0, .Disk_Full }
	bzero(n)
	return n, bwrite(n)
}

free_block :: proc "contextless" (n: u32) -> fs.Error {
	if !data_block_ok(n) { return .Corrupt }
	return clear_bit(fs_sb.block_bitmap, n)
}

alloc_inode :: proc "contextless" () -> (n: u32, err: fs.Error) {
	got: bool
	n, got = take_bit(fs_sb.inode_bitmap, fs_sb.inode_bitmap_blocks, fs_sb.inode_count) or_return
	return n, nil if got else .No_Inodes
}

free_inode :: proc "contextless" (n: u32) -> fs.Error {
	empty: fs.Inode
	write_inode(n, &empty) or_return
	return clear_bit(fs_sb.inode_bitmap, n)
}

// A block number read from the disk is checked before it's followed, the way
// a pointer from a program is: a damaged disk mustn't send us outside it, or
// into the bitmaps and the inode table.
data_block_ok :: proc "contextless" (n: u32) -> bool { return n >= fs_sb.data_start && n < fs_sb.block_count }

// ---- Inodes ---------------------------------------------------------------------

@(private="file")
inode_place :: proc "contextless" (n: u32) -> (block: u32, offset: int, err: fs.Error) {
	if n == fs.NO_INODE || n >= fs_sb.inode_count { return 0, 0, .Corrupt }
	return fs_sb.inode_table + n / fs.INODES_PER_BLOCK, int(n % fs.INODES_PER_BLOCK) * fs.INODE_SIZE, nil
}

read_inode :: proc "contextless" (n: u32) -> (ino: fs.Inode, err: fs.Error) {
	blk, off := inode_place(n) or_return
	b := bread(blk) or_return
	intrinsics.mem_copy_non_overlapping(&ino, &b[off], size_of(fs.Inode))
	return ino, nil
}

write_inode :: proc "contextless" (n: u32, ino: ^fs.Inode) -> fs.Error {
	blk, off := inode_place(n) or_return
	b := bread(blk) or_return
	intrinsics.mem_copy_non_overlapping(&b[off], ino, size_of(fs.Inode))
	return bwrite(blk)
}

// ---- The translation: file block -> disk block ------------------------------------

// Which disk block holds block i of the file (bytes i*4096 ..< (i+1)*4096).
// 0 = none: a hole, which reads as zeros.
//
// allocate: create what's missing on the way (the data block, and any pointer
// block above it), like heap_grow creates a missing L3 table. The caller then
// writes `ino` back: its pointers may have changed.
block_of :: proc "contextless" (ino: ^fs.Inode, i: u32, allocate: bool) -> (blk: u32, err: fs.Error) {
	path, ok := fs.pointer_path(i)
	if !ok { return 0, .Too_Big }

	// Step 1: the pointer inside the inode.
	top: ^u32
	switch path.depth {
	case 0: top = &ino.direct[path.slot[0]]
	case 1: top = &ino.single
	case:   top = &ino.double
	}
	if top^ == 0 {
		if !allocate { return 0, nil }
		top^ = alloc_block() or_return
	}
	blk = top^

	// Step 2: down through the pointer blocks, one per level.
	for level in 0 ..< path.depth {
		if !data_block_ok(blk) { return 0, .Corrupt }
		next := read_u32(blk, path.slot[level]) or_return
		if next == 0 {
			if !allocate { return 0, nil }
			next = alloc_block() or_return
			write_u32(blk, path.slot[level], next) or_return
		}
		blk = next
	}
	if !data_block_ok(blk) { return 0, .Corrupt }
	return blk, nil
}

// ---- Bytes ------------------------------------------------------------------------

// Copy up to len(dst) bytes of the file, from byte `offset`, into dst. Returns
// how many: fewer at the end of the file, 0 past it.
file_read :: proc "contextless" (ino: ^fs.Inode, offset: u64, dst: []u8) -> (n: int, err: fs.Error) {
	if offset >= ino.size { return 0, nil }
	want := int(min(u64(len(dst)), ino.size - offset))
	for n < want {
		pos := offset + u64(n)
		inside := int(pos % fs.BLOCK_SIZE) // where in its block
		chunk := min(fs.BLOCK_SIZE - inside, want - n)
		blk := block_of(ino, u32(pos / fs.BLOCK_SIZE), false) or_return
		if blk == 0 {
			for k in 0 ..< chunk { dst[n + k] = 0 } // a hole
		} else {
			b := bread(blk) or_return
			copy(dst[n:n + chunk], b[inside:inside + chunk])
		}
		n += chunk
	}
	return n, nil
}

// Write src at byte `offset` of file `num` (its inode is `ino`), growing it as
// needed. Each block is read, changed and written back (read-modify-write),
// unless src covers the whole block. Writes the inode back at the end, even
// after an error: blocks taken so far must stay recorded, or they'd be lost.
file_write :: proc "contextless" (num: u32, ino: ^fs.Inode, offset: u64, src: []u8) -> (n: int, err: fs.Error) {
	if offset + u64(len(src)) > fs.MAX_FILE_SIZE { return 0, .Too_Big }
	defer {
		if end := offset + u64(n); end > ino.size { ino.size = end }
		if e := write_inode(num, ino); err == nil { err = e }
	}
	for n < len(src) {
		pos := offset + u64(n)
		inside := int(pos % fs.BLOCK_SIZE)
		chunk := min(fs.BLOCK_SIZE - inside, len(src) - n)
		blk := block_of(ino, u32(pos / fs.BLOCK_SIZE), true) or_return
		b := bread(blk) or_return // a new block is already zeros (alloc_block)
		copy(b[inside:inside + chunk], src[n:n + chunk])
		bwrite(blk) or_return
		n += chunk
	}
	return n, nil
}

// Give back every block of the file: data blocks and pointer blocks. The
// file is then empty (size 0, no pointers); the caller writes the inode.
file_truncate :: proc "contextless" (ino: ^fs.Inode) -> fs.Error {
	for &d in ino.direct {
		if d != 0 { free_block(d) or_return; d = 0 }
	}
	if ino.single != 0 {
		free_pointer_block(ino.single, 1) or_return
		ino.single = 0
	}
	if ino.double != 0 {
		free_pointer_block(ino.double, 2) or_return
		ino.double = 0
	}
	ino.size = 0
	return nil
}

// Free a pointer block and everything under it. depth 1: its entries are data
// blocks; depth 2: its entries are pointer blocks (of depth 1).
@(private="file")
free_pointer_block :: proc "contextless" (blk: u32, depth: int) -> fs.Error {
	if !data_block_ok(blk) { return .Corrupt }
	for i in u32(0) ..< fs.POINTERS_PER_BLOCK {
		// Read the entry each time instead of keeping the block: freeing
		// below may use the cache. A cache hit costs nothing.
		e := read_u32(blk, i) or_return
		if e == 0 { continue }
		if depth == 2 { free_pointer_block(e, 1) or_return } else { free_block(e) or_return }
	}
	return free_block(blk)
}

// How many blocks and inodes are free: for the fs diagnostic.
fs_free_counts :: proc "contextless" () -> (blocks, inodes: u32) {
	count :: proc "contextless" (first, nblocks, limit: u32) -> (free: u32) {
		for n in u32(0) ..< limit {
			b, err := bread(first + n / fs.BITS_PER_BLOCK)
			if err != nil { return }
			if !fs.get_bit(b, n % fs.BITS_PER_BLOCK) { free += 1 }
		}
		return
	}
	return count(fs_sb.block_bitmap, fs_sb.block_bitmap_blocks, fs_sb.block_count),
	       count(fs_sb.inode_bitmap, fs_sb.inode_bitmap_blocks, fs_sb.inode_count)
}

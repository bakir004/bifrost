package kernel

import "base:intrinsics"
import "kernel:drivers/disk"
import "lib:fs"

// =============================================================================
// The block cache: the last 16 disk blocks the file system used, kept in RAM.
// Reading a file 10 bytes at a time would otherwise read the same 4 KB block
// from the disk again and again; walking a path reads the same folder and
// inode blocks every time.
//
// WRITE-THROUGH: a change is written to the disk at once (bwrite), so the
// disk is never behind the cache and a crash loses at most the operation in
// progress. (Real kernels wait and write later, for speed; that's why they
// need journals.)
//
// Everything here runs inside system calls, with IRQs masked, on one core:
// nothing else can use the cache halfway through.
//
// A slice from bread stays valid until the cache needs a slot for a block it
// doesn't have: the least recently used one is reused. The file system code
// never holds more than a few blocks at once, all of them recently used, so
// with 16 slots the one it holds is never the one reused.
// =============================================================================

CACHE_SLOTS :: 16

// The blocks themselves: in .bss, where virtual == physical, because the disk
// copies them by physical address (DMA).
@(private="file") cache_data: [CACHE_SLOTS][fs.BLOCK_SIZE]u8
@(private="file") cache_block: [CACHE_SLOTS]u32  // which disk block each slot holds
@(private="file") cache_valid: [CACHE_SLOTS]bool
@(private="file") cache_used:  [CACHE_SLOTS]u64  // when it was last used, for picking one to reuse
@(private="file") cache_clock: u64
cache_hits, cache_misses: u64 // how often bread found the block already here, or had to read the disk

// Block n's bytes: from the cache, or read from the disk into it.
bread :: proc "contextless" (n: u32) -> (data: []u8, err: fs.Error) {
	if s := find_slot(n); s >= 0 { cache_hits += 1; return touch(s), nil }
	cache_misses += 1
	s := victim()
	cache_valid[s] = false
	if !disk.read_block(u64(n), cache_data[s][:]) { return nil, .Disk_Error }
	cache_block[s], cache_valid[s] = n, true
	return touch(s), nil
}

// A slot for block n with all zeros in it, WITHOUT reading the disk: for a
// block that's about to be written whole (a newly allocated one). bwrite it.
bzero :: proc "contextless" (n: u32) -> []u8 {
	s := find_slot(n)
	if s < 0 { s = victim() }
	cache_data[s] = {}
	cache_block[s], cache_valid[s] = n, true
	return touch(s)
}

// Write block n's cached bytes back to the disk. The caller changed them
// through the slice bread or bzero gave it.
bwrite :: proc "contextless" (n: u32) -> fs.Error {
	s := find_slot(n)
	if s < 0 { return .Corrupt } // not cached: a bug in the caller
	return nil if disk.write_block(u64(n), cache_data[s][:]) else .Disk_Error
}

// Forget everything: the disk was changed behind the cache's back (the
// format syscall writes its blocks straight to the disk).
cache_forget :: proc "contextless" () { cache_valid = {} }

// The u32 at entry i of block n: a pointer block's i-th block number.
read_u32 :: proc "contextless" (n: u32, i: u32) -> (v: u32, err: fs.Error) {
	b := bread(n) or_return
	return intrinsics.unaligned_load((^u32)(&b[i * 4])), nil
}

write_u32 :: proc "contextless" (n: u32, i: u32, v: u32) -> fs.Error {
	b := bread(n) or_return
	intrinsics.unaligned_store((^u32)(&b[i * 4]), v)
	return bwrite(n)
}

@(private="file")
find_slot :: proc "contextless" (n: u32) -> int {
	for s in 0 ..< CACHE_SLOTS { if cache_valid[s] && cache_block[s] == n { return s } }
	return -1
}

// The slot to reuse: an empty one, or the least recently used.
@(private="file")
victim :: proc "contextless" () -> int {
	best := 0
	for s in 0 ..< CACHE_SLOTS {
		if !cache_valid[s] { return s }
		if cache_used[s] < cache_used[best] { best = s }
	}
	return best
}

@(private="file")
touch :: proc "contextless" (s: int) -> []u8 {
	cache_clock += 1
	cache_used[s] = cache_clock
	return cache_data[s][:]
}

package fs

// =============================================================================
// BFFS, the Bifrost file system: what it looks like ON THE DISK. Pure layout
// and math, no disk access: the format program uses it to write an empty file
// system, the kernel will use it to read and change one, and the host tests
// check it on the Mac.
//
// The disk is an array of 4 KB blocks:
//
//   block 0                 superblock: the magic number, and where each part starts
//   inode bitmap            1 bit per inode:  used / free
//   block bitmap            1 bit per block:  used / free
//   inode table             the inodes, 64 to a block; inode N is entry N
//   data blocks             file contents, folder contents, pointer blocks
//
// An inode is a file or a folder WITHOUT its name: its type, size, and which
// blocks hold its bytes (like a page table: entry i says where byte
// i*4096..i*4096+4095 of the file is). A folder is a file whose bytes are
// Dir_Entries: (name, inode number). So names live in folders only.
//
// All numbers on disk are little-endian (as aarch64 and the Mac store them).
// =============================================================================

BLOCK_SIZE :: 4096
MAGIC      :: 0x5346_4642 // the bytes "BFFS" at the start of block 0
VERSION    :: 1

INODE_SIZE         :: 64
INODES_PER_BLOCK   :: BLOCK_SIZE / INODE_SIZE // 64
DIRECT_BLOCKS      :: 10                      // the first 40 KB of a file
POINTERS_PER_BLOCK :: BLOCK_SIZE / 4          // 1024 block numbers fit in one block
BITS_PER_BLOCK     :: BLOCK_SIZE * 8          // one bitmap block covers 32768 things
BYTES_PER_INODE    :: 16 * 1024               // one inode per 16 KB of disk (as ext2 does)

NAME_MAX          :: 60
DIR_ENTRY_SIZE    :: 64
ENTRIES_PER_BLOCK :: BLOCK_SIZE / DIR_ENTRY_SIZE // 64

NO_INODE   :: 0 // inode 0 is never used: a Dir_Entry with inode 0 is an empty slot
ROOT_INODE :: 1 // the folder "/"

// Block 0. Every other part's position is written here, so a reader needs no
// formula: it reads this first.
Superblock :: struct {
	magic:               u32,
	version:             u32,
	block_count:         u32, // the whole disk
	inode_count:         u32,
	inode_bitmap:        u32, // first block of each part, and how many blocks it has
	inode_bitmap_blocks: u32,
	block_bitmap:        u32,
	block_bitmap_blocks: u32,
	inode_table:         u32,
	inode_table_blocks:  u32,
	data_start:          u32, // the first data block
}

Inode_Type :: enum u16 { Free = 0, File = 1, Dir = 2 }

Inode :: struct {
	type:   Inode_Type,
	links:  u16,                // how many folder entries point here (0: it can be freed)
	_:      u32,
	size:   u64,                // in bytes
	direct: [DIRECT_BLOCKS]u32, // blocks of bytes 0 .. 40 KB; 0 = none yet
	single: u32,                // a block of 1024 more block numbers (the next 4 MB)
	double: u32,                // a block of 1024 blocks of 1024 (the next 4 GB)
}
#assert(size_of(Inode) == INODE_SIZE)

Dir_Entry :: struct {
	inode: u32,            // NO_INODE: this slot is free
	name:  [NAME_MAX]u8,   // not 0-terminated if it's exactly 60 bytes long
}
#assert(size_of(Dir_Entry) == DIR_ENTRY_SIZE)

// Where everything goes on a disk of `block_count` blocks. false if the disk
// is too small to hold even the empty file system.
layout :: proc "contextless" (block_count: u32) -> (sb: Superblock, ok: bool) {
	div_up :: proc "contextless" (a, b: u64) -> u32 { return u32((a + b - 1) / b) }

	disk_bytes := u64(block_count) * BLOCK_SIZE
	inodes := div_up(disk_bytes, BYTES_PER_INODE) // then round up to whole table blocks
	inodes = max(div_up(u64(inodes), INODES_PER_BLOCK), 1) * INODES_PER_BLOCK

	sb = {
		magic       = MAGIC,
		version     = VERSION,
		block_count = block_count,
		inode_count = inodes,
	}
	sb.inode_bitmap        = 1
	sb.inode_bitmap_blocks = div_up(u64(inodes), BITS_PER_BLOCK)
	sb.block_bitmap        = sb.inode_bitmap + sb.inode_bitmap_blocks
	sb.block_bitmap_blocks = div_up(u64(block_count), BITS_PER_BLOCK)
	sb.inode_table         = sb.block_bitmap + sb.block_bitmap_blocks
	sb.inode_table_blocks  = inodes / INODES_PER_BLOCK
	sb.data_start          = sb.inode_table + sb.inode_table_blocks
	return sb, sb.data_start < block_count // room for the root folder's block
}

// A freshly formatted disk changes only blocks 0 ..= data_start (everything
// up to and including the root folder's one block). The data blocks after it
// stay as they were: the block bitmap says they're free, so nobody reads them.
format_block_count :: proc "contextless" (sb: Superblock) -> u32 { return sb.data_start + 1 }

// What block `n` of a freshly formatted disk holds (n < format_block_count):
// fills `buf` (one block) in.
format_block :: proc "contextless" (sb: Superblock, n: u32, buf: []u8) {
	for &b in buf[:BLOCK_SIZE] { b = 0 }

	switch {
	case n == 0:
		bytes := transmute([size_of(Superblock)]u8)sb
		copy(buf, bytes[:])

	case n >= sb.inode_bitmap && n < sb.inode_bitmap + sb.inode_bitmap_blocks:
		// Used: inode 0 (never handed out) and the root. Also every bit past the
		// last inode, so the last bitmap block's leftover bits are never "free".
		first := (n - sb.inode_bitmap) * BITS_PER_BLOCK
		for i in u32(0) ..< u32(BITS_PER_BLOCK) {
			inode := first + i
			if inode <= ROOT_INODE || inode >= sb.inode_count { set_bit(buf, i) }
		}

	case n >= sb.block_bitmap && n < sb.block_bitmap + sb.block_bitmap_blocks:
		// Used: everything up to the root folder's block, and every bit past
		// the end of the disk.
		first := (n - sb.block_bitmap) * BITS_PER_BLOCK
		for i in u32(0) ..< u32(BITS_PER_BLOCK) {
			block := first + i
			if block <= sb.data_start || block >= sb.block_count { set_bit(buf, i) }
		}

	case n == sb.inode_table:
		// The table's first block holds inodes 0..63. Only the root is in use:
		// a folder, linked from its own "." and "..", with its entries in the
		// first data block.
		root := Inode{
			type  = .Dir,
			links = 2,
			size  = 2 * DIR_ENTRY_SIZE,
		}
		root.direct[0] = sb.data_start
		bytes := transmute([size_of(Inode)]u8)root
		copy(buf[ROOT_INODE * INODE_SIZE:], bytes[:])

	case n == sb.data_start:
		// The root folder's contents: "." (itself) and ".." (its parent: the
		// root is its own parent).
		write_entry(buf, 0, ".", ROOT_INODE)
		write_entry(buf, 1, "..", ROOT_INODE)
	}
	// Anything else (the rest of the inode table) stays zeros: Free inodes.
}

// Entry `slot` of a folder block: `name` -> `inode`.
write_entry :: proc "contextless" (buf: []u8, slot: int, name: string, inode: u32) {
	e: Dir_Entry
	e.inode = inode
	copy(e.name[:], name)
	bytes := transmute([size_of(Dir_Entry)]u8)e
	copy(buf[slot * DIR_ENTRY_SIZE:], bytes[:])
}

// The superblock at the start of block 0, and whether it's a BFFS one.
read_superblock :: proc "contextless" (block0: []u8) -> (sb: Superblock, ok: bool) {
	bytes: [size_of(Superblock)]u8
	copy(bytes[:], block0)
	sb = transmute(Superblock)bytes
	return sb, sb.magic == MAGIC && sb.version == VERSION
}

// Bit `i` of a bitmap: bit 0 is the lowest bit of byte 0.
set_bit :: proc "contextless" (bitmap: []u8, i: u32) { bitmap[i / 8] |= 1 << (i % 8) }
get_bit :: proc "contextless" (bitmap: []u8, i: u32) -> bool { return bitmap[i / 8] & (1 << (i % 8)) != 0 }

// ---- Finding a file's blocks: the file's "page-table walk" -------------------
//
// File block i (= byte offset / 4096) is named by one of the inode's pointers,
// directly or through pointer blocks (each a block of 1024 block numbers):
//
//   i < 10              direct[i]                              depth 0
//   i < 10 + 1024       single -> [i - 10]                     depth 1
//   i < 10+1024+1024^2  double -> [j / 1024] -> [j % 1024]     depth 2  (j = i - 1034)
//
// pointer_path only does that arithmetic (like splitting a virtual address
// into its L1/L2/L3 indexes); the kernel then follows it on the disk.

MAX_FILE_BLOCKS :: DIRECT_BLOCKS + POINTERS_PER_BLOCK + POINTERS_PER_BLOCK * POINTERS_PER_BLOCK
MAX_FILE_SIZE   :: u64(MAX_FILE_BLOCKS) * BLOCK_SIZE // about 4 GB

Pointer_Path :: struct {
	depth: int,    // 0: direct[slot[0]]; 1: single, then slot[0]; 2: double, then slot[0], slot[1]
	slot:  [2]u32, // the index to take at each step
}

pointer_path :: proc "contextless" (i: u32) -> (p: Pointer_Path, ok: bool) {
	i := i
	if i < DIRECT_BLOCKS { return {0, {i, 0}}, true }
	i -= DIRECT_BLOCKS
	if i < POINTERS_PER_BLOCK { return {1, {i, 0}}, true }
	i -= POINTERS_PER_BLOCK
	if i < POINTERS_PER_BLOCK * POINTERS_PER_BLOCK {
		return {2, {i / POINTERS_PER_BLOCK, i % POINTERS_PER_BLOCK}}, true
	}
	return {}, false // past the largest file
}

// ---- What the kernel and programs agree on ----------------------------------

// Why a file system call failed. The kernel returns -code (like Linux's
// -errno), so a program can say WHY, not just "it failed".
Error :: enum u32 {
	None = 0,
	Refused,        // a bad argument: a pointer that isn't the program's, a bad fd, ...
	No_File_System, // the disk isn't formatted (run format)
	Not_Found,
	Exists,
	Not_A_Folder,   // a path goes through a file as if it were a folder
	Is_A_Folder,    // read/write on a folder, or rm on a folder that isn't empty...
	Not_Empty,
	Bad_Name,       // empty, too long (60), "/" in it, or "." / ".."
	Disk_Full,
	No_Inodes,      // every inode is in use
	Too_Big,        // past the largest file (about 4 GB)
	Too_Many_Open,  // this program has 16 files open already
	Busy,           // rm of a file some program has open
	Disk_Error,
	Corrupt,        // the disk holds something impossible (a block number past the end, ...)
}

error_text :: proc "contextless" (e: Error) -> string {
	switch e {
	case .None:           return "ok"
	case .Refused:        return "refused"
	case .No_File_System: return "the disk has no file system (run /bin/format)"
	case .Not_Found:      return "not found"
	case .Exists:         return "already exists"
	case .Not_A_Folder:   return "not a folder"
	case .Is_A_Folder:    return "is a folder"
	case .Not_Empty:      return "the folder isn't empty"
	case .Bad_Name:       return "bad name (1 to 60 characters, no '/')"
	case .Disk_Full:      return "the disk is full"
	case .No_Inodes:      return "no free inodes (too many files)"
	case .Too_Big:        return "too big"
	case .Too_Many_Open:  return "too many open files"
	case .Busy:           return "a program has it open"
	case .Disk_Error:     return "the disk reported an error"
	case .Corrupt:        return "the file system is damaged"
	}
	return "?"
}

// open() flags
OPEN_WRITE    :: 1 // may write (without it: read only)
OPEN_CREATE   :: 2 // create the file if it doesn't exist
OPEN_TRUNCATE :: 4 // empty it first
OPEN_APPEND   :: 8 // start at the end instead of byte 0

// One folder entry, as readdir hands it to a program.
Dir_Info :: struct {
	inode:    u32,
	type:     Inode_Type,
	_:        u16,
	size:     u64,
	name_len: u32,
	name:     [NAME_MAX]u8,
}

// Can this be a file or folder name? Not empty, at most 60 bytes, no '/' or
// 0 byte in it, and not "." or ".." (every folder has those already).
name_ok :: proc "contextless" (name: string) -> bool {
	if len(name) == 0 || len(name) > NAME_MAX || name == "." || name == ".." { return false }
	for c in transmute([]u8)name { if c == '/' || c == 0 { return false } }
	return true
}

// A Dir_Entry's name as a string (the bytes up to the first 0, or all 60).
entry_name :: proc "contextless" (e: ^Dir_Entry) -> string {
	n := 0
	for n < NAME_MAX && e.name[n] != 0 { n += 1 }
	return string(e.name[:n])
}

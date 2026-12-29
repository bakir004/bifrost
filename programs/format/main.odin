package format

import "lib:fs"
import "programs:std"

// Puts an empty Bifrost file system (BFFS, lib/fs) on the disk, like mkfs on
// Linux: a superblock, the two bitmaps, the inode table and an empty root
// folder "/". It asks first, because everything already on the disk is lost.
//
// It's an ordinary program: it writes the blocks with the raw disk system
// calls. WHAT goes in each block is decided by lib/fs, the same code the
// kernel will read the file system with.

// One block of the disk. A global, not a local: 4 KB is a quarter of this
// program's 16 KB stack.
block: [fs.BLOCK_SIZE]u8

@(export, link_name = "program_main")
main :: proc "c" () {
	n := std.disk_blocks()
	if n < 0 {
		std.printf("format: there's no disk (run with -device virtio-blk-device)\n")
		std.exit(1)
	}
	sb, ok := fs.layout(u32(n))
	if !ok {
		std.printf("format: a {}-block disk is too small for a file system\n", n)
		std.exit(1)
	}
	std.printf("Disk: {} blocks of 4 KB ({} MB).\n", n, n * fs.BLOCK_SIZE / (1024 * 1024))

	// What's on it now? Block 0 says.
	if !std.disk_read(0, block[:]) {
		std.printf("format: can't read the disk\n")
		std.exit(1)
	}
	if old, is_bffs := fs.read_superblock(block[:]); is_bffs {
		std.printf("It already holds a Bifrost file system ({} inodes). Formatting ERASES every file on it.\n", old.inode_count)
	} else {
		std.printf("It holds no Bifrost file system yet.\n")
	}

	data_blocks := n - int(sb.data_start)
	std.printf("The new file system:\n")
	std.printf("  block  0           superblock\n")
	std.printf("  block  {}           inode bitmap  ({} inodes)\n", sb.inode_bitmap, sb.inode_count)
	std.printf("  block  {}           block bitmap  ({} blocks)\n", sb.block_bitmap, sb.block_count)
	std.printf("  blocks {}..{}       inode table   (64 inodes per block)\n", sb.inode_table, sb.inode_table + sb.inode_table_blocks - 1)
	std.printf("  blocks {}..{}    data          ({} MB; the first one is the root folder)\n",
		sb.data_start, n - 1, data_blocks * fs.BLOCK_SIZE / (1024 * 1024))

	if !confirm("Format the disk? [y]es / [n]o: ") {
		std.printf("Nothing was changed.\n")
		return
	}

	// Only the metadata and the root folder's block are written: the data
	// blocks keep whatever they held, but the block bitmap now calls them
	// free, so nothing will read them before writing them.
	count := fs.format_block_count(sb)
	for i in u32(0) ..< count {
		fs.format_block(sb, i, block[:])
		if !std.disk_write(int(i), block[:]) {
			std.printf("format: writing block {} failed; the disk is half-formatted, run format again\n", i)
			std.exit(1)
		}
	}

	// Read the superblock back, as the kernel will at boot.
	if !std.disk_read(0, block[:]) {
		std.printf("format: can't read the disk back\n")
		std.exit(1)
	}
	if _, good := fs.read_superblock(block[:]); !good {
		std.printf("format: block 0 didn't keep the superblock\n")
		std.exit(1)
	}
	std.printf("Done: wrote {} blocks. The root folder / is empty, with {} blocks free.\n", count, data_blocks - 1)
}

// Ask until the answer is yes or no. The read system call puts this program
// to sleep (Blocked: no CPU at all) until a line is typed and Enter pressed.
confirm :: proc "contextless" (question: string) -> bool {
	buf: [32]u8
	for {
		std.write(question)
		got := std.read(buf[:])
		if got < 0 { return false } // the kernel refused: we can't ask, so don't format
		answer := string(buf[:got])
		if got > 0 && buf[got - 1] == '\n' { answer = string(buf[:got - 1]) }
		switch answer {
		case "y", "Y", "yes", "Yes", "YES": return true
		case "n", "N", "no", "No", "NO":    return false
		}
		std.printf("  please answer y or n\n")
	}
}

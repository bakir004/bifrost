package format

import "lib:fs"
import "lib:numfmt"
import "programs:std"

// Puts an empty Bifrost file system (BFFS, lib/fs) on the disk, like mkfs on
// Linux. It asks first, because everything already on the disk is lost.
//
// This program only describes and asks: the KERNEL writes the blocks
// (the format syscall). No program can write raw blocks, so none can go
// around the file system. The layout shown here comes from lib/fs, the same
// math the kernel formats with, so the two can't disagree.

text: [256]u8 // for numfmt.format

say :: proc "contextless" (template: string, args: ..any) {
	std.write(numfmt.format(text[:], template, ..args))
}

@(export, link_name = "program_main")
main :: proc "c" () {
	info, ok := std.disk_info()
	if !ok || info.blocks == 0 {
		say("format: there's no disk (run with -device virtio-blk-device)\n")
		std.exit(1)
	}
	n := int(info.blocks)
	sb, fits := fs.layout(u32(n))
	if !fits {
		say("format: a {}-block disk is too small for a file system\n", n)
		std.exit(1)
	}
	say("Disk: {} blocks of 4 KB ({} MB).\n", n, n * fs.BLOCK_SIZE / (1024 * 1024))
	if info.inodes != 0 {
		say("It already holds a Bifrost file system ({} inodes). Formatting ERASES every file on it.\n", info.inodes)
	} else {
		say("It holds no Bifrost file system yet.\n")
	}

	data_blocks := n - int(sb.data_start)
	say("The new file system:\n")
	say("  block  0        superblock\n")
	say("  block  {}        inode bitmap  ({} inodes)\n", sb.inode_bitmap, sb.inode_count)
	say("  block  {}        block bitmap  ({} blocks)\n", sb.block_bitmap, sb.block_count)
	say("  blocks {}..{}    inode table   (64 inodes per block)\n", sb.inode_table, sb.inode_table + sb.inode_table_blocks - 1)
	say("  blocks {}..{} data          ({} MB; the first is the root folder)\n",
		sb.data_start, n - 1, data_blocks * fs.BLOCK_SIZE / (1024 * 1024))

	if !confirm("Format the disk? [y]es / [n]o: ") {
		say("Nothing was changed.\n")
		return
	}
	written := std.format()
	if written < 0 {
		say("format: the kernel couldn't format the disk (it may be half-formatted: run format again)\n")
		std.exit(1)
	}
	say("Done: wrote {} blocks. The root folder / is empty, with {} blocks free.\n", written, data_blocks - 1)
}

// Ask until the answer is y or n: one key, no Enter needed. read_key puts
// the program to sleep until a key arrives from the terminal.
confirm :: proc "contextless" (question: string) -> bool {
	std.write(question)
	for {
		ev, ok := std.read_key()
		if !ok { std.write("(no terminal to ask in)\n"); return false } // can't ask: don't format
		switch ev.char {
		case 'y', 'Y': std.write("y\n"); return true
		case 'n', 'N': std.write("n\n"); return false
		}
	}
}

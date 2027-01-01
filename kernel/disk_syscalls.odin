package kernel

import "kernel:drivers/disk"
import "lib:abi"
import "lib:fs"

// =============================================================================
// The disk, as programs may see it: never block by block. A program can ask
// how big the disk is and whether it's formatted, and ask the KERNEL to
// format it. No syscall reads or writes a raw block: a program that could
// would go around the file system (read any file, overwrite any inode).
//
// `bounce` is where the kernel builds and reads blocks: a global, because the
// disk copies by PHYSICAL address (DMA), and globals are where virtual ==
// physical.
// =============================================================================

bounce: [disk.BLOCK_SIZE]u8

sys_disk_info :: proc "contextless" (info: u64) -> u64 {
	if !user_range_ok(info, size_of(abi.Disk_Info), write = true) { return SYS_ERROR }
	out: abi.Disk_Info
	if disk.present() {
		out.blocks = disk.blocks
		if disk.read_block(0, bounce[:]) {
			if sb, ok := fs.read_superblock(bounce[:]); ok { out.inodes = sb.inode_count }
		}
	}
	(^abi.Disk_Info)(uintptr(info))^ = out
	return 0
}

// Write an empty file system: lib/fs decides every block, the kernel writes
// them. Only blocks 0 ..= data_start change (metadata and the root folder);
// the data blocks keep their old bytes, but the block bitmap calls them free.
sys_format :: proc "contextless" () -> u64 {
	if !disk.present() { return SYS_ERROR }
	sb, ok := fs.layout(u32(disk.blocks))
	if !ok { return SYS_ERROR }
	count := fs.format_block_count(sb)
	for i in u32(0) ..< count {
		fs.format_block(sb, i, bounce[:])
		if !disk.write_block(u64(i), bounce[:]) { return SYS_ERROR }
	}
	// Read it back, as a mount will.
	if !disk.read_block(0, bounce[:]) { return SYS_ERROR }
	if _, good := fs.read_superblock(bounce[:]); !good { return SYS_ERROR }
	// The blocks went straight to the disk, around the cache: mount again,
	// which drops everything cached and reads the new superblock.
	fs_forget_open() // every open file and current folder named something on the old disk
	fs_mount()
	context = kernel_context()
	fs_report()
	if fs_mounted { print("fs: /bin: {} programs installed\n", install_programs()) }
	fs_changed() // a whole new disk
	return u64(count)
}

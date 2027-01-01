package kernel

import "kernel:drivers/disk"
import "lib:fs"

// =============================================================================
// The mounted file system: the superblock the kernel found on the disk.
// Everything else (inodes, folders, files) is read through the block cache
// (fs_cache.odin) when needed; only the superblock stays here, because every
// operation needs to know where each part of the disk starts.
// =============================================================================

fs_mounted: bool
fs_sb:      fs.Superblock

// Look for a file system on the disk. Called at boot, and again after format
// changed everything.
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

// One line about what's mounted, for the boot log and after format.
fs_report :: proc() {
	if !disk.present() { return }
	if !fs_mounted { print("fs: no Bifrost file system on the disk (run format)\n"); return }
	print("fs: mounted: {} blocks, {} inodes, data from block {}\n", fs_sb.block_count, fs_sb.inode_count, fs_sb.data_start)
}

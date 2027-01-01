package kernel

import "lib:fs"

// =============================================================================
// Programs as files, each task's current folder, and its arguments.
//
// /bin holds the programs. The kernel image still carries them (user_elf.odin),
// the way an install disc does: whenever the kernel mounts the disk it copies
// in any that are missing or differ. After that, spawn("/bin/cat notes")
// reads the ELF from the FILE. A bare name ("shell", "format") is the
// kernel's built-in copy: that works without a disk, so a blank disk can be
// formatted and the terminal can start its shell before anything is mounted.
//
// Every task has a current folder (cd): paths not starting with '/' start
// there. A program starts in the folder of whoever spawned it.
// =============================================================================

// The current task's current folder (the root before any task has one).
task_cwd :: proc "contextless" () -> u32 {
	if current < 0 || current >= len(tasks) { return fs.ROOT_INODE }
	c := tasks[current].cwd
	return c if c != 0 else fs.ROOT_INODE
}

// Copy every built-in program to /bin/NAME, unless it's already there with
// exactly these bytes. Mistakes are skipped, not fatal: the built-in copies
// still run without a disk. Returns how many it (re)wrote.
RETIRED :: [?]string{"hello", "counter", "heaptest", "child", "family", "shmtest", "shmsend", "shmrecv", "spawner", "window", "window2"}

install_programs :: proc "contextless" () -> (written: int) {
	if !fs_mounted { return }
	if _, bin, err := resolve("/bin"); err == .Not_Found {
		if fs_mkdir("/bin") != nil { return }
	} else if err != nil || bin.type != .Dir {
		return
	}
	for p in PROGRAMS {
		buf: [64]u8
		path := join(buf[:], "/bin/", p.name)
		num, ino, err := resolve(path)
		if err == .Not_Found {
			num, err = fs_create(path)
			if err == nil { ino, err = read_inode(num) }
		}
		if err != nil || ino.type != .File || same_bytes(&ino, p.image) { continue }
		if file_truncate(&ino) != nil { continue }
		if _, werr := file_write(num, &ino, 0, p.image); werr == nil { written += 1 }
	}
	// Programs that used to ship and no longer do: take them off older disks.
	for name in RETIRED {
		buf: [64]u8
		if fs_remove(join(buf[:], "/bin/", name)) == nil { written += 1 }
	}
	return
}

@(private="file") compare_buf: [4096]u8 // a global: a 4 KB local would crowd a kernel stack

@(private="file")
same_bytes :: proc "contextless" (ino: ^fs.Inode, image: []u8) -> bool {
	if ino.size != u64(len(image)) { return false }
	for off := 0; off < len(image); off += len(compare_buf) {
		n, err := file_read(ino, u64(off), compare_buf[:])
		if err != nil || n == 0 { return false }
		if string(compare_buf[:n]) != string(image[off:off + n]) { return false }
	}
	return true
}

join :: proc "contextless" (buf: []u8, a, b: string) -> string {
	n := copy(buf, a)
	n += copy(buf[n:], b)
	return string(buf[:n])
}

PROGRAM_FILE_MAX :: 4 * 1024 * 1024

// The whole file at `path`, in a fresh kernel heap buffer (delete it after).
// Runs with the kernel's context: it allocates.
read_whole_file :: proc(path: string) -> (data: []u8, err: fs.Error) {
	_, ino := resolve(path) or_return
	if ino.type == .Dir { return nil, .Is_A_Folder }
	if ino.size > PROGRAM_FILE_MAX { return nil, .Too_Big }
	data = make([]u8, int(ino.size))
	if data == nil && ino.size > 0 { return nil, .Refused } // out of kernel heap
	n, rerr := file_read(&ino, 0, data)
	if rerr != nil || u64(n) != ino.size { delete(data); return nil, .Corrupt if rerr == nil else rerr }
	return data, nil
}

// cd: make `path` the current folder.
sys_chdir :: proc "contextless" (ptr, len: u64) -> u64 {
	buf: [PATH_MAX]u8
	if len == 0 || len > u64(PATH_MAX) || !user_range_ok(ptr, len) { return fs_result(.Refused) }
	copy(buf[:], ([^]u8)(uintptr(ptr))[:len])
	num, ino, err := resolve(string(buf[:len]))
	if err != nil { return fs_result(err) }
	if ino.type != .Dir { return fs_result(.Not_A_Folder) }
	tasks[current].cwd = num
	return 0
}

// getcwd: the current folder's path, like "/docs/old". A folder doesn't know
// its own name (names are in the PARENT), so walk up: ".." gives the parent,
// and the parent's entry that names us gives our name. Repeat to the root.
sys_getcwd :: proc "contextless" (buf, size: u64) -> u64 {
	if !user_range_ok(buf, size, write = true) || size == 0 { return fs_result(.Refused) }
	path: [PATH_MAX]u8
	start := PATH_MAX // the path is built from its end backwards
	num := task_cwd()
	if fs_mounted {
		for _ in 0 ..< 64 { // deeper than that: stop (a damaged disk could loop)
			if num == fs.ROOT_INODE { break }
			ino, err := read_inode(num)
			if err != nil { break }
			parent_num, _, lerr := dir_lookup(&ino, "..")
			if lerr != nil { break }
			parent, perr := read_inode(parent_num)
			if perr != nil { break }
			name, nerr := dir_name_of(&parent, num)
			if nerr != nil || start < len(name) + 1 { break }
			start -= len(name)
			copy(path[start:], name)
			start -= 1
			path[start] = '/'
			num = parent_num
		}
	}
	if start == PATH_MAX { start -= 1; path[start] = '/' } // the root
	n := min(int(size), PATH_MAX - start)
	copy(([^]u8)(uintptr(buf))[:n], path[start:start + n])
	return u64(n)
}

// args: the command line after the program's name, as spawn got it.
sys_args :: proc "contextless" (buf, size: u64) -> u64 {
	t := tasks[current]
	n := min(int(size), t.args_len)
	if n > 0 && !user_range_ok(buf, u64(n), write = true) { return SYS_ERROR }
	copy(([^]u8)(uintptr(buf))[:n], t.args[:n])
	return u64(n)
}

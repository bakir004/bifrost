package kernel

import "kernel:arch"
import "lib:fs"

// =============================================================================
// The file system calls. A program opens a file by path and gets back a small
// number, a FILE DESCRIPTOR (fd), that names it in read / write / close: an
// index into the program's own table of open files, with the offset it has
// got to in each. 0..3 are kept for the console (1 = stdout), so files
// start at 4.
//
// A failed call returns -code (fs.Error, from lib/fs), like Linux's -errno:
// the program can tell "not found" from "disk full". fs.Error.Refused is 1,
// so a plain refusal is still -1 (SYS_ERROR), as for every other call.
//
// These run inside the system call, IRQs masked, with the program's page
// table active: its buffers are copied straight to and from its own
// addresses (after user_range_ok), never handed to the disk (they're virtual;
// the block cache is what the disk reads and writes).
// =============================================================================

SYS_READ    :: 6  // read(fd, buf, len)     -> bytes read from the fd's offset (0: the end of the file)
SYS_ARGS    :: 12 // args(buf, len)         -> the caller's arguments (the command line after the program), their length
SYS_OPEN    :: 16 // open(path, len, flags) -> fd                  flags: lib/fs OPEN_*
SYS_CLOSE   :: 17 // close(fd)              -> 0
SYS_READDIR :: 18 // readdir(fd, info)      -> 1: the folder's next entry in *info; 0: no more
SYS_MKDIR   :: 19 // mkdir(path, len)       -> 0
SYS_REMOVE  :: 20 // remove(path, len)      -> 0: a file, or an empty folder
SYS_CHDIR   :: 23 // chdir(path, len)       -> 0: make it the current folder (fs_programs.odin)
SYS_GETCWD  :: 24 // getcwd(buf, len)       -> the current folder's path, its length
// write(fd, buf, len) works on files too (fd >= FIRST_FILE_FD): from the fd's
// offset, which then moves on.

FIRST_FILE_FD :: 4
MAX_OPEN      :: 16 // open files per program
FILE_IO_MAX   :: 64 * 1024 // most bytes per read/write call: it runs with IRQs masked

Open_File :: struct {
	inode:    u32,  // 0: this fd is free
	offset:   u64,  // where the next read or write starts (for a folder: the entry slot)
	writable: bool,
	folder:   bool,
}

fs_result :: proc "contextless" (e: fs.Error) -> u64 { return ~u64(e) + 1 } // -e

// The open file behind `fd` in the current program, or nil.
@(private="file")
open_file :: proc "contextless" (fd: u64) -> ^Open_File {
	t := tasks[current]
	if t.table == &arch.level1 || fd < FIRST_FILE_FD || fd >= FIRST_FILE_FD + MAX_OPEN { return nil }
	of := &t.files[fd - FIRST_FILE_FD]
	return of if of.inode != 0 else nil
}

// Copy a path out of the program's memory into `buf`.
@(private="file")
user_path :: proc "contextless" (ptr, len: u64, buf: []u8) -> (string, fs.Error) {
	if len == 0 || len > u64(PATH_MAX) || !user_range_ok(ptr, len) { return "", .Refused }
	src := ([^]u8)(uintptr(ptr))[:len]
	copy(buf, src)
	return string(buf[:len]), nil
}

// Does any running program have inode `num` open? (rm refuses then: its fd
// would name a freed inode, later someone else's file.)
file_is_open :: proc "contextless" (num: u32) -> bool {
	for t in tasks {
		if t.state == .Dead { continue } // ended: its fds are gone
		for of in t.files { if of.inode == num { return true } }
		if t.cwd == num { return true } // someone's current folder
	}
	return false
}

// After format: every open file and current folder may now name garbage.
// Close them all; current folders go back to the root.
fs_forget_open :: proc "contextless" () {
	for t in tasks { t.files = {}; t.cwd = 0 }
}

// ---- Watching: programs that show the file system (files) want to know ----
// when it changes. Every change bumps fs_generation and pokes each watcher:
// it wakes from wait_notify (or its next one returns at once), calls
// fs_watch() again, and if the count moved, it reads what it shows again.
// A poke is a flag, not a queue: a thousand writes while the watcher is busy
// wake it once.
fs_generation: u64

fs_changed :: proc "contextless" () {
	fs_generation += 1
	for t in tasks { if t.watches_fs && t.state != .Dead { poke(t) } }
}

sys_open :: proc "contextless" (ptr, len, flags: u64) -> u64 {
	buf: [PATH_MAX]u8
	path, perr := user_path(ptr, len, buf[:])
	if perr != nil { return fs_result(perr) }
	t := tasks[current]
	if t.table == &arch.level1 { return fs_result(.Refused) }

	fd := -1
	for of, i in t.files { if of.inode == 0 { fd = i; break } }
	if fd < 0 { return fs_result(.Too_Many_Open) }

	num, ino, err := resolve(path)
	if err == .Not_Found && flags & fs.OPEN_CREATE != 0 {
		num, err = fs_create(path)
		if err == nil { ino, err = read_inode(num); fs_changed() }
	}
	if err != nil { return fs_result(err) }

	writable := flags & fs.OPEN_WRITE != 0
	if ino.type == .Dir && writable { return fs_result(.Is_A_Folder) }
	if flags & fs.OPEN_TRUNCATE != 0 && writable && ino.size > 0 {
		if e := file_truncate(&ino); e != nil { return fs_result(e) }
		if e := write_inode(num, &ino); e != nil { return fs_result(e) }
		fs_changed()
	}
	t.files[fd] = {
		inode    = num,
		offset   = ino.size if flags & fs.OPEN_APPEND != 0 else 0,
		writable = writable,
		folder   = ino.type == .Dir,
	}
	return u64(FIRST_FILE_FD + fd)
}

sys_close :: proc "contextless" (fd: u64) -> u64 {
	of := open_file(fd)
	if of == nil { return fs_result(.Refused) }
	of^ = {}
	return 0
}

sys_file_read :: proc "contextless" (fd, buf, len: u64) -> u64 {
	of := open_file(fd)
	if of == nil || len > FILE_IO_MAX || !user_range_ok(buf, len, write = true) { return fs_result(.Refused) }
	if of.folder { return fs_result(.Is_A_Folder) }
	ino, err := read_inode(of.inode)
	if err != nil { return fs_result(err) }
	n, rerr := file_read(&ino, of.offset, ([^]u8)(uintptr(buf))[:len])
	if rerr != nil { return fs_result(rerr) }
	of.offset += u64(n)
	return u64(n)
}

sys_file_write :: proc "contextless" (fd, buf, len: u64) -> u64 {
	of := open_file(fd)
	if of == nil || len > FILE_IO_MAX || !user_range_ok(buf, len) { return fs_result(.Refused) }
	if !of.writable { return fs_result(.Refused) }
	ino, err := read_inode(of.inode)
	if err != nil { return fs_result(err) }
	n, werr := file_write(of.inode, &ino, of.offset, ([^]u8)(uintptr(buf))[:len])
	of.offset += u64(n)
	if n > 0 { fs_changed() }
	if werr != nil { return fs_result(werr) }
	return u64(n)
}

sys_readdir :: proc "contextless" (fd, buf, len: u64) -> u64 {
	of := open_file(fd)
	if of == nil || len < size_of(fs.Dir_Info) || !user_range_ok(buf, size_of(fs.Dir_Info), write = true) {
		return fs_result(.Refused)
	}
	if !of.folder { return fs_result(.Not_A_Folder) }
	dir, err := read_inode(of.inode)
	if err != nil { return fs_result(err) }
	info, next, found, derr := dir_next(&dir, u32(of.offset))
	if derr != nil { return fs_result(derr) }
	of.offset = u64(next)
	if !found { return 0 }
	(^fs.Dir_Info)(uintptr(buf))^ = info
	return 1
}

sys_mkdir :: proc "contextless" (ptr, len: u64) -> u64 {
	buf: [PATH_MAX]u8
	path, perr := user_path(ptr, len, buf[:])
	if perr != nil { return fs_result(perr) }
	if e := fs_mkdir(path); e != nil { return fs_result(e) }
	fs_changed()
	return 0
}

sys_remove :: proc "contextless" (ptr, len: u64) -> u64 {
	buf: [PATH_MAX]u8
	path, perr := user_path(ptr, len, buf[:])
	if perr != nil { return fs_result(perr) }
	if e := fs_remove(path); e != nil { return fs_result(e) }
	fs_changed()
	return 0
}

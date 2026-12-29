package kernel

import "base:intrinsics"
import "lib:fs"

// =============================================================================
// The file system, part 2: folders and paths.
//
// A folder is a file whose bytes are 64-byte Dir_Entries (inode number + name),
// so it's read and written with file_read / file_write like any file: it grows
// the same way, through the same pointers. An entry with inode 0 is a free
// slot (left behind by rm), reused by the next file added.
//
// Paths: "/docs/notes.txt" starts at the root; "notes.txt" or "../x" at the
// program's current folder (cd). Each step looks one name up in the folder
// so far: "." and ".." are real entries, so they need no special case.
// =============================================================================

PATH_MAX :: 255

// Entry `slot` of folder `dir`.
@(private="file")
read_entry :: proc "contextless" (dir: ^fs.Inode, slot: u32) -> (e: fs.Dir_Entry, err: fs.Error) {
	bytes := (transmute([^]u8)&e)[:size_of(fs.Dir_Entry)]
	got := file_read(dir, u64(slot) * fs.DIR_ENTRY_SIZE, bytes) or_return
	if got != size_of(fs.Dir_Entry) { return {}, .Corrupt }
	return e, nil
}

@(private="file")
write_entry :: proc "contextless" (dir_num: u32, dir: ^fs.Inode, slot: u32, e: ^fs.Dir_Entry) -> fs.Error {
	bytes := (transmute([^]u8)e)[:size_of(fs.Dir_Entry)]
	_ = file_write(dir_num, dir, u64(slot) * fs.DIR_ENTRY_SIZE, bytes) or_return
	return nil
}

entry_count :: proc "contextless" (dir: ^fs.Inode) -> u32 { return u32(dir.size / fs.DIR_ENTRY_SIZE) }

// The inode of `name` in folder `dir`, and the slot its entry is in.
dir_lookup :: proc "contextless" (dir: ^fs.Inode, name: string) -> (num, slot: u32, err: fs.Error) {
	if dir.type != .Dir { return 0, 0, .Not_A_Folder }
	for s in 0 ..< entry_count(dir) {
		e := read_entry(dir, s) or_return
		if e.inode != fs.NO_INODE && fs.entry_name(&e) == name { return e.inode, s, nil }
	}
	return 0, 0, .Not_Found
}

// Add `name` -> `num` to folder `dir_num`: in the first free slot, or at the end.
@(private="file")
dir_add :: proc "contextless" (dir_num: u32, dir: ^fs.Inode, name: string, num: u32) -> fs.Error {
	slot := entry_count(dir) // at the end, unless a free slot turns up
	for s in 0 ..< entry_count(dir) {
		e := read_entry(dir, s) or_return
		if e.inode == fs.NO_INODE { slot = s; break }
	}
	e := fs.Dir_Entry{ inode = num }
	copy(e.name[:], name)
	return write_entry(dir_num, dir, slot, &e)
}

// Follow `path` from the root. Returns its inode's number and the inode.
resolve :: proc "contextless" (path: string) -> (num: u32, ino: fs.Inode, err: fs.Error) {
	if !fs_ready() { return 0, {}, .No_File_System }
	num = fs.ROOT_INODE if len(path) > 0 && path[0] == '/' else task_cwd()
	ino = read_inode(num) or_return
	rest := path
	for len(rest) > 0 {
		name: string
		name, rest = next_part(rest)
		if name == "" { continue } // "a//b", or the leading "/"
		if ino.type != .Dir { return 0, {}, .Not_A_Folder }
		num, _ = dir_lookup(&ino, name) or_return
		ino = read_inode(num) or_return
	}
	return num, ino, nil
}

// The folder a path's last part goes in, and that last part:
// "docs/notes.txt" -> (the inode of "docs", "notes.txt").
@(private="file")
resolve_parent :: proc "contextless" (path: string) -> (num: u32, ino: fs.Inode, name: string, err: fs.Error) {
	p := path
	for len(p) > 0 && p[len(p) - 1] == '/' { p = p[:len(p) - 1] } // "docs/" means "docs"
	cut := len(p)
	for cut > 0 && p[cut - 1] != '/' { cut -= 1 }
	name = p[cut:]
	if !fs.name_ok(name) { return 0, {}, "", .Bad_Name }
	num, ino = resolve(p[:cut]) or_return
	if ino.type != .Dir { return 0, {}, "", .Not_A_Folder }
	return num, ino, name, nil
}

@(private="file")
next_part :: proc "contextless" (s: string) -> (part, rest: string) {
	i := 0
	for i < len(s) && s[i] != '/' { i += 1 }
	return s[:i], s[i + 1:] if i < len(s) else ""
}

// A new, empty file at `path`. Its folder must exist; the name must be free.
fs_create :: proc "contextless" (path: string) -> (num: u32, err: fs.Error) {
	dir_num, dir, name := resolve_parent(path) or_return
	if _, _, e := dir_lookup(&dir, name); e == nil { return 0, .Exists }
	// The order is for crash safety: the inode is taken and written BEFORE a
	// folder entry names it. A crash in between leaves an unused inode marked
	// as used (wasted), never an entry pointing at garbage.
	num = alloc_inode() or_return
	ino := fs.Inode{ type = .File, links = 1 }
	if e := write_inode(num, &ino); e != nil { free_inode(num); return 0, e }
	if e := dir_add(dir_num, &dir, name, num); e != nil { free_inode(num); return 0, e }
	return num, nil
}

// A new folder: its own "." and "..", and an entry in its parent.
fs_mkdir :: proc "contextless" (path: string) -> fs.Error {
	parent_num, parent, name := resolve_parent(path) or_return
	if _, _, e := dir_lookup(&parent, name); e == nil { return .Exists }
	num := alloc_inode() or_return
	ino := fs.Inode{ type = .Dir, links = 2 } // its entry in the parent, and its own "."
	if e := dir_add(num, &ino, ".", num); e != nil { file_truncate(&ino); free_inode(num); return e }
	if e := dir_add(num, &ino, "..", parent_num); e != nil { file_truncate(&ino); free_inode(num); return e }
	if e := dir_add(parent_num, &parent, name, num); e != nil { file_truncate(&ino); free_inode(num); return e }
	parent.links += 1 // the new folder's ".." points at it
	return write_inode(parent_num, &parent)
}

// Remove a file, or an empty folder.
fs_remove :: proc "contextless" (path: string) -> fs.Error {
	parent_num, parent, name := resolve_parent(path) or_return
	num, slot := dir_lookup(&parent, name) or_return
	ino := read_inode(num) or_return
	if ino.type == .Dir {
		for s in 0 ..< entry_count(&ino) {
			e := read_entry(&ino, s) or_return
			n := fs.entry_name(&e)
			if e.inode != fs.NO_INODE && n != "." && n != ".." { return .Not_Empty }
		}
	}
	if file_is_open(num) { return .Busy }

	// The other order from create: the entry goes FIRST, then the blocks and
	// the inode. A crash in between leaks them (marked used, named by nobody)
	// but never leaves a name pointing at a freed inode.
	empty: fs.Dir_Entry
	write_entry(parent_num, &parent, slot, &empty) or_return
	if ino.type == .Dir {
		parent.links -= 1 // its ".." is gone
		write_inode(parent_num, &parent) or_return
	}
	file_truncate(&ino) or_return
	return free_inode(num)
}

// Entry number `slot` of a folder, skipping free slots: the next one from
// `slot` on that's in use, as a Dir_Info for readdir. next = where to go on.
dir_next :: proc "contextless" (dir: ^fs.Inode, slot: u32) -> (info: fs.Dir_Info, next: u32, found: bool, err: fs.Error) {
	for s in slot ..< entry_count(dir) {
		e := read_entry(dir, s) or_return
		if e.inode == fs.NO_INODE { continue }
		ino := read_inode(e.inode) or_return
		name := fs.entry_name(&e)
		info = { inode = e.inode, type = ino.type, size = ino.size, name_len = u32(len(name)) }
		intrinsics.mem_copy_non_overlapping(&info.name, &e.name, fs.NAME_MAX)
		return info, s + 1, true, nil
	}
	return {}, entry_count(dir), false, nil
}

// The entry of folder `dir` that names inode `num`: how getcwd finds a
// folder's name (it's only written in its parent).
dir_name_of :: proc "contextless" (dir: ^fs.Inode, num: u32) -> (name: string, err: fs.Error) {
	@(static) found: fs.Dir_Entry // the name points into it
	for s in 0 ..< entry_count(dir) {
		found = read_entry(dir, s) or_return
		n := fs.entry_name(&found)
		if found.inode == num && n != "." && n != ".." { return n, nil }
	}
	return "", .Not_Found
}

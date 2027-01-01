package std

import "lib:fs"

// =============================================================================
// Files and folders, through the kernel's file system calls. A failed call
// comes back as -code (fs.Error); these wrappers split that into a result and
// an error, so a program can print WHY (fs.error_text).
// =============================================================================

SYS_READ    :: 6
SYS_ARGS    :: 12
SYS_OPEN    :: 16
SYS_CLOSE   :: 17
SYS_READDIR :: 18
SYS_MKDIR   :: 19
SYS_REMOVE  :: 20
SYS_CHDIR   :: 23
SYS_GETCWD  :: 24

@(private="file")
result :: proc "contextless" (r: u64) -> (int, fs.Error) {
	if i64(r) < 0 { return -1, fs.Error(-i64(r)) }
	return int(r), nil
}

@(private="file")
str :: proc "contextless" (s: string) -> (u64, u64) { return u64(uintptr(raw_data(s))), u64(len(s)) }

// Open a file or folder; flags: fs.OPEN_WRITE / OPEN_CREATE / OPEN_TRUNCATE / OPEN_APPEND.
open :: proc "contextless" (path: string, flags: u64 = 0) -> (fd: int, err: fs.Error) {
	p, n := str(path)
	return result(syscall(SYS_OPEN, p, n, flags))
}

close :: proc "contextless" (fd: int) { syscall(SYS_CLOSE, u64(fd), 0, 0) }

// Up to len(buf) bytes from the file's current offset: 0 = the end of the file.
read :: proc "contextless" (fd: int, buf: []u8) -> (n: int, err: fs.Error) {
	return result(syscall(SYS_READ, u64(fd), u64(uintptr(raw_data(buf))), u64(len(buf))))
}

// Write bytes at the file's current offset (the same write call as the console's).
fwrite :: proc "contextless" (fd: int, data: []u8) -> (n: int, err: fs.Error) {
	return result(syscall(SYS_WRITE, u64(fd), u64(uintptr(raw_data(data))), u64(len(data))))
}

// The folder's next entry into info: false when there are no more.
readdir :: proc "contextless" (fd: int, info: ^fs.Dir_Info) -> (more: bool, err: fs.Error) {
	n, e := result(syscall(SYS_READDIR, u64(fd), u64(uintptr(info)), size_of(fs.Dir_Info)))
	return n == 1, e
}

entry_name :: proc "contextless" (info: ^fs.Dir_Info) -> string {
	return string(info.name[:min(int(info.name_len), fs.NAME_MAX)])
}

mkdir :: proc "contextless" (path: string) -> fs.Error {
	p, n := str(path)
	_, e := result(syscall(SYS_MKDIR, p, n, 0))
	return e
}

remove :: proc "contextless" (path: string) -> fs.Error {
	p, n := str(path)
	_, e := result(syscall(SYS_REMOVE, p, n, 0))
	return e
}

chdir :: proc "contextless" (path: string) -> fs.Error {
	p, n := str(path)
	_, e := result(syscall(SYS_CHDIR, p, n, 0))
	return e
}

// The current folder's path, in buf.
getcwd :: proc "contextless" (buf: []u8) -> string {
	n, e := result(syscall(SYS_GETCWD, u64(uintptr(raw_data(buf))), u64(len(buf)), 0))
	return string(buf[:n]) if e == nil else "?"
}

// Our arguments: the command line after the program's name ("cat a b" -> "a b").
args :: proc "contextless" () -> string {
	@(static) buf: [256]u8
	n := syscall(SYS_ARGS, u64(uintptr(&buf[0])), len(buf), 0)
	return string(buf[:n]) if i64(n) >= 0 else ""
}

// The first word of s and what follows it (words are split at spaces).
next_word :: proc "contextless" (s: string) -> (word, rest: string) {
	i := 0
	for i < len(s) && s[i] == ' ' { i += 1 }
	j := i
	for j < len(s) && s[j] != ' ' { j += 1 }
	return s[i:j], s[j:]
}

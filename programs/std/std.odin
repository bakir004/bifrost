package std

import "lib:fs"

// =============================================================================
// std: what every program links with to talk to the kernel. Its standard
// library, the role libc plays for C programs.
//
// Programs are built and linked SEPARATELY from the kernel (see the Makefile),
// so nothing here can call kernel code or touch kernel memory. The only way
// in is `svc`, through syscall() in start.S. Numbers must match
// kernel/trap_syscall.odin.
// =============================================================================

SYS_WRITE :: 1
SYS_SLEEP :: 2
SYS_EXIT  :: 3
SYS_SBRK  :: 4
SYS_PANIC :: 5
SYS_READ  :: 6
SYS_SPAWN :: 7
SYS_WAIT  :: 8
SYS_KILL  :: 9
SYS_TIME  :: 10
SYS_POWEROFF :: 11
SYS_DEBUG :: 12
SYS_DISK_SIZE  :: 13
SYS_DISK_READ  :: 14
SYS_DISK_WRITE :: 15
SYS_OPEN    :: 16
SYS_CLOSE   :: 17
SYS_READDIR :: 18
SYS_MKDIR   :: 19
SYS_REMOVE  :: 20
SYS_READ_KEY :: 21
SYS_TTY_MODE :: 22
SYS_CHDIR    :: 23
SYS_GETCWD   :: 24

STDIN  :: 0
STDOUT :: 1
STDOUT_STYLED :: 3 // write here and the kernel draws color markup: "#gold[hi]"
ERROR  :: ~u64(0) // what a refused call returns (-1)

foreign {
	syscall :: proc "c" (n, a, b, c: u64) -> u64 --- // start.S: x8 = n, x0..x2 = a, b, c; svc #0
	try_mask_irqs :: proc "c" () ---                  // start.S: a privileged instruction (for testing)
}

// The write system call: `s` exactly as it is, no formatting.
// (std.print formats values and sends them through this.)
// Returns the number of bytes written, or ERROR.
write :: proc "contextless" (s: string) -> u64 {
	return syscall(SYS_WRITE, STDOUT, u64(uintptr(raw_data(s))), u64(len(s)))
}

// The read system call: wait until the user types a line and presses Enter,
// and store it in `buf`, the '\n' included. Returns the number of bytes
// stored, or -1 if the kernel refused (another program is reading, or `buf`
// isn't memory this program may write).
read :: proc "contextless" (buf: []u8) -> int {
	r := syscall(SYS_READ, STDIN, u64(uintptr(raw_data(buf))), u64(len(buf)))
	return -1 if r == ERROR else int(r)
}

// One typed line without its '\n', as a string that points into `buf`.
read_line :: proc "contextless" (buf: []u8) -> string {
	n := read(buf)
	if n <= 0 { return "" }
	if buf[n - 1] == '\n' { n -= 1 }
	return string(buf[:n])
}

// Like write, but color markup is drawn: "#gold[gold text] plain". For text
// the program wrote itself; never pass it what a user typed (they could
// change the colors of everything after it).
write_styled :: proc "contextless" (s: string) -> u64 {
	return syscall(SYS_WRITE, STDOUT_STYLED, u64(uintptr(raw_data(s))), u64(len(s)))
}

// Start a program as this program's child. `name` is a program in /bin
// ("hello"), or the path of a program file ("./hello", "/bin/hello"). Returns its task
// id, for wait, or -1 if there's no such program or no room.
// detached: no parent: nobody can wait for it (or must), and it isn't part of
// the foreground job, so it can't read the keyboard (the shell's `&`).
// heap_limit: the most heap (sbrk) the program may use, in bytes, rounded up to
// whole pages; 0 = the kernel's default, 4 MB.
spawn :: proc "contextless" (name: string, detached := false, heap_limit := 0) -> int {
	flags := (u64(heap_limit) + 0xfff) &~ 0xfff // whole pages: the low 12 bits are free for flags
	if detached { flags |= 1 }
	r := syscall(SYS_SPAWN, u64(uintptr(raw_data(name))), u64(len(name)), flags)
	return -1 if r == ERROR else int(r)
}

// End task `id`. False if there's no such task, or it may not be ended (the
// console and idle tasks, or the caller itself: use exit).
kill :: proc "contextless" (id: int) -> bool { return syscall(SYS_KILL, u64(id), 0, 0) != ERROR }

// Microseconds since the machine was switched on.
time_us :: proc "contextless" () -> u64 { return syscall(SYS_TIME, 0, 0, 0) }

poweroff :: proc "contextless" () -> ! {
	syscall(SYS_POWEROFF, 0, 0, 0)
	for {}
}

// Ask the kernel to run one of its diagnostics ("mem", "tasks", "elf ask"):
// it prints the answer itself. False if it has no such diagnostic.
debug :: proc "contextless" (cmd: string) -> bool {
	return syscall(SYS_DEBUG, u64(uintptr(raw_data(cmd))), u64(len(cmd)), 0) != ERROR
}

// Wait until child `id` has ended and return its exit code (255 if it
// crashed, panicked or was killed). ok = false if `id` isn't a child of ours
// or was already waited for.
wait :: proc "contextless" (id: int) -> (code: u64, ok: bool) {
	r := syscall(SYS_WAIT, u64(id), 0, 0)
	return r, r != ERROR
}

sleep :: proc "contextless" (ms: u64) { syscall(SYS_SLEEP, ms, 0, 0) }

exit :: proc "contextless" (code: u64) -> ! {
	syscall(SYS_EXIT, code, 0, 0)
	for {} // not reached: the kernel never switches back to an exited task
}

// Grow the heap by `n` bytes. Returns the start of the new bytes (zeroed), or
// nil if the kernel refused (out of memory, or it would run into the stack).
// sbrk(0) returns the current end of the heap.
sbrk :: proc "contextless" (n: uint) -> rawptr {
	r := syscall(SYS_SBRK, u64(n), 0, 0)
	return nil if r == ERROR else rawptr(uintptr(r))
}

// ---- The raw disk: whole 4 KB blocks, numbered from 0 -------------------------

DISK_BLOCK_SIZE :: 4096

// How many blocks the disk has, or -1 if there's no disk.
disk_blocks :: proc "contextless" () -> int {
	r := syscall(SYS_DISK_SIZE, 0, 0, 0)
	return -1 if r == ERROR else int(r)
}

// Block `n` of the disk into `buf` (at least 4 KB). false if the kernel refused.
disk_read :: proc "contextless" (n: int, buf: []u8) -> bool {
	if len(buf) < DISK_BLOCK_SIZE { return false }
	return syscall(SYS_DISK_READ, u64(n), u64(uintptr(raw_data(buf))), 0) == 0
}

// The first 4 KB of `buf` onto block `n` of the disk.
disk_write :: proc "contextless" (n: int, buf: []u8) -> bool {
	if len(buf) < DISK_BLOCK_SIZE { return false }
	return syscall(SYS_DISK_WRITE, u64(n), u64(uintptr(raw_data(buf))), 0) == 0
}

// ---- Files (kernel/fs_syscalls.odin) -------------------------------------------
// Paths start at the root folder: "notes.txt", "docs/notes.txt", "/docs".
// Every call says WHY it failed: an fs.Error (fs.error_text turns it into words).

// The kernel's answer: a result, or -code for an error.
@(private="file")
fs_answer :: proc "contextless" (r: u64) -> (u64, fs.Error) {
	if r > ~u64(0) - 64 { return 0, fs.Error(~r + 1) } // -1 .. -64: an error code
	return r, nil
}

// Open `path`. flags: fs.OPEN_WRITE, OPEN_CREATE, OPEN_TRUNCATE, OPEN_APPEND
// (0: read only). Returns the file descriptor for read_file / write_file / close.
open :: proc "contextless" (path: string, flags: u64 = 0) -> (fd: int, err: fs.Error) {
	r, e := fs_answer(syscall(SYS_OPEN, u64(uintptr(raw_data(path))), u64(len(path)), flags))
	return int(r), e
}

close :: proc "contextless" (fd: int) { syscall(SYS_CLOSE, u64(fd), 0, 0) }

// Up to len(buf) bytes from where the file is at; 0 at its end.
read_file :: proc "contextless" (fd: int, buf: []u8) -> (n: int, err: fs.Error) {
	r, e := fs_answer(syscall(SYS_READ, u64(fd), u64(uintptr(raw_data(buf))), u64(len(buf))))
	return int(r), e
}

write_file :: proc "contextless" (fd: int, data: []u8) -> (n: int, err: fs.Error) {
	r, e := fs_answer(syscall(SYS_WRITE, u64(fd), u64(uintptr(raw_data(data))), u64(len(data))))
	return int(r), e
}

// The folder's next entry ("." and ".." included). false: no more.
readdir :: proc "contextless" (fd: int, info: ^fs.Dir_Info) -> (got: bool, err: fs.Error) {
	r, e := fs_answer(syscall(SYS_READDIR, u64(fd), u64(uintptr(info)), size_of(fs.Dir_Info)))
	return r == 1, e
}

mkdir :: proc "contextless" (path: string) -> fs.Error {
	_, e := fs_answer(syscall(SYS_MKDIR, u64(uintptr(raw_data(path))), u64(len(path)), 0))
	return e
}

// Remove a file, or an empty folder.
remove :: proc "contextless" (path: string) -> fs.Error {
	_, e := fs_answer(syscall(SYS_REMOVE, u64(uintptr(raw_data(path))), u64(len(path)), 0))
	return e
}

// ---- The terminal in raw mode (kernel/tty.odin) ----------------------------------
// Normally (cooked) the kernel edits what you type and read() gets whole
// lines. In raw mode every key comes to read_key() as it's pressed, and
// nothing is echoed: the program draws the line itself (sh's prompt does).

KEY_CTRL_C :: 0x03
KEY_UP     :: 0x80 // the arrows have no ASCII code: the kernel gives them these
KEY_DOWN   :: 0x81

// true: raw, false: cooked. false if this program doesn't own the terminal.
tty_raw :: proc "contextless" (on: bool) -> bool {
	return syscall(SYS_TTY_MODE, 1 if on else 0, 0, 0) == 0
}

// The next key (raw mode only): a character, '\t', '\b', '\n', KEY_CTRL_C,
// KEY_UP or KEY_DOWN. Waits for one. -1 if the kernel refused.
read_key :: proc "contextless" () -> int {
	r := syscall(SYS_READ_KEY, 0, 0, 0)
	return -1 if r == ERROR else int(r)
}

// Make `path` this program's current folder: where paths not starting with
// '/' start. Programs it starts begin there too.
chdir :: proc "contextless" (path: string) -> fs.Error {
	_, e := fs_answer(syscall(SYS_CHDIR, u64(uintptr(raw_data(path))), u64(len(path)), 0))
	return e
}

// The current folder's path ("/" or "/docs/old"), in buf.
getcwd :: proc "contextless" (buf: []u8) -> string {
	r := syscall(SYS_GETCWD, u64(uintptr(raw_data(buf))), u64(len(buf)), 0)
	if r == ERROR || r > u64(len(buf)) { return "/" }
	return string(buf[:r])
}

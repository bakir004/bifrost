package std

import "lib:abi"

// =============================================================================
// std: what every program links with to talk to the kernel (the role libc
// plays for C programs).
//
// Programs are built and linked SEPARATELY from the kernel (see the Makefile),
// so nothing here can call kernel code or touch kernel memory. The only way
// in is `svc`, through syscall() in start.S. The numbers must match
// kernel/syscalls.odin.
// =============================================================================

SYS_WRITE :: 1
SYS_SLEEP :: 2
SYS_EXIT  :: 3
SYS_SBRK  :: 4
SYS_SPAWN :: 7
SYS_WAIT  :: 8
SYS_RELEASE :: 25
SYS_WINDOW_CREATE :: 26
SYS_WINDOW_PRESENT :: 27
SYS_WINDOW_SIZE    :: 39
SYS_FS_WATCH       :: 40
SYS_TASKS :: 28
SYS_UPTIME :: 29
SYS_CLOCK :: 30
SYS_SHM_CREATE :: 32
SYS_SHM_CLOSE :: 33
SYS_SHM_OFFER :: 34
SYS_SHM_ACCEPT :: 35
SYS_GETPID :: 36
SYS_NOTIFY :: 37
SYS_WAIT_NOTIFY :: 38
SYS_NEXT_KEY :: 31
SYS_KILL      :: 9
SYS_POWEROFF  :: 11
SYS_DISK_INFO :: 13
SYS_FORMAT    :: 14

STDOUT :: 1
ERROR  :: ~u64(0) // what a refused call returns (-1)

foreign {
	syscall :: proc "c" (n, a, b, c: u64, d: u64 = 0, e: u64 = 0) -> u64 --- // start.S: x8 = n, x0..x4 = a..e; svc #0
}

// The write system call: `s` exactly as it is. Returns the bytes written, or ERROR.
write :: proc "contextless" (s: string) -> u64 {
	if h := stdio(); h != nil { // we're in a terminal: into its grid (term.odin)
		term_write(h, s)
		return u64(len(s))
	}
	return syscall(SYS_WRITE, STDOUT, u64(uintptr(raw_data(s))), u64(len(s))) // the serial port
}

// End the program with `code`. Doesn't return.
exit :: proc "contextless" (code: u64) -> ! {
	syscall(SYS_EXIT, code, 0, 0)
	for {} // not reached: the kernel never comes back here
}

// Sleep at least `ms` milliseconds. Other tasks run meanwhile.
sleep :: proc "contextless" (ms: u64) {
	syscall(SYS_SLEEP, ms, 0, 0)
}

// Grow the heap by `n` bytes: where they start, or nil if the kernel refused
// (out of pages, or past this program's heap limit). sbrk(0): the heap's end.
sbrk :: proc "contextless" (n: uint) -> rawptr {
	r := syscall(SYS_SBRK, u64(n), 0, 0)
	return nil if r == ERROR else rawptr(uintptr(r))
}

// Start a program as our child, from a command line: "/bin/cat notes" runs
// that FILE with the arguments "notes" (std.args); a bare name ("shell") is
// the kernel's built-in copy. `arg` is its main's argument (x0). Its pid, or
// -code (an fs.Error: not found, ...) if it was refused: check i64(pid) < 0.
spawn :: proc "contextless" (name: string, arg: u64 = 0) -> u64 {
	// The child inherits our terminal, if we're in one (like Unix stdout).
	return syscall(SYS_SPAWN, u64(uintptr(raw_data(name))), u64(len(name)), arg, u64(stdio_addr))
}

// Start a program and share our region at `region` with it (it becomes the
// child's stdio if it's a grid). ~0 if refused.
spawn_sharing :: proc "contextless" (name: string, arg: u64, region: rawptr) -> u64 {
	return syscall(SYS_SPAWN, u64(uintptr(raw_data(name))), u64(len(name)), arg, u64(uintptr(region)))
}

// Wait until our child `pid` ends: its exit code. ERROR if it isn't our child.
wait :: proc "contextless" (pid: u64) -> u64 {
	return syscall(SYS_WAIT, pid, 0, 0)
}

// Open this program's window: w × h pixels with its top-left corner at (x, y)
// on the screen (2880 × 1760). Returns its pixels, row after row, 0x00RRGGBB:
// pixels[y * w + x]. nil if the kernel refused (too big, off screen, or
// this program already has a window). `borderless`: no frame around it.
// `hide_unfocused`: all or nothing: on top while focused, not drawn at all otherwise.
window_create :: proc "contextless" (x, y, w, h: int, borderless := false, hide_unfocused := false, focus := false) -> []u32 {
	flags: u64 = abi.WINDOW_BORDERLESS if borderless else 0
	if hide_unfocused { flags |= abi.WINDOW_HIDE_UNFOCUSED }
	if focus { flags |= abi.WINDOW_FOCUS }
	r := syscall(SYS_WINDOW_CREATE, u64(x), u64(y), u64(w), u64(h), flags)
	if r == ERROR { return nil }
	window_base, window_w, window_h = uintptr(r), w, h
	return ([^]u32)(uintptr(r))[:w * h]
}

// Where our window's pixels are, and the size we draw it at (window_size
// updates it; window_present tells the kernel).
window_base: uintptr
window_w, window_h: int

// The window's size NOW (Cmd+Alt+Arrow changes it, and the kernel pokes us),
// and its pixels for that size: w × h, row after row. Call it before drawing
// a frame; then draw the whole frame at that size.
window_size :: proc "contextless" () -> (pixels: []u32, w, h: int) {
	r := syscall(SYS_WINDOW_SIZE, 0, 0, 0)
	if r != ERROR { window_w, window_h = int(r >> 32), int(r & 0xffff_ffff) }
	return ([^]u32)(window_base)[:window_w * window_h], window_w, window_h
}

// The window's pixels are a finished frame: show them. True if they went on
// the screen (false: another program's window is the visible one).
window_present :: proc "contextless" () -> bool {
	return syscall(SYS_WINDOW_PRESENT, u64(window_w), u64(window_h), 0) == 1 // the size we drew it at
}

// Every live task (idle left out): fills `buf`, returns the part filled.
tasks :: proc "contextless" (buf: []abi.Task_Info) -> []abi.Task_Info {
	r := syscall(SYS_TASKS, u64(uintptr(raw_data(buf))), u64(len(buf)), 0)
	if r == ERROR { return nil }
	return buf[:r]
}

// Milliseconds since the kernel started.
uptime :: proc "contextless" () -> u64 { return syscall(SYS_UPTIME, 0, 0, 0) }

// The wall clock: seconds since 1970-01-01 00:00, in local time.
clock :: proc "contextless" () -> u64 { return syscall(SYS_CLOCK, 0, 0, 0) }

// The oldest key this program hasn't read yet. Keys only arrive while its
// window has the focus. Never waits: false if there's none.
next_key :: proc "contextless" () -> (ev: abi.Key_Event, ok: bool) {
	// The syscall must run first: `return ev, syscall(...)` would copy ev
	// before the kernel filled it in.
	ok = syscall(SYS_NEXT_KEY, u64(uintptr(&ev)), 0, 0) == 1
	return
}

// Read every waiting key into a line of text: characters are added,
// Backspace removes the last one. `n` is how much of `line` is used.
type_into :: proc "contextless" (line: []u8, n: ^int) {
	BACKSPACE :: 14
	for {
		ev, ok := next_key()
		if !ok { return }
		if ev.value == abi.KEY_RELEASED { continue }
		if ev.code == BACKSPACE {
			if n^ > 0 { n^ -= 1 }
		} else if ev.char >= ' ' && ev.char <= '~' && n^ < len(line) {
			line[n^] = ev.char
			n^ += 1
		}
	}
}

// size bytes of new zeroed memory for IPC, or nil if the kernel refused.
shm_create :: proc "contextless" (size: int) -> rawptr {
	r := syscall(SYS_SHM_CREATE, u64(size), 0, 0)
	return nil if r == ~u64(0) else rawptr(uintptr(r))
}

// Unmap the shared region at p (from shm_create). False if there's none there.
shm_close :: proc "contextless" (p: rawptr) -> bool {
	return syscall(SYS_SHM_CLOSE, u64(uintptr(p)), 0, 0) == 0
}

// Offer our shared region at p to task pid. False if refused.
shm_offer :: proc "contextless" (p: rawptr, pid: u64) -> bool {
	return syscall(SYS_SHM_OFFER, u64(uintptr(p)), pid, 0) == 0
}

// Map a region task `from` (0 = anyone) offered us; waits until one is offered.
// nil if refused (or `from` ended without offering).
shm_accept :: proc "contextless" (from: u64 = 0) -> rawptr {
	r := syscall(SYS_SHM_ACCEPT, from, 0, 0)
	return nil if r == ~u64(0) else rawptr(uintptr(r))
}

// Our own pid.
getpid :: proc "contextless" () -> u64 {
	return syscall(SYS_GETPID, 0, 0, 0)
}

// Tell task pid "something changed" (it wakes from wait_notify). False if there's no such program.
notify :: proc "contextless" (pid: u64) -> bool {
	return syscall(SYS_NOTIFY, pid, 0, 0) == 0
}

// Sleep until some task notifies us (returns at once if one already did).
wait_notify :: proc "contextless" () {
	syscall(SYS_WAIT_NOTIFY, 0, 0, 0)
}

// ---- The disk (for format): its size and state, never its blocks -------------

// How big the disk is and what file system it holds (info.blocks = 0: no disk).
disk_info :: proc "contextless" () -> (info: abi.Disk_Info, ok: bool) {
	ok = syscall(SYS_DISK_INFO, u64(uintptr(&info)), 0, 0) == 0
	return
}

// Have the kernel put an empty file system on the disk. Returns the blocks
// written, or -1.
format :: proc "contextless" () -> int { return int(i64(syscall(SYS_FORMAT, 0, 0, 0))) }

// Turn the machine off. Doesn't return.
poweroff :: proc "contextless" () -> ! {
	syscall(SYS_POWEROFF, 0, 0, 0)
	for {}
}

// End task pid (it must be one of our descendants) and everything it started, with code abi.EXIT_KILLED.
kill :: proc "contextless" (pid: u64) -> bool { return syscall(SYS_KILL, pid, 0, 0) == 0 }

// Watch the file system: from now on any change to it (a file created,
// written, emptied or removed, a folder made, a format) wakes our
// wait_notify. Returns the change count: call it again after waking, and if
// it's not what it was, something changed.
fs_watch :: proc "contextless" () -> u64 { return syscall(SYS_FS_WATCH, 0, 0, 0) }

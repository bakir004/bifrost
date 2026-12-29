package kernel

import "kernel:arch"
import "kernel:drivers/disk"
import "kernel:drivers/timer"

// =============================================================================
// System calls: the door programs use to ask the kernel for something.
//
// A program puts the call's number in x8 and its arguments in x0..x5, then
// runs `svc #0`. The CPU takes a synchronous exception: sync_entry
// (boot/entry.S) saves every register into a trap frame and calls
// sync_handler below. The arguments are read from the frame, and the result
// is written into the frame's x0, so the program finds it in x0 after `eret`.
//
// The numbers are this OS's own. The register convention is Linux's, so C
// libraries' syscall wrappers fit later.
// =============================================================================

SYS_WRITE :: 1 // write(fd, buf, len) -> bytes written
SYS_SLEEP :: 2 // sleep(ms)           -> 0
SYS_EXIT  :: 3 // exit(code)          -> does not return
SYS_SBRK  :: 4 // sbrk(increment)     -> the OLD end of the heap (= start of the new bytes)
SYS_PANIC :: 5 // panic(msg, len)     -> does not return: report msg, end the program
SYS_READ  :: 6 // read(fd, buf, len)  -> bytes read: one typed line, '\n' included
SYS_SPAWN :: 7 // spawn(name, len, flags) -> the new task's id: start a program as our child
               // flags: bit 0 = detached; bits 12-63 = its heap limit in bytes (0 = 4 MB)
SYS_WAIT  :: 8 // wait(id)            -> that child's exit code, once it has ended
SYS_KILL  :: 9 // kill(id)            -> 0: end another task
SYS_TIME  :: 10 // time()             -> microseconds since power-on
SYS_POWEROFF :: 11 // poweroff()      -> does not return: turn the machine off
SYS_DEBUG :: 12 // debug(cmd, len)    -> 0: run a kernel diagnostic (debug.odin), it prints the answer
SYS_DISK_SIZE  :: 13 // disk_size()        -> the disk's size in 4 KB blocks
SYS_DISK_READ  :: 14 // disk_read(n, buf)  -> 0: block n of the disk into buf (4 KB)
SYS_DISK_WRITE :: 15 // disk_write(n, buf) -> 0: buf (4 KB) onto block n of the disk
// 16..20: files (fs_syscalls.odin)
SYS_READ_KEY :: 21 // read_key()        -> the next key, in raw mode (tty.odin)
SYS_TTY_MODE :: 22 // tty_mode(raw)     -> 0: 1 = raw (keys one by one), 0 = cooked (whole lines)

SPAWN_DETACHED :: 1 // spawn flag: no parent (nobody waits for it), not in the foreground job

SYS_ERROR :: ~u64(0) // -1: what a failed call returns

STDIN  :: 0
STDOUT :: 1
STDOUT_STYLED :: 3 // like STDOUT, but color markup (#gold[...]) is drawn: for the shell's prompt and help
STDERR :: 2
WRITE_MAX :: 4096 // longest write per call: the handler runs with IRQs masked

// Called from sync_entry with the trap frame at `sp`. Returns the frame to
// restore: `sp` to go back to the same task, or another task's frame (sleep
// and exit switch away, like the timer interrupt does).
@(export, link_name = "sync_handler")
sync_handler :: proc "c" (sp: uintptr) -> uintptr {
	f := (^arch.Trap_Frame)(sp)
	esr := arch.read_esr()

	from_user := f.spsr & 0b1100 == 0 // SPSR's EL bits: 0 = it came from EL0

	if arch.exception_class(esr) != arch.EC_SVC {
		// Not a system call: a crash. A user program's crash ends only that
		// program; a crash in the kernel itself is fatal (same report as the
		// other vector slots).
		if from_user { return user_crashed(sp, esr) }
		exception_handler(4, esr, arch.read_far(), f.elr, sp + size_of(arch.Trap_Frame))
	}

	switch f.x[8] {
	case SYS_WRITE: f.x[0] = sys_write(f.x[0], f.x[1], f.x[2])
	case SYS_SLEEP: return sys_sleep(sp, f.x[0])
	case SYS_EXIT:  return sys_exit(sp, f.x[0])
	case SYS_SBRK:  f.x[0] = sys_sbrk(f.x[0])
	case SYS_PANIC: return sys_panic(sp, f.x[0], f.x[1])
	case SYS_READ:  return sys_read(sp, f.x[0], f.x[1], f.x[2])
	case SYS_WAIT:  return sys_wait(sp, f.x[0])
	case SYS_TIME:  f.x[0] = timer.micros()
	case SYS_DISK_SIZE:  f.x[0] = disk.blocks if disk.present() else SYS_ERROR
	case SYS_DISK_READ:  f.x[0] = sys_disk_read(f.x[0], f.x[1])
	case SYS_DISK_WRITE: f.x[0] = sys_disk_write(f.x[0], f.x[1])
	case SYS_READ_KEY: return sys_read_key(sp)
	case SYS_TTY_MODE: f.x[0] = sys_tty_mode(f.x[0])
	case SYS_OPEN:    f.x[0] = sys_open(f.x[0], f.x[1], f.x[2])
	case SYS_CLOSE:   f.x[0] = sys_close(f.x[0])
	case SYS_READDIR: f.x[0] = sys_readdir(f.x[0], f.x[1], f.x[2])
	case SYS_MKDIR:   f.x[0] = sys_mkdir(f.x[0], f.x[1])
	case SYS_REMOVE:  f.x[0] = sys_remove(f.x[0], f.x[1])
	case SYS_CHDIR:   f.x[0] = sys_chdir(f.x[0], f.x[1])
	case SYS_GETCWD:  f.x[0] = sys_getcwd(f.x[0], f.x[1])
	case SYS_POWEROFF:
		print("  powering off. bye!\n")
		arch.power_off()
	// These allocate or free (task stacks, names, the diagnostics' word
	// lists): that needs an Odin context, which an exception handler
	// doesn't start with.
	case SYS_SPAWN:
		context = kernel_context()
		f.x[0] = sys_spawn(f.x[0], f.x[1], f.x[2])
	case SYS_KILL:
		context = kernel_context()
		f.x[0] = sys_kill(f.x[0])
	case SYS_DEBUG:
		context = kernel_context()
		f.x[0] = sys_debug(f.x[0], f.x[1])
	case:           f.x[0] = SYS_ERROR // no such call
	}
	return sp
}

// Print `len` bytes at `buf` to the console (screen + serial port).
// Plain bytes: no color markup, so a program's '#' and ']' print as-is.
sys_write :: proc "contextless" (fd, buf, len: u64) -> u64 {
	if fd >= FIRST_FILE_FD { return sys_file_write(fd, buf, len) } // a file (fs_syscalls.odin)
	if fd != STDOUT && fd != STDERR && fd != STDOUT_STYLED { return SYS_ERROR }
	if len > WRITE_MAX || !user_range_ok(buf, len) { return SYS_ERROR }
	bytes := ([^]u8)(uintptr(buf))[:len]
	if fd == STDOUT_STYLED {
		print(string(bytes)) // the kernel's print draws the markup
	} else {
		for b in bytes { putc(b) }
	}
	return len
}

// Read one line the user types into `buf` (at most `len` bytes, the '\n'
// included). Returns how many bytes were stored.
//
// Only the foreground job may read (tty.odin). No line yet: it blocks; the
// console task collects what's typed and echoes it, and Enter makes it Ready.
//
// The kernel can't copy the line into the program's buffer from the console
// task: that runs with the kernel's page table, where the program's addresses
// mean nothing. So it uses a trick: it moves the program's return address back
// one instruction, to its `svc`. When it runs again, it makes the SAME call
// again, now in its own address space, and this time the line is waiting.
sys_read :: proc "contextless" (sp: uintptr, fd, buf, len: u64) -> uintptr {
	f := (^arch.Trap_Frame)(sp)
	if fd >= FIRST_FILE_FD { f.x[0] = sys_file_read(fd, buf, len); return sp } // a file: never blocks
	if fd != STDIN || tasks[current].table == nil || len == 0 || !user_range_ok(buf, len, write = true) {
		f.x[0] = SYS_ERROR
		return sp
	}
	if !in_foreground(current) {
		f.x[0] = SYS_ERROR // only the foreground program (and its children) get the keyboard
		return sp
	}
	if input_ready { // the line is here: copy it out and return
		n := min(int(len), input_len)
		dst := ([^]u8)(uintptr(buf))
		for i in 0 ..< n { dst[i] = input_line[i] }
		// A line longer than the buffer: keep the rest for the next read.
		copy(input_line[:], input_line[n:input_len])
		input_len -= n
		if input_len == 0 { input_ready = false }
		f.x[0] = u64(n)
		return sp
	}
	// Not yet: wait for Enter, then run this `svc` again (4 bytes = one instruction).
	f.elr -= 4
	tasks[current].state = .Blocked
	return schedule(sp, pick_next())
}

// Start the program called `name` as a child of the caller. Returns its task
// id, for wait. The name is copied out of the program's memory first: the
// kernel never keeps pointers into a program.
NAME_MAX :: 32
sys_spawn :: proc(name, size, flags: u64) -> u64 {
	if tasks[current].table == nil || size == 0 || size > u64(PATH_MAX) || !user_range_ok(name, size) { return SYS_ERROR }
	buf: [PATH_MAX]u8
	n := copy(buf[:], ([^]u8)(uintptr(name))[:size])
	what := string(buf[:n])

	// Which program: a path ("./hello", "/bin/hello", "tools/x") is that file;
	// a plain name (a program starting another: family -> "child") is
	// /bin/NAME. With no file system yet, /bin/NAME and NAME are the kernel's
	// built-in copy: before format installs them, the built-ins ARE /bin, so
	// /bin/format works on a blank disk.
	task_name := what
	for i in 0 ..< len(what) { if what[i] == '/' { task_name = what[i + 1:] } }
	if task_name == "" || len(task_name) > NAME_MAX { return SYS_ERROR }
	image: []u8
	from_file := false
	path_buf: [PATH_MAX]u8
	if task_name != what {
		if fs_ready() {
			data, err := read_whole_file(what)
			if err != nil { return fs_result(err) }
			image, from_file = data, true
		} else if what[0] == '/' && what == join(path_buf[:], "/bin/", task_name) {
			image = program_image(task_name) // no disk yet: the built-in
		}
		if image == nil { return SYS_ERROR }
	} else if fs_ready() {
		if data, err := read_whole_file(join(path_buf[:], "/bin/", what)); err == nil {
			image, from_file = data, true
		}
	}
	if !from_file && image == nil { image = program_image(task_name) }
	if image == nil { return SYS_ERROR }
	defer if from_file { delete(image) } // the loader copied what it needs into the task's pages
	parent := -1 if flags & SPAWN_DETACHED != 0 else current
	// The heap limit rides in the high bits: it's whole pages, so its low 12
	// bits are always 0 and free for the flags.
	heap_limit := uintptr(flags &~ 0xfff)
	if heap_limit == 0 { heap_limit = HEAP_DEFAULT_LIMIT }
	slot, _ := task_create_user(task_name, FOAM, image, parent = parent, heap_limit = heap_limit)
	if slot < 0 { return SYS_ERROR }
	tasks[slot].cwd = tasks[current].cwd // it starts in our current folder (it can't run yet: IRQs are masked)
	draw_status()
	return u64(slot)
}

// End task `id` (any task but the console, idle, and the caller itself: a
// program ends itself with exit). It's ended like Ctrl+C would end it.
sys_kill :: proc(id: u64) -> u64 {
	if id >= u64(task_count) || int(id) == current { return SYS_ERROR }
	return 0 if task_kill(int(id)) else SYS_ERROR
}

// Run kernel diagnostic `cmd` ("mem", "tasks", "elf ask", ...: debug.odin).
// It prints its own answer. The command is copied out of the program first.
DEBUG_MAX :: 128
sys_debug :: proc(cmd, len: u64) -> u64 {
	if len > DEBUG_MAX || !user_range_ok(cmd, len) { return SYS_ERROR }
	buf: [DEBUG_MAX]u8
	n := copy(buf[:], ([^]u8)(uintptr(cmd))[:len])
	return 0 if debug_command(string(buf[:n])) else SYS_ERROR
}

// Wait until child `id` ends, and return its exit code. Its slot is then
// free (it was a Zombie only so this call could read the code). Not a child
// of ours, or already collected: an error. Still running: block, and run
// this `svc` again when it ends (task_ended wakes us), like read does.
sys_wait :: proc "contextless" (sp: uintptr, id: u64) -> uintptr {
	f := (^arch.Trap_Frame)(sp)
	n := int(id)
	if id >= u64(task_count) || tasks[n].parent != current || tasks[n].state == .Done {
		f.x[0] = SYS_ERROR
		return sp
	}
	if tasks[n].state == .Zombie {
		f.x[0] = tasks[n].exit_code
		tasks[n].state = .Done // collected: the slot can be reused
		tasks[n].parent = -1
		return sp
	}
	tasks[current].waiting_for = n
	tasks[current].state = .Blocked
	f.elr -= 4
	return schedule(sp, pick_next())
}

// Sleep for at least `ms` milliseconds. Can't wait here (we're inside an
// exception, IRQs masked): mark the task Sleeping and switch away now. The
// timer interrupt wakes it, and it continues after its `svc` with x0 = 0.
sys_sleep :: proc "contextless" (sp: uintptr, ms: u64) -> uintptr {
	f := (^arch.Trap_Frame)(sp)
	f.x[0] = 0 // the result it will see when it wakes up
	freq := timer.frequency()
	tasks[current].wake_at = timer.now() + (ms * freq + 999) / 1000 // round up: never early
	tasks[current].state = .Sleeping
	arm_timer() // the new sleeper may be due before the next tick
	return schedule(sp, pick_next())
}

// Move the end of the caller's heap up by `increment` bytes and return where
// it was: the new bytes start there. sbrk(0) just asks where the heap ends.
// Grow-only: a "negative" increment arrives as a huge number and is refused
// like any request that would run into the stack.
sys_sbrk :: proc "contextless" (increment: u64) -> u64 {
	t := tasks[current]
	if t.table == nil { return SYS_ERROR } // kernel tasks use the kernel heap instead
	old := t.brk
	if increment > u64(t.heap_max - old) { return SYS_ERROR } // its heap limit (<= USER_HEAP_LIMIT)
	new_end := old + uintptr(increment)
	if !heap_grow(t, new_end) { return SYS_ERROR } // out of pages
	t.brk = new_end
	return u64(old)
}

// The program found an error it can't continue from (a failed bounds check,
// assert or panic) and says what it was. Print that like a crash report and
// end the program. The message is the program's own text: only checked to be
// the program's memory, and printed as plain bytes.
PANIC_MAX :: 512
sys_panic :: proc "contextless" (sp: uintptr, msg, len: u64) -> uintptr {
	if current == CONSOLE_TASK || current == idle_slot { // kernel tasks never call this
		f := (^arch.Trap_Frame)(sp)
		f.x[0] = SYS_ERROR
		return sp
	}
	print("\n#love[user program panicked:] ", tasks[current].name, ": ")
	n := min(len, PANIC_MAX)
	if user_range_ok(msg, n) {
		for b in ([^]u8)(uintptr(msg))[:n] { putc(b) }
	} else {
		print("(its message was at an address it may not read)")
	}
	print("\n  The task was ended.\n")
	task_ended(current, EXIT_KILLED)
	return schedule(sp, pick_next())
}

// End the calling task with exit code `code` (task_ended: a Zombie until its
// parent waits, if it has one). It's never picked again; its stack
// can't be freed here, because this handler is still running on it. That
// happens when the slot is reused (task_create frees a Done task's memory).
sys_exit :: proc "contextless" (sp: uintptr, code: u64) -> uintptr {
	if current == CONSOLE_TASK || current == idle_slot { // these two must never end
		f := (^arch.Trap_Frame)(sp)
		f.x[0] = SYS_ERROR
		return sp
	}
	task_ended(current, code)
	return schedule(sp, pick_next())
}

// Is buf..buf+len memory the caller may hand to the kernel? Only if it lies
// in the user region: the kernel itself can read anything, so without this
// check a program could make it print kernel memory, or crash it with a bad
// pointer.
user_range_ok :: proc "contextless" (buf, len: u64, write := false) -> bool {
	start := uintptr(buf)
	end := start + uintptr(len)
	if end < start { return false } // wrapped around: a huge len
	// Ask the MMU, page by page, whether the PROGRAM could read this memory
	// with its own table (which is active: we're handling its system call).
	// The check can't disagree with what the hardware would enforce.
	for page := start &~ (PAGE_SIZE - 1); page < end; page += PAGE_SIZE {
		ok := arch.user_can_write(page) if write else arch.user_can_read(page)
		if !ok { return false }
	}
	return true
}

// A user program did something the CPU refused (bad memory access, privileged
// instruction, ...). Report it, end that task, and carry on with the others.
user_crashed :: proc "contextless" (sp: uintptr, esr: u64) -> uintptr {
	f := (^arch.Trap_Frame)(sp)
	ec := arch.exception_class(esr)
	print("\n#love[user program crashed:] ", tasks[current].name, ": ", arch.exception_class_name(ec))
	if arch.is_abort(ec) {
		print(" at ", uintptr(arch.read_far()), "\n  ", arch.fault_status_name(esr & 0x3f))
	}
	if ec == arch.EC_BRK && esr & 0xffff == 1 {
		// `brk #1` is what Odin (and LLVM's trap) emits when a runtime check
		// fails in code that has no way to report it, e.g. "contextless" code.
		print("\n  an Odin runtime check failed: an index out of bounds, a failed assert, or a panic")
	}
	print("\n  (instruction at ", uintptr(f.elr), "). The task was ended.\n")

	task_ended(current, EXIT_KILLED)
	return schedule(sp, pick_next())
}

// ---- The raw disk ------------------------------------------------------------
// Any program may read and write any block: like a Unix program with root
// opening /dev/disk. That's what a formatter needs. A raw write changes the
// file system behind the kernel's back, so after one the kernel closes every
// open file and mounts the disk again (fs_forget). Programs should use files
// instead; one day raw access should be locked away.
//
// The disk copies data by PHYSICAL address, but a program's buffer is at a
// virtual one (0x1_0000_0000 + ...), which means something only in the
// program's own page table. So the kernel copies through a buffer of its own,
// in .bss, where virtual == physical: a "bounce buffer". One is enough: these
// calls run with IRQs masked, so they never overlap.
@(private="file") bounce: [disk.BLOCK_SIZE]u8

sys_disk_read :: proc "contextless" (block, buf: u64) -> u64 {
	if !user_range_ok(buf, disk.BLOCK_SIZE, write = true) { return SYS_ERROR }
	if !disk.read_block(block, bounce[:]) { return SYS_ERROR }
	copy(([^]u8)(uintptr(buf))[:disk.BLOCK_SIZE], bounce[:])
	return 0
}

sys_disk_write :: proc "contextless" (block, buf: u64) -> u64 {
	if !user_range_ok(buf, disk.BLOCK_SIZE) { return SYS_ERROR }
	copy(bounce[:], ([^]u8)(uintptr(buf))[:disk.BLOCK_SIZE])
	ok := disk.write_block(block, bounce[:])
	fs_forget() // the file system changed behind its back: drop the cache, look again
	return 0 if ok else SYS_ERROR
}

package kernel

import "kernel:arch"
import "lib:abi"
import "kernel:drivers/timer"

// =============================================================================
// System calls: what a program asks the kernel for.
//
// The Linux ARM64 convention: the call's number in x8, its arguments in x0,
// x1, x2, then `svc #0`. The kernel puts the answer in x0 of the program's trap
// frame, so it's in x0 when the program continues after its svc.
//
// The numbers are the original Bifrost's (0 was free there: yield took it).
// Every pointer a program passes is UNTRUSTED: checked before it's used.
// =============================================================================

SYS_WRITE :: 1 // write(fd, buf, len) -> bytes written
SYS_SLEEP :: 2 // sleep(ms)           -> 0, once at least ms have passed
SYS_EXIT  :: 3 // exit(code)          -> doesn't return: the task ends
SYS_SBRK  :: 4 // sbrk(increment)     -> the OLD end of the heap (= where the new bytes start)
SYS_SPAWN :: 7  // spawn(name, len, arg, share) -> the new program's pid: start it as our child; share (0 = none) = one of our regions, mapped into it (its address in x1)
SYS_WAIT  :: 8  // wait(pid)            -> that child's exit code, once it has ended
SYS_RELEASE :: 25 // release(addr, len) -> pages given back (a new number: the original went up to 24)
SYS_WINDOW_CREATE :: 26 // window_create(x, y, w, h, flags) -> where its pixels are, in the program
SYS_WINDOW_PRESENT :: 27 // window_present(w, h) -> 1 if any of it went on the screen, 0 if it's all covered (w × h: the size it was drawn for)
SYS_WINDOW_SIZE    :: 39 // window_size()        -> the window's size now: w << 32 | h (it changes when it's resized)
SYS_FS_WATCH       :: 40 // fs_watch()           -> the file system's change count; from now on every change pokes us
SYS_GETPID :: 36 // getpid() -> the caller's own pid
SYS_NOTIFY :: 37 // notify(pid) -> 0: wake task pid if it's in wait_notify (or let its next wait_notify return at once), or -1
SYS_WAIT_NOTIFY :: 38 // wait_notify() -> 0: return once notified (at once if a notify already came)
SYS_SHM_OFFER :: 34 // shm_offer(addr, pid) -> 0: offer our region at addr to task pid, or -1
SYS_SHM_ACCEPT :: 35 // shm_accept(from) -> the address of a region `from` (0 = anyone) offered us; waits for one
SYS_SHM_CLOSE :: 33 // shm_close(addr) -> 0: unmap the shared region at addr (freed once nobody maps it), or -1
SYS_SHM_CREATE :: 32 // shm_create(size) -> the address of `size` bytes of new zeroed memory for IPC (rounded up to pages)
SYS_NEXT_KEY :: 31 // next_key(ev) -> 1 and the oldest unread key event in *ev, or 0 if there's none (never waits)
SYS_CLOCK :: 30 // clock() -> the wall clock: seconds since 1970-01-01, local time
SYS_UPTIME :: 29 // uptime() -> milliseconds since the kernel started its timer
SYS_TASKS :: 28 // tasks(buf, max) -> how many abi.Task_Info records were written: every live task

SYS_KILL      :: 9  // kill(pid)       -> 0: end task pid (one of the caller's descendants) and its descendants, code EXIT_KILLED
SYS_POWEROFF  :: 11 // poweroff()      -> doesn't return: the machine turns off (QEMU exits)
SYS_DISK_INFO :: 13 // disk_info(info) -> 0: the disk's size, and what file system it holds, in *info (abi.Disk_Info)
SYS_FORMAT    :: 14 // format()        -> blocks written: the KERNEL puts an empty file system on the disk
SYS_ERROR :: ~u64(0) // -1: what a refused call returns
STDOUT    :: 1       // the console (files are FIRST_FILE_FD and up)
WRITE_MAX :: 4096    // the most bytes per write: the handler runs with IRQs masked

// Print `len` bytes from the program's memory at `buf`.
sys_write :: proc "contextless" (fd, buf, len: u64) -> u64 {
	context = kernel_context()
	if fd >= FIRST_FILE_FD { return sys_file_write(fd, buf, len) } // a file (fs_syscalls.odin)
	if fd != STDOUT { return SYS_ERROR }
	if len > WRITE_MAX || !user_range_ok(buf, len) { return SYS_ERROR }
	bytes := ([^]u8)(uintptr(buf))[:len] // the program's table is active: its addresses work here
	print("{}", string(bytes))           // as an argument, so a '{' in it is just a character
	return len
}

// Could the PROGRAM read every byte of [buf, buf + len)? Asks the MMU page by
// page, with the program's own table (active: we're handling its syscall), so
// the answer can't disagree with what the hardware would allow. Kernel memory
// is mapped in that table too, but kernel-only: it fails here.
user_range_ok :: proc "contextless" (buf, len: u64, write := false) -> bool {
	start := uintptr(buf)
	end   := start + uintptr(len)
	if end < start { return false } // wrapped around: a huge len
	for page := start &~ (PAGE_SIZE - 1); page < end; page += PAGE_SIZE {
		if write ? arch.user_can_write(page) : arch.user_can_read(page) { continue }
		// Not mapped: maybe heap the program hasn't touched yet. Map it NOW,
		// before the kernel reads it: a fault at EL1 would crash the kernel.
		if !fault_in(tasks[current], page) { return false }
	}
	return true
}

// Sleep `ms` milliseconds. Unlike the kernel's sleep_ms there's no loop: the
// handler is already in the kernel with the program's frame in hand, so it
// marks the task Sleeping and returns someone else's frame, in one step. The
// timer interrupt makes it Ready at wake_at; it then continues after its svc.
sys_sleep :: proc "contextless" (sp: uintptr, ms: u64) -> uintptr {
	f := (^arch.Trap_Frame)(sp)
	f.x[0] = 0 // its result, for when it runs again
	t := tasks[current]
	t.wake_at = timer.now() + ms_to_counts(ms)
	t.state = .Sleeping
	next := switch_to(sp, pick_next())
	arm_timer() // its wake_at may be the earliest deadline now
	return next
}

// Grow the program's heap by `increment` bytes and return where the new bytes
// start; sbrk(0) only says where the heap ends. Nothing is mapped here: the
// new range just becomes heap, and each page gets RAM the first time the
// program touches it (fault_in). It only grows.
//
//   [ segments ][ heap: some pages mapped, some not ... brk )[ not heap ... heap_max
//   heap_start
sys_sbrk :: proc "contextless" (increment: u64) -> u64 {
	t := tasks[current]
	if t.table == &arch.level1 { return SYS_ERROR } // kernel tasks have the kernel heap
	old := t.brk
	if increment > u64(t.heap_max - old) { return SYS_ERROR } // past its limit
	t.brk = old + uintptr(increment)
	return u64(old)
}

// Demand paging: give the program a fresh page at `addr` if that's part of its
// heap and has no page yet. False if it isn't heap, or the pool is empty.
fault_in :: proc "contextless" (t: ^Task, addr: uintptr) -> bool {
	context = kernel_context()
	if addr < t.heap_start || addr >= t.brk { return false }
	if map_page(t.table, addr &~ (PAGE_SIZE - 1), USER_DATA) == 0 { return false }
	arch.sync_table() // invalid -> valid in the active table: no TLB flush needed
	t.heap_pages += 1
	t.heap_peak = max(t.heap_peak, t.heap_pages)
	return true
}

// The program doesn't need the heap memory in [addr, addr + len) for now:
// give the WHOLE pages inside it back to the pool. The range stays heap: if
// the program touches it again, demand paging brings a fresh, zeroed page.
// Returns how many pages were given back.
sys_release :: proc "contextless" (addr, len: u64) -> u64 {
	t := tasks[current]
	if t.table == &arch.level1 { return SYS_ERROR }
	if addr + len < addr { return SYS_ERROR } // wrapped around
	lo := uintptr(addr + PAGE_SIZE - 1) &~ (PAGE_SIZE - 1) // whole pages only: round inward
	hi := uintptr(addr + len) &~ (PAGE_SIZE - 1)
	lo = max(lo, t.heap_start)                                // only ever the heap
	hi = min(hi, (t.brk + PAGE_SIZE - 1) &~ (PAGE_SIZE - 1))
	n: u64
	for va := lo; va < hi; va += PAGE_SIZE {
		page := unmap_page(t.table, va)
		if page == 0 { continue } // never touched, or already given back
		page_free(page)
		t.heap_pages -= 1
		n += 1
	}
	return n
}

NAME_MAX :: 32

// Start the program called `name` (the program's memory: checked) as a child
// of the caller, with `arg` in its x0. Returns its pid, or -1.
sys_spawn :: proc "contextless" (line, line_len, arg, share: u64) -> u64 {
	context = kernel_context()
	t := tasks[current]
	if t.table == &arch.level1 { return SYS_ERROR } // kernel tasks call elf_program directly
	if line_len == 0 || line_len > SPAWN_LINE_MAX || !user_range_ok(line, line_len) { return SYS_ERROR }
	// Copy the command line first: the program could change its own memory.
	line_buf: [SPAWN_LINE_MAX]u8
	copy(line_buf[:], ([^]u8)(uintptr(line))[:line_len])
	what, rest := split_word(string(line_buf[:line_len]))
	args := trim_spaces(rest)
	if what == "" || int(args_len_ok(args)) < 0 { return SYS_ERROR }

	// Which program: a path ("/bin/cat", "./tool", "docs/x") is that FILE;
	// a bare name is the kernel's built-in copy.
	image: []u8
	from_file := false
	name := what
	if contains_slash(what) {
		data, err := read_whole_file(what)
		if err != nil { return fs_result(err) }
		image, from_file = data, true
		for i := len(what) - 1; i >= 0; i -= 1 { if what[i] == '/' { name = what[i + 1:]; break } }
		if name == "" || len(name) > NAME_MAX { delete(image); return SYS_ERROR }
	} else {
		if len(what) > NAME_MAX { return SYS_ERROR }
		found: bool
		image, found = find_program(what)
		if !found { return fs_result(.Not_Found) }
	}
	defer if from_file { delete(image) } // elf_program copied what it needs into the child's pages
	// `share` (0 = none): one of the caller's shared regions, mapped into the
	// child before it first runs. The child finds its address in x1.
	region: ^Shm_Region
	if share != 0 {
		for m in t.shm {
			if m.region != nil && m.addr == uintptr(share) { region = m.region }
		}
		if region == nil { return SYS_ERROR } // no region of ours starts there
	}
	n := elf_program(name, image, arg, parent = t.pid)
	if n < 0 { return SYS_ERROR }
	c := tasks[n]
	c.cwd = t.cwd // it starts in our current folder
	c.args_len = copy(c.args[:], args)
	if region != nil {
		a, ok := shm_map_into(tasks[n], region)
		(^arch.Trap_Frame)(tasks[n].sp).x[1] = u64(a) if ok else 0 // _start hands it to std
	}
	return tasks[n].pid
}

// Wait until the child `pid` has ended, and return its exit code. Only the
// parent may. Already ended: right away. Otherwise the caller becomes
// Waiting, and task_end puts the code in its x0 and wakes it.
sys_wait :: proc "contextless" (sp: uintptr, pid: u64) -> uintptr {
	f := (^arch.Trap_Frame)(sp)
	t := tasks[current]
	for c in tasks {
		if c.pid != pid || c.parent != t.pid || c.reaped { continue }
		if c.state == .Dead {
			f.x[0] = c.exit_code
			c.reaped = true // its slot may be reused now
			return sp
		}
		t.state = .Waiting
		t.waiting_for = pid
		next := switch_to(sp, pick_next())
		arm_timer()
		return next
	}
	f.x[0] = SYS_ERROR // not our child (or already waited for)
	return sp
}

// Fill the program's buffer with one abi.Task_Info per live task (idle and
// Dead tasks left out), at most `max`. Returns how many were written. The
// buffer must be memory the program may WRITE: checked first.
sys_tasks :: proc "contextless" (buf, max: u64) -> u64 {
	if max > 1024 || !user_range_ok(buf, max * size_of(abi.Task_Info), write = true) { return SYS_ERROR }
	out := ([^]abi.Task_Info)(uintptr(buf))[:max]
	n: u64
	for t, i in tasks {
		if i == IDLE || t.state == .Dead { continue }
		if n == max { break }
		info := abi.Task_Info{pid = t.pid, state = u8(t.state), front = t == front, focused = t == focused}
		info.window = u32(switch_number(t)) // Cmd+N; 0: nothing to switch to
		info.name_len = u8(min(len(t.name), abi.NAME_MAX))
		copy(info.name[:], t.name)
		out[n] = info
		n += 1
	}
	return n
}

// Hand the running program its oldest unread key, if it has one. The
// program's buffer must be memory it may write.
sys_next_key :: proc "contextless" (buf: u64) -> u64 {
	if !user_range_ok(buf, size_of(abi.Key_Event), write = true) { return SYS_ERROR }
	t := tasks[current]
	if t.key_head == t.key_tail { return 0 }
	(^abi.Key_Event)(uintptr(buf))^ = t.keys[t.key_head % KEY_QUEUE]
	t.key_head += 1
	return 1
}


// notify(pid): tell a program "something changed". If it's waiting in
// wait_notify, it wakes; otherwise it remembers, and its next wait_notify
// returns at once. Notifies don't count up: several before a wait are one.
sys_notify :: proc "contextless" (pid: u64) -> u64 {
	for c in tasks {
		if c.pid != pid || c.state == .Dead || c.table == &arch.level1 { continue }
		if c.state == .Listening {
			(^arch.Trap_Frame)(c.sp).x[0] = 0
			c.state = .Ready
		} else {
			c.notified = true
		}
		return 0
	}
	return SYS_ERROR
}

// wait_notify(): return once some task has notified the caller.
sys_wait_notify :: proc "contextless" (sp: uintptr) -> uintptr {
	f := (^arch.Trap_Frame)(sp)
	t := tasks[current]
	f.x[0] = 0
	if t.notified {
		t.notified = false
		return sp
	}
	t.state = .Listening
	next := switch_to(sp, pick_next())
	arm_timer()
	return next
}

SPAWN_LINE_MAX :: 256 // the longest command line spawn takes

@(private="file")
split_word :: proc "contextless" (s: string) -> (word, rest: string) {
	i := 0
	for i < len(s) && s[i] == ' ' { i += 1 }
	j := i
	for j < len(s) && s[j] != ' ' { j += 1 }
	return s[i:j], s[j:]
}

@(private="file")
trim_spaces :: proc "contextless" (s: string) -> string {
	a, b := 0, len(s)
	for a < b && s[a] == ' ' { a += 1 }
	for b > a && s[b - 1] == ' ' { b -= 1 }
	return s[a:b]
}

// -1 if the arguments don't fit in a task's args.
@(private="file")
args_len_ok :: proc "contextless" (s: string) -> int { return len(s) if len(s) <= ARGS_MAX else -1 }

@(private="file")
contains_slash :: proc "contextless" (s: string) -> bool {
	for c in transmute([]u8)s { if c == '/' { return true } }
	return false
}

// Turn the machine off. Nothing needs saving first: the block cache is
// write-through, so every file system change is on the disk already.
sys_poweroff :: proc "contextless" () -> ! {
	context = kernel_context()
	print("poweroff: asked by {} (pid {})\n", tasks[current].name, tasks[current].pid)
	arch.system_off()
}

// End another task and all its descendants, each as if it had called
// exit(abi.EXIT_KILLED). Allowed only
// on the caller's DESCENDANTS (its children, their children, ...): the
// terminal may stop what its shell started, but no program can end an
// unrelated one. Not on itself: that's exit. The target isn't running (one
// core, and we are), so it's stopped in a syscall or a preempted spot, with
// its registers saved: ending it there is safe.
sys_kill :: proc "contextless" (pid: u64) -> u64 {
	me := tasks[current]
	if pid == 0 || pid == me.pid { return SYS_ERROR }
	target := -1
	for t, i in tasks {
		if t.pid == pid && t.state != .Dead && t.table != &arch.level1 { target = i; break }
	}
	if target < 0 { return SYS_ERROR }
	// Walk up from the target: is the caller one of its ancestors?
	ancestor := false
	p := tasks[target].parent
	for _ in 0 ..< 64 { // a chain longer than that: something's wrong, refuse
		if p == 0 { break }
		if p == me.pid { ancestor = true; break }
		next: u64 = 0
		for t in tasks { if t.pid == p && t.state != .Dead { next = t.parent; break } }
		p = next
	}
	if !ancestor { return SYS_ERROR }
	kill_family(pid)
	return 0
}

// End task pid and all its descendants with EXIT_KILLED. Used by kill() and
// by Cmd+Q. It may end the running task: the caller must then switch away.
kill_family :: proc "contextless" (pid: u64) {
	// The whole family goes: the target, its children, theirs, ... Collect
	// their pids first (task_end cuts each child loose from its parent, so
	// the tree can't be walked while ending it), then end them newest
	// first: children before their parents.
	family: [KILL_MAX]u64
	n := 1
	family[0] = pid
	for i := 0; i < n; i += 1 { // family[:n] grows as children are found: breadth first
		for t in tasks {
			if t.parent == family[i] && t.state != .Dead && n < KILL_MAX { family[n] = t.pid; n += 1 }
		}
	}
	for i := n - 1; i >= 0; i -= 1 {
		for t, k in tasks {
			if t.pid == family[i] && t.state != .Dead { task_end(k, abi.EXIT_KILLED); break }
		}
	}
}

KILL_MAX :: 64 // the most tasks one kill ends (a deeper family: the rest are cut loose, not ended)

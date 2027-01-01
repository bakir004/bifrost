package kernel

import "lib:abi"

import "base:intrinsics"
import "kernel:arch"
import "kernel:drivers/timer"

// =============================================================================
// Tasks: the things the CPU takes turns running.
//
// Every task has a Task record on the kernel heap, and the list `tasks` holds
// them all. A task's index in the list is also its slot in the kernel stack
// area (arch/mmu.odin): task n runs on slot n's stack.
// =============================================================================

KEY_QUEUE :: 32 // keys a program can fall behind by before new ones are dropped

Task_State :: enum {
	Running, // on the CPU right now (exactly one task)
	Ready,   // could run: waiting for its turn
	Sleeping, // waiting for the hardware counter to reach wake_at
	Waiting,  // a program in wait(): until its child `waiting_for` ends
	Accepting, // a program in shm_accept(): until `accepting_from` offers it a region
	Listening, // a program in wait_notify(): until some task notifies it
	Dead,     // ended (exit, or a fault): never runs again. Its slot is reused by the next new
	          // task, but not while its parent may still wait() for its exit code (`reaped`)
}

Task :: struct {
	name:  string,     // its own copy, on the heap
	state: Task_State,
	sp:    uintptr,    // while not running: where its trap frame is (its saved registers)
	wake_at: u64,      // while Sleeping: the counter value (timer.now()) at which it becomes Ready
	table: ^arch.Page_Table, // the address space it runs in: the kernel's (arch.level1) or a program's
	exit_code: u64,    // once Dead: what it passed to exit, or SYS_ERROR if it faulted (for wait, later)
	// A program's heap (sbrk): [heap_start, brk) is its heap, and never past heap_max.
	// Its pages are mapped only when first touched (demand paging: fault_in).
	heap_start, brk, heap_max: uintptr,
	heap_pages, heap_peak: int, // heap pages it has right now, and the most it ever had
	// Families. A slot number gets reused, so tasks are named by a pid that never is.
	pid:         u64,  // unique: 1, 2, 3, ... (idle: 0)
	parent:      u64,  // the pid of the program that spawned it; 0 = none (or it has ended)
	waiting_for: u64,  // while Waiting: the child's pid
	reaped:      bool, // once Dead: its parent has its exit code (or there's no parent to want it)
	window:      Window, // its window, if it opened one (compositor.odin)
	ipc_next:    uintptr, // where its next shared region goes (0 = USER_IPC_BASE, none yet)
	shm:         [SHM_MAX]Shm_Map, // the shared regions it maps (shm.odin)
	offers:      [OFFER_MAX]Shm_Offer, // regions offered to it, not accepted yet
	accepting_from: u64, // while Accepting: whose offer it waits for (0 = anyone)
	notified:    bool, // a notify() came that wait_notify() hasn't consumed yet
	watches_fs:  bool, // fs_watch() was called: poke it whenever the file system changes
	keys:        [KEY_QUEUE]abi.Key_Event, // keys for it, not read yet: a ring, keys[key_head:key_tail]
	key_head, key_tail: int,               // count up forever; index with % KEY_QUEUE
	files:       [MAX_OPEN]Open_File, // its open files: fd = FIRST_FILE_FD + index (fs_syscalls.odin)
	cwd:         u32,                 // its current folder's inode (0 = the root)
	args:        [ARGS_MAX]u8,        // its command line after the program's name (spawn)
	args_len:    int,
}

ARGS_MAX :: 200

next_pid: u64 = 1

tasks:   [dynamic]^Task // on the kernel heap; grows as tasks are added
current: int            // index of the Running task

// kmain becomes task 0. It is already running, on slot 0's stack (the boot
// stack), so it needs no stack or frame of its own: its `sp` gets saved the
// first time something switches away from it.
tasks_init :: proc() {
	t := new(Task)
	t.name = clone_string("idle")
	t.state = .Running
	t.table = &arch.level1
	append(&tasks, t)
	current = 0
}

// A new task that will start at `entry`, on the stack of slot len(tasks).
// It doesn't run yet: it's Ready, with a trap frame at the top of its stack
// that looks as if the task had been interrupted just before its first
// instruction. The first switch to it restores that frame and `eret`s into
// `entry`. Returns its index, or -1 if there was no memory for it.
//
// `entry` is a "c" procedure: it starts with no Odin context, like kmain,
// and sets one up itself.
task_create :: proc(name: string, entry: proc "c" ()) -> int {
	n := free_slot()
	stack, ok := arch.kernel_stack(n, page_alloc) // a reused slot's stack pages are still mapped: kept
	if !ok { return -1 }
	top := uintptr(raw_data(stack)) + uintptr(len(stack))

	frame := (^arch.Trap_Frame)(top - size_of(arch.Trap_Frame))
	frame^ = {}                          // all registers 0 (the slot's pages may hold an earlier task's data)
	frame.elr  = u64(uintptr(rawptr(entry))) // eret jumps here: the task's first instruction
	frame.spsr = arch.SPSR_EL1H          // ...at EL1, on its own SP_EL1, interrupts on
	frame.x[30] = 0                      // the return address if entry ever returns: 0, so it crashes (for now)

	add_task(n, {
		name  = clone_string(name),
		state = .Ready,
		sp    = uintptr(frame),            // where restore_frame will find its registers
		table = &arch.level1,              // kernel tasks run in the kernel's address space
	})
	return n
}

// A user program's task: it starts at `entry` AT EL0, inside `table`, with
// its stack pointer at `user_sp`. Its kernel stack (slot len(tasks)) only
// holds its trap frame and the kernel's work during its syscalls and interrupts.
task_create_user :: proc(name: string, table: ^arch.Page_Table, entry, user_sp: uintptr, arg: u64 = 0,
                         brk: uintptr = 0, heap_limit: uintptr = USER_HEAP_DEFAULT, parent: u64 = 0) -> int {
	n := free_slot()
	stack, ok := arch.kernel_stack(n, page_alloc) // a reused slot's stack pages are still mapped: kept
	if !ok { return -1 }
	top := uintptr(raw_data(stack)) + uintptr(len(stack))

	frame := (^arch.Trap_Frame)(top - size_of(arch.Trap_Frame))
	frame^ = {}
	frame.elr    = u64(entry)     // eret jumps here: the program's first instruction
	frame.spsr   = arch.SPSR_EL0T // ...at EL0, interrupts on
	frame.sp_el0 = u64(user_sp)   // restore_frame puts this in SP_EL0: the program's sp
	frame.x[0]   = arg            // its first argument: _start passes x0 on to program_main

	// The heap fields are set here, before the task is Ready: its first sbrk reads them.
	add_task(n, {name = clone_string(name), state = .Ready, sp = uintptr(frame), table = table,
		heap_start = brk, brk = brk, // page-aligned (lib/elf)
		heap_max = min(brk + heap_limit, USER_WINDOW_BASE), parent = parent})
	return n
}

// The slot (= task number) a new task gets: the first Dead task's, or a new
// one at the end. Slot 0 is idle's for ever.
free_slot :: proc "contextless" () -> int {
	for i in 1 ..< len(tasks) {
		t := tasks[i]
		if t.state == .Dead && (t.reaped || t.parent == 0) { return i } // nobody will wait for it
	}
	return len(tasks)
}

// Put task `n` in the list: over the Dead record in that slot, or appended.
// IRQs are masked meanwhile: irq_handler reads the list, and an append may
// move it to a bigger buffer.
add_task :: proc(n: int, t: Task) {
	flags := arch.irq_save()
	defer arch.irq_restore(flags)
	t := t
	t.pid = next_pid
	next_pid += 1
	if n < len(tasks) {
		delete(tasks[n].name) // the dead task's name copy
		tasks[n]^ = t
	} else {
		p := new(Task)
		p^ = t
		append(&tasks, p)
	}
}

// End task `n` for good (it exited or faulted). Its program's pages and
// tables go back to the pool. Its kernel stack stays mapped: the task may be
// running on it right now (exit is a syscall it makes), and the next task in
// this slot gets the same stack pages anyway. The caller switches away.
task_end :: proc "contextless" (n: int, code: u64) {
	context = kernel_context()
	t := tasks[n]
	t.state = .Dead
	t.exit_code = code
	defer print("task {} ({}) ended with code {x}; heap pages: {} at the end, {} at most; pool: {} free pages\n",
		n, t.name, code, t.heap_pages, t.heap_peak, free_count)
	if t.window.open { window_closed(t) }
	if t.table != &arch.level1 {
		if active_table == t.table { // we're on it: leave it before freeing it
			active_table = &arch.level1
			arch.set_table(active_table)
		}
		shm_close_all(t) // first: shared pages must not be freed with its table
		shm_task_ended(t)
		address_space_free(t.table)
		t.table = &arch.level1
	}
	// Its children have no parent any more: nobody will wait for them.
	for c in tasks {
		if c.parent == t.pid { c.parent = 0 }
	}
	// Its parent may be in wait() for exactly this child: hand it the code
	// (in x0 of its saved frame, wait's result) and make it Ready. Otherwise
	// notify it, as notify() would: a parent asleep in wait_notify (the
	// terminal, whose shell just quit) wakes up and can look (Unix: SIGCHLD).
	if t.parent == 0 { return }
	for p in tasks {
		if p.pid != t.parent || p.state == .Dead { continue }
		if p.state == .Waiting && p.waiting_for == t.pid {
			(^arch.Trap_Frame)(p.sp).x[0] = code
			p.state = .Ready
			t.reaped = true
		} else if p.state == .Listening {
			(^arch.Trap_Frame)(p.sp).x[0] = 0
			p.state = .Ready
		} else {
			p.notified = true
		}
		break
	}
}

// ---- Switching -------------------------------------------------------------
//
// A task runs for SLICE_MS (its "time slice"); then the timer interrupt
// switches to the next one. The switch itself is just a different return
// value from irq_handler or sync_handler: the `sp` of another task's trap
// frame, which the assembly restores and `eret`s into.

IDLE :: 0 // idle is task 0: kmain itself

active_table: ^arch.Page_Table = &arch.level1 // what TTBR0 points at right now

// Round robin among the real tasks: the first Ready task after `current` in
// list order, wrapping around. Idle is left out of the rotation: it runs only
// when nothing else can, so a task with work gets the whole CPU.
pick_next :: proc "contextless" () -> int {
	for i in 1 ..= len(tasks) {
		n := (current + i) % len(tasks)
		if n != IDLE && tasks[n].state == .Ready { return n }
	}
	if current != IDLE && tasks[current].state == .Running { return current } // nobody else: keep going
	return IDLE
}

// Called from irq_handler with the interrupted task's frame at `sp`: save it
// in that task's record, make `next` current, and return ITS frame.
switch_to :: proc "contextless" (sp: uintptr, next: int) -> uintptr {
	// A fresh slice for whoever runs next. Idle gets none: it's never cut short
	// for being slow, only when a task wakes or is created.
	slice_end = NEVER if next == IDLE else timer.now() + slice_period
	if next == current { return sp }
	tasks[current].sp = sp
	if tasks[current].state == .Running { tasks[current].state = .Ready } // a Sleeping task stays Sleeping
	current = next
	tasks[next].state = .Running
	if tasks[next].table != active_table { // another address space: TTBR0 + a full TLB flush
		active_table = tasks[next].table
		arch.set_table(active_table)
	}
	return tasks[next].sp
}

// ---- Yielding ---------------------------------------------------------------

SYS_YIELD :: 0 // the syscall number for yield (0 is free in the original's numbering)

// The running task gives up the CPU right away: an `svc` traps into
// sync_handler, which switches exactly like a timer tick ending a slice. It
// returns when this task is next switched back to. If nobody else can run,
// it returns at once.
yield :: proc "contextless" () {
	arch.syscall(SYS_YIELD, 0, 0, 0)
}

// ---- Sleeping ---------------------------------------------------------------

// The running task sleeps for at least `ms` milliseconds: it leaves the
// rotation until the hardware counter reaches its wake_at. arm_timer
// (time.odin) sets the comparator for the earliest sleeper, so the wake-up
// comes at that exact counter value, not at the next 10 ms tick.
//
// It marks itself Sleeping and yields: the switch happens at once, and
// pick_next skips it until wake_sleepers makes it Ready. sync_handler
// re-arms the timer on every yield, so a sleep shorter than the time to
// the next tick still gets its own interrupt. When it's switched
// back to, it resumes inside yield and returns.
//
// IRQs stay masked from setting the state to the svc, so no tick can switch
// away in between. The saved frame keeps that mask; irq_restore lifts it
// once the task runs again.
// ms → counter units, rounded up: a sleep is never shorter than asked.
ms_to_counts :: proc "contextless" (ms: u64) -> u64 {
	return (ms * timer.frequency() + 999) / 1000
}

sleep_ms :: proc "contextless" (ms: u64) {
	t := tasks[current]
	flags := arch.irq_save()
	t.wake_at = timer.now() + ms_to_counts(ms)
	t.state = .Sleeping
	for intrinsics.volatile_load(&t.state) == .Sleeping {
		yield() // returns once it's been woken and switched back to
	}
	arch.irq_restore(flags)
}

// Called on every timer interrupt: checks every task, and makes those whose
// wake_at has come Ready again. Returns whether it woke any.
wake_sleepers :: proc "contextless" (now: u64) -> bool {
	woke := false
	for t in tasks {
		if t.state == .Sleeping && now >= t.wake_at {
			t.state = .Ready
			woke = true
		}
	}
	return woke
}

show_tasks :: proc() {
	print("tasks: {}\n", len(tasks))
	for t, i in tasks {
		print("  {}  {}  {}  sp 0x{x}\n", i, t.name, state_name(t.state), t.sp)
	}
}

state_name :: proc "contextless" (s: Task_State) -> string {
	switch s {
	case .Running:  return "running"
	case .Ready:    return "ready"
	case .Sleeping: return "sleeping"
	case .Waiting:  return "waiting"
	case .Accepting: return "accepting"
	case .Listening: return "listening"
	case .Dead:     return "dead"
	}
	return "?"
}

// Tell t that something changed, the way notify() does: if it's asleep in
// wait_notify it wakes (that call returns 0); otherwise its next
// wait_notify returns at once.
poke :: proc "contextless" (t: ^Task) {
	if t.state == .Listening {
		(^arch.Trap_Frame)(t.sp).x[0] = 0
		t.state = .Ready
	} else if t.state != .Dead {
		t.notified = true
	}
}

package kernel

import "base:intrinsics"
import "core:strings"
import "kernel:arch"
import "kernel:drivers/timer"

// ============================================================================
// Kernel tasks: several procedures taking turns on one CPU core.
//
// A task = its own stack + its registers, saved in a trap frame on that stack
// while it's paused. `Task.sp` says where that frame is. Switching tasks is
// irq_entry (boot/entry.S) restoring a different task's frame.
// ============================================================================

Task_State :: enum {
	Ready,    // wants the CPU
	Running,  // has the CPU
	Sleeping, // waiting until the counter reaches wake_at
	Blocked,  // waiting for an event (a key, a line, a child to end)
	Zombie,   // ended, but its parent hasn't collected the exit code yet (wait)
	Done,     // ended; its slot can be reused
}

Task :: struct {
	name:     string,
	color:    u32,
	sp:       uintptr, // its trap frame, while it's paused
	stack:    []u8,    // empty for the console task: it uses the boot stack
	state:    Task_State,
	switches: int,     // how many times it was switched to
	run_ticks: u64,    // timer ticks during which it had the CPU (its CPU time)
	wake_at:  u64,     // while Sleeping: counter value at which it becomes Ready
	label:    [8]u8,   // short text the task shows next to its name in the bar
	label_len: int,
	table:    ^arch.Page_Table, // a user program's own address space; nil = kernel task
	brk:        uintptr, // user programs: the end of the heap, as the program sees it (sbrk)
	brk_mapped: uintptr, // ...and the end of the pages actually mapped (brk rounded up to a page)
	parent:      int, // the task that spawned it and may wait for it; -1 = none
	exit_code:   u64, // while Zombie: what it passed to exit (EXIT_KILLED if it didn't exit)
	waiting_for: int, // while Blocked in wait: which child
	hung_up:     bool, // its shell ended while it ran in the foreground: the console ends it (tty.odin)
	heap_base:   uintptr, // user programs: where the heap starts (the end of the ELF's segments)
	heap_max:    uintptr, // ...and where it must stop: heap_base + its heap limit (set at spawn)
	files:       [MAX_OPEN]Open_File, // its open files: fd 4 + i (fs_syscalls.odin); all closed when it starts
	cwd:         u32, // its current folder's inode; 0 = the root (fs_programs.odin)
}

EXIT_KILLED :: 255 // the exit code of a task that crashed, panicked or was killed

MAX_TASKS  :: arch.KSTACK_SLOTS // 8192: one kernel stack slot each (arch/mmu.odin)
TIME_SLICE :: 5 // ticks a task may run before the next one's turn (5 = 50 ms)
CONSOLE_TASK :: 0

// Every task, by number. The list grows as tasks are created (in the kernel
// heap); a finished task's slot is reused. It holds POINTERS: each Task is
// allocated on its own and never moves, so code may keep a ^Task across a
// task switch even if the list grows (and moves) meanwhile.
tasks:      [dynamic]^Task
task_count: int // how many of `tasks` the scheduler looks at (set after a slot is filled)
current:    int             // index of the running task
slice_left: int = TIME_SLICE

// kmain itself becomes task 0, the console: it handles the keyboard and keeps
// a shell running (tty.odin). It needs no fake frame: the first
// timer tick that switches away from it saves its real registers.
tasks_init :: proc() {
	console := new(Task)
	lo, hi := arch.slot_stack(CONSOLE_TASK) // the boot stack: we're running on it
	console^ = {name = "console", color = MUTED, state = .Running, parent = -1,
	            stack = ([^]u8)(rawptr(lo))[:hi - lo]}
	append(&tasks, console)
	task_count = 1
	current = CONSOLE_TASK
}

// ---- Idle: runs only when no other task is Ready. It just halts the CPU
// until the next interrupt (which may wake someone up).
idle_slot := -1

idle_task :: proc "c" () {
	for { arch.wait_for_interrupt() }
}

// The console task: block until a key arrives (keyboard_irq sets key_pending
// and makes it Ready), or until a shell must be started (need_shell).
wait_for_key :: proc "contextless" () {
	flags := arch.irq_save()
	// Check with IRQs masked: if a key arrived after the last check, don't
	// block. Otherwise it could arrive between the check and blocking, and
	// nothing would ever wake us ("lost wake-up").
	if key_pending || need_shell { arch.irq_restore(flags); return }
	tasks[current].state = .Blocked
	timer.set_deadline(0) // switch away now (see sleep_until)
	arch.irq_restore(flags)
	for intrinsics.volatile_load(&tasks[current].state) == .Blocked { arch.wait_for_interrupt() }
}

// The slot task_create will use: a finished task's, or a new one at the end.
// -1 if all MAX_TASKS (8192) slots hold live tasks.
task_free_slot :: proc "contextless" () -> int {
	for i in 1 ..< task_count {
		if tasks[i].state == .Done { return i }
	}
	return task_count if task_count < MAX_TASKS else -1
}

// A 4 KB page for a kernel stack, or a table of the stack area (0 if none).
kstack_page :: proc "contextless" () -> uintptr { return page_alloc() }

// Make a new kernel task that starts running `entry` on its first turn.
// Returns its slot number, or -1 if there's no room.
task_create :: proc(name: string, color: u32, entry: proc "c" ()) -> int {
	return task_create_with(name, color, proc "contextless" (frame: ^arch.Trap_Frame, slot: int, data: uintptr) {
		arch.init_trap_frame(frame, rawptr(uintptr(data)), rawptr(task_exit)) // if entry returns: task_exit
	}, uintptr(rawptr(entry)))
}

// Start a user program: build its address space from its ELF file, then a task
// that begins at the ELF's entry point at EL0, with its stack at USER_STACK_TOP. Every program
// gets the same two addresses; its own page table makes them its own memory.
task_create_user :: proc(name: string, color: u32, image: []u8, parent := -1,
                         heap_limit: uintptr = HEAP_DEFAULT_LIMIT) -> (slot: int, err: string) {
	table, info, load_err := load_program(image)
	if table == nil { return -1, load_err }
	if heap_limit > USER_HEAP_LIMIT - info.brk { // more than the address space has room for
		free_address_space(table)
		return -1, "heap limit too big"
	}
	slot = task_create_with(name, color, proc "contextless" (frame: ^arch.Trap_Frame, slot: int, data: uintptr) {
		arch.init_user_frame(frame, data, USER_STACK_TOP) // data = the ELF's entry point
	}, info.entry, table, info.brk, parent, heap_max = info.brk + heap_limit)
	if slot < 0 { free_address_space(table); return -1, "no free task slot" }
	return slot, ""
}

// The common part: find a slot, give it a kernel stack, and let `fill` write
// the first trap frame at the top of that stack.
task_create_with :: proc(name: string, color: u32,
                         fill: proc "contextless" (frame: ^arch.Trap_Frame, slot: int, data: uintptr),
                         data: uintptr, table: ^arch.Page_Table = nil, brk: uintptr = 0, parent := -1,
                         heap_max: uintptr = 0) -> int {
	slot := task_free_slot()
	if slot < 0 { return -1 }
	// Its kernel stack: slot n of the stack area, mapped from pool pages the
	// first time this slot is used (arch/mmu.odin), with a hole below it.
	stack, ok := arch.kernel_stack(slot, kstack_page)
	if !ok { return -1 }
	if slot == len(tasks) {
		// A new slot at the end. The Task gets its own allocation, so its
		// address never changes. Appending may MOVE the list; with IRQs
		// masked the scheduler can't look at it halfway through. It stays
		// invisible (task_count) until it's filled in below.
		t := new(Task)
		if t == nil { return -1 }
		t.state = .Done
		flags := arch.irq_save()
		n := len(tasks)
		append(&tasks, t)
		arch.irq_restore(flags)
		if len(tasks) == n { free(t); return -1 } // out of kernel heap
	} else {
		task_free_memory(tasks[slot]) // a task that ended by exiting still has its pages and name
	}

	// The fake trap frame sits at the very top of the new stack, exactly where
	// irq_entry would have put it if this task had been interrupted.
	top := uintptr(raw_data(stack)) + uintptr(len(stack))
	frame := (^arch.Trap_Frame)(top - size_of(arch.Trap_Frame))
	fill(frame, slot, data)

	// The scheduler (in an interrupt) may look at the table at any moment, and
	// it skips .Done slots. So fill the entry in while it's still .Done (or
	// not yet counted), and only then make it visible. The fences stop the
	// compiler and CPU from doing these writes in another order.
	tasks[slot]^ = {
		name  = strings.clone(name), // the task keeps its name: its own copy
		color = color, sp = uintptr(frame), stack = stack, state = .Done,
		table = table, // set BEFORE the task becomes Ready: the scheduler switches to it
		brk = brk, brk_mapped = brk, // an empty heap: it starts right after the program
		parent = parent, waiting_for = -1, hung_up = false,
		heap_base = brk, heap_max = heap_max, // set BEFORE Ready too: its first sbrk checks them
	}
	intrinsics.atomic_thread_fence(.Seq_Cst)
	tasks[slot].state = .Ready
	if slot == task_count {
		intrinsics.atomic_thread_fence(.Seq_Cst)
		task_count += 1
	}
	return slot
}

// End task `n`. It's never the task calling this (the console task can't be
// ended, and the kill system call refuses to end its caller), so it's paused:
// once it's marked .Done the scheduler never picks it again, and its memory
// can be given back straight away.
task_kill :: proc(n: int) -> bool {
	if n == CONSOLE_TASK || n == idle_slot || n < 0 || n >= task_count { return false }
	if tasks[n].state == .Done || tasks[n].state == .Zombie { return false }
	flags := arch.irq_save()
	task_ended(n, EXIT_KILLED)
	arch.irq_restore(flags)
	intrinsics.atomic_thread_fence(.Seq_Cst)
	// Done: nobody will ask for its exit code, free its memory now. (A Zombie
	// keeps it until its slot is reused.)
	if tasks[n].state == .Done { task_free_memory(tasks[n]) }
	if n == clock_slot { clock_slot = -1 } // the uptime clock: draw_status blanks its corner
	draw_status()
	return true
}

task_free_memory :: proc(t: ^Task) {
	t.stack = nil // its slot's pages stay mapped, for the next task in the slot
	if t.table != nil { free_address_space(t.table); t.table = nil } // all its pages back to the pool
	if t.name != ""   { delete(t.name);  t.name = "" }
	t.label_len = 0
}

// Give back the memory of tasks that have ended (Done): their kernel stack,
// pages and name. A task can't do this itself as it ends: it's still running
// on that stack, with that page table active. The console task calls this whenever
// it wakes up, running on its own stack with the kernel's table, so no ended
// task is in use. IRQs masked: task_create (spawn) may reuse a slot, and must
// not do so while its memory is half freed.
reap_tasks :: proc() {
	flags := arch.irq_save()
	defer arch.irq_restore(flags)
	for i in 1 ..< task_count {
		if i != current && tasks[i].state == .Done { task_free_memory(tasks[i]) }
	}
}

// A task whose procedure returns lands here (via x30): mark it done and wait
// for the next tick, which switches away from it for good.
task_exit :: proc "c" () {
	flags := arch.irq_save()
	task_ended(current, 0)
	arch.irq_restore(flags)
	for { arch.wait_for_interrupt() }
}

// Task `n` has ended: exited, panicked, crashed or was killed. EVERY way a
// task ends comes through here. Call with IRQs masked.
//   - If its parent is alive, it becomes a Zombie: the slot and the exit code
//     stay until the parent collects them with wait (and a parent already
//     waiting for it is woken). Otherwise it's Done right away.
//   - Its own children lose their parent: their zombies are Done (nobody
//     will wait for them now), the living ones become orphans.
//   - If it was the shell (the foreground), the console task starts a new one.
// Its memory isn't freed here: this may run on its own kernel stack.
task_ended :: proc "contextless" (n: int, code: u64) {
	t := tasks[n]
	t.exit_code = code
	p := t.parent
	if p >= 0 && tasks[p].state != .Done && tasks[p].state != .Zombie {
		t.state = .Zombie
		if tasks[p].state == .Blocked && tasks[p].waiting_for == n { tasks[p].state = .Ready }
	} else {
		t.state = .Done
	}
	for i in 0 ..< task_count {
		if i == n || tasks[i].parent != n { continue }
		tasks[i].parent = -1
		if tasks[i].state == .Zombie {
			tasks[i].state = .Done
		} else if n == foreground && tasks[i].state != .Done {
			// The shell that owns the terminal ended: what it was running in
			// the foreground loses the terminal too. Ending it needs the
			// allocator (not here: IRQs masked, maybe on the dying task's
			// stack), so the console task does it (Unix: the "hangup"
			// signal, SIGHUP).
			tasks[i].hung_up = true
		}
	}
	foreground_ended(n)
}

// Is task `n` part of the foreground program's "job": the foreground program
// itself, or something it spawned (or they spawned)? These may read the keyboard.
in_foreground :: proc "contextless" (n: int) -> bool {
	i := n
	for _ in 0 ..< task_count + 1 { // parent links can't loop, but never trust that blindly
		if i < 0 { return false }
		if i == foreground { return true }
		i = tasks[i].parent
	}
	return false
}

// End task `n` and everything it spawned, children first (Ctrl+C).
kill_job :: proc(n: int) {
	for i in 0 ..< task_count {
		if i != n && tasks[i].parent == n && tasks[i].state != .Done && tasks[i].state != .Zombie {
			kill_job(i)
		}
	}
	task_kill(n)
}

// Round robin: the next task after `current` that hasn't finished.
pick_next :: proc "contextless" () -> int {
	for i in 1 ..= task_count {
		n := (current + i) % task_count
		if n == idle_slot { continue }
		if tasks[n].state == .Ready || (n == current && tasks[n].state == .Running) { return n }
	}
	return idle_slot // nobody wants the CPU
}

// Called from irq_handler. `sp` is the paused task's trap frame; returns the
// trap frame of the task that runs next.
schedule :: proc "contextless" (sp: uintptr, next: int) -> uintptr {
	tasks[current].sp = sp                 // note where the paused task's frame is
	if tasks[current].state == .Running { tasks[current].state = .Ready }

	current = next
	switch_table(tasks[current].table) // its address space (no-op if it's the same)
	tasks[current].state = .Running
	tasks[current].switches += 1
	slice_left = TIME_SLICE
	draw_status()
	return tasks[current].sp               // irq_entry: mov sp, x0
}


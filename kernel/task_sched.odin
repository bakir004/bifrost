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
	Blocked,  // waiting for an event (the shell: a key)
	Done,     // ended; its slot can be reused
}

Task :: struct {
	name:     string,
	color:    u32,
	sp:       uintptr, // its trap frame, while it's paused
	stack:    []u8,    // empty for the shell: it uses the boot stack
	state:    Task_State,
	switches: int,     // how many times it was switched to
	run_ticks: u64,    // timer ticks during which it had the CPU (its CPU time)
	wake_at:  u64,     // while Sleeping: counter value at which it becomes Ready
	label:    [8]u8,   // short text the task shows next to its name in the bar
	label_len: int,
	table:    ^arch.Page_Table, // a user program's own address space; nil = kernel task
	brk:        uintptr, // user programs: the end of the heap, as the program sees it (sbrk)
	brk_mapped: uintptr, // ...and the end of the pages actually mapped (brk rounded up to a page)
}

MAX_TASKS  :: 8
STACK_SIZE :: 16 * 1024
TIME_SLICE :: 5 // ticks a task may run before the next one's turn (5 = 50 ms)
SHELL_TASK :: 0

tasks:      [MAX_TASKS]Task
task_count: int
current:    int             // index of the running task
slice_left: int = TIME_SLICE

// kmain itself becomes task 0, the shell. It needs no fake frame: the first
// timer tick that switches away from it saves its real registers.
tasks_init :: proc "contextless" () {
	tasks[SHELL_TASK] = {name = "shell", color = IRIS, state = .Running}
	task_count = 1
	current = SHELL_TASK
}

// ---- Idle: runs only when no other task is Ready. It just halts the CPU
// until the next interrupt (which may wake someone up).
idle_slot := -1

idle_task :: proc "c" () {
	for { arch.wait_for_interrupt() }
}

// The shell: block until a key arrives (keyboard_irq sets key_pending and
// makes the shell Ready).
wait_for_key :: proc "contextless" () {
	flags := arch.irq_save()
	// Check with IRQs masked: if a key arrived after the last check, don't
	// block. Otherwise it could arrive between the check and blocking, and
	// nothing would ever wake us ("lost wake-up").
	if key_pending { arch.irq_restore(flags); return }
	tasks[current].state = .Blocked
	timer.set_deadline(0) // switch away now (see sleep_until)
	arch.irq_restore(flags)
	for intrinsics.volatile_load(&tasks[current].state) == .Blocked { arch.wait_for_interrupt() }
}

// The slot task_create will use: a finished task's, or a new one at the end.
// -1 if all MAX_TASKS slots hold live tasks.
task_free_slot :: proc "contextless" () -> int {
	for i in 1 ..< task_count {
		if tasks[i].state == .Done { return i }
	}
	return task_count if task_count < MAX_TASKS else -1
}

// Make a new kernel task that starts running `entry` on its first turn.
// Returns its slot number, or -1 if there's no room.
task_create :: proc(name: string, color: u32, entry: proc "c" ()) -> int {
	return task_create_with(name, color, proc "contextless" (frame: ^arch.Trap_Frame, slot: int, data: uintptr) {
		arch.init_trap_frame(frame, rawptr(uintptr(data)), rawptr(task_exit)) // if entry returns: task_exit
	}, uintptr(rawptr(entry)))
}

// Start a user program: build its address space from `image`, then a task that
// begins at USER_BASE at EL0, with its stack at USER_STACK_TOP. Every program
// gets the same two addresses; its own page table makes them its own memory.
task_create_user :: proc(name: string, color: u32, image: []u8) -> int {
	table := load_program(image)
	if table == nil { return -1 }
	slot := task_create_with(name, color, proc "contextless" (frame: ^arch.Trap_Frame, slot: int, data: uintptr) {
		arch.init_user_frame(frame, USER_BASE, USER_STACK_TOP)
	}, 0, table, heap_start(image))
	if slot < 0 { free_address_space(table) }
	return slot
}

// The common part: find a slot, give it a kernel stack, and let `fill` write
// the first trap frame at the top of that stack.
task_create_with :: proc(name: string, color: u32,
                         fill: proc "contextless" (frame: ^arch.Trap_Frame, slot: int, data: uintptr),
                         data: uintptr, table: ^arch.Page_Table = nil, brk: uintptr = 0) -> int {
	slot := task_free_slot()
	if slot < 0 { return -1 }
	stack, err := make([]u8, STACK_SIZE)
	if err != nil { return -1 }
	task_free_memory(&tasks[slot]) // a task that ended by exiting still has its stack

	// The fake trap frame sits at the very top of the new stack, exactly where
	// irq_entry would have put it if this task had been interrupted.
	top := uintptr(raw_data(stack)) + STACK_SIZE
	frame := (^arch.Trap_Frame)(top - size_of(arch.Trap_Frame))
	fill(frame, slot, data)

	// The scheduler (in an interrupt) may look at the table at any moment, and
	// it skips .Done slots. So fill the entry in while it's still .Done (or
	// not yet counted), and only then make it visible. The fences stop the
	// compiler and CPU from doing these writes in another order.
	tasks[slot] = {
		name  = strings.clone(name), // the task keeps its name: its own copy
		color = color, sp = uintptr(frame), stack = stack, state = .Done,
		table = table, // set BEFORE the task becomes Ready: the scheduler switches to it
		brk = brk, brk_mapped = brk, // an empty heap: it starts right after the program
	}
	intrinsics.atomic_thread_fence(.Seq_Cst)
	tasks[slot].state = .Ready
	if slot == task_count {
		intrinsics.atomic_thread_fence(.Seq_Cst)
		task_count += 1
	}
	return slot
}

// End task `n`. It's paused (only the shell runs commands, and the shell
// can't be ended), so once it's marked .Done the scheduler never picks it
// again, and its stack can be given back to the allocator straight away.
task_kill :: proc(n: int) -> bool {
	if n == SHELL_TASK || n == idle_slot || n < 0 || n >= task_count || tasks[n].state == .Done { return false }
	tasks[n].state = .Done
	intrinsics.atomic_thread_fence(.Seq_Cst)
	task_free_memory(&tasks[n])
	if n == clock_slot { clock_slot = -1 } // the uptime clock: draw_status blanks its corner
	foreground_ended(n)
	draw_status()
	return true
}

task_free_memory :: proc(t: ^Task) {
	if t.stack != nil { delete(t.stack); t.stack = nil }
	if t.table != nil { free_address_space(t.table); t.table = nil } // all its pages back to the pool
	if t.name != ""   { delete(t.name);  t.name = "" }
	t.label_len = 0
}

// A task whose procedure returns lands here (via x30): mark it done and wait
// for the next tick, which switches away from it for good.
task_exit :: proc "c" () {
	tasks[current].state = .Done
	for { arch.wait_for_interrupt() }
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


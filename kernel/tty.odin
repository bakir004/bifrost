package kernel

import "kernel:arch"

// =============================================================================
// The tty: the kernel's side of the terminal. The SHELL is a user program
// (programs/sh); the kernel only does what must work even with no program
// running, and what no program may do for another:
//
//   - line editing: typed characters collect in `input_line` and are echoed;
//     backspace works; Enter completes the line and wakes the reader
//   - the FOREGROUND job: the task that owns the keyboard (the shell), and
//     the programs it starts in the foreground (its children). Only they may
//     read. Programs started with `&` are detached and may not.
//   - Ctrl+C: ends the foreground job's programs, never the shell itself
//   - keeping a shell alive: if sh ends, the console task starts a new one
//     (the job of `init` on Unix)
// =============================================================================

LINE_MAX :: 256

foreground := -1         // the shell's task (owns the keyboard), or -1 while there's none
need_shell := true       // the console task should start a shell (at boot, and after sh ends)
input_line: [LINE_MAX]u8 // the line being typed
input_len: int
input_ready: bool        // Enter was pressed: the line is complete, a reader may take it

STATE_NAMES := [Task_State]string{
	.Ready = "ready   ", .Running = "running ", .Sleeping = "sleeping", .Blocked = "blocked ", .Zombie = "zombie  ", .Done = "done    ",
}

// Start the shell program and make it the foreground. Runs in the console
// task. IRQs masked from creating it to recording it: it can't end before
// `foreground` names it.
start_shell :: proc() {
	need_shell = false
	image := program_image("sh")
	if image == nil { print("#love[no shell program (sh) in this kernel]\n"); return }
	flags := arch.irq_save()
	slot, err := task_create_user("sh", IRIS, image)
	if slot >= 0 { foreground = slot; input_len, input_ready = 0, false }
	arch.irq_restore(flags)
	if slot < 0 { print("#love[can't start the shell:] ", err, " (press a key to try again)\n") }
}

// Task `n` just ended. If it was the shell, the console task starts a new
// one (wait_for_key wakes it for that). Runs with IRQs masked.
foreground_ended :: proc "contextless" (n: int) {
	if n != foreground { return }
	foreground, input_len, input_ready = -1, 0, false
	need_shell = true
	if tasks[CONSOLE_TASK].state == .Blocked { tasks[CONSOLE_TASK].state = .Ready }
}

// The shell ended while programs it started in the foreground were running
// (task_ended marked them hung_up): end them, and what they started, so
// nothing is left waiting for a terminal it no longer owns. Detached (`&`)
// programs keep running.
hang_up_old_job :: proc() {
	for i in 0 ..< task_count {
		if tasks[i].hung_up {
			tasks[i].hung_up = false
			kill_job(i)
		}
	}
}

// One typed character (zoom and scrolling are handled before this, in kmain).
tty_key :: proc(c: u8) {
	if foreground < 0 { // no shell right now (it couldn't start): any key retries
		need_shell = true
		return
	}
	if input_ready && c != CTRL_C { return } // nobody has taken the last line yet
	switch c {
	case CTRL_C:
		print("#love[^C]\n")
		input_len, input_ready = 0, false
		// End the foreground programs: the shell's children that aren't
		// detached. The shell's wait then returns, and it prints a prompt.
		killed := false
		for i in 0 ..< task_count {
			if i != foreground && tasks[i].parent == foreground && tasks[i].state != .Done && tasks[i].state != .Zombie {
				kill_job(i)
				killed = true
			}
		}
		// Nothing running: Ctrl+C at the prompt just abandons the line. The
		// shell gets an empty line, so it prints a fresh prompt.
		if !killed { deliver_line("\n") }
	case '\n':
		putc('\n')
		input_line[input_len] = '\n' // there's always room: see the LINE_MAX - 1 below
		input_len += 1
		finish_line()
	case '\b':
		if input_len > 0 { input_len -= 1; putc('\b') }
	case ' ' ..= '~':
		if input_len < LINE_MAX - 1 {
			input_line[input_len] = c
			input_len += 1
			putc(c)
		}
	}
}

deliver_line :: proc(s: string) {
	input_len = copy(input_line[:], s)
	finish_line()
}

// The line is complete: wake whoever in the foreground job waits in read().
// (Waking a task blocked in wait is harmless: it re-runs its wait and blocks
// again.)
finish_line :: proc() {
	input_ready = true
	flags := arch.irq_save()
	for i in 0 ..< task_count {
		if i != CONSOLE_TASK && tasks[i].state == .Blocked && in_foreground(i) { tasks[i].state = .Ready }
	}
	arch.irq_restore(flags)
}

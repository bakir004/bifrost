package kernel

import "kernel:board"
import "kernel:drivers/gic"
import "kernel:drivers/keyboard"
import "kernel:drivers/timer"

// =============================================================================
// What the kernel does when an interrupt arrives. The drivers only answer
// "which interrupt?" and "acknowledge it"; every decision (count time, wake
// tasks, switch tasks) is made here.
// =============================================================================

// Set by the keyboard interrupt, cleared by kmain: "there are events waiting".
key_pending: bool

// Called from irq_entry (boot/entry.S) with all registers already saved in a
// trap frame at `sp`. Returns the trap frame to restore: `sp` itself to carry
// on with the same task, or another task's frame to switch to it.
@(export, link_name = "irq_handler")
irq_handler :: proc "c" (sp: uintptr) -> uintptr {
	iar, id, ok := gic.ack()
	if !ok { return sp } // spurious: nothing actually arrived

	next_sp := sp
	switch {
	case id == board.TIMER_IRQ:
		next_sp = on_timer(sp)
	case keyboard.present() && id == keyboard.irq_id():
		next_sp = on_keyboard(sp)
	}

	gic.eoi(iar)
	return next_sp
}

on_timer :: proc "contextless" (sp: uintptr) -> uintptr {
	// Count every deadline that has passed. Usually that's one, but if the
	// interrupt was delayed past a whole period, count the missed ones too,
	// so `ticks` always matches real time.
	now := timer.now()
	for now >= next_deadline {
		ticks += 1
		slice_left -= 1
		tasks[current].run_ticks += 1 // charge this tick to whoever had the CPU
		next_deadline += tick_period
	}
	woken := wake_sleepers(now)

	next_sp := sp
	switch {
	case tasks[current].state != .Running:
		// The current task just went to sleep, blocked, or ended: switch now.
		next_sp = schedule(sp, pick_next())
	case woken >= 0:
		// A sleeper's time came: run it right away, so sleep(15) really
		// returns after ~15 ms instead of waiting for someone's turn to end.
		next_sp = schedule(sp, woken)
	case slice_left <= 0:
		// Preemption: the running task's turn is over.
		next_sp = schedule(sp, pick_next())
	}
	arm_timer() // re-arm: also what lowers the timer's interrupt
	return next_sp
}

on_keyboard :: proc "contextless" (sp: uintptr) -> uintptr {
	keyboard.ack_interrupt()
	key_pending = true
	// The shell was blocked waiting for a key: it can run again.
	if tasks[SHELL_TASK].state == .Blocked { tasks[SHELL_TASK].state = .Ready }
	// And run it right away rather than at the end of someone else's turn.
	// (Only if it's Ready: a shell inside `sleep` must keep sleeping.)
	if current != SHELL_TASK && tasks[SHELL_TASK].state == .Ready {
		return schedule(sp, SHELL_TASK)
	}
	return sp
}

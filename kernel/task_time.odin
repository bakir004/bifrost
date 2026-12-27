package kernel

import "base:intrinsics"
import "kernel:arch"
import "kernel:drivers/timer"

// =============================================================================
// Time: the regular tick (for preemption and counting time) and sleeping.
//
// The timer fires at absolute counter values (deadlines), each exactly one
// period after the previous one. Re-arming with "10 ms from now" instead would
// add the interrupt's delay to every tick, and the clock would fall behind.
// =============================================================================

TICK_HZ :: 100 // timer interrupts per second

ticks:         u64 // timer ticks since IRQs were enabled
tick_period:   u64 // counter units per tick (counter frequency / TICK_HZ)
timer_base:    u64 // counter value when ticks was 0: tick k is at timer_base + k*tick_period
next_deadline: u64 // counter value of the next tick

timer_start :: proc "contextless" () {
	tick_period = timer.frequency() / TICK_HZ
	timer_base = timer.now()
	next_deadline = timer_base + tick_period
	timer.set_deadline(next_deadline)
	timer.enable()
}

// Sleep until the hardware counter reaches `deadline`.
sleep_until :: proc "contextless" (deadline: u64) {
	flags := arch.irq_save() // no interrupt between these steps
	t := &tasks[current]
	t.wake_at = deadline
	t.state = .Sleeping
	// Make the timer fire NOW: its interrupt sees we're not Running and
	// switches away immediately, instead of us halting until the next tick.
	timer.set_deadline(0)
	arch.irq_restore(flags) // <- the interrupt is taken here, and we're switched out

	// We continue here once woken and picked again. (The loop is a safety
	// net, in case the interrupt arrives a moment after unmasking.)
	for intrinsics.volatile_load(&t.state) == .Sleeping { arch.wait_for_interrupt() }
}

// Sleep for at least `ms` milliseconds. Rounds UP, so it never returns early.
sleep :: proc "contextless" (ms: u64) {
	freq := timer.frequency()
	sleep_until(timer.now() + (ms * freq + 999) / 1000)
}

// Called from the timer interrupt: every sleeper whose time has come becomes
// Ready. Returns one of them (or -1), so it can be run right away.
wake_sleepers :: proc "contextless" (now: u64) -> int {
	woken := -1
	for i in 0 ..< task_count {
		if tasks[i].state == .Sleeping && now >= tasks[i].wake_at {
			tasks[i].state = .Ready
			if woken < 0 { woken = i }
		}
	}
	return woken
}

// Program the timer for whichever comes first: the next regular tick (for
// preemption and counting time) or the earliest sleeper's wake time.
arm_timer :: proc "contextless" () {
	deadline := next_deadline
	for i in 0 ..< task_count {
		if tasks[i].state == .Sleeping && tasks[i].wake_at < deadline {
			deadline = tasks[i].wake_at
		}
	}
	timer.set_deadline(deadline)
}


package kernel

import "kernel:arch"
import "kernel:board"

import "kernel:drivers/timer"

// The kernel's clock, tickless. The ARM timer has one comparator: it
// interrupts when the counter reaches the deadline we set. There is no
// regular tick: arm_timer sets the deadline to the first thing that needs
// the CPU's attention, which is either
//   - the end of the running task's time slice (slice_end), or
//   - the earliest sleeping task's wake_at.
// When idle runs and nobody sleeps, nothing is due, and no interrupt comes.
// The time itself is always the counter: timer.now(), timer.micros().

RTC_DATA :: 0x000 // PL031 RTCDR: the current time, read-only

SLICE_MS :: 50 // how long a task runs before the next one gets a turn

NEVER :: max(u64) // a deadline the counter never reaches

slice_period: u64         // SLICE_MS in counter units
slice_end:    u64 = NEVER // counter value at which the running task's slice ends; idle has none
timer_irqs:   u64         // timer interrupts so far (to see how few there are)
el0_irqs:     u64         // the ones that arrived while a program ran at EL0
el0_pc:       u64         // where the last of those found it

boot_count: u64 // the counter when the timer started: uptime counts from here
boot_clock: u64 // the real-time clock then: seconds since 1970-01-01 (local time under QEMU's -rtc base=localtime)

// The wall clock now, in seconds since 1970. The RTC is read once at start;
// after that the counter keeps time (finer, and no device access per call).
clock_seconds :: proc "contextless" () -> u64 {
	return boot_clock + uptime_ms() / 1000
}

// Milliseconds since timer_start (the counter itself may have started earlier).
uptime_ms :: proc "contextless" () -> u64 {
	return (timer.now() - boot_count) * 1000 / timer.frequency()
}

timer_start :: proc "contextless" () {
	boot_count = timer.now()
	boot_clock = u64(arch.mmio_read32(board.RTC + RTC_DATA))
	slice_period = SLICE_MS * timer.frequency() / 1000
	arm_timer()
	timer.enable()
}

// Set the comparator to the earliest of: the slice's end, and every sleeping
// task's wake_at. Also what lowers the interrupt: the timer keeps it raised
// while counter >= deadline, and every deadline set here is in the future
// (sleepers already due were woken, an ended slice was renewed, first).
arm_timer :: proc "contextless" () {
	deadline := slice_end
	for t in tasks {
		if t.state == .Sleeping && t.wake_at < deadline { deadline = t.wake_at }
	}
	timer.set_deadline(deadline)
}

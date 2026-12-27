package timer

// =============================================================================
// The ARM generic timer, built into every ARM64 core. Two parts:
//   the counter     CNTVCT_EL0 counts up at a fixed rate from power-on
//   the comparator  CNTV_CVAL_EL0: when the counter reaches it, the timer
//                   raises its interrupt (board.TIMER_IRQ). The interrupt is
//                   level-triggered: it stays raised until the deadline is
//                   moved into the future again.
// All of it is CPU system registers, so the accesses are in boot/cpu.S.
// =============================================================================

foreign {
	@(link_name = "read_counter")       now          :: proc "c" () -> u64 ---          // counter value
	@(link_name = "counter_frequency")  frequency    :: proc "c" () -> u64 ---          // counts per second (CNTFRQ_EL0)
	@(link_name = "timer_set_deadline") set_deadline :: proc "c" (counter_value: u64) --- // fire when the counter reaches this
	@(link_name = "timer_set_control")  set_control  :: proc "c" (ctl: u64) ---         // bit 0 = enable, bit 1 = mask
}

enable :: proc "contextless" () { set_control(1) }

// Microseconds since power-on.
micros :: proc "contextless" () -> u64 { return now() * 1_000_000 / frequency() }

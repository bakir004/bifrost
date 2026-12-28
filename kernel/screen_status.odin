package kernel

import "base:intrinsics"
import "base:runtime"
import "kernel:drivers/timer"

// ---- Status bar: at the very bottom of the screen, one text row tall plus a
// bit of padding above and below. The text area is the whole rows that fit
// above it; the screen's height is rarely a whole number of rows, so a few
// pixels of background may be left between the two.
//
//   [ bifrost ]  shell   clock   idle  [ spin ]  clock4 00:01        [ up 00:00:07 ]
//    iris   subtle on surface      running task:              gold on overlay
//                                  dark on its own color
// (Colors: the STATUS_* and CLOCK_* roles in screen_theme.odin.)

bar_height :: proc "contextless" () -> int { return char_h() + 2 * (char_h() / 6) } // padding: 1/6 row each side
bar_top    :: proc "contextless" () -> int { return HEIGHT - bar_height() }
bar_text_y :: proc "contextless" () -> int { return bar_top() + char_h() / 6 }

// Draw `s` in the bar starting at column `c`: every column painted with `bg`
// over the bar's full height, so each part of the bar (a block, a gap) is drawn
// exactly once, without clearing first (no flicker). Returns the next column.
bar_text :: proc "contextless" (c: int, s: string, fg, bg: u32) -> int {
	top, y := bar_top(), bar_text_y()
	w, h := char_w(), char_h()
	for i in 0 ..< len(s) {
		x := (c + i) * w
		if x + w > WIDTH { return c + i }
		fill_rect(x, top, w, y - top, bg)             // above the text
		draw_glyph_at(s[i], x, y, fg, bg)
		fill_rect(x, y + h, w, HEIGHT - y - h, bg)    // below it
	}
	return c + len(s)
}

// Fill the bar from column `c` up to column `end` (and, at the last column,
// out to the screen's right edge) with the bar's background.
bar_gap :: proc "contextless" (c, end: int) {
	x0, x1 := c * char_w(), end * char_w()
	if end >= cols() { x1 = WIDTH }
	if x1 > x0 { fill_rect(x0, bar_top(), x1 - x0, HEIGHT - bar_top(), STATUS_BG) }
}

draw_status :: proc "contextless" () {
	c := bar_text(0, " bifrost ", STATUS_DARK, STATUS_LABEL)
	c = bar_text(c, " ", STATUS_DIM, STATUS_BG)
	for i in 0 ..< task_count {
		t := &tasks[i]
		if t.state == .Done || t.state == .Zombie { continue } // ended tasks leave the bar
		fg, bg := STATUS_DIM, STATUS_BG
		if i == current { fg, bg = STATUS_DARK, t.color } // the running task: a block in its color
		c = bar_text(c, " ", fg, bg)
		c = bar_text(c, t.name, fg, bg)
		if t.label_len > 0 {
			c = bar_text(c, " ", fg, bg)
			c = bar_text(c, string(t.label[:t.label_len]), fg, bg)
		}
		c = bar_text(c, " ", fg, bg)
		c = bar_text(c, " ", STATUS_DIM, STATUS_BG) // gap between tasks
	}
	bar_gap(c, cols() - CLOCK_WIDTH)
	draw_clock() // the right end
}

// The uptime block at the right end of the bar (blank if the clock task was
// ended). Drawn by the clock task every second, and by draw_status whenever
// the whole bar is redrawn (after a zoom, for example), so it's never missing.
draw_clock :: proc "contextless" () {
	if clock_slot < 0 { bar_gap(cols() - CLOCK_WIDTH, cols()); return }
	s := intrinsics.volatile_load(&ticks) / TICK_HZ // volatile: the timer interrupt changes it
	buf: [13]u8 = {' ', 'u', 'p', ' ', '0', '0', ':', '0', '0', ':', '0', '0', ' '}
	two_digits(buf[4:], s / 3600 % 100)
	two_digits(buf[7:], s / 60 % 60)
	two_digits(buf[10:], s % 60)
	c := bar_text(cols() - CLOCK_WIDTH, string(buf[:]), CLOCK_FG, CLOCK_BG)
	bar_gap(c, cols()) // the margin, out to the right edge
}

// ---- Spawned clocks (shell command `spawn`): each one shows how long IT has
// existed, measured from its own start, next to its name in the status bar.
stopwatch_task :: proc "c" () {
	// Everything here lives on this task's OWN stack: every spawned stopwatch
	// has its own `me`, `start` and `last`, even though they all run this code.
	me := current                  // we're running, so `current` is us
	start := timer.now()        // our own birth time
	freq := timer.frequency()
	for secs: u64 = 0; ; secs += 1 {
		t := &tasks[me]
		t.label = {'0', '0', ':', '0', '0', 0, 0, 0}
		two_digits(t.label[0:], secs / 60 % 100)
		two_digits(t.label[3:], secs % 60)
		t.label_len = 5
		draw_status()
		sleep_until(start + (secs + 1) * freq) // until our next whole second
	}
}

// ---- The clock task: shows the uptime at the right end of the status bar.
CLOCK_WIDTH :: 14 // " up 00:00:00 " (13) + a 1-column margin to the right edge
clock_slot := -1  // which task slot is the uptime clock (set in kmain)

clock_task :: proc "c" () {
	context = runtime.default_context() // a new task starts with no Odin context
	context.allocator = custom_allocator()

	for {
		draw_clock()
		s := intrinsics.volatile_load(&ticks) / TICK_HZ
		// Sleep until the tick that starts the next second.
		sleep_until(timer_base + (s + 1) * TICK_HZ * tick_period)
	}
}

two_digits :: proc "contextless" (out: []u8, n: u64) {
	out[0] = '0' + u8(n / 10)
	out[1] = '0' + u8(n % 10)
}

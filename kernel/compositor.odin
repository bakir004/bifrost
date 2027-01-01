package kernel

import "kernel:arch"
import "lib:abi"

// =============================================================================
// The compositor: what's on the screen.
//
// Programs draw their own windows. A window's pixels are pages in the
// PROGRAM's memory, at USER_WINDOW_BASE, mapped by window_create; the program
// writes them like any array. The kernel owns the screen: it draws the
// desktop, a frame around each window, and copies a window's pixels onto the
// screen when its program says a frame is ready (window_present).
//
// Every window is shown, overlapping, in STACKING ORDER: a doubly linked list
// from the front (on top) to the back. A new window goes to the front;
// raising a window (Tab, for now) unlinks it from wherever it is and puts it
// at the front: two pointer changes, no shifting.
//
//     front ──▶ [window2] ⇄ [window] ⇄ [...] ◀── back
//               (above = nil)               (below = nil)
//
// Nothing is drawn twice and nothing is drawn under something else: before a
// row is copied, the parts of it covered by windows ABOVE (frames included)
// are cut out, and only the visible spans are written.
// =============================================================================

Window :: struct {
	open: bool,
	x, y, w, h: int,    // where on the screen, in pixels; the frame is drawn OUTSIDE this
	above, below: ^Task, // its neighbours in the stacking order (nil: none)
	frame:  int,         // its frame's width: FRAME_WIDTH, or 0 for a borderless window
	hide_unfocused: bool, // all or nothing: drawn only while it has the focus
	mapped: uintptr,      // bytes of pixels mapped at USER_WINDOW_BASE: grows when the window does, never shrinks
	drawn_w, drawn_h: int, // the size of the last frame the program presented: its pixels are rows of drawn_w
}

MIN_W :: 160 // the smallest a window can be resized to
MIN_H :: 100

FRAME_COLOR :: 0x00_f5_e0_dc // Catppuccin Mocha's "rosewater": its lightest color (the focused window)
FRAME_DIM   :: 0x00_58_5b_70 // "surface2": every other window
FRAME_WIDTH :: 2
EMPTY_COLOR :: 0x00_00_00_00 // a window before its first frame

front, back: ^Task // the stacking order's ends: nil when there are no windows

// The focused window's task: it gets the keys, and it's always the front one.
// nil = nothing focused. Losing the focus changes nothing on the screen,
// except for an all-or-nothing window, which disappears.
focused: ^Task

// Is t's window drawn at all?
shown :: proc "contextless" (t: ^Task) -> bool {
	return !t.window.hide_unfocused || t == focused
}

// ---- The stacking order (a doubly linked list) -------------------------------

push_front :: proc "contextless" (t: ^Task) {
	t.window.above = nil
	t.window.below = front
	if front != nil { front.window.above = t } else { back = t }
	front = t
}

unlink :: proc "contextless" (t: ^Task) {
	w := &t.window
	if w.above != nil { w.above.window.below = w.below } else { front = w.below }
	if w.below != nil { w.below.window.above = w.above } else { back = w.above }
	w.above, w.below = nil, nil
}

// Bring t's window to the front. What it now covers needn't be redrawn (it's
// simply under t); t itself is drawn whole: frame and last frame.
raise :: proc "contextless" (t: ^Task) {
	if t == front { return }
	unlink(t)
	push_front(t)
	draw_window(t)
}

// ---- Focus ---------------------------------------------------------------------

// Give t the focus: it goes to the front (and is drawn there) and gets the
// keys from now on. The window that had the focus keeps its place; if it's
// all-or-nothing, it disappears.
focus :: proc "contextless" (t: ^Task) {
	if t == focused { return }
	old := focused
	focused = t
	if t != front {
		unlink(t)
		push_front(t)
	}
	draw_window(t)
	if old != nil {
		if old.window.hide_unfocused { erase(old) } else { draw_frame(old) } // its frame goes dim
		poke(old) // it may care (the launcher closes when it loses the focus)
	}
}

// Take the focus away (Esc): no window gets keys. The screen stays as it
// is, except an all-or-nothing window, which disappears.
unfocus :: proc "contextless" () {
	old := focused
	focused = nil
	if old != nil {
		if old.window.hide_unfocused { erase(old) } else { draw_frame(old) }
		poke(old)
	}
}

// Can Cmd+N switch to t? It has a window with a frame (borderless ones, like
// the taskbar, are part of the desktop, not something you switch to).
switchable :: proc "contextless" (t: ^Task) -> bool {
	return t.state != .Dead && t.window.open && t.window.frame > 0
}

// The Cmd+N number of each task: switchable tasks counted 1, 2, 3, ... in
// the task list's order; 0 if t isn't switchable. tasks() reports it, and the
// taskbar lists switchable tasks in the same order, so Cmd+N is the Nth name
// on the strip.
switch_number :: proc "contextless" (t: ^Task) -> int {
	if !switchable(t) { return 0 }
	n := 0
	for other, i in tasks {
		if i == IDLE || !switchable(other) { continue }
		n += 1
		if other == t { return n }
	}
	return 0
}

// Cmd+N: focus the Nth switchable task's window, if there is one.
focus_number :: proc "contextless" (number: int) {
	n := 0
	for t, i in tasks {
		if i == IDLE || !switchable(t) { continue }
		n += 1
		if n == number { focus(t); return }
	}
}

// ---- Moving --------------------------------------------------------------------

// Move t's window by (dx, dy), stopping at the screen's edges (frame
// included). The program isn't told: its pixels don't change, only where
// they're drawn. The old place gets the desktop back, then every window is
// drawn again from the back, t at its new place.
move_window :: proc "contextless" (t: ^Task, dx, dy: int) {
	w := &t.window
	f := w.frame
	x := clamp(w.x + dx, f, WIDTH - w.w - f)
	y := clamp(w.y + dy, f, HEIGHT - w.h - f)
	if x == w.x && y == w.y { return } // at the edge already
	old := outer(t)
	w.x, w.y = x, y
	repaint_union(old, outer(t)) // where it was and where it is, each pixel once
}

// Resize t's window by (dw, dh): its right and bottom edges move; at least
// MIN_W × MIN_H, at most up to the screen's edge. Bigger: more pages are
// mapped first, so the program can draw the new size. Then the program is
// poked: it reads window_size and draws again. Until it presents, the old
// frame is shown clipped or padded (compose).
resize_window :: proc "contextless" (t: ^Task, dw, dh: int) {
	context = kernel_context() // map_page may allocate a page table
	w := &t.window
	f := w.frame
	nw := clamp(w.w + dw, MIN_W, WIDTH - w.x - f)
	nh := clamp(w.h + dh, MIN_H, HEIGHT - w.y - f)
	if nw == w.w && nh == w.h { return }
	need := uintptr(nw * nh * 4)
	for w.mapped < need { // map what's missing, a page at a time
		if map_page(t.table, USER_WINDOW_BASE + w.mapped, USER_DATA) == 0 { return } // out of pages: stay as it is
		w.mapped += PAGE_SIZE
	}
	arch.sync_table()
	old := outer(t)
	w.w, w.h = nw, nh
	repaint_union(old, outer(t)) // new area: the window's own background until it redraws
	poke(t)
}

// ---- Syscalls ------------------------------------------------------------------

// Open a window for the running program. Maps w × h × 4 bytes of fresh,
// zeroed pages at USER_WINDOW_BASE in its table, puts it at the front, and
// returns that address.
sys_window_create :: proc "contextless" (x, y, w, h, flags: u64) -> u64 {
	context = kernel_context()
	t := tasks[current]
	if t.table == &arch.level1 || t.window.open { return SYS_ERROR } // programs only, one each
	if flags &~ (abi.WINDOW_BORDERLESS | abi.WINDOW_HIDE_UNFOCUSED | abi.WINDOW_FOCUS) != 0 { return SYS_ERROR } // no flags we don't know
	fw: u64 = 0 if flags & abi.WINDOW_BORDERLESS != 0 else FRAME_WIDTH
	// Inside the screen with its frame. Bounded one at a time, so nothing
	// below can overflow or wrap around (these are unsigned).
	if w == 0 || h == 0 || w > WIDTH || h > HEIGHT || x > WIDTH || y > HEIGHT { return SYS_ERROR }
	if x < fw || y < fw { return SYS_ERROR }
	if x + w + fw > WIDTH || y + h + fw > HEIGHT { return SYS_ERROR }

	size := uintptr(w * h * 4)
	for va := uintptr(USER_WINDOW_BASE); va < USER_WINDOW_BASE + size; va += PAGE_SIZE {
		if map_page(t.table, va, USER_DATA) == 0 {
			return SYS_ERROR // out of pages: what was mapped is freed when the program ends
		}
	}
	arch.sync_table()
	t.window = {open = true, x = int(x), y = int(y), w = int(w), h = int(h), frame = int(fw), hide_unfocused = flags & abi.WINDOW_HIDE_UNFOCUSED != 0,
		mapped = (size + PAGE_SIZE - 1) &~ (PAGE_SIZE - 1), drawn_w = int(w), drawn_h = int(h)} // whole pages were mapped
	push_front(t)  // in front, but not focused: keys stay where they were
	if flags & abi.WINDOW_FOCUS != 0 {
		focus(t) // unless it asked for the keys: a window you just opened
	} else {
		draw_window(t) // its pages are zeroed: an empty (black) window inside its frame (if it's shown at all)
	}
	return u64(USER_WINDOW_BASE)
}

// The program finished a frame: copy the visible parts of its window onto
// the screen. Returns 1 if any of it is visible, 0 if it's entirely covered.
// w × h is the size the program drew the frame for (0 × 0: the window's size
// now). After a resize it may still be the old size: the compositor then
// shows that frame clipped or padded, never read with the wrong row width.
sys_window_present :: proc "contextless" (w, h: u64) -> u64 {
	t := tasks[current]
	win := &t.window
	if !win.open { return SYS_ERROR }
	dw, dh := int(w), int(h)
	if dw == 0 && dh == 0 { dw, dh = win.w, win.h }
	if dw <= 0 || dh <= 0 || dw > WIDTH || dh > HEIGHT || uintptr(dw * dh * 4) > win.mapped { return SYS_ERROR }
	win.drawn_w, win.drawn_h = dw, dh
	return 1 if compose(t) else 0
}

sys_window_size :: proc "contextless" () -> u64 {
	t := tasks[current]
	if !t.window.open { return SYS_ERROR }
	return u64(t.window.w) << 32 | u64(t.window.h)
}

// A task's window has gone (its program ended): take it out of the stacking
// order, paint the desktop where it was, and redraw every window from the back
// to the front. Each draws only what nothing above it covers, so the windows
// that were under it show through, and nothing is written twice.
window_closed :: proc "contextless" (t: ^Task) {
	had_focus := t == focused
	if had_focus { focused = nil }
	unlink(t)
	t.window.open = false
	erase(t)
	// It had the keys: hand them to the window in front of what's left
	// (skipping borderless ones: the taskbar isn't something you type into).
	if had_focus {
		for c := front; c != nil; c = c.window.below {
			if c.window.frame > 0 { focus(c); break }
		}
	}
}

// Take t's window (frame included) off the screen: paint the desktop where it
// was, then redraw every shown window from the back to the front. Each draws
// only what nothing above it covers, so whatever was under t shows through.
// Call it once t is no longer drawn: closed (unlinked), or hidden (unfocused).
erase :: proc "contextless" (t: ^Task) {
	r := outer(t)
	repaint(r.x, r.y, r.w, r.h) // t is unlinked or not shown: what's under it appears
}

// ---- Repainting a rectangle: every pixel once, with its final color ---------
// Moving a window used to fill its old place with the desktop and then redraw
// every window from the back. QEMU shows the framebuffer whenever it likes,
// so it sometimes caught the in-between state: flicker. repaint instead goes
// through the windows front to back and gives each pixel to the first one
// that has it (its frame or its content); what none has gets the desktop.
// Nothing is drawn twice, so no wrong color is ever on the screen.

Rect :: struct { x, y, w, h: int }

// t's window with its frame.
outer :: proc "contextless" (t: ^Task) -> Rect {
	w := t.window
	return {w.x - w.frame, w.y - w.frame, w.w + 2 * w.frame, w.h + 2 * w.frame}
}

// Repaint the smallest rectangle that holds both a and b.
repaint_union :: proc "contextless" (a, b: Rect) {
	x0, y0 := min(a.x, b.x), min(a.y, b.y)
	x1, y1 := max(a.x + a.w, b.x + b.w), max(a.y + a.h, b.y + b.h)
	repaint(x0, y0, x1 - x0, y1 - y0)
}

repaint :: proc "contextless" (x, y, w, h: int) {
	x0, x1 := max(x, 0), min(x + w, WIDTH)
	y0, y1 := max(y, 0), min(y + h, HEIGHT)
	if x0 >= x1 { return }
	for row in y0 ..< y1 {
		free: [MAX_SPANS]Span = --- // the parts of this row no window has claimed yet (not zeroed)
		free[0] = {x0, x1}
		n := 1
		for t := front; t != nil && n > 0; t = t.window.below {
			if !shown(t) { continue }
			o := outer(t)
			if row < o.y || row >= o.y + o.h { continue }
			kept: [MAX_SPANS]Span = --- // not zeroed: filled before it is read (zeroing is a slow byte loop here)
			m := 0
			for s in free[:n] {
				a, b := max(s.x0, o.x), min(s.x1, o.x + o.w)
				if a >= b { kept[m] = s; m += 1; continue } // t isn't on this span
				paint_window_span(t, row, a, b)
				if s.x0 < a && m < MAX_SPANS { kept[m] = {s.x0, a}; m += 1 } // still free: left of t
				if b < s.x1 && m < MAX_SPANS { kept[m] = {b, s.x1}; m += 1 } // and right of it
			}
			for i in 0 ..< m { free[i] = kept[i] } // only what's used: a whole-array copy is a 1 KB byte loop
			n = m
		}
		for s in free[:n] { // no window here: the desktop
			for &p in framebuffer[row * WIDTH + s.x0:][:s.x1 - s.x0] { p = BACKGROUND }
		}
	}
}

// Screen row `row`, columns [a, b), all inside t's outer rectangle: its
// frame where the frame is, its last frame's pixels where the content is.
paint_window_span :: proc "contextless" (t: ^Task, row, a, b: int) {
	w := t.window
	frame: u32 = FRAME_COLOR if t == focused else FRAME_DIM
	fill :: proc "contextless" (row, a, b: int, color: u32) {
		if a < b { for &p in framebuffer[row * WIDTH + a:][:b - a] { p = color } }
	}
	if row < w.y || row >= w.y + w.h { fill(row, a, b, frame); return } // a top or bottom frame row
	cx0, cx1 := max(a, w.x), min(b, w.x + w.w) // the content part
	fill(row, a, min(b, w.x), frame)            // left frame
	fill(row, max(a, w.x + w.w), b, frame)      // right frame
	if cx0 >= cx1 { return }
	r, col, count := row - w.y, cx0 - w.x, cx1 - cx0
	have := 0
	if r < w.drawn_h { have = clamp(w.drawn_w - col, 0, count) } // what the last frame has
	if have > 0 { copy_window_bytes(t, r, col, have) }
	if have < count { fill(row, cx0 + have, cx1, pad_color(t)) } // grown past it: until the program redraws
}

// What to show where a window has grown past its last frame: that frame's
// top-left pixel, usually its background, so the new strip doesn't flash.
pad_color :: proc "contextless" (t: ^Task) -> u32 {
	p := translate(t.table, USER_WINDOW_BASE)
	return (^u32)(p)^ & 0x00ff_ffff if p != 0 else BACKGROUND
}

// ---- Drawing, with what's covered cut out ------------------------------------

Span :: struct { x0, x1: int } // [x0, x1) of one screen row
MAX_SPANS :: 64

// The parts of screen row `y`, between x0 and x1, that no window ABOVE t
// covers (their frames included). Writes them into `out`; returns how many.
visible_spans :: proc "contextless" (t: ^Task, y, x0, x1: int, out: ^[MAX_SPANS]Span) -> int {
	out[0] = {x0, x1}
	n := 1
	for a := t.window.above; a != nil && n > 0; a = a.window.above {
		if !shown(a) { continue } // a hidden window covers nothing
		aw := a.window
		ax0, ax1 := aw.x - aw.frame, aw.x + aw.w + aw.frame
		if y < aw.y - aw.frame || y >= aw.y + aw.h + aw.frame { continue } // not on this row
		// Cut [ax0, ax1) out of every span: a span loses its middle, a side, or all of it.
		kept: [MAX_SPANS]Span = --- // not zeroed: filled before it is read (zeroing is a slow byte loop here)
		m := 0
		for s in out[:n] {
			if ax1 <= s.x0 || ax0 >= s.x1 { kept[m] = s; m += 1; continue } // no overlap
			if s.x0 < ax0 && m < MAX_SPANS { kept[m] = {s.x0, ax0}; m += 1 } // the part to its left
			if ax1 < s.x1 && m < MAX_SPANS { kept[m] = {ax1, s.x1}; m += 1 } // the part to its right
		}
		for i in 0 ..< m { out[i] = kept[i] } // only what's used: a whole-array copy is a 1 KB byte loop
		n = m
	}
	return n
}

// Draw t's frame (clipped) and its last frame (compose).
draw_window :: proc "contextless" (t: ^Task) {
	if !shown(t) { return }
	draw_frame(t)
	compose(t)
}

// Just the frame: light if t has the focus (it gets the keys), dim if not.
draw_frame :: proc "contextless" (t: ^Task) {
	if !shown(t) { return }
	w := t.window
	f := w.frame // 0 for a borderless window: these draw nothing
	color: u32 = FRAME_COLOR if t == focused else FRAME_DIM
	l, r := w.x - f, w.x + w.w + f
	fill_visible(t, l, w.y - f, r - l, f, color) // top
	fill_visible(t, l, w.y + w.h, r - l, f, color) // bottom
	fill_visible(t, l, w.y, f, w.h, color)       // left
	fill_visible(t, w.x + w.w, w.y, f, w.h, color) // right
}

// Fill a rectangle that belongs to t's window, except where windows above cover it.
fill_visible :: proc "contextless" (t: ^Task, x, y, w, h: int, color: u32) {
	spans: [MAX_SPANS]Span = --- // not zeroed: filled before it is read (zeroing is a slow byte loop here)
	for row in y ..< y + h {
		n := visible_spans(t, row, x, x + w, &spans)
		for s in spans[:n] {
			for &p in framebuffer[row * WIDTH + s.x0:][:s.x1 - s.x0] { p = color }
		}
	}
}

// Copy the visible parts of t's window onto the screen. Works for ANY task,
// not only the running one: it reads the pages through their physical
// addresses (looked up in t's own table), so t's table needn't be the active
// one. Returns whether anything was visible.
compose :: proc "contextless" (t: ^Task) -> bool {
	if !shown(t) { return false }
	w := t.window
	spans: [MAX_SPANS]Span = --- // not zeroed: filled before it is read (zeroing is a slow byte loop here)
	any := false
	for row in 0 ..< w.h {
		n := visible_spans(t, w.y + row, w.x, w.x + w.w, &spans)
		for s in spans[:n] {
			any = true
			// What the last frame has for this span (it was drawn drawn_w ×
			// drawn_h: after a resize, maybe smaller); the rest is background.
			col, count := s.x0 - w.x, s.x1 - s.x0
			have := 0
			if row < w.drawn_h { have = clamp(w.drawn_w - col, 0, count) }
			if have > 0 { copy_window_bytes(t, row, col, have) }
			if have < count {
				pad := pad_color(t)
				for &p in framebuffer[(w.y + row) * WIDTH + s.x0 + have:][:count - have] { p = pad }
			}
		}
	}
	return any
}

// Copy `count` pixels of window row `row`, starting at its column `col`,
// to where they go on the screen. The bytes may cross page boundaries in the
// program's memory: copied piece by piece, each through its physical address.
copy_window_bytes :: proc "contextless" (t: ^Task, row, col, count: int) {
	w := t.window
	dst := uintptr(&framebuffer[(w.y + row) * WIDTH + w.x + col])
	va  := USER_WINDOW_BASE + uintptr((row * w.drawn_w + col) * 4) // the frame's rows are drawn_w wide
	end := va + uintptr(count * 4)
	for va < end {
		n := min(end - va, PAGE_SIZE - (va & (PAGE_SIZE - 1))) // up to the end of this page
		arch.copy_bytes(rawptr(dst), rawptr(translate(t.table, va)), uint(n)) // 64 bytes a round (cpu.S)
		dst += n
		va  += n
	}
}

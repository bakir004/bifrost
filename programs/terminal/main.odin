package terminal

import "base:intrinsics"
import "lib:abi"
import "lib:font"
import "lib:numfmt"
import "programs:std"

// The terminal: a window that draws a grid of character cells and nothing
// else. Its size comes from the window and the regular font. The grid lives
// in shared memory (shm_create) that it offers to its child; the child writes
// the cells and the cursor, bumps `changes` and notify()s the terminal, which
// redraws when `changes` moved. Keys
// the terminal gets (it's the focused window) go to the child through the
// grid's key ring, with a notify.
//
// Scrollback is the terminal's: whoever writes the grid saves each row that
// scrolls off into the ring after the cells, and the terminal chooses which
// rows to SHOW. Shift+Up / Shift+Down move the view one row back or forward
// (the child never sees those keys); any other key jumps back to the live
// grid, where the typing happens.
//
// When the shell ends (quit), the kernel wakes us and we end too: the
// window closes with us. Ctrl+C stops the program the shell is running
// (header.foreground), with kill: it's our grandchild, so we may.

X   :: (abi.SCREEN_W - W) / 2 // in the middle of the screen
Y   :: (abi.SCREEN_H - H) / 2
W   :: 1376 // 80 cells of 17 px + 2 × PAD
H   :: 784  // 24 cells of 32 px + 2 × PAD
PAD :: 8    // around the grid

// The grid's room: as many cells as the whole screen could show, so the
// window can be resized up to full screen without moving anything.
MAX_COLS :: (abi.SCREEN_W - 2 * PAD) / font.CELL_W // 168
STRIDE   :: MAX_COLS + 1 // a row in memory: the cells, then one cell of row flags (abi.ROW_WRAPPED)
MAX_ROWS :: (abi.SCREEN_H - 2 * PAD) / font.CELL_H // 54

// What's shown now: from the window's size (a partial cell at the edge stays empty).
win_w, win_h := W, H
cols, rows: int

HISTORY_ROWS :: 500 // rows kept for scrolling back

BG     :: 0x00_19_17_24 // Rosé Pine "base"
DIM    :: 0x00_6e_6a_86 // "muted": the "scrolled back" label
CURSOR :: 0x00_eb_bc_ba // "rose"

// The header and the cells right after it: the layout lib:abi describes.
Grid :: struct {
	header:  abi.Grid_Header,
	cells:   [STRIDE * MAX_ROWS]abi.Cell,     // row r at r * STRIDE (abi: stride)
	history: [HISTORY_ROWS * STRIDE]abi.Cell, // the scrollback ring (abi: history_rows)
}
grid: ^Grid // in pages from shm_create
back: int   // how many rows the view is scrolled back (0: the live grid)

// Linux key codes the terminal keeps for itself
KEY_LEFTSHIFT  :: 42
KEY_RIGHTSHIFT :: 54
KEY_LEFTCTRL   :: 29
KEY_RIGHTCTRL  :: 97
KEY_C          :: 46
KEY_UP         :: 103
KEY_DOWN       :: 108
shift_held, ctrl_held: bool

@(export, link_name = "program_main")
main :: proc "c" () {
	pixels := std.window_create(X, Y, W, H, focus = true)
	if pixels == nil {
		std.write("terminal: refused\n")
		return
	}
	grid = (^Grid)(std.shm_create(size_of(Grid)))
	if grid == nil {
		std.write("terminal: no shared memory\n")
		return
	}
	cols, rows = fit(W, H)
	grid.header = {magic = abi.GRID_MAGIC, version = abi.GRID_VERSION, cols = u32(cols), rows = u32(rows),
		renderer = std.getpid(), history_rows = HISTORY_ROWS, stride = STRIDE, max_rows = MAX_ROWS}
	draw(pixels) // empty, with the cursor at (0, 0)
	std.window_present()

	// The shell gets the grid at spawn: it's its stdio, and the header says
	// whom to notify (renderer). Its own children inherit it.
	buf: [96]u8
	child := std.spawn_sharing("shell", 0, grid)
	std.write(numfmt.format(buf[:], "terminal: grid at {x}, {} bytes; shell is pid {}\n",
		u64(uintptr(grid)), u64(size_of(Grid)), child))
	drawn := grid.header.changes // what the window shows

	// Woken by a key (we're focused) or by the child (the grid changed):
	// pass keys on to the child through the ring, and redraw.
	for {
		std.wait_notify()
		if !alive(child) { return } // the shell quit (or crashed): the terminal closes too (its window goes with it)
		resized := false
		if p, w, h := std.window_size(); w != win_w || h != win_h { // Cmd+Alt+Arrow: new size
			pixels, win_w, win_h = p, w, h
			resize_grid(child)
			resized = true
		}
		forwarded := false
		moved := false // the view scrolled: redraw even if the grid didn't change
		for {
			ev, got := std.next_key()
			if !got { break }
			if ev.code == KEY_LEFTSHIFT || ev.code == KEY_RIGHTSHIFT { shift_held = ev.value != abi.KEY_RELEASED }
			if ev.code == KEY_LEFTCTRL || ev.code == KEY_RIGHTCTRL { ctrl_held = ev.value != abi.KEY_RELEASED }
			// Ctrl+C with a program running: stop it (the shell is asleep in
			// wait(); it wakes with EXIT_KILLED). At the prompt the key goes to
			// the shell, which drops the line it was typing.
			if ctrl_held && ev.code == KEY_C {
				fg := intrinsics.atomic_load_explicit(&grid.header.foreground, .Acquire)
				if fg != 0 {
					if ev.value == abi.KEY_PRESSED { std.kill(fg) }
					continue
				}
			}
			if shift_held && (ev.code == KEY_UP || ev.code == KEY_DOWN) { // ours: scroll the view
				if ev.value != abi.KEY_RELEASED {
					saved := saved_rows()
					back = min(back + 1, saved) if ev.code == KEY_UP else max(back - 1, 0)
					moved = true
				}
				continue
			}
			if ev.value != abi.KEY_RELEASED && ev.char != 0 || ev.code == 28 { // typing: back to the live grid
				if back != 0 { back, moved = 0, true }
			}
			h := &grid.header
			if h.key_head - intrinsics.atomic_load_explicit(&h.key_tail, .Acquire) == abi.GRID_KEYS { continue } // child's behind: drop it
			h.keys[h.key_head % abi.GRID_KEYS] = ev
			intrinsics.atomic_store_explicit(&h.key_head, h.key_head + 1, .Release) // the key is written before the child can see it
			forwarded = true
		}
		if forwarded { // to whoever reads the keys now; the shell if that program has ended
			reader := intrinsics.atomic_load_explicit(&grid.header.reader, .Acquire)
			if reader == 0 || !std.notify(reader) { std.notify(child) }
		}
		// Redraw only if the grid changed since the last draw: waking up just
		// to pass keys on changes nothing on screen.
		now := intrinsics.atomic_load_explicit(&grid.header.changes, .Acquire)
		if now != drawn || moved || resized {
			drawn = now
			draw(pixels)
			std.window_present()
		}
	}
}

// How many scrolled-off rows the ring still holds.
saved_rows :: proc "contextless" () -> int {
	return int(min(intrinsics.atomic_load_explicit(&grid.header.history_count, .Acquire), HISTORY_ROWS))
}

// How many cells fit in a w × h window.
fit :: proc "contextless" (w, h: int) -> (c, r: int) {
	return clamp((w - 2 * PAD) / font.CELL_W, 1, MAX_COLS), clamp((h - 2 * PAD) / font.CELL_H, 1, MAX_ROWS)
}

// The window changed size: rewrap all the text (scrollback and screen) to
// the new width, keep the cursor in its place in its line, and tell the
// foreground program (Unix: SIGWINCH) so it can find its place again.
resize_grid :: proc "contextless" (child: u64) {
	h := &grid.header
	old_cols, old_rows := cols, rows
	cols, rows = fit(win_w, win_h)
	reflow(old_cols, old_rows)
	back = 0 // the rows moved: show the live grid
	h.cols, h.rows = u32(cols), u32(rows)
	intrinsics.atomic_store_explicit(&h.changes, h.changes + 1, .Release)
	reader := intrinsics.atomic_load_explicit(&h.reader, .Acquire)
	if reader == 0 || !std.notify(reader) { std.notify(child) }
}

// The rewrapped rows, oldest first, in a ring (older ones than it holds are
// dropped: they wouldn't fit in the scrollback anyway).
OUT_ROWS :: HISTORY_ROWS + MAX_ROWS
@(private="file") out: [OUT_ROWS * STRIDE]abi.Cell
@(private="file") out_total: int // rows written to `out`, ever (row k is in slot k % OUT_ROWS)

@(private="file")
out_row :: proc "contextless" (k: int) -> []abi.Cell { return out[(k % OUT_ROWS) * STRIDE:][:STRIDE] }

// Row i of the text as it is now: the saved rows (oldest first), then the grid's.
@(private="file")
source_row :: proc "contextless" (i, saved, count: int) -> []abi.Cell {
	if i < saved { return grid.history[((count - saved + i) % HISTORY_ROWS) * STRIDE:][:STRIDE] }
	return grid.cells[(i - saved) * STRIDE:][:STRIDE]
}

// Join rows that wrapped (ROW_WRAPPED) back into lines, cut each line again
// every `cols` cells into `out`, then put the newest rows back on screen and
// the rest in the scrollback.
reflow :: proc "contextless" (old_cols, old_rows: int) {
	h := &grid.header
	saved, count := saved_rows(), int(h.history_count)
	// The grid's rows that hold something: up to the cursor, or further down
	// if there's text below it.
	used := int(h.cursor_row) + 1
	for r in used ..< old_rows {
		for c in grid.cells[r * STRIDE:][:old_cols] { if c.char != 0 { used = r + 1; break } }
	}
	total := saved + used
	cursor_at := saved + int(h.cursor_row) // the cursor's row, as a source row
	new_row, new_col := -1, 0              // and where it ends up
	out_total = 0
	for i := 0; i < total; {
		first := i // a line: rows first .. last, each but the last wrapped
		for i < total - 1 && source_row(i, saved, count)[STRIDE - 1].char & abi.ROW_WRAPPED != 0 { i += 1 }
		last := i
		i += 1
		// Its length: every wrapped row is full (old_cols cells), the last
		// one ends after its last character.
		tail := 0
		for c, k in source_row(last, saved, count)[:old_cols] { if c.char != 0 { tail = k + 1 } }
		length := (last - first) * old_cols + tail
		n := max(1, (length + cols - 1) / cols) // rows at the new width
		if cursor_at >= first && cursor_at <= last { // the cursor keeps its place in the line
			at := (cursor_at - first) * old_cols + int(h.cursor_col)
			n = max(n, at / cols + 1)
			new_row, new_col = out_total + at / cols, at % cols
		}
		for r in 0 ..< n {
			dst := out_row(out_total)
			for &c in dst { c = {} }
			for c in 0 ..< cols {
				k := r * cols + c // the k-th cell of the line
				if k >= length { break }
				dst[c] = source_row(first + k / old_cols, saved, count)[k % old_cols]
			}
			if r < n - 1 { dst[STRIDE - 1].char = abi.ROW_WRAPPED }
			out_total += 1
		}
	}
	// The screen shows the last `rows` rows, moved down if needed so the
	// cursor is on it; the rows above go to the scrollback.
	oldest := max(0, out_total - OUT_ROWS)
	top := max(oldest, out_total - rows)
	if new_row >= 0 && new_row - top >= rows { top = new_row - rows + 1 }
	if new_row >= 0 && new_row < top { top = new_row }
	from := max(oldest, top - HISTORY_ROWS)
	for k in from ..< top { copy(grid.history[(k - from) * STRIDE:][:STRIDE], out_row(k)) }
	h.history_count = u32(top - from)
	for r in 0 ..< MAX_ROWS {
		dst := grid.cells[r * STRIDE:][:STRIDE]
		if r < rows && top + r < out_total { copy(dst, out_row(top + r)) } else { for &c in dst { c = {} } }
	}
	if new_row < 0 { new_row, new_col = min(out_total, top + rows - 1), 0 } // (the cursor was off the grid)
	h.cursor_row, h.cursor_col = u32(new_row - top), u32(new_col)
}

// Draw the view, then the cursor as a block over its cell. The view is a
// window onto one long list: the saved rows (oldest first), then the live
// grid's rows. Scrolled `back` rows, screen row r shows list row
// saved - back + r.
draw :: proc "contextless" (pixels: []u32) {
	for &p in pixels { p = BG }
	saved := saved_rows()
	back = min(back, saved) // the ring may have been reset, never grown past it
	count := int(grid.header.history_count)
	for r in 0 ..< rows {
		v := saved - back + r // which list row
		row: []abi.Cell
		if v < saved { // a saved row: the oldest one kept is number count - saved
			slot := (count - saved + v) % HISTORY_ROWS
			row = grid.history[slot * STRIDE:][:cols]
		} else {
			g := v - saved
			row = grid.cells[g * STRIDE:][:cols]
		}
		for c, col in row {
			if c.char == 0 { continue }
			color := u32(c.r) << 16 | u32(c.g) << 8 | u32(c.b)
			font.draw_glyph(pixels, win_w, PAD + col * font.CELL_W, PAD + r * font.CELL_H, c.char, color)
		}
	}
	if back > 0 { // say so, top right, so the view isn't mistaken for the live grid
		buf: [32]u8
		label := numfmt.format(buf[:], "[{} of {} rows back]", back, saved)
		x := win_w - PAD - len(label) * font.CELL_W
		for i in 0 ..< len(label) { font.draw_glyph(pixels, win_w, x + i * font.CELL_W, PAD, label[i], DIM) }
	}
	// The cursor: a block over its whole cell, with the character under it
	// (if any) drawn again in the background color, so it reads inverted.
	// Only where its row is on screen: scrolled back, it may be below the view.
	col, grow := int(grid.header.cursor_col), int(grid.header.cursor_row)
	row := grow + back
	if col >= cols || grow >= rows || row >= rows { return } // nonsense, or out of view: no cursor
	cx := PAD + col * font.CELL_W
	cy := PAD + row * font.CELL_H
	for y in cy ..< cy + font.CELL_H {
		for x in cx ..< cx + font.CELL_W { pixels[y * win_w + x] = CURSOR }
	}
	if c := grid.cells[grow * STRIDE + col]; c.char != 0 {
		font.draw_glyph(pixels, win_w, cx, cy, c.char, BG)
	}
}

// Is task `pid` still running? The kernel wakes us when our child ends; the
// task list (which leaves out ended tasks) tells us it did.
alive :: proc "contextless" (pid: u64) -> bool {
	@(static) list: [64]abi.Task_Info
	for t in std.tasks(list[:]) { if t.pid == pid { return true } }
	return false
}

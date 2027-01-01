package std

import "base:intrinsics"
import "lib:abi"

// =============================================================================
// Text into a terminal's grid. A program started with a grid shared at spawn
// (its "stdio") has write() go here instead of the serial port. All the text
// state (cursor, cells) is in the grid itself, so a child that inherits the
// grid carries on exactly where its parent stopped.
// =============================================================================

// Where spawn mapped a shared region for us (0 = none). start.S stores x1 here
// before program_main runs.
@(export, link_name = "std_stdio")
stdio_addr: uintptr

text_color := [3]u8{0xe0, 0xde, 0xf4} // Rosé Pine "text" // what term_write colors new characters

// Our terminal's grid, or nil if we're not in one (no region, or it isn't a
// grid of the version we know).
stdio :: proc "contextless" () -> ^abi.Grid_Header {
	if stdio_addr == 0 { return nil }
	h := (^abi.Grid_Header)(stdio_addr)
	if h.magic != abi.GRID_MAGIC || h.version != abi.GRID_VERSION { return nil }
	return h
}

// All the cell rows: max_rows rows of `stride` cells (row r starts at r * stride).
grid_cells :: proc "contextless" (h: ^abi.Grid_Header) -> []abi.Cell {
	return ([^]abi.Cell)(uintptr(h) + size_of(abi.Grid_Header))[:h.stride * h.max_rows]
}

// The scrollback ring: history_rows rows of `stride` cells, right after the cells.
grid_history :: proc "contextless" (h: ^abi.Grid_Header) -> []abi.Cell {
	return ([^]abi.Cell)(uintptr(h) + size_of(abi.Grid_Header) + uintptr(h.stride * h.max_rows) * size_of(abi.Cell))[:h.stride * h.history_rows]
}

set_color :: proc "contextless" (r, g, b: u8) { text_color = {r, g, b} }

// Write s at the cursor: '\n' starts a new row, '\b' steps back and clears
// that cell, printable characters fill the cell and move on, wrapping at the
// last column. When the rows run out, everything scrolls up one row.
term_write :: proc "contextless" (h: ^abi.Grid_Header, s: string) {
	cells := grid_cells(h)
	cols, rows, stride := int(h.cols), int(h.rows), int(h.stride)
	if cols == 0 || rows == 0 || cols >= stride || rows > int(h.max_rows) { return } // not a grid we can write (the last cell of a row is its flags)
	// The terminal may have just been made smaller: keep the cursor inside.
	col, row := min(int(h.cursor_col), cols - 1), min(int(h.cursor_row), rows - 1)
	for i in 0 ..< len(s) {
		c := s[i]
		switch {
		case c == '\n':
			if row < rows { cells[row * stride + stride - 1].char &~= abi.ROW_WRAPPED } // this row ends here: a hard break
			col, row = 0, row + 1
			if row > rows { // a newline on the (full) extra row: scroll now
				scroll(h, cells, stride, rows)
				row = rows
			}
		case c == '\b':
			if col > 0 {
				col -= 1
			} else if row > 0 {
				col, row = cols - 1, row - 1
			}
			if row < rows { cells[row * stride + col] = {} }
		case c >= ' ' && c <= '~':
			if row >= rows { // the last character filled the last row: make room first
				scroll(h, cells, stride, rows)
				row = rows - 1
			}
			cells[row * stride + col] = {c, text_color[0], text_color[1], text_color[2]}
			col += 1
			if col == cols { // full: carry on in the next row, and say so
				cells[row * stride + stride - 1].char |= abi.ROW_WRAPPED
				col, row = 0, row + 1
			}
		}
	}
	if row >= rows { // keep the cursor on screen
		scroll(h, cells, stride, rows)
		row = rows - 1
	}
	h.cursor_col, h.cursor_row = u32(col), u32(row)
	changed(h)
}

// Put the cursor at (col, row), if that's inside the grid.
term_move :: proc "contextless" (h: ^abi.Grid_Header, col, row: int) {
	if col < 0 || row < 0 || col >= int(h.cols) || row >= int(h.rows) { return }
	h.cursor_col, h.cursor_row = u32(col), u32(row)
	changed(h)
}

// Empty every cell and put the cursor in the top-left corner.
term_clear :: proc "contextless" (h: ^abi.Grid_Header) {
	for &c in grid_cells(h) { c = {} }
	h.cursor_col, h.cursor_row = 0, 0
	changed(h)
}

// The next key the terminal passed on (its key ring), if there's one.
term_key :: proc "contextless" (h: ^abi.Grid_Header) -> (ev: abi.Key_Event, ok: bool) {
	if h.key_tail == intrinsics.atomic_load_explicit(&h.key_head, .Acquire) { return }
	ev = h.keys[h.key_tail % abi.GRID_KEYS]
	intrinsics.atomic_store_explicit(&h.key_tail, h.key_tail + 1, .Release) // read before the slot is handed back
	return ev, true
}

// Move every row up one (the top one into the scrollback); the last row becomes empty.
@(private)
scroll :: proc "contextless" (h: ^abi.Grid_Header, cells: []abi.Cell, stride, rows: int) {
	// The top row isn't lost: it goes into the scrollback ring first, for the
	// terminal to show when you scroll back (Shift+Up). Whole rows (stride
	// cells) move, so columns hidden by a narrower window move with them.
	if h.history_rows > 0 {
		hist := grid_history(h)
		slot := int(h.history_count % h.history_rows)
		copy(hist[slot * stride:(slot + 1) * stride], cells[:stride])
		intrinsics.atomic_store_explicit(&h.history_count, h.history_count + 1, .Release) // the row is saved before it counts
	}
	for i in 0 ..< (rows - 1) * stride { cells[i] = cells[i + stride] }
	for i in (rows - 1) * stride ..< rows * stride { cells[i] = {} }
}

// Tell the terminal the grid changed: bump `changes` (after the cells are
// written), then notify it.
@(private)
changed :: proc "contextless" (h: ^abi.Grid_Header) {
	intrinsics.atomic_store_explicit(&h.changes, h.changes + 1, .Release)
	notify(h.renderer)
}

// The next key PRESS typed into our terminal, waiting (asleep, no CPU) until
// there is one. ok = false if we're not in a terminal: nobody can type to us.
read_key :: proc "contextless" () -> (ev: abi.Key_Event, ok: bool) {
	h := stdio()
	if h == nil { return {}, false }
	for {
		for {
			e := term_key(h) or_break
			if e.value != abi.KEY_RELEASED { return e, true }
		}
		wait_keys(h)
	}
}

// Sleep until the terminal has put keys in the ring (or something else
// notifies us). We write our pid into `reader` first: the terminal notifies
// whoever is reading the keys NOW, which is the program in the foreground,
// not necessarily the terminal's own child (the shell, asleep in wait while
// a program it started runs).
wait_keys :: proc "contextless" (h: ^abi.Grid_Header) {
	intrinsics.atomic_store_explicit(&h.reader, getpid(), .Release)
	wait_notify()
}

// Scroll the grid up n rows (the top ones into the scrollback). For the
// terminal, when it's made shorter than the row the cursor is on.
term_push_rows :: proc "contextless" (h: ^abi.Grid_Header, n: int) {
	cells := grid_cells(h)
	for _ in 0 ..< n { scroll(h, cells, int(h.stride), int(h.max_rows)) }
	changed(h)
}

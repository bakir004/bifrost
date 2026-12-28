package kernel

// ============================================================================
// The text buffer and the view onto it.
//
//   text[]      everything ever printed (the model), oldest first
//   view_top    index in text[] of the first character on screen; always the
//               start of a screen row
//   scroll_back how many screen rows the view is scrolled up from the bottom
//               (0 = following new output)
//
// The screen shows text[view_top:], wrapped at cols() and cut off after
// text_rows() rows. Zoom, clear and scrolling only change the view and redraw
// that slice; printing appends to text[] and draws just the new character.
// ============================================================================
Cell :: struct { ch: u8, color: u32 }
text: [64 * 1024]Cell
text_len: int

view_top: int
scroll_back: int
col, row: int // where the next character goes on screen (in characters)

// Text rows on screen: all but the bottom one, which is the status bar.
text_rows :: proc "contextless" () -> int { return (HEIGHT - bar_height()) / char_h() } // the rows above the status bar

// How many screen rows a line of `n` characters takes. An empty line still
// takes one. This must match how draw_cell wraps: a line of exactly cols()
// characters fits in one row (it only wraps when the NEXT character arrives).
line_rows :: proc "contextless" (n: int) -> int {
	if n == 0 { return 1 }
	return (n + cols() - 1) / cols()
}

// Where the view must start so that exactly `wanted` rows lie between it and
// the end of the text. Walks backward one whole line (newline to newline) at a
// time, because wrap points are only known from a line's start. If the text
// has fewer rows than that, returns 0 and how many rows there really are.
find_top :: proc "contextless" (wanted: int) -> (top: int, rows_found: int) {
	used := 0
	end := text_len // the line is text[start:end]; text[end] is its '\n' (or the end)
	for {
		start := end
		for start > 0 && text[start - 1].ch != '\n' { start -= 1 }
		h := line_rows(end - start)
		if used + h >= wanted {
			skip := h - (wanted - used) // rows of this line that are above the view
			return start + skip * cols(), wanted
		}
		used += h
		if start == 0 { return 0, used }
		end = start - 1 // step over the '\n' to the previous line
	}
}

// Clear the text area (not the status bar) and draw the visible slice.
// Every pixel of the text area is written exactly once, with its final value:
// characters are drawn over whatever was there (draw_glyph paints their
// background too), and only the empty parts of rows are blanked. Clearing the
// whole area first would make the window flicker: it can show the frame in
// the black moment between the clear and the drawing.
redraw :: proc "contextless" () {
	col, row = 0, 0
	for i in view_top ..< text_len {
		if !draw_cell(text[i]) { break } // reached the bottom of the screen
	}
	// Blank what's left: the end of the last text row, and every row below it.
	if row < text_rows() {
		blank_rest_of_row(col, row)
		fill_rect(0, (row + 1) * char_h(), WIDTH, (text_rows() - row - 1) * char_h(), BG)
	}
	draw_status()
}

// Blank row `r` from column `c` to the right edge of the screen (including the
// few pixels past the last full column).
blank_rest_of_row :: proc "contextless" (c, r: int) {
	if r >= text_rows() { return }
	x := c * char_w()
	fill_rect(x, r * char_h(), WIDTH - x, char_h(), BG)
}

// Draw one cell at the cursor, wrapping and starting new rows as needed.
// Returns false if it didn't fit (the row would be below the text area).
draw_cell :: proc "contextless" (c: Cell) -> bool {
	if c.ch == '\n' {
		blank_rest_of_row(col, row) // whatever was on screen after the line's end
		col = 0
		row += 1
		return true // a newline itself draws nothing, even on the last row
	}
	if col >= cols() { blank_rest_of_row(col, row); col = 0; row += 1 } // wrap
	if row >= text_rows() { return false }
	draw_glyph(c.ch, col, row, c.color) // a character the font lacks draws blank
	col += 1
	return true
}

// Print one character: add it to the buffer, then show it.
screen_putc :: proc "contextless" (ch: u8, color := FG) {
	// New output always brings the view back to the bottom.
	if scroll_back != 0 {
		scroll_back = 0
		view_top, _ = find_top(text_rows())
		redraw()
	}

	if ch == '\b' { // backspace REMOVES a character from the buffer
		if text_len == 0 || text[text_len - 1].ch == '\n' { return }
		text_len -= 1
		if col > 0 {
			col -= 1
			draw_glyph(' ', col, row, FG)
		} else { // it was the first character of a wrapped row: just redraw
			view_top, _ = find_top(text_rows())
			redraw()
		}
		return
	}
	if ch == '\r' { return }
	if ch == '\f' { screen_clear(); return } // form feed: clear the screen (the shell's `clear`)

	// Full buffer: forget the oldest half. Indexes into it move down too.
	if text_len == len(text) {
		half := len(text) / 2
		copy(text[:half], text[half:])
		text_len = half
		view_top = max(view_top - half, 0)
	}
	text[text_len] = {ch, color}
	text_len += 1

	// Does the character need a new row below the bottom one? Then the view
	// moves down one row: the top row scrolls away.
	needs_row := ch == '\n' || col >= cols()
	if needs_row && row + 1 >= text_rows() {
		scroll_screen_up()
		view_top, _ = find_top(text_rows())
		row -= 1
	}
	draw_cell({ch, color})
}

// Change the zoom level: cols/rows change, so find the new top and redraw.
screen_zoom :: proc "contextless" (delta: int) {
	new_zoom := clamp(zoom + delta, 0, len(FONT_SIZES) - 1) // one font size up or down
	if new_zoom == zoom { return }
	zoom = new_zoom
	screen_fill() // the status bar moves too, so clear everything once
	scroll_back = 0
	view_top, _ = find_top(text_rows())
	redraw()
}

// Scroll the view `delta` rows up (+) or down (-) through older text.
screen_scroll :: proc "contextless" (delta: int) {
	wanted := text_rows() + max(scroll_back + delta, 0)
	top, found := find_top(wanted)
	scroll_back = found - text_rows() if found > text_rows() else 0 // stop at the oldest text
	view_top = top
	redraw()
}

// Wipe the screen and forget all text.
screen_clear :: proc "contextless" () {
	text_len = 0
	view_top, scroll_back = 0, 0
	redraw()
}


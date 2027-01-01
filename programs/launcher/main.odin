package launcher

import "lib:abi"
import "lib:font"
import "programs:std"

// The launcher (Cmd+Space): a small window listing programs to open, with a
// search field on top. Typing filters the list (the name or description
// contains what's typed, any case); Backspace erases. Up and Down choose
// among what's left, Enter opens the chosen one and the launcher closes. It also
// closes when it loses the focus (Esc, or Cmd+N to another window): the
// kernel pokes a window when that happens, and we look.

Entry :: struct { label, program, about: string }
ENTRIES :: [?]Entry{
	{"shell",   "terminal", "a terminal with the shell in it"},
	{"files",   "files",    "browse folders and read files"},
}

PAD     :: 20
ROW_H   :: font.CELL_H + 12
FIELD_H :: font.CELL_H + 16 // the search field
LIST_Y  :: PAD + FIELD_H + 16
W       :: 900
H       :: LIST_Y + len(ENTRIES) * ROW_H + PAD // room for every entry: the size never changes

BG       :: 0x00_18_18_25 // mantle
TEXT     :: 0x00_cd_d6_f4
DIM      :: 0x00_6c_70_86
SELECTED :: 0x00_31_32_44 // surface0: the chosen row
ACCENT   :: 0x00_89_b4_fa // blue
FIELD    :: 0x00_11_11_1b // crust: the search field
CURSOR   :: 0x00_f5_e0_dc // rosewater

// Linux key codes
KEY_UP    :: 103
KEY_DOWN  :: 108
KEY_ENTER :: 28
KEY_BACKSPACE :: 14

chosen: int // an index into `shown`

// What's typed, and the entries that match it (indexes into ENTRIES).
query:     [40]u8
query_len: int
shown:     [len(ENTRIES)]int
shown_len: int

@(export, link_name = "program_main")
main :: proc "c" () {
	pixels := std.window_create((abi.SCREEN_W - W) / 2, abi.SCREEN_H / 4, W, H, focus = true)
	if pixels == nil { std.exit(1) }
	me := std.getpid()
	filter()
	draw(pixels)
	std.window_present()
	for {
		std.wait_notify() // a key, or the focus went elsewhere
		if !focused(me) { return } // closed by Esc or another window: nothing opened
		for {
			ev, ok := std.next_key()
			if !ok { break }
			if ev.value == abi.KEY_RELEASED { continue }
			entries := ENTRIES
			switch ev.code {
			case KEY_UP:   if shown_len > 0 { chosen = (chosen + shown_len - 1) % shown_len }
			case KEY_DOWN: if shown_len > 0 { chosen = (chosen + 1) % shown_len }
			case KEY_ENTER:
				if shown_len == 0 { continue } // nothing matches: nothing to open
				std.spawn(entries[shown[chosen]].program) // it takes the focus when its window opens
				return // and we close
			case KEY_BACKSPACE:
				if query_len > 0 { query_len -= 1; filter() }
			case:
				if ev.char >= ' ' && ev.char <= '~' && query_len < len(query) {
					query[query_len] = ev.char
					query_len += 1
					filter()
				}
			}
		}
		draw(pixels)
		std.window_present()
	}
}

// Keep the entries whose name or description contains the query (any case),
// in their usual order, and choose the first.
filter :: proc "contextless" () {
	entries := ENTRIES
	shown_len, chosen = 0, 0
	q := string(query[:query_len])
	for e, i in entries {
		if contains(e.label, q) || contains(e.about, q) {
			shown[shown_len] = i
			shown_len += 1
		}
	}
}

// Does s contain sub, ignoring case? ("" is in everything.)
contains :: proc "contextless" (s, sub: string) -> bool {
	lower :: proc "contextless" (c: u8) -> u8 { return c + 32 if c >= 'A' && c <= 'Z' else c }
	outer: for i in 0 ..= len(s) - len(sub) {
		for j in 0 ..< len(sub) {
			if lower(s[i + j]) != lower(sub[j]) { continue outer }
		}
		return true
	}
	return false
}

draw :: proc "contextless" (pixels: []u32) {
	for &p in pixels { p = BG }

	// The search field: what's typed and a cursor, or a hint when it's empty.
	for row in PAD ..< PAD + FIELD_H {
		for x in PAD ..< W - PAD { pixels[row * W + x] = FIELD }
	}
	tx := PAD + 12
	ty := PAD + 8
	if query_len == 0 {
		font.draw_text(pixels, W, tx, ty, "Type to search programs", DIM)
	}
	end := font.draw_text(pixels, W, tx, ty, string(query[:query_len]), TEXT)
	for row in ty ..< ty + font.CELL_H {
		for x in end ..< end + 3 { pixels[row * W + x] = CURSOR }
	}

	entries := ENTRIES
	if shown_len == 0 {
		font.draw_text(pixels, W, PAD, LIST_Y + 6, "No program matches", DIM)
	}
	for k, i in shown[:shown_len] {
		e := entries[k]
		y := LIST_Y + i * ROW_H
		if i == chosen {
			for row in y ..< y + ROW_H {
				for x in PAD / 2 ..< W - PAD / 2 { pixels[row * W + x] = SELECTED }
			}
		}
		font.draw_text(pixels, W, PAD, y + 6, e.label, TEXT)
		font.draw_text(pixels, W, PAD + 10 * font.CELL_W, y + 6, e.about, DIM)
	}
}

// Does task pid's window have the focus?
focused :: proc "contextless" (pid: u64) -> bool {
	@(static) list: [64]abi.Task_Info
	for t in std.tasks(list[:]) { if t.pid == pid { return t.focused } }
	return false
}

package shell

import "base:intrinsics"
import "lib:abi"
import "lib:fs"
import "lib:numfmt"
import "programs:std"

// The shell: runs in a terminal (its grid is its stdio, shared at spawn). It
// keeps the line being typed in its own memory and draws it with std.write:
// Left/Right/Home/End move the cursor in it, typing inserts at the cursor,
// Backspace/Delete remove around it, Up/Down bring back earlier lines, Tab
// completes a file name. Enter runs the line: /bin/NAME if that file exists,
// else the built-in cd, else the kernel's built-in program NAME (so format
// works on a blank disk). A program runs as our child (it inherits the
// terminal and our current folder) and we wait for it.
LINE_MAX  :: 128
HISTORY   :: 32 // lines kept for Up/Down

// Linux key codes
ENTER     :: 28
BACKSPACE :: 14
KEY_HOME  :: 102
KEY_UP    :: 103
KEY_LEFT  :: 105
KEY_RIGHT :: 106
KEY_END   :: 107
KEY_DOWN  :: 108
KEY_DELETE :: 111
TAB       :: 15
KEY_LEFTCTRL  :: 29
KEY_RIGHTCTRL :: 97
KEY_C         :: 46

Line :: struct {
	text: [LINE_MAX]u8,
	len:  int,
}

line: Line // the line being edited
pos: int   // the cursor's place in it: 0 .. line.len
start_col, start_row: int // where the line starts on screen (right after the prompt)
seen_cols, seen_rows: int  // the grid's size when start_col/start_row were worked out

history: [HISTORY]Line // a ring: the last `history_count` lines end at history_next
history_next, history_count: int
browsing: int  // Up/Down: how many lines back we are (0 = the line being typed)
draft: Line    // the line being typed, kept while browsing older ones
ctrl_held: bool

@(export, link_name = "program_main")
main :: proc "c" () {
	h := std.stdio()
	if h == nil {
		std.write("shell: not in a terminal\n")
		return
	}
	std.write("Bifrost shell. Type help.\n")
	prompt()
	for {
		std.wait_keys(h)
		if int(h.cols) != seen_cols || int(h.rows) != seen_rows { relocate(h) } // resized: the terminal rewrapped the text
		for {
			ev, ok := std.term_key(h)
			if !ok { break }
			key(h, ev)
		}
	}
}

// "bf:/docs> ", then the line starts.
prompt :: proc "contextless" () {
	line.len, pos, browsing = 0, 0, 0
	show_prompt()
}

// Draw the prompt and note where the line starts (without touching the line).
show_prompt :: proc "contextless" () {
	cwd: [256]u8
	std.set_color(0x9c, 0xcf, 0xd8) // Rosé Pine "foam"
	std.write("bf:")
	std.set_color(0xc4, 0xa7, 0xe7) // "iris"
	std.write(std.getcwd(cwd[:]))
	std.set_color(0x9c, 0xcf, 0xd8)
	std.write("> ")
	std.set_color(0xe0, 0xde, 0xf4) // "text"
	h := std.stdio()
	start_col, start_row = int(h.cursor_col), int(h.cursor_row)
	seen_cols, seen_rows = int(h.cols), int(h.rows)
}

// The terminal was resized and rewrapped everything, so the line may start
// somewhere else now. The cursor is still `pos` characters into the line
// (the terminal keeps it there), so the start is `pos` cells before it.
relocate :: proc "contextless" (h: ^abi.Grid_Header) {
	cols := int(h.cols)
	at := int(h.cursor_row) * cols + int(h.cursor_col) - pos // may be < 0: the start scrolled off the top
	start_row = at / cols if at >= 0 else -((-at + cols - 1) / cols) // rounded down, also below zero
	start_col = at - start_row * cols
	seen_cols, seen_rows = cols, int(h.rows)
}

key :: proc "contextless" (h: ^abi.Grid_Header, ev: abi.Key_Event) {
	if ev.code == KEY_LEFTCTRL || ev.code == KEY_RIGHTCTRL { ctrl_held = ev.value != abi.KEY_RELEASED }
	if ev.value == abi.KEY_RELEASED { return }
	if ctrl_held && ev.code == KEY_C { // at the prompt: drop this line, start a new one
		place(h, line.len)
		std.write("^C\n")
		prompt()
		return
	}
	if ctrl_held { return } // other Ctrl combinations mean nothing yet: don't type them
	old := line.len // what's on screen now, to clear what's left over
	switch {
	case ev.code == ENTER:
		place(h, line.len) // the cursor after the whole line
		std.write("\n")
		remember()
		run(string(line.text[:line.len]))
		prompt()
		return
	case ev.code == BACKSPACE:
		if pos == 0 { return }
		copy(line.text[pos - 1:line.len], line.text[pos:line.len])
		line.len -= 1
		pos -= 1
	case ev.code == KEY_DELETE:
		if pos == line.len { return }
		copy(line.text[pos:line.len], line.text[pos + 1:line.len])
		line.len -= 1
	case ev.code == KEY_LEFT:
		if pos > 0 { pos -= 1 }
		place(h, pos)
		return
	case ev.code == KEY_RIGHT:
		if pos < line.len { pos += 1 }
		place(h, pos)
		return
	case ev.code == KEY_HOME:
		pos = 0
		place(h, pos)
		return
	case ev.code == KEY_END:
		pos = line.len
		place(h, pos)
		return
	case ev.code == KEY_UP:
		if browsing == history_count { return } // nothing older
		if browsing == 0 { draft = line }
		browsing += 1
		line = nth_back(browsing)^
		pos = line.len
	case ev.code == KEY_DOWN:
		if browsing == 0 { return }
		browsing -= 1
		line = draft if browsing == 0 else nth_back(browsing)^
		pos = line.len
	case ev.code == TAB:
		complete(h)
		return
	case ev.char >= ' ' && ev.char <= '~':
		if !insert(ev.char) { return }
	case:
		return
	}
	redraw(h, old)
}

// Write the line again from its start, blank what's left of the old one
// (it had `old` characters), then put the cursor at pos.
redraw :: proc "contextless" (h: ^abi.Grid_Header, old: int) {
	cols := int(h.cols)
	place(h, 0)
	std.write(string(line.text[:line.len]))
	n := line.len
	for n < old {
		std.write(" ")
		n += 1
	}
	// Writing may have scrolled the grid: the cursor should now be n cells
	// after the start; if it's higher than that, the start moved up as much.
	want := start_row + (start_col + n) / cols
	start_row -= want - int(h.cursor_row)
	place(h, pos)
}

// Put the cursor i characters into the line (it wraps like the text does).
place :: proc "contextless" (h: ^abi.Grid_Header, i: int) {
	cols := int(h.cols)
	std.term_move(h, (start_col + i) % cols, start_row + (start_col + i) / cols)
}

// Keep the finished line for Up (not empty ones, nor the same line twice).
remember :: proc "contextless" () {
	if line.len == 0 { return }
	if history_count > 0 {
		last := nth_back(1)
		if last.len == line.len && string(last.text[:last.len]) == string(line.text[:line.len]) { return }
	}
	history[history_next] = line
	history_next = (history_next + 1) % HISTORY
	history_count = min(history_count + 1, HISTORY)
}

// The line typed k lines ago (1 = the last one).
nth_back :: proc "contextless" (k: int) -> ^Line {
	return &history[(history_next - k + HISTORY) % HISTORY]
}

// Run one line. The first word decides what runs:
//   1. /bin/NAME, if that file exists: checked before anything else
//   2. cd and quit, built in: they change THIS program (its folder, its life)
//   3. a path (has a '/'), or the kernel's built-in copy of NAME
run :: proc "contextless" (s: string) {
	buf: [300]u8
	name, rest := word(s)
	if name == "" { return }
	if !has_slash(name) {
		bin := numfmt.format(buf[:], "/bin/{}", name)
		if fd, err := std.open(bin); err == nil {
			std.close(fd)
			start(numfmt.format(buf[:], "/bin/{}{}", name, rest), name)
			return
		}
	}
	if name == "quit" { // the terminal notices we ended and closes too
		std.exit(0)
	}
	if name == "cd" {
		path, _ := word(rest)
		if path == "" { path = "/" }
		if err := std.chdir(path); err != nil {
			std.write(numfmt.format(buf[:], "cd: {}: {}\n", path, fs.error_text(err)))
		}
		return
	}
	start(s, name)
}

// Start the command line as our child, in our terminal, and wait for it.
start :: proc "contextless" (cmd, name: string) {
	buf: [LINE_MAX + 64]u8 // room for the longest name and the message around it
	pid := std.spawn(cmd)
	if i64(pid) < 0 {
		err := fs.Error(-i64(pid))
		if err == .Not_Found && !has_slash(name) {
			std.write(numfmt.format(buf[:], "unknown command: {} (try help)\n", name))
		} else {
			std.write(numfmt.format(buf[:], "{}: {}\n", name, fs.error_text(err)))
		}
		return
	}
	// While it runs it's the terminal's foreground: Ctrl+C stops it.
	h := std.stdio()
	intrinsics.atomic_store_explicit(&h.foreground, pid, .Release)
	code := std.wait(pid)
	intrinsics.atomic_store_explicit(&h.foreground, 0, .Release)
	if code == abi.EXIT_KILLED {
		if h.cursor_col != 0 { std.write("\n") }
		std.write(numfmt.format(buf[:], "^C [{} stopped]\n", name))
	} else if code == std.ERROR {
		std.write(numfmt.format(buf[:], "[{} crashed]\n", name))
	} else if code != 0 {
		std.write(numfmt.format(buf[:], "[{} exited with {}]\n", name, code))
	}
}

has_slash :: proc "contextless" (s: string) -> bool {
	for c in transmute([]u8)s { if c == '/' { return true } }
	return false
}

// Put c into the line at the cursor. false if the line is full.
insert :: proc "contextless" (c: u8) -> bool {
	if line.len == LINE_MAX { return false }
	copy(line.text[pos + 1:line.len + 1], line.text[pos:line.len]) // make room at pos
	line.text[pos] = c
	line.len += 1
	pos += 1
	return true
}

// ---- Tab: complete the word before the cursor -------------------------------
//
// The word's folder part ("docs/" in "docs/no") says which folder to look in;
// the rest ("no") is the prefix names must start with. The first word of the
// line is a command, so it's looked up in /bin. One match: finish it (with
// '/' for a folder, ' ' for a file). Several: add what they all share; if
// that adds nothing, list them under the line.

complete :: proc "contextless" (h: ^abi.Grid_Header) {
	ws := pos // the word's start
	for ws > 0 && line.text[ws - 1] != ' ' { ws -= 1 }
	first := true // is it the first word (the command)?
	for i in 0 ..< ws { if line.text[i] != ' ' { first = false } }
	word := string(line.text[ws:pos])
	cut := len(word) // the prefix starts after the last '/'
	for cut > 0 && word[cut - 1] != '/' { cut -= 1 }
	prefix := word[cut:]
	dir := word[:cut]
	if dir == "" { dir = "/bin" if first else "." }
	if len(dir) > 1 && dir[len(dir) - 1] == '/' { dir = dir[:len(dir) - 1] } // "docs/" -> "docs"

	fd, err := std.open(dir)
	if err != nil { return }
	defer std.close(fd)

	// Pass 1: how many match, and the longest start they all share.
	common: [fs.NAME_MAX]u8
	common_len, count := 0, 0
	is_dir := false
	info: fs.Dir_Info
	for {
		more, rerr := std.readdir(fd, &info)
		if rerr != nil || !more { break }
		name := std.entry_name(&info)
		if !matches(name, prefix) { continue }
		if count == 0 {
			common_len = copy(common[:], name)
		} else {
			k := 0
			for k < common_len && k < len(name) && common[k] == name[k] { k += 1 }
			common_len = k
		}
		count += 1
		is_dir = info.type == .Dir
	}
	if count == 0 { return }

	old := line.len
	added := 0
	for c in common[len(prefix):common_len] {
		if !insert(c) { break }
		added += 1
	}
	if count == 1 { insert('/' if is_dir else ' ') }
	if count == 1 || added > 0 { redraw(h, old); return }

	// Several, and nothing more in common: list them, then the line again.
	place(h, line.len)
	std.write("\n")
	std.close(fd)
	fd, _ = std.open(dir) // start the folder over
	for {
		more, rerr := std.readdir(fd, &info)
		if rerr != nil || !more { break }
		name := std.entry_name(&info)
		if !matches(name, prefix) { continue }
		std.write(name)
		std.write("/  " if info.type == .Dir else "  ")
	}
	std.write("\n")
	show_prompt()
	redraw(h, 0)
}

// Does name start with prefix? "." and ".." only if the prefix asks for them.
matches :: proc "contextless" (name, prefix: string) -> bool {
	if (name == "." || name == "..") && (len(prefix) == 0 || prefix[0] != '.') { return false }
	return len(name) >= len(prefix) && name[:len(prefix)] == prefix
}

// The first word of s (split at spaces) and what follows it.
word :: proc "contextless" (s: string) -> (string, string) {
	i := 0
	for i < len(s) && s[i] == ' ' { i += 1 }
	j := i
	for j < len(s) && s[j] != ' ' { j += 1 }
	return s[i:j], s[j:]
}

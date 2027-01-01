package files

import "lib:abi"
import "lib:font"
import "lib:fs"
import "lib:numfmt"
import "programs:std"

// The file explorer: a folder's entries in a sidebar on the left, the
// highlighted file's text on the right. Up/Down move the highlight (the
// preview follows it), Enter on a folder opens it (".." goes up, "." stays);
// ".." is listed first.
// A highlighted folder previews its entries instead, as ls would list them.
// It starts in the folder given as its argument ("files /bin"), or at /.
// Everything goes through the same syscalls ls and cat use:
// chdir, open, readdir, read.

// Almost the whole screen, below the taskbar (48 px).
X :: 80
Y :: 48 + 40
W :: abi.SCREEN_W - 2 * X
H :: abi.SCREEN_H - Y - 40

PAD       :: 20
ROW_H     :: font.CELL_H + 8
HEADER_H  :: font.CELL_H + 2 * PAD // the path, across the top
SIDEBAR_W :: 30 * font.CELL_W + 2 * PAD // room for 30 characters of name

// Rosé Pine, like the terminal.
BASE    :: 0x00_19_17_24
SURFACE :: 0x00_1f_1d_2e // the sidebar
OVERLAY :: 0x00_26_23_3a // lines between the parts
HIGH    :: 0x00_40_3d_52 // the highlighted row ("highlight med")
TEXT    :: 0x00_e0_de_f4
MUTED   :: 0x00_6e_6a_86
IRIS    :: 0x00_c4_a7_e7 // folders, as in ls
FOAM    :: 0x00_9c_cf_d8

KEY_UP    :: 103
KEY_DOWN  :: 108
KEY_ENTER :: 28

// ---- The folder shown in the sidebar ----
MAX_ENTRIES :: 512
Entry :: struct {
	name: [fs.NAME_MAX]u8,
	len:  int,
	dir:  bool,
	size: u64,
}
entries: [MAX_ENTRIES]Entry
count:    int
selected: int
first:    int // the entry at the top of the sidebar, once there are more than fit

entry_name :: proc "contextless" (e: ^Entry) -> string { return string(e.name[:e.len]) }

// ---- The preview: the start of the highlighted file ----
// Only what fits is drawn, and every row shows at least one byte, so 32 KB
// is more than any window here can show.
preview:     [32 * 1024]u8
preview_len: int
preview_err: fs.Error
binary:      bool // a 0 byte in it: not text, so don't draw it

// The preview of a highlighted folder: its entries ("." and ".." left out).
MAX_PEEK :: 256
peek:       [MAX_PEEK]Entry
peek_count: int
peek_total: int // all its entries, even past MAX_PEEK

path_buf: [256]u8
text:     [128]u8

@(export, link_name = "program_main")
main :: proc "c" () {
	if std.window_create(X, Y, W, H, focus = true) == nil {
		std.write("files: refused\n")
		std.exit(1)
	}
	start, _ := std.next_word(std.args())
	if start == "" { start = "/" }
	if err := std.chdir(start); err != nil {
		std.write(numfmt.format(text[:], "files: {}: {}\n", start, fs.error_text(err)))
		std.exit(1)
	}
	seen := std.fs_watch() // and from now on, changes to the disk wake us too
	load_folder()
	for {
		draw()
		std.window_present()
		std.wait_notify() // a key, a resize, the focus moved, or the disk changed
		for {
			ev, ok := std.next_key()
			if !ok { break }
			if ev.value == abi.KEY_RELEASED { continue }
			switch ev.code {
			case KEY_UP:   select(selected - 1)
			case KEY_DOWN: select(selected + 1)
			case KEY_ENTER:
				if count > 0 && entries[selected].dir {
					if std.chdir(entry_name(&entries[selected])) == nil { load_folder() }
				}
			}
		}
		if now := std.fs_watch(); now != seen { // something on the disk changed: read it again
			seen = now
			reload()
		}
	}
}

// Read the current folder's entries, highlight the first, preview it.
load_folder :: proc "contextless" () {
	selected, first = 0, 0
	count, _, _ = read_folder(".", entries[:], keep_dots = true)
	dots_first()
	load_preview()
}

// The disk changed: read the folder and the preview again, keeping the
// highlight on the same name if it's still there (else at the same place).
reload :: proc "contextless" () {
	keep: [fs.NAME_MAX]u8
	keep_len := 0
	if count > 0 { keep_len = copy(keep[:], entry_name(&entries[selected])) }
	count, _, _ = read_folder(".", entries[:], keep_dots = true)
	dots_first()
	selected = min(selected, max(count - 1, 0))
	for &e, i in entries[:count] {
		if entry_name(&e) == string(keep[:keep_len]) { selected = i; break }
	}
	load_preview()
}

// Put ".." first and "." second, so going up is one Up away from the top
// (the disk lists "." first). The rest keep their order.
dots_first :: proc "contextless" () {
	want := [2]string{"..", "."}
	for name, slot in want {
		for i in slot ..< count {
			if entry_name(&entries[i]) != name { continue }
			e := entries[i]
			copy(entries[slot + 1:i + 1], entries[slot:i]) // shift the ones before it down a row
			entries[slot] = e
			break
		}
	}
}

// A folder's entries into `out`, as many as fit; `total` counts them all.
read_folder :: proc "contextless" (path: string, out: []Entry, keep_dots: bool) -> (n, total: int, err: fs.Error) {
	fd: int
	fd, err = std.open(path)
	if err != nil { return }
	defer std.close(fd)
	info: fs.Dir_Info
	for {
		more, rerr := std.readdir(fd, &info)
		if rerr != nil { err = rerr; return }
		if !more { return }
		name := std.entry_name(&info)
		if !keep_dots && (name == "." || name == "..") { continue }
		total += 1
		if n == len(out) { continue }
		e := &out[n]
		copy(e.name[:], name)
		e.len, e.dir, e.size = len(name), info.type == .Dir, info.size
		n += 1
	}
}

select :: proc "contextless" (i: int) {
	if count == 0 { return }
	i := clamp(i, 0, count - 1)
	if i == selected { return }
	selected = i
	load_preview()
}

// Read the start of the highlighted file, or the highlighted folder's entries.
load_preview :: proc "contextless" () {
	preview_len, preview_err, binary = 0, nil, false
	peek_count, peek_total = 0, 0
	if count == 0 { return }
	if entries[selected].dir {
		peek_count, peek_total, preview_err = read_folder(entry_name(&entries[selected]), peek[:], keep_dots = false)
		return
	}
	fd, err := std.open(entry_name(&entries[selected]))
	if err != nil { preview_err = err; return }
	defer std.close(fd)
	for preview_len < len(preview) {
		n, rerr := std.read(fd, preview[preview_len:])
		if rerr != nil { preview_err = rerr; return }
		if n == 0 { break }
		preview_len += n
	}
	for b in preview[:preview_len] { if b == 0 { binary = true; break } }
}

draw :: proc "contextless" () {
	pixels, w, h := std.window_size() // it may have been resized
	for &p in pixels { p = BASE }
	fill(pixels, w, 0, HEADER_H - 2, w, 2, OVERLAY)

	// The path, across the top.
	font.draw_text(pixels, w, PAD, PAD, std.getcwd(path_buf[:]), IRIS)

	// The sidebar: as many entries as fit, scrolled so the highlight shows.
	side_w := min(SIDEBAR_W, w / 2)
	fill(pixels, w, 0, HEADER_H, side_w, h - HEADER_H, SURFACE)
	fill(pixels, w, side_w, HEADER_H, 2, h - HEADER_H, OVERLAY)
	fit := max(1, (h - HEADER_H - PAD) / ROW_H)
	if selected < first { first = selected }
	if selected >= first + fit { first = selected - fit + 1 }
	name_cols := (side_w - 2 * PAD) / font.CELL_W
	for i in first ..< min(count, first + fit) {
		e := &entries[i]
		y := HEADER_H + PAD / 2 + (i - first) * ROW_H
		if i == selected { fill(pixels, w, 0, y, side_w, ROW_H, HIGH) }
		name := entry_name(e)
		if e.dir && name != "." && name != ".." { name = numfmt.format(text[:], "{}/", name) }
		if len(name) > name_cols { name = name[:max(0, name_cols)] }
		font.draw_text(pixels, w, PAD, y + 4, name, IRIS if e.dir else TEXT)
	}
	if count == 0 { font.draw_text(pixels, w, PAD, HEADER_H + PAD, "(can't read)", MUTED) }

	// The preview: the highlighted file's name and size, then its text.
	px := side_w + 2 + PAD
	py := HEADER_H + PAD
	if count == 0 { return }
	e := &entries[selected]
	if e.dir {
		draw_peek(pixels, w, h, px, py, e)
		return
	}
	font.draw_text(pixels, w, px, py, numfmt.format(text[:], "{}  {} bytes", entry_name(e), e.size), FOAM)
	py += ROW_H + PAD / 2
	switch {
	case preview_err != nil: font.draw_text(pixels, w, px, py, fs.error_text(preview_err), MUTED)
	case binary:             font.draw_text(pixels, w, px, py, "(binary: not shown)", MUTED)
	case preview_len == 0:   font.draw_text(pixels, w, px, py, "(empty)", MUTED)
	case: draw_wrapped(pixels, w, px, py, w - PAD, h - PAD, string(preview[:preview_len]))
	}
}

// A folder's entries, like ls: folders in iris with a /, files with their
// sizes lined up after the names. As many as fit; then how many more.
draw_peek :: proc "contextless" (pixels: []u32, w, h, px, py: int, e: ^Entry) {
	name := entry_name(e)
	label := "this folder" if name == "." else ("the parent folder" if name == ".." else name)
	font.draw_text(pixels, w, px, py, numfmt.format(text[:], "{}  {} entries  (Enter opens it)", label, peek_total), FOAM)
	y := py + ROW_H + PAD / 2
	switch {
	case preview_err != nil: font.draw_text(pixels, w, px, y, fs.error_text(preview_err), MUTED); return
	case peek_total == 0:    font.draw_text(pixels, w, px, y, "(empty)", MUTED); return
	}
	fit := max(1, (h - PAD - y) / font.CELL_H)
	size_x := px + 32 * font.CELL_W // the size column
	for i in 0 ..< peek_count {
		if i == fit - 1 && peek_total > fit { // the last row that fits says what's left
			font.draw_text(pixels, w, px, y, numfmt.format(text[:], "... and {} more", peek_total - i), MUTED)
			return
		}
		p := &peek[i]
		if p.dir {
			font.draw_text(pixels, w, px, y, numfmt.format(text[:], "{}/", entry_name(p)), IRIS)
		} else {
			font.draw_text(pixels, w, px, y, entry_name(p), TEXT)
			font.draw_text(pixels, w, size_x, y, numfmt.format(text[:], "{} bytes", p.size), MUTED)
		}
		y += font.CELL_H
	}
	if peek_total > peek_count { // more than MAX_PEEK, yet all of those fit
		font.draw_text(pixels, w, px, y, numfmt.format(text[:], "... and {} more", peek_total - peek_count), MUTED)
	}
}

// Text in the box from (x0, y0) to (x1, y1), like the terminal does it:
// '\n' starts a row, a row that's full goes on in the next one, a tab goes
// to the next multiple of 4. It stops at the bottom.
draw_wrapped :: proc "contextless" (pixels: []u32, w, x0, y0, x1, y1: int, s: string) {
	cols := (x1 - x0) / font.CELL_W
	rows := (y1 - y0) / font.CELL_H
	if cols <= 0 { return }
	col, row := 0, 0
	for i := 0; i < len(s) && row < rows; {
		c := font.next_char(s, &i)
		switch c {
		case '\n': col, row = 0, row + 1; continue
		case '\r': continue
		case '\t':
			col = (col / 4 + 1) * 4
			if col >= cols { col, row = 0, row + 1 }
			continue
		}
		if col == cols { col, row = 0, row + 1 }
		if row >= rows { break }
		font.draw_glyph(pixels, w, x0 + col * font.CELL_W, y0 + row * font.CELL_H, c, TEXT)
		col += 1
	}
}

fill :: proc "contextless" (pixels: []u32, w, x, y, fw, fh: int, color: u32) {
	h := len(pixels) / w
	for row in max(y, 0) ..< min(y + fh, h) {
		for col in max(x, 0) ..< min(x + fw, w) { pixels[row * w + col] = color }
	}
}

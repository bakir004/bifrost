package font

// =============================================================================
// Text for programs: JetBrains Mono at 28 px (the size the original Bifrost's
// shell started with), 26 and 24 px. Every program that draws text carries this (52 KB);
// it draws into its OWN window pixels: the kernel never sees letters.
//
// assets/font-28.bin is the 28 px part of the original's assets/font.bin
// (made by tools/make-font.py from JetBrainsMonoNerdFont-Regular.ttf):
// 95 glyphs (' ' .. '~'), each one character cell of CELL_W × CELL_H bytes,
// row by row. A byte is how much of that pixel the letter covers: 0 (none)
// to 255 (all). Drawing blends the text color into what's already there by
// that amount, which is what makes the edges smooth.
//
// Font: JetBrains Mono (Nerd Font build).
// Copyright 2020 The JetBrains Mono Project Authors (https://github.com/JetBrains/JetBrainsMono)
// This Font Software is licensed under the SIL Open Font License, Version 1.1.
// This license is available with a FAQ at: https://scripts.sil.org/OFL
//
// Pure: it only touches the pixels it's given, so it also runs on the host.
// =============================================================================

// A font: one size of JetBrains Mono. Every character is one cell (monospaced).
Font :: struct {
	cell_w, cell_h: int, // one character cell, line spacing included
	glyphs: []u8,        // ' ' .. '~', then '·': cell_w × cell_h coverage bytes each
}

// The two sizes, made by tools/make-font.py. Variables, not constants: a
// constant byte string can't be sliced.
regular := Font{17, 32, #load("../../assets/font-28.bin", []u8)} // 28 px: the default
medium  := Font{16, 30, #load("../../assets/font-26.bin", []u8)} // 26 px
small   := Font{14, 28, #load("../../assets/font-24.bin", []u8)} // 24 px

CELL_W :: 17 // the regular font's cell, for layouts that need a constant
CELL_H :: 32

FIRST_CHAR :: ' '
LAST_CHAR  :: '~'
MIDDLE_DOT :: 127 // '·' (U+00B7): the glyph after '~', if the font data has it

// Does font f have a glyph for code `c`?
has_glyph :: proc "contextless" (f: ^Font, c: u8) -> bool {
	return c >= FIRST_CHAR && int(c - FIRST_CHAR) < len(f.glyphs) / (f.cell_w * f.cell_h)
}

// Each drawing procedure comes in two forms: with a font first, or without
// (the regular font).
draw_glyph :: proc{draw_glyph_font, draw_glyph_regular}
draw_text  :: proc{draw_text_font, draw_text_regular}
text_width :: proc{text_width_font, text_width_regular}

draw_glyph_regular :: proc "contextless" (pixels: []u32, width: int, x, y: int, ch: u8, color: u32) {
	draw_glyph_font(&regular, pixels, width, x, y, ch, color)
}
draw_text_regular :: proc "contextless" (pixels: []u32, width: int, x, y: int, s: string, color: u32) -> int {
	return draw_text_font(&regular, pixels, width, x, y, s, color)
}
text_width_regular :: proc "contextless" (s: string) -> int { return text_width_font(&regular, s) }

// Draw character `ch` into a window's pixels (`pixels`, `width` pixels per row,
// 0x00RRGGBB) with its cell's top-left corner at (x, y): (0, 0) is the window's
// top-left corner, x grows to the right, y downwards. Whatever falls outside
// the window is cut off. A '·' the font data doesn't have is drawn as '-';
// any other missing character as blank.
draw_glyph_font :: proc "contextless" (f: ^Font, pixels: []u32, width: int, x, y: int, ch: u8, color: u32) {
	if width <= 0 { return }
	height := len(pixels) / width
	c := ch
	if !has_glyph(f, c) { c = '-' if c == MIDDLE_DOT else ' ' }
	cell := f.cell_w * f.cell_h
	glyph := f.glyphs[int(c - FIRST_CHAR) * cell:][:cell]
	for gy in 0 ..< f.cell_h {
		py := y + gy
		if py < 0 || py >= height { continue }
		for gx in 0 ..< f.cell_w {
			px := x + gx
			if px < 0 || px >= width { continue }
			a := u32(glyph[gy * f.cell_w + gx])
			if a == 0 { continue } // not part of the letter: leave the background
			p := &pixels[py * width + px]
			p^ = blend(p^, color, a)
		}
	}
}

// The next character of UTF-8 text `s` at byte i, as a glyph code; moves i
// past it. '·' (bytes C2 B7) becomes MIDDLE_DOT; any other non-ASCII
// character becomes '?' (one per character, not one per byte).
next_char :: proc "contextless" (s: string, i: ^int) -> u8 {
	b := s[i^]
	i^ += 1
	if b < 0x80 { return b }
	if b == 0xC2 && i^ < len(s) && s[i^] == 0xB7 { i^ += 1; return MIDDLE_DOT }
	for i^ < len(s) && s[i^] & 0xC0 == 0x80 { i^ += 1 } // skip the rest of this character
	return '?'
}

// Draw a string, one cell after another, starting at (x, y). Returns the x
// just past its last character. '\n' starts a new line at the starting x.
draw_text_font :: proc "contextless" (f: ^Font, pixels: []u32, width: int, x, y: int, s: string, color: u32) -> int {
	cx, cy := x, y
	for i := 0; i < len(s); {
		c := next_char(s, &i)
		if c == '\n' {
			cx = x
			cy += f.cell_h
			continue
		}
		draw_glyph_font(f, pixels, width, cx, cy, c, color)
		cx += f.cell_w
	}
	return cx
}

// How wide one line of text is, in pixels: every character is one cell.
text_width_font :: proc "contextless" (f: ^Font, s: string) -> int {
	n := 0
	for i := 0; i < len(s); { next_char(s, &i); n += 1 }
	return n * f.cell_w
}

// `fg` over `bg`, `a`/255 of the way: each channel separately.
blend :: proc "contextless" (bg, fg, a: u32) -> u32 {
	mix :: proc "contextless" (b, f, a: u32) -> u32 { return (b * (255 - a) + f * a) / 255 }
	r := mix(bg >> 16 & 0xff, fg >> 16 & 0xff, a)
	g := mix(bg >> 8 & 0xff,  fg >> 8 & 0xff,  a)
	b := mix(bg & 0xff,       fg & 0xff,       a)
	return r << 16 | g << 8 | b
}

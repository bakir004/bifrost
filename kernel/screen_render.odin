package kernel

import "kernel:drivers/ramfb"

// =============================================================================
// Pixels: the framebuffer and drawing glyphs into it. Knows nothing about
// text buffers or scrolling (that's screen_console.odin).
// =============================================================================

// The framebuffer: just an array in our RAM. 4 bytes per pixel (0x00RRGGBB).
// The resolution is our choice; ramfb shows whatever size we tell it.
// Page-aligned on purpose: the drawing loops copy 16 bytes at a time, and if
// the array starts at an odd address, every copy straddles two cache lines.
// (Without asking, the linker puts it wherever it fits.)
WIDTH  :: 1920
HEIGHT :: 1080
@(align = 4096) framebuffer: [WIDTH * HEIGHT]u32

// Tell the display device to show the framebuffer.
screen_init :: proc "contextless" () -> bool {
	return ramfb.init(framebuffer[:], WIDTH, HEIGHT)
}

// ---- Drawing text. Each character gets one cell of the current font size
// (screen_font.odin): 17x32 pixels at the default 28 px.
char_w :: proc "contextless" () -> int { return font().cell_w }
char_h :: proc "contextless" () -> int { return font().cell_h }
cols   :: proc "contextless" () -> int { return WIDTH / char_w() }  // 112 at 28 px


// color is 0x00RRGGBB, the same layout as the framebuffer.
fill_rect :: proc "contextless" (x0, y0, w, h: int, color: u32) {
	for y in y0 ..< y0 + h {
		for x in x0 ..< x0 + w {
			framebuffer[y * WIDTH + x] = color
		}
	}
}

// Draw character `ch` into text cell (c, r): every pixel of the cell, so a new
// character fully replaces the old one. Each pixel is a mix of `color` and
// `bg`, by how much of it the letter covers: that's the anti-aliasing.
// #no_bounds_check: the check at the top already keeps every index inside the
// framebuffer, so skip Odin's per-access checks in the inner loops.
draw_glyph :: proc "contextless" (ch: u8, c, r: int, color: u32, bg := BG) {
	draw_glyph_at(ch, c * char_w(), r * char_h(), color, bg)
}

// The same, at pixel position (x0, y0) instead of a text cell: the status bar
// isn't on the text grid (it's centred in the space below the text).
draw_glyph_at :: proc "contextless" (ch: u8, x0, y0: int, color: u32, bg := BG) #no_bounds_check {
	f := font()
	if x0 < 0 || y0 < 0 || x0 + f.cell_w > WIDTH || y0 + f.cell_h > HEIGHT { return }

	cover := glyph_coverage(ch)
	for gy in 0 ..< f.cell_h {
		line := framebuffer[(y0 + gy) * WIDTH + x0:][:f.cell_w]
		src := cover[gy * f.cell_w:]
		for gx in 0 ..< f.cell_w { line[gx] = blend(color, bg, src[gx]) }
	}
}

// Mix two 0x00RRGGBB colors: coverage 0 gives `bg`, 255 gives `fg`.
// Red and blue are done together in one multiply (they're 16 bits apart, so
// they can't spill into each other), green separately. Coverage is stretched
// from 0..255 to 0..256 so that dividing by 256 is a shift.
blend :: #force_inline proc "contextless" (fg, bg: u32, coverage: u8) -> u32 {
	a := u32(coverage)
	if a == 0 { return bg }
	if a == 255 { return fg }
	a += a >> 7 // 0..255 -> 0..256
	rb := ((fg & 0xff00ff) * a + (bg & 0xff00ff) * (256 - a)) >> 8
	g  := ((fg & 0x00ff00) * a + (bg & 0x00ff00) * (256 - a)) >> 8
	return rb & 0xff00ff | g & 0x00ff00
}

// Paint the whole screen with the background color.
screen_fill :: proc "contextless" () #no_bounds_check {
	for i in 0 ..< len(framebuffer) { framebuffer[i] = BG }
}

// Move the whole text area up one row (one memory copy), blank the new bottom row.
scroll_screen_up :: proc "contextless" () {
	row_px := char_h() * WIDTH          // pixels in one text row
	area   := text_rows() * row_px      // pixels in the whole text area
	copy_pixels(0, row_px, area - row_px)
	fill_rect(0, (text_rows() - 1) * char_h(), WIDTH, char_h(), BG)
}

// Copy `n` framebuffer pixels from index `src` to index `dst` (dst < src, or
// far enough apart not to overlap, as in every use here). A plain loop rather
// than Odin's `copy`: that calls the runtime's memmove, which is built without
// optimization and is several times slower. The compiler turns this loop into
// 16-byte SIMD loads and stores.
copy_pixels :: proc "contextless" (dst, src, n: int) #no_bounds_check {
	for i in 0 ..< n { framebuffer[dst + i] = framebuffer[src + i] }
}

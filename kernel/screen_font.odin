package kernel

// =============================================================================
// The text font: JetBrains Mono, pre-rendered at several sizes by
// tools/make-font.py into assets/font.bin (glyph images) and screen_font_data.odin
// (the table of sizes). Each zoom level is one of those sizes: a real,
// sharp rendering at that size rather than bigger pixels.
//
// A glyph image is one byte per pixel of its character cell: how much of that
// pixel the letter covers, 0 (not at all) to 255 (fully). draw_glyph blends
// the text and background colors by it, which is what makes edges smooth.
// =============================================================================

FIRST_CHAR :: ' '
LAST_CHAR  :: '~'

foreign {
	@(link_name = "font_bin") font_bin: u8 // boot/font.S
}

zoom := DEFAULT_FONT_SIZE // index into FONT_SIZES

font :: proc "contextless" () -> Font_Size { return FONT_SIZES[zoom] }

// The coverage bytes of character `ch` at the current size (cell_w * cell_h,
// row by row). Characters the font doesn't have get the space's (blank) image.
glyph_coverage :: proc "contextless" (ch: u8) -> [^]u8 {
	c := ch if ch >= FIRST_CHAR && ch <= LAST_CHAR else ' '
	f := font()
	return ([^]u8)(&font_bin)[f.offset + int(c - FIRST_CHAR) * f.cell_w * f.cell_h:]
}

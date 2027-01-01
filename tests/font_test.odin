package tests

import "core:testing"
import "lib:font"

@(test)
font_draw_glyph_relative_and_clipped :: proc(t: ^testing.T) {
	W :: 40
	H :: 40
	pixels: [W * H]u32
	font.draw_glyph(pixels[:], W, 0, 0, 'H', 0xffffff)
	inked := 0
	for y in 0 ..< font.CELL_H {
		for x in 0 ..< font.CELL_W { if pixels[y * W + x] != 0 { inked += 1 } }
	}
	testing.expect(t, inked > 20, "an H at (0, 0) lands in the window's top-left cell")
	for y in 0 ..< H {
		for x in font.CELL_W ..< W { testing.expect(t, pixels[y * W + x] == 0, "nothing outside its cell") }
	}
	font.draw_glyph(pixels[:], W, 30, 30, 'H', 0xffffff) // mostly off the edge: must not write past it
	font.draw_glyph(pixels[:], W, -10, -10, 'H', 0xffffff)
	testing.expect_value(t, font.blend(0x000000, 0xffffff, 255), 0xffffff)
	testing.expect_value(t, font.blend(0x204060, 0xffffff, 0), 0x204060)
}

@(test)
font_middle_dot_and_fallback :: proc(t: ^testing.T) {
	W :: font.CELL_W
	draw :: proc(s: string) -> [W * font.CELL_H]u32 {
		p: [W * font.CELL_H]u32
		font.draw_text(p[:], W, 0, 0, s, 0xffffff)
		return p
	}
	testing.expect_value(t, font.text_width("a·b"), 3 * font.CELL_W) // '·' is 2 bytes, 1 cell
	dot, dash := draw("·"), draw("-")
	testing.expect(t, dot != dash, "the font has '·': drawn as itself")
	saved := font.regular.glyphs
	font.regular.glyphs = saved[:95 * font.CELL_W * font.CELL_H] // pretend it only has ASCII
	defer font.regular.glyphs = saved
	testing.expect(t, draw("·") == dash, "without '·' in the font: a dash")
}

@(test)
font_small_is_smaller :: proc(t: ^testing.T) {
	testing.expect(t, font.small.cell_w < font.regular.cell_w && font.small.cell_h < font.regular.cell_h)
	testing.expect_value(t, len(font.small.glyphs), 96 * font.small.cell_w * font.small.cell_h)
	testing.expect_value(t, font.text_width(&font.small, "a·b"), 3 * font.small.cell_w)
	testing.expect(t, font.small.cell_h < font.medium.cell_h && font.medium.cell_h < font.regular.cell_h)
	testing.expect_value(t, len(font.medium.glyphs), 96 * font.medium.cell_w * font.medium.cell_h)
}

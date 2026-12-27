// The text font: anti-aliased glyph images made by tools/make-font.py
// (see kernel/screen_font_data.odin for what's where). Read-only data, like the
// programs in programs.S.
.section .rodata.font, "a"
.balign 16
.global font_bin
font_bin:
.incbin "assets/font.bin"
.global font_bin_end
font_bin_end:

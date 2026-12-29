package kernel

import "kernel:drivers/uart"

// Every character goes to two places: the serial port (your terminal) and the
// screen (screen_console.odin).
putc :: proc "contextless" (c: u8) {
	if c == '\b' {
		// On the screen '\b' removes the last character. A terminal (the
		// Mac's, on the serial port) only moves its cursor back for it: the
		// usual way to ERASE there is back, a space over it, back again.
		uart.putc('\b'); uart.putc(' '); uart.putc('\b')
	} else {
		uart.putc(c)
	}
	screen_putc(c)
}

// Print any mix of strings, numbers and addresses, in one call:
//   print("  task ", n, " frame at ", t.sp, "\n")
// Integers print in decimal; uintptr, rawptr and Hex(...) in hex.
// (Typed pointers like ^Task: pass uintptr(p). Telling every pointer type
// apart would need Odin's full type table in the kernel.)
//
// Strings may contain color markup:
//   "plain #love[pink-red text] plain"     a theme color by name (screen_theme.odin)
//   "plain #ff00dd[pink text] plain"       any color, as 6 hex digits
// `#` + a name or 6 hex digits + `[` starts a color; `]` goes back to the
// previous one. Colors can nest: "#love[red #foam[cyan] red again]", and the
// color carries across the arguments of ONE call, so numbers inside a colored
// part are colored too: print("#gold[", n, " tasks]").
// A `#` or `]` that isn't part of markup is printed as-is.
// The terminal gets the plain text, without the markup.
print :: proc "contextless" (args: ..any) {
	p: Printer
	p.color = FG
	for a in args {
		switch v in a {
		case string:  print_text(&p, v)
		case cstring: print_text(&p, string(v))
		case bool:    print_text(&p, "true" if v else "false")
		case Hex:     print_hex(&p, u64(v))
		case uintptr: print_hex(&p, u64(v))
		case rawptr:  print_hex(&p, u64(uintptr(v)))
		case int:     print_int(&p, i64(v))
		case i8:      print_int(&p, i64(v))
		case i16:     print_int(&p, i64(v))
		case i32:     print_int(&p, i64(v))
		case i64:     print_int(&p, v)
		case uint:    print_uint(&p, u64(v))
		case u8:      print_uint(&p, u64(v))
		case u16:     print_uint(&p, u64(v))
		case u32:     print_uint(&p, u64(v))
		case u64:     print_uint(&p, v)
		case:         print_text(&p, "<?>")
		}
	}
}

Hex :: distinct u64 // wrap a number to print it in hex: print(Hex(esr))

// The state of one print call: the current color and the colors to go back to.
@(private="file") Printer :: struct {
	color: u32,
	stack: [8]u32, // one per open `[`
	depth: int,
}

@(private="file") emit :: proc "contextless" (p: ^Printer, c: u8) {
	uart.putc(c)
	screen_putc(c, p.color)
}

// Text, with the color markup interpreted.
@(private="file") print_text :: proc "contextless" (p: ^Printer, s: string) {
	i := 0
	for i < len(s) {
		c := s[i]
		if c == '#' && p.depth < len(p.stack) {
			if new_color, n := markup_start(s[i:]); n > 0 {
				p.stack[p.depth] = p.color
				p.depth += 1
				p.color = new_color
				i += n // skip "#name[" or "#rrggbb["
				continue
			}
		}
		if c == ']' && p.depth > 0 {
			p.depth -= 1
			p.color = p.stack[p.depth]
			i += 1
			continue
		}
		emit(p, c)
		i += 1
	}
}

@(private="file") print_uint :: proc "contextless" (p: ^Printer, v: u64) {
	digits: [20]u8
	i := len(digits)
	x := v
	for {
		i -= 1
		digits[i] = '0' + u8(x % 10)
		x /= 10
		if x == 0 { break }
	}
	for d in digits[i:] { emit(p, d) } // digits never contain markup
}

@(private="file") print_int :: proc "contextless" (p: ^Printer, v: i64) {
	if v < 0 { emit(p, '-'); print_uint(p, u64(-(v + 1)) + 1) } else { print_uint(p, u64(v)) } // no overflow at the minimum
}

// e.g. 0x4089fe00: 8 digits for 32-bit values, 16 beyond. Handy for addresses.
@(private="file") print_hex :: proc "contextless" (p: ^Printer, v: u64) {
	HEX := "0123456789abcdef"
	emit(p, '0'); emit(p, 'x')
	n := 8 if v >> 32 == 0 else 16
	for i in 0 ..< n { emit(p, HEX[(v >> uint(4 * (n - 1 - i))) & 0xf]) }
}

// Is `s` (starting at a '#') the start of markup: "#rrggbb[" or "#name["?
// Returns the color and how many characters to skip, or 0 if it isn't.
@(private="file") markup_start :: proc "contextless" (s: string) -> (color: u32, n: int) {
	if len(s) >= 8 && s[7] == '[' {
		if c, ok := parse_hex_color(s[1:7]); ok { return c, 8 }
	}
	j := 1
	for j < len(s) && j <= 8 && s[j] >= 'a' && s[j] <= 'z' { j += 1 } // names: lowercase, short
	if j > 1 && j < len(s) && s[j] == '[' {
		if c, ok := theme_color(s[1:j]); ok { return c, j + 1 }
	}
	return 0, 0
}

// "ff00dd" -> 0xff00dd. ok is false if any character isn't a hex digit.
parse_hex_color :: proc "contextless" (hex: string) -> (color: u32, ok: bool) {
	for i in 0 ..< len(hex) {
		h := hex[i]
		digit: u32
		switch h {
		case '0' ..= '9': digit = u32(h - '0')
		case 'a' ..= 'f': digit = u32(h - 'a') + 10
		case 'A' ..= 'F': digit = u32(h - 'A') + 10
		case:             return 0, false
		}
		color = color << 4 | digit
	}
	return color, true
}


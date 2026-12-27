package std

// =============================================================================
// print: any mix of strings, numbers, bools and pointers in one call.
//
//     std.print("count = ", count, " at ", rawptr(&count), "\n")
//
// Integers print in decimal; rawptr, uintptr and Hex(...) in hex. Everything
// goes into one buffer and out with ONE write system call (std.write), so a
// line from one program never gets split by another program's output.
//
// `..any` makes it generic at RUNTIME: each argument arrives as (pointer to the
// value, its typeid), and add_any looks at the typeid. Odin's compile-time
// generics ($T) would make one copy per type instead, and could only take one
// type per call.
// =============================================================================

Hex :: distinct u64 // wrap a number to print it in hex: std.Hex(v)

print :: proc "contextless" (args: ..any) {
	b: Line
	for a in args { add_any(&b, a) }
	flush(&b)
}

// printf: a format string with {} where the arguments go, in order.
//
//     std.printf("count = {} at {}\n", count, rawptr(&count))
//
//   {}      the next argument, printed the way print prints it
//   {x}     the next argument, in hex (integers)
//   {{ }}   a literal { or }
//
// Mistakes stay visible instead of silently losing a value: a {} with no
// argument left prints {?}, and arguments left over are printed at the end.
// Like print, the whole result goes out in one write system call.
printf :: proc "contextless" (format: string, args: ..any) {
	b: Line
	next := 0 // the next argument to use
	i := 0
	for i < len(format) {
		c := format[i]
		switch {
		case c == '{' && i + 1 < len(format) && format[i + 1] == '{':
			add_byte(&b, '{'); i += 2
		case c == '}' && i + 1 < len(format) && format[i + 1] == '}':
			add_byte(&b, '}'); i += 2
		case c == '{' && i + 1 < len(format) && format[i + 1] == '}':
			if next < len(args) { add_any(&b, args[next]); next += 1 } else { add_string(&b, "{?}") }
			i += 2
		case c == '{' && i + 2 < len(format) && format[i + 1] == 'x' && format[i + 2] == '}':
			if next < len(args) {
				if v, ok := as_u64(args[next]); ok { add_hex(&b, v) } else { add_any(&b, args[next]) }
				next += 1
			} else {
				add_string(&b, "{?}")
			}
			i += 3
		case:
			add_byte(&b, c); i += 1 // anything else, including a lone { or }, as-is
		}
	}
	if next < len(args) { // more arguments than {}: show them anyway, before a final newline
		newline := b.n > 0 && b.buf[b.n - 1] == '\n'
		if newline { b.n -= 1 }
		for next < len(args) {
			add_string(&b, " ")
			add_any(&b, args[next])
			next += 1
		}
		if newline { add_byte(&b, '\n') }
	}
	flush(&b)
}

// An integer (or address) argument as a u64, for {x}.
@(private) as_u64 :: proc "contextless" (a: any) -> (u64, bool) {
	switch v in a {
	case int:     return u64(v), true
	case i8:      return u64(v), true
	case i16:     return u64(v), true
	case i32:     return u64(v), true
	case i64:     return u64(v), true
	case uint:    return u64(v), true
	case u8:      return u64(v), true
	case u16:     return u64(v), true
	case u32:     return u64(v), true
	case u64:     return v, true
	case uintptr: return u64(v), true
	case rawptr:  return u64(uintptr(v)), true
	case Hex:     return u64(v), true
	}
	return 0, false
}

// ---- The buffer ------------------------------------------------------------

@(private) Line :: struct {
	buf: [256]u8,
	n:   int,
}

@(private) flush :: proc "contextless" (b: ^Line) {
	if b.n > 0 { write(string(b.buf[:b.n])) }
	b.n = 0
}

@(private) add_byte :: proc "contextless" (b: ^Line, c: u8) {
	if b.n == len(b.buf) { flush(b) } // a very long line: send what's there, keep going
	b.buf[b.n] = c
	b.n += 1
}

@(private) add_string :: proc "contextless" (b: ^Line, s: string) {
	for i in 0 ..< len(s) { add_byte(b, s[i]) }
}

@(private) add_uint :: proc "contextless" (b: ^Line, v: u64) {
	digits: [20]u8
	i := len(digits)
	x := v
	for {
		i -= 1
		digits[i] = '0' + u8(x % 10)
		x /= 10
		if x == 0 { break }
	}
	add_string(b, string(digits[i:]))
}

@(private) add_int :: proc "contextless" (b: ^Line, v: i64) {
	if v < 0 { add_byte(b, '-'); add_uint(b, u64(-(v + 1)) + 1) } else { add_uint(b, u64(v)) } // -(v+1)+1: no overflow for the minimum
}

// 0x0000_0000 style: 8 digits for 32-bit values, 16 beyond.
@(private) add_hex :: proc "contextless" (b: ^Line, v: u64) {
	HEX := "0123456789abcdef"
	add_string(b, "0x")
	n := 8 if v >> 32 == 0 else 16
	for i in 0 ..< n { add_byte(b, HEX[(v >> uint(4 * (n - 1 - i))) & 0xf]) }
}

// What type is it? `any` carries a typeid next to the value's address.
@(private) add_any :: proc "contextless" (b: ^Line, a: any) {
	switch v in a {
	case string:  add_string(b, v)
	case cstring: add_string(b, string(v))
	case bool:    add_string(b, "true" if v else "false")
	case Hex:     add_hex(b, u64(v))
	case uintptr: add_hex(b, u64(v))
	case rawptr:  add_hex(b, u64(uintptr(v)))
	case int:     add_int(b, i64(v))
	case i8:      add_int(b, i64(v))
	case i16:     add_int(b, i64(v))
	case i32:     add_int(b, i64(v))
	case i64:     add_int(b, v)
	case uint:    add_uint(b, u64(v))
	case u8:      add_uint(b, u64(v))
	case u16:     add_uint(b, u64(v))
	case u32:     add_uint(b, u64(v))
	case u64:     add_uint(b, v)
	case:         add_string(b, "<?>") // not supported; pass pointers as rawptr(p)
	}
}

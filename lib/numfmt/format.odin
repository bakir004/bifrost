package numfmt

// format: fill `buf` from a template with {} placeholders, and return the
// filled part.
//
//   format(buf[:], "ESR {x} at {}", esr, "kmain")  ->  "ESR 0000000096000005 at kmain"
//
// Placeholders, taken in order, one argument each:
//   {}    integers in decimal (signed ones with '-'), strings as they are,
//         bools as true/false, pointers in hex
//   {x}   integers and pointers in hex, always 16 digits
//   {{    a literal '{'
// A placeholder with no argument left prints {?}; an argument of a type not
// listed above prints {type?}; arguments left over are ignored. If `buf`
// fills up, the text stops there (it never writes past the end).
format :: proc "contextless" (buf: []u8, template: string, args: ..any) -> string {
	n := 0  // bytes of buf filled so far
	next := 0 // the next argument to use
	digits: [21]u8 // one argument's digits: a '-' and 20 digits, the longest i64/u64

	put :: proc "contextless" (buf: []u8, n: ^int, s: string) {
		for i in 0 ..< len(s) {
			if n^ >= len(buf) { return }
			buf[n^] = s[i]
			n^ += 1
		}
	}

	i := 0
	for i < len(template) {
		c := template[i]
		if c == '{' && i + 1 < len(template) && template[i + 1] == '{' {
			put(buf, &n, "{"); i += 2; continue
		}
		hex_wanted := false
		if c == '{' && i + 1 < len(template) && template[i + 1] == '}' {
			i += 2
		} else if c == '{' && i + 2 < len(template) && template[i + 1] == 'x' && template[i + 2] == '}' {
			hex_wanted = true; i += 3
		} else {
			put(buf, &n, template[i:i + 1]); i += 1; continue
		}

		if next >= len(args) { put(buf, &n, "{?}"); continue }
		put(buf, &n, arg_text(digits[:], args[next], hex_wanted))
		next += 1
	}
	return string(buf[:n])
}

// One argument as text, with its digits written into `scratch` (21 bytes);
// format copies them into its buffer before the next argument reuses it.
@(private)
arg_text :: proc "contextless" (scratch: []u8, a: any, hex_wanted: bool) -> string {
	unsigned :: proc "contextless" (scratch: []u8, v: u64, hex_wanted: bool) -> string {
		return hex(scratch[:], v) if hex_wanted else dec(scratch[:], v)
	}
	signed :: proc "contextless" (scratch: []u8, v: i64, hex_wanted: bool) -> string {
		if hex_wanted { return hex(scratch[:], u64(v)) }
		if v >= 0 { return dec(scratch[:], u64(v)) }
		// -v overflows for the smallest i64, so compute it as -(v+1) + 1 in u64.
		digits := dec(scratch[1:], u64(-(v + 1)) + 1)
		start := len(scratch) - len(digits) - 1
		scratch[start] = '-'
		return string(scratch[start:])
	}
	switch v in a {
	case u8:      return unsigned(scratch, u64(v), hex_wanted)
	case u16:     return unsigned(scratch, u64(v), hex_wanted)
	case u32:     return unsigned(scratch, u64(v), hex_wanted)
	case u64:     return unsigned(scratch, v, hex_wanted)
	case uint:    return unsigned(scratch, u64(v), hex_wanted)
	case uintptr: return unsigned(scratch, u64(v), hex_wanted)
	case i8:      return signed(scratch, i64(v), hex_wanted)
	case i16:     return signed(scratch, i64(v), hex_wanted)
	case i32:     return signed(scratch, i64(v), hex_wanted)
	case i64:     return signed(scratch, v, hex_wanted)
	case int:     return signed(scratch, i64(v), hex_wanted)
	case rawptr:  return hex(scratch[:], u64(uintptr(v)))
	case string:  return v
	case bool:    return "true" if v else "false"
	}
	return "{type?}"
}

package numfmt

// Numbers to text, for printing. Imports nothing: the same code runs in the
// kernel and on the Mac (tests/). Nothing here allocates: the caller hands in
// a buffer, and each procedure returns the part of it that it filled.

// v in hex, always 16 digits: 0x4008a000 -> "000000004008a000". buf needs 16 bytes.
hex :: proc "contextless" (buf: []u8, v: u64) -> string {
	DIGITS := "0123456789abcdef"
	for i in 0 ..< 16 {
		buf[15 - i] = DIGITS[(v >> (u64(i) * 4)) & 0xf]
	}
	return string(buf[:16])
}

// v in decimal, as short as possible: 1234 -> "1234". buf needs 20 bytes for
// the longest u64. Fills from the end, since x % 10 gives the lowest digit first.
dec :: proc "contextless" (buf: []u8, v: u64) -> string {
	i := len(buf)
	x := v
	for {
		i -= 1
		buf[i] = '0' + u8(x % 10)
		x /= 10
		if x == 0 { break }
	}
	return string(buf[i:])
}

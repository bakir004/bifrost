package tests

import "core:testing"
import "lib:numfmt"

@(test)
hex_works :: proc(t: ^testing.T) {
	buf: [16]u8
	testing.expect_value(t, numfmt.hex(buf[:], 0), "0000000000000000")
	testing.expect_value(t, numfmt.hex(buf[:], 0x4008a000), "000000004008a000")
	testing.expect_value(t, numfmt.hex(buf[:], max(u64)), "ffffffffffffffff")
}

@(test)
dec_works :: proc(t: ^testing.T) {
	buf: [20]u8
	testing.expect_value(t, numfmt.dec(buf[:], 0), "0")
	testing.expect_value(t, numfmt.dec(buf[:], 7), "7")
	testing.expect_value(t, numfmt.dec(buf[:], 1234), "1234")
	testing.expect_value(t, numfmt.dec(buf[:], max(u64)), "18446744073709551615")
}

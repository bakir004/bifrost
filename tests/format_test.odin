package tests

import "core:testing"
import "lib:numfmt"

@(test)
format_works :: proc(t: ^testing.T) {
	buf: [128]u8
	f :: numfmt.format
	testing.expect_value(t, f(buf[:], "no placeholders"), "no placeholders")
	testing.expect_value(t, f(buf[:], "n={} s={} b={}", 42, "hi", true), "n=42 s=hi b=true")
	testing.expect_value(t, f(buf[:], "ESR {x}", u64(0x96000005)), "ESR 0000000096000005")
	testing.expect_value(t, f(buf[:], "{} {}", -7, min(i64)), "-7 -9223372036854775808")
	testing.expect_value(t, f(buf[:], "{} {}", u8(255), max(u64)), "255 18446744073709551615")
	testing.expect_value(t, f(buf[:], "{{}} {}", 1), "{}} 1")
	testing.expect_value(t, f(buf[:], "a={} b={}", 1), "a=1 b={?}")
	testing.expect_value(t, f(buf[:], "{}", 1.5), "{type?}")
	testing.expect_value(t, f(buf[:], "{} and {", 3), "3 and {")
	small: [5]u8
	testing.expect_value(t, f(small[:], "hello {}", 123), "hello") // fills up, stops
}

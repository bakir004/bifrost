package taskbar

import "lib:abi"
import "lib:font"
import "programs:std"

// The task strip: a thin window across the top of the screen that lists every
// running task. Just a program: it asks the kernel for the task list (the
// tasks syscall) and draws it into its own window, again and again.
// The task whose window has the focus is drawn in the frame color.

W :: abi.SCREEN_W     // the whole width: it's borderless
H :: 48               // the strip's height

BG    :: 0x00_11_11_1b // Catppuccin Mocha's "crust": darker than the desktop
TEXT  :: 0x00_cd_d6_f4 // Mocha's "text"
FRONT :: 0x00_f5_e0_dc // Mocha's "rosewater", like the window frames
PAD   :: 2 * font.CELL_W // the same gaps as before: they're layout, not text size
TEXT_Y :: (H - 30) / 2   // all text in the medium font (cells 30 px tall), centered vertically

@(export, link_name = "program_main")
main :: proc "c" () {
	pixels := std.window_create(0, 0, W, H, borderless = true)
	if pixels == nil {
		std.write("taskbar: refused\n")
		return
	}
	buf: [64]abi.Task_Info
	for {
		for &p in pixels { p = BG }
		x := PAD
		for &t in std.tasks(buf[:]) {
			// Only what you can switch to, in Cmd+N order: the kernel numbers
			// them (t.window), and leaves out windowless tasks (a shell shows
			// as its terminal) and borderless windows (us).
			if t.window == 0 { continue }
			color: u32 = FRONT if t.focused else TEXT
			x = font.draw_text(&font.medium, pixels, W, x, TEXT_Y, string(t.name[:t.name_len]), color) + PAD
		}
		// The date and time, centered: half of what the screen has left over
		// on each side of it.
		date_buf: [64]u8
		date := format_date(date_buf[:], std.clock())
		font.draw_text(&font.medium, pixels, W, (W - font.text_width(&font.medium, date)) / 2, TEXT_Y, date, TEXT)

		// The uptime clock, right-aligned: "up 0:01:23" (hours grow as needed).
		clock: [32]u8
		text := format_uptime(clock[:], std.uptime() / 1000)
		font.draw_text(&font.medium, pixels, W, W - PAD - font.text_width(&font.medium, text), TEXT_Y, text, TEXT)
		std.window_present()
		std.sleep(200) // five times a second: names change rarely, and the clock is still on time
	}
}

// "up H:MM:SS" into buf, for `seconds` of uptime.
format_uptime :: proc "contextless" (buf: []u8, seconds: u64) -> string {
	n := 0
	put :: proc "contextless" (buf: []u8, n: ^int, c: u8) { buf[n^] = c; n^ += 1 }
	for c in "up " { put(buf, &n, u8(c)) }
	h, m, s := seconds / 3600, seconds / 60 % 60, seconds % 60
	digits: [20]u8 // the hours, written backwards
	k := 0
	for { digits[k] = u8('0' + h % 10); k += 1; h /= 10; if h == 0 { break } }
	for k > 0 { k -= 1; put(buf, &n, digits[k]) }
	put(buf, &n, ':'); put(buf, &n, u8('0' + m / 10)); put(buf, &n, u8('0' + m % 10))
	put(buf, &n, ':'); put(buf, &n, u8('0' + s / 10)); put(buf, &n, u8('0' + s % 10))
	return string(buf[:n])
}

// "Tuesday · 30 Dec 2026 · 12:34" into buf, for `t` seconds since 1970.
format_date :: proc "contextless" (buf: []u8, t: u64) -> string {
	DAYS   :: [7]string{"Thursday", "Friday", "Saturday", "Sunday", "Monday", "Tuesday", "Wednesday"} // 1970-01-01 was a Thursday
	MONTHS :: [12]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
	days := t / 86400
	secs := t % 86400
	year, month, day := civil_from_days(i64(days))
	n := 0
	add :: proc "contextless" (buf: []u8, n: ^int, s: string) { for i in 0 ..< len(s) { buf[n^] = s[i]; n^ += 1 } }
	two :: proc "contextless" (buf: []u8, n: ^int, v: int) { buf[n^] = u8('0' + v / 10); buf[n^ + 1] = u8('0' + v % 10); n^ += 2 }
	days_names, month_names := DAYS, MONTHS
	add(buf, &n, days_names[days % 7])
	add(buf, &n, " · ")
	if day >= 10 { two(buf, &n, day) } else { buf[n] = u8('0' + day); n += 1 }
	add(buf, &n, " ")
	add(buf, &n, month_names[month - 1])
	add(buf, &n, " ")
	two(buf, &n, year / 100); two(buf, &n, year % 100)
	add(buf, &n, " · ")
	two(buf, &n, int(secs / 3600)); add(buf, &n, ":"); two(buf, &n, int(secs / 60 % 60))
	return string(buf[:n])
}

// The calendar date of day `z` counted from 1970-01-01 (Howard Hinnant's
// algorithm: shift to a calendar that starts on 1 March, so the leap day is
// the year's last, and count in 400-year eras, which always repeat exactly).
civil_from_days :: proc "contextless" (z: i64) -> (year, month, day: int) {
	z := z + 719468                      // days from 0000-03-01 instead
	era := z / 146097                    // 400-year eras (z >= 0 here)
	doe := z - era * 146097              // day of the era      [0, 146096]
	yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365 // year of the era [0, 399]
	doy := doe - (365 * yoe + yoe / 4 - yoe / 100)               // day of the year [0, 365], from 1 March
	mp  := (5 * doy + 2) / 153           // month from March    [0, 11]
	d   := doy - (153 * mp + 2) / 5 + 1  //                     [1, 31]
	m   := mp + 3 if mp < 10 else mp - 9 //                     [1, 12]
	y   := yoe + era * 400 + (1 if m <= 2 else 0)
	return int(y), int(m), int(d)
}

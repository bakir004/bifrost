package sh

import "lib:fs"
import "programs:std"

// =============================================================================
// sh: the shell. An ordinary user program, with no more rights than any other:
// it reads a line (read), splits it into words, and either runs a program
// (spawn + wait) or does a built-in command. Everything it needs from the
// kernel goes through system calls, like any program.
//
// The kernel starts it at boot and starts a new one whenever it ends
// (kernel/tty.odin), so `exit` just gives you a fresh shell.
//
// To add a command: a `case` in run_line, and a line in HELP.
// =============================================================================

// The prompt: "bf /docs> ". The folder's name is printed plain (write, not
// write_styled): a name may contain '#' or ']', which mustn't change colors.
prompt :: proc "contextless" () {
	buf: [256]u8
	std.write_styled("#iris[bf] ")
	std.write(std.getcwd(buf[:]))
	std.write_styled("#iris[>] ")
}

// `help` shows the everyday commands; `help CATEGORY` shows one category.
// To add a category: a HELP_ constant, a line in HELP_CATEGORIES, and a case
// in the "help" command.
HELP :: `  #gold[help]          this list          #gold[help] CATEGORY  more commands (below)
  #gold[./NAME]        run the program file NAME in this folder and wait for it; Ctrl+C ends it
                any path works: #gold[/bin/hello], #gold[../bin/ask] (#gold[ls /bin] lists the programs)
  #gold[PATH &]        run it in the background: the prompt comes back at once
  #gold[PATH heap=8M]  give it up to 8 MB of heap (default 4M; K and M work; with & too)
  #gold[kill] N        end task N (#gold[tasks] shows the numbers)
  #gold[echo] TEXT     print TEXT (colors: #NAME[text] or #RRGGBB[text])
  #gold[sleep] MS      sleep, and measure how long it really took
  #gold[clear]         clear the screen
  #gold[exit]          end this shell (the kernel starts a new one)
  #gold[quit]          power off (closes QEMU)
 kernel diagnostics (the kernel runs these and prints the answer):
  #gold[tasks]  #gold[mem]  #gold[memtest]  #gold[uptime]  #gold[elf] NAME  #gold[spawn] (a clock)  #gold[bench]  #gold[demo]  #gold[disk] [read N | write N TEXT]  #gold[fs]
  Up/Down  earlier commands.   Tab  complete a file name.
  Cmd + / Cmd -  zoom.   Shift+Up/Down, Page Up/Down  scroll back
`

HELP_CATEGORIES :: ` categories:
  #gold[fs]            files and folders on the disk
`

HELP_FS :: ` files on the disk (#gold[/bin/format] it first; paths start here, or at the root with a #gold[/]):
  #gold[cd] [FOLDER]         go to a folder (the root if none)
  #gold[pwd]                 where you are
  #gold[ls] [FOLDER]         list a folder (this one if none)
  #gold[cat] FILE            print a file
  #gold[write] FILE TEXT     make FILE hold TEXT (creates it, or replaces what it held)
  #gold[append] FILE TEXT    add TEXT at the end of FILE
  #gold[mkdir] FOLDER        make a folder
  #gold[rm] PATH             remove a file, or an empty folder
  #gold[fs]                  free blocks and inodes (a kernel diagnostic)
`

@(export, link_name = "program_main")
main :: proc "c" () {
	for {
		prompt()
		line, ok := edit()
		// The terminal refused: this shell no longer owns it (its own shell,
		// which ran it, has ended). Reading again would fail again, forever:
		// stop instead, like a Unix shell at end of input.
		if !ok { std.exit(1) }
		run_line(line) // with the terminal back in cooked mode: programs read whole lines
	}
}

MAX_WORDS :: 16

run_line :: proc "contextless" (line: string) {
	// "./ask   &" -> ["./ask", "&"]: slices of `line`, no allocation.
	words: [MAX_WORDS]string
	n := split(line, words[:])
	if n == 0 { return }
	w := words[:n]

	switch w[0] {
	case "help":
		if n < 2 {
			std.write_styled(HELP)
			std.write_styled(HELP_CATEGORIES)
			return
		}
		switch w[1] {
		case "fs": std.write_styled(HELP_FS)
		case:
			std.write("  no help category: ")
			std.write(w[1]) // plain: it's what the user typed
			std.write("\n")
			std.write_styled(HELP_CATEGORIES)
		}

	case "clear":
		std.write("\f") // form feed: the kernel's console clears the screen

	case "echo":
		// Everything after "echo", spaces kept, so markup like #love[two words] works.
		std.write_styled(rest_after(line, w[0]))
		std.write("\n")

	case "kill", "end":
		if n < 2 { std.write("  usage: kill N   (N from tasks)\n"); return }
		id, ok := parse_int(w[1])
		switch {
		case !ok:         std.printf("  not a number: {}\n", w[1])
		case std.kill(id): std.printf("  ended task {}\n", id)
		case:             std.printf("  can't end task {}\n", id)
		}

	case "sleep":
		if n < 2 { std.write("  usage: sleep MS\n"); return }
		ms, ok := parse_int(w[1])
		if !ok { std.write("  not a number\n"); return }
		t0 := std.time_us()
		std.sleep(u64(ms))
		took := std.time_us() - t0
		std.printf("  asked for {} ms, slept {}.{} ms\n", ms, took / 1000, took % 1000 / 100)

	case "ls":
		ls(w[1] if n >= 2 else ".")

	case "cd":
		path := w[1] if n >= 2 else "/"
		if err := std.chdir(path); err != nil { fail(path, err) }

	case "pwd":
		buf: [256]u8
		std.write(std.getcwd(buf[:]))
		std.write("\n")

	case "cat":
		if n < 2 { std.write("  usage: cat FILE\n"); return }
		cat(w[1])

	case "write", "append":
		if n < 3 { std.printf("  usage: {} FILE TEXT\n", w[0]); return }
		text := rest_after(rest_after(line, w[0]), w[1]) // everything after the file name
		flags: u64 = fs.OPEN_WRITE | fs.OPEN_CREATE
		flags |= fs.OPEN_APPEND if w[0] == "append" else fs.OPEN_TRUNCATE
		save(w[1], text, flags)

	case "mkdir":
		if n < 2 { std.write("  usage: mkdir FOLDER\n"); return }
		if err := std.mkdir(w[1]); err != nil { fail(w[1], err) }

	case "rm":
		if n < 2 { std.write("  usage: rm PATH\n"); return }
		if err := std.remove(w[1]); err != nil { fail(w[1], err) }

	case "exit":
		std.exit(0)

	case "quit", "shutdown":
		std.poweroff()

	case "tasks", "mem", "memtest", "uptime", "elf", "spawn", "bench", "demo", "disk", "fs":
		std.debug(line)

	case:
		// A path is a program file to run: "./ask", "/bin/ask", "../bin/peek".
		// A plain word that isn't a command is not a program: programs run
		// only by path, so it's always clear WHICH file runs.
		if !contains(w[0], '/') {
			// What the user typed goes out plain (write, not write_styled), so
			// markup in it can't recolor the rest of the screen.
			std.write("unknown command: ")
			std.write(w[0])
			std.write_styled(" (try #gold[help]; programs run by path: #gold[/bin/] + the name)\n")
			return
		}
		background, heap, ok := parse_options(w[1:])
		if ok { start(w[0], background, heap) }
	}
}

// Start program `name`: in the foreground, waiting until it ends, or in the
// background (detached) and return at once. False if it couldn't start.
start :: proc "contextless" (name: string, background: bool, heap: int) -> bool {
	id := std.spawn(name, detached = background, heap_limit = heap)
	if id < 0 {
		std.printf("  can't run {} (no such file, not a program, no free task slot, or heap limit too big)\n", name)
		return false
	}
	if background {
		std.printf("  [started {} as task {}]\n", name, id)
		return true
	}
	code, _ := std.wait(id)
	if code == 255 {
		std.write_styled("#muted[  (it was ended: crashed, panicked or killed)]\n")
	} else if code != 0 {
		std.printf("  (exited with code {})\n", code)
	}
	return true
}

// Split `s` at spaces into `out`; returns how many words.
split :: proc "contextless" (s: string, out: []string) -> int {
	n, i := 0, 0
	for i < len(s) && n < len(out) {
		for i < len(s) && s[i] == ' ' { i += 1 }
		start := i
		for i < len(s) && s[i] != ' ' { i += 1 }
		if i > start { out[n] = s[start:i]; n += 1 }
	}
	return n
}

// The text after the first word, without the spaces around it.
rest_after :: proc "contextless" (line, word: string) -> string {
	i := 0
	for i < len(line) && line[i] == ' ' { i += 1 }
	i += len(word)
	for i < len(line) && line[i] == ' ' { i += 1 }
	j := len(line)
	for j > i && line[j - 1] == ' ' { j -= 1 }
	return line[i:j]
}

// What comes after a program's name: "&" (run in the background) and
// "heap=SIZE" (its heap limit; SIZE like 512K, 8M or 100000). heap 0 = default.
parse_options :: proc "contextless" (words: []string) -> (background: bool, heap: int, ok: bool) {
	for word in words {
		switch {
		case word == "&":
			background = true
		case len(word) > 5 && word[:5] == "heap=":
			heap, ok = parse_size(word[5:])
			if !ok || heap == 0 { std.printf("  bad size: {} (like heap=512K or heap=8M)\n", word[5:]); return false, 0, false }
		case:
			std.printf("  unknown option: {} (try & or heap=SIZE)\n", word)
			return false, 0, false
		}
	}
	return background, heap, true
}

// "512K" -> 524288, "8M" -> 8388608, "100000" -> 100000.
parse_size :: proc "contextless" (s: string) -> (n: int, ok: bool) {
	if len(s) == 0 { return 0, false }
	unit := 1
	switch s[len(s) - 1] {
	case 'K', 'k': unit = 1024
	case 'M', 'm': unit = 1024 * 1024
	}
	digits := s[:len(s) - 1] if unit != 1 else s
	n = parse_int(digits) or_return
	return n * unit, true
}

parse_int :: proc "contextless" (s: string) -> (n: int, ok: bool) {
	if len(s) == 0 || len(s) > 9 { return 0, false }
	for c in transmute([]u8)s {
		if c < '0' || c > '9' { return 0, false }
		n = n * 10 + int(c - '0')
	}
	return n, true
}

// ---- Files ------------------------------------------------------------------

fail :: proc "contextless" (path: string, err: fs.Error) {
	std.printf("  {}: {}\n", path, fs.error_text(err))
}

// One line per entry: what it is, its size, its name.
ls :: proc "contextless" (path: string) {
	fd, err := std.open(path)
	if err != nil { fail(path, err); return }
	defer std.close(fd)
	info: fs.Dir_Info
	for {
		got, rerr := std.readdir(fd, &info)
		if rerr != nil { fail(path, rerr); return }
		if !got { break }
		name := string(info.name[:info.name_len])
		if info.type == .Dir {
			std.printf("  folder          {}/\n", name)
		} else {
			std.printf("  file  {}  {}\n", pad(info.size), name)
		}
	}
}

// A size in 9 columns, right-aligned: "     1234".
pad :: proc "contextless" (n: u64) -> string {
	@(static) buf: [9]u8
	for &c in buf { c = ' ' }
	i, v := len(buf), n
	for {
		i -= 1
		buf[i] = '0' + u8(v % 10)
		v /= 10
		if v == 0 || i == 0 { break }
	}
	return string(buf[:])
}

// The file's bytes, 512 at a time.
cat :: proc "contextless" (path: string) {
	fd, err := std.open(path)
	if err != nil { fail(path, err); return }
	defer std.close(fd)
	buf: [512]u8
	last: u8 = '\n'
	for {
		got, rerr := std.read_file(fd, buf[:])
		if rerr != nil { fail(path, rerr); return }
		if got == 0 { break }
		std.write(string(buf[:got]))
		last = buf[got - 1]
	}
	if last != '\n' { std.write("\n") } // so the prompt starts on a line of its own
}

// TEXT and a newline, into the file: replacing it (write) or after it (append).
save :: proc "contextless" (path, text: string, flags: u64) {
	fd, err := std.open(path, flags)
	if err != nil { fail(path, err); return }
	defer std.close(fd)
	if _, werr := std.write_file(fd, transmute([]u8)text); werr != nil { fail(path, werr); return }
	if _, werr := std.write_file(fd, transmute([]u8)string("\n")); werr != nil { fail(path, werr) }
}

// ---- The line editor: history and Tab completion --------------------------------
//
// At the prompt the shell puts the terminal in RAW mode, so it gets every key
// itself (the kernel's own line editing knows nothing of history or files),
// and draws the line itself: an echoed character is a write, a deleted one is
// a '\b' (the console removes the last character). Like bash with readline.

LINE_MAX    :: 256
HISTORY_MAX :: 32

line_buf: [LINE_MAX]u8 // the line being edited
line_len: int

history:       [HISTORY_MAX][LINE_MAX]u8 // the last 32 lines, a ring
history_len:   [HISTORY_MAX]int
history_count: int // lines ever added: the newest is at (history_count - 1) % HISTORY_MAX

// Read one command line, with editing. false: the terminal refused us.
edit :: proc "contextless" () -> (string, bool) {
	if !std.tty_raw(true) { return "", false }
	defer std.tty_raw(false)
	line_len = 0
	back := 0 // how far back in the history the line shown is; 0 = the one being typed
	draft: [LINE_MAX]u8 // what was typed before Up was pressed, for Down to bring back
	draft_len := 0
	for {
		k := std.read_key()
		if k < 0 { return "", false }
		switch c := u8(k); c {
		case '\n':
			std.write("\n")
			line := string(line_buf[:line_len])
			remember(line)
			return line, true
		case '\b':
			if line_len > 0 { line_len -= 1; std.write("\b") }
		case '\t':
			complete()
		case std.KEY_UP:
			if back < min(history_count, HISTORY_MAX) {
				if back == 0 { draft_len = copy(draft[:], line_buf[:line_len]) }
				back += 1
				i := (history_count - back) % HISTORY_MAX
				show(string(history[i][:history_len[i]]))
			}
		case std.KEY_DOWN:
			if back > 0 {
				back -= 1
				if back == 0 {
					show(string(draft[:draft_len]))
				} else {
					i := (history_count - back) % HISTORY_MAX
					show(string(history[i][:history_len[i]]))
				}
			}
		case std.KEY_CTRL_C: // abandon the line
			std.write_styled("#love[^C]\n")
			return "", true
		case ' ' ..= '~':
			insert(string([]u8{c}))
		}
	}
}

// Add text at the end of the line, and show it.
insert :: proc "contextless" (s: string) {
	n := copy(line_buf[line_len:LINE_MAX - 1], s)
	std.write(string(line_buf[line_len:line_len + n]))
	line_len += n
}

// Replace the whole line on screen: erase it, then draw the new one.
show :: proc "contextless" (s: string) {
	@(static) backspaces: [LINE_MAX]u8
	for i in 0 ..< line_len { backspaces[i] = '\b' }
	std.write(string(backspaces[:line_len]))
	line_len = 0
	insert(s)
}

// Keep a line for Up: not empty ones, and not the same line twice in a row.
remember :: proc "contextless" (line: string) {
	if len(rest_after(line, "")) == 0 { return }
	if history_count > 0 {
		last := (history_count - 1) % HISTORY_MAX
		if string(history[last][:history_len[last]]) == line { return }
	}
	i := history_count % HISTORY_MAX
	history_len[i] = copy(history[i][:], line)
	history_count += 1
}

// Tab: complete the file or folder name being typed (any word but the first,
// which is the command). One match: fill it in (a folder gets its '/', a
// file a space). Several: fill in what they all start with, or, if that adds
// nothing, list them.
complete :: proc "contextless" () {
	start := line_len // where the word being typed starts
	for start > 0 && line_buf[start - 1] != ' ' { start -= 1 }
	first_word := true
	for i in 0 ..< start { if line_buf[i] != ' ' { first_word = false } }
	if first_word && !contains(string(line_buf[start:line_len]), '/') { return } // a command: only ./NAME-like ones

	word := string(line_buf[start:line_len])
	cut := len(word) // "docs/no" -> folder "docs/", prefix "no"
	for cut > 0 && word[cut - 1] != '/' { cut -= 1 }
	folder, prefix := word[:cut], word[cut:]

	// Pass 1: how many match, and what they all start with.
	common: [fs.NAME_MAX]u8
	common_len, count := 0, 0
	only_is_folder := false
	fd, err := std.open(folder if folder != "" else ".")
	if err != nil { return }
	info: fs.Dir_Info
	for {
		got, rerr := std.readdir(fd, &info)
		if rerr != nil || !got { break }
		name := string(info.name[:info.name_len])
		if name == "." || name == ".." || !has_prefix(name, prefix) { continue }
		if count == 0 {
			common_len = copy(common[:], name)
		} else {
			n := 0
			for n < common_len && n < len(name) && common[n] == name[n] { n += 1 }
			common_len = n
		}
		only_is_folder = info.type == .Dir
		count += 1
	}
	std.close(fd)

	switch {
	case count == 0:
		return
	case count == 1:
		insert(string(common[len(prefix):common_len]))
		insert("/" if only_is_folder else " ")
	case common_len > len(prefix):
		insert(string(common[len(prefix):common_len]))
	case:
		// Pass 2: list them under the line, then draw the prompt and line again.
		std.write("\n")
		fd, err = std.open(folder if folder != "" else ".")
		if err != nil { return }
		for {
			got, rerr := std.readdir(fd, &info)
			if rerr != nil || !got { break }
			name := string(info.name[:info.name_len])
			if name == "." || name == ".." || !has_prefix(name, prefix) { continue }
			std.write(name)
			std.write("/  " if info.type == .Dir else "  ")
		}
		std.close(fd)
		std.write("\n")
		prompt()
		std.write(string(line_buf[:line_len]))
	}
}

has_prefix :: proc "contextless" (s, prefix: string) -> bool {
	return len(s) >= len(prefix) && s[:len(prefix)] == prefix
}

contains :: proc "contextless" (s: string, c: u8) -> bool {
	for i in 0 ..< len(s) { if s[i] == c { return true } }
	return false
}

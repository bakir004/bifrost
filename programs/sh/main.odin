package sh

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

PROMPT :: "#iris[bf>] "

HELP :: `  #gold[help]          this list
  #gold[NAME]          run program NAME and wait for it (#gold[programs] lists them); Ctrl+C ends it
  #gold[run] NAME      the same
  #gold[NAME &]        run it in the background: the prompt comes back at once
  #gold[kill] N        end task N (#gold[tasks] shows the numbers)
  #gold[echo] TEXT     print TEXT (colors: #NAME[text] or #RRGGBB[text])
  #gold[sleep] MS      sleep, and measure how long it really took
  #gold[clear]         clear the screen
  #gold[exit]          end this shell (the kernel starts a new one)
  #gold[quit]          power off (closes QEMU)
 kernel diagnostics (the kernel runs these and prints the answer):
  #gold[tasks]  #gold[mem]  #gold[memtest]  #gold[uptime]  #gold[programs]  #gold[elf] NAME  #gold[spawn] (a clock)  #gold[bench]  #gold[demo]
  Cmd + / Cmd -  zoom.   Shift+Up/Down, Page Up/Down  scroll back
`

@(export, link_name = "program_main")
main :: proc "c" () {
	buf: [256]u8
	for {
		std.write_styled(PROMPT)
		n := std.read(buf[:])
		// read refused: this shell no longer owns the terminal (its own
		// shell, which ran it, has ended). Reading again would fail again,
		// forever: stop instead, like a Unix shell at end of input.
		if n < 0 { std.exit(1) }
		line := string(buf[:n])
		if len(line) > 0 && line[len(line) - 1] == '\n' { line = line[:len(line) - 1] }
		run_line(line)
	}
}

MAX_WORDS :: 16

run_line :: proc "contextless" (line: string) {
	// "run  ask   &" -> ["run", "ask", "&"]: slices of `line`, no allocation.
	words: [MAX_WORDS]string
	n := split(line, words[:])
	if n == 0 { return }
	w := words[:n]

	switch w[0] {
	case "help":
		std.write_styled(HELP)

	case "clear":
		std.write("\f") // form feed: the kernel's console clears the screen

	case "echo":
		// Everything after "echo", spaces kept, so markup like #love[two words] works.
		std.write_styled(rest_after(line, w[0]))
		std.write("\n")

	case "run":
		if n < 2 { std.write("  usage: run NAME [&]\n"); return }
		start(w[1], n >= 3 && w[2] == "&")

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

	case "exit":
		std.exit(0)

	case "quit", "shutdown":
		std.poweroff()

	case "tasks", "mem", "memtest", "uptime", "programs", "elf", "spawn", "bench", "demo":
		std.debug(line)

	case:
		// Not a command: maybe a program's name.
		if !start(w[0], n >= 2 && w[1] == "&", quiet = true) {
			// What the user typed goes out plain (write, not write_styled), so
			// markup in it can't recolor the rest of the screen.
			std.write("unknown command: ")
			std.write(w[0])
			std.write_styled(" (try #gold[help])\n")
		}
	}
}

// Start program `name`: in the foreground, waiting until it ends, or in the
// background (detached) and return at once. False if it couldn't start.
start :: proc "contextless" (name: string, background: bool, quiet := false) -> bool {
	id := std.spawn(name, detached = background)
	if id < 0 {
		if !quiet { std.printf("  can't start {} (no such program, or no free task slot)\n", name) }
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

parse_int :: proc "contextless" (s: string) -> (n: int, ok: bool) {
	if len(s) == 0 || len(s) > 9 { return 0, false }
	for c in transmute([]u8)s {
		if c < '0' || c > '9' { return 0, false }
		n = n * 10 + int(c - '0')
	}
	return n, true
}

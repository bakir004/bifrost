package kernel

import "core:strings"
import "kernel:arch"
import "kernel:drivers/timer"

// ---- The shell: read a line, split it into words, run the command. ---------
//
// kmain's loop hands every typed character to shell_key. Characters collect
// in `line` until Enter; then run_command splits the line into words and
// looks the first word up in a switch.
//
// To add a command: add a `case "name":` in run_command, and a line in help.

LINE_MAX :: 256
line: [LINE_MAX]u8 // what's been typed since the last Enter
line_len: int

PROMPT :: "#iris[bf>] "

// ---- The foreground program ---------------------------------------------
// `run NAME` starts a program in the FOREGROUND: the shell prints no prompt
// while it runs, and typing goes to the program (read(), trap_syscall.odin)
// instead of to the shell. Enter hands a line over; Ctrl+C ends the program.
// When it ends, however that happens, foreground_ended prints the prompt
// again. `run NAME &` starts it in the background: the prompt comes back at
// once, and the program may not read.
foreground := -1   // the task that owns the keyboard and the prompt, or -1
started_foreground: bool // set by `run`: the program, not this command, owes the next prompt
input_line: [LINE_MAX]u8
input_len: int
input_ready: bool  // Enter was pressed: the line is complete, the foreground program may take it

foreground_key :: proc(c: u8) {
	if input_ready { return } // the program hasn't taken the last line yet
	switch c {
	case CTRL_C:
		print("#love[^C]\n")
		kill_job(foreground) // it and what it spawned; foreground_ended prints the prompt
	case '\n':
		putc('\n')
		input_line[input_len] = '\n' // there's always room: see the LINE_MAX - 1 below
		input_len += 1
		input_ready = true
		// Wake whoever in the foreground job waits in read(). (Waking a task
		// blocked in wait is harmless: it re-runs its wait and blocks again.)
		for i in 0 ..< task_count {
			if tasks[i].state == .Blocked && i != SHELL_TASK && in_foreground(i) { tasks[i].state = .Ready }
		}
	case '\b':
		if input_len > 0 { input_len -= 1; putc('\b') }
	case ' ' ..= '~':
		if input_len < LINE_MAX - 1 {
			input_line[input_len] = c
			input_len += 1
			putc(c)
		}
	}
}

STATE_NAMES := [Task_State]string{
	.Ready = "ready   ", .Running = "running ", .Sleeping = "sleeping", .Blocked = "blocked ", .Zombie = "zombie  ", .Done = "done    ",
}

shell_start :: proc() {
	print("Welcome to #iris[Bifrost], the bridge between your programs and the hardware.\n")
	print("Type #gold[help] for a list of commands.\n")
	print(PROMPT)
}

// Task `n` just ended (exit, panic, crash, Ctrl+C or kill). If it was the
// foreground program, the keyboard and the prompt belong to the shell again.
// Runs with IRQs masked (in a system call or exception, or from task_kill).
foreground_ended :: proc "contextless" (n: int) {
	if n != foreground { return }
	foreground, input_len, input_ready = -1, 0, false
	print(PROMPT)
}

// One typed character.
shell_key :: proc(c: u8) {
	if foreground >= 0 { foreground_key(c); return }

	switch c {
	case '\n':
		putc('\n')
		started_foreground = false
		run_command(string(line[:line_len]))
		line_len = 0
		if !started_foreground { print(PROMPT) }
	case '\b':
		// Only erase what was typed, never the prompt.
		if line_len > 0 {
			line_len -= 1
			putc('\b')
		}
	case ' ' ..= '~':
		if line_len < LINE_MAX {
			line[line_len] = c
			line_len += 1
			putc(c) // show it (putc draws plain text, no markup)
		}
	}
}

run_command :: proc(input: string) {
	// "echo  hi   there" -> ["echo", "hi", "there"]. fields() allocates the
	// list with context.allocator, so this goes through your allocator.
	words := strings.fields(input)
	defer delete(words)
	if len(words) == 0 { return }

	switch words[0] {
	case "help":
		print("  #gold[help]      this list\n")
		print("  #gold[clear]     clear the screen\n")
		print("  #gold[echo] TEXT print TEXT (colors: #NAME[text] or #RRGGBB[text])\n")
		print("  #gold[mem]       show the allocator's free list\n")
		print("  #gold[memtest]   run the allocator tests\n")
		print("  #gold[uptime]    time since boot\n")
		print("  #gold[tasks]     list the tasks\n")
		print("  #gold[spawn]     start another clock task that tracks its own time\n")
		print("  #gold[run] NAME  start a user program (#gold[programs] lists them); Ctrl+C ends it\n")
		print("  #gold[run] NAME &  ...in the background: the prompt comes back at once\n")
		print("  #gold[programs]  list the user programs\n")
		print("  #gold[elf] NAME  show a program's ELF segments: what the loader maps\n")
		print("  #gold[kill] N    end task N (see tasks for the numbers; #gold[end] N works too)\n")
		print("  #gold[demo]      font and color test\n")
		print("  #gold[sleep] MS  put the shell to sleep and measure how long it really slept\n")
		print("  #gold[bench]     time how fast the screen draws\n")
		print("  #gold[quit]      power off (closes QEMU)\n")
		print("  Cmd + / Cmd -  zoom\n")
		print("  Shift+Up/Down, Page Up/Down  scroll back through old output\n")

	case "clear":
		screen_clear()

	case "echo":
		// Print everything after the word "echo", spaces included, so markup
		// like #love[two words] isn't split apart.
		rest := input[strings.index(input, "echo") + len("echo"):]
		print(strings.trim_space(rest))
		print("\n")

	case "mem":
		blocks, free := 0, 0
		for b := my_allocator.free_list; b != nil; b = b.next {
			print("  [", uintptr(b), ", ", b.size, " B]\n")
			blocks += 1
			free += b.size
		}
		print("  ", free, " bytes free in ", blocks, " block(s)\n")
		print("  pages: ", free_count, " of ", page_total, " free (4 KB each)\n")

	case "memtest":
		memory_test()

	case "uptime":
		seconds := ticks / TICK_HZ
		print("  up ", seconds / 60, " min ", seconds % 60, " s (", ticks, " timer ticks)\n")
		// The hardware counter runs on its own, interrupts or not: the reference.
		real_ms := timer.micros() / 1000
		print("  hardware counter: ", real_ms, " ms since power-on, ticks say ",
		      ticks * 1000 / TICK_HZ, " ms since IRQs were enabled\n")
		print("  counter frequency: ", timer.frequency(), " Hz (read from CNTFRQ_EL0)\n")

	case "tasks":
		for i in 0 ..< task_count {
			t := tasks[i]
			if t.state == .Done { continue }
			print("  ", i, "  ", t.name)
			if t.parent >= 0 { print(" (child of ", t.parent, ")") }
			print("  state ", STATE_NAMES[t.state])
			print("  switched to ", t.switches, "x")
			print("  cpu ", t.run_ticks * 1000 / TICK_HZ, " ms")
			if i != current { print("  frame at ", t.sp) }
			print("\n")
		}

	case "spawn":
		// Name it "clockN": built in a local buffer, then copied with
		// strings.clone (your allocator), because the task keeps the name
		// long after this command returns.
		n := task_free_slot()
		if n < 0 {
			print("  can't: already ", MAX_TASKS, " tasks (#gold[kill] one first)\n")
			break
		}
		buf: [6]u8 = {'c', 'l', 'o', 'c', 'k', '0' + u8(n)}
		name := string(buf[:]) // task_create keeps its own copy
		colors := [?]u32{FOAM, ROSE, LOVE, PINE, IRIS, GOLD}
		if task_create(name, colors[n % len(colors)], stopwatch_task) >= 0 {
			print("  started task ", n, ": ", name, "\n")
		}

	case "programs":
		for name in PROGRAM_NAMES {
			print("  ", name, "  ", len(program_image(name)), " bytes\n")
		}
		print("  each one runs at ", uintptr(USER_BASE), ", in its own address space\n")

	case "elf":
		if len(words) < 2 { print("  usage: elf NAME\n"); break }
		image := program_image(words[1])
		if image == nil { print("  no program called "); print(words[1]); print("\n"); break }
		info, err := elf_check(image)
		if err != "" { print("  #love[rejected:] ", err, "\n"); break }
		print("  entry ", info.entry, "   heap starts at ", info.brk, "\n")
		for s in info.segments {
			if s.type != PT_LOAD { continue }
			perms := [3]u8{'-', '-', '-'}
			if s.flags & PF_R != 0 { perms[0] = 'r' }
			if s.flags & PF_W != 0 { perms[1] = 'w' }
			if s.flags & PF_X != 0 { perms[2] = 'x' }
			print("  #gold[", string(perms[:]), "]  ", uintptr(s.vaddr), "  ", s.memsz, " bytes in memory, ",
			      s.filesz, " from the file")
			if s.memsz > s.filesz { print(" (+", s.memsz - s.filesz, " zeroed: .bss)") }
			print("\n")
		}

	case "run":
		if len(words) < 2 { print("  usage: run NAME   (#gold[programs] lists them)\n"); break }
		image := program_image(words[1])
		if image == nil { print("  no program called "); print(words[1]); print("\n"); break }
		background := len(words) >= 3 && words[2] == "&"
		// The program runs at EL0 and reaches the kernel only through `svc`.
		// IRQs masked from creating it to recording it as the foreground: it
		// can't run, and so can't end, before `foreground` names it.
		flags := arch.irq_save()
		slot, err := task_create_user(words[1], ROSE, image)
		if slot >= 0 && !background {
			foreground = slot
			input_len, input_ready = 0, false
			started_foreground = true
		}
		arch.irq_restore(flags)
		if slot < 0 { print("  can't start it: ", err, "\n") }

	case "kill", "end":
		if len(words) < 2 { print("  usage: kill N   (N from the tasks command)\n"); break }
		n, ok := parse_int(words[1])
		switch {
		case !ok:             print("  not a number: "); print(words[1]); print("\n")
		case n == SHELL_TASK: print("  can't end the shell: it's the task running this command\n")
		case task_kill(n):    print("  ended task ", n, "\n")
		case:                 print("  no running task ", n, "\n")
		}

	case "quit", "exit", "shutdown":
		print("  powering off. bye!\n")
		arch.power_off()

	case "sleep":
		// Measures a real sleep: how long did sleep(N) actually take?
		if len(words) < 2 { print("  usage: sleep MS\n"); break }
		ms, ok := parse_int(words[1])
		if !ok { print("  not a number\n"); break }
		t0 := timer.now()
		sleep(u64(ms))
		took := (timer.now() - t0) * 1_000_000 / timer.frequency()
		print("  asked for ", ms, " ms, slept ", took / 1000, ".", took % 1000 / 100, " ms\n")

	case "bench":
		freq := timer.frequency()
		// 1. One glyph, many times, in the top-left cell.
		N :: 20_000
		t0 := timer.now()
		for i in 0 ..< N { draw_glyph('A' + u8(i % 26), 0, 0, FG) }
		glyph_ns := (timer.now() - t0) * 1_000_000_000 / freq / N
		// 2. Redrawing the whole visible screen of text.
		R :: 20
		t0 = timer.now()
		for _ in 0 ..< R { redraw() }
		redraw_us := (timer.now() - t0) * 1_000_000 / freq / R
		// 3. Scrolling the text area up one row (then put the screen back).
		t0 = timer.now()
		for _ in 0 ..< R { scroll_screen_up() }
		scroll_us := (timer.now() - t0) * 1_000_000 / freq / R
		redraw()
		print("  one glyph:          ", glyph_ns, " ns (at ", font().px, " px)\n")
		print("  full-screen redraw: ", redraw_us, " us\n")
		print("  scroll one row:     ", scroll_us, " us\n")

	case "demo":
		print("ABCDEFGHIJKLMNOPQRSTUVWXYZ abcdefghijklmnopqrstuvwxyz\n")
		print("0123456789 !\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~\n")
		print("Rose Pine: #love[love] #gold[gold] #rose[rose] #pine[pine] #foam[foam] #iris[iris] #subtle[subtle] #muted[muted] text\n")
		print("Nested: #gold[gold #foam[foam] gold again] text.  Any hex color: #ff00dd[ff00dd]\n")
		print("Not markup: #12 #xyzxyz[ ] stay as text\n")

	case:
		// words[0] is what the user typed: printed on its own, so markup in it
		// (a typed "#ff0000[") can't change the colors of the rest of the line.
		print("unknown command: "); print(words[0]); print(" (try #gold[help])\n")
	}
}

// "42" -> 42, true. Anything that isn't all digits -> false.
parse_int :: proc(s: string) -> (n: int, ok: bool) {
	if len(s) == 0 || len(s) > 9 { return 0, false }
	for c in transmute([]u8)s {
		if c < '0' || c > '9' { return 0, false }
		n = n * 10 + int(c - '0')
	}
	return n, true
}

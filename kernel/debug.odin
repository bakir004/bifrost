package kernel

import "core:strconv"
import "core:strings"
import "kernel:drivers/disk"
import "kernel:drivers/timer"
import "lib:elf"

// =============================================================================
// Kernel diagnostics: commands that look INSIDE the kernel (its heap, its
// task table, its drawing speed). A program can't do these itself, so the
// shell passes them to the kernel with the debug system call (SYS_DEBUG), and
// the kernel prints the answer. Runs inside that system call, IRQs masked.
//
// To add one: a `case` below, and a line in sh's help (programs/sh).
// Returns false if there's no such diagnostic.
// =============================================================================

debug_command :: proc(input: string) -> bool {
	words := strings.fields(input)
	defer delete(words)
	if len(words) == 0 { return false }

	switch words[0] {
	case "mem":
		blocks, free := 0, 0
		for b := kernel_heap.free_list; b != nil; b = b.next {
			print("  [", uintptr(b), ", ", b.size, " B]\n")
			blocks += 1
			free += b.size
		}
		print("  ", free, " bytes free in ", blocks, " block(s)\n")
		print("  pages: ", free_count, " of ", page_total, " free (4 KB each)\n")

	case "memtest":
		memory_test()

	case "tasks":
		for i in 0 ..< task_count {
			t := tasks[i]
			if t.state == .Done { continue }
			print("  ", i, "  ", t.name)
			if t.parent >= 0 { print(" (child of ", t.parent, ")") }
			print("  state ", STATE_NAMES[t.state])
			print("  switched to ", t.switches, "x")
			print("  cpu ", t.run_ticks * 1000 / TICK_HZ, " ms")
			if t.table != nil {
				print("  heap ", int(t.brk - t.heap_base) / 1024, " / ", int(t.heap_max - t.heap_base) / 1024, " KB")
			}
			if i != current { print("  frame at ", t.sp) }
			print("\n")
		}

	case "uptime":
		seconds := ticks / TICK_HZ
		print("  up ", seconds / 60, " min ", seconds % 60, " s (", ticks, " timer ticks)\n")
		real_ms := timer.micros() / 1000
		print("  hardware counter: ", real_ms, " ms since power-on, ticks say ",
		      ticks * 1000 / TICK_HZ, " ms since IRQs were enabled\n")
		print("  counter frequency: ", timer.frequency(), " Hz (read from CNTFRQ_EL0)\n")

	case "elf":
		if len(words) < 2 { print("  usage: elf NAME\n"); break }
		image := program_image(words[1])
		if image == nil { print("  no program called "); print(words[1]); print("\n"); break }
		info, err := elf.check(image, USER_BASE, u64(USER_HEAP_LIMIT), PAGE_SIZE)
		if err != "" { print("  #love[rejected:] ", err, "\n"); break }
		print("  entry ", info.entry, "   heap starts at ", info.brk, "\n")
		for s in info.segments {
			if s.type != elf.PT_LOAD { continue }
			perms := [3]u8{'-', '-', '-'}
			if s.flags & elf.PF_R != 0 { perms[0] = 'r' }
			if s.flags & elf.PF_W != 0 { perms[1] = 'w' }
			if s.flags & elf.PF_X != 0 { perms[2] = 'x' }
			print("  #gold[", string(perms[:]), "]  ", uintptr(s.vaddr), "  ", s.memsz, " bytes in memory, ",
			      s.filesz, " from the file")
			if s.memsz > s.filesz { print(" (+", s.memsz - s.filesz, " zeroed: .bss)") }
			print("\n")
		}

	case "spawn":
		// Another clock task, inside the kernel (kernel tasks aren't programs).
		n := task_free_slot()
		if n < 0 { print("  can't: no task slot or no memory for its stack\n"); break }
		// "clock" + the slot number in decimal (any size: there can be 8192)
		buf: [16]u8 = {0 = 'c', 1 = 'l', 2 = 'o', 3 = 'c', 4 = 'k'}
		digits: [8]u8
		d, v := 0, n
		for { digits[d] = '0' + u8(v % 10); d += 1; v /= 10; if v == 0 { break } }
		for i in 0 ..< d { buf[5 + i] = digits[d - 1 - i] }
		name := string(buf[:5 + d]) // task_create keeps its own copy
		colors := [?]u32{FOAM, ROSE, LOVE, PINE, IRIS, GOLD}
		if task_create(name, colors[n % len(colors)], stopwatch_task) >= 0 {
			print("  started task ", n, ": ", name, "\n")
			draw_status()
		}

	case "disk":
		// disk               its size
		// disk read N        the start of block N, as hex and text
		// disk write N TEXT  TEXT at the start of block N (the rest zeroed)
		disk_command(words[1:])

	case "fs":
		if !fs_ready() { print("  no file system on the disk (run #gold[/bin/format])\n"); break }
		free_blocks, free_inodes := fs_free_counts()
		sb := fs_sb
		print("  BFFS: ", sb.block_count, " blocks of 4 KB, data from block ", sb.data_start, "\n")
		print("  free: ", free_blocks, " blocks (", free_blocks * 4 / 1024, " MB), ", free_inodes, " of ", sb.inode_count, " inodes\n")

	case "bench":
		freq := timer.frequency()
		N :: 20_000
		t0 := timer.now()
		for i in 0 ..< N { draw_glyph('A' + u8(i % 26), 0, 0, FG) }
		glyph_ns := (timer.now() - t0) * 1_000_000_000 / freq / N
		R :: 20
		t0 = timer.now()
		for _ in 0 ..< R { redraw() }
		redraw_us := (timer.now() - t0) * 1_000_000 / freq / R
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
		return false
	}
	return true
}

// One block of the disk, for the disk command. A global, not a local: the disk
// copies it by PHYSICAL address, and a local would be on the kernel stack,
// which is virtual only (drivers/disk refuses such a buffer).
@(private="file") disk_buf: [disk.BLOCK_SIZE]u8

@(private="file")
disk_command :: proc(args: []string) {
	if !disk.present() { print("  no disk\n"); return }
	if len(args) == 0 {
		print("  ", disk.blocks, " blocks of ", disk.BLOCK_SIZE, " B = ", disk.blocks * disk.BLOCK_SIZE / (1024 * 1024), " MB\n")
		print("  #muted[disk read N]  #muted[disk write N TEXT]\n")
		return
	}
	n: u64
	ok := false
	if len(args) >= 2 { n, ok = strconv.parse_u64(args[1]) }
	if !ok || n >= disk.blocks { print("  which block? 0 to ", disk.blocks - 1, "\n"); return }

	switch args[0] {
	case "read":
		if !disk.read_block(n, disk_buf[:]) { print("  the disk refused\n"); return }
		// The first 64 bytes: 4 rows of 16, hex then the same bytes as text.
		for row in 0 ..< 4 {
			print("  ", Hex(row * 16), "  ")
			for i in 0 ..< 16 {
				b := disk_buf[row * 16 + i]
				print_byte_hex(b)
				print(" ")
			}
			print(" ")
			for i in 0 ..< 16 {
				b := disk_buf[row * 16 + i]
				c := [1]u8{b if b >= 0x20 && b < 0x7f else '.'}
				print(string(c[:]))
			}
			print("\n")
		}
	case "write":
		if len(args) < 3 { print("  disk write N TEXT\n"); return }
		disk_buf = {}
		text := strings.join(args[2:], " ")
		defer delete(text)
		copy(disk_buf[:], text)
		ok := disk.write_block(n, disk_buf[:])
		fs_forget() // a raw write: the file system's cache may be stale now
		if !ok { print("  the disk refused\n"); return }
		print("  wrote ", len(text), " bytes to block ", n, "\n")
	case:
		print("  disk, disk read N, disk write N TEXT\n")
	}
}

@(private="file")
print_byte_hex :: proc(b: u8) {
	digits := "0123456789abcdef"
	s := [2]u8{digits[b >> 4], digits[b & 15]}
	print(string(s[:]))
}

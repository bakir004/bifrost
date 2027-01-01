package kernel

import "kernel:arch"
import "lib:elf"

// =============================================================================
// The ELF loader: build a program's address space from its ELF file.
// Reading and checking the file is lib/elf (pure: it only reads bytes). This
// file does the kernel's part: pages, permissions, the stack.
// =============================================================================

// The programs, built by the Makefile and embedded in the kernel's .rodata.
// (Later they'll come from the disk instead.)
FILES_ELF    :: #load("../build/programs/files.elf")
TASKBAR_ELF  :: #load("../build/programs/taskbar.elf")
TERMINAL_ELF :: #load("../build/programs/terminal.elf")
SHELL_ELF    :: #load("../build/programs/shell.elf")
FORMAT_ELF   :: #load("../build/programs/format.elf")
HELP_ELF     :: #load("../build/programs/help.elf")
CLEAR_ELF    :: #load("../build/programs/clear.elf")
PWD_ELF      :: #load("../build/programs/pwd.elf")
LS_ELF       :: #load("../build/programs/ls.elf")
CAT_ELF      :: #load("../build/programs/cat.elf")
WRITE_ELF    :: #load("../build/programs/write.elf")
MKDIR_ELF    :: #load("../build/programs/mkdir.elf")
RM_ELF       :: #load("../build/programs/rm.elf")
SHUTDOWN_ELF :: #load("../build/programs/shutdown.elf")
LAUNCHER_ELF :: #load("../build/programs/launcher.elf")
SEED_ELF     :: #load("../build/programs/seed.elf")

// What spawn can start, by name.
Program :: struct { name: string, image: []u8 }
PROGRAMS := [?]Program{
	{"taskbar", TASKBAR_ELF}, {"terminal", TERMINAL_ELF}, {"shell", SHELL_ELF}, {"launcher", LAUNCHER_ELF},
	{"files", FILES_ELF},
	{"help", HELP_ELF}, {"clear", CLEAR_ELF}, {"pwd", PWD_ELF}, {"ls", LS_ELF}, {"cat", CAT_ELF},
	{"write", WRITE_ELF}, {"mkdir", MKDIR_ELF}, {"rm", RM_ELF}, {"format", FORMAT_ELF}, {"shutdown", SHUTDOWN_ELF}, {"seed", SEED_ELF},
}

find_program :: proc "contextless" (name: string) -> (image: []u8, ok: bool) {
	for p in PROGRAMS {
		if p.name == name { return p.image, true }
	}
	return nil, false
}

// The page flags for a segment's ELF flags (PF_R / PF_W / PF_X).
// lib/elf already refused segments that are both writable and executable.
segment_page_flags :: proc "contextless" (flags: u32) -> u64 {
	if flags & elf.PF_X != 0 { return USER_CODE } // read + run
	if flags & elf.PF_W != 0 { return USER_DATA } // read + write
	return USER_RO                                // read only
}

// A fresh address space holding the program in `image`: each LOAD segment
// copied into its own pages, with its own permissions, and a stack. Returns
// where it starts. On failure nothing leaks: what was taken is given back.
load_program :: proc(image: []u8) -> (table: ^arch.Page_Table, entry, brk: uintptr, err: string) {
	info: elf.Info
	info, err = elf.check(image, USER_BASE, u64(USER_WINDOW_BASE), PAGE_SIZE)
	if err != "" { return nil, 0, 0, err }

	table = address_space_new()
	if table == nil { return nil, 0, 0, "out of pages" }

	for s in info.segments {
		if s.type != elf.PT_LOAD || s.memsz == 0 { continue }
		flags := segment_page_flags(s.flags)
		for off := u64(0); off < s.memsz; off += PAGE_SIZE {
			page := map_page(table, uintptr(s.vaddr + off), flags) // zeroed: what isn't copied stays 0 (.bss)
			if page == 0 {
				address_space_free(table)
				return nil, 0, 0, "out of pages"
			}
			// The part of the file's bytes that falls in this page (maybe none).
			// Written through the kernel's own address for the page (its
			// physical one), so the program's read-only permission doesn't apply.
			if off < s.filesz {
				n := min(PAGE_SIZE, s.filesz - off)
				copy(([^]u8)(rawptr(page))[:n], image[s.offset + off:][:n])
			}
			if s.flags & elf.PF_X != 0 { arch.sync_code(page, PAGE_SIZE) } // the CPU will FETCH from it
		}
	}

	// The stack: not in the ELF file, the kernel decides it.
	for va := uintptr(USER_STACK_BOTTOM); va < USER_STACK_TOP; va += PAGE_SIZE {
		if map_page(table, va, USER_DATA) == 0 {
			address_space_free(table)
			return nil, 0, 0, "out of pages"
		}
	}
	return table, info.entry, info.brk, "" // the heap starts at brk: after the last segment
}

// Load an ELF program and give it a Ready task. Returns the task's slot, or -1.
elf_program :: proc(name: string, image: []u8, arg: u64 = 0, parent: u64 = 0) -> int {
	table, entry, brk, err := load_program(image)
	if err != "" {
		print("can't load {}: {}\n", name, err)
		return -1
	}
	return task_create_user(name, table, entry, USER_STACK_TOP, arg, brk, parent = parent)
}

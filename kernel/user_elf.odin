package kernel

import "kernel:arch"
import "lib:elf"

// =============================================================================
// The ELF loader: build a program's address space from its ELF file.
// Reading and checking the file is lib/elf (pure, host-tested). This file
// does the kernel's part: pages, permissions, the stack.
// =============================================================================

// The page permissions for a segment's flags. The kernel may never run user
// code (PXN); only code segments are executable for the program.
segment_page_flags :: proc "contextless" (flags: u32) -> u64 {
	if flags & elf.PF_X != 0 { return arch.AP_EL0_RO | arch.PXN }             // code: read + execute
	if flags & elf.PF_W != 0 { return arch.AP_EL0 | arch.PXN | arch.UXN }     // data: read + write
	return arch.AP_EL0_RO | arch.PXN | arch.UXN                           // constants: read only
}

// Build the address space for a program: each LOAD segment copied into fresh
// pages with its own permissions, and a stack. On failure nothing leaks:
// whatever was already taken is given back.
load_program :: proc(image: []u8) -> (table: ^arch.Page_Table, info: elf.Info, err: string) {
	info, err = elf.check(image, USER_BASE, u64(USER_HEAP_LIMIT), PAGE_SIZE)
	if err != "" { return nil, {}, err }

	table = new_address_space()
	if table == nil { return nil, {}, "out of pages" }

	for s in info.segments {
		if s.type != elf.PT_LOAD || s.memsz == 0 { continue }
		flags := segment_page_flags(s.flags)
		for off := u64(0); off < s.memsz; off += PAGE_SIZE {
			page := page_alloc() // zeroed: what isn't copied below stays 0 (.bss)
			if page == 0 || !map_page(table, uintptr(s.vaddr + off), page, flags) {
				if page != 0 { page_free(page) }
				free_address_space(table)
				return nil, {}, "out of pages"
			}
			// The part of the file's bytes that falls in this page (maybe none).
			if off < s.filesz {
				n := min(PAGE_SIZE, s.filesz - off)
				src := image[s.offset + off:][:n]
				copy(([^]u8)(rawptr(page))[:PAGE_SIZE], src)
			}
			// The kernel writes through its own mapping of the page, so the
			// program's read-only permission doesn't stop it.
			if s.flags & elf.PF_X != 0 { arch.sync_code(page, PAGE_SIZE) } // the CPU will FETCH from it
		}
	}

	// The stack: read/write, never executable. Not in the ELF: the kernel decides.
	for i in 1 ..= USER_STACK_PAGES {
		page := page_alloc()
		va := USER_STACK_TOP - uintptr(i * PAGE_SIZE)
		if page == 0 || !map_page(table, va, page, arch.AP_EL0 | arch.PXN | arch.UXN) {
			if page != 0 { page_free(page) }
			free_address_space(table)
			return nil, {}, "out of pages"
		}
	}
	return table, info, ""
}

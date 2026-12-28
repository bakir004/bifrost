package kernel

import "kernel:arch"

// =============================================================================
// The ELF loader: build a program's address space from its ELF file.
//
// An ELF file describes its own memory. Its PROGRAM HEADERS list segments,
// and each LOAD segment says: put `filesz` bytes from `offset` in the file at
// virtual address `vaddr`, then zeroes up to `memsz` (that's .bss), with these
// permissions (read / write / execute). The header also says where to start
// running (`entry`). The section headers (.text, .data, ...) are the linker's
// view: the loader never looks at them.
//
// The file comes from a program, so it's UNTRUSTED: every number is checked
// before it's used, so a bad file can't make the kernel read past its end or
// map pages over the stack or the kernel.
// =============================================================================

Elf_Header :: struct #packed {
	ident:     [16]u8, // "\x7fELF", then 64-bit?, byte order, ...
	type:      u16,    // ET_EXEC: a program linked at a fixed address
	machine:   u16,    // EM_AARCH64
	version:   u32,
	entry:     u64,    // where execution starts
	phoff:     u64,    // where the program headers are in the file
	shoff:     u64,    // section headers (unused here)
	flags:     u32,
	ehsize:    u16,
	phentsize: u16,    // size of one program header
	phnum:     u16,    // how many there are
	shentsize, shnum, shstrndx: u16,
}

Elf_Segment :: struct #packed { // one program header
	type:   u32, // PT_LOAD: bytes to put in memory. Others (PT_TLS, ...) are skipped
	flags:  u32, // PF_R | PF_W | PF_X
	offset: u64, // its bytes in the file
	vaddr:  u64, // where it goes in memory
	paddr:  u64,
	filesz: u64, // bytes in the file
	memsz:  u64, // bytes in memory (>= filesz: the rest is zeroes)
	align:  u64,
}

ET_EXEC    :: 2
EM_AARCH64 :: 183
PT_LOAD    :: 1
PF_X :: 1
PF_W :: 2
PF_R :: 4

// What the checked file says, for the loader and the `elf` command.
Elf_Info :: struct {
	entry:    uintptr,
	segments: []Elf_Segment, // all program headers (LOAD and others), inside the image
	brk:      uintptr,       // where the heap starts: after the last segment, page-aligned
}

// Check every field the loader will rely on. Returns a reason on failure.
elf_check :: proc "contextless" (image: []u8) -> (info: Elf_Info, err: string) {
	size := u64(len(image))
	if size < size_of(Elf_Header) { return {}, "too small to be an ELF file" }
	h := (^Elf_Header)(raw_data(image))
	if h.ident[0] != 0x7f || h.ident[1] != 'E' || h.ident[2] != 'L' || h.ident[3] != 'F' {
		return {}, "not an ELF file"
	}
	if h.ident[4] != 2 || h.ident[5] != 1 { return {}, "not a 64-bit little-endian ELF" }
	if h.machine != EM_AARCH64 { return {}, "not an ARM64 program" }
	if h.type != ET_EXEC { return {}, "not an executable (ET_EXEC)" }
	if h.phentsize != size_of(Elf_Segment) || h.phnum == 0 || h.phnum > 16 {
		return {}, "bad program header table"
	}
	table_size := u64(h.phnum) * size_of(Elf_Segment)
	if h.phoff > size || table_size > size - h.phoff { return {}, "program headers run past the end of the file" }
	segs := ([^]Elf_Segment)(rawptr(uintptr(raw_data(image)) + uintptr(h.phoff)))[:h.phnum]

	prev_end := u64(USER_BASE)
	entry_ok := false
	for s in segs {
		if s.type != PT_LOAD || s.memsz == 0 { continue }
		// Written so nothing can overflow: compare against what's left, never add first.
		if s.vaddr % PAGE_SIZE != 0 { return {}, "a segment doesn't start on a page boundary" }
		if s.filesz > s.memsz { return {}, "a segment's file size is bigger than its memory size" }
		if s.offset > size || s.filesz > size - s.offset { return {}, "a segment's bytes run past the end of the file" }
		if s.vaddr < prev_end { return {}, "segments overlap or are out of order" }
		if s.vaddr > USER_HEAP_LIMIT || s.memsz > u64(USER_HEAP_LIMIT) - s.vaddr {
			return {}, "a segment lies outside the program's memory (or over its stack)"
		}
		if s.flags & PF_W != 0 && s.flags & PF_X != 0 { return {}, "a segment is both writable and executable" }
		if s.flags & PF_X != 0 && h.entry >= s.vaddr && h.entry < s.vaddr + s.memsz { entry_ok = true }
		prev_end = s.vaddr + s.memsz
	}
	if prev_end == USER_BASE { return {}, "no segments to load" }
	if !entry_ok { return {}, "the entry point isn't in an executable segment" }
	brk := (uintptr(prev_end) + PAGE_SIZE - 1) &~ (PAGE_SIZE - 1)
	return {entry = uintptr(h.entry), segments = segs, brk = brk}, ""
}

// The page permissions for a segment's flags. The kernel may never run user
// code (PXN); only code segments are executable for the program.
segment_page_flags :: proc "contextless" (flags: u32) -> u64 {
	if flags & PF_X != 0 { return arch.AP_EL0_RO | arch.PXN }             // code: read + execute
	if flags & PF_W != 0 { return arch.AP_EL0 | arch.PXN | arch.UXN }     // data: read + write
	return arch.AP_EL0_RO | arch.PXN | arch.UXN                           // constants: read only
}

// Build the address space for a program: each LOAD segment copied into fresh
// pages with its own permissions, and a stack. On failure nothing leaks:
// whatever was already taken is given back.
load_program :: proc(image: []u8) -> (table: ^arch.Page_Table, info: Elf_Info, err: string) {
	info, err = elf_check(image)
	if err != "" { return nil, {}, err }

	table = new_address_space()
	if table == nil { return nil, {}, "out of pages" }

	for s in info.segments {
		if s.type != PT_LOAD || s.memsz == 0 { continue }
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
			if s.flags & PF_X != 0 { arch.sync_code(page, PAGE_SIZE) } // the CPU will FETCH from it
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

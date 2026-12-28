package elf

// =============================================================================
// Reading and checking an ELF executable. Pure: it only reads bytes, never
// touches memory mappings or kernel state, so it runs (and is tested) on the
// host too (tests/). The kernel's loader (kernel/user_elf.odin) uses it, then
// maps the segments itself.
//
// An ELF file describes its own memory. Its PROGRAM HEADERS list segments,
// and each LOAD segment says: put `filesz` bytes from `offset` in the file at
// virtual address `vaddr`, then zeroes up to `memsz` (that's .bss), with these
// permissions (read / write / execute). The header also says where to start
// running (`entry`). The section headers (.text, .data, ...) are the linker's
// view: a loader never looks at them.
//
// The file comes from a program, so it's UNTRUSTED: every number is checked
// before it's used, so a bad file can't make the loader read past its end or
// put segments outside the range it's allowed.
// =============================================================================

Header :: struct #packed {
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

Segment :: struct #packed { // one program header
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
Info :: struct {
	entry:    uintptr,
	segments: []Segment, // all program headers (LOAD and others), inside the image
	brk:      uintptr,       // where the heap starts: after the last segment, page-aligned
}

// Check every field the loader will rely on. Returns a reason on failure.
// `lo` and `hi` are the virtual range segments must fit in, and `page` the page
// size: segments must start on a page boundary because permissions are per page.
check :: proc "contextless" (image: []u8, lo, hi, page: u64) -> (info: Info, err: string) {
	size := u64(len(image))
	if size < size_of(Header) { return {}, "too small to be an ELF file" }
	h := (^Header)(raw_data(image))
	if h.ident[0] != 0x7f || h.ident[1] != 'E' || h.ident[2] != 'L' || h.ident[3] != 'F' {
		return {}, "not an ELF file"
	}
	if h.ident[4] != 2 || h.ident[5] != 1 { return {}, "not a 64-bit little-endian ELF" }
	if h.machine != EM_AARCH64 { return {}, "not an ARM64 program" }
	if h.type != ET_EXEC { return {}, "not an executable (ET_EXEC)" }
	if h.phentsize != size_of(Segment) || h.phnum == 0 || h.phnum > 16 {
		return {}, "bad program header table"
	}
	table_size := u64(h.phnum) * size_of(Segment)
	if h.phoff > size || table_size > size - h.phoff { return {}, "program headers run past the end of the file" }
	segs := ([^]Segment)(rawptr(uintptr(raw_data(image)) + uintptr(h.phoff)))[:h.phnum]

	prev_end := lo
	entry_ok := false
	for s in segs {
		if s.type != PT_LOAD || s.memsz == 0 { continue }
		// Written so nothing can overflow: compare against what's left, never add first.
		if s.vaddr % page != 0 { return {}, "a segment doesn't start on a page boundary" }
		if s.filesz > s.memsz { return {}, "a segment's file size is bigger than its memory size" }
		if s.offset > size || s.filesz > size - s.offset { return {}, "a segment's bytes run past the end of the file" }
		if s.vaddr < prev_end { return {}, "segments overlap or are out of order" }
		if s.vaddr > hi || s.memsz > hi - s.vaddr {
			return {}, "a segment lies outside the program's memory (or over its stack)"
		}
		if s.flags & PF_W != 0 && s.flags & PF_X != 0 { return {}, "a segment is both writable and executable" }
		if s.flags & PF_X != 0 && h.entry >= s.vaddr && h.entry < s.vaddr + s.memsz { entry_ok = true }
		prev_end = s.vaddr + s.memsz
	}
	if prev_end == lo { return {}, "no segments to load" }
	if !entry_ok { return {}, "the entry point isn't in an executable segment" }
	brk := uintptr((prev_end + page - 1) &~ (page - 1))
	return {entry = uintptr(h.entry), segments = segs, brk = brk}, ""
}

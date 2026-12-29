package kernel

// =============================================================================
// User programs: built separately (programs/, see the Makefile), all linked at
// USER_BASE, and included in the kernel image as plain data (boot/programs.S).
// Each one is an ELF file: `run NAME` loads its segments into fresh pages
// (user_elf.odin: load_program) and starts it in its own address space.
// =============================================================================

foreign {
	@(link_name = "prog_hello_start")   hello_start:   u8
	@(link_name = "prog_hello_end")     hello_end:     u8
	@(link_name = "prog_crashme_start") crashme_start: u8
	@(link_name = "prog_crashme_end")   crashme_end:   u8
	@(link_name = "prog_sneaky_start")  sneaky_start:  u8
	@(link_name = "prog_sneaky_end")    sneaky_end:    u8
	@(link_name = "prog_spin_start")    spin_start:    u8
	@(link_name = "prog_spin_end")      spin_end:      u8
	@(link_name = "prog_counter_start") counter_start: u8
	@(link_name = "prog_counter_end")   counter_end:   u8
	@(link_name = "prog_peek_start")    peek_start:    u8
	@(link_name = "prog_peek_end")      peek_end:      u8
	@(link_name = "prog_heap_start")    heap_start_sym: u8
	@(link_name = "prog_heap_end")      heap_end_sym:   u8
	@(link_name = "prog_oob_start")     oob_start:     u8
	@(link_name = "prog_oob_end")       oob_end:       u8
	@(link_name = "prog_ask_start")     ask_start:     u8
	@(link_name = "prog_ask_end")       ask_end:       u8
	@(link_name = "prog_selfmod_start") selfmod_start: u8
	@(link_name = "prog_selfmod_end")   selfmod_end:   u8
	@(link_name = "prog_child_start")   child_start:   u8
	@(link_name = "prog_child_end")     child_end:     u8
	@(link_name = "prog_family_start")  family_start:  u8
	@(link_name = "prog_family_end")    family_end:    u8
	@(link_name = "prog_format_start")  format_start:  u8
	@(link_name = "prog_format_end")    format_end:    u8
	@(link_name = "prog_fstest_start")  fstest_start:  u8
	@(link_name = "prog_fstest_end")    fstest_end:    u8
	@(link_name = "prog_sh_start")      sh_start:      u8
	@(link_name = "prog_sh_end")        sh_end:        u8
}

PROGRAM_NAMES := [?]string{"hello", "crashme", "sneaky", "spin", "counter", "peek", "heap", "oob", "ask", "selfmod", "child", "family", "format", "fstest", "sh"}

// The bytes of program `name` (empty if there's no such program).
program_image :: proc "contextless" (name: string) -> []u8 {
	bytes :: proc "contextless" (start, end: ^u8) -> []u8 {
		return ([^]u8)(start)[:uintptr(end) - uintptr(start)]
	}
	switch name {
	case "hello":   return bytes(&hello_start,   &hello_end)
	case "crashme": return bytes(&crashme_start, &crashme_end)
	case "sneaky":  return bytes(&sneaky_start,  &sneaky_end)
	case "spin":    return bytes(&spin_start,    &spin_end)
	case "counter": return bytes(&counter_start, &counter_end)
	case "peek":    return bytes(&peek_start,    &peek_end)
	case "heap":    return bytes(&heap_start_sym, &heap_end_sym)
	case "oob":     return bytes(&oob_start,     &oob_end)
	case "ask":     return bytes(&ask_start,     &ask_end)
	case "selfmod": return bytes(&selfmod_start, &selfmod_end)
	case "child":   return bytes(&child_start,   &child_end)
	case "family":  return bytes(&family_start,  &family_end)
	case "format":  return bytes(&format_start,  &format_end)
	case "fstest":  return bytes(&fstest_start,  &fstest_end)
	case "sh":      return bytes(&sh_start,      &sh_end)
	}
	return nil
}

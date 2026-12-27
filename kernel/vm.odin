package kernel

import "kernel:arch"

// =============================================================================
// Virtual memory: one page table (address space) per user program.
//
// Every program is linked at the same virtual address, USER_BASE. Each one has
// its own top-level table, in which USER_BASE leads to ITS pages. The other
// programs' pages simply have no entry there: they don't exist for it.
//
//   a program's table:
//     entry 0  devices     \  copied from the kernel's table: EL1 only.
//     entry 1  all RAM     /  (system calls and interrupts run with the
//                              program's table active, so the kernel must
//                              be in it, just out of the program's reach)
//     entry 4  USER_BASE   -> level 2 -> level 3 -> the program's 4 KB pages
//
//   its own virtual memory:
//     USER_BASE                  code, constants, globals (copied from the image)
//     ... unmapped gap ...       touching it faults (also catches stack overflow)
//     USER_STACK_TOP - 16 KB     the stack, growing down
//     USER_STACK_TOP
// =============================================================================

USER_BASE        :: #config(USER_BASE, 0x1_0000_0000) // from the Makefile: programs are linked there
USER_STACK_TOP   :: USER_BASE + 1 * arch.MB
USER_STACK_PAGES :: 4
USER_STACK_BOTTOM :: USER_STACK_TOP - USER_STACK_PAGES * PAGE_SIZE
// The heap grows up from the end of the program's image; it must stop one
// page short of the stack, so the two never touch (that page stays unmapped:
// a stack overflow hits it and faults instead of overwriting heap data).
USER_HEAP_LIMIT  :: USER_STACK_BOTTOM - PAGE_SIZE

// Where a program's heap starts: the first page after its image.
heap_start :: proc "contextless" (image: []u8) -> uintptr {
	return USER_BASE + (uintptr(len(image)) + PAGE_SIZE - 1) &~ (PAGE_SIZE - 1)
}

// Grow the current program's heap so it reaches `new_end`: map fresh pages
// from `t.brk_mapped` (the end of what's mapped already) up to there.
// Pages come zeroed from page_alloc. If the pool runs out halfway, the pages
// mapped so far stay mapped and counted, so the next attempt reuses them.
heap_grow :: proc "contextless" (t: ^Task, new_end: uintptr) -> bool {
	for t.brk_mapped < new_end {
		page := page_alloc()
		if page == 0 { return false }
		if !map_page(t.table, t.brk_mapped, page, arch.AP_EL0 | arch.PXN | arch.UXN) {
			page_free(page)
			return false
		}
		t.brk_mapped += PAGE_SIZE
	}
	arch.sync_table() // the table is in use right now: make the new entries visible to the MMU
	return true
}

// The table that is active right now (set_table is only needed on a change).
active_table: ^arch.Page_Table

// A new, empty address space: the kernel part copied, the user part empty.
new_address_space :: proc() -> ^arch.Page_Table {
	t := (^arch.Page_Table)(page_alloc())
	if t == nil { return nil }
	t.entries[0] = arch.level1.entries[0] // devices
	t.entries[1] = arch.level1.entries[1] // RAM: the very same level-2 table as the kernel's
	return t
}

// Map the 4 KB virtual page `va` to the physical page `pa`, creating the
// tables in between as needed. The three shifts pick the entry at each level:
// 9 bits each. The low 12 bits (the offset inside the page) the MMU keeps as is.
map_page :: proc "contextless" (top: ^arch.Page_Table, va, pa: uintptr, flags: u64) -> bool {
	l2 := next_table(top, (va >> 30) & 511) or_return // which 1 GB
	l3 := next_table(l2,  (va >> 21) & 511) or_return // which 2 MB in it
	l3.entries[(va >> 12) & 511] = u64(pa) | arch.PAGE | arch.AF | arch.SH_INNER | arch.ATTR_NORMAL | flags
	return true
}

// The table that entry `i` of `t` points to; made (empty) if it isn't there yet.
next_table :: proc "contextless" (t: ^arch.Page_Table, i: uintptr) -> (^arch.Page_Table, bool) {
	if t.entries[i] & arch.VALID == 0 {
		p := page_alloc()
		if p == 0 { return nil, false }
		t.entries[i] = u64(p) | arch.TABLE
	}
	return (^arch.Page_Table)(uintptr(t.entries[i] & arch.ADDR_MASK)), true
}

// Build the address space for a program: copy its bytes into fresh pages at
// USER_BASE, and give it a stack. Returns nil if memory ran out (nothing leaks:
// whatever was already taken is given back).
load_program :: proc(image: []u8) -> ^arch.Page_Table {
	if heap_start(image) > USER_HEAP_LIMIT { return nil } // must leave a gap below the stack

	table := new_address_space()
	if table == nil { return nil }

	// Code and data. Still one blob (a .bin doesn't say where code ends), so
	// these pages are EL0 read/write/execute; the kernel may not run them (PXN).
	for off := 0; off < len(image); off += PAGE_SIZE {
		page := page_alloc()
		if page == 0 || !map_page(table, USER_BASE + uintptr(off), page, arch.AP_EL0 | arch.PXN) {
			if page != 0 { page_free(page) }
			free_address_space(table)
			return nil
		}
		n := copy(([^]u8)(rawptr(page))[:PAGE_SIZE], image[off:])
		arch.sync_code(page, n) // the CPU will FETCH instructions from these bytes
	}

	// The stack: read/write, never executable.
	for i in 1 ..= USER_STACK_PAGES {
		page := page_alloc()
		va := USER_STACK_TOP - uintptr(i * PAGE_SIZE)
		if page == 0 || !map_page(table, va, page, arch.AP_EL0 | arch.PXN | arch.UXN) {
			if page != 0 { page_free(page) }
			free_address_space(table)
			return nil
		}
	}
	return table
}

// Give back every page of an address space: the program's pages, the tables
// under the user part, and the top table itself. Entries 0 and 1 are the
// kernel's (shared), so they're left alone. Never call it on the active table.
free_address_space :: proc "contextless" (top: ^arch.Page_Table) {
	for i in 2 ..< 512 {
		if top.entries[i] & arch.VALID == 0 { continue }
		l2 := (^arch.Page_Table)(uintptr(top.entries[i] & arch.ADDR_MASK))
		for j in 0 ..< 512 {
			if l2.entries[j] & arch.VALID == 0 { continue }
			l3 := (^arch.Page_Table)(uintptr(l2.entries[j] & arch.ADDR_MASK))
			for k in 0 ..< 512 {
				if l3.entries[k] & arch.VALID != 0 { page_free(uintptr(l3.entries[k] & arch.ADDR_MASK)) }
			}
			page_free(uintptr(l3))
		}
		page_free(uintptr(l2))
	}
	page_free(uintptr(top))
}

// Called by the scheduler on every switch: use the next task's table.
// Kernel tasks have none and use the kernel's own.
switch_table :: proc "contextless" (t: ^arch.Page_Table) {
	want := t if t != nil else &arch.level1
	if want != active_table {
		arch.set_table(want)
		active_table = want
	}
}

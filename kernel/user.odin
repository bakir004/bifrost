package kernel

import "kernel:arch"

// =============================================================================
// User programs' address spaces.
//
// Every program gets its own level-1 table. Entries 0, 1 and 2 are copies of
// the kernel's (devices, RAM, kernel stacks): syscalls and interrupts run with
// the PROGRAM's table active, so the kernel has to be reachable from it. Those
// entries are kernel-only (AP_EL1), so the program itself can't touch them.
//
//   level-1 entry 0   0 - 1 GB   devices         \
//   level-1 entry 1   1 - 2 GB   RAM              > copied from the kernel's
//   level-1 entry 2   2 - 3 GB   kernel stacks   /
//   level-1 entry 3   3 - 4 GB   (nothing)
//   level-1 entry 4   4 - 5 GB   USER_BASE: the program's own pages (10.2)
//
// Copying an entry copies a POINTER to the next level: every table shares the
// kernel's level-2 tables, so a kernel stack mapped later shows up in all of them.
// =============================================================================

USER_BASE :: #config(USER_BASE, 0x1_0000_0000) // 4 GB: where every program is linked and starts (set in the Makefile)

// A new, empty address space: the kernel's three entries and nothing else.
// Returns nil if the page pool is empty.
address_space_new :: proc() -> ^arch.Page_Table {
	table := (^arch.Page_Table)(rawptr(page_alloc())) // a zeroed page: 512 empty entries
	if table == nil { return nil }
	for i in 0 ..< 3 {
		table.entries[i] = arch.level1.entries[i]
	}
	return table
}

USER_STACK_TOP :: USER_BASE + arch.GB // the stack grows down from the top of the program's GB
USER_STACK_PAGES  :: 4                 // 16 KB of stack for an ELF program
USER_STACK_BOTTOM :: USER_STACK_TOP - USER_STACK_PAGES * PAGE_SIZE
USER_LOAD_LIMIT   :: USER_STACK_BOTTOM - PAGE_SIZE // segments and the heap end below this: one unmapped page above them
USER_HEAP_DEFAULT :: 4 * arch.MB  // how far a program's heap may grow, unless it's started with another limit
// A program's window pixels, mapped by window_create. Room is reserved for the
// biggest window (the whole screen, 20 MB); only what the window needs is mapped.
// Segments and the heap end below it.
USER_WINDOW_BASE :: USER_BASE + 512 * arch.MB

// Shared memory for IPC (shm_create): regions are mapped one after another
// from USER_IPC_BASE, never past USER_IPC_END.
USER_IPC_BASE :: USER_BASE + 768 * arch.MB
USER_IPC_END  :: USER_IPC_BASE + 128 * arch.MB

// Entry flags for a program's pages. Every one is AP_EL0*: the program may use it.
USER_CODE :: arch.AF | arch.SH_INNER | arch.ATTR_NORMAL | arch.AP_EL0_RO | arch.PXN             // read + run
USER_DATA :: arch.AF | arch.SH_INNER | arch.ATTR_NORMAL | arch.AP_EL0 | arch.PXN | arch.UXN     // read + write
USER_RO   :: arch.AF | arch.SH_INNER | arch.ATTR_NORMAL | arch.AP_EL0_RO | arch.PXN | arch.UXN  // read only

// Give `table` a fresh, zeroed page at virtual address `va` with `flags`.
// Makes the level-2 and level-3 tables on the way down if they're missing.
// Returns the page's PHYSICAL address (the kernel writes into it there: RAM is
// mapped virtual = physical), or 0 if the pool ran out or `va` is taken.
map_page :: proc(table: ^arch.Page_Table, va: uintptr, flags: u64) -> uintptr {
	l2 := next_table(&table.entries[(va >> 30) & 511]) // which GB
	if l2 == nil { return 0 }
	l3 := next_table(&l2.entries[(va >> 21) & 511])    // which 2 MB
	if l3 == nil { return 0 }
	e := &l3.entries[(va >> 12) & 511]                 // which 4 KB
	if e^ & arch.VALID != 0 { return 0 }               // already mapped
	page := page_alloc()
	if page == 0 { return 0 }
	e^ = u64(page) | arch.PAGE | flags
	return page
}

// Map an EXISTING physical page at `va` (a shared page another task maps too).
// False if a table couldn't be made or `va` is taken.
map_existing_page :: proc(table: ^arch.Page_Table, va, page: uintptr, flags: u64) -> bool {
	l2 := next_table(&table.entries[(va >> 30) & 511])
	if l2 == nil { return false }
	l3 := next_table(&l2.entries[(va >> 21) & 511])
	if l3 == nil { return false }
	e := &l3.entries[(va >> 12) & 511]
	if e^ & arch.VALID != 0 { return false }
	e^ = u64(page) | arch.PAGE | flags
	return true
}

// The table an entry points to; if the entry is empty, a new zeroed one.
next_table :: proc(e: ^u64) -> ^arch.Page_Table {
	if e^ & arch.VALID == 0 {
		t := page_alloc()
		if t == 0 { return nil }
		e^ = u64(t) | arch.TABLE
	}
	return (^arch.Page_Table)(uintptr(e^ & arch.ADDR_MASK))
}



// A whole program from hand-written instructions: a fresh address space, the
// words in a code page at USER_BASE, a stack page under USER_STACK_TOP, and a
// Ready task to run it. (Until programs are built as ELF files, step 10.7.)
user_program :: proc(name: string, words: []u32) -> int {
	table := address_space_new()
	code  := map_page(table, USER_BASE, USER_CODE)
	map_page(table, USER_STACK_TOP - PAGE_SIZE, USER_DATA)
	copy(([^]u32)(code)[:len(words)], words)
	arch.sync_code(code, uint(len(words) * 4))
	return task_create_user(name, table, USER_BASE, USER_STACK_TOP)
}

// Give an address space back to the pool: every page and table the program
// had, and the level-1 table itself. Entries 0..2 are the kernel's (shared,
// copied pointers): never freed. Must not be the active table.
address_space_free :: proc "contextless" (table: ^arch.Page_Table) {
	for i in 3 ..< 512 {
		l2 := table_at(table.entries[i]) or_continue
		for j in 0 ..< 512 {
			l3 := table_at(l2.entries[j]) or_continue
			for e in l3.entries {
				if e & arch.VALID != 0 { page_free(uintptr(e & arch.ADDR_MASK)) }
			}
			page_free(uintptr(l3))
		}
		page_free(uintptr(l2))
	}
	page_free(uintptr(table))
}

// The table an entry points to, if it points to one.
table_at :: proc "contextless" (e: u64) -> (^arch.Page_Table, bool) {
	if e & arch.VALID == 0 { return nil, false }
	return (^arch.Page_Table)(uintptr(e & arch.ADDR_MASK)), true
}

// Take the page at `va` out of `table`: clear its entry, drop it from the TLB,
// and return the page's physical address (0 if nothing was mapped there). The
// level-3 table stays, even if it's empty now: it's freed when the program ends.
unmap_page :: proc "contextless" (table: ^arch.Page_Table, va: uintptr) -> uintptr {
	l2, ok2 := table_at(table.entries[(va >> 30) & 511])
	if !ok2 { return 0 }
	l3, ok3 := table_at(l2.entries[(va >> 21) & 511])
	if !ok3 { return 0 }
	e := &l3.entries[(va >> 12) & 511]
	if e^ & arch.VALID == 0 { return 0 }
	page := uintptr(e^ & arch.ADDR_MASK)
	e^ = 0
	arch.tlb_flush_page(va) // valid -> invalid: the TLB must forget it
	return page
}

// The physical address behind virtual `va` in `table` (0 if nothing is mapped).
translate :: proc "contextless" (table: ^arch.Page_Table, va: uintptr) -> uintptr {
	l2, ok2 := table_at(table.entries[(va >> 30) & 511])
	if !ok2 { return 0 }
	l3, ok3 := table_at(l2.entries[(va >> 21) & 511])
	if !ok3 { return 0 }
	e := l3.entries[(va >> 12) & 511]
	if e & arch.VALID == 0 { return 0 }
	return uintptr(e & arch.ADDR_MASK) | (va & (PAGE_SIZE - 1))
}

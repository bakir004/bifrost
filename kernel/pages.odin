package kernel

import "base:intrinsics"
import "kernel:arch"

// =============================================================================
// The page allocator: hands out and takes back 4 KB physical pages.
//
// It manages the page pool: RAM from POOL_BASE (Makefile) to the end, 84 MB.
// linker.ld turns POOL_BASE/POOL_SIZE into __pool_start/__pool_end, and
// refuses to link if the kernel ever grows into it. Later, kernel stacks,
// page tables and programs' memory all come from here.
//
// Free pages form a linked list, and the link is stored INSIDE each free
// page, so the list costs no memory of its own. Taking or returning a page is
// a couple of pointer moves.
// =============================================================================

PAGE_SIZE :: 4096

foreign {
	@(link_name = "__pool_start") pool_start_sym: u8
	@(link_name = "__pool_end")   pool_end_sym:   u8
}
pool_start :: proc "contextless" () -> uintptr { return uintptr(&pool_start_sym) }
pool_end   :: proc "contextless" () -> uintptr { return uintptr(&pool_end_sym) }

Free_Page :: struct { next: ^Free_Page } // lives in the first bytes of a free page

free_pages: ^Free_Page
free_count: int // pages in the list right now
page_total: int // pages in the pool

pages_init :: proc "contextless" () {
	for p := pool_start(); p + PAGE_SIZE <= pool_end(); p += PAGE_SIZE {
		page_free(p)
		page_total += 1
	}
}

// One zeroed page, or 0 if the pool is empty. Zeroed, because the page may
// have belonged to another program: its old data must never leak.
page_alloc :: proc "contextless" () -> uintptr {
	state := arch.irq_save() // the list is shared: no task switch halfway through
	defer arch.irq_restore(state)
	p := free_pages
	if p == nil { return 0 }
	free_pages = p.next
	free_count -= 1
	intrinsics.mem_zero(p, PAGE_SIZE)
	return uintptr(p)
}

page_free :: proc "contextless" (addr: uintptr) {
	state := arch.irq_save()
	defer arch.irq_restore(state)
	p := (^Free_Page)(addr)
	p.next = free_pages
	free_pages = p
	free_count += 1
}

package arch

import "kernel:board"

// Page tables: 512 entries of 8 bytes = one 4 KB page, and each must start on
// a 4 KB boundary.
Page_Table :: struct #align(4096) { entries: [512]u64 }
level1: Page_Table // the KERNEL's top table: 512 x 1 GB (kernel tasks use it)
level2: Page_Table // the RAM gigabyte, as 2 MB blocks (shared by every table)

// ---- The kernel stack area: level1 entry 2, 0x8000_0000 .. 0xC000_0000 ------
//
// Every kernel stack lives here, at an address with no RAM behind it, in its
// own 32 KB slot: slot n = task n. Every stack is the same 16 KB (4 pages), at
// the TOP of its slot; the 16 KB below it is mapped to nothing:
//
//   0x8000_0000  slot 0: [16 KB hole][16 KB stack]   the boot stack (kmain)
//   0x8000_8000  slot 1: [16 KB hole][16 KB stack]
//   0x8001_0000  slot 2: ...                          up to 32768 slots
//
// A stack that grows past its bottom walks into the hole and faults. The hole
// is only missing table entries: it costs no RAM. It works as long as no
// kernel frame is bigger than the hole (16 KB), so none can jump over it.
// Measured on the original Bifrost: the deepest stack used 5.8 KB of 16 KB.
//
// The RAM behind slot 0 is 16 KB after .bss (__boot_stack_ram, linker.ld),
// because it's needed before anything can hand out pages.
KSTACK_AREA    :: 2 * GB
KSTACK_SLOT    :: 32 * 1024
KSTACK_SIZE    :: 16 * 1024          // every stack, the boot stack included
KSTACK_SLOTS   :: GB / KSTACK_SLOT   // 32768: the most tasks there can be
BOOT_STACK_TOP :: KSTACK_AREA + KSTACK_SLOT // 0x8000_8000: mmu_init returns it, _start puts it in sp

kstack_l2: Page_Table // the area's 1 GB, as 512 x 2 MB (16 slots each)
kstack_l3: Page_Table // its first 2 MB (slots 0..63)

foreign {
	@(link_name = "__boot_stack_ram") boot_stack_ram_sym: u8
}

// The addresses of slot n's stack: [lo, hi). Its hole is [slot start, lo).
slot_stack :: proc "contextless" (n: int) -> (lo, hi: uintptr) {
	hi = KSTACK_AREA + uintptr(n + 1) * KSTACK_SLOT
	return hi - KSTACK_SIZE, hi
}

// Map slot n's stack: 4 pages from `alloc` (a zeroed 4 KB page, or 0 if
// there's none) at the top of the slot; the 4 entries below stay 0 (the hole).
// The level-3 table for the slot's 2 MB comes from `alloc` too, the first
// time a stack is mapped there (slots 0..63 use kstack_l3, made at boot).
// Pages already mapped (an earlier task in the same slot) are kept.
// Returns the stack's addresses; false if `alloc` ran out.
// `alloc` is passed in so that arch doesn't depend on the kernel's page pool.
kernel_stack :: proc "contextless" (n: int, alloc: proc "contextless" () -> uintptr) -> (stack: []u8, ok: bool) {
	if n <= 0 || n >= KSTACK_SLOTS { return nil, false } // slot 0 is the boot stack's: mapped by mmu_init
	lo, hi := slot_stack(n)
	l2e := &kstack_l2.entries[(lo >> 21) & 511]
	if l2e^ & VALID == 0 {
		table := alloc()
		if table == 0 { return nil, false }
		l2e^ = u64(table) | TABLE // zeroed: no entries yet
	}
	l3 := (^Page_Table)(uintptr(l2e^ & ADDR_MASK))
	for va := lo; va < hi; va += 4096 {
		e := &l3.entries[(va >> 12) & 511]
		if e^ & VALID != 0 { continue } // mapped for an earlier task in this slot
		page := alloc()
		if page == 0 { return nil, false } // the pages mapped so far stay: the next try reuses them
		e^ = u64(page) | PAGE | STACK_FLAGS
	}
	sync_table() // invalid -> valid only: no TLB flush needed
	return ([^]u8)(rawptr(lo))[:hi - lo], true
}

// Bits of an entry.
//
//   63    54 53       47          21..30    10   9..8  7..6  4..2       1..0
//   ┌──┬────┬───┬───────────────────┬──...──┬────┬─────┬────┬────────┬──────┐
//   │  │UXN │PXN│ physical address  │       │ AF │ SH  │ AP │AttrIndx│ type │
//   └──┴────┴───┴───────────────────┴──...──┴────┴─────┴────┴────────┴──────┘
BLOCK       :: 0b01      // type: maps a whole block (1 GB at level 1, 2 MB at level 2)
TABLE       :: 0b11      // type (levels 1, 2): points to a next-level table instead
PAGE        :: 0b11      // type (level 3): maps one 4 KB page
VALID       :: 0b01      // bit 0: set in every entry that means something
ATTR_DEVICE :: 0 << 2    // memory type 0 in MAIR_EL1: device
ATTR_NORMAL :: 1 << 2    // memory type 1 in MAIR_EL1: normal, cached
AP_EL1      :: 0b00 << 6 // access: kernel read/write, user programs nothing
AP_EL0      :: 0b01 << 6 // access: kernel AND user programs read/write
AP_EL0_RO   :: 0b11 << 6 // access: kernel AND user programs read only
SH_INNER    :: 3 << 8    // shareable between CPU cores
AF          :: 1 << 10   // "accessed" flag: must be set, or the first access faults
PXN         :: 1 << 53   // the kernel may not run code from here
UXN         :: 1 << 54   // user programs may not run code from here

ADDR_MASK   :: 0x0000_ffff_ffff_f000 // the physical-address bits of an entry

GB :: 1 << 30
MB :: 1 << 20

foreign {
	mmu_enable :: proc "c" (table: rawptr) --- // boot/cpu.S
	sync_table :: proc "c" () ---              // new valid entries: make the MMU see them
	set_table  :: proc "c" (table: rawptr) --- // switch TTBR0 to `table` and flush the TLB
	tlb_flush_page :: proc "c" (va: uintptr) --- // va's entry was removed: drop it from the TLB
	sync_code  :: proc "c" (start: uintptr, len: uint) --- // written code: make instruction fetch see it
}

// The kernel's map:
//   0-1 GB  devices    -> device memory, kernel only, no code
//   1-2 GB  RAM        -> 2 MB blocks, virtual = physical, kernel only
//   2-3 GB  stack area -> the kernel stacks (above), kernel only, no code
// Everything else stays unmapped (past the end of RAM too). Each program's
// table (kernel/mem_vm.odin) copies entries 0, 1 and 2, so the kernel and
// its stacks are reachable from inside every program, and adds the
// program's own pages at USER_BASE.
//
// Called by _start (boot/entry.S) with the MMU OFF, on the small crash stack:
// the boot stack's address (0x8000_xxxx) only means something once the MMU
// is on. So this runs first, and kmain then starts on the boot stack.
RAM_FLAGS   :: AF | SH_INNER | ATTR_NORMAL | AP_EL1 | UXN
STACK_FLAGS :: RAM_FLAGS | PXN // no code runs from a stack

// Returns the boot stack's top: _start (boot/entry.S) moves sp there.
@(export, link_name = "mmu_init")
mmu_init :: proc "c" () -> uintptr {
	#assert(board.RAM_START == 1 * GB && board.RAM_END <= 2 * GB) // the map below assumes this

	level1.entries[0] = 0 | BLOCK | AF | ATTR_DEVICE | AP_EL1 | PXN | UXN
	level1.entries[1] = u64(uintptr(&level2)) | TABLE
	level1.entries[2] = u64(uintptr(&kstack_l2)) | TABLE

	for addr := uintptr(board.RAM_START); addr < board.RAM_END; addr += 2 * MB {
		level2.entries[(addr >> 21) & 511] = u64(addr) | BLOCK | RAM_FLAGS
	}

	// Slot 0: the boot stack, its 4 pages = the 16 KB at __boot_stack_ram.
	kstack_l2.entries[0] = u64(uintptr(&kstack_l3)) | TABLE
	lo, hi := slot_stack(0)
	ram := uintptr(&boot_stack_ram_sym)
	for va := lo; va < hi; va, ram = va + 4096, ram + 4096 {
		kstack_l3.entries[(va >> 12) & 511] = u64(ram) | PAGE | STACK_FLAGS
	}
	mmu_enable(&level1)
	return BOOT_STACK_TOP
}

// Which slot's stack hole `addr` is in, if any: that slot's stack overflowed.
guard_of :: proc "contextless" (addr: uintptr) -> (slot: int, ok: bool) {
	if addr < KSTACK_AREA || addr >= KSTACK_AREA + GB { return 0, false }
	n := int((addr - KSTACK_AREA) / KSTACK_SLOT)
	lo, _ := slot_stack(n)
	return n, addr < lo
}

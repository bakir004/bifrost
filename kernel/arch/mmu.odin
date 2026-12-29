package arch

import "kernel:board"

// Page tables: 512 entries of 8 bytes = one 4 KB page, and each must start on
// a 4 KB boundary.
Page_Table :: struct #align(4096) { entries: [512]u64 }
level1: Page_Table // the KERNEL's top table: 512 x 1 GB (kernel tasks use it)
level2: Page_Table // the RAM gigabyte, as 2 MB blocks (shared by every table)

// ---- The kernel stack area: level1 entry 2, 0x8000_0000 .. 0xC000_0000 ------
//
// Every task's kernel stack lives here, at an address with no RAM behind it,
// in its own 128 KB slot: slot n = task n. Its stack is at the TOP of the
// slot, and the rest of the slot below it is mapped to nothing:
//
//   0x8000_0000  slot 0: [64 KB hole][64 KB boot stack]   task 0, the console
//   0x8002_0000  slot 1: [112 KB hole][16 KB stack]       task 1
//   0x8004_0000  slot 2: ...                               up to 8192 slots
//
// A stack that grows past its bottom walks into the hole and faults. The hole
// is only missing table entries: it costs no RAM, so it can be big. No kernel
// frame may exceed 16 KB (tools/check-frames.py), so none can jump over it.
//
// The RAM behind a stack is separate: the boot stack's is 64 KB after .bss
// (__boot_stack_ram), every other stack's is 4 pool pages, mapped when its
// task is first created. A slot keeps its pages when its task ends, for the
// next task in that slot (tasks reuse slots), so they're mapped only once.
//
// The area's tables are shared like level2: every program's level1 copies
// entry 2, so the kernel stacks are there inside every program (kernel only).
KSTACK_AREA     :: 2 * GB
KSTACK_SLOT     :: 128 * 1024
KSTACK_SIZE     :: 16 * 1024 // every task's but the console's
BOOT_STACK_SIZE :: 64 * 1024 // the console's (task 0): kmain's stack
KSTACK_SLOTS    :: GB / KSTACK_SLOT // 8192: the most tasks there can be
BOOT_STACK_TOP  :: KSTACK_AREA + KSTACK_SLOT // where _start points sp (boot/entry.S)

kstack_l2: Page_Table // the area's 1 GB, as 512 x 2 MB (16 slots each)
kstack_l3: Page_Table // its first 2 MB (slots 0..15): here at boot, before the pool exists

foreign {
	@(link_name = "__boot_stack_ram") boot_stack_ram_sym: u8
}

// The addresses of slot n's stack: [lo, hi). Its hole is [slot start, lo).
slot_stack :: proc "contextless" (n: int) -> (lo, hi: uintptr) {
	hi = KSTACK_AREA + uintptr(n + 1) * KSTACK_SLOT
	return hi - (BOOT_STACK_SIZE if n == 0 else KSTACK_SIZE), hi
}

// Slot n's stack, mapped: its pages come from `alloc` (a zeroed 4 KB page,
// or 0 if there's none) the first time, and stay for the next task in the
// slot. A level-3 table for its 2 MB comes from `alloc` too, if it's the
// first stack there. false if `alloc` ran out.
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
	sync_table() // invalid -> valid only: no TLB flush needed, in any address space
	return ([^]u8)(rawptr(lo))[:hi - lo], true
}

// Which task's stack hole `addr` is in, if any: an overflow of that stack.
guard_of :: proc "contextless" (addr: uintptr) -> (task: int, ok: bool) {
	if addr < KSTACK_AREA || addr >= KSTACK_AREA + GB { return 0, false }
	n := int((addr - KSTACK_AREA) / KSTACK_SLOT)
	lo, _ := slot_stack(n)
	return n, addr < lo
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
	mmu_enable    :: proc "c" (table: rawptr) ---            // boot/cpu.S
	set_table     :: proc "c" (table: ^Page_Table) ---       // switch to another table (+ TLB flush)
	sync_code     :: proc "c" (start: uintptr, len: int) --- // make freshly copied code executable
	user_can_read :: proc "c" (addr: uintptr) -> bool ---    // would EL0 be allowed to read addr?
	user_can_write :: proc "c" (addr: uintptr) -> bool ---   // ...or write it?
	sync_table    :: proc "c" () ---                         // new entries in the ACTIVE table: make them visible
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

@(export, link_name = "mmu_init")
mmu_init :: proc "c" () {
	#assert(board.RAM_START == 1 * GB && board.RAM_END <= 2 * GB) // the map below assumes this

	level1.entries[0] = 0 | BLOCK | AF | ATTR_DEVICE | AP_EL1 | PXN | UXN
	level1.entries[1] = u64(uintptr(&level2)) | TABLE
	level1.entries[2] = u64(uintptr(&kstack_l2)) | TABLE

	for addr := uintptr(board.RAM_START); addr < board.RAM_END; addr += 2 * MB {
		level2.entries[(addr >> 21) & 511] = u64(addr) | BLOCK | RAM_FLAGS
	}

	// Slot 0: the boot stack, its 16 pages = the 64 KB at __boot_stack_ram.
	kstack_l2.entries[0] = u64(uintptr(&kstack_l3)) | TABLE
	lo, hi := slot_stack(0)
	ram := uintptr(&boot_stack_ram_sym)
	for va := lo; va < hi; va, ram = va + 4096, ram + 4096 {
		kstack_l3.entries[(va >> 12) & 511] = u64(ram) | PAGE | STACK_FLAGS
	}
	mmu_enable(&level1)
}

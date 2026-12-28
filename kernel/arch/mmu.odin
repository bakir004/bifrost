package arch

import "kernel:board"

// Page tables: 512 entries of 8 bytes = one 4 KB page, and each must start on
// a 4 KB boundary.
Page_Table :: struct #align(4096) { entries: [512]u64 }
level1: Page_Table // the KERNEL's top table: 512 x 1 GB (kernel tasks use it)
level2: Page_Table // the RAM gigabyte, as 512 x 2 MB (shared by every table)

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

// The kernel's map: every virtual address = the same physical address.
//   0-1 GB  devices  -> device memory, kernel only, no code
//   1-2 GB  RAM      -> 2 MB blocks, kernel only (user programs: nothing)
// Everything above 2 GB stays unmapped here. Each user program's table
// (kernel/mem_vm.odin) copies entries 0 and 1, so the kernel is reachable from
// inside every program, and adds the program's own pages at USER_BASE.
mmu_init :: proc "contextless" () {
	#assert(board.RAM_START == 1 * GB && board.RAM_END <= 2 * GB) // the map below assumes this

	level1.entries[0] = 0 | BLOCK | AF | ATTR_DEVICE | AP_EL1 | PXN | UXN
	level1.entries[1] = u64(uintptr(&level2)) | TABLE

	for i in 0 ..< 512 {
		addr := uintptr(1 * GB + i * 2 * MB)
		level2.entries[i] = u64(addr) | BLOCK | AF | SH_INNER | ATTR_NORMAL | AP_EL1 | UXN
	}
	mmu_enable(&level1)
}

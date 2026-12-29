package ramfb

import "base:intrinsics"
import "kernel:arch"
import "kernel:board"

// Tell QEMU: "show `pixels` (width x height, 0x00RRGGBB) as the screen".
// The memory belongs to the caller; QEMU reads it directly from then on.
init :: proc "contextless" (pixels: []u32, width, height: int) -> bool {
	sel := find_file("etc/ramfb")
	if sel == 0 { return false } // QEMU was started without -device ramfb

	// QEMU reads cfg and dma by DMA, at PHYSICAL addresses: it doesn't go
	// through our page tables. Stack locals won't do, because kernel stacks
	// live at virtual 0x8000_0000+ (arch.kernel_stack). Statics are in .bss,
	// which is identity-mapped, so their address is also their physical one.
	@(static) cfg: Ramfb_Config
	cfg = Ramfb_Config {
		addr   = u64be(uintptr(raw_data(pixels))),
		fourcc = FOURCC_XRGB8888,
		width  = u32be(width),
		height = u32be(height),
		stride = u32be(width * 4),
	}
	return dma_write(sel, &cfg, size_of(cfg))
}

read_byte :: proc "contextless" () -> u8 { return arch.mmio_read8(board.FW_CFG + FW_CFG_DATA) }
read_be   :: proc "contextless" (n: int) -> (v: u32) { for _ in 0 ..< n { v = v << 8 | u32(read_byte()) }; return }

// Look `name` up in fw_cfg's file directory. Returns its selector, or 0.
find_file :: proc "contextless" (name: string) -> u32 {
	arch.mmio_write16(board.FW_CFG + FW_CFG_SEL, intrinsics.byte_swap(u16(FW_CFG_FILE_DIR)))
	count := read_be(4)
	found: u32 = 0
	for _ in 0 ..< count { // read every entry, so the item is fully consumed
		_ = read_be(4)      // size
		s := read_be(2)     // selector
		_ = read_be(2)      // reserved
		entry: [FILE_NAME_LEN]u8
		for j in 0 ..< FILE_NAME_LEN { entry[j] = read_byte() }
		if string(cstring(&entry[0])) == name { found = s }
	}
	return found
}

// Write `size` bytes at `data` into fw_cfg item `sel` with a DMA transfer.
dma_write :: proc "contextless" (sel: u32, data: rawptr, size: int) -> bool {
	@(static) dma: Dma_Access // physical address needed: see init
	dma = Dma_Access {
		control = u32be(sel << 16 | DMA_SELECT | DMA_WRITE),
		length  = u32be(size),
		address = u64be(uintptr(data)),
	}
	addr := u64(uintptr(&dma))
	arch.mmio_write32(board.FW_CFG + FW_CFG_DMA, intrinsics.byte_swap(u32(addr >> 32)))
	arch.mmio_write32(board.FW_CFG + FW_CFG_DMA + 4, intrinsics.byte_swap(u32(addr))) // starts it
	return intrinsics.volatile_load(&dma.control) == 0 // QEMU clears control when done
}

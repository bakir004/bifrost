package gic

import "kernel:arch"
import "kernel:board"

PRIORITY :: 0xA0 // any value below the 0xFF priority mask gets through

GICR_SGI :: board.GICR + GICR_SGI_FRAME

foreign {
	@(link_name = "gic_cpu_init") cpu_init :: proc "c" () ---          // ICC_*: this core's CPU interface on
	@(link_name = "gic_ack")      cpu_ack  :: proc "c" () -> u32 ---   // ICC_IAR1_EL1: "which interrupt?"
	@(link_name = "gic_eoi")      cpu_eoi  :: proc "c" (iar: u32) ---  // ICC_EOIR1_EL1: "done with it"
}

write :: proc "contextless" (addr: uintptr, v: u32) { arch.mmio_write32(addr, v) }
read  :: proc "contextless" (addr: uintptr) -> u32 { return arch.mmio_read32(addr) }

init :: proc "contextless" () {
	// 1. Distributor: affinity routing on (bit 4), both interrupt groups on (bits 0, 1).
	write(board.GICD + GICD_CTLR, (1 << 4) | (1 << 1) | (1 << 0))
	for read(board.GICD + GICD_CTLR) & GICD_RWP != 0 {} // wait until applied

	// 2. Wake up core 0's redistributor: clear ProcessorSleep, then wait until
	//    it reports it's awake (ChildrenAsleep clears).
	waker := read(board.GICR + GICR_WAKER)
	write(board.GICR + GICR_WAKER, waker & ~u32(1 << 1))
	for read(board.GICR + GICR_WAKER) & (1 << 2) != 0 {}

	// 3. The CPU interface (system registers): on, with every priority let through.
	cpu_init()
}

// Switch on interrupt `id`. 0-31 belong to this core (the redistributor),
// 32 and up are shared device interrupts (the distributor).
enable :: proc "contextless" (id: u32) {
	reg := uintptr(id / 32) * 4
	bit := u32(1) << (id % 32)
	if id < 32 {
		write(GICR_SGI + GICR_IGROUPR0, read(GICR_SGI + GICR_IGROUPR0) | bit)
		arch.mmio_write8(GICR_SGI + GICR_IPRIORITYR + uintptr(id), PRIORITY)
		write(GICR_SGI + GICR_ISENABLER0, bit)
	} else {
		write(board.GICD + GICD_IGROUPR + reg, read(board.GICD + GICD_IGROUPR + reg) | bit)
		arch.mmio_write8(board.GICD + GICD_IPRIORITYR + uintptr(id), PRIORITY)
		arch.mmio_write64(board.GICD + GICD_IROUTER + uintptr(id) * 8, 0) // to core 0
		write(board.GICD + GICD_ISENABLER + reg, bit)
	}
}

// Acknowledge the interrupt that's arriving. `iar` must be given back to eoi;
// `id` is the interrupt number. ok is false for a spurious one (nothing to do,
// and no eoi needed).
ack :: proc "contextless" () -> (iar: u32, id: u32, ok: bool) {
	iar = cpu_ack()
	id = iar & 0xFFFFFF // bottom 24 bits: the interrupt number
	return iar, id, !(id >= SPURIOUS_FIRST && id <= SPURIOUS_LAST)
}

// Done handling it: the GIC may deliver this interrupt again.
eoi :: proc "contextless" (iar: u32) { cpu_eoi(iar) }

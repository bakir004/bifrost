package arch

// =============================================================================
// The ARM64 CPU's own controls, as Odin procedures. Each one is a few
// instructions in boot/cpu.S: Odin has no syntax for system registers or for
// instructions like wfi and hvc.
// =============================================================================

foreign {
	@(link_name = "irq_enable") enable_irqs :: proc "c" () ---     // unmask IRQs on this core
	irq_save           :: proc "c" () -> u64 ---                    // mask IRQs, return the old mask
	irq_restore        :: proc "c" (flags: u64) ---                 // put back what irq_save returned
	wait_for_interrupt :: proc "c" () ---                           // wfi: halt until an interrupt
	@(link_name = "system_off") power_off :: proc "c" () -> ! ---  // PSCI SYSTEM_OFF (QEMU exits)
	read_esr :: proc "c" () -> u64 --- // ESR_EL1: why the last synchronous exception happened
	read_far :: proc "c" () -> u64 --- // FAR_EL1: the address a memory fault was about
}

// Device register access. Each is exactly one plain load or store (see the
// MMIO comment in boot/cpu.S for why that matters under the Hypervisor framework).
foreign {
	mmio_read8   :: proc "c" (addr: uintptr) -> u8 ---
	mmio_read32  :: proc "c" (addr: uintptr) -> u32 ---
	mmio_write8  :: proc "c" (addr: uintptr, v: u8) ---
	mmio_write16 :: proc "c" (addr: uintptr, v: u16) ---
	mmio_write32 :: proc "c" (addr: uintptr, v: u32) ---
	mmio_write64 :: proc "c" (addr: uintptr, v: u64) ---
}

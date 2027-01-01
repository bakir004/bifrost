package arch

// The CPU's interrupt mask and sleep, as Odin procedures (boot/cpu.S).
foreign {
	@(link_name = "irq_enable") enable_irqs :: proc "c" () ---     // unmask IRQs on this core
	irq_save           :: proc "c" () -> u64 ---                    // mask IRQs, return the old mask
	irq_restore        :: proc "c" (flags: u64) ---                 // put back what irq_save returned
	syscall            :: proc "c" (n, a, b, c: u64) -> u64 ---    // svc #0 with x8 = n, x0..x2 = a..c; returns x0
	wait_for_interrupt :: proc "c" () ---                           // wfi: halt until an interrupt
	system_off         :: proc "c" () -> ! ---                      // PSCI SYSTEM_OFF: QEMU exits
	read_esr           :: proc "c" () -> u64 ---                    // ESR_EL1: why the last exception happened
	read_far           :: proc "c" () -> u64 ---                    // FAR_EL1: the address a memory fault was about
	user_can_read      :: proc "c" (addr: uintptr) -> bool ---      // could the PROGRAM read addr, with the current table?
	user_can_write     :: proc "c" (addr: uintptr) -> bool ---      // ...or write it?
}

foreign {
	copy_bytes :: proc "c" (dst, src: rawptr, n: uint) --- // boot/cpu.S: a fast memcpy (Odin's is a byte loop here)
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

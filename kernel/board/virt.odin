package board

// =============================================================================
// Facts about QEMU's 'virt' machine (aarch64): where RAM is, where each
// device's registers are, and which interrupt each device raises.
//
// No code here, only numbers. They're fixed by how QEMU builds the machine
// (QEMU also lists them in the device tree it passes to the kernel). To run
// on a different board, this is the file that changes; the drivers don't.
// =============================================================================

// ---- Memory
RAM_START :: uintptr(0x4000_0000)
RAM_SIZE  :: 128 * 1024 * 1024 // must match -m 128M in the Makefile
RAM_END   :: RAM_START + RAM_SIZE
// Everything below RAM_START is device registers, not memory.

// ---- Device registers (base addresses)
GICD   :: uintptr(0x0800_0000) // interrupt controller: distributor (shared)
GICR   :: uintptr(0x080A_0000) // interrupt controller: core 0's redistributor
UART0  :: uintptr(0x0900_0000) // PL011 serial port (-serial stdio)
FW_CFG :: uintptr(0x0902_0000) // QEMU's config channel (used by ramfb)

VIRTIO_BASE      :: uintptr(0x0a00_0000) // 32 virtio-mmio slots, one after another
VIRTIO_SLOTS     :: 32
VIRTIO_SLOT_SIZE :: 0x200

// ---- Interrupt numbers (as the GIC numbers them)
TIMER_IRQ       :: 27 // the CPU's virtual timer (a per-core interrupt)
VIRTIO_IRQ_BASE :: 48 // virtio slot n raises interrupt 48 + n

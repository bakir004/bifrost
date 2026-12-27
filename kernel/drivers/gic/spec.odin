package gic

// =============================================================================
// GIC version 3 (ARM's Generic Interrupt Controller). Three parts:
//   distributor (GICD)    one for the whole machine: shared device interrupts (SPIs, 32+)
//   redistributor (GICR)  one per CPU core: that core's private interrupts (PPIs, 16-31,
//                         e.g. its timer) and its "awake/asleep" state
//   CPU interface (ICC_*) CPU system registers, not memory: acknowledge and finish
//                         interrupts with mrs/msr (helpers in boot/cpu.S)
// (GICv2 used memory registers for the CPU interface. Apple's Hypervisor
// framework only offers GICv3, so this driver is GICv3-only.)
// =============================================================================

// Distributor registers (offsets from board.GICD)
GICD_CTLR       :: 0x0000 // bit 0/1: groups on, bit 4: ARE (affinity routing, required)
GICD_IGROUPR    :: 0x0080 // 1 bit per SPI: group 1 (= delivered as a normal IRQ)
GICD_ISENABLER  :: 0x0100 // 1 bit per SPI: "set enable"
GICD_IPRIORITYR :: 0x0400 // 1 byte per SPI: priority (lower = more urgent)
GICD_IROUTER    :: 0x6000 // 8 bytes per SPI: which core gets it (0 = core 0)
GICD_RWP        :: u32(1 << 31) // CTLR: "still applying your last write"

// Redistributor: a control frame, and 64 KB later the interrupt ("SGI") frame
GICR_SGI_FRAME  :: 0x1_0000
GICR_WAKER      :: 0x0014 // (control frame) bit 1: ProcessorSleep, bit 2: ChildrenAsleep
GICR_IGROUPR0   :: 0x0080 // (interrupt frame) same as the GICD ones, for this core's 0-31
GICR_ISENABLER0 :: 0x0100
GICR_IPRIORITYR :: 0x0400

// IDs 1020-1023 are special "nothing" values; 1023 = nothing was pending.
SPURIOUS_FIRST :: 1020
SPURIOUS_LAST  :: 1023

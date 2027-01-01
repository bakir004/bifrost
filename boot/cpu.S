// cpu.S: small helpers for things Odin can't do itself: system registers,
// device register accesses, and instructions like wfi and hvc. Odin declares
// them in `foreign` blocks (kernel/arch, kernel/drivers/gic, kernel/drivers/timer).
.section .text

// ---------------------------------------------------------------------------
// MMIO: every access to a device register goes through one of these, so it
// is always a single plain ldr/str. Under the Hypervisor framework a device
// access traps to QEMU, which can only emulate the simple forms (the CPU
// reports "ISV" info for those). Optimized Odin may otherwise pick forms like
// `ldr w8, [x9, #0x200]!` (load + advance the address), which QEMU can't handle.
//
// The barriers: writes to RAM (e.g. a virtqueue entry) must be visible to the
// device BEFORE the register write that tells it to look ("dsb st"), and a
// register read must finish before later reads of RAM the device filled.
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// copy_bytes(dst, src, n): a fast memcpy for big copies (the compositor's
// window pixels). Odin's own memcpy, in a freestanding build, is a byte loop
// that isn't even optimized: 4 MB of window took ~14 ms. This moves 64 bytes
// per round with plain x registers (no SIMD, so no FP state to worry about),
// then finishes byte by byte.
// ---------------------------------------------------------------------------
.global copy_bytes
copy_bytes:
    cmp     x2, #64
    b.lo    2f
1:  ldp     x3, x4,  [x1]
    ldp     x5, x6,  [x1, #16]
    ldp     x7, x8,  [x1, #32]
    ldp     x9, x10, [x1, #48]
    stp     x3, x4,  [x0]
    stp     x5, x6,  [x0, #16]
    stp     x7, x8,  [x0, #32]
    stp     x9, x10, [x0, #48]
    add     x0, x0, #64
    add     x1, x1, #64
    sub     x2, x2, #64
    cmp     x2, #64
    b.hs    1b
2:  cbz     x2, 4f
3:  ldrb    w3, [x1], #1
    strb    w3, [x0], #1
    subs    x2, x2, #1
    b.ne    3b
4:  ret

.global mmio_read8
mmio_read8:
    ldrb    w0, [x0]
    dmb     oshld
    ret

.global mmio_read32
mmio_read32:
    ldr     w0, [x0]
    dmb     oshld
    ret

.global mmio_write8
mmio_write8:
    dsb     st
    strb    w1, [x0]
    ret

.global mmio_write16
mmio_write16:
    dsb     st
    strh    w1, [x0]
    ret

.global mmio_write32
mmio_write32:
    dsb     st
    str     w1, [x0]
    ret

.global mmio_write64
mmio_write64:
    dsb     st
    str     x1, [x0]
    ret

// GICv3 CPU interface. These registers have no names in every assembler,
// so they're written by their encoding (S3_0_C12_C12_5 = ICC_SRE_EL1, ...).
.global gic_cpu_init
gic_cpu_init:
    mrs     x0, S3_0_C12_C12_5      // ICC_SRE_EL1
    orr     x0, x0, #1              //   SRE: use system registers (not GICv2-style memory)
    msr     S3_0_C12_C12_5, x0
    isb
    mov     x0, #0xFF
    msr     S3_0_C4_C6_0, x0        // ICC_PMR_EL1: priority mask, let everything through
    mov     x0, #1
    msr     S3_0_C12_C12_7, x0      // ICC_IGRPEN1_EL1: group 1 interrupts on
    isb
    ret

.global gic_ack
gic_ack:
    mrs     x0, S3_0_C12_C12_0      // ICC_IAR1_EL1: which interrupt? (marks it active)
    ret

.global gic_eoi
gic_eoi:
    msr     S3_0_C12_C12_1, x0      // ICC_EOIR1_EL1: done with this interrupt
    isb
    ret

// ---------------------------------------------------------------------------
// system_off: power the machine off. PSCI (Power State Coordination Interface)
// is the standard ARM firmware interface: put the function number in w0 and
// call the firmware with `hvc`. On QEMU 'virt', QEMU is the firmware, and
// SYSTEM_OFF (0x84000008) makes it exit.
// ---------------------------------------------------------------------------
.global system_off
system_off:
    movz    w0, #0x0008
    movk    w0, #0x8400, lsl #16    // w0 = 0x84000008: PSCI SYSTEM_OFF
    hvc     #0
1:  wfi                             // only reached if the call failed
    b       1b

.global irq_save
irq_save:                   // mask IRQs, return the old mask (to give to irq_restore)
    mrs     x0, daif
    msr     daifset, #2
    ret

.global irq_restore
irq_restore:                // put the IRQ mask back as irq_save found it
    msr     daif, x0
    ret

.global irq_enable
irq_enable:                 // unmask IRQs on this CPU (clear the I bit in DAIF)
    msr     daifclr, #2
    ret

.global wait_for_interrupt
wait_for_interrupt:         // sleep until an interrupt arrives
    wfi
    ret

.global timer_set_deadline
timer_set_deadline:         // x0 = counter value at which the timer fires (absolute)
    msr     cntv_cval_el0, x0
    isb
    ret

.global timer_set_control
timer_set_control:          // x0: bit 0 = enable, bit 1 = mask (silence) the interrupt
    msr     cntv_ctl_el0, x0
    isb
    ret

// ---------------------------------------------------------------------------
// mmu_enable(table): turn on the MMU using `table` (a level-1 page table).
// Called from Odin (kernel/arch/mmu.odin). Returns with the MMU and caches on.
// ---------------------------------------------------------------------------
.global mmu_enable
mmu_enable:
    // MAIR_EL1: the memory types that page table entries refer to by number.
    //   type 0 = 0x00: device memory (no caching, no reordering)  -> UART, fw_cfg, virtio
    //   type 1 = 0xFF: normal memory, cached (write-back)          -> RAM
    mov     x1, #0xFF00
    msr     mair_el1, x1

    // TCR_EL1: how to read the tables.
    //   T0SZ=25   -> 39-bit virtual addresses, so the walk starts at level 1
    //               (each level-1 entry covers 1 GB)
    //   IRGN0/ORGN0=1, SH0=3 -> table walks themselves use the cache
    //   TG0=0     -> 4 KB pages
    //   EPD1=1    -> don't use TTBR1 (the upper half of addresses) at all
    //   TG1=2     -> 4 KB pages for TTBR1 (unused, but must be a valid value)
    //   IPS=1     -> physical addresses up to 36 bits (64 GB)
    ldr     x1, =(25 | (1 << 8) | (1 << 10) | (3 << 12) | (1 << 23) | (2 << 30) | (1 << 32))
    msr     tcr_el1, x1

    // TTBR0_EL1: where the table is.
    msr     ttbr0_el1, x0
    isb

    // Throw away any old translations the TLB might hold.
    tlbi    vmalle1
    dsb     ish
    isb

    // SCTLR_EL1: the on switches. M = MMU, C = data cache, I = instruction cache.
    // Also clear A, so unaligned accesses to normal memory are allowed.
    mrs     x1, sctlr_el1
    orr     x1, x1, #(1 << 0)   // M
    orr     x1, x1, #(1 << 2)   // C
    orr     x1, x1, #(1 << 12)  // I
    bic     x1, x1, #(1 << 1)   // A (alignment checking) off
    msr     sctlr_el1, x1
    isb                         // from here on, every access goes through the MMU
    ret

// The ARM generic timer: a counter that ticks at a fixed rate.
.global read_counter
read_counter:
    isb
    mrs     x0, cntvct_el0
    ret

.global counter_frequency
counter_frequency:
    mrs     x0, cntfrq_el0
    ret

// Why the last synchronous exception happened, and the address it involved.
.global read_esr
read_esr:
    mrs     x0, esr_el1
    ret

.global read_far
read_far:
    mrs     x0, far_el1
    ret

// ---------------------------------------------------------------------------
// The PROGRAM side of a system call (used by kernel/user, not by the kernel).
// syscall(n, a, b, c): put the number in x8 and the arguments in x0-x2 (the
// Linux ARM64 convention), then `svc #0`. The kernel's answer comes back in
// x0, which is also this function's return value.
// ---------------------------------------------------------------------------
.global syscall
syscall:
    mov     x8, x0          // x8 = syscall number
    mov     x0, x1          // x0..x2 = arguments
    mov     x1, x2
    mov     x2, x3
    svc     #0              // -> vectors slot 4 (kernel task) or 8 (user program)
    ret                     // x0 = the result

// sync_table(): entries were added to the table that's in use (sbrk). Only
// from "invalid" to "valid", so no TLB flush is needed (the TLB never caches
// a missing translation); the MMU's table walker just has to see the writes.
.global sync_table
sync_table:
    dsb     ishst
    isb
    ret

// ---------------------------------------------------------------------------
// set_table(table): from now on, translate addresses with `table`.
// Called by the scheduler when it switches to a task with another address
// space. The TLB caches translations from the OLD table, so it's flushed.
// ---------------------------------------------------------------------------
.global set_table
set_table:
    dsb     ishst           // finish writing table entries before the MMU reads them
    msr     ttbr0_el1, x0
    isb
    tlbi    vmalle1         // forget every cached translation
    dsb     ish
    isb
    ret

// ---------------------------------------------------------------------------
// sync_code(start, len): make freshly copied code executable.
// The CPU fetches instructions through its own instruction cache, which
// doesn't notice ordinary writes. After copying a program into pages, push
// the bytes out of the data cache and throw away stale instruction-cache lines
// (the page may have held ANOTHER program's code at the same address before).
// ---------------------------------------------------------------------------
.global sync_code
sync_code:
    mrs     x3, ctr_el0
    ubfx    x3, x3, #16, #4 // DminLine: log2 of the data cache line size, in words
    mov     x2, #4
    lsl     x2, x2, x3      // x2 = line size in bytes
    add     x1, x0, x1      // x1 = end
    sub     x4, x2, #1
    bic     x0, x0, x4      // round start down to a line
1:  dc      cvau, x0        // clean this line to the point where instructions are fetched from
    add     x0, x0, x2
    cmp     x0, x1
    b.lo    1b
    dsb     ish
    ic      iallu           // invalidate the whole instruction cache
    dsb     ish
    isb
    ret

// ---------------------------------------------------------------------------
// user_can_read(addr) -> 1 if a user program could read `addr` right now.
// Asks the MMU itself: `at s1e0r` = "translate this as an EL0 read, with the
// current table". The answer lands in PAR_EL1; bit 0 set means it would fault.
// Used to check pointers that programs pass to system calls.
// ---------------------------------------------------------------------------
.global user_can_read
user_can_read:
    at      s1e0r, x0
    isb
    mrs     x0, par_el1
    and     x0, x0, #1      // 1 = fault
    eor     x0, x0, #1      // 1 = readable
    ret

// user_can_write(addr): the same question for a WRITE (`at s1e0w`). A
// program's code is readable but not writable, so read() must use this one.
.global user_can_write
user_can_write:
    at      s1e0w, x0
    isb
    mrs     x0, par_el1
    and     x0, x0, #1      // 1 = fault
    eor     x0, x0, #1      // 1 = writable
    ret

// ---------------------------------------------------------------------------
// tlb_flush_page(va): an entry for `va` was just taken away (valid -> invalid).
// The TLB may still hold the old translation, and would keep using it: make
// every core forget it. (Adding entries never needs this: the TLB doesn't
// cache missing translations.)
// ---------------------------------------------------------------------------
.global tlb_flush_page
tlb_flush_page:
    dsb     ishst           // the cleared entry is written before the TLB is told
    lsr     x0, x0, #12     // tlbi takes the page number, not the address
    tlbi    vaae1is, x0     // forget va's translation, for any ASID, on every core
    dsb     ish             // ...and wait until that's done
    isb
    ret

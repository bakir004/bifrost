package virtio

import "base:intrinsics"
import "kernel:arch"
import "kernel:board"

// One virtqueue, as this driver keeps it: the three shared tables, plus how
// many filled buffers we've already taken.
Queue :: struct {
	desc:      [QUEUE_SIZE]Virtq_Desc,
	avail:     Virtq_Avail,
	used:      Virtq_Used,
	last_used: u16,
}

read  :: proc "contextless" (dev, off: uintptr) -> u32 { return arch.mmio_read32(dev + off) }
write :: proc "contextless" (dev, off: uintptr, v: u32) { arch.mmio_write32(dev + off, v) }
write_addr :: proc "contextless" (dev, off: uintptr, p: rawptr) {
	a := u64(uintptr(p))
	write(dev, off, u32(a))
	write(dev, off + 4, u32(a >> 32))
}

// The first device of this type, by looking through the slots for one whose
// magic is "virt" and whose device ID matches. 0 if there's none.
find :: proc "contextless" (device_id: u32) -> (dev: uintptr) {
	for i in 0 ..< board.VIRTIO_SLOTS {
		base := board.VIRTIO_BASE + uintptr(i) * board.VIRTIO_SLOT_SIZE
		if arch.mmio_read32(base + REG_MAGIC) == MAGIC && arch.mmio_read32(base + REG_DEVICE_ID) == device_id {
			return base
		}
	}
	return 0
}

// Handshake, part 1: reset, "I see you", "I can drive you", agree on features.
// We ask for nothing but VERSION_1. false if the device isn't modern virtio
// or refuses.
begin_init :: proc "contextless" (dev: uintptr) -> bool {
	if read(dev, REG_VERSION) != VERSION_MODERN { return false }
	write(dev, REG_STATUS, 0)
	write(dev, REG_STATUS, ACKNOWLEDGE)
	write(dev, REG_STATUS, ACKNOWLEDGE | DRIVER)
	write(dev, REG_DRIVER_FEATURES_SEL, 1) // features 32-63
	write(dev, REG_DRIVER_FEATURES, 1 << (FEATURE_VERSION_1 - 32))
	write(dev, REG_DRIVER_FEATURES_SEL, 0)
	write(dev, REG_DRIVER_FEATURES, 0)     // nothing else
	write(dev, REG_STATUS, ACKNOWLEDGE | DRIVER | FEATURES_OK)
	return read(dev, REG_STATUS) & FEATURES_OK != 0 // did the device accept?
}

// Set up queue `index`. give_all: the caller has filled q.desc in (each
// buffer's address, length and flags) and every buffer goes to the device
// now; that's how a device that SENDS us things (the keyboard) gets its
// buffers. A device we send requests to (the disk) starts with none, and gets
// each request with offer().
setup_queue :: proc "contextless" (dev: uintptr, index: u32, q: ^Queue, give_all := true) -> bool {
	write(dev, REG_QUEUE_SEL, index)
	if read(dev, REG_QUEUE_NUM_MAX) < QUEUE_SIZE { return false }
	write(dev, REG_QUEUE_NUM, QUEUE_SIZE)
	if give_all {
		for i in 0 ..< QUEUE_SIZE { q.avail.ring[i] = u16(i) }
		q.avail.idx = QUEUE_SIZE
	}
	write_addr(dev, REG_QUEUE_DESC, &q.desc)
	write_addr(dev, REG_QUEUE_AVAIL, &q.avail)
	write_addr(dev, REG_QUEUE_USED, &q.used)
	write(dev, REG_QUEUE_READY, 1)
	return true
}

// Handshake, part 2: the driver is ready; the device may start.
finish_init :: proc "contextless" (dev: uintptr) {
	write(dev, REG_STATUS, ACKNOWLEDGE | DRIVER | FEATURES_OK | DRIVER_OK)
}

// "Look at queue `index` again: there are new buffers for you."
notify :: proc "contextless" (dev: uintptr, index: u32) { write(dev, REG_QUEUE_NOTIFY, index) }

// The next buffer the device has filled, if any: its descriptor number.
next_used :: proc "contextless" (q: ^Queue) -> (id: u32, ok: bool) {
	if q.last_used == intrinsics.volatile_load(&q.used.idx) { return 0, false }
	intrinsics.atomic_thread_fence(.Seq_Cst) // read the idx before the entry it covers
	id = q.used.ring[q.last_used % QUEUE_SIZE].id
	q.last_used += 1
	return id, true
}

// Hand buffer `id` to the device: a keyboard buffer to fill again, or the
// first descriptor of a new disk request.
offer :: proc "contextless" (dev: uintptr, index: u32, q: ^Queue, id: u32) {
	q.avail.ring[q.avail.idx % QUEUE_SIZE] = u16(id)
	intrinsics.atomic_thread_fence(.Seq_Cst) // write the ring entry before the idx
	intrinsics.volatile_store(&q.avail.idx, q.avail.idx + 1)
	notify(dev, index)
}

// The GIC interrupt this device raises (fixed by its slot on the board).
irq_id :: proc "contextless" (dev: uintptr) -> u32 {
	return board.VIRTIO_IRQ_BASE + u32((dev - board.VIRTIO_BASE) / board.VIRTIO_SLOT_SIZE)
}

// Lower the device's interrupt wire (acknowledge whatever it reported).
ack_interrupt :: proc "contextless" (dev: uintptr) {
	write(dev, REG_INTERRUPT_ACK, read(dev, REG_INTERRUPT_STATUS))
}

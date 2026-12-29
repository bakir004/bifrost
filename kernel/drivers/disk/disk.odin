package disk

import "base:intrinsics"
import "kernel:arch"
import "kernel:board"
import "kernel:drivers/virtio"

// =============================================================================
// The disk: read or write one 4 KB block at a time. That's all a file system
// needs from below.
//
// One request at a time, and we WAIT for it (poll the queue) instead of
// sleeping until the disk's interrupt: on QEMU a request takes microseconds,
// and the caller couldn't do anything without the data anyway.
// =============================================================================

dev:    uintptr // the disk's registers; 0 = no disk
queue:  virtio.Queue
blocks: u64     // the disk's size, in blocks

// The request's header and status byte. Globals, not locals: the DEVICE
// reads and writes them by physical address, and globals are where virtual
// == physical (a kernel stack is at 0x8000_0000 + ..., which isn't RAM).
header: Request_Header
status: u8

init :: proc "contextless" () -> bool {
	dev = virtio.find(virtio.DEVICE_BLOCK)
	if dev == 0 { return false }
	if !virtio.begin_init(dev) { dev = 0; return false }
	if !virtio.setup_queue(dev, REQUEST_QUEUE, &queue, give_all = false) { dev = 0; return false }
	virtio.finish_init(dev)

	lo := u64(virtio.read(dev, virtio.REG_CONFIG + CONFIG_CAPACITY))
	hi := u64(virtio.read(dev, virtio.REG_CONFIG + CONFIG_CAPACITY + 4))
	blocks = (hi << 32 | lo) / SECTORS_PER_BLOCK
	return true
}

present :: proc "contextless" () -> bool { return dev != 0 }

read_block  :: proc "contextless" (block: u64, buf: []u8) -> bool { return transfer(block, buf, false) }
write_block :: proc "contextless" (block: u64, buf: []u8) -> bool { return transfer(block, buf, true) }

// One block between `buf` and the disk. false if there's no disk, the block
// is past its end, buf isn't one block, buf isn't plain RAM, or the disk
// reported an error.
transfer :: proc "contextless" (block: u64, buf: []u8, write: bool) -> bool {
	if dev == 0 || block >= blocks || len(buf) != BLOCK_SIZE { return false }

	// The device copies the data with PHYSICAL addresses (DMA), skipping the
	// MMU. So buf must be in the identity-mapped RAM (globals, kernel heap,
	// pool pages), never on a kernel stack: that's virtual only, and the disk
	// would write somewhere else entirely.
	addr := uintptr(raw_data(buf))
	if addr < board.RAM_START || addr > board.RAM_END - BLOCK_SIZE { return false }

	irqs := arch.irq_save() // one request at a time: nobody else may use the queue now
	defer arch.irq_restore(irqs)

	header = { type = OUT if write else IN, sector = block * SECTORS_PER_BLOCK }
	status = 0xff // the device overwrites this; 0xff = "it never answered"

	// The chain: header -> data -> status.
	data_flags: u16 = virtio.DESC_F_NEXT | (0 if write else virtio.DESC_F_WRITE)
	queue.desc[0] = { addr = u64(uintptr(&header)), len = size_of(Request_Header), flags = virtio.DESC_F_NEXT, next = 1 }
	queue.desc[1] = { addr = u64(addr), len = BLOCK_SIZE, flags = data_flags, next = 2 }
	queue.desc[2] = { addr = u64(uintptr(&status)), len = 1, flags = virtio.DESC_F_WRITE }
	virtio.offer(dev, REQUEST_QUEUE, &queue, 0) // the request starts at descriptor 0; ring the doorbell

	// Wait until the device puts the request in the used ring. A real disk
	// can take milliseconds; give up after a while rather than hang forever.
	done := false
	for _ in 0 ..< 100_000_000 {
		if _, ok := virtio.next_used(&queue); ok { done = true; break }
		intrinsics.cpu_relax()
	}
	virtio.ack_interrupt(dev) // it raised its interrupt too; we don't listen, but lower it
	return done && intrinsics.volatile_load(&status) == STATUS_OK
}

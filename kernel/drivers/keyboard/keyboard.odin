package keyboard

import "kernel:drivers/virtio"

// A key changed: which key (position code), and PRESSED / RELEASED / REPEAT.
Key_Event :: struct { code: u16, value: u32 }

dev:    uintptr // the keyboard's registers; 0 = no keyboard
queue:  virtio.Queue
events: [virtio.QUEUE_SIZE]Input_Event // the buffers the device fills

init :: proc "contextless" () -> bool {
	dev = virtio.find(virtio.DEVICE_INPUT)
	if dev == 0 { return false }
	if !virtio.begin_init(dev) { dev = 0; return false }

	// Every buffer is one Input_Event, for the device to write into.
	for i in 0 ..< virtio.QUEUE_SIZE {
		queue.desc[i] = { addr = u64(uintptr(&events[i])), len = size_of(Input_Event), flags = virtio.DESC_F_WRITE }
	}
	if !virtio.setup_queue(dev, EVENT_QUEUE, &queue) { dev = 0; return false }

	virtio.finish_init(dev)
	virtio.notify(dev, EVENT_QUEUE) // buffers are waiting
	return true
}

present :: proc "contextless" () -> bool { return dev != 0 }
irq_id  :: proc "contextless" () -> u32 { return virtio.irq_id(dev) }

// Call from the interrupt handler: lowers the interrupt. The events stay in
// the queue until read() takes them.
ack_interrupt :: proc "contextless" () { virtio.ack_interrupt(dev) }

// The next key event, if there is one. Other event types (the device also
// sends "sync" markers) are skipped.
read :: proc "contextless" () -> (Key_Event, bool) {
	if dev == 0 { return {}, false }
	for {
		id, ok := virtio.next_used(&queue)
		if !ok { return {}, false }
		ev := events[id]
		virtio.give_back(dev, EVENT_QUEUE, &queue, id) // the buffer can be filled again
		if ev.type == EV_KEY { return {ev.code, ev.value}, true }
	}
}

package uart

import "kernel:arch"
import "kernel:board"

// Send one byte out of the serial port (it appears in the terminal that runs
// QEMU, through -serial stdio). Waits while the send queue is full.
putc :: proc "contextless" (c: u8) {
	for arch.mmio_read32(board.UART0 + FR) & FR_TXFF != 0 {}
	arch.mmio_write32(board.UART0 + DR, u32(c))
}

puts :: proc "contextless" (s: string) {
	for i in 0 ..< len(s) { putc(s[i]) }
}

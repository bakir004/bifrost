package kernel

import "kernel:arch"
import "kernel:board"
import "kernel:drivers/gic"
import "kernel:drivers/keyboard"
import "kernel:drivers/disk"
import "lib:fs"

// _start (boot/entry.S) jumps here after mmu_init, on the boot stack at
// 0x8000_4000..0x8000_8000. kmain sets everything up, starts the first
// programs, and then becomes the idle task.
@(export, link_name = "kmain")
kmain :: proc "c" () {
	context = kernel_context() // from here on: print to serial, allocate from the kernel heap
	print("Bifrost\n")

	pages_init() // every 4 KB page of the pool goes on the free list
	heap_init()  // the kernel heap: the RAM between the kernel and the pool
	print("memory: {} MB of pages, {} MB of kernel heap\n",
	      page_total * PAGE_SIZE / (1024 * 1024), len(kernel_heap.ram) / (1024 * 1024))
	print("screen: {}x{} {}\n", WIDTH, HEIGHT, "on" if screen_init() else "missing (no -device ramfb?)")
	print("keyboard: {}\n", "on" if keyboard.init() else "missing (no -device virtio-keyboard-device?)")
	if disk.init() {
		print("disk: {} blocks of 4 KB ({} MB)\n", disk.blocks, disk.blocks * disk.BLOCK_SIZE / (1024 * 1024))
		fs_mount()
		fs_report()
		if fs_mounted { print("fs: /bin: {} programs installed or updated\n", install_programs()) }
	} else {
		print("disk: missing (no -device virtio-blk-device?)\n")
	}

	tasks_init() // kmain becomes task 0, "idle"
	elf_program("taskbar", TASKBAR_ELF) // the strip at the top: a program like any other
	elf_program("terminal", TERMINAL_ELF) // files: from the launcher (Cmd+Space)

	// Interrupts: the GIC lets the timer's and the keyboard's through, the
	// timer runs, and the CPU unmasks IRQs (off since reset).
	gic.init()
	gic.enable(board.TIMER_IRQ)
	if keyboard.present() { gic.enable(keyboard.irq_id()) }
	timer_start()
	arch.enable_irqs()

	// The idle loop. Yield first: the programs are Ready, and with no regular
	// tick nothing else would ever switch to them. If nobody is Ready, yield
	// returns at once, and idle sleeps until an interrupt.
	for {
		yield()
		arch.wait_for_interrupt()
	}
}




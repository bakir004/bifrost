package kernel

import "base:intrinsics"
import "base:runtime"
import "kernel:arch"
import "kernel:board"
import "kernel:drivers/gic"
import "kernel:drivers/disk"
import "kernel:drivers/keyboard"
import "kernel:drivers/timer"
import "kernel:drivers/uart"

// =============================================================================
// The kernel's layers (each may only use the ones below it):
//
//   kernel/              core: scheduling, time, memory, console, tty
//   kernel/drivers/...   how to operate each device (spec.odin = its contract)
//   kernel/arch/         the ARM64 CPU: system registers, traps, MMU
//   kernel/board/        facts about QEMU's 'virt' machine: addresses, IRQs
// =============================================================================

CRASH_TEST :: #config(CRASH_TEST, false) // make CRASH_TEST=1 to enable

@(export, link_name = "kmain")
kmain :: proc "c" () {
	// 0. The MMU is already on: _start ran mmu_init before calling kmain, and
	//    this code runs on the boot stack at 0x8001_0000..0x8002_0000. (The
	//    kernel is built without strict-align: the compiler may use unaligned
	//    and SIMD accesses anywhere, which fault with the MMU off. mmu_init
	//    only writes aligned u64 table entries, so it's safe to run before.)

	// Time one clear of the 8 MB screen (to the theme's background), now with caches on.
	t0 := timer.micros()
	screen_fill()
	t_on := timer.micros() - t0

	// 1. Create an Odin context. (Normally Odin's startup code does this
	//    before main; we start from assembly, so we do it ourselves.)
	context = runtime.default_context()
	// 2. Say where the free RAM is, and give it to your allocator.
	memory_init()
	// 3. From now on, make/new/append/free/delete use your allocator.
	context.allocator = custom_allocator()

	if !screen_init() {
		uart.puts("no screen (run with -device ramfb)\n")
	}
	print("#foam[MMU on.] Clearing the 8 MB screen took ", t_on, " us.\n")

	// Set to true to check the crash handler: reads an address with no RAM behind it.
	when CRASH_TEST {
		print("crash test: reading address 0xdead0000...\n")
		_ = intrinsics.volatile_load((^u32)(uintptr(0xdead_0000)))
	}

	if !keyboard.init() {
		print("no keyboard (run with -device virtio-keyboard-device)\n")
	}
	if disk.init() {
		print("Disk: ", disk.blocks, " blocks of 4 KB (", disk.blocks * disk.BLOCK_SIZE / (1024 * 1024), " MB)")
		if fs_mount() {
			install_programs() // /bin: the built-in programs, as files
			print(", with a file system (programs in /bin).\n")
		} else {
			print(", no file system yet: run #gold[/bin/format].\n")
		}
	} else {
		print("no disk (run with -device virtio-blk-device)\n")
	}

	tasks_init()                                   // kmain becomes task 0: the console
	clock_slot = task_create("clock", GOLD, clock_task)
	idle_slot  = task_create("idle", MUTED, idle_task)

	gic.init()
	gic.enable(board.TIMER_IRQ)
	if keyboard.present() { gic.enable(keyboard.irq_id()) }
	timer_start()
	arch.enable_irqs()

	draw_status()
	print("Welcome to #iris[Bifrost], the bridge between your programs and the hardware.\n")
	print("Type #gold[help] for a list of commands.\n")
	shells_started := 0

	for {
		wait_for_key() // blocked (not running at all) until a key arrives
		reap_tasks()   // free the memory of tasks that ended meanwhile
		if need_shell {   // at boot, and whenever sh has ended
			hang_up_old_job() // end what the old shell ran in the foreground (tty.odin)
			if shells_started > 0 { print("#muted[(the shell ended: starting a new one)]\n") }
			shells_started += 1
			start_shell()
		}
		// Only touch the keyboard if its interrupt said something arrived.
		// Clear the flag BEFORE draining: a key that arrives while we read
		// sets it again, and the next loop round picks it up.
		if key_pending {
			key_pending = false
			for {
				c, ok := read_char()
				if !ok { break }
				switch {
				case cmd && (c == '=' || c == '+'): screen_zoom(+1) // Cmd + (with or without Shift)
				case cmd && c == '-':               screen_zoom(-1) // Cmd -
				// Scrollback: Shift+Up/Down = one row, Page Up/Down = half a screen.
				case shift && c == KEY_UP_CH:       screen_scroll(+1)
				case shift && c == KEY_DOWN_CH:     screen_scroll(-1)
				case c == KEY_PGUP_CH:              screen_scroll(+text_rows() / 2)
				case c == KEY_PGDN_CH:              screen_scroll(-text_rows() / 2)
				case:                               tty_key(c)
				}
			}
		}
	}
}

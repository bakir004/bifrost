package kernel

import "kernel:arch"
import "kernel:board"
import "kernel:drivers/gic"
import "kernel:drivers/keyboard"
import "kernel:drivers/timer"
import "kernel:drivers/uart"

// The three handlers boot/entry.S jumps to. Their signatures are the
// original's; the bodies wait for the steps that need them.

// Any exception except an svc or an IRQ (and every kernel fault, on the
// crash stack). Never returns.
@(export, link_name = "exception_handler")
exception_handler :: proc "c" (slot: u64, esr: u64, far: u64, elr: u64, sp: uintptr) -> ! {
	// A fault INSIDE this handler comes straight back here (kernel_fault
	// resets sp to the crash stack's top). Report the first crash in full;
	// if we're back a second time, say so with the simplest code there is
	// and stop; from the third time on, just stop.
	crash_depth += 1
	if crash_depth == 2 { uart.puts("\n(the crash handler itself crashed: stopping)\n") }
	if crash_depth >= 2 { for {} }

	// A fresh context, always to serial: whatever output the crashed code
	// was using (later: the screen) may be the thing that's broken.
	context = kernel_context()

	ec := arch.exception_class(esr)
	print("\nCRASH: {}, {}\n", SLOT_KIND[slot % 4], SLOT_FROM[(slot / 4) % 4])
	print("  {}\n", arch.exception_class_name(ec))
	if arch.is_abort(ec) {
		fsc := arch.fault_status(esr)
		print("  {}", arch.fault_status_name(fsc))
		if arch.fault_has_level(fsc) { print(" (at level {})", arch.fault_level(fsc)) }
		print("\n")
		if ec == 0x24 || ec == 0x25 {
			print("  it was a {}\n", "write" if arch.is_write(esr) else "read")
		}
		if n, hit := arch.guard_of(uintptr(far)); hit {
			print("  stack overflow: slot {}'s kernel stack grew into the hole below it\n", n)
		}
	}
	print("  ESR 0x{x}  why\n", esr)
	print("  FAR 0x{x}  the address being accessed (memory faults)\n", far)
	print("  ELR 0x{x}  the instruction that did it\n", elr)
	print("  SP  0x{x}  the stack pointer when it happened\n", sp)
	for {} // stop here
}

// How many times exception_handler has been entered (see above).
crash_depth: int

// The vector table's 16 slots: 4 kinds of exception, from 4 places.
SLOT_KIND := [4]string{"synchronous", "IRQ", "FIQ", "SError"}
SLOT_FROM := [4]string{
	"kernel, on SP_EL0", "kernel, on SP_EL1",
	"user program (64-bit)", "user program (32-bit)",
}

// An svc, with the trap frame at `sp`. Returns the frame to restore.
// No system calls exist yet: go straight back.
@(export, link_name = "sync_handler")
sync_handler :: proc "c" (sp: uintptr) -> uintptr {
	f := (^arch.Trap_Frame)(sp)
	esr := arch.read_esr() // still this exception's: IRQs are masked, nothing else came in
	// From the kernel, only an svc gets here (slot 4 sends faults to the crash
	// handler). From a program (slot 8), it may be a fault: the program's
	// problem, not the kernel's.
	if arch.exception_class(esr) != arch.EC_SVC {
		return user_fault(sp, esr)
	}
	switch f.x[8] { // the syscall number (arch.syscall puts it in x8)
	case SYS_YIELD: // kernel tasks only: programs sleep (or, later, block) instead
		if f.spsr & 0xf == arch.SPSR_EL0T { f.x[0] = SYS_ERROR; return sp }
		next := switch_to(sp, pick_next()) // give the CPU away now, not at the next tick
		arm_timer() // if it yielded to sleep, its wake_at may be the earliest deadline now
		return next
	case SYS_EXIT:
		task_end(current, f.x[0])
		next := switch_to(sp, pick_next()) // it's Dead: someone else
		arm_timer()
		return next
	case SYS_SLEEP:
		return sys_sleep(sp, f.x[0])
	case SYS_SBRK:
		f.x[0] = sys_sbrk(f.x[0])
	case SYS_SPAWN:
		f.x[0] = sys_spawn(f.x[0], f.x[1], f.x[2], f.x[3])
	case SYS_WAIT:
		return sys_wait(sp, f.x[0])
	case SYS_WINDOW_CREATE:
		f.x[0] = sys_window_create(f.x[0], f.x[1], f.x[2], f.x[3], f.x[4])
	case SYS_WINDOW_PRESENT:
		f.x[0] = sys_window_present(f.x[0], f.x[1])
	case SYS_FS_WATCH:
		tasks[current].watches_fs = true
		f.x[0] = fs_generation
	case SYS_WINDOW_SIZE:
		f.x[0] = sys_window_size()
	case SYS_GETPID:
		f.x[0] = tasks[current].pid
	case SYS_NOTIFY:
		f.x[0] = sys_notify(f.x[0])
	case SYS_WAIT_NOTIFY:
		return sys_wait_notify(sp)
	case SYS_SHM_OFFER:
		f.x[0] = sys_shm_offer(f.x[0], f.x[1])
	case SYS_SHM_ACCEPT:
		return sys_shm_accept(sp, f.x[0])
	case SYS_SHM_CLOSE:
		f.x[0] = sys_shm_close(f.x[0])
	case SYS_SHM_CREATE:
		f.x[0] = sys_shm_create(f.x[0])
	case SYS_NEXT_KEY:
		f.x[0] = sys_next_key(f.x[0])
	case SYS_CLOCK:
		f.x[0] = clock_seconds()
	case SYS_READ:
		f.x[0] = sys_file_read(f.x[0], f.x[1], f.x[2])
	case SYS_ARGS:
		f.x[0] = sys_args(f.x[0], f.x[1])
	case SYS_OPEN:
		f.x[0] = sys_open(f.x[0], f.x[1], f.x[2])
	case SYS_CLOSE:
		f.x[0] = sys_close(f.x[0])
	case SYS_READDIR:
		f.x[0] = sys_readdir(f.x[0], f.x[1], f.x[2])
	case SYS_MKDIR:
		f.x[0] = sys_mkdir(f.x[0], f.x[1])
	case SYS_REMOVE:
		f.x[0] = sys_remove(f.x[0], f.x[1])
	case SYS_CHDIR:
		f.x[0] = sys_chdir(f.x[0], f.x[1])
	case SYS_GETCWD:
		f.x[0] = sys_getcwd(f.x[0], f.x[1])
	case SYS_KILL:
		f.x[0] = sys_kill(f.x[0])
	case SYS_POWEROFF:
		sys_poweroff()
	case SYS_DISK_INFO:
		f.x[0] = sys_disk_info(f.x[0])
	case SYS_FORMAT:
		f.x[0] = sys_format()
	case SYS_UPTIME:
		f.x[0] = uptime_ms()
	case SYS_TASKS:
		f.x[0] = sys_tasks(f.x[0], f.x[1])
	case SYS_RELEASE:
		f.x[0] = sys_release(f.x[0], f.x[1])
	case SYS_WRITE:
		f.x[0] = sys_write(f.x[0], f.x[1], f.x[2]) // the result goes back in x0
	case:
		f.x[0] = SYS_ERROR // no such call
	}
	return sp
}

// A program did something it may not: say what, stop it for good, and run
// someone else. The kernel itself is fine: only that program's task is over.
user_fault :: proc "contextless" (sp: uintptr, esr: u64) -> uintptr {
	context = kernel_context()
	f   := (^arch.Trap_Frame)(sp)
	ec  := arch.exception_class(esr)
	t   := tasks[current]
	// A data abort on an address with no page (a translation fault, status
	// 0x04..0x07) may be heap it hasn't touched yet: map it and go back to the
	// SAME instruction, which now works. The program never notices.
	if ec == 0x24 && arch.fault_status(esr) >= 0x04 && arch.fault_status(esr) <= 0x07 {
		if fault_in(t, uintptr(arch.read_far())) { return sp }
	}
	print("\nprogram '{}' (task {}) stopped: {}\n", t.name, current, arch.exception_class_name(ec))
	if arch.is_abort(ec) {
		fsc := arch.fault_status(esr)
		print("  {}", arch.fault_status_name(fsc))
		if arch.fault_has_level(fsc) { print(" (at level {})", arch.fault_level(fsc)) }
		print(", a {} of address 0x{x}\n", "write" if arch.is_write(esr) else "read", arch.read_far())
	}
	print("  at pc 0x{x}, ESR 0x{x}\n", f.elr, esr)
	task_end(current, SYS_ERROR)
	next := switch_to(sp, pick_next()) // it isn't Running any more: someone else gets the CPU
	arm_timer()
	return next
}

// An interrupt, with the trap frame at `sp`. Returns the frame to restore:
// `sp` to carry on with the same task, or another task's frame to switch.
// Runs with IRQs masked: the CPU masks them when it takes the interrupt.
@(export, link_name = "irq_handler")
irq_handler :: proc "c" (sp: uintptr) -> uintptr {
	iar, id, ok := gic.ack() // which interrupt? (the GIC marks it "being handled")
	if !ok { return sp }     // spurious: nothing actually arrived

	next_sp := sp
	switch id {
	case board.TIMER_IRQ:
		timer_irqs += 1
		f := (^arch.Trap_Frame)(sp)
		if f.spsr & 0xf == arch.SPSR_EL0T { el0_irqs += 1; el0_pc = f.elr } // it interrupted a program
		now := timer.now()
		woke := wake_sleepers(now)
		// Switch if the running task's slice is over, or if idle is running and
		// a task just woke: idle never makes anyone wait.
		if now >= slice_end || (current == IDLE && woke) { next_sp = switch_to(sp, pick_next()) }
		arm_timer() // the next deadline: the slice's end or a sleeper, whichever is first
	}

	if keyboard.present() && id == keyboard.irq_id() {
		keyboard.ack_interrupt() // lower the line first: events that arrive meanwhile raise it again
		for ev, ok := keyboard.read(); ok; ev, ok = keyboard.read() { on_key(ev) } // every event waiting
		if tasks[current].state == .Dead { // Cmd+Q closed the task we interrupted: run someone else
			next_sp = switch_to(sp, pick_next())
			arm_timer()
		}
	}

	gic.eoi(iar) // done: the GIC may deliver this interrupt again
	return next_sp
}

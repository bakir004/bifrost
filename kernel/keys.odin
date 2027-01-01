package kernel

import "kernel:arch"
import "kernel:drivers/keyboard"

// =============================================================================
// Keyboard input. The kernel sees EVERY key first: the virtio keyboard
// interrupts, irq_handler reads its events and hands each to on_key, which
// decides where it goes, in this order:
//   1. global shortcuts (Cmd+1..9, Cmd+Arrow moves the focused window,
//      Cmd+Alt+Arrow resizes it, Cmd+Space opens the launcher, Cmd+Q
//      closes the focused program;
//      Alt+F4 later): the kernel's, always
//   2. a focused window: its program gets the key, except Esc, which unfocuses
//   3. nothing focused: the desktop's keys (Tab cycles windows, Esc powers off)
//
// Keys arrive as POSITION codes (Linux numbering): 30 is the key where 'a' is
// on a US keyboard. The tables turn a code into its character.
// =============================================================================

keymap       := "\x00\x1b1234567890-=\b\tqwertyuiop[]\n\x00asdfghjkl;'`\x00\\zxcvbnm,./\x00*\x00 "
keymap_shift := "\x00\x1b!@#$%^&*()_+\b\tQWERTYUIOP{}\n\x00ASDFGHJKL:\"~\x00|ZXCVBNM<>?\x00*\x00 "

shift_held: bool
cmd_held:   bool // either Cmd key (Linux calls it "meta")
alt_held:   bool // either Alt (Option) key

// One key went down, up, or repeated (held down).
on_key :: proc "contextless" (ev: keyboard.Key_Event) {
	context = kernel_context()
	if ev.code == keyboard.KEY_LEFTSHIFT || ev.code == keyboard.KEY_RIGHTSHIFT {
		shift_held = ev.value != keyboard.RELEASED
	}
	if ev.code == keyboard.KEY_LEFTMETA || ev.code == keyboard.KEY_RIGHTMETA {
		cmd_held = ev.value != keyboard.RELEASED
	}
	if ev.code == keyboard.KEY_LEFTALT || ev.code == keyboard.KEY_RIGHTALT {
		alt_held = ev.value != keyboard.RELEASED
	}
	what := "pressed" if ev.value == keyboard.PRESSED else "released" if ev.value == keyboard.RELEASED else "repeat"
	buf: [2]u8
	print("key: {} (code {}) {}\n", key_name(ev.code, buf[:]), ev.code, what)
	pressed := ev.value == keyboard.PRESSED

	// 1. Global shortcuts, whoever has the focus. The whole key is the
	// kernel's (its release too): the program never sees half of it.
	if cmd_held && ev.code >= KEY_1 && ev.code <= KEY_9 {
		// Cmd+1..9: focus the Nth window the taskbar lists (compositor.switch_number).
		if pressed { focus_number(int(ev.code - KEY_1) + 1) }
		return
	}
	if cmd_held && ev.code == KEY_Q {
		// Cmd+Q: close the focused program, and whatever it started (a
		// terminal takes its shell and the shell's program with it).
		if pressed && focused != nil && focused.table != &arch.level1 { kill_family(focused.pid) }
		return
	}
	if cmd_held && ev.code == KEY_SPACE {
		// Cmd+Space: the launcher. Already open: give it the focus back.
		if pressed { open_launcher() }
		return
	}
	if cmd_held && focused != nil {
		dx, dy := arrow(ev.code)
		if dx != 0 || dy != 0 {
			// Cmd+Arrow: move the focused window 40 px (with Shift: 4 px).
			// Cmd+Alt+Arrow: resize it instead (its right and bottom edges).
			// Held down, the key repeats, and so does the move.
			if ev.value != keyboard.RELEASED {
				step := 4 if shift_held else 40
				if alt_held {
					resize_window(focused, dx * step, dy * step)
				} else {
					move_window(focused, dx * step, dy * step)
				}
			}
			return
		}
	}

	// 2. A focused window gets everything else. Esc takes the focus away.
	if focused != nil {
		if ev.code == KEY_ESC {
			if pressed { unfocus() }
			return
		}
		deliver(focused, ev)
		return
	}

	// 3. Nothing focused: the desktop's own keys.
	if ev.code == KEY_TAB && pressed && back != nil {
		raise(back) // the backmost window to the front: pressing it cycles through them
	}
	if ev.code == KEY_ESC && pressed {
		print("Esc: powering off\n")
		arch.system_off() // QEMU is the firmware here: it exits
	}
}

// Queue a key for t's program. If it's fallen KEY_QUEUE keys behind, the new
// key is dropped: a program that never reads can't make the kernel hold more.
deliver :: proc "contextless" (t: ^Task, ev: keyboard.Key_Event) {
	if t.key_tail - t.key_head == KEY_QUEUE { return }
	ch: u8
	if ev.value != keyboard.RELEASED && !cmd_held && int(ev.code) < len(keymap) {
		ch = keymap_shift[ev.code] if shift_held else keymap[ev.code]
	}
	t.keys[t.key_tail % KEY_QUEUE] = {code = ev.code, value = u8(ev.value), char = ch}
	t.key_tail += 1
	// A key is "something changed" too: wake it if it's in wait_notify.
	if t.state == .Listening {
		(^arch.Trap_Frame)(t.sp).x[0] = 0
		t.state = .Ready
	} else {
		t.notified = true
	}
}

KEY_ESC :: 1
KEY_TAB :: 15
KEY_SPACE :: 57
KEY_Q     :: 16
KEY_1   :: 2  // the top row: 1 is code 2, ..., 9 is code 10
KEY_9   :: 10

// A key's name: its character if it has a printable one, else a word.
key_name :: proc "contextless" (code: u16, buf: []u8) -> string {
	switch code {
	case 1:   return "Esc"
	case 14:  return "Backspace"
	case 15:  return "Tab"
	case 28:  return "Enter"
	case 57:  return "Space"
	case keyboard.KEY_LEFTSHIFT, keyboard.KEY_RIGHTSHIFT: return "Shift"
	case keyboard.KEY_LEFTCTRL, keyboard.KEY_RIGHTCTRL:   return "Ctrl"
	case keyboard.KEY_LEFTMETA, keyboard.KEY_RIGHTMETA:   return "Cmd"
	case 56, 100: return "Alt"
	case keyboard.KEY_UP:   return "Up"
	case keyboard.KEY_DOWN: return "Down"
	case 105: return "Left"
	case 106: return "Right"
	}
	if int(code) < len(keymap) {
		c := keymap_shift[code] if shift_held else keymap[code]
		if c > ' ' && c < 0x7f {
			buf[0] = c
			return string(buf[:1])
		}
	}
	return "?"
}

// An arrow key as a direction: (-1, 0) for Left, (0, 1) for Down, ...; (0, 0) if it isn't one.
arrow :: proc "contextless" (code: u16) -> (dx, dy: int) {
	switch code {
	case keyboard.KEY_LEFT:  return -1, 0
	case keyboard.KEY_RIGHT: return 1, 0
	case keyboard.KEY_UP:    return 0, -1
	case keyboard.KEY_DOWN:  return 0, 1
	}
	return 0, 0
}

// Start the launcher program (a list of programs to open), or focus it if
// it's running already. It's the kernel's built-in copy: it works without a disk.
open_launcher :: proc() {
	for t in tasks {
		if t.state != .Dead && t.name == "launcher" {
			if t.window.open { focus(t) }
			return
		}
	}
	if image, ok := find_program("launcher"); ok { elf_program("launcher", image) }
}

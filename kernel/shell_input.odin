package kernel

import "kernel:drivers/keyboard"

// =============================================================================
// Turning key events (positions, pressed/released) into characters. This is
// policy, not hardware: the keyboard layout, what Shift does, and which keys
// are modifiers. The driver only reports which key changed.
// =============================================================================

// Key code -> character, US layout. Index = Linux key code.
keymap       := "\x00\x1b1234567890-=\b\tqwertyuiop[]\n\x00asdfghjkl;'`\x00\\zxcvbnm,./\x00*\x00 "
keymap_shift := "\x00\x1b!@#$%^&*()_+\b\tQWERTYUIOP{}\n\x00ASDFGHJKL:\"~\x00|ZXCVBNM<>?\x00*\x00 "

// Keys with no ASCII character get codes above 0x7f, so they can travel
// through the same `ch` as letters. The shell ignores them.
KEY_UP_CH   :: u8(0x80)
KEY_DOWN_CH :: u8(0x81)
KEY_PGUP_CH :: u8(0x82)
KEY_PGDN_CH :: u8(0x83)

shift: bool // a Shift key is held
cmd:   bool // Cmd (a.k.a. Meta / Super / Windows key) is held
ctrl:  bool // Control is held

CTRL_C :: u8(0x03) // what Ctrl+C produces: ASCII "end of text", as on every terminal

// The next character typed, if there is one. Modifier keys and releases only
// update `shift` / `cmd` and produce no character.
read_char :: proc "contextless" () -> (ch: u8, ok: bool) {
	for {
		ev := keyboard.read() or_return
		switch ev.code {
		case keyboard.KEY_LEFTSHIFT, keyboard.KEY_RIGHTSHIFT:
			shift = ev.value != keyboard.RELEASED
			continue
		case keyboard.KEY_LEFTMETA, keyboard.KEY_RIGHTMETA:
			cmd = ev.value != keyboard.RELEASED
			continue
		case keyboard.KEY_LEFTCTRL, keyboard.KEY_RIGHTCTRL:
			ctrl = ev.value != keyboard.RELEASED
			continue
		}
		if ev.value == keyboard.RELEASED { continue }
		switch ev.code {
		case keyboard.KEY_UP:       return KEY_UP_CH, true
		case keyboard.KEY_DOWN:     return KEY_DOWN_CH, true
		case keyboard.KEY_PAGEUP:   return KEY_PGUP_CH, true
		case keyboard.KEY_PAGEDOWN: return KEY_PGDN_CH, true
		}
		if int(ev.code) >= len(keymap) { continue } // unmapped key
		c := keymap_shift[ev.code] if shift else keymap[ev.code]
		if ctrl && c == 'c' { return CTRL_C, true }
		if c != 0 { return c, true }
	}
}

package keyboard

// virtio-input (virtio spec, "Input Device"). The device writes one of these
// into each buffer of its event queue. Same format as Linux's evdev.
Input_Event :: struct { type: u16, code: u16, value: u32 }

EVENT_QUEUE :: 0 // queue 0: device -> driver events (queue 1 is status, unused)

EV_KEY :: 1 // type: a key changed

// Key event values
RELEASED :: 0
PRESSED  :: 1
REPEAT   :: 2 // held down: the device repeats it

// Key codes are key POSITIONS (Linux numbering), not letters: 30 is the key
// where 'a' is on a US keyboard. The core turns them into characters.
KEY_LEFTCTRL   :: 29
KEY_RIGHTCTRL  :: 97
KEY_LEFTSHIFT  :: 42
KEY_RIGHTSHIFT :: 54
KEY_LEFTALT    :: 56  // Option on a Mac keyboard
KEY_RIGHTALT   :: 100
KEY_UP         :: 103
KEY_PAGEUP     :: 104
KEY_LEFT       :: 105
KEY_RIGHT      :: 106
KEY_DOWN       :: 108
KEY_PAGEDOWN   :: 109
KEY_LEFTMETA   :: 125 // Cmd on a Mac keyboard
KEY_RIGHTMETA  :: 126

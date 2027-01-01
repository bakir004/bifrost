package abi

// =============================================================================
// What the kernel and programs agree on, beyond syscall numbers: the layout of
// data that crosses between them. Both import THIS file, so the two sides
// can't disagree about a struct's size or field order.
// =============================================================================

SCREEN_W :: 2880 // the screen, in pixels (kernel/screen.odin draws it)
SCREEN_H :: 1760

// window_create's flags.
WINDOW_BORDERLESS     :: 1 // no frame: the window's pixels are all there is (it can touch the screen's edges)
WINDOW_HIDE_UNFOCUSED :: 2 // all or nothing: on top while focused, not drawn at all otherwise
WINDOW_FOCUS          :: 4 // take the focus when it opens (a window you just asked for: keys go to it)

// One key event, as next_key() delivers it to the focused program.
Key_Event :: struct {
	code:  u16, // which key: its position (Linux numbering; 30 is where 'a' is on a US keyboard)
	value: u8,  // KEY_RELEASED, KEY_PRESSED or KEY_REPEAT (held down)
	char:  u8,  // the character it types (US layout, Shift applied), or 0 if none
}
#assert(size_of(Key_Event) == 4)

KEY_RELEASED :: 0
KEY_PRESSED  :: 1
KEY_REPEAT   :: 2

// One task, as tasks() reports it.
Task_Info :: struct {
	pid:      u64,
	window:   u32,          // its Cmd+N number; 0 = no window you can switch to (none, or borderless)
	state:    u8,           // STATE_*
	front:    bool,         // its window is the one in front
	name_len: u8,
	focused:  bool,         // its window has the focus: it gets the keys
	name:     [NAME_MAX]u8, // name[:name_len]
}
NAME_MAX :: 32
#assert(size_of(Task_Info) == 48)

STATE_RUNNING  :: 0
STATE_READY    :: 1
STATE_SLEEPING :: 2
STATE_WAITING  :: 3
STATE_ACCEPTING :: 4
STATE_LISTENING :: 5

// =============================================================================
// A terminal's grid: a header, then cols × rows cells, row by row. The
// terminal only draws what's here; whoever owns the grid writes the cells and
// the cursor. (16.1: the grid is in the terminal's own memory; later the same
// layout is shared with a child.)
// =============================================================================
Grid_Header :: struct {
	magic:                  u32, // GRID_MAGIC: "this memory is a grid"; check it before trusting the rest
	version:                u32, // GRID_VERSION: the layout below
	cols, rows:             u32, // the grid's size, set by the terminal (it depends on its font and window)
	cursor_col, cursor_row: u32, // where the cursor is drawn
	// Keys from the terminal to the child: a ring, keys[key_tail:key_head]
	// (indices count up forever; slot = index % GRID_KEYS). Only the terminal
	// moves key_head (after writing the key), only the child moves key_tail
	// (after reading it): no lock needed.
	key_head, key_tail:     u32,
	keys:                   [GRID_KEYS]Key_Event,
	changes:                u32, // bumped by whoever writes the cells or cursor; the terminal redraws when it moved
	_:                      u32,
	renderer:               u64, // the terminal's pid: notify it after a change
	reader:                 u64, // the pid waiting for keys now (the foreground program): the terminal notifies it
	// Scrollback: rows that scrolled off the top, in a ring of history_rows
	// rows right after the cells. history_count counts every row ever saved
	// (row k is in slot k % history_rows); the writer that scrolls saves it.
	history_rows:           u32,
	history_count:          u32,
	foreground:             u64, // the program the shell is running now (0: none, it's at its prompt): Ctrl+C stops it
	// The cells' layout in memory, fixed for the grid's life: every row
	// (cells and scrollback) is `stride` cells long, and there's room for
	// max_rows rows. cols < stride and rows ≤ max_rows are what's SHOWN: a
	// resize changes only those, so nothing moves and no writer can step
	// outside the region. The LAST cell of every row (index stride - 1) is
	// never text: its `char` holds the row's flags (ROW_WRAPPED). It lives in
	// the row so it moves with it (scrolling, the scrollback).
	stride, max_rows:       u32,
}
GRID_KEYS :: 32
#assert(size_of(Grid_Header) == 208)
GRID_MAGIC   :: 0x44_49_52_47 // the bytes 'G' 'R' 'I' 'D' in memory (little-endian)
GRID_VERSION :: 8             // 2: the key ring; 3: changes and renderer; 4: reader; 5: scrollback; 6: foreground; 7: stride, resizable; 8: row flags
// Row flag: the text went past the last column and carried on in the next
// row (a soft wrap), instead of ending with '\n'. The terminal needs it to
// join the pieces back into one line and wrap them again at a new width.
ROW_WRAPPED :: 1

// One character cell: the character and its color. The background is the terminal's.
Cell :: struct {
	char:    u8, // ' ' .. '~' (0 = empty, drawn as nothing)
	r, g, b: u8,
}
#assert(size_of(Cell) == 4)

// What disk_info tells a program about the disk: enough to describe it, nothing
// of its contents (programs never see raw blocks).
Disk_Info :: struct {
	blocks: u64, // the disk's size in 4 KB blocks (0: no disk)
	inodes: u32, // the Bifrost file system on it has this many inodes; 0: it holds none
	_:      u32,
}
#assert(size_of(Disk_Info) == 16)

// The exit code of a program stopped by kill() (Ctrl+C): 128 + 2, as Unix
// shells report a program stopped by SIGINT.
EXIT_KILLED :: 130

package kernel

// =============================================================================
// Colors: the Rosé Pine palette (https://rosepinetheme.com, main variant).
// Every color the kernel draws comes from here, so changing the theme means
// changing this file. All are 0x00RRGGBB, the framebuffer's layout.
//
// The accents also have names for print's markup: "#gold[help]" is the same
// as "#f6c177[help]" (see THEME_NAMES below).
// =============================================================================

BASE    :: u32(0x191724) // the background
SURFACE :: u32(0x1f1d2e) // panels: the status bar
OVERLAY :: u32(0x26233a)
MUTED   :: u32(0x6e6a86) // low-contrast text
SUBTLE  :: u32(0x908caa)
TEXT    :: u32(0xe0def4) // normal text
LOVE    :: u32(0xeb6f92) // red-pink: errors
GOLD    :: u32(0xf6c177) // yellow: commands, warnings, the clock
ROSE    :: u32(0xebbcba) // pale pink: user programs
PINE    :: u32(0x31748f) // deep teal
FOAM    :: u32(0x9ccfd8) // light cyan: information, success
IRIS    :: u32(0xc4a7e7) // lavender: the prompt, the shell

// What things are drawn with.
BG :: BASE
FG :: TEXT
STATUS_BG    :: SURFACE // the status bar
STATUS_DIM   :: SUBTLE  // tasks that aren't running
STATUS_DARK  :: BASE    // text on a colored block (the running task, the os label)
STATUS_LABEL :: IRIS    // the "os" block at the left
CLOCK_BG     :: OVERLAY // the uptime block at the right
CLOCK_FG     :: GOLD

// Colors usable by name in print's markup: "#love[error]".
THEME_NAMES := [?]struct { name: string, color: u32 }{
	{"text", TEXT}, {"muted", MUTED}, {"subtle", SUBTLE},
	{"love", LOVE}, {"gold", GOLD}, {"rose", ROSE},
	{"pine", PINE}, {"foam", FOAM}, {"iris", IRIS},
}

theme_color :: proc "contextless" (name: string) -> (u32, bool) {
	for t in THEME_NAMES { if t.name == name { return t.color, true } }
	return 0, false
}

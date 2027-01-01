package kernel

import "kernel:drivers/ramfb"
import "lib:abi"

// =============================================================================
// The screen: a framebuffer in our own RAM that QEMU shows (ramfb).
//
// The resolution is our choice. This Mac's screen is 1512 x 982 points (949
// below the menu bar) at 2 pixels per point. 2880 x 1760 is 1440 x 880 points:
// a window a little smaller than the screen, with one screen pixel per guest
// pixel: QEMU's window (cocoa) shows 2 guest pixels per point on a Retina
// screen. Measured: the window is 1440 x 912 points (880 + its title bar).
//
// The pixels live in .bss: QEMU reads them by PHYSICAL address, and .bss is
// mapped virtual = physical. 2880 x 1760 x 4 bytes = 20.3 MB, between the
// kernel's code and the kernel heap (the Makefile moved the pool up for it).
// =============================================================================

WIDTH  :: abi.SCREEN_W // 2880
HEIGHT :: abi.SCREEN_H // 1760
BACKGROUND :: 0x00_1e_1e_2e // 0x00RRGGBB

@(align = 4096) framebuffer: [WIDTH * HEIGHT]u32

screen_init :: proc "contextless" () -> bool {
	for &p in framebuffer { p = BACKGROUND }
	return ramfb.init(framebuffer[:], WIDTH, HEIGHT)
}

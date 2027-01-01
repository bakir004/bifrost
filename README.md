# Bifrost

A small operating system for 64-bit ARM, written from scratch in [Odin](https://odin-lang.org).
It runs on QEMU's `virt` machine, directly on an Apple Silicon Mac's CPU through
Apple's Hypervisor framework, or emulated on any other computer.

![Bifrost running in QEMU: the file explorer previewing a note, and the terminal in front of it](docs/screenshot.png)

## What it does

- **A desktop with windows.** Every program that wants a window asks the kernel
  for one and draws its own pixels; the kernel's compositor puts them on a
  2880×1760 screen (QEMU's `ramfb`), each pixel written once with its final
  color, so moving and resizing don't flicker. Windows have a frame that shows
  which one has the keyboard, can be moved and resized from the keyboard, and
  can ask to be shown only while focused.
- **A taskbar** (a borderless window at the top) with the open programs, the
  date and time from the real-time clock, and the uptime. Cmd+1..9 focuses the
  Nth name on it.
- **A launcher** (Cmd+Space) with a search field: typing filters the programs
  by name or by what they do.
- **A terminal and a shell, as two programs.** The terminal owns a grid of
  characters in memory it shares with the shell (shared-memory IPC); the shell
  and whatever it runs write into the grid, the terminal draws it. The shell
  has history (Up/Down), Tab completion, line editing, Ctrl+C, scrollback
  (Shift+Up/Down), and text re-wraps when the window is resized.
- **A file explorer** (`files`): a folder's entries on the left, and the
  highlighted file's text, or the highlighted folder's entries, on the right.
  It updates by itself when anything on the disk changes.
- **A file system (BFFS)** on a 32 MB virtio disk: 4 KB blocks, 2048 inodes,
  folders, files up to ~4 GB through direct, single and double block pointers.
  `ls`, `cat`, `write`, `mkdir`, `rm` are ordinary programs in `/bin`, read
  from the disk when they run. `seed` formats the disk and fills it with a
  realistic home folder to explore.
- **Tasks**: preemptive round-robin multitasking with 50 ms time slices and a
  tickless timer (it fires only when something is due). An idle task halts
  the CPU (`wfi`) when nothing is ready.
- **Memory**:
  - the MMU on, with caches and per-page permissions
  - a page pool (84 MB) and a kernel heap (a first-fit, merging free list
    behind Odin's `make` / `new`)
  - virtually mapped kernel stacks: each task's 16 KB stack sits in its own
    32 KB slot at `0x8000_0000`, with an unmapped hole below it, so an overflow
    faults instead of overwriting anything (and the build refuses stack frames
    big enough to jump a hole)
- **User programs** are ELF files, each in its **own address space** (its own
  page table), all linked at `0x1_0000_0000`. Their heap is demand-paged (a
  page is mapped the first time it's touched) and pages they free go back to
  the pool. A program that crashes or breaks the rules is ended; everything
  else keeps running.
- **System calls** are the only way in: `write`, `read`, `sleep`, `exit`,
  `sbrk`, `release`, `spawn`, `wait`, `kill` (a whole family), `getpid`,
  files (`open`, `close`, `readdir`, `mkdir`, `remove`, `chdir`, `getcwd`,
  ...), windows (`window_create`, `window_present`, `window_size`), keys
  (`next_key`), shared memory (`shm_create`, `shm_offer`, `shm_accept`,
  `shm_close`), wake-ups (`notify`, `wait_notify`, `fs_watch`), `tasks`,
  `uptime`, `clock`, `disk_info`, `format`, `poweroff`.

## Running Bifrost

Bifrost is built for 64-bit ARM, but **you don't need an ARM computer to run
it**. QEMU emulates the whole machine, so it runs on macOS, Linux and Windows,
on Intel/AMD as well as ARM hosts. The only difference is speed:

| Your computer | How QEMU runs Bifrost | Speed |
|---|---|---|
| Apple Silicon Mac (M1 and later) | directly on the CPU, through Apple's Hypervisor framework (`hvf`) | fast |
| Linux on ARM64 | directly on the CPU, through KVM (`kvm`), *untested* | fast |
| **Intel/AMD PC (Linux, Windows), Intel Mac** | **emulated**: QEMU translates every ARM instruction (`tcg`) | slower, but usable |

### Option 1: run a ready-made kernel (just QEMU needed)

The whole OS (kernel, font and every program) is one file, `build/kernel.elf`.
If you have that file, you only need QEMU.

**Install QEMU:**

| System | Command |
|---|---|
| macOS | `brew install qemu` |
| Debian, Ubuntu | `sudo apt install qemu-system-arm qemu-utils` |
| Fedora | `sudo dnf install qemu-system-aarch64 qemu-img` |
| Arch | `sudo pacman -S qemu-system-aarch64 qemu-img` |
| Windows | the installer from [qemu.org/download](https://www.qemu.org/download/#windows) |

**Make a disk** (once; it keeps your files between runs):

```sh
qemu-img create -f raw disk.img 32M
```

**Run it** (in the folder with `kernel.elf` and `disk.img`). This works on
every host, Intel/AMD included:

```sh
qemu-system-aarch64 -machine virt,gic-version=3 -accel tcg -cpu cortex-a72 -m 128M \
  -device ramfb -global virtio-mmio.force-legacy=false -device virtio-keyboard-device \
  -rtc base=localtime \
  -drive file=disk.img,if=none,format=raw,id=disk -device virtio-blk-device,drive=disk \
  -serial stdio -kernel kernel.elf
```

On Windows, write it on one line (without the `\`).

**Faster, on an ARM host:** replace `-accel tcg -cpu cortex-a72` with
`-accel hvf -cpu host` on an Apple Silicon Mac, or `-accel kvm -cpu host` on
ARM64 Linux.

What each part means:

| Option | Why |
|---|---|
| `-machine virt,gic-version=3` | the board Bifrost is written for, with the GICv3 interrupt controller |
| `-accel tcg -cpu cortex-a72` | emulate an ARMv8 CPU (`hvf`/`kvm` + `host` = use the real one) |
| `-m 128M` | the amount of RAM Bifrost expects |
| `-device ramfb` | the screen |
| `-device virtio-keyboard-device` (+ the `-global` before it) | the keyboard, as a modern virtio device |
| `-rtc base=localtime` | the clock on the taskbar shows your local time |
| `-drive ... -device virtio-blk-device` | the disk, `disk.img`, as a virtio block device |
| `-serial stdio` | the kernel's log, in your terminal |
| `-kernel kernel.elf` | QEMU loads the kernel into RAM and starts it: no boot loader needed |

### Option 2: build it from source

You need Odin, Clang, LLD (the LLVM linker), Python 3 and QEMU:

```sh
# macOS
brew install qemu odin llvm lld     # clang comes with Xcode's command line tools

# Debian / Ubuntu (get Odin from https://odin-lang.org/docs/install/)
sudo apt install qemu-system-arm clang lld llvm make python3
```

Then, in the project folder:

```sh
make run              # build everything and boot it (Apple Silicon Mac: uses hvf)
make run ACCEL=tcg    # everywhere else: Intel/AMD hosts, Intel Macs, Linux
make run ACCEL=kvm    # ARM64 Linux
make debug            # boot paused, waiting for a debugger on port 1234
make test             # the host tests for lib/ (on your machine, no QEMU)
make clean            # delete build/ (the disk, build/disk.img, too)
```

The Makefile uses `hvf` by default, which only exists on macOS, so **on any
other computer add `ACCEL=tcg`**, or QEMU won't start. `make run` creates an
empty 32 MB `build/disk.img` the first time.

To debug with lldb: `make debug`, then in another terminal
`lldb build/kernel.elf` and `gdb-remote 1234`.

### Using the window

QEMU opens a window with Bifrost's screen. **Type into that window**; the
terminal you started it from shows the kernel's log (the serial port), but
doesn't take keyboard input.

A first tour:

1. The disk starts empty. In the shell, type `seed` and press `y`: it formats
   the disk and fills it with sample folders and files. (Or `format` for an
   empty file system.) Then `cd /`.
2. Press **Cmd+Space**, type `fi`, press Enter: the file explorer opens. Move
   with Up/Down, open a folder with Enter (`..` at the top goes back up).
3. **Cmd+1** goes back to the terminal (the first name on the taskbar). Change
   something, say `rm /home/user/Documents/todo.md`, and watch the explorer
   update.
4. To stop: `shutdown` (Bifrost powers off and QEMU exits), or close the window.

The screen is 2880×1760 pixels, made for a Retina display; on a smaller
screen QEMU's window is larger than the display (use QEMU's *View* menu to
zoom out).

### If something goes wrong

- **The window stays black (macOS).** QEMU's Cocoa window sometimes doesn't
  show the screen at first. Switch to another console in QEMU's *View* menu and
  back, and it appears.
- **"invalid accelerator hvf"** or **"hvf not supported"**: you're not on an
  Apple Silicon Mac. Use `make run ACCEL=tcg`, or the command from option 1.
- **`ls` says "no file system"**: the disk is empty. Run `format` or `seed`.
- **`tools/focus-qemu.sh` errors on Linux**: it only brings QEMU's window to
  the front on macOS; the error is harmless.
- **It's slow.** On an Intel/AMD host that's emulation, and expected.

### Sharing your own build

After `make`, give people `build/kernel.elf` (about 680 KB) together with the
commands from option 1. For example, attach it to a release on GitHub. Nothing
else is needed: the font and every program are inside the kernel image, and
the kernel copies the programs onto the disk the first time it's formatted.

## Using the shell

```
bf:/> help                  the list of commands
bf:/> seed                  format the disk and fill it with sample files (asks [y]es / [n]o)
bf:/> cd /home/user         folders work as you'd expect...
bf:/home/user> ls           ...folders in purple, files with their sizes
bf:/home/user> cat Documents/todo.md
bf:/home/user> write note.txt remember the milk
bf:/home/user> files .      open the file explorer here (the shell waits: Cmd+Q closes it)
bf:/home/user> ls /bin      the programs: files on the disk
bf:/home/user> /bin/pwd     run one by its path
bf:/home/user> shutdown     turn the machine off (or `quit`: close just this shell and its terminal)
```

Up/Down recall earlier lines, Tab completes names (commands from `/bin`,
the rest from their folder), Left/Right/Home/End edit the line, Ctrl+C stops
the running program, Shift+Up/Down scroll back. A name with a `/` in it runs
that file: `./tool`, `/bin/ls`. The shell runs `/bin/NAME` if it exists;
only `cd` and `quit` are built in, because they change the shell itself.

**Keys that work everywhere** (Cmd is the Mac's Command key; on a PC keyboard,
the Windows key):

| Keys | What they do |
|---|---|
| Cmd+Space | open the launcher (type to search, Up/Down, Enter) |
| Cmd+1 .. Cmd+9 | focus the Nth program on the taskbar |
| Cmd+Q | close the focused program (and everything it started) |
| Esc | unfocus: keys go nowhere until you focus a window |
| Cmd+Arrow | move the focused window (with Shift: in small steps) |
| Cmd+Alt+Arrow | resize it (its right and bottom edges) |

The programs (in `/bin`, each its own ELF file with its own address space):

| Program | What it is |
|---|---|
| `taskbar` | the strip at the top: open programs, the date and time, the uptime |
| `terminal` | a window that draws a character grid it shares with its child, and sends it the keys |
| `shell` | the shell: runs in a terminal, reads lines, starts programs with `spawn` and `wait` |
| `launcher` | Cmd+Space: a search field and the programs to open |
| `files` | the file explorer: a folder on the left, a preview on the right, live updates (`fs_watch`) |
| `ls`, `cat`, `write`, `mkdir`, `rm`, `pwd` | the file commands, through the file system calls |
| `help`, `clear` | the list of commands; empty the screen |
| `format` | puts an empty file system on the disk (asks `[y]es / [n]o` first) |
| `seed` | formats, then makes `/etc`, `/var/log`, `/usr/share` and a home folder with notes, meetings, a budget, recipes, code projects, pictures, music and downloads |
| `shutdown` | powers the machine off |

## The disk

`make run` attaches `build/disk.img` as a virtio disk. `format` puts an empty
Bifrost file system (BFFS, `lib/fs`) on it: block 0 is the superblock (where
everything is), then a bitmap of used inodes, a bitmap of used blocks, the
inode table (64 inodes per block), and the data blocks, the first of which is
the root folder. An inode is a file without its name (type, size, and which
blocks hold its bytes); a folder is a file of (name, inode) entries.

The kernel mounts the disk at boot and copies each program it carries into
`/bin` if it's missing or different, so the disk always has the current
programs. Programs use files through file descriptors; a failed call returns
an error code (`fs.Error`) so the program can say why. Every change to the
disk bumps a counter and wakes the programs that called `fs_watch()`, which is
how the explorer updates by itself.

## How it's organized

```
boot/        assembly: the entry point, exception vectors, MMU and cache
             helpers, a fast copy routine
kernel/      the kernel (Odin)
  arch/      ARM64: page tables, trap frames, exception decoding
  board/     QEMU virt's memory map
  drivers/   gic, timer, uart, virtio, keyboard, disk, ramfb
  main.odin  kmain: the boot sequence
  pages, heap, user, user_elf   memory: the page pool, the kernel heap,
             program address spaces, the ELF loader
  tasks, time, traps, syscalls  tasks, the scheduler, the timer, the
             exception handlers and system calls
  compositor, screen, keys      windows, the framebuffer, global shortcuts
  shm        shared memory between programs
  fs_*, disk_syscalls           the file system: cache, files, folders, /bin
programs/    user programs, each built and linked separately
  std/       their standard library and startup code
lib/         pure packages, shared and tested on the host
  abi/       what the kernel and programs agree on (key events, the grid, ...)
  elf/ fs/ heap/ font/ numfmt/
tests/       host tests for lib/: `make test`
assets/      the pre-rendered font (JetBrains Mono, 24, 26 and 28 px)
docs/        the screenshot, notes
tools/       make-font.py, check-frames.py, focus-qemu.sh
linker.ld    the kernel's memory layout
```

The kernel starts at `0x40080000`. Programs live at virtual address
`0x1_0000_0000`, their window's pixels at +512 MB and shared memory at +768 MB,
each in its own page table, which shares the kernel's mappings (kernel-only)
so the kernel can run while any program's table is active.

**Kernel stacks are virtually mapped**, like a program's memory. Level-1
entry 2 of the kernel's table is a 1 GB *stack area* at `0x8000_0000`, cut
into 32 KB slots: slot *n* belongs to task *n*, so there can be 32768 tasks.
Each slot has a 16 KB stack at the top (the boot stack, `kmain`'s, is slot 0)
and a **hole** below it: 16 KB of addresses with no table entry, so no RAM is
spent on it. The RAM behind a stack is 4 pool pages, mapped into its slot the
first time the slot is used. Every program's table shares the area's tables,
so a system call runs on the program's kernel stack without switching tables.

An overflow walks into the hole and faults instead of overwriting anything;
the fault switches to a separate crash stack (16 KB in `.bss`) and reports
it. After every kernel link, `tools/check-frames.py` fails the build if any
procedure's stack frame is over 16 KB, so no frame can jump over a hole.

### Adding a user program

1. Create `programs/NAME/main.odin` with an exported `program_main`
   (copy `programs/pwd` for a command, `programs/files` for a window).
2. Add `NAME` to `PROGRAMS` in the `Makefile`.
3. Add it to `kernel/user_elf.odin` (a `#load` line and an entry in `PROGRAMS`).
4. For the launcher, add it to `ENTRIES` in `programs/launcher/main.odin`.

### Changing the font

`tools/make-font.py` renders JetBrains Mono into `assets/font-*.bin`. Edit its
sizes or pass another `.ttf` and run it (it needs `pip install pillow`). The
output is kept in the project, so a normal build doesn't need it.

## Credits

- Font: [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono), Copyright 2020
  The JetBrains Mono Project Authors, under the SIL Open Font License 1.1.
- Colors: the [Rosé Pine](https://rosepinetheme.com) palette (terminal,
  explorer) and [Catppuccin](https://catppuccin.com) Mocha (desktop, frames,
  launcher).

## How it was made

This version was rebuilt step by step from an empty folder, with every
decision (what each piece does, where it lives in memory, what calls what)
made first and then written. The log below records each one. The first
version of Bifrost, which this one replaced, is in the git history at commit
`24cd86e`.

### How each step worked

1. **Decide.** Answer the questions the step needs (addresses, sizes, data
   layouts, the order things happen in).
2. **Describe.** Say what to write, in words or pseudocode.
3. **Write exactly that.** If a plan won't work, find out why before changing it.
4. **Run it** in QEMU and check that it does what was planned.
5. **Log the decision** below, in one line, with the reason.

### The steps

Each step ends with something visible you can check.

| # | step | what you'll decide | done when |
|---|---|---|---|
| 0 | build and run | toolchain, the Makefile, QEMU's flags | `make run` starts QEMU |
| 1 | first instruction | where the kernel is loaded, the entry point, extra cores | the CPU halts in our code |
| 2 | serial output | the UART's address, a `putc` | "hello" on the Mac terminal |
| 3 | into Odin | the stack, zeroing `.bss`, the jump to Odin | `kmain` prints |
| 4 | exceptions | the vector table, the trap frame, what a crash shows | a deliberate fault is caught |
| 5 | interrupts | the GIC, the timer, interrupt masking | a tick every N ms |
| 6 | physical memory | the page pool, where it starts and ends | pages allocated and freed |
| 7 | kernel heap | the allocator, where the heap lives | Odin's `make` and `new` work |
| 8 | MMU | the kernel's page tables, memory types, the switch-on | still running with the MMU on |
| 9 | tasks | the task struct, the context switch, the scheduler | two kernel tasks take turns |
| 10 | user mode | EL0, per-task page tables, syscalls | a program calls `write` |
| 11 | loading programs | the ELF loader, where programs are mapped | a program loaded from its ELF runs |
| 12 | screen | ramfb, the framebuffer, a font, the console | text on the QEMU window |
| 13 | keyboard | virtio-input, the terminal, `read` | typed keys reach a program |
| 14 | shell | spawn, wait, exit, the shell as a program | a prompt that runs programs |
| 15 | guards | kernel stack guards, heap limits | an overflow is caught, not silent |
| 16 | disk | virtio-blk, blocks, the DMA rules | a block survives a reboot |
| 17 | file system | the disk layout, inodes, folders, paths | `ls`, `cat`, `write` |
| 18 | programs as files | `/bin`, running by path | `/bin/hello` runs from the disk |

The order can change whenever you want it to.

## Decision log

One line per decision: what was decided, and why.

| step | decision | why |
|---|---|---|
| 0–1 | Start from the original boot assembly (`entry.S`, `cpu.S`) and `linker.ld`, plus only the Odin it needs to link: `mmu_init` copied, `kmain` and the 3 trap handlers as stubs | read the finished boot path first, then trim or rebuild it |
| 1 | Every kernel stack is 16 KB (4 pages), the boot stack included; slots are 32 KB (16 KB hole below each stack) | measured on the original: boot+console peaked at 1.9 KB, the deepest syscall path at 5.8 KB; one size removes the boot-stack special case |
| 1 | Later: kmain becomes the idle task, and the console becomes an ordinary task | idle must always exist, and nothing on the boot stack then needs more than an ordinary stack (Linux does the same) |
| 1 | `mmu_init` returns the boot stack top; `_start` does `mov sp, x0` | the address is written only in Odin, so it can't get out of step with `entry.S` |
| 1 | `trap.odin` asserts every `Trap_Frame` field's offset, not just its size | the struct and `save_frame` must agree byte for byte; a swap of two same-sized fields keeps the size at 800 |
| 2 | Serial output is its own package, `kernel/drivers/uart`, with only `putc` and `puts`; `putc` waits while the PL011's send queue is full | a driver only moves bytes; formatting numbers is a separate question |
| 2 | Number formatting is `lib/numfmt` (`hex`: always 16 digits, `dec`): imports nothing, allocates nothing, the caller gives the buffer; tested on the Mac with `make test` | the driver only moves bytes; `core:fmt` would add ~170 KB and need a context, which the crash path should not depend on |
| 4 | `exception_handler` (now in `kernel/traps.odin`) prints the vector slot (kind + where from), ESR, EC, FAR, ELR and SP in hex over serial, then stops | the first thing to need numbers; hex only, so the crash path stays contextless and tiny |
| 2 | `numfmt.format(buf, template, ..args)` with `{}` (decimal, strings, bools) and `{x}` (16-digit hex) placeholders; the kernel's `print(template, ..args)` formats into a 256-byte stack buffer and sends it over serial | printf-style calls in one line, still contextless and allocation-free, so the crash handler uses it too |
| 2 | `print` hands its text to `context.logger`; `serial_context()` builds a context whose logger writes to the UART. `kmain` and `exception_handler` each set `context = serial_context()` | the context decides where text goes (serial now, the screen later) without changing any caller; the crash handler always forces serial |
| 4 | `tools/check-frames.py` runs at every kernel link: frames ≤ 16 KB (= the hole), else the kernel is deleted and the build fails | with a 16 KB hole there is no margin, so an oversized frame must never reach QEMU |
| 4 | The crash report decodes ESR: exception class in words, fault kind and table level, read or write, and "stack overflow: slot N" when FAR is in a hole | the numbers alone need the ARM manual to read |
| 4 | Kernel FIQ/SError (slots 6, 7) also go through `kernel_fault` (slot in x5) onto the crash stack; a crash inside the crash handler prints one line and stops, a third entry just stops | a bad sp can come with any fatal exception, and a crash path must never loop |
| 5 | GIC (`drivers/gic`) + ARM virtual timer (`drivers/timer`) at 100 Hz; `irq_handler` acks, counts the tick (`time.odin`), re-arms the deadline, EOIs; `kmain` sleeps in `wfi` and prints uptime each second | the first thing the kernel does on its own schedule; `wfi` instead of spinning lets the core sleep |
| 6 | The page pool (`kernel/pages.odin`, copied): RAM from POOL_BASE 0x4140_0000 to the end (108 MB, 27,648 pages) as a free list whose links live inside the free pages; `page_alloc` returns a zeroed page, both calls mask IRQs | O(1) take/give back, costs no memory of its own; zeroing so no page carries old data |
| 7 | Kernel heap: `lib/heap` (copied: first fit, sorted free list, merges on free; 6 host tests) over the fixed range `__kernel_end`..pool start (~19 MB); `kernel/heap.odin` masks IRQs around list edits and implements Odin's allocator; `serial_context` became `kernel_context` (serial logger + heap allocator) | `make`/`append`/maps work in kernel code; the algorithm stays testable on the Mac |
| 9.1 | `arch.kernel_stack(n, alloc)` maps slot n's 4 stack pages from the pool (and a new level-3 table every 64 slots); `alloc` is passed in so arch doesn't import the kernel | the first piece tasks need, with no open decisions |
| 9.2 | `Task` record {name, state, sp} on the heap, in a growing `tasks: [dynamic]^Task`; index = stack slot; `kmain` registers itself as task 0 "idle", already running on slot 0 | no hard limit on tasks (your earlier wish); slot = index keeps the stack lookup trivial |
| 9.3 | `task_create(name, entry)`: maps slot n's stack, writes a never-run trap frame at its top (all 0, `elr` = entry, `spsr` = EL1h with IRQs on), records `sp` = the frame; the task is Ready, not run. `x30` = 0 for now, so returning from `entry` crashes | the first switch to it can then be an ordinary restore_frame + eret |
| 9.4 | Time slice: 5 ticks (50 ms). On the tick that ends a slice, `irq_handler` calls `switch_to(sp, pick_next())`: save the frame `sp` in the current Task, mark it Ready, return the next Ready task's `sp` (round robin in list order) | your choice of 5 ticks; round robin is the only sensible order with two tasks |
| 9.5 | Idle (task 0) is left out of round robin: `pick_next` picks it only when no other task is Ready | idle has nothing to do; giving it slices only takes CPU from tasks that do |
| 9.6 | Task B (slot 2) runs the same `watch_ticks` loop as A; A and B share the CPU in 5-tick turns, idle stays out | round robin with two real tasks |
| 9.7 | `print` masks IRQs (irq_save/irq_restore) while the logger sends the text; formatting stays outside, IRQs on | a scratch test with A and B printing nonstop broke 57 of 11,542 lines; with the mask, 0 of 11,504 |
| 9.8 | Sleeping: `sleep_ms(ms)` sets state Sleeping + wake_tick, ends the slice, waits in wfi; every tick `wake_sleepers` checks all tasks and makes due ones Ready; irq_handler also switches when idle runs and someone woke | your choice: check every task each tick (simple; O(tasks) per tick) |
| 9.9 | `yield()`: `svc` with x8 = SYS_YIELD (0); sync_handler returns `switch_to(sp, pick_next())`. `sleep_ms` yields with IRQs masked from setting Sleeping to the svc, instead of waiting in wfi for the next tick | sleeping takes effect at once instead of up to 10 ms later; one switch path for ticks and yields |
| 9.10 | Sleep times are hardware counter values (`wake_at = timer.now() + ms × freq`); `arm_timer` sets the comparator to the earlier of the next tick and the earliest sleeper, after every timer IRQ and every yield | exact sleeps: sleep_ms(15) now ~16.7 ms instead of 20 (2 ticks); the tick stays for uptime and slices |
| 9.11 | A woken task only becomes Ready and waits for the running task's slice to end (no preemption on wake-up); exception: if idle is running, it switches at once | your choice: wake-ups don't cut into another task's slice; idle's slice is only waiting, so ending it early costs nothing |
| 9.12 | Tickless: no regular tick. The comparator is set to the earlier of `slice_end` (now + 50 ms at each switch; NEVER for idle) and the earliest sleeper; `ticks`, `TICK_HZ`, `slice_left` removed; time is `timer.now()`/`micros()`. Idle yields before each `wfi`, since no tick would switch to newly created tasks | your choice; with A/B sleeping: 5–7 timer interrupts a second instead of 100 |
| 10.1 | `USER_BASE` = 4 GB (level-1 entry 4). `address_space_new` takes a pool page and copies the kernel's level-1 entries 0–2 into it; kmain switches TTBR0 to one with `set_table` and keeps running | syscalls and interrupts run on the program's table, so the kernel must be in it; the copies are pointers to the shared level-2 tables, so later kernel stacks appear in every table |
| 10.2 | `map_page(table, va, flags)` walks levels 1→2→3, makes missing tables from the pool, maps a fresh page and returns its physical address. `USER_CODE` = EL0 read-only + PXN (runs at EL0 only); `USER_DATA` = EL0 read/write + PXN + UXN. A code page at USER_BASE holds `b .` (0x14000000); a stack page sits under `USER_STACK_TOP` = USER_BASE + 1 GB | the kernel fills a page through its physical address (RAM is virtual = physical), so read-only code pages need no writable alias; 6 pool pages: L1, one L2, two L3, two pages |
| 10.3 | `Task.table` (kernel tasks: `&arch.level1`); `task_create_user` builds a frame with `spsr` = EL0t (0x0), `elr` = USER_BASE, `sp_el0` = USER_STACK_TOP; `switch_to` calls `set_table` (TTBR0 + full TLB flush) only when the next task's table differs from `active_table`; `sync_code` after writing code | your choice: flush, no ASIDs; kernel tasks switching among themselves cost no flush. Seen: the timer interrupted `spin` at pc 0x1_0000_0000 at EL0 about 22 times a second |
| 10.4 | `sync_handler` reads ESR: anything that isn't an svc came from a program (slot 4 sends kernel faults to the crash handler), so `user_fault` reports it, marks the task `Dead` and switches away. `user_program(name, words)` builds a test program from hand-written instructions | a program's mistake ends that program, not the kernel; `peek` (read of kernel code) → permission fault at level 2, `mask` (`msr daifset`) → system register access trap. Their pages aren't freed yet (10.6) |
| 10.5 | `kernel/syscalls.odin`: `SYS_WRITE = 1`, `write(fd, buf, len)` as in the original (fd 1 only, at most 4096 bytes, -1 on refusal). `user_range_ok` asks the MMU page by page (`at s1e0r`, via `user_can_read`) whether the PROGRAM could read the buffer; unknown syscall numbers return -1 | the check uses the program's own table and the hardware's rules, so it can't disagree with them; `hello` printed its text, and its write of kernel memory got -1 back ("kernel said no") |
| 10.6 | `exit(code)` = 3. `task_end` marks the task Dead, keeps its exit code, leaves its table first if it's active, and `address_space_free` gives every page and table back (level-1 entries 3–511 only; 0–2 are the kernel's). Faults end tasks the same way (code -1). New tasks reuse the first Dead slot and its `Task` record (`free_slot`, `add_task`, IRQs masked while the list changes); the slot's kernel stack stays mapped and is reused as is | your choice: reuse. The dying task runs on its kernel stack during exit, so that stack can't be freed then; keeping it mapped for the slot's next task means no reaper is needed. Seen: hello took 6 pages, and they were back in the pool by the next round |
| 10.7a | `programs/`: `program.ld` (copied: segments text R X, rodata R, data R W, each page-aligned), `std/start.S` (`_start`: `bl program_main`, then exit(0); `syscall`), a minimal `std` (write, exit) and `hello/main.odin`. The Makefile builds each program on its own, linked at `USER_BASE`, now set only in the Makefile (kernel: `-define`, programs: `--defsym`) | one number for both sides; hello.elf: entry 0x1_0000_0000, a 0x6b0-byte R X segment and a 0x1b-byte R segment (no data segment: no globals). Not loaded by the kernel yet (10.7b) |
| 10.7b | `lib/elf` copied (checks every header field: magic, ARM64, ET_EXEC, segments page-aligned, inside [USER_BASE, USER_LOAD_LIMIT), in order, not W+X, entry in a code segment). `kernel/user_elf.odin`: `load_program` maps each LOAD segment page by page with flags from PF_X/PF_W (`USER_CODE`, `USER_DATA`, new `USER_RO`), copies `filesz`, leaves the rest zero, syncs code pages; a 4-page stack; frees everything on failure. Programs are embedded with `#load`; the kernel build depends on them | the file is untrusted, so the pure checker runs first; hello.elf: 10 pages (L1, L2, 2 L3, text, rodata, 4 stack) plus its kernel stack, all back in the pool after it exits |
| 10.8 | `sleep(ms)` = 2 for programs: `sys_sleep` sets `wake_at` and Sleeping and switches in the same svc (no loop); `ms_to_counts` shared with `sleep_ms`. Yield is kernel-only: from EL0 it returns -1, and std doesn't offer it. A program gets an argument in x0 (`task_create_user`/`elf_program` `arg`). `counter` (globals in .data and .bss) runs twice | your choice: programs sleep, they don't yield. Seen: both copies have `counter` at 0x1_0000_3000 and count separately (1001, 1002, 1003… and 1002, 1004, 1006…) |
| 10.9 | `sbrk(increment)` = 4: the task keeps `heap_start`, `brk`, `heap_mapped`, `heap_max` (set before it's Ready); `sys_sbrk` checks the limit, maps the missing pages with `map_page` in the program's (active) table, `sync_table`, returns the old end. Grow only. Default limit 4 MB (`USER_HEAP_DEFAULT`), never past `USER_LOAD_LIMIT`. Programs use lib/heap unchanged: `std/heap.odin` (copied) gives it `grow = sbrk`, `std.default_context()` makes it the allocator. `task_end` prints the exit code and the pool | the same free-list code as the kernel, only the memory source differs: the kernel's is a fixed range, a program's grows by mapping pages. heaptest: 10000-number array (144 KB), a freed block reused, 3 × 1 MB then refused at the 4 MB limit; its ~770 pages were back in the pool when it exited |
| 10.10 | Demand paging for the heap: `sys_sbrk` only checks the limit and moves `brk`; `fault_in(t, addr)` maps a page if `addr` is in `[heap_start, brk)`. `user_fault` calls it for EL0 translation faults (data abort, status 0x04–0x07) and returns the same frame, so the instruction runs again; `user_range_ok` calls it for unmapped pages before a syscall reads them (an EL1 fault would crash the kernel). `heap_mapped` is gone; `heap_pages`/`heap_peak` count pages | your choice. heaptest: 3 MB of untouched 1 MB blocks + the 144 KB array = 40 pages (was ~770); a write to a fresh page and a write() of an untouched page both work |
| 10.11 | Giving pages back: `release(addr, len)` = 25 (a new number) unmaps the whole pages inside the range, clamped to the heap, and frees them; the range stays heap (touching it again faults in a zeroed page). `unmap_page` + `tlb_flush_page` (`tlbi vaae1is`: the first valid → invalid change, so the TLB must forget it). lib/heap: optional `release` hook, called by `free` for frees of at least a page, from past the header of the free block they merged into (`insert` now returns it); host test added | option b (like madvise DONTNEED): works anywhere in the heap, not only at the top. heaptest: freeing 512 KB gave back 127 pages (the first holds the block header); its heap went 129 pages at most, 9 at the end |
| 10.12 | `spawn(name, len, arg)` = 7 and `wait(pid)` = 8, the original's numbers. Tasks get a never-reused `pid` and their spawner's pid as `parent`; programs are found by name in `PROGRAMS` (user_elf.odin). `wait`: a Dead child → its code at once; a live one → the caller becomes `Waiting`, and `task_end` writes the code into its saved x0 and makes it Ready. A Dead child keeps its slot until reaped (`reaped`, or no parent); a dying parent orphans its children | slots are reused, so a slot number can't name a task for long: pids never repeat. Seen: family waited 300 ms for child 3 (code 30), got child 1's code (10) at once although it had ended earlier, and a second wait and an unknown name were refused |
| 11.1 | A screen: ramfb (driver copied; `board.FW_CFG`), a 2880 × 1760 framebuffer in .bss filled with one color. `POOL_BASE` moved to 0x42C00000 (pool 84 MB) to make room; kernel heap 23 MB. `make run` adds `-device ramfb`, names the window Bifrost and runs `tools/focus-qemu.sh` (copied: focuses it through AeroSpace) | your choice: bigger than 1920 × 1080, a window a little smaller than the screen. QEMU 11's cocoa window shows 2 guest pixels per point, so no zoom-to-fit is needed: measured 1440 × 912 points, focused |
| 12.1 | Windows: `window_create(x, y, w, h)` = 26 maps w × h × 4 bytes of zeroed pages at `USER_WINDOW_BASE` (USER_BASE + 512 MB; heap and segments now end below it) and returns that address; one per program, must fit on screen with its frame. `kernel/compositor.odin`: the newest window is visible (`visible_pid`); the previous one is erased; a 2 px frame in `#f5e0dc` (Mocha rosewater) around it, black inside until its first frame. `syscall` takes a 4th argument (x3) | your choice: newest visible, a thin near-white frame, a position and a size. The program's pixels aren't copied to the screen yet (window_present, 12.2); a dead program's window stays until 12.3 |
| 12.2 | `window_present()` = 27 copies the visible window row by row (`mem_copy_non_overlapping`, w × 4 bytes per row) from the program's `USER_WINDOW_BASE` (its table is active during its syscall) into the framebuffer; returns 1, or 0 if the window isn't the visible one. No pointer checks: the kernel mapped the buffer itself. The window program animates a sliding gradient (draw, present, sleep 16 ms) | explicit present: the program says when a frame is complete. Seen: two screendumps 1 s apart show the gradient moved; one shows a small tear (QEMU read the framebuffer during a copy: ramfb has no vsync) |
| 12.3 | When a program with a window ends, `task_end` calls `window_closed`: if it was visible, its window and frame are erased and the newest window left is shown with its last frame. `compose(t)` copies any task's window through physical addresses looked up in ITS table (`translate`), so the window needn't belong to the running task; `window_present` uses it too (one path). The window program takes n: exit after ~n s, moved and bluer | a newly visible window shows its last frame at once, not black until its next present. Seen: window 2 (newer, visible) ended, its area went back to the desktop, window 0 came back with its frame and animation. Window 2 took ~20 s for "3 s": with `spin` busy, each sleep(16) lasts until a 50 ms slice ends |
| 12.4 | Removed the `spin` test program (10.3); the 10.1/10.2 check's table is freed right after the check | your choice: spin took full 50 ms slices, so every short sleep waited for it. Window 2's 150 frames now take ~5.6 s (was ~20): about 27 frames a second while two windows each draw 1.6 M pixels per frame |
| 13.1 | Keyboard: the virtio and keyboard drivers copied, `board.VIRTIO_*`, `-device virtio-keyboard-device` in `make run`. irq_handler acks the keyboard's interrupt and reads every waiting event; `on_key` (kernel/keys.odin) tracks Shift and prints each key with its name, code and pressed/released/repeat. Every key reaches the kernel, whatever window is visible | your choice: global key input first; delivering keys to the visible window comes later. Tested with QEMU's `sendkey`: a, Shift+A, 1, Enter, Space, Up all reported |
| 13.2 | Esc powers off: `on_key` calls `arch.system_off` (PSCI SYSTEM_OFF via `hvc`, already in cpu.S) when Esc is pressed, and QEMU exits | your choice: a quick way out of `make run`. Tested: only Esc sent, QEMU exited by itself with status 0 |
| 13.3 | kmain cleaned up: memory, screen, keyboard, tasks, two programs (`window`, then `window2`), interrupts, the idle loop. Removed from the kernel: the boot self-tests (pages, heap, kernel stacks, address space), tasks A and B, the hand-written programs peek/hello/mask, and the counter/heaptest/family/window-2 test runs (those programs are still built and spawnable). `window` runs forever; new `window2`: 1100 × 700 at (200, 160), a teal-to-orange gradient sliding down | your choice: boot straight into the desktop. window2 is the newest, so it's the visible one; window is hidden behind it (one visible window) |
| 13.4 | All windows shown, overlapping. Stacking order: a doubly linked list through `Window.above/below`, with `front`/`back`; `push_front` on create, `unlink` on close, `raise` = unlink + push_front (O(1)) then draw it whole. Occlusion: `visible_spans(t, row, x0, x1)` cuts out every window above t (frame included) and returns the spans left; `compose`, the clipped frame (`fill_visible`) and present only write those. Closing: unlink, paint the desktop over its rect, redraw back to front. Tab raises the backmost window | your choice: a linked list, so moving a window to the front shifts nothing. Seen: window2 on top of window, overlap shows only window2, both animate; after Tab, window on top. Closing a window isn't exercised yet (no window program exits now) |
| 13.5 | Keys 1–9 raise window 1–9: each window gets a `number` in the order windows were opened (`next_window_number`, never reused); `raise_number` walks the stacking order from the front | your choice. Seen: 1 raised `window`, 2 raised `window2`, 2 again left it in front |
| 14.1 | Text, drawn by programs: `lib/font` (pure) with `draw_glyph(pixels, width, x, y, ch, color)`, `draw_text` and `blend`. Coordinates are the window's: (0, 0) is its top-left corner, x right, y down; anything outside the window is clipped. JetBrains Mono at 28 px (the original shell's default): `assets/font-28.bin`, the 28 px part (51680 B, 17 × 32 cells) of the original's font.bin, embedded with `#load`. Programs rebuild when lib/ or the font changes. Host test added | your choice: programs own their text; only one size, so each program carries 52 KB instead of 530 KB. Seen: "1"/"2" in each window's corner and two lines of smooth text |
| 14.2 | The task strip is a program, `taskbar`: a full-width window at (2, 2), one text line tall, that redraws the task list 5 times a second. The kernel only reports tasks: `tasks(buf, max)` = 28 writes one `abi.Task_Info` (pid, window number, state, front, name) per live task into the program's buffer, checked writable first (`user_range_ok(..., write = true)`, `user_can_write`). New pure `lib/abi`: the record and the screen size, shared by kernel and programs. (A kernel-drawn strip was written first, then removed.) | your choice: the kernel exposes data, a program draws it. Seen: "window  window2  taskbar"; the front window's task is in rosewater: taskbar at boot (newest), window after pressing 1 |
| 14.3 | Borderless windows: `window_create(x, y, w, h, flags)`, a 5th syscall argument (`start.S` passes x4); `abi.WINDOW_BORDERLESS` sets the window's `frame` to 0 (unknown flags refused). The frame width is per window everywhere: bounds checks, occlusion, drawing, erasing. Bounds checks rewritten so no unsigned sum can wrap. `taskbar` is borderless at (0, 0), the full 2880 px | your choice. Seen: the strip's color reaches x = 0 and x = 2879; other windows keep their frames |
| 14.4 | Window switching moved to Cmd+1..9: `cmd_held` tracks either Cmd (Linux "meta", codes 125/126); plain digits no longer raise windows | your choice: plain digits will be typing once programs get keys. Seen: plain 1 changed nothing, Cmd+1 raised window, Cmd+2 raised window2 |
| 14.5 | Uptime clock in the taskbar's far right: `uptime()` = 29 returns ms since `timer_start` (`boot_count`, `uptime_ms` in time.odin); taskbar formats "up H:MM:SS" itself and right-aligns it (W - PAD - len × CELL_W) | your choice. Seen: "up 0:00:02", then "up 0:00:04" two seconds later |
| 14.6 | Date and time centered in the taskbar: "Wednesday · 30 Dec 2026 · 21:46". The kernel reads the PL031 RTC (`board.RTC`, 0x0901_0000) once in `timer_start` (`boot_clock`); `clock()` = 30 returns boot_clock + uptime in seconds. QEMU runs with `-rtc base=localtime`. taskbar converts seconds to a date itself (`civil_from_days`, Hinnant; weekday from 1970-01-01 = Thursday) and centers it at (W - text_width) / 2. `lib/font`: `tools/make-font.py` re-renders the 28 px font exactly as the original (ASCII part byte-identical) plus '·' as code 127; `next_char` decodes UTF-8 (C2 B7 → '·', other non-ASCII → '?'); `text_width`; a '·' the font data lacks is drawn as '-' (host test) | your choice. Seen: matches the Mac's clock; ink centered at x = 1438.5 of 2880 |
| 14.7 | A second font size: `lib/font` has `Font{cell_w, cell_h, glyphs}`, `regular` (28 px, 17 × 32) and `small` (24 px, 14 × 28, `assets/font-24.bin`); draw_glyph/draw_text/text_width are overloads: with a `^Font` first, or without (regular), so old calls are unchanged. `tools/make-font.py` renders both (28 px unchanged; 24 px ASCII identical to the original's). The taskbar's date uses `small`, centered both ways | your choice. Seen: date ink 1224..1655, centered at 1439.5 |
| 14.8 | All taskbar text in the small font: names, date and uptime at the same `TEXT_Y` (centered in the strip); the uptime is right-aligned with `text_width(&font.small, …)`. Gaps (PAD) stay as they were | your choice. Seen: one size across the strip; date/uptime ink rows 11..32, names 10..28 (tall letters vs digits) |
| 14.9 | Taskbar 48 px tall (was 40), all its text in a new 26 px size: `font.medium` (16 × 30, `assets/font-26.bin`, from the same script), centered at `TEXT_Y` = (48 − 30) / 2 | your choice: between the 24 and 28 px sizes. Seen: strip ends at row 47; all text on rows 13–37; date centered at x = 1439 |
| 15.1 | Focus and keyboard input. `focused: ^Task` (compositor) is separate from the stacking order: focus(t) brings t to the front and gives it the keys; Esc (while something is focused) unfocuses: nothing moves on screen, keys stop. New windows go to the front unfocused. `WINDOW_HIDE_UNFOCUSED` (all or nothing): `shown(t)` = not flagged or focused; hidden windows aren't drawn and cover nothing; losing the focus `erase`s it (desktop + redraw back to front; window_closed uses the same). Keys: on_key routes 1) global shortcuts (Cmd+1..9 = focus N, the whole key incl. release; Alt+F4 later) 2) the focused task: a 32-key ring per task (dropped when full), with the character filled in (US map, Shift; none with Cmd) 3) nothing focused: Tab cycles, Esc powers off. `next_key(ev)` = 31, never waits. `abi.Key_Event` (4 B), `Task_Info.focused`; taskbar highlights the focused task; std `next_key`, `type_into`. window2 is all-or-nothing; both windows show what was typed | your choice. Bug found: `return ev, syscall(...)` copied ev before the kernel filled it. Seen: window2 hidden until Cmd+2, gone again after Esc; "hi" in window2, "ac" in window (a, Shift+B, Backspace, c); x with nothing focused reached no one; QEMU exited only on the 3rd Esc |
| 15.2 | `console` program (window 4, at (160, 900), 1300 × 760): Mocha mantle background, green `bf> ` prompt, text, rosewater underline cursor. Typing appends, Backspace stops at the prompt, Enter stores the line (64-line ring) and starts a new prompt. Lines wrap at 74 columns; drawing starts at the top and, past 22 rows, the oldest rows scroll off. Redraws only when a key changed something | your choice: nothing runs the lines yet. Seen: an 88-character line wrapped onto a second row; Backspace couldn't eat the prompt; after 30 Enters the newest prompt is on the last row |
| 16.1 | The terminal: a window that only draws a grid of cells. `lib:abi` has `Grid_Header{cols, rows, cursor_col, cursor_row}` (16 B) and `Cell{char, r, g, b}` (4 B); cells follow the header row by row. Regular font, PAD 8, window (160, 900) 1376 × 784 = 80 × 24 cells; a partial cell at the edge stays empty. 16.1 keeps the grid in the program's own memory, fills it with test text and draws once. `console` removed | your choice: a shared grid (not pipes), 4 bytes per cell, the cursor sent as extra info. Seen: each test cell has its color, (79, 0) and (79, 23) are the last column and row, the cursor underline is in cell (4, 3) |
| 16.2 | General shared memory: `shm_create(size)` = 32 maps zeroed pages for `size` bytes (the caller computes it; rounded up to pages) at the task's next free spot in its IPC area, `USER_IPC_BASE` = USER_BASE + 768 MB up to + 896 MB (`Task.ipc_next`). Freed with the address space. The terminal's grid now lives there | your choice: one general call for any IPC, a reserved area for it. Seen: "terminal: grid at 0x1_3000_0000, 7696 bytes"; its window is pixel-for-pixel the same as 16.1 |
| 16.3a | Shared regions are counted: `Shm_Region{pages, refs}` (kernel heap) and per task `shm: [8]Shm_Map{region, addr}`. `shm_create` makes one with refs 1; `shm_close(addr)` = 33 unmaps it and drops refs; at 0 the pages go back to the pool. `task_end` closes all of a task's regions BEFORE `address_space_free`, so shared pages are never freed with a table. `Grid_Header` starts with `magic` ("GRID") and `version` (1), 24 B | your choice: sibling-style sharing with a count (parent-child is a special case), magic + version so a receiver can check the memory. Seen with `shmtest`: A (3 pages) closed and freed, closing again refused, touching A afterwards faulted, and B (still open) was freed when the task ended |
| 16.3b | Handshake: `shm_offer(addr, pid)` = 34 and `shm_accept(from)` = 35 (0 = anyone). An offer waits in the receiver's `offers` list (4) and holds a use of the region, so it survives the offerer closing or ending; if the receiver is already in shm_accept (new state `Accepting`) it gets the region at once. Accept maps the same physical pages (`map_existing_page`) at the receiver's next free spot, refs + 1. Ending returns unaccepted offers and wakes anyone accepting from it with -1; accepting from a pid that doesn't exist fails at once | your choice: sharing with an existing pid through a handshake, mapped at the receiver's own next spot. Seen with shmsend/shmrecv: R2 offered before the receiver ran and R1 offered while it was blocked both arrived, at 0x1_3000_0000 and 0x1_3000_1000 (not the sender's addresses); the receiver's reply was read by the sender; each region was freed only when its last user closed it |
| 16.3c | The terminal is a pure renderer: it spawns `gridtest` with its own pid (`getpid()` = 36) as the argument, offers it the grid, and loops `wait_notify(); draw; present`. The child accepts from that pid, checks magic and version, writes cells and the cursor, and calls `notify(terminal)` = 37 after each change. `wait_notify()` = 38 blocks in the new state `Listening`; a notify that comes first is remembered (`Task.notified`), several count as one | your choice: getpid, the child triggers the redraw. Seen: gridtest found an 80 × 24 grid at its own 0x1_3000_0000 from pid 4; its text shows in its colors; between two dumps 2 s apart only row 3 (the ticking counter) changed |
| 16.5 | Keys reach the child through the terminal: a key delivered to a task also wakes it from `wait_notify` (or sets `notified`). The terminal, as the focused window, drains `next_key` and writes each event into a key ring in the grid header (`key_head`/`key_tail` + 32 `Key_Event`s, release/acquire atomics; header 160 B, `GRID_VERSION` 2), then `notify(child)`. gridtest reads the ring, echoes into the cells, moves the cursor, notifies back | your choice: the focused terminal reroutes keys to its child. Seen: "h" before focusing reached no one; after Cmd+4, "hi there" + Backspace + Enter + "ok" gave "hi ther" on row 3 and "ok" on row 4, cursor at (2, 4) |
| 16.5b | The terminal redraws only when the grid changed: whoever writes cells or the cursor bumps `changes` in the header (release store) before notifying; the terminal keeps the value it last drew and skips drawing when it's the same (a wake-up just to forward keys) | one redraw per change instead of one per wake-up |
| 16.6 | `std.write` goes into the terminal automatically: `spawn(name, len, arg, share)` can map one of the caller's regions into the child before it first runs (address in the child's x1; `_start` stores it in `std_stdio`). If that region is a grid (magic, version 3), `write` calls `term_write`: `\n`, `\b` (steps back, across a wrapped row too, and clears the cell), printable characters in `text_color`, wrap at the last column, scroll up one row when the rows run out, then `changes` + `notify(header.renderer)`. `std.spawn` passes our grid on by default (children inherit it, like stdout); `spawn_sharing` names a region. Grid header v3: `changes`, `renderer` (176 B) | your choice: automatic write. A std global, not Odin's context: where output goes is fixed for the whole process, and most std procs and program mains have no context |
| 16.7 | The shell (replaces gridtest): the terminal spawns it sharing the grid. It keeps the typed line in its own memory (128 B), echoes with std.write, Enter runs `NAME [NUMBER]`: built-ins `help`, `clear`, otherwise `spawn` (inheriting the grid) + `wait`, "[name exited with N]" for non-zero codes | Seen: help, hellx + Backspace + o ran hello, "unknown command: nope", counter 1 printed 4 lines into the terminal; 88 a's wrapped (80 + 12), 13 Backspaces crossed back to the first row, 21 prompts scrolled the grid by one row, cursor (4, 23) |
| 16.8 | Block cursor: the terminal fills the cursor's whole cell with rosewater and draws the character under it (if any) in the background color, so it reads inverted; a cursor outside the grid isn't drawn | your choice: a fat cursor with contrast. Seen: the cell after "bf> hello" is solid f5e0dc. The inverted-character case isn't reachable from the shell yet (its cursor always sits after the text) |
| 16.9 | Shell line editing: Left/Right/Home/End move `pos` in the line; typing inserts at pos, Backspace/Delete remove before/at it. Each change rewrites the line from its start (remembered after the prompt), blanks leftovers, and `std.term_move` (new) puts the cursor at pos, wrapping like the text. If rewriting scrolled the grid, the start row moves up by as much. Up/Down browse a 32-line history ring (no empty lines, no repeat of the last), keeping the line being typed as a draft | your choice. Seen: helo + Left + l = hello with the inverted o under the cursor, ran; Up Up = hello, Down = nope, Home + Delete = ope; an 85-char line on the last row wrapped and scrolled, and Home + X + Right + Y still edited its start (XaYa…) |
| 17.1 | Disk driver: virtio-blk copied from the original (`kernel/drivers/disk`). It moves one 4 KB block (8 sectors) per request and polls for the answer instead of waiting for the interrupt. Buffers must be identity-mapped RAM (globals, heap, pool), never a kernel stack, because the device uses physical addresses. `make run` gives QEMU a 32 MB `build/disk.img` | a request takes microseconds on QEMU, and the file system can't continue without the data anyway | read "hello from the mac" from block 1 (written with dd), wrote "written by bifrost" to block 2 (checked with xxd), and block 8192 (past the end) was refused |
| 17.2 | `lib/fs` copied from the original: BFFS's on-disk layout (superblock, inode bitmap, block bitmap, inode table of 64-byte inodes, data), the format math, the pointer path (file block -> direct / single / double), names and error codes. Pure math, no disk access, so the format program, the kernel and the host tests share it | one definition of the disk format, tested on the Mac | 4 host tests: the 32 MB layout, formatting a small disk, pointer-path boundaries, names; 17 of 17 pass |
| 17.3 | `format` program (copied from the original) plus three raw-disk syscalls: 13 disk_size, 14 disk_read, 15 disk_write (whole 4 KB blocks, copied through a kernel `bounce` buffer because the disk needs physical addresses). It asks "[y]es / [n]o" with the new `std.read_key` (one key press from the terminal ring, no Enter) | format is an ordinary program, like mkfs; the file system math stays in lib/fs | on an empty disk: format, y wrote 36 blocks; block 0 = "BFFS" with the 32 MB layout, inode bitmap 0b11 (inodes 0 and 1), block bitmap blocks 0..35 used (and every bit past 8192), inode 1 = a folder, size 128, block 35; block 35 = "." and ".." -> 1. A second format saw the file system and n left it alone |
| 17.3b | Grid header v4: `reader`, the pid waiting for keys right now. `std.wait_keys` writes it before sleeping; the terminal notifies the reader and falls back to its child (the shell) if the reader has ended | the terminal notified only its child, but while the shell runs `format` the shell sleeps in wait, so format never woke up | format got its y/n; after format exited, help typed into the shell still worked |
| 17.3c | No raw disk access for programs: syscalls 13-15 (disk_size, disk_read, disk_write) replaced by 13 `disk_info(info)` (size, plus the inode count if it holds BFFS, else 0) and 14 `format()`: the KERNEL writes the empty file system with lib/fs. The format program now only describes, asks y/n and calls format | your choice (option A): any program could read or overwrite any block, going around the file system; formatting is the only thing that needs whole blocks, and lib/fs already computes them | format + n on an empty disk left all 32 MB zero; format + y wrote the same blocks as 17.3 (BFFS superblock, inode 1 a folder at block 35, "." and ".."); a second format saw 2048 inodes |
| 17.4 | Mount and block cache. `fs_cache.odin` copied from the original: 16 block slots in .bss (virtual = physical, for DMA), reused least-recently-used, write-through (`bwrite` writes to the disk at once). `fs.odin`: `fs_mount` reads block 0 through the cache, checks the superblock fits the disk, and keeps it in `fs_sb`. Mounted at boot and again at the end of `format()` (which writes around the cache, so mounting drops it). Added hit/miss counters | a path lookup or a small read touches the same few blocks over and over; write-through means the disk is never behind the cache, so a crash loses at most the call in progress | formatted disk: "fs: mounted: 8192 blocks, 2048 inodes, data from block 35"; block 0 read twice = same slot, 1 miss then hits; after 17 other blocks it had been pushed out (19 misses) and read back intact; empty disk: "no Bifrost file system (run format)", then format + y: mounted |
| 17.5+17.6 | `fs_files.odin` copied from the original: the bitmaps (`take_bit` finds and sets a 0 bit, skipping full bytes; `alloc_block` also zeroes the new block on disk; `free_block`, `alloc_inode`, `free_inode`), inodes (`read_inode`/`write_inode` at table block + n/64, offset (n%64)*64), `block_of` (file block -> disk block via `fs.pointer_path`, allocating missing data and pointer blocks when writing), `file_read` (holes read as zeros), `file_write` (read-modify-write per block, inode written back even after an error), `file_truncate`, `fs_free_counts`. Every block number read from disk is checked with `data_block_ok` before it is followed | the same code as the original; a damaged disk must not send the kernel into the bitmaps or off the disk | one file with text at 0 (direct, block 36), 100 KB (single: pointer 37, data 38) and 5 MB (double: 39, 40, data 41): exactly 6 blocks and 1 inode taken, size 5242887; all three read back from a fresh copy of the inode; 8 bytes at 50 KB (a hole) read as zeros; after truncate + free, the free counts and blocks 0..34 were byte-identical to before |
| 17.7 | Folders and paths (`fs_dirs.odin`, copied): a folder is a file of 64-byte entries; `dir_lookup`, `dir_add` (first free slot or the end), `resolve` (from / or the task's current folder; "." and ".." are real entries), `resolve_parent`, `fs_create` (inode written before the entry names it), `fs_mkdir` (".", "..", links), `fs_remove` (entry cleared first; refuses a non-empty folder or an open file), `dir_next` for readdir, `dir_name_of` for getcwd | the original's design; the write orders leak space on a crash instead of leaving a name pointing at garbage | through the programs below |
| 17.8 | File syscalls (`fs_syscalls.odin`, adapted): 6 read, 16 open (flags WRITE/CREATE/TRUNCATE/APPEND), 17 close, and write(fd >= 4) on files. Each task has 16 open-file slots (inode, offset, writable, folder); fds are indexes into the CALLER's table. Errors come back as -fs.Error | a program names files by path and fd, never by inode or block | write/cat of docs/notes; cat of a missing file: "not found" |
| 17.9 | Folder syscalls: 18 readdir (one fs.Dir_Info per call: name, type, size), 19 mkdir, 20 remove, 23 chdir, 24 getcwd (walks ".." up and finds each name in the parent). Each task has a current folder (`cwd`), inherited at spawn | cd must be per task: a child starts where its parent is | nested mkdir a a/b, cd a/b, pwd = /a/b; rm of a non-empty folder refused |
| 17.10 | Commands are programs: help, clear, pwd, ls, cat, write, mkdir, rm (plus format, hello, counter, ...). `spawn` now takes a command line: the first word is a path (a FILE, read whole into the kernel heap, loaded, freed) or a bare built-in name; the rest are the arguments, kept in the task (200 bytes) and fetched with the new 12 `args()` syscall. std got open/close/read/fwrite/readdir/mkdir/remove/chdir/getcwd/args (`std/fs.odin`). counter reads its number from args | your choice: each command its own program using syscalls, the Unix way; arguments as a string the kernel copies, not pointers into the parent's memory | ls /bin listed all 22; every command above worked from the shell |
| 17.11 | /bin and the shell. At every mount (boot, and after format) the kernel copies each built-in program to /bin/NAME unless the file already has exactly those bytes. The shell runs a line as: 1. /bin/NAME if it exists (checked first), 2. the built-in cd, 3. a path, or the kernel's built-in copy (so format works on a blank disk). The prompt shows the current folder. Tab completes the word at the cursor: the first word from /bin, others from their folder; one match is finished ('/' for a folder), several add their common start or are listed | your choice: /bin first, before anything else | after a reboot the file was still there; ca<Tab> -> cat, do<Tab> -> docs/, n<Tab> -> notes, c<Tab> listed counter child clear cat; cd /bin then ./hello ran the file; on a blank disk ls said "no file system (run format)", format + y installed 22 programs and everything worked |
| 17.12 | Scrollback (grid header v5: `history_rows`, `history_count`). The shared region holds a 500-row ring after the cells; std's `scroll` copies the top row into it before moving rows up. The terminal keeps `back` (rows scrolled back): Shift+Up/Down change it and are never passed to the child; any typed key jumps back to the live grid. It draws list row saved - back + r (saved rows, then live rows), labels "[N of M rows back]" top right, and draws the cursor only if its row is in view | you suggested the shell; it has to be the terminal (plus whoever scrolls), because the shell never sees a program's output: cat writes into the grid directly while the shell sleeps in wait | 3 x ls /bin pushed 46 rows off; Shift+Up 5 and 45 showed older rows with the label, the count stopped at 46; Shift+Down 10 -> 35 back; typing x jumped to the live grid with x at the prompt |
| 17.13 | `shutdown` program and syscall 11 `poweroff()`: the kernel logs who asked, then PSCI SYSTEM_OFF (QEMU exits). Nothing to flush first: the block cache is write-through | a clean way to stop from inside the OS; the disk is always up to date | wrote a file, ran shutdown: QEMU exited by itself ("poweroff: asked by shutdown"); booted again and cat showed the file |
| 17.14 | `quit`, built into the shell: it exits. The kernel now pokes a parent when its child ends, unless the parent is in wait() for it: a Listening parent becomes Ready, another gets `notified` (like Unix SIGCHLD). The terminal checks on every wake-up whether its shell is still in the task list, and ends if not, which closes its window and frees the grid | the terminal exists only to show its shell; without the poke it would sleep forever in wait_notify | hello still ran; quit: the log shows shell, then the grid region (41 pages) freed, then terminal ended; the window and both taskbar names were gone |
| 17.15 | Ctrl+C. New syscall 9 `kill(pid)`: ends the task with `abi.EXIT_KILLED` (130), allowed only on the caller's descendants (walks the target's parent chain), never on itself. Grid header v6 adds `foreground`: the shell writes the pid it is waiting for and clears it after wait. The terminal tracks Ctrl; Ctrl+C with a foreground program kills it and is not passed on; at the prompt it goes to the shell, which prints ^C and starts a fresh line. The shell reports "^C [NAME stopped]" | the terminal sees the keys but only the shell knows what it started; descendants-only means no program can stop an unrelated one | counter 5 stopped after 3 steps (code 0x82 = 130 in the log); format stopped at its y/n question without touching the disk; abc + Ctrl+C gave a new prompt; hello still ran after |
| 17.16 | kill ends the whole family: it collects the target and every descendant (breadth first, up to 64) before ending any of them, then ends them newest first, children before parents | your choice: Ctrl+C on a program that started others must not leave them running; task_end cuts children loose, so the tree is walked first | a temporary spawner (started counter 9 and waited): Ctrl+C ended counter, then spawner, both with code 130; hello ran after. spawner removed |
| 18.1 | Moving windows: Cmd+Arrow moves the focused window 40 px (Cmd+Shift+Arrow: 4 px), in the kernel's key handler before delivery; held keys repeat. `move_window` stops at the screen's edges (frame included), paints the old place with the desktop and redraws every window back to front. The program isn't told | position belongs to the compositor: the program's pixels don't change | the terminal moved to exactly (260, 700) after 5 up, 3 right, 5 fine left; 40 downs stopped at the bottom edge (y 974) |
| 18.2 | Resizing: Cmd+Alt+Arrow moves the right/bottom edge (at least 160×100, at most to the screen edge). Bigger: the kernel maps the missing pages first (`mapped` only grows). Then it pokes the program (`poke`: wake from wait_notify or set notified); the program calls the new 39 `window_size()` and draws at that size. `window_present(w, h)` now says what size the frame was drawn at, and compose reads rows of that width, clipping or padding with the desktop until a frame of the new size arrives. std: `window_size()` returns the pixels and size; window/window2 ask every frame | size shapes the content, so the program must redraw (X11 ConfigureNotify, Wayland configure, SIGWINCH) | window 1 shrunk to 1200×680 (frame at x 1840) and grew to 2400×1378 (stopped at the bottom edge, y 1758), redrawn by its program at each size |
| 18.3 | Terminal resize. Grid header v7: `stride` and `max_rows`, fixed for the grid's life: rows are always stride (168) cells long, room for 54 rows, so a resize only changes cols/rows (no copying, and no writer can step outside the region). std writes and scrolls with the stride and clamps a cursor a resize left outside. The terminal, on a new window size: new cols/rows, pushes top rows into the scrollback if the cursor's row no longer fits, clears rows newly shown, notifies the foreground program (SIGWINCH) | fixed stride = memory safety with no locks; hidden columns travel with their line | shrunk to ~61×14: long lines cut at the edge, new text wrapped at 61; grown wide and tall: the hidden ends of old lines reappeared, ls /bin filled the window |
| 18.4 | Launcher. At boot only the taskbar and the terminal start; the terminal opens in the middle of the screen (same 1376×784). Cmd+Space (kernel shortcut) starts the `launcher` program from the kernel's built-in copy, or focuses it if it's already open. It lists shell (opens a terminal), window and window2; Up/Down choose, Enter spawns the choice and the launcher exits. New window flag `WINDOW_FOCUS`: a window asks to take the focus when it opens (terminal, window, window2, launcher use it). The kernel now pokes a window when it loses the focus, so the launcher closes on Esc or Cmd+N without opening anything | the window you just asked for should get the keys; a launcher that lost the focus has no reason to stay | boot: only taskbar + centered terminal; Cmd+Space twice: one launcher; Down+Enter: window opened focused, launcher gone; Cmd+Space + Esc: launcher gone, nothing opened; Down Down Enter: window2 opened and shown |
| 18.5 | Cmd+Q closes the focused program and everything it started (`kill_family`, the code behind kill(), now shared), with exit code 130. Kernel tasks can't be closed. If the closed task was the one the keyboard interrupt stopped, the IRQ handler switches to another task before returning | the same family rule as Ctrl+C: closing a terminal must not leave its shell and the shell's program running unseen | window from the launcher: Cmd+Q ended it (130); terminal running counter 9: Cmd+Q ended counter, shell, terminal in that order; a new shell from the launcher worked after |
| 18.6 | When the focused window closes (exit, crash, Cmd+Q, Ctrl+C), the focus moves to the front-most remaining window that has a frame (borderless ones, the taskbar, are skipped). The terminal already takes the focus at boot (`WINDOW_FOCUS`, 18.4), so typing works right away | keys shouldn't fall into nothing after a close; the taskbar isn't something you type into | boot: typed pwd with no Cmd+N and it ran; opened window, Cmd+Q, typed hello with no Cmd+N: it ran in the terminal |
| 18.7 | The frame shows the focus: rosewater (f5e0dc) on the focused window, surface2 (585b70) on every other. `draw_frame` split out of `draw_window`; a focus change or Esc redraws the old window's frame dim (hide_unfocused windows are erased as before) | you should see where your keys go | window opened: its frame light; Cmd+2: terminal light, window dim; Esc: both dim |
| 18.8 | The taskbar lists only tasks you can switch to: those with a window, minus the taskbar itself. A shell and whatever it runs show as their terminal. The kernel's `tasks()` still reports everything; the filter is the taskbar's choice | the strip is a switcher, not a process list | with counter 9 running in the terminal and the launcher open, the strip read only "terminal launcher" |
| 18.9 | Only core programs ship: taskbar, terminal, shell, launcher, window, window2, help, clear, pwd, ls, cat, write, mkdir, rm, format, shutdown. The test programs (hello, counter, heaptest, child, family, shmtest, shmsend, shmrecv) are no longer built or carried by the kernel; their sources stay in programs/. `install_programs` deletes a `RETIRED` list from /bin so older disks lose them too. The terminal, prompt and `ls` use Rosé Pine: base 191724, text e0def4, rose cursor, foam prompt, iris path and folders | your choice | an old disk that had them (plus an earlier spawner) now lists only the core 16 in /bin; help no longer mentions them |
| 18.10 | Resizing the terminal reflows the text. Every row in memory is one cell longer (stride = MAX_COLS + 1): that last cell holds the row's flags, and `term_write` sets `ROW_WRAPPED` when text runs past the last column and clears it at `\n` (grid v8). On a resize the terminal joins wrapped rows back into lines (scrollback and screen), cuts them again at the new width, keeps the cursor at the same place in its line, puts the newest rows on screen and the rest in the scrollback. The shell, woken with a new size, works out its line's start again as `pos` cells before the cursor. Also: the shell's message buffer fits the longest name (it cut off the `\n` before) | your choice: text shouldn't stay cut off at the old width; the flag lives in the row so scrolling carries it with no extra bookkeeping | help and a 120-character typed line rewrapped when narrowed and joined again when widened; typing at the end and Home+typing after the shrink landed in the right places |
| 18.11 | `files`, a file explorer, replaces window and window2 (deleted; added to `RETIRED` so /bin loses them). Almost full screen under the taskbar. Left: the current folder's entries from readdir, `.` and `..` included, folders in iris with a `/`; Up/Down move the highlight (the list scrolls to keep it visible), Enter on a folder `chdir`s into it and starts at the top. Right: the highlighted file's name, size and text, wrapped like the terminal (`\n` new row, full row continues, tab to a multiple of 4), cut at the bottom; a file with a 0 byte shows "(binary: not shown)". It reads at most 32 KB, more than any row count can show. The launcher lists shell and files | your design; the same syscalls as ls and cat, so the explorer needs nothing new from the kernel | /: . .. bin/ kept notes.txt; kept previewed "saved"; notes.txt wrapped after narrowing with Cmd+Alt+Left; Enter on bin/ showed /bin with the 16 programs, files previewed as binary; Enter on .. returned to / |
| 18.12 | `files [PATH]` starts in PATH (relative to the shell's folder, which a spawned program inherits), or / with no argument; a bad path prints the error in the terminal and exits 1. Cmd+N now means the Nth name on the taskbar: the kernel numbers "switchable" tasks (a window with a frame: borderless ones like the taskbar are desktop, not switch targets) 1, 2, 3 in task-list order, `focus_number` walks the same list, and `tasks()` reports that number in `Task_Info.window` (0 = not switchable). The taskbar just lists tasks whose number isn't 0, in the order they come. The old window numbers (by opening order) are gone | one rule, in one place (the kernel), so the strip and the keys can't disagree; opening order drifted from the strip once a window closed | `files /home/user/Documents` and `files /var/log` opened there; strip "terminal files": Cmd+1 focused the terminal, Cmd+2 files |
| 18.13 | `seed`: asks y/n, formats (the kernel reinstalls /bin), then fills the disk through ordinary mkdir/open/write: /etc (hostname, os-release, motd, fstab, hosts, timezone, passwd), /var/log (boot.log with uptimes, shell.log of commands), /usr/share/doc, /usr/share/dict/words, /tmp, and /home/user with Documents (notes on random topics, todo, meetings, a budget CSV, recipes, journal/), Projects (README, .gitignore, src/main.odin), Pictures (real PPM images: gradients with noise), Music (an .m3u playlist, .mp3 files with an ID3 header), Downloads (pdf, zip, txt). Random choices come from xorshift64 seeded by the clock, so each run differs; text is word salad wrapped at 72 columns. It prints every path it makes | your request; only user-level syscalls, so it doubles as a file system stress test | a run made 19 folders, 44 files, 196 KB; ls and files showed them; meeting dates were 2026-06-06 etc. after a shared-buffer bug (pad2 twice in one format) was fixed |
| 18.14 | A highlighted folder previews its entries on the right, like ls: folders in iris with a `/`, files with their sizes in a column, `.` and `..` left out; the heading is its name ("this folder" for `.`, "the parent folder" for `..`) and its entry count. As many rows as fit, the last one saying "... and N more" if some don't. `read_folder` (path, into an Entry array, optionally without dots, counting all entries even past the array) now loads both the sidebar and this preview | your request; one reader for both lists | /home/user: `.` listed Documents/ … .profile 42 bytes; Documents/ listed journal/ and 10 files with sizes; inside it, `.` showed the same 11 entries |
| 18.15 | File system watching. New syscall 40 `fs_watch()`: marks the caller `watches_fs` and returns `fs_generation`, a change count. Every change (open that creates or empties a file, a write of at least 1 byte, mkdir, remove, format) calls `fs_changed`: count + 1, then `poke` every live watcher (the same wake-up as notify and window events). files calls fs_watch at start; after each wake it calls it again and, if the count moved, reloads the folder and the preview, keeping the highlight on the same name (else the same row) | the notify mechanism we already had, so no polling and no new kind of wake-up; a poke is a flag, so a burst of writes wakes a watcher once; the count tells "disk changed" apart from a key or resize | files (from the launcher) on Documents with budget-2026.csv highlighted; from the shell: write new.txt, rm todo.md, mkdir archive: all three showed up without touching files (archive took todo.md's freed slot), and the highlight stayed on budget-2026.csv |
| 18.16 | The launcher has a search field on top. Typed characters go into it and filter the list: an entry stays if its name or description contains the text, ignoring case ("Br" keeps files: "browse …"); Backspace erases. Up/Down cycle through the matches only, Enter opens the chosen match (nothing if none match: "No program matches"). Each change re-filters and chooses the first match. The window keeps the size that fits every entry, so it never jumps | your request; matching the description too lets you search by what a program does | empty: shell and files; "fi": only files; "fizz": no matches; "Br": files; Enter opened files at / |
| 18.17 | files lists `..` first and `.` second (the disk stores `.` first). `dots_first` moves them to the top after every folder read (open and reload); the other entries keep their order | your request: a folder opens with the highlight on `..`, so going back up is just Enter | in /home: `..` `.` user/, highlight on `..`; Enter went to / (again `..` `.` then bin/ … home/) |
| 18.18 | No more flicker when moving or resizing windows, and moves are ~13× faster. 1) `repaint(x, y, w, h)` replaces "fill the old place with the desktop, then redraw every window from the back": per row it walks the windows front to back and gives each pixel to the first window that has it (frame or content, `paint_window_span`), the desktop gets the rest. Every pixel is written once, with its final color, so QEMU never shows an in-between frame. Move/resize repaint only the rectangle around the old and new place (`repaint_union`); `erase` is a repaint too. 2) Where a resized window is bigger than its last frame, it shows that frame's top-left pixel (usually its background) instead of the desktop, until the program redraws. 3) The real cost was Odin's freestanding `memcpy`/`memset`: byte loops, not even optimized. Window pixels now go through `copy_bytes` (cpu.S, 64 bytes per round with x registers), and the 1 KB span lists are no longer zeroed (`= ---`) or copied whole | flicker = an intermediate state reaching the screen, so write only final pixels; measured before fixing: filling the area took 1 ms, copying window pixels 14 ms | one move of the terminal: 21.3 ms before, 1.6 ms after (average of 10); a screendump after each of 30 moves never caught the desktop inside the window (the old kernel: 1 of 30); terminal moved and resized over files, files raised, files closed: all drawn correctly |

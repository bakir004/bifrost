# Bifrost

A small operating system for 64-bit ARM, written from scratch in [Odin](https://odin-lang.org).
It runs on QEMU's `virt` machine, directly on an Apple Silicon Mac's CPU through
Apple's Hypervisor framework.

In Norse mythology, Bifröst is the bridge between the world of humans and the
world of the gods. Bifrost is the bridge between your programs and the
hardware: every system call crosses it, from user mode (EL0) into the kernel
(EL1) and back.

![Bifrost running in QEMU: the allocator test, uptime, two programs ended for breaking the rules, and the color demo](docs/screenshot.png)

## What it does

- **Screen and text**: a 1920×1080 framebuffer (QEMU's `ramfb`), anti-aliased
  JetBrains Mono at 11 sizes (Cmd + / Cmd − to zoom), scrollback
  (Shift+Up/Down), color markup (`#love[error]`, `#ff00dd[any hex]`), and the
  Rosé Pine color theme.
- **Keyboard**: a virtio input driver, interrupt-driven.
- **Interrupts and time**: GICv3, the ARM generic timer, exact sleeps with an
  idle task that halts the CPU (`wfi`) when nothing is ready.
- **Tasks**: preemptive round-robin multitasking with 50 ms time slices. Each
  task has its own stack and saved registers (a trap frame); a status bar at the
  bottom shows them all, with the running one highlighted.
- **Memory**:
  - a kernel heap with a first-fit, address-sorted, merging free-list allocator
    behind Odin's `make` / `new` / `free`
  - a 4 KB page allocator for the page pool: the last 108 MB of RAM (the
    kernel heap gets ~10 MB: it only holds Tasks, names and lists)
  - the MMU on, with caches and per-page permissions
  - virtually mapped kernel stacks: each task's stack sits in its own 128 KB
    slot of a stack area at `0x8000_0000`, with a hole below it that costs
    no RAM. An overflow faults and is reported as one, and the build refuses
    stack frames big enough to jump over a hole
  - no fixed task limit: the task list grows in the kernel heap (up to 8192
    tasks, one stack slot each)
- **User programs**: ELF files, loaded segment by segment with each segment's
  own permissions (code read + execute, constants read only, data read +
  write), after checking every field of the file. They run at EL0 in their
  **own address space** (one page table each), all linked at the same virtual
  address. They reach the kernel only through system calls: `write`, `read`
  (a typed line), `sleep`, `exit`, `sbrk` (heap), `spawn` and `wait` (start a
  child program, collect its exit code), `kill`, `time`, `poweroff`, `debug`
  (a kernel diagnostic) and `panic`. A program that crashes,
  reads kernel memory, writes its own code or tries a privileged instruction is
  ended; everything else keeps running.
- **Memory limits per program**: each has 1 GB of virtual address space (code
  and heap at the bottom, its stack at the top, nothing mapped in between, so
  the gap costs nothing). Its heap may grow to its **heap limit**, 4 MB unless
  it was started with another (`/bin/NAME heap=8M`, or `std.spawn(name,
  heap_limit = ...)`). The page pool also keeps 1 MB that no heap can take,
  so the kernel can always build page tables and start the shell.
- **A shell in user space**: `sh` is an ordinary program, with no more rights
  than any other. It reads lines with `read` and runs programs with `spawn` and
  `wait`. The kernel keeps only the terminal part (a *tty*): line editing and
  echo, which programs get the keyboard, and Ctrl+C. It starts `sh` at boot and
  starts a new one if it ever ends, like Unix's `init`. At its prompt, sh
  switches the terminal to *raw* mode (every key comes to it as pressed, via
  `read_key`) and edits the line itself: Up/Down for history, Tab to
  complete file and folder names, as bash does with readline.
- **Jobs**: a program runs by its path, `./NAME` or `/bin/NAME`, in the
  foreground (it gets the keyboard, Ctrl+C ends it and its children), with
  `&` in the background, and with `heap=SIZE` with its own heap limit.
- **Programs get a standard library** (`programs/std`): `std.print`,
  `std.printf("count = {}\n", n)`, a heap allocator for `make` / `append`, and
  Odin's bounds-check messages routed to the kernel.

## Running Bifrost

Bifrost is built for 64-bit ARM, but **you don't need an ARM computer to run
it**. QEMU emulates the whole machine (an ARM CPU plus the `virt` board's
devices), so it runs on Linux, Windows and macOS, on Intel/AMD as well as ARM
hosts. The only difference is speed:

| Your computer | How QEMU runs Bifrost | Speed |
|---|---|---|
| Apple Silicon Mac (M1 and later) | directly on the CPU, through Apple's Hypervisor framework (`hvf`) | fast |
| Linux on ARM64 (e.g. Raspberry Pi 5, ARM servers) | directly on the CPU, through KVM (`kvm`), *untested* | fast |
| **Intel/AMD PC (Linux, Windows), Intel Mac** | **emulated**: QEMU translates every ARM instruction into x86 instructions (`tcg`) | slower, but fine for the shell and the demos |

An x86 CPU can't run ARM instructions itself, so on Intel/AMD hosts there's no
hardware acceleration: QEMU's translator (TCG) does all the work. Bifrost is
regularly tested in that mode too.

### Option 1: run a ready-made kernel (just QEMU needed)

The whole OS (kernel, font and all the programs) is one file:
`build/kernel.elf`, about 740 KB. If someone gives you that file (or you
download it from a release), you only need QEMU.

**Install QEMU:**

| System | Command |
|---|---|
| macOS | `brew install qemu` |
| Debian, Ubuntu | `sudo apt install qemu-system-arm` (includes `qemu-system-aarch64`) |
| Fedora | `sudo dnf install qemu-system-aarch64` |
| Arch | `sudo pacman -S qemu-system-aarch64` |
| Windows | the installer from [qemu.org/download](https://www.qemu.org/download/#windows) |

**Run it** (in the folder with `kernel.elf`). This works on every host,
Intel/AMD included:

```sh
qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a72 -m 128M \
  -device ramfb -global virtio-mmio.force-legacy=false -device virtio-keyboard-device \
  -serial stdio -kernel kernel.elf
```

On Windows, write it on one line (without the `\`), and run
`qemu-system-aarch64.exe` from the folder QEMU was installed to (or add that
folder to your `PATH`).

**Faster, on an ARM host:** replace `-cpu cortex-a72` with
`-accel hvf -cpu host` on an Apple Silicon Mac, or `-accel kvm -cpu host` on
ARM64 Linux.

What each part means:

| Option | Why |
|---|---|
| `-machine virt,gic-version=3` | the board Bifrost is written for, with the GICv3 interrupt controller |
| `-cpu cortex-a72` | an ARMv8 CPU to emulate (`host` = use the real one) |
| `-m 128M` | the amount of RAM Bifrost expects |
| `-device ramfb` | the screen |
| `-device virtio-keyboard-device` (+ the `-global` before it) | the keyboard, as a modern virtio device |
| `-serial stdio` | the serial port, connected to your terminal |
| `-kernel kernel.elf` | QEMU loads the kernel into RAM and starts it: no disk or boot loader needed |

### Option 2: build it from source

You need Odin, Clang, LLD (the LLVM linker), `llvm-objcopy` and QEMU:

```sh
# macOS
brew install qemu odin llvm lld     # clang comes with Xcode's command line tools

# Debian / Ubuntu (get Odin from https://odin-lang.org/docs/install/)
sudo apt install qemu-system-arm clang lld llvm make
```

Then, in the project folder:

```sh
make run              # build and boot (Apple Silicon Mac: uses hvf)
make run ACCEL=tcg    # everywhere else: Intel/AMD hosts, Intel Macs, Linux.
                      # Also useful on a Mac for debugging: `-d int` logging works
make debug            # boot paused, waiting for a debugger on port 1234
make test             # host tests for lib/ (on your machine, no QEMU)
make clean
```

The Makefile uses `hvf` by default, which only exists on macOS, so **on any
other computer add `ACCEL=tcg`**, or QEMU won't start.

To debug with lldb: `make debug`, then in another terminal
`lldb build/kernel.elf` and `gdb-remote 1234`.

### Using the window

QEMU opens a window with Bifrost's screen. **Type into that window**; the
terminal shows the same output through the serial port (but doesn't take
keyboard input for the shell).

To stop: type `quit` (Bifrost powers the machine off and QEMU exits), close the
window, or press Ctrl+C in the terminal.

### If something goes wrong

- **The window stays black (macOS).** QEMU's Cocoa window sometimes doesn't
  show the screen at first. Switch to another console in QEMU's *View* menu and
  back, and it appears.
- **"invalid accelerator hvf"** or **"hvf not supported"**: you're not on an
  Apple Silicon Mac. Use the command from option 1 as it is, or
  `make run ACCEL=tcg`.
- **Windows complains about `-serial stdio`**: leave that option out. The
  serial port is only a copy of the output; everything works in the window.
- **It's slow.** On an Intel/AMD host that's emulation, and expected: every
  ARM instruction is translated. Typing and the demos are still usable.

### Sharing your own build

After `make`, give people `build/kernel.elf` together with the command from
option 1. For example, attach it to a release on GitHub. Nothing else is
needed: the font and the programs are inside the kernel image.

## Using the shell

```
bf> help                 the list of commands
bf> help fs              the file commands (cd, ls, cat, write, mkdir, rm, ...)
bf> ls /bin              the user programs (files on the disk: format it first)
bf> /bin/ask             run one in the foreground: it gets your typing, Ctrl+C ends it
bf> cd /bin              ...or from its folder:
bf> ./counter &          run one in the background: the prompt comes back at once
bf> ./heap heap=8M       run one with up to 8 MB of heap (default 4M)
bf> tasks                what's running
bf> kill 4               end task 4
bf> mem                  the kernel heap's free list and free pages
bf> spawn                another clock task (a kernel task)
bf> echo #gold[hi]       print with color markup
bf> exit                 end the shell: the kernel starts a new one
```

The shell (`programs/sh`) is a user program. Its own commands are built in;
`tasks`, `mem`, `memtest`, `uptime`, `elf`, `spawn`, `bench`, `demo`, `disk`
and `fs` look inside the kernel, so the shell passes them on with the `debug`
system call and the kernel prints the answer (`kernel/debug.odin`).

The user programs are small demos and tests:

| Program | What it shows |
|---|---|
| `hello` | system calls; three bad requests the kernel refuses |
| `counter` | a global variable: two copies running at once each have their own |
| `heap` | `make` / `append` on the program's own heap, freed memory being reused, then grows until its heap limit (try `/bin/heap heap=8M`) |
| `spin` | an endless loop that still can't take over the CPU |
| `crashme` | reads kernel memory: a permission fault ends it |
| `peek` | reads unmapped memory in its own address space: a translation fault |
| `sneaky` | tries to mask interrupts: a privileged instruction at EL0 |
| `oob` | an index out of bounds: Odin's check, reported by the kernel |
| `ask` | reads what you type (the `read` system call); Ctrl+C ends it |
| `selfmod` | tries to overwrite its own code, which is mapped read + execute only |
| `family` | spawns children (`child`, `crashme`, ...) and waits for their exit codes |
| `child` | started by `family`: reads a line, exits with code 7 |
| `format` | puts an empty file system on the disk (asks `[y]es / [n]o` first, with `read`) |
| `fstest` | writes a 5 MB file (direct, single and double pointers), reads it back, removes it |
| `sh` | the shell itself |

## The disk

`make run` attaches `build/disk.img` (32 MB, kept between runs) as a virtio
disk. `format` puts an empty Bifrost file system (BFFS, `lib/fs`) on it:

![disk layout](docs/disk-layout.png)

A superblock says where everything is; two bitmaps say which inodes and
blocks are taken; an inode is a file without its name (type, size, and which
blocks hold its bytes, like a page table for the file); a folder is a file of
(name, inode) entries. `python3 tools/disk-map.py build/disk.img` redraws the
picture from a formatted disk image.

The kernel mounts the file system at boot (`kernel/fs_*.odin`): a 16-block
write-through cache, the bitmaps, inodes, `block_of` (file block → disk block
through the direct / single / double pointers), folders and paths. Programs
use it through file descriptors: `open`, `read`, `write`, `close`, `readdir`,
`mkdir`, `remove`; a failed call returns `-code` (`fs.Error`) so the program
can say why. In sh: `ls`, `cat`, `write FILE TEXT`, `append`, `mkdir`, `rm`, `cd`,
`pwd`, and `fs` for the free space.

**Programs are files.** The kernel image still carries every program, like an
install disc: whenever it mounts the disk it copies any that are missing or
differ into `/bin`. Running one reads its ELF from the file. In sh, programs
run only by path: `/bin/hello`, `./hello` (in `/bin`), `../bin/peek`; a bare
`hello` is "unknown command", so it's always clear which file runs.
(Programs that start others by name, like `family` starting `child`, get
`/bin/NAME`.) Each program has a current folder (`cd`), and programs
it starts begin there. On a blank disk the built-in copies run, so `sh` and
`format` work before there's a file system.

## How it's organized

```
boot/        assembly: entry point, exception vectors, MMU/cache helpers,
             and .incbin of the programs and the font
kernel/      the kernel (Odin)
  arch/      ARM64: page tables, trap frames, exception decoding
  drivers/   gic, timer, uart, virtio, keyboard, ramfb
  board/     QEMU virt's memory map
  mem_*      the kernel heap, the page pool, programs' address spaces
  screen_*   drawing, the text console, font, theme, status bar, print
  task_*     the scheduler and sleeping
  trap_*     what the exception vectors call: interrupts, system calls, crashes
  user_*     the built-in user programs and the ELF loader
  tty*       the terminal: line editing, the foreground job, Ctrl+C, keymap
  debug.odin the kernel diagnostics the shell asks for
  main.odin  kmain: the boot sequence
programs/    user programs, each built and linked separately
  std/       their standard library and startup code
lib/         pure packages, shared and tested on the host
  heap/      the free-list allocator (the kernel heap and every program's heap)
  elf/       reading and checking ELF files (the kernel's loader maps them)
tests/       host tests for lib/: `make test`
assets/      font.bin, the pre-rendered font
docs/        the pictures in this README
tools/       make-font.py, memory-map.py + snapshot-map.py (+ kernelsyms.py), focus-qemu.sh
linker.ld    the kernel's memory layout
```

The kernel image starts at `0x40080000`. Programs live at virtual address
`0x1_0000_0000`, each in its own page table, which shares the kernel's mappings
(kernel-only) so the kernel can run while any program's table is active.

![memory layout](docs/memory-layout.png)

Left: physical RAM as the kernel sees it: its sections (with the files each
came from), the boot stack's RAM, the kernel heap, and the page pool. Right: one
program's virtual memory: its code, its heap growing up (via `sbrk`), a guard
page, and its stack growing down. `python3 tools/memory-map.py` regenerates the
picture from the current build (needs matplotlib).

**Kernel stacks are virtually mapped**, like a program's memory. Level-1
entry 2 of the kernel's table is a 1 GB *stack area* at `0x8000_0000`, cut
into 128 KB slots: slot *n* belongs to task *n*. Each slot has its stack at the
top (64 KB for the console, which is the boot stack; 16 KB for every other
task) and a **hole** below it: addresses with no table entry, so no RAM is
spent on it. The RAM behind a stack is separate: 4 pool pages per task, mapped
into its slot the first time the slot is used, and kept for the next task in
that slot. Every program's table shares the area's tables, so a syscall runs
on the program's kernel stack without switching tables. Because the boot
stack's address only works with the MMU on, `_start` turns the MMU on first
(on the small crash stack) and then calls `kmain` on the boot stack.

An overflow walks into the hole and faults instead of overwriting anything;
the fault switches to a separate crash stack and the report names the stack
("task 3's kernel stack (sh)"). After every kernel link,
`tools/check-frames.py` fails the build if any procedure's stack frame is over
16 KB, so no frame can jump over a hole.

### A snapshot of the running kernel

![kernel snapshot](docs/kernel-snapshot.png)

The picture above is the *plan*; this one is a real moment. `python3
tools/snapshot-map.py` boots Bifrost in QEMU, starts a second clock, `spin` and
`counter`, pauses the machine and saves its RAM. Then it reads that RAM the
way the kernel would: the task list, every kernel stack in the stack area with
its saved trap frame and the pool pages behind it, the kernel heap block by
block (each `Task` is one of its blocks), the kernel's page-table tree with the
stack area's holes, and each program's own tree, page by page.

![page tables](docs/page-tables.png)

The same dump, as page tables: one box per 4 KB table, one row per entry
(*virtual range → physical*), level 1 → level 2 → level 3 from left to right,
with arrows from each entry to the table it points to. Red rows are holes. In
the bottom half, sh's own tree: its entries `[0]` `[1]` `[2]` point up into the
kernel's tables, only `[4]` is its own. On the right, physical RAM in address
order, with the page pool shown page by page and who owns each run of pages;
every block and page entry has an arrow to the RAM it maps, and neighbouring
entries that together map one contiguous range share a single arrow.

### Changing the font or the colors

- **Colors**: everything comes from `kernel/screen_theme.odin` (the Rosé Pine palette
  and which role uses which color).
- **Font**: `tools/make-font.py` renders a TrueType font into `assets/font.bin`
  and `kernel/screen_font_data.odin`. Edit its `SIZES`, `DEFAULT_SIZE`, `LINE_HEIGHT`
  or `GAMMA`, or pass another `.ttf`, and run it (it needs `pip install pillow`).
  The output is kept in the project, so a normal build doesn't need Python.

### Adding a user program

1. Create `programs/NAME/main.odin` with an exported `program_main`
   (copy `programs/counter`).
2. Add `NAME` to `PROGRAMS` in the `Makefile`.
3. Add `program NAME` to `boot/programs.S`.
4. Add it to `kernel/user_programs.odin` (the two symbols, `PROGRAM_NAMES`, and
   `program_image`).

## Credits

- Font: [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono), Copyright 2020
  The JetBrains Mono Project Authors, under the SIL Open Font License 1.1.
- Colors: the [Rosé Pine](https://rosepinetheme.com) palette.

# Jonathan Blow on operating systems, and what it means for Bifrost

Source: [a stream clip of Jonathan Blow](https://www.youtube.com/watch?v=k0uE_chSnV8), about 14 minutes.
He's answering chat after reading a Hacker News thread asking "are shared libraries
really a good idea?". These are opinions, not a spec. He says himself he hasn't
thought every part through, and that a real attempt "would rapidly end up getting
better than the initial idea". Timestamps are given as [m:ss].

Each section has three parts: what he says, what it means in OS terms, and where
Bifrost stands today.

---

## 1. The kernel should be small and do little  [0:48] [1:07] [11:06]

**He says:** a default Ubuntu runs about 400 processes before you do anything, and
the machine he read about had 4,500 executables. The commenters treated shared memory as
the fix for that. His view is that the 400 processes *are* the problem. "The
operating system itself should be small. Most things should happen in user space."
And of kernel threads: "why should your kernel run that much?"

**In OS terms:** a lean, close-to-microkernel attitude. The kernel only does what
no program can do safely by itself: hand out memory, switch between tasks,
enforce isolation. Background services aren't free. Each one costs memory,
wakeups, attack surface and things that can break.

**Bifrost:** already in this spirit. After boot there's the kernel's console task
and one user program, `sh`, and nothing runs that you didn't start. The shell
moved *out* of the kernel into user space for exactly this reason. The rule worth
keeping: before adding a kernel task or a daemon, ask whether a program could do
it instead.

## 2. Hardware access shouldn't go through the kernel  [1:12]

**He says:** "if you're going to talk to the network card, that should not go
through the operating system at all. Period." For devices you need some kind of
**security token handoff**: the kernel decides once that a program may use the
device, then gets out of the way.

**In OS terms:** this is *kernel bypass* (DPDK and io_uring-style designs on
Linux, and exokernel research in the 90s). The kernel's job shrinks to granting
access: map the device's registers and a DMA buffer into one program's address
space. After that, the program drives the device directly, with no syscall per
packet.

**Bifrost:** today every driver (disk, keyboard, ramfb) lives in the kernel and
every disk access is a syscall plus a copy through a bounce buffer. Bifrost
already has the pieces bypass needs: per-program page tables can map a device's
MMIO page into one program, and the pool hands out physical pages with
virtual = physical, which DMA needs. A first experiment could be "a program that
owns the disk": the kernel maps the virtio-blk registers and one queue into a
single program and refuses everyone else.

## 3. Sandboxed by default; programs can't see the file system  [1:31] [2:06]

**He says:** programs "should be sandboxed from each other by default... most
programs cannot really do that much." By default "a program can't just look at
the file system. Like, that's not even a thing." Then "most of your security
worries go away". OpenBSD's `unveil` is the wrong shape because "it can't be an
additional thing. It has to be the basics of how the operating system works."

**In OS terms:** capability-based security. A program can only touch what it was
explicitly *given*: a folder, a file, a device. It's not "everything, minus what's
forbidden". Fuchsia, seL4 and Plan 9's per-process namespaces all go this way.
His key point is that it has to be the default model, not a restriction added on top.

**Bifrost:** the opposite today, and the gap is concrete:
- any program can `open("/anything")`, and `rm` anyone's files
- any program can call `disk_write` and overwrite raw blocks, including the
  superblock (that's how `format` works)

The easiest step in his direction: each task already has its own `cwd`
inode. Making that a **root** instead, so a task's `/` is some folder and `..`
stops there, would be a per-program namespace. That's a small change to `resolve`. Raw
disk access would become a capability only `format` is handed.

## 4. Processes talk through shared memory, not pipes  [2:16]

**He says:** instead of a pipe where the OS marshals data across, "you just map a
mutual buffer with another process, and you just start mem copying data
structures into there." That's the basic communication mechanism.

**In OS terms:** shared-memory IPC. Two address spaces map the *same physical
pages*. The kernel is involved once, to set up the mapping, and never again per
message. It's fast and needs no copies. The cost is that the two programs must
agree on a layout and synchronize themselves (a ring buffer with head and tail
indexes, like a virtio queue).

**Bifrost:** has no IPC between programs yet. Only `spawn`, `wait` and exit codes
exist. It's a natural fit, though: map one pool page into two programs' page
tables at the same virtual address. That's a `share` syscall of maybe 40 lines,
using the same `map_page` that `heap_grow` uses. The virtio driver is already a
working example of the pattern: Bifrost and QEMU share rings in memory and only
"ring a doorbell" to notify each other.

## 5. No installs  [3:27]

**He says:** "there's no installs, like you just run a program." If a program
can't access anything outside its own space, an installer would have nothing to
do.

**In OS terms:** a program is one self-contained file. Running it can't scatter
state across the system, so "uninstalling" is deleting the file.

**Bifrost:** programs are already single static ELF files in `/bin`, and running
one is just `/bin/NAME`. One thing to watch: the kernel's `install_programs`
copies its built-in programs into `/bin` on every mount. That's fine as a
bootstrap (like an installer image), but it's the kind of invisible install he
means, so it should stay limited to the built-in base set.

## 6. One kind of library: static by default, but traceable  [3:51]

**He says:** make all code position-independent, so there's only one library
type, and "static or dynamic" is just a choice made at link time. Link statically
by default, but keep in the executable the information about which library each
part came from. Then you can still do security patches: rebuild or patch the
affected programs. "They're not [required]... as long as you don't destroy the
information."

**In OS terms:**
- **Position-independent code (PIC)** uses only relative addresses, so the same
  machine code works wherever it's loaded.
- **Static linking** copies the library into each program, so there's no
  dependency hell and no "which version is loaded?".
- **Keeping provenance**, like a symbol map per library, gives you back the main
  real benefit of dynamic libraries: finding and fixing every user of a buggy
  library.

**Bifrost:** every program is statically linked against `programs/std` and
`lib/`. There are no shared libraries, and the loader just copies segments. The
programs are linked at a fixed address (`USER_BASE`), not as PIC. That's fine
because each has its own address space. The provenance part is cheap to add: the
linker can already write a map file (we used one for the memory map), and keeping
it next to each ELF would record which `std` version went in.

## 7. Command-line programs and library functions should be the same thing  [4:47]

**He says:** a great deal of complexity comes from the "duality between
command-line programs and library functions." A grep program and a grep library
should be one thing. The program is the library plus a little interface code.

**In OS terms:** today a program that wants to grep either links a separate
library or spawns `grep`, writing text in and parsing text out. If programs
exposed *functions* instead of only `main(argv)`, calling one would be a typed
function call, not a process plus string parsing.

**Bifrost:** a chance to do this from the start, since nothing depends on
`argv` conventions yet. One direction: shell commands like `ls` and `cat` become
functions in a shared package (`lib/`), and `sh` and any program call the same
code. That's already half true: `lib/fs` is used by the kernel, by `format` and by
the host tests.

## 8. No drivers "the way we do today"  [5:34]

**He says:** "You should not allow drivers in the way that we do today. It
shouldn't be a thing."

**In OS terms:** today a driver is third-party code running *inside* the kernel
with full privileges, which is the biggest source of crashes and security holes
in Windows and Linux. The alternatives are user-space drivers (point 2), or
simple standard hardware interfaces so one driver serves a whole class of devices.

Part 4 is a whole clip on this point: what he wants instead is the second
option, one standard DMA interface per kind of device.

**Bifrost:** benefits from the second without trying. virtio is a single standard
interface, and the keyboard and disk drivers share one virtio core
(`kernel/drivers/virtio`). Each device-specific driver is a few hundred lines.

## 9. Less software, but good; don't copy Linux  [6:27] [6:54]

**He says:** to the objection "you need developers to write apps": he'd rather
have "much less software, but that was actually good." And: "the correct
operating system for the year 2021 and beyond doesn't do most of what Linux
does." He warns against inheriting the belief that a new OS is impossible,
because that belief is exactly what stops people from building a better one.

**In OS terms:** compatibility (POSIX, Linux syscalls, existing apps) is what
makes every new OS slowly turn into a Unix clone. Dropping it is what makes new
designs possible.

**Bifrost:** the useful habit is to treat each Unix feature we add (`cwd`, fds
starting at 4, cooked and raw tty modes) as a choice, not a requirement. It's
worth asking each time: "do I want this, or am I copying it?"

## 10. Graphics: skip the GPU, maybe a thin compute path later  [7:17]

**He says:** don't support graphics accelerators at first, "they're terrible to
deal with." Hope the hardware improves. If compute shaders get good enough, a
GPU driver might shrink to "just enough to let you run a compute shader that
writes to GPU memory."

**Bifrost:** exactly where it is: a CPU-drawn framebuffer through ramfb. No GPU
plans needed.

## 11. No scripting language, no PATH string, no registry  [8:18] [8:29] [9:32]

**He says:**
- **Batch scripting:** usually a bad idea, "because it usually turns into
  programs. So, just write programs."
- **`PATH` as a semicolon-separated string:** "terrible". He even questions
  whether there should be a path at all, since programs can't read the file system
  freely. One idea: each user has a folder of links to where executables live.
  He admits that breaks "run with a substitute path".
- **A registry:** "No registry, for sure." "We've seen from history how annoying and
  nasty they get."

**Bifrost:**
- There's no shell scripting, and it doesn't have to grow any.
- There's no `PATH`: the shell runs programs only by explicit path (`/bin/ask`, `./ask`).
  That was your design choice, and it matches his.
- There's no registry and no global config store. Settings, if any, can live in
  files next to the program that owns them.

## 12. On whether a new OS can succeed  [11:20] [13:41]

**He says:** he wants to "try to get something to boot in a VM" one weekend, as
a learning experience, and dismisses "it's too hard" as a bet that he'll fail.
Getting *people* to use it is the hard part. Making it is doable. "I know how
to succeed at these things now... it's not that hard."

**Bifrost:** has already done the part he was planning for a weekend: it boots in a VM, and
it has paging, processes, syscalls, a file system and a shell.

---

## Summary: his points as a checklist for Bifrost

| his point | Bifrost today | a next step in his direction |
|---|---|---|
| small kernel, few processes | ✅ console task and `sh`, nothing else | keep it that way: no daemons by default |
| drivers out of the kernel, token handoff | ❌ all drivers in the kernel | map one device's MMIO into one program |
| sandboxed by default, no global file system view | ❌ any program can open any path or write raw disk | per-task root folder; raw disk only for `format` |
| shared-memory IPC | ❌ no IPC yet | a `share` syscall mapping one page into two programs |
| no installs | ✅ one ELF file per program | keep `install_programs` limited to the base set |
| static by default, traceable | ✅ static; ❌ no provenance kept | keep each program's link map |
| programs = libraries | ◐ `lib/` shared by kernel, programs and tests | shell commands as `lib` functions |
| no PATH, no registry, no scripts | ✅ programs run by path only | — |
| no GPU | ✅ ramfb framebuffer | — |

---

# Part 2: sandboxing, plugins and why OSes stopped improving

Source: [an interview clip](https://www.youtube.com/watch?v=cKyrT8OVbDo), about 15
minutes. Blow talks with a language designer about plugins, sandboxing and the
state of operating systems. Timestamps are given as [m:ss].

This clip explains the *why* behind part 1. Part 1 listed what he'd remove.
This one shows the problem he keeps running into: **you can't isolate code
cheaply without also forcing it to serialize everything.**

## 13. Isolation inside one process should exist, and doesn't  [0:00]

**He says:** you'd like to create "a separate thread or some kind of other
memory context and say, okay, if you write through a pointer, you only have
write permissions to certain things." Today that's "not really possible to do
without creating a separate process. And then once you have another process,
communication to that process is annoying."

**In OS terms:** today the *only* protection boundary an OS offers is the
process, meaning a whole separate address space. He wants something finer: code
that shares the same memory and data structures but can only *write* to some of
it. The hardware for this exists, but no mainstream OS builds its model on it:
- **Intel MPK / memory protection keys:** each page gets a 4-bit key, and each
  thread has a register saying which keys it may read and write. Switching is one
  instruction, with no syscall.
- **ARM MTE** (memory tagging) and **CHERI** (pointers that carry their own
  bounds and permissions) go further.

**Bifrost:** is unusually well placed for an experiment here. Each task already
has its own page table, so two tasks could share *the same physical pages*, one
mapped read-write and one read-only. That's "a memory context with write
permission to certain things", built from mechanisms Bifrost already has
(`map_page` with different permission bits).

## 14. Plugins: fast DLLs or safe processes, pick one  [1:12]

**He says:** plugins have been dynamic libraries "since the '90s". That's fast and
structured: "you can just share data structures across this abstraction boundary...
You don't have to serialize and deserialize and reparse and look for parse
errors." The problem is trust: even just "I don't trust this plugin isn't going
to crash a lot" forces it into a separate process. **LSP** (the editor language
server protocol) is the result: separate processes talking JSON, "very slow and
limited", and it "doesn't even really solve the problem".

**Why a crash in the same process is unrecoverable** [3:14]: if shared code does
lock-free synchronization ("increments an integer that you're supposed to
decrement again before leaving") and the plugin crashes in the middle, "now
you're just screwed. Like everything is just broken." Recovering from a process
that stops responding "at arbitrary points" is hard too.

**In OS terms:** this is the core trade-off his whole OS view is built against:

| | same process (DLL) | separate process (LSP) |
|---|---|---|
| speed | a function call | serialize, send, parse, reply |
| data | real structs and pointers | text or JSON |
| a crash | takes the host down, or leaves shared state broken | the host survives, but must cope with a half-finished conversation |

**Bifrost:** the half-finished-state problem already showed up once. When a
program dies or is killed, the kernel has to clean up after it: its open files,
its pages, its foreground terminal. That's why `task_kill` and `fs_forget` exist.
Bifrost cleans up per *process*. Any finer-grained isolation would need the same
kind of cleanup per *domain*.

## 15. "We used to call that the operating system"  [3:57]

**He says:** containers are popular because the OS stopped doing its job. "We
used to have a name for a system that would reliably rerun the same program over
time. It was called the operating system." He blames systems people for
"letting things get this messy".

**In OS terms:** containers exist to fix dependency drift (shared libraries,
global config, installed state) by shipping a private copy of the whole
userland. That's his part 1 points (static linking, no installs, no global state)
seen from the other side: if the OS kept programs self-contained, there would be
nothing for a container to fix.

**Bifrost:** a program is one static file with no global config, so in his terms
it's already "a container" by default.

## 16. OS designs are 55 years old, and Plan 9 serialized too much  [6:33]

**He says:** "we essentially have operating system designs that were finalized in
the '70s." Windows NT's name is VMS shifted one letter (V→W, M→N, S→T) on purpose,
and "everything else is Unix". On **Plan 9**: "Rob Pike was trying to do some stuff...
that was all about serializing and deserializing, so I don't love that. But...
he was trying to do a thing there." And you can tell a problem is unsolved when
"there's no right answer within the current framework".

**This answers the "Plan 9 but worse" comments directly.** He knows Plan 9,
respects the attempt, and rejects its central bet. Plan 9 makes everything a
file reached through 9P messages, which means everything is serialized. His whole
complaint in this clip is serialization. So his ideas aren't Plan 9 badly
remembered. They're closer to the opposite design: keep Plan 9's *isolation and
namespaces*, and drop its *messages*.

## 17. A universal sandboxed bytecode  [9:00]

**He says:** systems people should have made "something like Java bytecode but
not married to any particular back end": "an abstracted version of machine
instructions that just operates on memory", heavily sandboxed, running the same
everywhere, with protection or garbage collection layered on if wanted. "That
should be a standard thing that all operating systems run." On WebAssembly: he
avoids its details, and notes it still hasn't really caught on. Every compiler
has its own private version of this (LLVM bitcode, his compiler's internal
instructions), but there's no shared one.

**In OS terms:** this is *software fault isolation*. Instead of the MMU
enforcing boundaries between processes, the instruction set itself can't express
an out-of-bounds access, so untrusted code can run *inside* your process
safely. That solves point 14: plugin speed without plugin risk. Real examples
include WebAssembly, eBPF in the Linux kernel, and Microsoft's Singularity
research OS (all programs in safe bytecode, all in one address space, no MMU
protection needed).

**Bifrost:** far off, but it shows where his OS ideas end up. If programs were
verified bytecode, "sandboxed by default" (point 3) and "shared-memory IPC"
(point 4) would stop conflicting: programs could share memory because they
*can't* misuse it.

## 18. Why it doesn't happen: lock-in  [12:20]

**He says:** Apple and Microsoft design APIs to "trap you on their operating
system". Microsoft is "famous for embrace, extend, and extinguish". He hoped
open source would be the counterweight, and "that hasn't helped".

**Takeaway:** this is about incentives, not design, but it explains why a
hobby OS is a fair place to try these ideas. Bifrost has no compatibility
to protect.

---

# Part 3: 36 years of the same computer, and where the code went

Source: [a third interview clip](https://www.youtube.com/watch?v=rI-iZ9ZGxJU), about
14 minutes. The interviewer proposes that the industry's productivity is real but
poured "down a black hole" of complexity. Blow agrees and ties it back to
operating systems. Timestamps are given as [m:ss].

## 19. The computer of 2026 is the computer of 1990, with far more code  [0:37]

**He says:** in college around 1990 he used four or five Unixes: SunOS, Solaris,
SGI's, DEC's Ultrix, and Apollo's Domain/OS (with Unix put on top later, which
was "slower than everybody else's and flakier"). They all did the same things:
"you have RAM, you're doing memory protection, multi-user stuff, and graphical
windows on the screen, click on stuff with the mouse." 36 years later: "It's
literally the same thing." Most of the improvements are hardware. The software
is "insanely more code... for what is essentially the same fundamental
operation", while the dial has turned toward "surface level contributions,
fashion and just adding to the pile."

**What he admits is genuinely new** [4:12]: better file systems, some security
work (though "you kind of question how much of that is really the right way"),
and one thing he singles out: **a user-level program that the kernel presents
as a disk**, so everyone else sees a disk (Linux's FUSE, and iCloud-style
virtual drives on the Mac).

**In OS terms:** his measure of an OS is *what it does*, not how much it
contains. Memory protection, processes, a file system and windows were already a
complete feature list in 1990. Code added since then has to justify itself
against that list.

**Bifrost:** at about 5,000 lines it already covers most of that 1990 list:
protected memory, processes, a file system, a framebuffer console. No windows or
multiple users yet. It's a useful yardstick: what's left to add is mostly
*windows and a mouse*, not hundreds of thousands of lines.

The one new feature he praises, a program serving a disk, is the Plan 9 idea
from part 1 (user-space file servers) that survived in Linux as FUSE. In Bifrost
it would mean `resolve` handing some paths to a program instead of to
`kernel/fs_*.odin`. That's the same hook a per-task mount table would need.

## 20. Most added code has negative utility  [6:04]

**He says:** of the massive amount of code added, "most of it is actually
negative utility". It costs more than it gives. Part of the cause is platform
lock-in: vendors ship features "that just work really differently from
everything else, so that when you put your program on our operating system, it's
attached to our operating system." But Linux has no such motive "and yet
Linux has the same complexity explosion", so lock-in doesn't fully explain it.

**In OS terms:** code isn't free once written. Every line is something that can
break, be attacked or be misunderstood. A feature only adds value when what it
gives outweighs that permanent cost.

## 21. systemd, and why standards grow  [9:05]

**He says:** systemd is "a canonical example of what I think is wrong with this
whole thing":
- **Early Unix** booted from one script, "5, 10 things in it", configurable but
  not complex, "because complexity is failure modes".
- **System V init** added "seven or nine" standard run levels: "literally nobody
  is going to use that amount of complexity."
- **systemd** is now "certainly over 1.5 million" lines, and it also handles
  logging and messaging: "it's everything."

His explanation of how this happens is the key point: you'd think a standard
encourages simplicity, because 17 people won't do 17 different things. "But the
problem is when you're defining the standard, you have to go out of your way to
do everything that everybody would want to do. And so this standard is
incredibly complex." The web is the same: "every year they come out with more
complexity that everyone has to implement."

**In OS terms:** *init* is the first user program, the one that starts
everything else. How big it is shows how much the OS believes must happen before
the user does anything (part 1's "400 processes before you do anything").

**Bifrost:** its "init" is two lines of `kmain`: start the console task, start
`sh`. That's the early-Unix end of his scale. The rule his systemd story suggests
for Bifrost: when you design an interface (a syscall, a file format), design it for
what *Bifrost's* programs need, not for every program anyone might write. Bifrost
isn't defining a standard for others, so it doesn't have to pay the "everything
everybody would want" cost.

## 22. Forks: redundant work in the name of progress  [12:19]

**He says:** the Wikipedia chart of Linux distributions, forks of forks, most
dying out, is "incredible amounts of mostly redundant work". He doesn't want to
ban forking, because "you don't want to freeze things and prevent progress", but
in practice most of it is "complete waste of time".

**Takeaway:** a fork is justified when it carries a different *idea*, not just
different packaging. That's exactly his test for a new OS from part 1: worth
building only if it doesn't do most of what Linux does.


---

# Part 4: "Drivers need to get out of town"

Source: [a stream clip on drivers](https://www.youtube.com/watch?v=xXSIs4aTqhI), about
4 minutes. Blow answers chat questions about his "no drivers" remark from
part 1 (point 8). This clip fills in what he'd put in their place.

## 23. Hardware should speak one standard DMA protocol  [0:25]

**He says:** "How do you do hardware abstraction in general? You have an
interface that is standardized where you say: I want a DMA to the hardware, and
there's a particular protocol over what that packet format is. And you just DMA
to the hardware and the hardware DMAs back to you and you're good. No drivers,
dude." Drivers exist "because people think it's cheaper to do stuff in software
than in firmware or hardware... the result is an obvious disaster." Of the dozens
of Ethernet cards with different protocols: "why? It's stupid. Just have one.
Just say, if you want to target our operating system, do this."

**In OS terms:** today each device model has its own registers and command
formats, so each needs its own driver: thousands of them, mostly written by
vendors, running inside the kernel. He wants the *device* to carry the
complexity in firmware and present one documented message format per kind of
device. Then "the driver" is only the protocol, written once.

**Bifrost already lives in this world, because of virtio.** virtio is exactly his
proposal, made real for virtual machines:
- one standard way to find a device, negotiate features and set up queues
  (`kernel/drivers/virtio`)
- per kind of device, one packet format. For the disk, that's a header
  `{type, sector}`, then the data, then a status byte. For the keyboard, it's
  8-byte input events.
- the driver puts a descriptor in a ring, "rings the doorbell", and the device
  DMAs back. That's literally "you DMA to the hardware and the hardware DMAs back
  to you".

That's why Bifrost's disk driver is a few hundred lines and works on any virtio
disk. Real hardware is the problem: NVMe SSDs and USB HID keyboards are close to
his ideal (one standard per class), while network and graphics cards are the worst
cases.

## 24. Every process implements TCP, like it implements printf  [0:00]

**He says:** asked "does every user space process implement a TCP stack?", he
says "Yes. Why does that sound bad?... Does every user space process implement
printf? Is that bad? Do you need a driver to implement printf?"

**In OS terms:** this is the *library OS* idea from exokernel research. Protocol
code (TCP, file formats, audio mixing) is a library linked into each program,
like `printf`, instead of a kernel service. Each program can use a version tuned
for itself, and a bug in it can only crash that program.

**What he still doesn't address:** sharing. `printf` writes to the program's
own buffer. A network card is *one* device serving many programs, so something
must keep program A from reading or forging program B's packets. Hardware now
has an answer: NICs with **per-process queues** (SR-IOV "virtual functions",
and the multiple queues every modern NIC has), where the kernel's only job is to
give each program its own queue pair, which is his "security token handoff" from
part 1. That's the missing piece that would make his design work on a shared
desktop.

**Bifrost:** a direct experiment. `lib/fs` is already linked into the kernel, the
`format` program and the host tests, which makes it a library file system.
Bifrost's file *layer* could move into each program the same way, with the
kernel only handing a program its disk queue. That's the "program that owns the
disk" experiment from point 2.

## 25. Sound is "solved", so keep it trivial  [2:02]

**He says:** "streaming 8.1 samples to sound hardware is pretty much trivial.
It's embarrassing how badly it's broken in Linux", and in Windows it's
"embarrassing how complicated they've made it." Hardware 3D sound: "stop
pretending like that's a thing. It's not a thing. Except in software."
On PipeWire, the new Linux audio system: he doesn't know it, but "anytime
something has a name like that, my reflex is that it's going to be terrible."

**In OS terms:** at bottom, audio output is a ring buffer of samples that the
hardware reads at a fixed rate. Everything else (mixing several programs,
effects, 3D positioning) is software that can live in a library.

**Bifrost:** a virtio sound device exists (`virtio-snd` in QEMU). By his
standard, Bifrost's sound support should be a ring of samples and nothing
more, the same queue shape as the keyboard and disk.

## 26. The core interface should be tiny  [4:03]

**He says:** "I don't want huge specs. Part of what I want is for the
interface, the core interface that the operating system implements, should be
very simple. It should be as simple as possible. It shouldn't be a big spec."
A user-space program that marshals an Ethernet card is acceptable but worse:
"I don't recommend it, but if you want that, that's fine."

**Takeaway:** his ranking, best first:
1. hardware that speaks one standard DMA protocol, used directly by programs
2. drivers in user space, translating a vendor's device into that protocol
3. drivers in the kernel, which is today's world and the one he wants gone

Bifrost's syscall table is the "core interface" he means. It has about 25
calls, each a few lines of contract. Keeping that number small is the most
direct way to follow this clip.


---

## What he actually wants, putting the four clips together

One goal ties it together: **isolation without serialization.**

- Untrusted code (plugins, game mods, "some 13-year-old kid's" Roblox script)
  should be safe to run.
- *And* it should share real data structures with you at function-call speed.

Today you must choose: a DLL is fast and unsafe, and a process plus JSON is safe and slow.

Part 3 adds the constraint around it: **do it in little code.** The job of an
OS hasn't changed since 1990 (protected memory, processes, files, windows), so
the code that does that job shouldn't have grown by orders of magnitude.
Complexity is failure modes, and standards and platforms grow because they try
to serve everyone. Part 4 applies the same rule to hardware: one small, standard
protocol per kind of device, so drivers mostly disappear.
Every part 1 idea is a step toward not having to choose:

| part 1 idea | how it serves "isolation without serialization" |
|---|---|
| sandboxed by default (3) | isolation is the starting point, not an add-on |
| shared-memory IPC (4) | separate processes, but structs pass without serializing |
| programs = libraries (7) | calling another program is a function call, not text over a pipe |
| no global file system, PATH, registry (3, 11) | nothing shared by accident, so isolation is cheap to give |
| universal sandboxed bytecode (17) | the end state: isolation enforced by the instruction set, inside one process |

**Compared with Plan 9:** Plan 9 picked *isolation* (per-process namespaces) and
*uniformity* (everything is a file, everything is a message), and paid for them
with serialization. Blow wants Plan 9's isolation and refuses the payment. The
open question his clips leave is the one from point 4: shared memory between
code that doesn't trust each other needs either careful validation on every read,
or an instruction set that makes misuse impossible. Point 17 is his answer.

**For Bifrost**, the realistic experiment closest to his goal:
1. A `share` syscall maps one pool page into two tasks, **read-write for the
   writer and read-only for the reader**. That's point 13 done with page tables.
2. A ring buffer in that page, with head and tail indexes, the same shape as a
   virtio queue.
3. The reader copies each message out before checking it, so the writer can't
   change it in between. This is the one copy that makes untrusted sharing safe.

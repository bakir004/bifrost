#!/usr/bin/env python3
"""Draw Bifrost's memory in detail: docs/memory-layout.png.

    python3 tools/memory-map.py [out.png]      (needs matplotlib; run `make` first)

Everything comes from the build, so the picture can't go stale:
  build/kernel.map    which file (entry.S, cpu.S, programs.S, font.S, the Odin
                      kernel) each range of the kernel image came from
  build/kernel.elf    the sections and every global's address and size
  build/programs/sh.elf  a program's segments, for its virtual address space
  tools/kernelsyms.py the struct layouts

Boxes are not to scale (a 108 MB pool and a 4 KB table get the same height);
every box says its address and size.
"""
import os, re, subprocess, sys
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch, Polygon

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "docs", "memory-layout.png")
sys.path.insert(0, os.path.join(ROOT, "tools"))
import kernelsyms as m   # symbols, the link map, struct layouts
m.load_symbols()
LLVM = "/opt/homebrew/opt/llvm/bin"

# Rosé Pine
BG, SURF, OV, HL = "#191724", "#1f1d2e", "#26233a", "#403d52"
INK, MUTE, DIM = "#e0def4", "#908caa", "#6e6a86"
LOVE, GOLD, ROSE, PINE, FOAM, IRIS = "#eb6f92", "#f6c177", "#ebbcba", "#31748f", "#9ccfd8", "#c4a7e7"
KIND = {".text": IRIS, ".rodata": GOLD, ".data": ROSE, ".bss": ROSE}

def size(n):
    for unit, d in (("MB", 1 << 20), ("KB", 1 << 10)):
        if n >= d: return f"{n / d:.1f} {unit}".replace(".0 ", " ")
    return f"{n} B"

def sections():
    out = subprocess.run([f"{LLVM}/llvm-readelf", "-S", "--wide", m.KERNEL], capture_output=True, text=True).stdout
    secs = {}
    for line in out.splitlines():
        p = line.split()
        for i, w in enumerate(p):
            if w in (".text", ".rodata", ".data", ".bss"):
                secs[w] = (int(p[i + 2], 16), int(p[i + 4], 16))
    return secs

SEC = sections()
sym = lambda n: m.by_name[n][0]
heap_start, pool_start, pool_end = sym("__kernel_end"), sym("__pool_start"), sym("__pool_end")

# ---- column data: (label, detail, colour) per box ------------------------------

ram = [("0x4000_0000  firmware / device tree", "QEMU's, before the kernel · 512 KB", DIM)]
for name in (".text", ".rodata", ".data", ".bss"):
    a, n = SEC[name]
    ram.append((f"{a:#x}  kernel {name}", size(n), KIND[name]))
ram += [(f"{heap_start:#x}  kernel heap", f"lib/heap free list · {size(pool_start - heap_start)}", PINE),
        (f"{pool_start:#x}  page pool", f"4 KB pages: page tables, programs · {size(pool_end - pool_start)}", FOAM),
        (f"{pool_end:#x}  end of RAM", "128 MB in all", DIM)]

# The image by source file (from the link map), with the gaps between them.
image = []
prev_end = 0x4008_0000
merged = []
for a, b, f, sec in m.inputs:
    if merged and merged[-1][2] == f and merged[-1][3] == sec and merged[-1][1] == a: merged[-1][1] = b
    else: merged.append([a, b, f, sec])
progs = sorted((v[0], n[5:-6]) for n, v in m.by_name.items() if n.startswith("prog_") and n.endswith("_start"))
for a, b, f, sec in merged:
    if sec not in KIND: continue
    if a - prev_end >= 64: image.append((f"{prev_end:#x}  padding", f"alignment · {size(a - prev_end)}", DIM))
    if f == "boot/programs.S":
        image.append((f"{a:#x}  {f}  ({sec})", f"{len(progs)} embedded ELF files · {size(b - a)}", GOLD))
        half = (len(progs) + 1) // 2
        image.append(("", ", ".join(p for _, p in progs[:half]) + ",\n" + ", ".join(p for _, p in progs[half:]), None))
    else:
        first = f == "boot/entry.S" and a == 0x4008_0000
        what = {"boot/entry.S": "_start: the first instructions + literal pool" if first else "vectors, exception/irq/sync entry",
                "<internal>": "made by the linker: merged strings and constants",
                "boot/cpu.S": "mmu_enable, user_can_read/write, …",
                "boot/font.S": "font.bin: the glyph bitmaps"}.get(f, "")
        image.append((f"{a:#x}  {f}  ({sec})", (what + " · " if what else "") + size(b - a), KIND[sec]))
    prev_end = b

# Globals in .data and .bss, biggest individually, the rest grouped.
lo, hi = SEC[".data"][0], SEC[".bss"][0] + SEC[".bss"][1]
IMPORTANT = {"kernel::tasks", "kernel::kernel_heap", "kernel::task_count", "kernel::current",
             "kernel::free_pages", "kernel::input_line", "kernel::foreground"}
glob = [s for s in m.symbols if lo <= s[0] < hi and s[3] in "bBdD" and s[1]]
globals_ = []
small, small_n = 0, 0
for a, n, name, kind in sorted(glob):
    if n >= 2048 or name in IMPORTANT:
        if small_n: globals_.append(("", f"+ {small_n} small globals · {size(small)}", None)); small, small_n = 0, 0
        what = {"kernel::tasks": "[dynamic]^Task: the list (its Tasks: heap)", "kernel::kernel_heap": "Heap: the kernel heap's free list",
                "kernel::free_pages": "^Free_Page: the pool's free list", "kernel::current": "int: the running task",
                "kernel::task_count": "int", "kernel::input_line": "the line being typed", "kernel::foreground": "int: owns the terminal", "kernel::text": "console text: 65536 × Cell",
                "kernel::framebuffer": "1920×1080 pixels × 4 B", "arch::level1": "kernel's level-1 table",
                "arch::level2": "the RAM GB as 512 × 2 MB"}.get(name, "")
        globals_.append((f"{a:#x}  {name}", (what + " · " if what else "") + size(n), ROSE if a >= SEC[".bss"][0] else ROSE))
    else:
        small += n; small_n += 1
if small_n: globals_.append(("", f"+ {small_n} small globals · {size(small)}", None))
last = max(a + n for a, n, _, _ in glob)
globals_.append((f"{sym('__boot_stack_ram'):#x}  boot stack's RAM", f"used at 0x8001_0000 (stack area) · {size(sym('__kernel_end') - sym('__boot_stack_ram'))}", PINE))

# A program's virtual address space, from its ELF.
out = subprocess.run([f"{LLVM}/llvm-readelf", "-l", "--wide", os.path.join(ROOT, "build", "programs", "sh.elf")],
                     capture_output=True, text=True).stdout
# LOAD  offset vaddr paddr filesz memsz FLAGS align: the flags can be two words ("R E")
segs = [(int(p[2], 16), int(p[5], 16), " ".join(p[6:-1])) for p in (l.split() for l in out.splitlines()) if p and p[0] == "LOAD"]
prog = [("0x0  devices  (entry 0)", "1 GB block · kernel only, never run", DIM),
        ("0x4000_0000  all RAM  (entry 1)", "shared kernel table · kernel only", DIM)]
names = {"R E": ("code", IRIS), "R": ("constants", GOLD), "RW": ("data + .bss", ROSE)}
end = 0
for va, memsz, fl in segs:
    label, col = names.get(fl, (fl, MUTE))
    perm = {"code": "program r-x · kernel r--", "constants": "program r-- · kernel r--", "data + .bss": "program rw- · kernel rw-"}.get(label, "")
    prog.append((f"{va:#x}  sh {label}", f"{perm} · {size(memsz)}", col))
    end = max(end, va + memsz)
brk = (end + 4095) & ~4095
prog += [(f"{brk:#x}  heap", "grows up with sbrk · rw- · up to its heap limit (4 MB default)", PINE),
         (f"{m.USER_STACK_BOTTOM - 4096:#x}  guard page", "unmapped: heap or stack overflow faults", LOVE),
         (f"{m.USER_STACK_BOTTOM:#x}  stack", "4 pages · rw- · grows down", PINE),
         (f"{m.USER_BASE + (1 << 30):#x}  top", "everything above: unmapped", DIM)]

# Struct layouts: (name, size, [(offset, field, type)])
task_types = dict(name="string (ptr, len)", color="u32", sp="uintptr: its trap frame", stack="[]u8: kernel stack",
                  state="Task_State", switches="int", run_ticks="u64", wake_at="u64", label="[8]u8", label_len="int",
                  table="^Page_Table", brk="uintptr", brk_mapped="uintptr", parent="int", exit_code="u64",
                  waiting_for="int", hung_up="bool", heap_base="uintptr", heap_max="uintptr")
structs = [
    ("Task  (kernel/task_sched.odin)", m.TASK_SIZE, [(o, n, task_types[n]) for n, o in sorted(m.TASK.items(), key=lambda x: x[1])]),
    ("Trap_Frame  (kernel/arch/trap.odin)", m.FRAME_SIZE, [(0, "x[31]", "x0 … x30"), (248, "elr", "where it continues (pc)"), (256, "spsr", "flags, EL, IRQ mask"), (264, "fpsr", "FP status"), (272, "fpcr", "FP control"), (280, "sp_el0", "the program's user stack pointer"), (288, "q[32]", "SIMD registers q0 … q31")]),
    ("Heap  (lib/heap)", 32, [(0, "free_list", "^Free_Block"), (8, "ram", "[]u8"), (24, "grow", "proc (sbrk) or nil")]),
    ("Block_Header  (before every allocation)", 16, [(0, "size", "int"), (8, "start", "uintptr")]),
    ("Free_Block  (inside free memory)", 16, [(0, "size", "int"), (8, "next", "^Free_Block")]),
    ("Free_Page  (inside a free pool page)", 8, [(0, "next", "^Free_Page")]),
    ("Page_Table  (kernel/arch/mmu.odin)", 4096, [(0, "entries[512]", "u64: address + flag bits")]),
    ("Cell  (kernel/screen_console.odin)", 8, [(0, "ch", "u8"), (4, "color", "u32")]),
]

# ---- drawing: physical RAM (left) and one program's virtual memory (right) ----

def P(name): a, n = SEC[name]; return a, n
ta, tn = P(".text"); ra_, rn = P(".rodata"); da, dn = P(".data"); ba, bn = P(".bss")
boot_ram = sym("__boot_stack_ram")
fb = m.by_name["kernel::framebuffer"]; tx = m.by_name["kernel::text"]; tk = m.by_name["kernel::tasks"]
progs_names = ", ".join(p for _, p in progs)

# (address, title, [lines inside the box], colour, [notes to the right], height)
phys = [
 (0x4000_0000, "firmware / device tree", ["QEMU's, 512 KB"], DIM, ["not the kernel's: QEMU puts the device tree here"], 0.8),
 (ta, ".text  — CODE  (" + size(tn) + ")",
  ["boot/entry.S  _start (first instructions) + literal pool",
   "boot/entry.S  vectors (16 slots × 128 B), exception/irq/sync_entry",
   "boot/cpu.S    mmu_enable, user_can_read/write, power_off ...",
   "kernel (Odin) every procedure: kmain, schedule, sync_handler, ..."], IRIS,
  ["same role as a program's code segment", "mapped: 2 MB blocks, kernel rw + x  (no W^X!)"], 2.2),
 (ra_, ".rodata — CONSTANTS  (" + size(rn) + ")",
  ["boot/programs.S  13 embedded program ELFs: " + progs_names[:60],
   "                 " + progs_names[60:],
   "boot/font.S      the font's glyph bitmaps (517 KB)",
   "kernel (Odin)    strings, tables;  <internal>: merged strings"], GOLD,
  ["same role as a program's constants segment", "(but the kernel can write it: no read-only mapping)"], 2.2),
 (da, ".data — INITIALIZED GLOBALS  (" + size(dn) + ")", ["globals with a non-zero start value"], ROSE, ["same role as a program's .data"], 0.8),
 (ba, ".bss — ZEROED GLOBALS  (" + size(bn) + ")",
  [f"arch::level1, arch::level2   the kernel's page tables (4 KB each)",
   f"kernel::text {tx[0]:#x}         console text, 65536 Cells (512 KB)",
   f"kernel::framebuffer {fb[0]:#x}  the screen, 7.9 MB",
   f"kernel::tasks {tk[0]:#x}        the task list: [dynamic]^Task (Tasks in the heap)",
   "kernel_heap, free_pages, current, input_line, ...  (small)"], ROSE,
  ["zeroed by _start at boot (not stored in kernel.elf)", "same role as a program's .bss"], 2.4),
 (boot_ram, "BOOT STACK's RAM  (64 KB)",
  ["the console's (task 0) stack: kmain runs on it",
   "but NOT at this address: mmu_init maps it at 0x8001_0000,",
   "the top of slot 0 of the kernel stack area (right: entry 2)"], PINE,
  ["the hole below it is at 0x8000_xxxx: addresses, not RAM"], 1.4),
 (heap_start, "KERNEL HEAP  (" + size(pool_start - heap_start) + ")  — fixed, never grows",
  ["lib/heap free list. Holds everything the kernel make()s:",
   "• each Task (new) and the tasks list, task names, ...",
   "• free blocks"], PINE,
  ["kernel's equivalent of a program's heap", "no page-table changes: all RAM is mapped once at boot"], 2.0),
 (pool_start, f"PAGE POOL  ({size(pool_end - pool_start)} = {(pool_end - pool_start) // 4096} pages of 4 KB)",
  ["every page a program owns comes from here (page_alloc):",
   "• its page tables: level 1, level 2, level 3",
   "• its code / constants / data pages (copied from its embedded ELF)",
   "• its heap pages (sbrk) and its 4 user-stack pages",
   "• EVERY task's 16 KB kernel stack (4 pages) + stack-area tables",
   "• free pages (Free_Page list)"], FOAM,
  ["programs' memory lives HERE physically", "the kernel sees it at the same address (identity map)"], 2.6),
 (pool_end, "end of RAM", ["128 MB"], DIM, [], 0.6),
]
virt = [
 (0x0, "entry 0: devices (1 GB block)", ["UART, GIC, virtio, ramfb"], DIM, ["kernel only", "in EVERY program's table"], 0.9),
 (0x4000_0000, "entry 1: ALL OF RAM → arch::level2", ["the whole left column, kernel only"], DIM,
  ["so a syscall needs no table switch", "the program itself can't touch it (AP = EL1 only)"], 1.0),
 (0x8000_0000, "entry 2: KERNEL STACKS → arch::kstack_l2", ["128 KB slot per task: [hole][stack at the top]",
   "slot 0 = boot stack, slot n = task n's 16 KB"], DIM,
  ["sh's syscalls run on ITS slot here (SP_EL1)", "the holes are missing entries: they cost no RAM"], 1.3),
]
for va, memsz, fl in segs:
    label, col = names.get(fl, (fl, MUTE))
    perm = {"code": "program r-x, kernel r-- (PXN)", "constants": "program r--", "data + .bss": "program rw-, never executable"}.get(label, "")
    virt.append((va, f"{label.upper()}  ({size(memsz)})", [perm, "from sh's ELF segment (lib/elf + user_elf)"],
                 col, ["→ copied into fresh POOL pages"], 1.2))
virt += [
 (brk, "HEAP — grows UP ↑ with sbrk, up to its limit (4 MB default)", ["std's lib/heap free list; new pages mapped on demand",
   "limit set at spawn (sh: NAME heap=8M); sbrk refuses past Task.heap_max"], PINE,
  ["→ POOL pages, mapped by sbrk", "(the pool keeps 1 MB no heap can take)", "then a huge UNMAPPED gap: costs no tables"], 1.6),
 (m.USER_STACK_BOTTOM - 4096, "GUARD PAGE (unmapped)", ["heap can't grow into it; stack overflow faults here"], LOVE, ["every kernel stack has a hole like it (entry 2)"], 0.9),
 (m.USER_STACK_BOTTOM, "USER STACK (16 KB) — grows DOWN ↓", ["sh's own code uses it at EL0 (SP_EL0)"], PINE,
  ["→ 4 POOL pages", "its KERNEL stack: its slot in entry 2 (above)"], 1.2),
 (m.USER_BASE + (1 << 30), "top: USER_BASE + 1 GB, everything above is unmapped", [], DIM, [], 0.6),
]

W, H = 34, 26
fig = plt.figure(figsize=(W, H), dpi=90, facecolor=BG)
ax = fig.add_axes([0, 0, 1, 1]); ax.set_xlim(0, W); ax.set_ylim(0, H); ax.axis("off")
MONO = "DejaVu Sans Mono"

def stack(x, w, top, rows, title, sub):
    ax.text(x, top + 0.75, title, color=INK, fontsize=17, fontweight="bold", family=MONO)
    ax.text(x, top + 0.3, sub, color=MUTE, fontsize=11.5, family=MONO)
    y, where = top, {}
    for addr, t, lines, col, notes, _ in rows:
        h = 0.62 + 0.34 * (len(lines) + len(notes))   # tall enough for every line: notes are inside the box
        y -= h
        ax.add_patch(FancyBboxPatch((x, y + 0.04), w, h - 0.08, boxstyle="square,pad=0", fc=SURF, ec=col, lw=2))
        ax.text(x - 0.15, y + h - 0.05, f"{addr:#x}", color=MUTE, fontsize=10.5, family=MONO, ha="right", va="top")
        ax.text(x + 0.2, y + h - 0.3, t, color=col, fontsize=12.5, family=MONO, fontweight="bold", va="center")
        for i, l in enumerate(lines):
            ax.text(x + 0.2, y + h - 0.68 - 0.34 * i, l, color=INK, fontsize=10.5, family=MONO, va="center")
        for i, l in enumerate(notes):
            ax.text(x + 0.2, y + h - 0.68 - 0.34 * (len(lines) + i), ("» " if not l.startswith("!!") else "") + l,
                    color=LOVE if l.startswith("!!") else MUTE, fontsize=10.5, family=MONO, va="center", style="italic")
        where[t.split()[0] if not t.startswith("entry") else t[:7]] = (y, y + h)
    return where, y

fig.text(0.01, 0.975, "Bifrost's memory: the kernel and a program have the same shape", color=INK, fontsize=24, fontweight="bold", family=MONO)
fig.text(0.01, 0.955, "Both are ELF images: code, constants, data, .bss, then a stack and a heap added at run time. "
         "Left: real RAM (the kernel's addresses ARE physical). Right: what one program (sh) sees: virtual addresses, mapped by its own page table. "
         "Not to scale.", color=MUTE, fontsize=12, family=MONO)
TOP = H - 2.6
L, _ = stack(3.0, 13.0, TOP, phys, "PHYSICAL RAM (the kernel's view)", "the kernel's own image is the top part; addresses go DOWN the page")
R, vbottom = stack(24.0, 9.6, TOP, virt, "sh's VIRTUAL memory", "same addresses in every program, different pages")

def arrow(a, b, col, text, rad=0.0):
    ax.annotate("", xy=b, xytext=a, arrowprops=dict(arrowstyle="-|>", color=col, lw=1.8, connectionstyle=f"arc3,rad={rad}"))
    if text: ax.text((a[0] + b[0]) / 2, (a[1] + b[1]) / 2 + 0.15, text, color=col, fontsize=10.5, family=MONO, ha="center")

pool = L["PAGE"]; heapk = L["KERNEL"]; bss = L[".bss"]
for key in [k for k in R if k in ("CODE", "CONSTANTS", "DATA", "HEAP", "USER")]:
    y0, y1 = R[key]
    arrow((24.0, (y0 + y1) / 2), (16.05, pool[0] + (pool[1] - pool[0]) * 0.45), FOAM, "", rad=0.08)
ax.text(19.0, pool[1] + 0.4, "sh's page table maps\neach of its pages to\na page in the POOL", color=FOAM, fontsize=11, family=MONO, ha="center")
e1 = R["entry 1"]
arrow((24.0, (e1[0] + e1[1]) / 2), (16.05, (L[".text"][1] + L[".bss"][0]) / 2), MUTE, "", rad=-0.1)
ax.text(20.0, (e1[0] + e1[1]) / 2 - 1.2, "entry 1 maps all of\nthe left column\n(kernel only)", color=MUTE, fontsize=11, family=MONO, ha="center")
e2 = R["entry 2"]
arrow((24.0, (e2[0] + e2[1]) / 2), (16.05, pool[0] + (pool[1] - pool[0]) * 0.3), PINE, "", rad=0.12)
ax.text(17.6, (e2[0] + e2[1]) / 2 - 5.2, "task kernel stacks:\npool pages, mapped\ninto entry 2's slots", color=PINE, fontsize=11, family=MONO, ha="center")

# The comparison, spelled out
cmp = ["SAME SHAPE, DIFFERENT RULES",
       "",
       "                kernel                       a program (sh)",
       "addresses       physical (identity map)      virtual (its own table)",
       "code/consts     writable + executable        r-x / r-- per 4 KB page",
       "stack(s)        boot stack + one 16 KB       one user stack (pool pages)",
       "                kernel stack PER TASK        + its kernel stack",
       "                (slots at 0x8000_0000)       (its slot there)",
       "guard           a hole below every stack     a hole between heap and stack",
       "heap            fixed range, never grows     grows with sbrk",
       "heap pages      mapped once at boot          mapped one by one",
       "who loads it    QEMU copies kernel.elf       the kernel checks + maps its ELF",
       "is it a task?   NO: its code runs on behalf  yes (task 3)",
       "                of whichever task is current",
       "visible in      every program's table        only its own table",
       "                (entries 0, 1, 2; EL1 only)"]
for i, l in enumerate(cmp):
    ax.text(3.0, 2.9 - 0.0 - i * 0.0 + 0.0, "", color=INK)
y = vbottom - 0.9
for i, l in enumerate(cmp):
    ax.text(23.2, y - i * 0.36, l, color=INK if i else GOLD, fontsize=11 if i else 13, family=MONO,
            fontweight="bold" if i in (0, 2) else "normal")

fig.savefig(OUT, facecolor=BG)
print("wrote", OUT)

#!/usr/bin/env python3
"""Draw the kernel's memory layout as a PNG, from the addresses in build/kernel.elf.

    python3 tools/memory-map.py [out.png]      (needs matplotlib)

Blocks are NOT drawn to scale (sizes go from bytes to a gigabyte); every block
is labelled with its real address range and size.
"""
import re, subprocess, sys, os
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import Rectangle, Polygon

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ELF = os.path.join(ROOT, "build", "kernel.elf")
OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "docs", "memory-layout.png")
LLVM = "/opt/homebrew/opt/llvm/bin"

def tool(name):
    p = os.path.join(LLVM, name)
    return p if os.path.exists(p) else name

# ---- read the addresses ------------------------------------------------------
syms = {}
for line in subprocess.run([tool("llvm-nm"), "-S", ELF], capture_output=True, text=True).stdout.splitlines():
    parts = line.split()
    if len(parts) == 4: syms[parts[3]] = (int(parts[0], 16), int(parts[1], 16))
    elif len(parts) == 3: syms[parts[2]] = (int(parts[0], 16), 0)

secs = {}
for line in subprocess.run([tool("llvm-readelf"), "-S", "--wide", ELF], capture_output=True, text=True).stdout.splitlines():
    m = re.match(r"\s*\[\s*\d+\]\s+(\S+)\s+\S+\s+([0-9a-f]+)\s+[0-9a-f]+\s+([0-9a-f]+)", line)
    if m and int(m.group(2), 16): secs[m.group(1)] = (int(m.group(2), 16), int(m.group(3), 16))

def addr(name): return syms[name][0]
def size(name): return syms[name][1]

KB, MB, GB = 1 << 10, 1 << 20, 1 << 30
RAM_START, RAM_END = 0x4000_0000, 0x4800_0000
pool_start, pool_end = addr("__pool_start"), addr("__pool_end")
USER_BASE = 0x1_0000_0000          # kernel/mem_vm.odin (from the Makefile)
USER_STACK_TOP, USER_STACK = USER_BASE + MB, 16 * KB
# The example program: `heap`, the one that uses its heap (programs/heap).
prog_bin = os.path.join(ROOT, "build", "programs", "heap.bin")
prog_size = os.path.getsize(prog_bin) if os.path.exists(prog_bin) else 16 * KB
code_end = USER_BASE + ((prog_size + 4095) // 4096) * 4096   # heap_start(image), kernel/mem_vm.odin
HEAP_EXAMPLE = 48 * KB                                         # what `run heap` grows it to
heap_end = code_end + HEAP_EXAMPLE
stack_bottom = USER_STACK_TOP - USER_STACK
heap_limit = stack_bottom - 4 * KB                             # USER_HEAP_LIMIT: one guard page below the stack

def human(n):
    for unit, div in (("GB", GB), ("MB", MB), ("KB", KB)):
        if n >= div:
            v = n / div
            return f"{v:.0f} {unit}" if v >= 10 or v == int(v) else f"{v:.1f} {unit}"
    return f"{n} B"

def hx(a):  # 0x4008_0000, 0x1_0000_0000: groups of 4 hex digits from the right
    h = f"{a:08x}"
    groups = [h[max(0, i - 4):i] for i in range(len(h), 0, -4)][::-1]
    return "0x" + "_".join(groups)

# ---- colours (by who may access the memory) ---------------------------------
K_CODE, K_DATA, K_BSS = "#3f6fc8", "#5b8ae0", "#86a9ec"
K_STACK, K_HEAP = "#a9c1f2", "#cfdcf8"
U_CODE, U_STACK, U_FREE, U_HEAP = "#43a047", "#8bc34a", "#dcedc8", "#f9a825"
DEVICE, NORAM, UNMAPPED, LEAK, DTB = "#9e9e9e", "#e6e6e6", "#ffffff", "#e53935", "#d7ccc8"

# Each block: (label, start, end, colour, weight, note, hatch)
# weight = drawn height (not to scale).
col_all = [
    ("Devices", 0, RAM_START, DEVICE, 5,
     "device memory, kernel only,\nnever executable:\n"
     "GICD   0x0800_0000\nGICR   0x080a_0000\nUART   0x0900_0000\n"
     "fw_cfg 0x0902_0000\nvirtio 0x0a00_0000", None),
    ("RAM (-m 128M)", RAM_START, RAM_END, K_HEAP, 5, "see the middle column", None),
    ("no RAM behind it", RAM_END, 2 * GB, NORAM, 2.5,
     "mapped by the page table as RAM, but nothing is there", "//"),
    ("unmapped", 2 * GB, 1 << 39, UNMAPPED, 2.5,
     "translation fault (the CRASH_TEST address 0xdead0000 is here)", "xx"),
]

bss_start, bss_end, stack_top = addr("__bss_start"), addr("__bss_end"), addr("__stack_top")
text_s, text_n = secs[".text"]
ro_s, ro_n = secs[".rodata"]
fb, fb_n = addr("kernel::framebuffer"), size("kernel::framebuffer")
tb, tb_n = addr("kernel::text"), size("kernel::text")
col_ram = [
    ("below the kernel", RAM_START, text_s, DTB, 1.0, "QEMU puts its device tree here (unused)", None),
    ("kernel .text", text_s, text_s + text_n, K_CODE, 1.2, "kernel code", None),
    (".rodata, .data", ro_s, bss_start, K_DATA, 1.0, "constants, initialized globals", None),
    ("page tables, keyboard queue", bss_start, tb, K_BSS, 0.9, ".bss: level1, level2, virtqueue", None),
    ("text buffer", tb, tb + tb_n, K_BSS, 1.0, ".bss: everything ever printed", None),
    ("framebuffer", fb, fb + fb_n, K_BSS, 1.6, ".bss: 1920 x 1080 pixels, shown by ramfb", None),
    ("task table, other globals", fb + fb_n, bss_end, K_BSS, 0.8, ".bss", None),
    ("boot stack", bss_end, stack_top, K_STACK, 1.0, "the shell task's kernel stack (64 KB)", None),
    ("kernel heap", stack_top, pool_start, K_HEAP, 3.0,
     "your allocator: other tasks' kernel stacks,\ntask names, shell strings, ...", None),
    ("page pool", pool_start, pool_end, U_FREE, 2.0,
     "4 KB pages, handed out one by one: programs'\ncode, data, heaps and stacks, and their page tables.\n"
     "Kernel-only in the kernel's map; a program\nreaches ITS pages only via its own table (right)", None),
]

col_user = [
    ("code + data", USER_BASE, code_end, U_CODE, 1.3,
     f"copied in by load_program ({human(prog_size)} for `heap`)\nfrom the program's bytes; EL0 rwx", None),
    ("heap", code_end, heap_end, U_HEAP, 1.5,
     "starts EMPTY at the first page after the image;\nGROWS UP: sbrk maps fresh pool pages at brk.\n"
     "std's allocator (make/append/free) splits it\ninto blocks. (48 KB: what `run heap` uses)", None),
    ("unmapped gap", heap_end, heap_limit, UNMAPPED, 2.2,
     "no pages yet: room for the heap to grow into.\nTouching it is a translation fault (peek)", "xx"),
    ("guard page", heap_limit, stack_bottom, UNMAPPED, 0.6,
     "never mapped: sbrk stops below it\n(USER_HEAP_LIMIT); stack overflow faults here", "xx"),
    ("stack", stack_bottom, USER_STACK_TOP, U_STACK, 1.2,
     "4 pages, read/write, never executable;\ngrows DOWN from USER_STACK_TOP", None),
    ("unmapped", USER_STACK_TOP, 2 ** 39, UNMAPPED, 2.0,
     "devices + RAM (0-2 GB) ARE in the table,\nbut EL1 only: the kernel, reachable during\nsystem calls, out of the program's reach", "xx"),
]

# ---- drawing -----------------------------------------------------------------
fig, ax = plt.subplots(figsize=(22, 13.5), dpi=110)
ax.set_xlim(0, 22); ax.set_ylim(0, 13.5); ax.axis("off")
TOP, BOTTOM, W = 12.2, 1.6, 2.4

def draw(x, blocks, title):
    total = sum(b[4] for b in blocks)
    unit = (TOP - BOTTOM) / total
    y, pos = TOP, {}
    ax.text(x + W / 2, TOP + 0.35, title, ha="center", va="bottom", fontsize=13, fontweight="bold")
    for label, s, e, colour, wgt, note, hatch in blocks:
        h = wgt * unit
        ax.add_patch(Rectangle((x, y - h), W, h, facecolor=colour, edgecolor="#333", lw=0.8, hatch=hatch))
        box = dict(facecolor="white", edgecolor="none", pad=1.5) if hatch else None
        ax.text(x + W / 2, y - h / 2, f"{label}\n{human(e - s)}", ha="center", va="center", fontsize=8.6,
                fontweight="bold", color="white" if colour in (K_CODE, K_DATA, U_CODE) else "#111", bbox=box)
        ax.text(x - 0.08, y, hx(s), ha="right", va="center", fontsize=7.4, family="monospace", color="#333")
        if note:
            ax.text(x + W + 0.12, y - h / 2, note, ha="left", va="center", fontsize=7.6, color="#333")
        pos[label] = (y, y - h)
        y -= h
    ax.text(x - 0.08, y, hx(blocks[-1][2]) if blocks[-1][2] < (1 << 39) else "", ha="right",
            va="center", fontsize=7.4, family="monospace", color="#333")
    return pos

p1 = draw(1.4, col_all, "Whole address space")
p2 = draw(8.9, col_ram, "RAM, 0x4000_0000 – 0x4800_0000")
p3 = draw(16.3, col_user, "ONE program's virtual memory")

def zoom(src, x_src, dst_top, dst_bot, x_dst):
    (t, b) = src
    ax.add_patch(Polygon([(x_src, t), (x_dst, dst_top), (x_dst, dst_bot), (x_src, b)],
                         closed=True, facecolor="#000", alpha=0.05, edgecolor="#777", lw=0.6, ls="--"))

zoom(p1["RAM (-m 128M)"], 1.4 + W, TOP, BOTTOM, 8.9)
ax.text(16.3 + W / 2, TOP + 0.05, "every program: these same addresses, its own pages", ha="center",
        va="bottom", fontsize=8.5, color="#2e7d32")
ax.annotate("a program's pages come from the pool,\nscattered anywhere in it", xy=(8.9 + W, (p2["page pool"][0] + p2["page pool"][1]) / 2),
            xytext=(12.6, 3.4), fontsize=8.5, color="#2e7d32", arrowprops=dict(arrowstyle="->", color="#2e7d32"))

legend = [(K_CODE, "kernel code / data (EL1 only)"), (K_BSS, "kernel .bss (zeroed at boot, not in the file)"),
          (K_HEAP, "kernel heap (EL1 only)"), (U_CODE, "program code + data (EL0)"),
          (U_HEAP, "program heap (EL0, grows via sbrk)"),
          (U_STACK, "program stack (EL0)"), (DEVICE, "device registers (EL1 only)"),
          (U_FREE, "page pool (EL1 only in the kernel map)"), (UNMAPPED, "unmapped")]
for i, (c, t) in enumerate(legend):
    x = 0.6 + (i % 5) * 4.3; y = 0.95 - (i // 5) * 0.45
    ax.add_patch(Rectangle((x, y - 0.13), 0.4, 0.28, facecolor=c, edgecolor="#333", lw=0.6))
    ax.text(x + 0.55, y, t, va="center", fontsize=9)
ax.text(11, 13.25, "Memory layout of the kernel, from build/kernel.elf (not to scale: every block is labelled "
        "with its real start address and size; addresses grow downward)", ha="center", fontsize=11, color="#333")

fig.savefig(OUT, bbox_inches="tight")
print("wrote", OUT)

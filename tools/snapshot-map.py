"""Draw a snapshot of a RUNNING Bifrost: docs/kernel-snapshot.png and docs/page-tables.png.

    python3 tools/snapshot-map.py [out.png]      (needs matplotlib; run `make` first)

It boots the kernel in QEMU (software CPU, no window), types a few commands so
several tasks are alive (a second clock, spin, counter), pauses the machine and
saves all 128 MB of RAM to a file. Then it reads that RAM the way the kernel
does: the `tasks` array, each task's kernel stack and trap frame, the kernel
heap's blocks, and every page-table tree. Nothing is invented: every address
in the picture was read from the dump.

    --dump FILE   reuse a dump from an earlier run instead of booting QEMU
"""
import bisect, os, socket, struct, subprocess, sys, tempfile, time
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch, FancyArrowPatch, Rectangle

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import kernelsyms as m
m.load_symbols()

args = [a for a in sys.argv[1:]]
DUMP = None
if "--dump" in args:
    i = args.index("--dump"); DUMP = args[i + 1]; del args[i:i + 2]
OUT = args[0] if args else os.path.join(ROOT, "docs", "kernel-snapshot.png")
COMMANDS = ["spawn", "spin &", "counter &"]   # what the snapshot has running

# ---- 1. capture ---------------------------------------------------------------

def qemu_command(serial, monitor):
    out = subprocess.run(["make", "-s", "-n", "run", "ACCEL=tcg"], cwd=ROOT, capture_output=True, text=True).stdout
    line = next(l for l in out.splitlines() if "qemu-system-aarch64" in l)
    line = line[line.index("qemu-system-aarch64"):]
    return line.replace("-serial stdio", f"-serial file:{serial} -display none -monitor unix:{monitor},server,nowait")

def monitor(sock, cmd, wait=0.1):
    sock.sendall((cmd + "\n").encode()); time.sleep(wait)

def type_line(sock, text):
    keys = {" ": "spc", "&": "shift-7", "=": "equal"}
    for ch in text:
        monitor(sock, "sendkey " + keys.get(ch, ch), 0.07)
    monitor(sock, "sendkey ret", 1.2)

def capture(dump):
    tmp = tempfile.mkdtemp(prefix="bifrost-snap-")
    mon, serial = os.path.join(tmp, "mon.sock"), os.path.join(tmp, "serial.txt")
    q = subprocess.Popen(qemu_command(serial, mon), shell=True, cwd=ROOT, preexec_fn=os.setsid)
    try:
        time.sleep(3)
        s = socket.socket(socket.AF_UNIX); s.connect(mon)
        for c in COMMANDS: type_line(s, c)
        monitor(s, "stop", 0.5)
        monitor(s, f'pmemsave 0x40000000 {m.RAM_SIZE:#x} "{dump}"', 4)
        s.close()
    finally:
        os.killpg(q.pid, 15); q.wait()
    if not os.path.exists(dump) or os.path.getsize(dump) != m.RAM_SIZE:
        sys.exit("snapshot-map: QEMU didn't save the RAM dump")

if DUMP is None:
    DUMP = os.path.join(tempfile.mkdtemp(prefix="bifrost-snap-"), "ram.dump")
    capture(DUMP)
RAM = open(DUMP, "rb").read()

# ---- 2. decode ----------------------------------------------------------------

BASE = m.RAM_BASE
def q64(a): return struct.unpack_from("<Q", RAM, a - BASE)[0]
def raw(a, n): return RAM[a - BASE:a - BASE + n]
def sym(n): return m.by_name[n][0]

code_syms = sorted((s[0], s[2]) for s in m.symbols if s[3] in "tT")
code_addrs = [a for a, _ in code_syms]
def code_name(a):
    i = bisect.bisect_right(code_addrs, a) - 1
    return code_syms[i][1].replace("kernel::", "") if i >= 0 else "?"

def walk(table, level, va0, stop):
    out, span = [], {1: 1 << 30, 2: 2 << 20, 3: 4096}[level]
    for e in range(512):
        v = q64(table + 8 * e)
        if not v & 1: continue
        pa = v & 0x0000_FFFF_FFFF_F000
        if level < 3 and v & 2:
            out.append(dict(e=e, va=va0 + e * span, kind="table", to=pa,
                            sub=None if pa in stop else walk(pa, level + 1, va0 + e * span, stop)))
        else:
            out.append(dict(e=e, va=va0 + e * span, kind="block" if level < 3 else "page", pa=pa, v=v))
    return out

L1, L2 = sym("arch::level1"), sym("arch::level2")
KL2, KL3 = sym("arch::kstack_l2"), sym("arch::kstack_l3")
KAREA, KSLOT = 0x8000_0000, 128 * 1024
kernel_tree = walk(L1, 1, 0, set())

def translate(va):
    """The physical address of kernel virtual address `va`, walking arch::level1 like the MMU."""
    t = L1
    for level, shift in ((1, 30), (2, 21), (3, 12)):
        v = q64(t + 8 * ((va >> shift) & 511))
        if not v & 1: return None
        pa = v & 0x0000_FFFF_FFFF_F000
        if level == 3 or not v & 2: return pa + (va & ((1 << shift) - 1))
        t = pa
def qv(va): pa = translate(va); return None if pa is None else q64(pa)

STATES = ["Ready", "Running", "Sleeping", "Blocked", "Zombie", "Done"]
tasks, current = [], q64(sym("kernel::current"))
tasks_sym = sym("kernel::tasks")                     # [dynamic]^Task: data, len, cap, allocator
list_data, list_len, list_cap = q64(tasks_sym), q64(tasks_sym + 8), q64(tasks_sym + 16)
for i in range(q64(sym("kernel::task_count"))):
    t = q64(list_data + 8 * i)                       # the Task itself: its own heap block
    f = lambda k: q64(t + m.TASK[k])
    d = dict(i=i, addr=t, name=raw(f("name"), q64(t + 8)).decode(errors="replace"), name_ptr=f("name"),
             state=STATES[q64(t + m.TASK["state"]) & 0xFF], sp=f("sp"), stack=f("stack"), stack_len=q64(t + 40),
             table=f("table"), brk=f("brk"), heap_base=f("heap_base"), heap_max=f("heap_max"))
    if d["state"] != "Done" and i != current:
        sp = d["sp"]
        d["frame"] = dict(elr=qv(sp + 248), spsr=qv(sp + 256), sp_el0=qv(sp + 280))
    tasks.append(d)

kh = sym("kernel::kernel_heap")
heap_free_head, heap_lo, heap_len = q64(kh), q64(kh + 8), q64(kh + 16)
heap_hi = heap_lo + heap_len
heap_free = []
p = heap_free_head
while p:
    heap_free.append((p, q64(p))); p = q64(p + 8)
heap_used, pos = [], heap_lo
for fs, fsz in heap_free + [(heap_hi, 0)]:
    while pos < fs:                       # used blocks run back to back up to the next free one
        u = pos + 16
        while u < fs and q64(u - 8) != pos: u += 16   # header.start points back at the block's start
        if u >= fs: break
        n = q64(u - 16)
        heap_used.append(dict(start=pos, user=u, size=n, end=(u + n + 15) & ~15, data=raw(u, n)))
        pos = (u + n + 15) & ~15
    pos = fs + fsz

for t in tasks:
    if t["table"] and t["state"] != "Done": t["tree"] = walk(t["table"], 1, 0, {L2, KL2})
active = q64(sym("kernel::active_table"))
free_pages, page_total = q64(sym("kernel::free_count")), q64(sym("kernel::page_total"))
boot_ram = sym("__boot_stack_ram")

def perms(v, level3=True):
    ap, uxn, pxn = (v >> 6) & 3, (v >> 54) & 1, (v >> 53) & 1
    user = ap in (1, 3); ro = ap in (2, 3)
    s = ("r" + ("-" if ro else "w") + ("-" if uxn else "x")) if user else "---"
    k = "r" + ("-" if ro else "w") + ("-" if pxn else "x")
    return f"prog {s} · kernel {k}"

# ---- 3. draw ------------------------------------------------------------------

BG, SURF, OV, HL = "#191724", "#1f1d2e", "#26233a", "#403d52"
INK, MUTE, DIM = "#e0def4", "#908caa", "#6e6a86"
LOVE, GOLD, ROSE, PINE, FOAM, IRIS = "#eb6f92", "#f6c177", "#ebbcba", "#31748f", "#9ccfd8", "#c4a7e7"
plt.rcParams.update({"font.family": "monospace", "text.color": INK})

W, H = 44, 22.6
fig = plt.figure(figsize=(W, H), dpi=90, facecolor=BG)
ax = fig.add_axes([0, 0, 1, 1]); ax.set_xlim(0, W); ax.set_ylim(H, 0); ax.axis("off")

def size(n):
    for unit, d in (("MB", 1 << 20), ("KB", 1 << 10)):
        if n >= d: return f"{n / d:.1f} {unit}".replace(".0 ", " ")
    return f"{n} B"

def text(x, y, s, col=INK, fs=13, w="normal", ha="left", va="top", style="normal"):
    ax.text(x, y, s, color=col, fontsize=fs, fontweight=w, ha=ha, va=va, fontstyle=style)

def box(x, y, w, h, col, title=None, lines=(), fs=12, fill=SURF, hole=False, tfs=None):
    ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0,rounding_size=0.08",
                                fc=BG if hole else fill, ec=col, lw=2.2 if not hole else 1.8,
                                ls=(0, (4, 3)) if hole else "-"))
    ty = y + 0.14
    if title:
        text(x + 0.18, ty, title, col, tfs or fs + 1, "bold"); ty += 0.36 * (tfs or fs + 1) / 13
    for l in lines:
        c, l = (l if isinstance(l, tuple) else (INK, l))
        text(x + 0.18, ty, l, c, fs); ty += 0.32 * fs / 12

def arrow(a, b, col, rad=0.0, lw=2.0, label=None, lpos=0.5):
    ax.add_patch(FancyArrowPatch(a, b, arrowstyle="-|>", mutation_scale=18, color=col, lw=lw,
                                 connectionstyle=f"arc3,rad={rad}", alpha=0.95))
    if label:
        lx, ly = a[0] + (b[0] - a[0]) * lpos, a[1] + (b[1] - a[1]) * lpos
        text(lx, ly, label, col, 11, ha="center", va="center")

def heading(x, y, s, sub=None):
    text(x, y, s, GOLD, 19, "bold")
    if sub: text(x, y + 0.5, sub, MUTE, 12)

TASK_COL = {"console": GOLD, "clock": FOAM, "idle": DIM, "sh": IRIS, "spin": LOVE, "counter": ROSE}
def tcol(name): return TASK_COL.get(name.rstrip("0123456789"), FOAM)

running = tasks[current]["name"]
text(0.5, 0.35, f"BIFROST, PAUSED: what the kernel's memory looks like with {sum(t['state'] != 'Done' for t in tasks)} tasks alive", INK, 24, "bold")
text(0.5, 1.05, f"read from a real RAM dump (QEMU pmemsave) after typing: {' · '.join(COMMANDS)}   ·   "
                f"running at the pause: task {current} ({running})   ·   pool pages free: {free_pages} of {page_total}", MUTE, 14)

# ---- column A: RAM in address order ----
AX, AW = 0.5, 8.6
heading(AX, 1.8, "PHYSICAL RAM", "address order, not to scale")
fb = m.by_name["kernel::framebuffer"]
bss = sym("__bss_start")
heap_bytes = sum(u['end'] - u['start'] for u in heap_used)
rows = [
    (0x40080000, "kernel image", [".text  .rodata  .data", "code, font, programs' ELF files"], IRIS, 1.3),
    (bss, ".bss: the kernel's globals", [f"crash_stack 16K  ·  arch::level1 {L1:#x}", f"arch::level2 {L2:#x} (RAM)",
                                         f"arch::kstack_l2/_l3 {KL2:#x} (stack area)",
                                         f"kernel_heap (the Heap struct) {kh:#x}", f"framebuffer {size(fb[1])} {fb[0]:#x}",
                                         f"tasks: the list's header {tasks_sym:#x}"], ROSE, 2.65),
    (boot_ram, "BOOT STACK's RAM (64 KB)", ["used at 0x8001_0000: slot 0", "of the stack area → column B"], GOLD, 1.08),
    (heap_lo, f"KERNEL HEAP ({size(heap_len)})", [f"{len(heap_used)} blocks used ({size(heap_bytes)}): the Tasks,", "the tasks list, names → column C"], PINE, 1.08),
    (sym("__pool_start"), f"PAGE POOL ({size(sym('__pool_end') - sym('__pool_start'))})", [f"{page_total - free_pages} pages used: kernel stacks,", "programs' tables, code, stacks → B, D"], IRIS, 1.08),
    (0x48000000, "end of RAM", [], DIM, 0.45),
]
y = 2.8
for a, title, lines, col, h in rows:
    text(AX, y + 0.05, f"{a:#x}", MUTE, 11)
    box(AX + 1.75, y, AW - 1.75, h, col, title, lines, fs=11)
    y += h + 0.18
text(AX, y + 0.15, "Note:", GOLD, 13, "bold")
for i, l in enumerate(["• no guards in RAM any more: every hole",
                       "  is in the stack AREA (column B), made",
                       "  of addresses with nothing behind them",
                       "• each task's stack RAM = 4 pool pages,",
                       "  mapped into its slot when it's created",
                       "• the Tasks are heap blocks; the list",
                       "  of pointers to them is one too"]):
    text(AX, y + 0.6 + 0.36 * i, l, INK, 11.5)

# ---- column B: the kernel stack area (virtual) ----
BX, BW = 9.9, 10.6
heading(BX, 1.8, "KERNEL STACK AREA  0x8000_0000 (virtual)", "level1 entry [2] · 128 KB slot per task: [hole][stack] · RAM behind the stack only")

def frame_lines(t):
    if "frame" not in t:
        return [(LOVE, "RUNNING: no saved frame, its registers are in the CPU")]
    fr = t["frame"]; el0 = (fr["spsr"] & 0xF) == 0
    if el0:
        return [(MUTE, f"trap frame @ sp {t['sp']:#x} (800 B)"),
                (INK, f"elr {fr['elr']:#x}: back to the PROGRAM (EL0)"),
                (INK, f"sp_el0 {fr['sp_el0']:#x}: its user stack")]
    return [(MUTE, f"trap frame @ sp {t['sp']:#x} (800 B)"),
            (INK, f"elr {fr['elr']:#x}: kernel, in {code_name(fr['elr'])}"),
            (INK, "spsr: EL1 (a kernel task)")]

def backing(lo, hi):
    pas = [translate(va) for va in range(lo, hi, 4096)]
    if all(p is None for p in pas): return "RAM: none mapped"
    if all(p is not None and p - pas[0] == k * 4096 for k, p in enumerate(pas)):
        return f"RAM: {pas[0]:#x} … (contiguous, {len(pas)} pages)"
    return "RAM: " + " ".join(f"{p:#x}" if p else "—" for p in pas)

def stack_box(x, y, w, h, lo, hi, t, title):
    col = tcol(t["name"]) if t else HL
    used = hi - t["sp"] if t and t.get("sp") and lo <= t["sp"] < hi else 0
    ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0,rounding_size=0.08", fc=SURF, ec=col, lw=2.2))
    frac = min(1, used / (hi - lo)) if used else 0
    if frac:  # how deep the stack is right now (bottom of the box = its top)
        ax.add_patch(Rectangle((x + w - 0.55, y + h - frac * h), 0.4, frac * h, fc=col, ec="none", alpha=0.85))
    ty = y + 0.12
    text(x + 0.18, ty, title, col, 12.5, "bold"); ty += 0.36
    text(x + 0.18, ty, backing(lo, hi), FOAM, 10.5); ty += 0.31
    if t:
        text(x + 0.18, ty, f"task {t['i']}  {t['name']}  · {t['state']} · {used} B in use", INK, 11); ty += 0.31
        for c, l in frame_lines(t):
            text(x + 0.18, ty, l, c, 10.5); ty += 0.29
    else:
        text(x + 0.18, ty, "no task now: the pages wait for the next task in this slot", MUTE, 11)
    return (x + w, y + h / 2)

def slot_stack(n):
    hi = KAREA + (n + 1) * KSLOT
    return hi - (0x10000 if n == 0 else 0x4000), hi

y = 2.8
hole_h, st_h = 0.36, 1.88
stack_anchor = {}
mapped_slots = [n for n in range(512) if translate(slot_stack(n)[0]) is not None]
for n in mapped_slots:
    lo, hi = slot_stack(n)
    slot_lo = KAREA + n * KSLOT
    box(BX + 1.75, y, BW - 1.75, hole_h, LOVE, None, hole=True)
    text(BX + 1.95, y + 0.06, f"HOLE {size(lo - slot_lo)}: no entry, no RAM → any access faults", LOVE, 10.5)
    text(BX, y + 0.03, f"{slot_lo:#x}", MUTE, 10.5)
    y += hole_h + 0.05
    t = next((t for t in tasks if t["stack"] == lo), None)
    text(BX, y + 0.03, f"{lo:#x}", MUTE, 10.5)
    title = f"slot {n}: " + ("BOOT STACK 64 KB" if n == 0 else "16 KB")
    h = st_h if t else 0.85
    a = stack_box(BX + 1.75, y, BW - 1.75, h, lo, hi, t, title)
    if t: stack_anchor[t["i"]] = a
    y += h + 0.12
last = mapped_slots[-1] + 1
text(BX, y + 0.02, f"{KAREA + last * KSLOT:#x} … {KAREA + (1 << 30):#x}: slots {last}..8191, nothing mapped", MUTE, 10.5)

# ---- column C: the kernel heap, block by block ----
CX, CW = 21.3, 9.4
heading(CX, 1.8, "THE KERNEL HEAP, block by block", f"{heap_lo:#x} …  ·  free_list → {heap_free_head:#x}  ·  block = 16 B header + data")
y = 2.8
by_addr = {t["addr"]: t for t in tasks}
names = {t["name_ptr"]: t for t in tasks}
task_anchor = {}
for u in heap_used:
    hy = y
    if u["user"] in by_addr:
        t = by_addr[u["user"]]; col = tcol(t["name"]); h = 1.3
        lines = [f"name  → {t['name_ptr']:#x}" + ("  (a constant, .rodata)" if t["name_ptr"] < heap_lo else "  (a heap block below)"),
                 f"stack → {t['stack']:#x}  (its slot in column B)",
                 f"table → {t['table']:#x}  (pool: column D)" if t["table"] else "table → nil: the kernel's own tree"]
        box(CX, hy, CW, h, col, f"{u['user']:#x}  Task  = tasks[{t['i']}]  {t['name']} · {t['state']}", lines, fs=10.5, tfs=12)
        task_anchor[t["i"]] = (CX, hy + h / 2)
        y += h + 0.08
    else:
        if u["user"] == list_data:
            col, what = GOLD, f"the tasks LIST: {list_len} pointers (room for {list_cap}) → the Task blocks"
        elif u["user"] in names:
            t = names[u["user"]]; col, what = tcol(t["name"]), f"\"{u['data'].decode(errors='replace')}\"  tasks[{t['i']}]'s name"
        else:
            col, what = DIM, f"{u['size']} B (other)"
        ax.add_patch(Rectangle((CX, hy), CW, 0.4, fc=SURF, ec=col, lw=1.6))
        text(CX + 0.15, hy + 0.07, f"{u['user']:#x}  {what}  ({u['end'] - u['start']} B)", col, 10.5)
        y += 0.46
for fs_, fsz in heap_free:
    h = 0.85 if fsz > 1 << 20 else 0.4
    box(CX, y, CW, h, PINE, f"FREE  {fs_:#x}  Free_Block{{size = {size(fsz)}}}",
        [f"everything else: the rest of the {size(heap_hi - heap_lo)}"] if h > 0.5 else [], fs=10.5, tfs=11)
    y += h + 0.08
text(CX, y + 0.05, "make/new in the kernel → first fit in this list, with IRQs masked", MUTE, 11)
for i, a in stack_anchor.items():  # Task.stack → its slot
    if i in task_anchor:
        arrow((CX, task_anchor[i][1]), a, tcol(tasks[i]["name"]), rad=0.0, lw=1.3)

# ---- column D: page tables ----
DX, DW = 31.6, 12.0
heading(DX, 1.8, "PAGE TABLES", "every table is one 4 KB page of 512 entries")
y = 2.8
box(DX, y, DW, 1.6, ROSE, f"KERNEL  arch::level1  {L1:#x}", [
    "[0]  1 GB block → devices (UART, GIC, virtio, ramfb) · kernel only",
    f"[1]  → arch::level2 {L2:#x}: RAM, virtual = physical",
    f"[2]  → arch::kstack_l2 {KL2:#x}: the kernel stack area",
    "     every program's [0] [1] [2] are copies: the SAME tables"], fs=11)
y += 1.75
l2 = next(e for e in kernel_tree if e["e"] == 1)["sub"]
blocks = [e for e in l2 if e["kind"] == "block"]
box(DX, y, DW, 0.75, ROSE, f"arch::level2  {L2:#x}", [
    f"entries [{blocks[0]['e']}..{blocks[-1]['e']}]: {len(blocks)} blocks of 2 MB = all RAM · the rest: empty"], fs=11)
y += 0.9
ks = next(e for e in kernel_tree if e["e"] == 2)["sub"]
box(DX, y, DW, 0.75, ROSE, f"arch::kstack_l2  {KL2:#x}", [
    "entries " + ", ".join(f"[{e['e']}] → L3 {e['to']:#x}" for e in ks) + "  (16 slots each) · rest: empty"], fs=11)
y += 0.9
for e in ks:  # each level-3 table of the stack area: 512 entries = 16 slots of 32 pages
    where = "in .bss (kstack_l3)" if e["to"] == KL3 else "a pool page"
    text(DX, y, f"L3 {e['to']:#x} ({where}): slots {e['e'] * 16}..{e['e'] * 16 + 15}", ROSE, 11.5, "bold"); y += 0.4
    valid = {x["e"] for x in e["sub"]}
    for i in range(512):
        ax.add_patch(Rectangle((DX + i * DW / 512, y), DW / 512, 0.38, fc=PINE if i in valid else BG, ec="none"))
    for k in range(17):
        ax.add_patch(Rectangle((DX + k * 32 * DW / 512 - 0.005, y - 0.05), 0.01, 0.48, fc=HL, ec="none"))
    for k in range(16):
        text(DX + (k * 32 + 16) * DW / 512, y + 0.43, str(e["e"] * 16 + k), MUTE, 8.5, ha="center")
    ax.add_patch(Rectangle((DX, y), DW, 0.38, fc="none", ec=HL, lw=1))
    y += 0.85
text(DX, y - 0.1, "teal = a mapped stack page · dark = HOLE · one cell group per 128 KB slot", MUTE, 10.5); y += 0.4

# programs' trees
for t in tasks:
    if "tree" not in t: continue
    col = tcol(t["name"])
    l1 = t["tree"]
    e4 = next(e for e in l1 if e["e"] == 4)
    l2e = e4["sub"]
    code_t = next(e for e in l2e if e["e"] == 0); stack_t = next(e for e in l2e if e["e"] == 511)
    pages = lambda tt: tt["sub"]
    n_pool = 3 + len(l2e) - 1 + sum(len(pages(x)) for x in l2e)
    lines = [(ROSE, f"[0] [1] [2] = the kernel's: devices, RAM, stack area (shared tables)"),
             f"[4] → L2 {e4['to']:#x}: [0] → L3 {code_t['to']:#x}   [511] → L3 {stack_t['to']:#x}"]
    for pg in pages(code_t):
        lines.append((INK, f"   va {pg['va']:#x} → pa {pg['pa']:#x}   {perms(pg['v'])}"))
    lines.append((MUTE, "   … unmapped gap up to the stack: no tables at all …"))
    lines.append((LOVE, f"   va {stack_t['sub'][0]['va'] - 4096:#x}  no entry: the user stack's guard"))
    for pg in pages(stack_t):
        lines.append((INK, f"   va {pg['va']:#x} → pa {pg['pa']:#x}   {perms(pg['v'])}"))
    h = 0.62 + 0.27 * len(lines) + 0.1
    title = f"task {t['i']} {t['name']}: level1 {t['table']:#x}" + ("   ← TTBR0 (active now)" if t["table"] == active else "")
    box(DX, y, DW, h, col, title, lines, fs=10, tfs=12.5)
    if t["i"] in task_anchor:
        a = task_anchor[t["i"]]
        arrow((CX + CW, a[1] + 0.25), (DX, y + 0.3), col, rad=0.15, lw=1.3)
    text(DX + DW - 0.15, y + h - 0.36, f"{n_pool} pool pages", MUTE, 10, ha="right")
    y += h + 0.18

text(DX, y + 0.05, "All the pa values are pool pages (0x47…): copies of the ELF segments and fresh", MUTE, 11)
text(DX, y + 0.4, "stack pages. The tables themselves are pool pages too.", MUTE, 11)

fig.savefig(OUT, facecolor=BG)
print("wrote", OUT)

# ---- 4. a second picture: the page tables, level by level ---------------------
# Each table is a box; each row is one valid entry: virtual range → physical.
# A row that points to another table has an arrow to that table's box.
PT_OUT = os.path.join(os.path.dirname(OUT), "page-tables.png")
sh = next((t for t in tasks if t["name"] == "sh" and "tree" in t), None)

def rng(va, n):
    return f"{va:#x} … {va + n - 1:#x}" if n > 4096 else f"{va:#x}"

def rows_of(entries, level, label_tables):
    """[(entry, virtual, physical, colour, target table address or None)], long runs folded."""
    span = {1: 1 << 30, 2: 2 << 20, 3: 4096}[level]
    out = []
    for e in entries:
        if e["kind"] == "table":
            out.append((e["e"], rng(e["va"], span), f"table {e['to']:#x}" + label_tables.get(e["to"], ""), GOLD, e["to"], [e["e"]]))
        else:
            kind = {1: "1 GB block", 2: "2 MB block", 3: "page"}[level]
            out.append((e["e"], rng(e["va"], span), f"{kind} {e['pa']:#x}", FOAM if level == 3 else ROSE, None, [e["e"]]))
    # fold runs of plain blocks/pages that continue the previous one (va and pa both +span)
    folded, run = [], []
    def flush():
        if len(run) > 3:
            folded.extend(run[:1])
            folded.append(("…", f"{len(run) - 2} more, each +{size(span)}", "… (same pattern)", MUTE, None,
                           [x for r in run[1:-1] for x in r[5]]))
            folded.extend(run[-1:])
        else: folded.extend(run)
        run.clear()
    prev = None
    for r, e in zip(out, entries):
        if e["kind"] != "table" and prev is not None and prev["kind"] != "table" \
           and e["e"] == prev["e"] + 1 and e["pa"] - prev["pa"] in (span, 0) and e["pa"] != prev["pa"]:
            run.append(r)
        else:
            flush(); run.append(r)
        prev = e
    flush()
    # the invalid runs between them: holes (any access there faults)
    final, last = [], -1
    for r in folded:
        if isinstance(r[0], int) and last != 10 ** 9 and r[0] > last + 1:
            final.append((f"{last + 1}..{r[0] - 1}" if r[0] - 1 > last + 1 else str(last + 1),
                          f"{r[0] - last - 1} " + ("entry" if r[0] - last - 1 == 1 else "entries") + ": no entry", "nothing: a HOLE, any access faults", LOVE, None, []))
        final.append(r)
        if isinstance(r[0], int): last = r[0]
        elif r[0] == "…": last = 10 ** 9   # folded run: the next real row continues it, no hole check
    if last < 511:
        final.append((f"{last + 1}..511", f"{511 - last} entries: no entry", "nothing (unmapped)", DIM, None, []))
    return final

names_of = {L1: "arch::level1", L2: "arch::level2 (RAM)", KL2: "arch::kstack_l2 (stack area)", KL3: "arch::kstack_l3"}
tables = []   # (key=address, title, level, rows)
def add(addr, title, level, entries):
    labels = {a: f"  ({n})" for a, n in names_of.items()}
    tables.append((addr, title, level, rows_of(entries, level, labels), entries))

add(L1, f"KERNEL level 1  {L1:#x}  arch::level1", 1, kernel_tree)
l2_entries = next(e for e in kernel_tree if e["e"] == 1)["sub"]
add(L2, f"level 2  {L2:#x}  arch::level2: all RAM", 2, l2_entries)
ks_entries = next(e for e in kernel_tree if e["e"] == 2)["sub"]
add(KL2, f"level 2  {KL2:#x}  arch::kstack_l2: stack area", 2, ks_entries)
for e in ks_entries:
    add(e["to"], f"level 3  {e['to']:#x}  stack slots {e['e'] * 16}..{e['e'] * 16 + 15}", 3, e["sub"])
if sh:
    add(sh["table"], f"sh's level 1  {sh['table']:#x}  (task {sh['i']})", 1, sh["tree"])
    e4 = next(e for e in sh["tree"] if e["e"] == 4)
    add(e4["to"], f"sh's level 2  {e4['to']:#x}", 2, e4["sub"])
    for e in e4["sub"]:
        what = "code + data + heap" if e["e"] == 0 else "user stack"
        add(e["to"], f"sh's level 3  {e['to']:#x}  ({what})", 3, e["sub"])

RH, TW = 0.36, 12.2                 # row height, table width
COLX = {1: 0.6, 2: 15.2, 3: 29.8}   # one column per level
RAMX, RAMW = 46.2, 11.0             # the physical RAM column
PW = 57.8
pos = {}
# place: kernel tree in the top part, sh's in the bottom part; stack each column
y_col = {1: 2.2, 2: 2.2, 3: 2.2}
def place(addr):
    t = next(t for t in tables if t[0] == addr)
    h = 0.75 + RH * (len(t[3]) + 1)
    pos[addr] = (COLX[t[2]], y_col[t[2]], h)
    y_col[t[2]] += h + 0.55
for t in tables:
    if t[0] in (L1, L2, KL2) or t[2] == 3 and t[0] in [e["to"] for e in ks_entries]: place(t[0])
kernel_bottom = max(y_col.values())
if sh:
    y_col = {k: kernel_bottom + 1.3 for k in y_col}
    sep = kernel_bottom + 0.5
    for t in tables:
        if t[0] not in pos: place(t[0])
PH = max(y_col.values()) + 0.6

fig2 = plt.figure(figsize=(PW, PH), dpi=90, facecolor=BG)
ax = fig2.add_axes([0, 0, 1, 1]); ax.set_xlim(0, PW); ax.set_ylim(PH, 0); ax.axis("off")
text(0.6, 0.35, "PAGE TABLES, level by level  (from the same RAM dump)", INK, 22, "bold")
text(0.6, 1.0, "each box = one 4 KB table · each row = one valid entry: virtual range → physical · "
               "gold rows point to the next table · missing rows = invalid entries (holes)", MUTE, 13)
for lvl, x in COLX.items():
    text(x, 1.55, f"LEVEL {lvl}" + {1: "  (1 GB per entry)", 2: "  (2 MB per entry)", 3: "  (4 KB per entry)"}[lvl], GOLD, 14, "bold")
if sh:
    ax.plot([0.4, PW - 0.4], [sep, sep], color=HL, lw=1.5, ls=(0, (6, 4)))
    text(0.6, sep + 0.12, "sh's OWN tree (a program): its [0] [1] [2] point into the kernel's tables above", IRIS, 13, "bold")

row_y = {}
for addr, title, level, rows, _ in tables:
    x, y, h = pos[addr]
    col = IRIS if sh and addr in (sh["table"],) or (sh and y > sep) else ROSE
    ax.add_patch(FancyBboxPatch((x, y), TW, h, boxstyle="round,pad=0,rounding_size=0.08", fc=SURF, ec=col, lw=2.2))
    text(x + 0.18, y + 0.14, title, col, 12.5, "bold")
    hy = y + 0.6
    text(x + 0.18, hy, "entry", MUTE, 10.5); text(x + 1.25, hy, "virtual", MUTE, 10.5); text(x + 6.55, hy, "→", MUTE, 10.5); text(x + 7.0, hy, "physical", MUTE, 10.5)
    for k, (e, virt, phys, c, target, _) in enumerate(rows):
        ry = hy + RH * (k + 1)
        if k % 2 == 0: ax.add_patch(Rectangle((x + 0.08, ry - 0.04), TW - 0.16, RH, fc=OV, ec="none"))
        text(x + 0.18, ry, f"[{e}]" if e != "…" else "…", MUTE, 10.5 if len(str(e)) < 6 else 9)
        text(x + 1.25, ry, virt, INK if isinstance(e, int) else c, 10.5)
        text(x + 6.55, ry, "→", c, 11, "bold")
        text(x + 7.0, ry, phys, c, 10.5)
        if target is not None and target in pos:
            row_y[(addr, k)] = (x + TW, ry + RH / 2, target)

for (src, k), (sx, sy, target) in row_y.items():
    tx, ty, th = pos[target]
    shared = sh and pos[src][1] > sep and ty < sep       # a program's row pointing into the kernel's tables
    if shared:
        ax.add_patch(FancyArrowPatch((sx, sy), (tx + TW * 0.5, ty + th), arrowstyle="-|>", mutation_scale=16,
                                     color=IRIS, lw=1.6, ls=(0, (5, 3)), connectionstyle="arc3,rad=-0.15"))
    else:
        ax.add_patch(FancyArrowPatch((sx, sy), (tx, ty + 0.3), arrowstyle="-|>", mutation_scale=16,
                                     color=GOLD, lw=1.8, connectionstyle="arc3,rad=0.0"))
# ---- the physical RAM column, and an arrow from every final entry (block/page) to it
free_set, p = set(), q64(sym("kernel::free_pages"))
while p: free_set.add(p); p = q64(p)
pool_lo, pool_hi = sym("__pool_start"), sym("__pool_end")
owner = {}
for e in ks_entries:                                   # kernel stacks, by slot
    if e["to"] != KL3: owner[e["to"]] = "stack area: level-3 table"
    for pg in e["sub"]:
        n = (pg["va"] - KAREA) // KSLOT
        who = next((t["name"] for t in tasks if t["stack"] and (t["stack"] - KAREA) // KSLOT == n and t["state"] != "Done"), "free")
        owner[pg["pa"]] = f"kernel stack, slot {n} ({who})"
for t in tasks:                                        # every program's tables and pages
    if "tree" not in t: continue
    owner[t["table"]] = f"{t['name']}: level-1 table"
    for e1 in t["tree"]:
        if e1["kind"] != "table" or e1["sub"] is None: continue
        owner[e1["to"]] = f"{t['name']}: level-2 table"
        for e2 in e1["sub"]:
            owner[e2["to"]] = f"{t['name']}: level-3 table"
            for pg in e2["sub"]:
                owner[pg["pa"]] = f"{t['name']}: " + ("user stack" if pg["va"] >= 0x1_3ff0_0000 else "code / data / heap")
bss_lo, bss_hi = sym("__bss_start"), sym("__bss_end")
regions = [(0x0, 0x4000_0000, "DEVICES  (not RAM)", "UART, GIC, virtio, ramfb", DIM),
           (0x4000_0000, 0x4008_0000, "firmware / device tree", "QEMU's", DIM),
           (0x4008_0000, bss_lo, "kernel image", ".text .rodata .data", IRIS),
           (bss_lo, (bss_hi + 4095) & ~4095, ".bss", "level1/level2/kstack tables, tasks list, ...", ROSE),
           (boot_ram, boot_ram + 0x10000, "boot stack's RAM (64 KB)", "16 pages, mapped as slot 0", GOLD),
           (heap_lo, pool_lo, "kernel heap", f"{size(pool_lo - heap_lo)}: Tasks, names, ...", PINE)]
pg, run = pool_lo, None
pool_rows = []
while pg < pool_hi:                                   # the pool, as runs of same-owner pages
    who = "free" if pg in free_set else owner.get(pg, "used (other)")
    if run and run[2] == who and run[1] == pg: run[1] = pg + 4096
    else:
        if run: pool_rows.append(run)
        run = [pg, pg + 4096, who]
    pg += 4096
pool_rows.append(run)
for lo, hi, who in pool_rows:
    n = (hi - lo) // 4096
    col = DIM if who == "free" else (IRIS if who.startswith("sh") else FOAM if who.startswith("kernel stack") else
                                     ROSE if who.startswith("stack area") else HL)
    regions.append((lo, hi, f"{n} free pages ({size(hi - lo)})" if who == "free" else who,
                    "" if who == "free" else f"{n} page{'s' if n > 1 else ''}", col))
regions.append((pool_hi, pool_hi, "end of RAM", "", DIM))

text(RAMX, 1.55, "PHYSICAL RAM  (address order, not to scale)", GOLD, 14, "bold")
ry, ram_pos = 2.2, []
for lo, hi, title, sub_, col in regions:
    big = title in ("kernel heap", "DEVICES  (not RAM)", "kernel image", ".bss")
    h = 0.78 if big or not sub_ else 0.55
    if lo == pool_lo:
        text(RAMX, ry, f"PAGE POOL {lo:#x} … {pool_hi:#x}: page by page", FOAM, 11.5, "bold"); ry += 0.42
    ax.add_patch(FancyBboxPatch((RAMX + 1.75, ry), RAMW - 1.75, h - 0.06, boxstyle="round,pad=0,rounding_size=0.05",
                                fc=SURF if title != "free" else BG, ec=col, lw=1.6))
    text(RAMX, ry + 0.06, f"{lo:#x}", MUTE, 9.5)
    text(RAMX + 1.9, ry + 0.07, title, col if col != HL else INK, 10.5, "bold")
    if sub_ and h > 0.6: text(RAMX + 1.9, ry + 0.4, sub_, MUTE, 9.5)
    elif sub_: text(RAMX + RAMW - 0.15, ry + 0.09, sub_, MUTE, 9.5, ha="right")
    ram_pos.append((lo, hi, ry, ry + h - 0.06))
    ry += h + 0.04
PH2 = max(PH, ry + 0.4)

def ram_span(lo, hi):
    """(top, bottom) y of the RAM rows that [lo, hi) touches."""
    hit = [(a, b) for l, h_, a, b in ram_pos if l < hi and lo < max(h_, l + 1)]
    return (hit[0][0], hit[-1][1]) if hit else None

def leaf_groups(entries, level):
    """Neighbouring entries whose pages together form ONE contiguous physical range: one arrow each."""
    span = {1: 1 << 30, 2: 2 << 20, 3: 4096}[level]
    out = []
    for e in entries:
        if e["kind"] == "table": continue
        g = out[-1] if out else None
        if g and e["e"] == g["last"] + 1 and (e["pa"] == g["hi"] or e["pa"] + span == g["lo"]):
            g["last"] = e["e"]; g["lo"] = min(g["lo"], e["pa"]); g["hi"] = max(g["hi"], e["pa"] + span); g["n"] += 1
        else:
            out.append(dict(first=e["e"], last=e["e"], lo=e["pa"], hi=e["pa"] + span, n=1))
    return out

for addr, title, level, rows, entries in tables:
    x, y, h = pos[addr]
    row_of = {num: k for k, r in enumerate(rows) for num in r[5]}
    mine = sh and y > sep
    for g in leaf_groups(entries, level):
        k0, k1 = row_of[g["first"]], row_of[g["last"]]
        y0, y1 = y + 0.6 + RH * (k0 + 1), y + 0.6 + RH * (k1 + 2)
        dst = ram_span(g["lo"], g["hi"])
        if not dst: continue
        col = IRIS if mine else (ROSE if level < 3 else FOAM)
        if k1 > k0:   # a bracket on the rows it stands for
            ax.plot([x + TW + 0.08, x + TW + 0.2, x + TW + 0.2, x + TW + 0.08], [y0, y0, y1 - 0.04, y1 - 0.04], color=col, lw=1.4)
        if dst[1] - dst[0] > 0.7:   # a bracket on the RAM rows too
            ax.plot([RAMX + 1.62, RAMX + 1.5, RAMX + 1.5, RAMX + 1.62], [dst[0], dst[0], dst[1], dst[1]], color=col, lw=1.4)
        label = f"{size(g['hi'] - g['lo'])}" if g["n"] > 1 else None
        sx, sy, ty = x + TW + 0.2, (y0 + y1) / 2, (dst[0] + dst[1]) / 2
        if dst[1] - dst[0] > 3:   # a tall bracket (all of RAM): aim at its top, and name it
            ty = dst[0] + 0.25
            ax.text(RAMX + 1.32, (dst[0] + dst[1]) / 2, f"{g['lo']:#x} … {g['hi']:#x}: {size(g['hi'] - g['lo'])}",
                    color=col, fontsize=10, rotation=90, ha="center", va="center")
        if level < 3:
            # From levels 1 and 2, a straight line would cross the level-3 tables:
            # go up into the empty lane above this half's tables, across, then down.
            lane = (sep + 0.02 if mine else 2.02) - 0.12 * (level - 1)
            gx = sx + 0.55 + 0.25 * (level - 1)
            down = RAMX - 0.45 - 0.25 * (level - 1) - (0.5 if mine else 0)
            ax.plot([sx, gx, gx, down, down, RAMX + 0.9], [sy, sy, lane, lane, ty, ty], color=col, lw=1.3, alpha=0.8)
            ax.add_patch(FancyArrowPatch((RAMX + 0.9, ty), (RAMX + 1.5, ty), arrowstyle="-|>", mutation_scale=14,
                                         color=col, lw=1.3))
        else:
            ax.add_patch(FancyArrowPatch((sx, sy), (RAMX + 1.5, ty), arrowstyle="-|>", mutation_scale=14,
                                         color=col, lw=1.3, alpha=0.8, connectionstyle="arc3,rad=-0.04"))
        if label:
            text(x + TW + 0.3, (y0 + y1) / 2 - 0.3, f"{g['n']} entries = {label} contiguous", col, 9)

fig2.set_size_inches(PW, PH2); ax.set_ylim(PH2, 0)
fig2.savefig(PT_OUT, facecolor=BG)
print("wrote", PT_OUT)

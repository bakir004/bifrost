"""The kernel build's symbols, link map and struct layouts, for tools/memory-map.py.

Reads build/kernel.elf (with llvm-nm) and build/kernel.map (written by the
kernel link). The struct layouts must match the Odin definitions.
"""
import bisect, os, subprocess

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KERNEL = os.path.join(ROOT, "build", "kernel.elf")
MAP = os.path.join(ROOT, "build", "kernel.map")  # written by the kernel link
NM = "/opt/homebrew/opt/llvm/bin/llvm-nm"

RAM_BASE, RAM_SIZE = 0x4000_0000, 128 << 20
USER_BASE = 0x1_0000_0000
PAGE = 4096

TASK_SIZE = 168          # kernel/task_sched.odin: Task
TASK = dict(name=0, color=16, sp=24, stack=32, state=48, switches=56, run_ticks=64,
            wake_at=72, label=80, label_len=88, table=96, brk=104, brk_mapped=112,
            parent=120, exit_code=128, waiting_for=136, hung_up=144, heap_base=152, heap_max=160)
FRAME_SIZE = 800         # kernel/arch/trap.odin: Trap_Frame (boot/entry.S: sub sp, sp, #800)
USER_STACK_BOTTOM = USER_BASE + (1 << 30) - 4 * PAGE  # kernel/mem_vm.odin: USER_STACK_TOP = USER_BASE + 1 GB

symbols = []   # sorted [addr, size, name]
markers = []   # ($x / $d, addr): code and data inside code sections
inputs = []    # sorted (start, end, file, section): what the link map says each range came from
input_starts = []

FILES = {"entry.o": "boot/entry.S", "cpu.o": "boot/cpu.S", "programs.o": "boot/programs.S",
         "font.o": "boot/font.S", "kernel.o": "kernel (Odin)"}

def load_map():
    """Which file and section each range of the image came from (build/kernel.map)."""
    import re
    inputs.clear(); input_starts.clear()
    if not os.path.exists(MAP): return
    out = ""
    for line in open(MAP):
        m = re.match(r"^\s*([0-9a-f]+)\s+[0-9a-f]+\s+([0-9a-f]+)\s+\d+ ( *)(\S.*)$", line.rstrip())
        if not m: continue
        vma, size, indent, what = int(m.group(1), 16), int(m.group(2), 16), len(m.group(3)), m.group(4)
        if indent == 0 and what.startswith("."): out = what
        elif indent == 8 and ":(" in what and size and vma >= RAM_BASE:  # (not .symtab & co: not loaded)
            f, sec = what.split(":(", 1)
            inputs.append((vma, vma + size, FILES.get(os.path.basename(f), f), out))
    inputs.sort()
    input_starts.extend(i[0] for i in inputs)

def input_of(pa):
    i = bisect.bisect_right(input_starts, pa) - 1
    if i >= 0 and inputs[i][0] <= pa < inputs[i][1]: return inputs[i]
    return None
sym_addrs = []
by_name = {}

def load_symbols():
    out = subprocess.run([NM, "-n", "-S", "--defined-only", "--special-syms", KERNEL], capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        parts = line.split(None, 3)
        if len(parts) == 4:
            addr, size, kind, name = int(parts[0], 16), int(parts[1], 16), parts[2], parts[3]
        elif len(parts) == 3:
            addr, kind, name = int(parts[0], 16), parts[1], parts[2]; size = 0
        else:
            continue
        if name.startswith("$"):           # $x / $d: where code or data starts inside .text
            if name[:2] in ("$x", "$d"): markers.append((addr, name[:2]))
            continue
        by_name[name] = (addr, size)
        if kind in "aA" or addr < RAM_BASE: continue  # linker-script values (POOL_SIZE, __pool_start): not places to label
        symbols.append([addr, size, name, kind])
    symbols.sort()
    markers.sort()
    load_map()
    # Assembly labels have no size: let each run to the next symbol, but not
    # past the end of the file's section it's in.
    for i, sy in enumerate(symbols):
        if sy[1] == 0 and sy[3] in "tT" and i + 1 < len(symbols):  # code labels only
            nxt = next((t[0] for t in symbols[i + 1:] if t[0] > sy[0]), sy[0])
            inp = input_of(sy[0])
            end = min(nxt, inp[1]) if inp else nxt
            sy[1] = max(0, end - sy[0])
            by_name[sy[2]] = (sy[0], sy[1])
    sym_addrs.extend(s[0] for s in symbols)

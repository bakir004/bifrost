#!/usr/bin/env python3
"""Fail the build if a kernel procedure's stack frame could jump over a kernel
stack's guard: the hole below each stack in the kernel stack area
(kernel/arch/mmu.odin: 16 KB of unmapped addresses below every 16 KB kernel
stack, in its 32 KB slot).

A guard page only works if every stack overflow TOUCHES it. A procedure moves
sp down by its whole frame in one go (`sub sp, sp, #N`) without touching the
memory in between, so a frame bigger than the guard could skip it and land in
mapped memory below. With every frame at most the guard's size, sp can't get
past the guard in one step: the first access below the stack's bottom always
lands in it.

Checks, in the disassembly of build/kernel.elf:
  - each procedure's total sp decrease (sub sp / pre-indexed stores) <= MAX_FRAME
  - nothing else sets sp to a computed value, except the known task switches

    python3 tools/check-frames.py build/kernel.elf
"""
import re, subprocess, sys

GUARD = 16 * 1024      # must match KSTACK_SLOT - KSTACK_SIZE in kernel/arch/mmu.odin
MAX_FRAME = GUARD
ALLOWED_SP_SET = {"_start", "irq_entry", "sync_entry", "kernel_fault"}  # mov sp, x0: switching stacks on purpose
assert GUARD >= MAX_FRAME

elf = sys.argv[1] if len(sys.argv) > 1 else "build/kernel.elf"
dis = subprocess.run(["/opt/homebrew/opt/llvm/bin/llvm-objdump", "-d", "--no-show-raw-insn", elf],
                     capture_output=True, text=True, check=True).stdout
frames, bad, fn = {}, [], "?"
for line in dis.splitlines():
    m = re.match(r"^[0-9a-f]+ <(.+)>:", line)
    if m: fn = m.group(1); continue
    if "\t" not in line: continue
    ins = re.sub(r"\s+", " ", line.split("\t", 1)[1].split("//")[0]).strip()
    m = re.match(r"sub sp, sp, #(0x[0-9a-f]+|\d+)(, lsl #12)?$", ins)
    if m:
        frames[fn] = frames.get(fn, 0) + (int(m.group(1), 0) << (12 if m.group(2) else 0)); continue
    m = re.search(r"\[sp, #-(0x[0-9a-f]+|\d+)\]!", ins)
    if m:
        frames[fn] = frames.get(fn, 0) + int(m.group(1), 0); continue
    if re.match(r"(mov|sub|add|and) sp, ", ins) and not re.match(r"add sp, sp, #", ins) and fn not in ALLOWED_SP_SET:
        bad.append(f"{fn}: sets sp to a computed value: {ins}")
for f, n in frames.items():
    if n > MAX_FRAME:
        bad.append(f"{f}: stack frame of {n} bytes (max {MAX_FRAME}): it could skip a kernel stack's guard. "
                   "Put big buffers in globals or the heap.")
if bad:
    print("check-frames: FAILED\n  " + "\n  ".join(bad), file=sys.stderr); sys.exit(1)
big = max(frames.items(), key=lambda x: x[1])
print(f"check-frames: ok, biggest frame {big[1]} B ({big[0]}), limit {MAX_FRAME} B, guard {GUARD} B")

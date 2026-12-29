#!/usr/bin/env python3
"""Draws docs/disk-layout.png: how a disk formatted by `format` looks, block by
block, read from a real disk image:

    python3 tools/disk-map.py [build/disk.img]

The image must hold a Bifrost file system (run `format` in Bifrost first);
otherwise the numbers are worked out the way lib/fs's layout() does."""
import os, struct, sys
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyArrowPatch, FancyBboxPatch, Rectangle

IMG = sys.argv[1] if len(sys.argv) > 1 else "build/disk.img"
OUT = "docs/disk-layout.png"
BS = 4096

# ---- 1. read the disk (or compute what format would write) -------------------

SB_FIELDS = ["magic", "version", "block_count", "inode_count", "inode_bitmap", "inode_bitmap_blocks",
             "block_bitmap", "block_bitmap_blocks", "inode_table", "inode_table_blocks", "data_start"]

def layout(blocks):  # same math as lib/fs layout()
    up = lambda a, b: (a + b - 1) // b
    inodes = max(up(up(blocks * BS, 16384), 64), 1) * 64
    sb = dict(magic=0x53464642, version=1, block_count=blocks, inode_count=inodes, inode_bitmap=1,
              inode_bitmap_blocks=up(inodes, BS * 8))
    sb["block_bitmap"] = 1 + sb["inode_bitmap_blocks"]
    sb["block_bitmap_blocks"] = up(blocks, BS * 8)
    sb["inode_table"] = sb["block_bitmap"] + sb["block_bitmap_blocks"]
    sb["inode_table_blocks"] = inodes // 64
    sb["data_start"] = sb["inode_table"] + sb["inode_table_blocks"]
    return sb

try:
    disk = open(IMG, "rb").read()
except OSError:
    disk = b""
blk = lambda n: disk[n * BS:(n + 1) * BS]
sb = dict(zip(SB_FIELDS, struct.unpack_from("<11I", disk))) if len(disk) >= BS else {}
real = sb.get("magic") == 0x53464642
if not real:
    sb = layout(len(disk) // BS if disk else 8192)
    print(f"{IMG}: no Bifrost file system on it; drawing what format would write")

N = sb["block_count"]
DS = sb["data_start"]
used_blocks = [b for b in range(min(N, 64))
               if not real or blk(sb["block_bitmap"])[b // 8] >> (b % 8) & 1]
used_inodes = [i for i in range(32) if not real or blk(sb["inode_bitmap"])[i // 8] >> (i % 8) & 1] \
    if real else [0, 1]
if not real: used_blocks = list(range(DS + 1))

def inode(n):
    if not real:
        return dict(type=2, links=2, size=128, direct=[DS] + [0] * 9, single=0, double=0) if n == 1 else None
    off = sb["inode_table"] * BS + n * 64
    t, links, _, size, *rest = struct.unpack_from("<HHIQ12I", disk, off)
    return dict(type=t, links=links, size=size, direct=rest[:10], single=rest[10], double=rest[11])

root = inode(1)
entries = []
for slot in range(root["size"] // 64):
    if real:
        ino, name = struct.unpack_from("<I60s", disk, root["direct"][0] * BS + slot * 64)
        entries.append((ino, name.split(b"\0")[0].decode()))
    else:
        entries.append((1, [".", ".."][slot]))

# ---- 2. draw ------------------------------------------------------------------

BG, SURF, OV, HL = "#191724", "#1f1d2e", "#26233a", "#403d52"
INK, MUTE, DIM = "#e0def4", "#908caa", "#6e6a86"
LOVE, GOLD, ROSE, PINE, FOAM, IRIS = "#eb6f92", "#f6c177", "#ebbcba", "#31748f", "#9ccfd8", "#c4a7e7"
plt.rcParams.update({"font.family": "monospace", "text.color": INK})

W, H = 40, 27.6
fig = plt.figure(figsize=(W, H), dpi=60, facecolor=BG)
ax = fig.add_axes([0, 0, 1, 1]); ax.set_xlim(0, W); ax.set_ylim(H, 0); ax.axis("off")

def text(x, y, s, col=INK, fs=15, w="normal", ha="left", va="top"):
    ax.text(x, y, s, color=col, fontsize=fs, fontweight=w, ha=ha, va=va)

def box(x, y, w, h, col, fill=SURF, dashed=False, lw=2.4):
    ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0,rounding_size=0.1", fc=fill, ec=col,
                                lw=lw, ls=(0, (4, 3)) if dashed else "-"))

def arrow(a, b, col, rad=0.0, lw=2.4, ls="-"):
    ax.add_patch(FancyArrowPatch(a, b, arrowstyle="-|>", mutation_scale=22, color=col, lw=lw, ls=ls,
                                 connectionstyle=f"arc3,rad={rad}"))

def line(a, b, col, lw=1.6):
    ax.plot([a[0], b[0]], [a[1], b[1]], color=col, lw=lw, ls=(0, (3, 3)))

def heading(y, s, sub):
    text(1, y, s, GOLD, 24, "bold"); text(1, y + 0.62, sub, MUTE, 15)

def part_of(b):  # (name, color) of block b
    if b == 0: return "superblock", GOLD
    if sb["inode_bitmap"] <= b < sb["block_bitmap"]: return "inode bitmap", FOAM
    if sb["block_bitmap"] <= b < sb["inode_table"]: return "block bitmap", PINE
    if sb["inode_table"] <= b < DS: return "inode table", IRIS
    if b == DS: return "root folder /", LOVE
    return "free", HL

src = f"read from {os.path.basename(IMG)}" if real else "computed (the image isn't formatted)"

# -- A: the whole disk, to scale ------------------------------------------------
heading(0.5, f"The disk: {N} blocks of 4 KB = {N * BS >> 20} MB, formatted as BFFS",
        f"what `format` wrote ({src}). Every part's position is in the superblock.")
y = 2.3
text(1, y, "to scale:", MUTE, 14)
x0, x1 = 4.2, 39
meta_w = max((x1 - x0) * (DS + 1) / N, 0.12)
ax.add_patch(Rectangle((x0, y), meta_w, 0.7, fc=GOLD, ec="none"))
ax.add_patch(Rectangle((x0 + meta_w, y), x1 - x0 - meta_w, 0.7, fc=OV, ec=HL, lw=1.5))
text(x0 + meta_w + 0.3, y + 0.35, f"data blocks {DS + 1}..{N - 1}: free, for files and folders "
     f"({(N - DS - 1) * BS / 2**20:.1f} MB)", MUTE, 14, va="center")
text(x0, y + 0.9, f"blocks 0..{DS}: all of the file system's bookkeeping = {(DS + 1) / N:.1%} of the disk", GOLD, 14)

# -- B: the first blocks, one cell each -------------------------------------------
y = 4.6
SHOW = DS + 13
cw = (x1 - x0) / (SHOW + 3)
text(1, y + 0.15, "zoomed in:\none cell\n= one block", MUTE, 14)
cell_x = {}
for b in range(SHOW):
    name, col = part_of(b)
    cx = x0 + b * cw
    cell_x[b] = cx + cw / 2
    free = name == "free"
    ax.add_patch(Rectangle((cx + 0.03, y), cw - 0.06, 1.0, fc=BG if free else col, ec=HL if free else col,
                           lw=1.2, alpha=1 if free else 0.9, ls=(0, (2, 2)) if free else "-"))
    if b in (0, 1, 2, sb["inode_table"], DS - 1, DS, DS + 1) or b == SHOW - 1:
        text(cx + cw / 2, y + 1.1, str(b), MUTE, 12, ha="center")
text(x0 + SHOW * cw + 0.2, y + 0.5, f"... {N - SHOW} more\nfree blocks", DIM, 13, va="center")
# labels above the groups
groups = [(0, 0, "super-\nblock", GOLD), (sb["inode_bitmap"], sb["block_bitmap"] - 1, "inode\nbitmap", FOAM),
          (sb["block_bitmap"], sb["inode_table"] - 1, "block\nbitmap", PINE),
          (sb["inode_table"], DS - 1, f"inode table: {sb['inode_table_blocks']} blocks x 64 inodes = {sb['inode_count']} inodes", IRIS),
          (DS, DS, "root\nfolder", LOVE), (DS + 1, SHOW - 1, "free data blocks (the block bitmap says so)", MUTE)]
for a, b, label, col in groups:
    xa, xb = x0 + a * cw, x0 + (b + 1) * cw
    ax.plot([xa + 0.05, xa + 0.05, xb - 0.05, xb - 0.05], [y - 0.1, y - 0.25, y - 0.25, y - 0.1], color=col, lw=1.8)
    text((xa + xb) / 2, y - 0.32, label, col, 13, ha="center", va="bottom")

# -- C: inside each part ------------------------------------------------------
top = 7.6
heading(top, "Inside the bookkeeping blocks", "the real bytes of each part, decoded")
by = top + 1.7

# C1 superblock
bx, bw, bh = 1, 8.6, 7.4
box(bx, by, bw, bh, GOLD)
text(bx + 0.3, by + 0.25, "block 0: superblock", GOLD, 17, "bold")
text(bx + 0.3, by + 0.85, "the first 44 bytes; the rest is 0", MUTE, 13)
vals = {"magic": '"BFFS"', "version": "1"}
for i, f in enumerate(SB_FIELDS):
    v = vals.get(f, str(sb[f]))
    text(bx + 0.3, by + 1.5 + i * 0.5, f"{f:<20}", INK if f not in ("magic",) else GOLD, 14)
    text(bx + bw - 0.3, by + 1.5 + i * 0.5, v, GOLD, 14, ha="right")
text(bx + 0.3, by + 7.0 - 0.15, "the kernel reads this first", DIM, 13)

# C2/C3 bitmaps
def bitmap(x, y0, title, col, used, count, caption, cell_from):
    box(x, y0, 9.4, 3.5, col)
    text(x + 0.3, y0 + 0.25, title, col, 17, "bold")
    bw2 = 9.4 - 0.6
    per_row = 24
    s = bw2 / per_row
    for i in range(count):
        r, c = divmod(i, per_row)
        on = i in used
        ax.add_patch(Rectangle((x + 0.3 + c * s, y0 + 1.0 + r * 0.62), s - 0.05, 0.5,
                               fc=col if on else BG, ec=col, lw=1.0))
        text(x + 0.3 + c * s + s / 2, y0 + 1.0 + r * 0.62 + 0.25, "1" if on else "0",
             BG if on else DIM, 10, ha="center", va="center")
    text(x + 0.3, y0 + 1.0 + ((count - 1) // per_row + 1) * 0.62 + 0.05, caption, MUTE, 13)

bitmap(10.2, by, f"block {sb['inode_bitmap']}: inode bitmap", FOAM, used_inodes, 24,
       "bit n = 1: inode n is in use\n0 = reserved (\"no inode\"), 1 = the root folder", cell_x[sb["inode_bitmap"]])
bitmap(10.2, by + 3.9, f"block {sb['block_bitmap']}: block bitmap", PINE, used_blocks, 48,
       f"bit n = 1: block n is in use\nblocks 0..{DS} are taken; {DS + 1}.. are free", cell_x[sb["block_bitmap"]])

# C4 inode table
ix, iw = 20.2, 9.6
box(ix, by, iw, bh, IRIS)
text(ix + 0.3, by + 0.25, f"block {sb['inode_table']}: inodes 0..63", IRIS, 17, "bold")
text(ix + 0.3, by + 0.85, "64 bytes each: inode n is at byte n*64", MUTE, 13)
ry = by + 1.5
box(ix + 0.3, ry, iw - 0.6, 0.5, HL, fill=OV, lw=1.2)
text(ix + 0.5, ry + 0.25, "inode 0   never used", DIM, 13, va="center")
ry += 0.65
box(ix + 0.3, ry, iw - 0.6, 3.9, IRIS, fill=OV, lw=2)
text(ix + 0.5, ry + 0.15, "inode 1   the root folder /", IRIS, 14, "bold")
kinds = {0: "Free", 1: "File", 2: "Dir"}
rows = [("type", kinds.get(root["type"], "?")), ("links", f"{root['links']}  (\".\" and \"..\")"),
        ("size", f"{root['size']} B  (2 entries of 64 B)"), ("direct[0]", f"{root['direct'][0]}  -> block {root['direct'][0]}"),
        ("direct[1..9]", "0  (none)"), ("single", f"{root['single']}  (none)"), ("double", f"{root['double']}  (none)")]
for i, (k, v) in enumerate(rows):
    text(ix + 0.6, ry + 0.75 + i * 0.44, f"{k:<13}", INK, 13)
    text(ix + 3.6, ry + 0.75 + i * 0.44, v, LOVE if k == "direct[0]" else INK, 13)
direct_y = ry + 0.75 + 3 * 0.44 + 0.2
ry += 4.05
box(ix + 0.3, ry, iw - 0.6, 0.5, HL, fill=OV, lw=1.2)
text(ix + 0.5, ry + 0.25, "inodes 2..63   all zeros = Free", DIM, 13, va="center")
text(ix + 0.3, ry + 0.75, f"blocks {sb['inode_table'] + 1}..{DS - 1}: inodes 64..{sb['inode_count'] - 1}, Free", DIM, 13)

# C5 root folder
fx, fw = 30.6, 8.4
box(fx, by, fw, bh, LOVE)
text(fx + 0.3, by + 0.25, f"block {DS}: root folder /", LOVE, 17, "bold")
text(fx + 0.3, by + 0.85, "a folder is a file of entries:\n64 B each = inode u32 + name [60]u8", MUTE, 13)
text(fx + 0.4, by + 1.95, "slot  inode  name", MUTE, 13, "bold")
entry_ys = []
for i, (ino, name) in enumerate(entries):
    ey = by + 2.5 + i * 0.6
    box(fx + 0.3, ey, fw - 0.6, 0.48, LOVE, fill=OV, lw=1.4)
    text(fx + 0.5, ey + 0.24, f"{i:<5} {ino:<6} \"{name}\"", INK, 13, va="center")
    entry_ys.append(ey + 0.24)
ey = by + 2.5 + len(entries) * 0.6
box(fx + 0.3, ey, fw - 0.6, 0.48, HL, fill=BG, dashed=True, lw=1.2)
text(fx + 0.5, ey + 0.24, f"{len(entries)}..63  0      (free slots)", DIM, 13, va="center")
text(fx + 0.3, ey + 0.8, "both point back to inode 1:\n\".\"  = this folder\n\"..\" = its parent (the root\n       is its own parent)", MUTE, 13)

# inode 1 -> its block, and the entries -> inode 1
arrow((ix + 7.4, direct_y), (fx + 0.3, by + 2.7), LOVE, rad=-0.15)
for eyy in entry_ys:
    arrow((fx + 0.3, eyy + 0.05), (ix + iw - 0.3, by + 2.5), MUTE, rad=0.25, lw=1.6)

# -- D: a file's own page table ---------------------------------------------------
top = by + bh + 0.7
heading(top, "How a file's bytes will be found: the inode is the file's page table",
        "no file has blocks yet: this is an example file of 5 MB, the way the kernel will store one")
dy = top + 1.6

# the example inode
box(1, dy, 7.2, 5.6, FOAM)
text(1.3, dy + 0.25, "inode 7: notes.txt", FOAM, 16, "bold")
text(1.3, dy + 0.8, "size 5 MB = 1280 blocks", MUTE, 13)
slots = [("direct[0]", "36"), ("direct[1]", "37"), ("direct[2]", "812"), ("...", ""), ("direct[9]", "90"),
         ("single", "300"), ("double", "301")]
slot_y = {}
for i, (k, v) in enumerate(slots):
    sy = dy + 1.4 + i * 0.58
    col = GOLD if k == "single" else IRIS if k == "double" else FOAM
    if k != "...":
        box(1.3, sy, 6.6, 0.46, col, fill=OV, lw=1.3)
        text(1.5, sy + 0.23, f"{k:<10} -> block {v}", INK, 13, va="center")
    else:
        text(1.5, sy + 0.23, "   ... (10 in all)", DIM, 13, va="center")
    slot_y[k] = sy + 0.23

def data(x, yy, label, col=FOAM, w=3.2):
    box(x, yy, w, 0.5, col, fill=BG, lw=1.4)
    text(x + w / 2, yy + 0.25, label, INK, 12, ha="center", va="center")

# direct -> data
data(10, dy + 0.3, "data block 36: bytes 0..4 KB")
data(10, dy + 0.95, "data block 37: 4..8 KB")
data(10, dy + 1.6, "data block 812: 8..12 KB")
data(10, dy + 2.25, "data block 90: 36..40 KB")
for k, ty in (("direct[0]", dy + 0.55), ("direct[1]", dy + 1.2), ("direct[2]", dy + 1.85), ("direct[9]", dy + 2.5)):
    arrow((7.9, slot_y[k]), (10, ty), FOAM, lw=1.6)
text(10, dy + 2.95, "blocks anywhere on the disk, in any order:\nonly the inode knows the order",
     MUTE, 12)

# single -> pointer block -> data
box(14.6, dy + 0.3, 4.4, 2.4, GOLD, fill=OV)
text(14.8, dy + 0.45, "block 300: pointers", GOLD, 13, "bold")
for i, v in enumerate(["[0]    -> 91", "[1]    -> 92", "...", "[1023] -> 1400"]):
    text(14.9, dy + 0.95 + i * 0.4, v, INK if v != "..." else DIM, 12)
arrow((7.9, slot_y["single"]), (14.6, dy + 1.4), GOLD, rad=-0.15, lw=1.8)
data(20.0, dy + 0.3, "data 91: 40..44 KB", GOLD, 3.6)
data(20.0, dy + 0.95, "data 92: 44..48 KB", GOLD, 3.6)
data(20.0, dy + 1.95, "data 1400: ..4 MB+40 KB", GOLD, 3.6)
arrow((18.4, dy + 1.12), (20.0, dy + 0.55), GOLD, lw=1.4)
arrow((18.4, dy + 1.52), (20.0, dy + 1.2), GOLD, lw=1.4)
arrow((18.8, dy + 2.32), (20.0, dy + 2.2), GOLD, lw=1.4)
text(14.6, dy + 2.85, "one more read: 1024 x 4 KB = 4 MB", MUTE, 12)

# double -> pointer block -> pointer blocks -> data
box(14.6, dy + 3.6, 4.4, 1.8, IRIS, fill=OV)
text(14.8, dy + 3.75, "block 301: pointers", IRIS, 13, "bold")
text(14.9, dy + 4.25, "[0] -> 302", INK, 12)
text(14.9, dy + 4.65, "[1..1023] -> 0", DIM, 12)
arrow((7.9, slot_y["double"]), (14.6, dy + 4.4), IRIS, rad=0.1, lw=1.8)
box(20.0, dy + 3.6, 3.6, 1.3, IRIS, fill=OV)
text(20.2, dy + 3.75, "block 302: pointers", IRIS, 12, "bold")
text(20.2, dy + 4.2, "[0..245] -> data", INK, 12)
arrow((18.4, dy + 4.36), (20.0, dy + 4.25), IRIS, lw=1.4)
data(24.6, dy + 4.0, "data: 4 MB+40 KB..5 MB", IRIS, 4.0)
arrow((23.6, dy + 4.3), (24.6, dy + 4.25), IRIS, lw=1.4)
text(14.6, dy + 5.5, "two more reads: up to 1024 x 1024 x 4 KB = 4 GB", MUTE, 12)

# the comparison with paging
px = 29.6
box(px, dy, 9.4, 6.4, ROSE)
text(px + 0.3, dy + 0.25, "the same idea as paging", ROSE, 16, "bold")
cmp_rows = [("", "page table", "inode"),
            ("turns", "virtual addr", "file offset"),
            ("into", "RAM page", "disk block"),
            ("unit", "4 KB page", "4 KB block"),
            ("levels", "L1 > L2 > L3", "direct / single\n/ double"),
            ("lives in", "RAM", "the disk"),
            ("0 entry", "fault", "hole: zeros")]
yy = dy + 0.95
for i, (a, b, c) in enumerate(cmp_rows):
    col = MUTE if i == 0 else INK
    text(px + 0.3, yy, a, MUTE, 13)
    text(px + 2.3, yy, b, col, 13)
    text(px + 5.9, yy, c, col, 13)
    yy += 0.75 if "\n" in c else 0.48
text(px + 0.3, yy + 0.2, "which pointer holds block i\n(i = offset / 4096) of a file:", ROSE, 13)
text(px + 0.3, yy + 1.05, "i < 10    direct[i]\ni < 1034  single[i - 10]\nelse      double[j / 1024][j % 1024]\n"
     "          (j = i - 1034)", INK, 13)

fig.savefig(OUT, facecolor=BG)
print("wrote", OUT)

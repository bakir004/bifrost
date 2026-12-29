BUILD  := build
KERNEL := $(BUILD)/kernel.elf

# Flags shared by the kernel and the programs: freestanding ARM64, no OS below.
BASEFLAGS := -target:freestanding_arm64 -build-mode:obj -no-entry-point \
             -default-to-nil-allocator -disable-red-zone -reloc-mode:static \
             -no-crt -o:speed
ODINFLAGS  = $(BASEFLAGS) -define:CRASH_TEST=$(if $(CRASH_TEST),true,false) \
             -define:USER_BASE=$(shell printf %d $(USER_BASE))

# ACCEL=hvf (default): run the kernel directly on the Mac's CPU via Apple's
#   Hypervisor framework. Fast.
# ACCEL=tcg: QEMU translates every instruction in software. Slow, but `-d int`
#   logging works: use `make run ACCEL=tcg` when debugging crashes.
ACCEL ?= hvf
ifeq ($(ACCEL),hvf)
CPU := -accel hvf -cpu host
else
CPU := -accel tcg -cpu cortex-a72
endif

# The disk: a 32 MB file on the Mac that QEMU shows the OS as a virtio disk.
# Made once (all zeros) and then KEPT: what the OS writes stays there between
# runs. `make clean` deletes it along with the rest of build/.
DISK ?= $(BUILD)/disk.img
# (DISK must come before QEMU: := fills in variables right here, once.)
QEMU := qemu-system-aarch64 -name Bifrost -machine virt,gic-version=3 $(CPU) -m 128M -serial stdio -device ramfb \
        -global virtio-mmio.force-legacy=false -device virtio-keyboard-device \
        -drive file=$(DISK),if=none,format=raw,id=disk -device virtio-blk-device,drive=disk

.PHONY: all run debug clean test

all: $(KERNEL)

# ---- User programs ----------------------------------------------------------
# Each program is built and linked ON ITS OWN, and all of them at the SAME
# virtual address, USER_BASE: every program gets its own page table, so they
# don't collide. The kernel image includes their bytes as plain data
# (boot/programs.S); `run NAME` copies them into fresh pages from the pool.
#
# USER_BASE: 4 GB, the first top-level (1 GB) slot above RAM.
# POOL_BASE: the page pool, from here to the end of RAM, handed out as 4 KB
#   pages: programs' memory, page tables, kernel stacks. That's what grows, so
#   it gets most of RAM (108 MB). The kernel heap only gets the ~10 MB between
#   the kernel (__kernel_end) and the pool: it holds Tasks, names and lists,
#   a few KB in practice. linker.ld refuses to link if the kernel reaches it.
USER_BASE := 0x100000000
POOL_BASE := 0x41400000
POOL_SIZE := 0x6C00000
PROGRAMS  := hello crashme sneaky spin counter peek heap oob ask selfmod child family format fstest sh

OBJCOPY ?= $(shell command -v llvm-objcopy || echo /opt/homebrew/opt/llvm/bin/llvm-objcopy)
POOL_SYMS := --defsym=POOL_BASE=$(POOL_BASE) --defsym=POOL_SIZE=$(POOL_SIZE)

$(BUILD)/programs/start.o: programs/std/start.S | $(BUILD)
	mkdir -p $(BUILD)/programs
	clang --target=aarch64-none-elf -c $< -o $@

$(BUILD)/programs/%.elf: programs/%/*.odin programs/std/*.odin $(wildcard lib/*/*.odin) $(BUILD)/programs/start.o programs/program.ld
	mkdir -p $(BUILD)/programs/$*
	odin build programs/$* $(BASEFLAGS) -collection:programs=$(CURDIR)/programs -collection:lib=$(CURDIR)/lib -out:$(BUILD)/programs/$*/$*.o
	ld.lld -T programs/program.ld --defsym=PROG_BASE=$(USER_BASE) -nostdlib --gc-sections \
	       -z max-page-size=4096 --orphan-handling=error \
	       $(BUILD)/programs/start.o $(BUILD)/programs/$*/*.o -o $@

# What the kernel embeds: the ELF without its symbols and debug info (the
# loader only reads the headers and segments). The full .elf stays in build/
# for disassembling a program or looking up its symbols.
$(BUILD)/programs/%.img: $(BUILD)/programs/%.elf
	$(OBJCOPY) --strip-all $< $@

PROGRAM_BINS := $(foreach p,$(PROGRAMS),$(BUILD)/programs/$(p).img)
.SECONDARY: $(foreach p,$(PROGRAMS),$(BUILD)/programs/$(p).elf)

# ---- Kernel -----------------------------------------------------------------
ASM_OBJS := $(BUILD)/entry.o $(BUILD)/cpu.o $(BUILD)/programs.o $(BUILD)/font.o

$(BUILD)/%.o: boot/%.S | $(BUILD)
	clang --target=aarch64-none-elf -c $< -o $@

# programs.S pulls the program binaries in with .incbin
$(BUILD)/programs.o: $(PROGRAM_BINS)
$(BUILD)/font.o: assets/font.bin # made by tools/make-font.py

# The kernel is several Odin packages (kernel/, kernel/arch, kernel/drivers/...).
# The "kernel" collection lets them import each other as "kernel:arch" etc.
# Odin emits one .o per package, so they go into their own folder.
ODIN_SRC := $(shell find kernel lib -name '*.odin')

$(BUILD)/odin/.stamp: $(ODIN_SRC) | $(BUILD)
	rm -rf $(BUILD)/odin && mkdir -p $(BUILD)/odin
	odin build kernel $(ODINFLAGS) -collection:kernel=$(CURDIR)/kernel -collection:lib=$(CURDIR)/lib -out:$(BUILD)/odin/kernel.o
	touch $@

$(KERNEL): $(ASM_OBJS) $(BUILD)/odin/.stamp linker.ld
	ld.lld -T linker.ld $(POOL_SYMS) --orphan-handling=error -nostdlib --gc-sections $(ASM_OBJS) $(BUILD)/odin/*.o -Map=$(BUILD)/kernel.map -o $@
	python3 tools/check-frames.py $@ || (rm -f $@; false)  # no frame may skip a kernel stack's guard

# Bring QEMU's window to the front once it appears (via AeroSpace, the window
# manager). The helper runs in the background so QEMU keeps this terminal for
# the serial port.
FOCUS_QEMU := tools/focus-qemu.sh &

$(DISK): | $(BUILD)
	dd if=/dev/zero of=$@ bs=1048576 count=0 seek=32 2>/dev/null  # 32 MB, all zeros

run: $(KERNEL) $(DISK)
	$(FOCUS_QEMU) $(QEMU) -kernel $(KERNEL)

# Starts paused, waiting for a debugger on :1234 (see README)
debug: $(KERNEL) $(DISK)
	$(QEMU) -kernel $(KERNEL) -s -S

$(BUILD):
	mkdir -p $(BUILD)

# The live memory debugger, on the host: start `make run` first, then open
# http://127.0.0.1:8817

# Host tests for the pure packages (lib/): run on the Mac, no QEMU.
test:
	odin test tests -collection:lib=$(CURDIR)/lib

clean:
	rm -rf $(BUILD)

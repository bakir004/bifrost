BUILD  := build
KERNEL := $(BUILD)/kernel.elf

# Freestanding ARM64: no OS below us, no C runtime, no default allocator.
ODINFLAGS := -target:freestanding_arm64 -build-mode:obj -no-entry-point \
             -default-to-nil-allocator -disable-red-zone -reloc-mode:static \
             -no-crt -o:speed

# USER_BASE: where every program is linked and starts (4 GB: level-1 entry 4).
# The kernel (kernel/user.odin) and the programs' linker script both get it from here.
USER_BASE := 0x100000000
KERNEL_DEFS := -define:USER_BASE=$(shell printf %d $(USER_BASE)) # programs get it through --defsym instead

# The page pool's place in RAM; linker.ld needs both numbers.
# 0x42C00000: 44 MB into RAM, room for the kernel, its 20 MB framebuffer
# (kernel/screen.odin) and the kernel heap; the pool gets the last 84 MB.
POOL_BASE := 0x42C00000
POOL_SIZE := 0x5400000
POOL_SYMS := --defsym=POOL_BASE=$(POOL_BASE) --defsym=POOL_SIZE=$(POOL_SIZE)

# -device ramfb: a screen whose pixels are a block of OUR RAM (kernel/screen.odin
# says where and how big; that size is the window's size).
# The disk: a 32 MB file on the Mac that QEMU shows the OS as a virtio disk.
# (DISK must come before QEMU: := fills in variables right here, once.)
DISK ?= $(BUILD)/disk.img
# ACCEL: hvf runs the guest directly on an Apple Silicon Mac's CPU. Anywhere
# else use `make run ACCEL=tcg` (QEMU translates every ARM instruction), or
# ACCEL=kvm on ARM64 Linux.
ACCEL ?= hvf
CPU := $(if $(filter tcg,$(ACCEL)),cortex-a72,host)
QEMU := qemu-system-aarch64 -name Bifrost -machine virt,gic-version=3 -accel $(ACCEL) -cpu $(CPU) -m 128M -serial stdio \
        -device ramfb -global virtio-mmio.force-legacy=false -device virtio-keyboard-device \
        -rtc base=localtime \
        -drive file=$(DISK),if=none,format=raw,id=disk -device virtio-blk-device,drive=disk

.PHONY: all run debug clean test programs

all: $(KERNEL) programs

# ---- Assembly ----
ASM_OBJS := $(BUILD)/entry.o $(BUILD)/cpu.o

$(BUILD)/%.o: boot/%.S | $(BUILD)
	clang --target=aarch64-none-elf -c $< -o $@

# ---- Odin (the kernel/ package) ----
# lib/ holds packages that import nothing from the kernel, so they also build
# and run on the Mac (make test). The kernel imports them as "lib:name".
ODIN_SRC := $(shell find kernel lib -name '*.odin' 2>/dev/null)

# The kernel embeds the programs (#load in kernel/user_elf.odin): build them first.
$(BUILD)/odin/.stamp: $(ODIN_SRC) programs | $(BUILD)
	rm -rf $(BUILD)/odin && mkdir -p $(BUILD)/odin
	odin build kernel $(ODINFLAGS) $(KERNEL_DEFS) -collection:kernel=$(CURDIR)/kernel -collection:lib=$(CURDIR)/lib -out:$(BUILD)/odin/kernel.o
	touch $@

# ---- User programs ----
# Each program is built and linked ON ITS OWN, all at the same virtual address
# USER_BASE (each gets its own page table). programs/std is their library;
# start.S is linked first, so _start sits at USER_BASE.
PROGRAMS := files taskbar terminal shell format help clear pwd ls cat write mkdir rm shutdown launcher seed

programs: $(foreach p,$(PROGRAMS),$(BUILD)/programs/$(p).elf)

$(BUILD)/programs/start.o: programs/std/start.S | $(BUILD)
	mkdir -p $(BUILD)/programs
	clang --target=aarch64-none-elf -c $< -o $@

$(BUILD)/programs/%.elf: programs/%/*.odin programs/std/*.odin $(wildcard lib/*/*.odin) assets/font-28.bin $(BUILD)/programs/start.o programs/program.ld
	rm -rf $(BUILD)/programs/$* && mkdir -p $(BUILD)/programs/$*
	odin build programs/$* $(ODINFLAGS) -collection:programs=$(CURDIR)/programs -collection:lib=$(CURDIR)/lib -out:$(BUILD)/programs/$*/$*.o
	ld.lld -T programs/program.ld --defsym=PROG_BASE=$(USER_BASE) -nostdlib --gc-sections \
	       -z max-page-size=4096 --orphan-handling=error \
	       $(BUILD)/programs/start.o $(BUILD)/programs/$*/*.o -o $@

# ---- Link ----
$(KERNEL): $(ASM_OBJS) $(BUILD)/odin/.stamp linker.ld tools/check-frames.py
	ld.lld -T linker.ld $(POOL_SYMS) --orphan-handling=error -nostdlib --gc-sections \
	       $(ASM_OBJS) $(BUILD)/odin/*.o -Map=$(BUILD)/kernel.map -o $@
	python3 tools/check-frames.py $@ || (rm -f $@; false)  # no frame may skip a kernel stack's guard

# tools/focus-qemu.sh (in the background) brings QEMU's window to the front once it opens.
$(DISK): | $(BUILD)
	dd if=/dev/zero of=$@ bs=1048576 count=0 seek=32 2>/dev/null  # 32 MB, all zeros

run: $(KERNEL) $(DISK)
	tools/focus-qemu.sh & $(QEMU) -kernel $(KERNEL)

# Starts paused, waiting for a debugger on :1234
debug: $(KERNEL)
	$(QEMU) -kernel $(KERNEL) -s -S

$(BUILD):
	mkdir -p $(BUILD)

# Host tests for lib/: run on the Mac, no QEMU.
test:
	odin test tests -collection:lib=$(CURDIR)/lib

clean:
	rm -rf $(BUILD)

package virtio

// =============================================================================
// virtio over MMIO (virtio spec 1.x, "MMIO Device Register Layout" and
// "Split Virtqueues"). This is the transport only: how to find a device,
// greet it, and share buffers with it. What goes IN the buffers depends on
// the device type (see drivers/keyboard for virtio-input).
// =============================================================================

// Registers (offsets from the device's slot)
REG_MAGIC               :: 0x000 // reads "virt"
REG_VERSION             :: 0x004 // 2 = modern virtio
REG_DEVICE_ID           :: 0x008 // what kind of device (see DEVICE_*)
REG_DRIVER_FEATURES     :: 0x020
REG_DRIVER_FEATURES_SEL :: 0x024
REG_QUEUE_SEL           :: 0x030
REG_QUEUE_NUM_MAX       :: 0x034
REG_QUEUE_NUM           :: 0x038
REG_QUEUE_READY         :: 0x044
REG_QUEUE_NOTIFY        :: 0x050
REG_INTERRUPT_STATUS    :: 0x060 // why the device raised its wire (bit 0: a queue has new buffers)
REG_INTERRUPT_ACK       :: 0x064 // write those same bits back to lower the wire
REG_STATUS              :: 0x070
REG_CONFIG              :: 0x100 // device-specific settings start here (a disk's size, ...)
REG_QUEUE_DESC          :: 0x080 // low 32 bits; high at +4
REG_QUEUE_AVAIL         :: 0x090
REG_QUEUE_USED          :: 0x0a0

MAGIC          :: 0x7472_6976 // "virt", little-endian
VERSION_MODERN :: 2

// Device IDs
DEVICE_NET   :: 1
DEVICE_BLOCK :: 2
DEVICE_GPU   :: 16
DEVICE_INPUT :: 18

// Status bits: the steps of the "hello, I'm your driver" handshake.
ACKNOWLEDGE :: 1
DRIVER      :: 2
DRIVER_OK   :: 4
FEATURES_OK :: 8

FEATURE_VERSION_1 :: 32 // "I speak modern virtio" (in the second 32-bit feature word)

// ---- The virtqueue: three tables in OUR memory that we share with the device.
QUEUE_SIZE :: 16

// "Here is a buffer": address + length.
Virtq_Desc :: struct #align(16) { addr: u64, len: u32, flags: u16, next: u16 }
DESC_F_NEXT  :: 1 // the request continues in descriptor `next` (a chain)
DESC_F_WRITE :: 2 // the device writes into this buffer (rather than reading it)
// Driver -> device: "these buffers are free for you to use".
Virtq_Avail :: struct { flags: u16, idx: u16, ring: [QUEUE_SIZE]u16 }
// Device -> driver: "I filled these buffers". idx counts how many so far.
Virtq_Used :: struct { flags: u16, idx: u16, ring: [QUEUE_SIZE]struct { id: u32, len: u32 } }

package ramfb

// =============================================================================
// fw_cfg: QEMU's channel for passing configuration between QEMU and the guest,
// and ramfb: a "file" in fw_cfg where the guest tells QEMU which part of RAM
// to show as the screen. Both use big-endian numbers; Odin's u32be etc.
// byte-swap for us.
// =============================================================================

// fw_cfg registers (offsets from board.FW_CFG)
FW_CFG_DATA :: 0x00 // read the selected item, byte by byte
FW_CFG_SEL  :: 0x08 // select an item (16-bit, big-endian)
FW_CFG_DMA  :: 0x10 // address of a Dma_Access (64-bit, big-endian; writing the low half starts it)

FW_CFG_FILE_DIR :: 0x19 // item listing every fw_cfg "file": count, then one entry each
FILE_NAME_LEN   :: 56

// A DMA request: "copy `length` bytes from `address` into the selected item".
Dma_Access :: struct #packed { control: u32be, length: u32be, address: u64be }
DMA_SELECT :: 0x08 // control: select the item in the top 16 bits first
DMA_WRITE  :: 0x10 // control: write (guest -> QEMU)

// What the guest writes into "etc/ramfb".
Ramfb_Config :: struct #packed { addr: u64be, fourcc: u32be, flags: u32be, width: u32be, height: u32be, stride: u32be }
FOURCC_XRGB8888 :: 0x34325258 // "XR24": 4 bytes per pixel, 0x00RRGGBB

package disk

// virtio-blk (virtio spec, "Block Device"). Every request is a chain of three
// buffers in one queue:
//
//   1. Request_Header   we write it:   what to do, and at which sector
//   2. the data         IN: the device writes it   OUT: the device reads it
//   3. one status byte  the device writes it: did it work?
//
// The disk only knows 512-byte SECTORS, numbered from 0. Our file system
// will think in 4 KB BLOCKS, so one block is 8 sectors in a row, moved in
// one request.

REQUEST_QUEUE :: 0 // a block device has one queue

Request_Header :: struct {
	type:     u32, // IN / OUT
	reserved: u32,
	sector:   u64, // the first sector to read or write
}

// Request types
IN  :: 0 // read sectors from the disk into memory
OUT :: 1 // write sectors from memory onto the disk

// Status byte the device writes at the end
STATUS_OK     :: 0
STATUS_IOERR  :: 1
STATUS_UNSUPP :: 2

// Device config (at virtio.REG_CONFIG): the disk's size, in sectors, as a u64.
CONFIG_CAPACITY :: 0x00

SECTOR_SIZE       :: 512
BLOCK_SIZE        :: 4096
SECTORS_PER_BLOCK :: BLOCK_SIZE / SECTOR_SIZE

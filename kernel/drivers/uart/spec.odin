package uart

// ARM PL011 UART: register offsets and bits (from ARM's PL011 manual).
DR      :: 0x00          // data register: write a byte to send it
FR      :: 0x18          // flag register
FR_TXFF :: u32(1 << 5)   // transmit FIFO full

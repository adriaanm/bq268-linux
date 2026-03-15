#!/usr/bin/env python3
"""
Generate panel-mipi-dbi-spi firmware binary for the BQ268 ST7735S panel.

The init sequence is extracted from the stock device tree:
  qcom,mdss-spi-on-command in msm8909-bq268.dts (CAF 3.18 branch)

Stock format: [delay num_bytes cmd params... 00]
  - delay in decimal ms (0x78 = 120ms)
  - 00 terminator after each command group

Firmware format (panel-mipi-dbi.c):
  - 15 bytes magic: "MIPI DBI" + 7 zero bytes
  - 1 byte version: 1
  - commands: cmd, num_params, [params...]
  - delays: 0x00, 0x01, delay_ms (NOP with 1 param = sleep)
"""

import struct
import sys

MAGIC = b'MIPI DBI\x00\x00\x00\x00\x00\x00\x00'
VERSION = 1

# Stock qcom,mdss-spi-on-command, parsed into (delay_ms, cmd, [params]):
#   78 01 11 00           -> sleep 120ms, then cmd 0x11 (sleep out)
#   04 b1 05 3c 3c 00     -> cmd 0xb1, params [0x05, 0x3c, 0x3c]
#   ...
INIT_SEQ = [
    # (delay_ms, command, [parameters])
    (120, 0x11, []),                                      # Sleep Out
    (0, 0xb1, [0x05, 0x3c, 0x3c]),                        # Frame Rate Control (normal)
    (0, 0xb2, [0x05, 0x3c, 0x3c]),                        # Frame Rate Control (idle)
    (0, 0xb3, [0x05, 0x3c, 0x3c, 0x05, 0x3c, 0x3c]),     # Frame Rate Control (partial)
    (0, 0xb4, [0x03]),                                    # Display Inversion Control
    (0, 0xc0, [0x28, 0x08, 0x04]),                        # Power Control 1
    (0, 0xc1, [0xc0]),                                    # Power Control 2
    (0, 0xc2, [0x0d, 0x00]),                              # Power Control 3
    (0, 0xc3, [0x8d, 0x2a]),                              # Power Control 4
    (0, 0xc4, [0x8d, 0xee]),                              # Power Control 5
    (0, 0xc5, [0x1a]),                                    # VCOM Control
    (0, 0x36, [0x00]),                                    # Memory Access Control
    (0, 0x35, [0x00]),                                    # Tearing Effect Line On
    (0, 0xe0, [0x04, 0x22, 0x07, 0x0a, 0x2e, 0x30, 0x25, # Positive Gamma
               0x2a, 0x28, 0x26, 0x2e, 0x3a, 0x00, 0x01,
               0x03, 0x13]),
    (0, 0xe1, [0x04, 0x16, 0x06, 0x0d, 0x2d, 0x26, 0x23, # Negative Gamma
               0x27, 0x27, 0x25, 0x2d, 0x3b, 0x00, 0x01,
               0x04, 0x13]),
    (0, 0x3a, [0x05]),                                    # Pixel Format (16-bit)
    (0, 0x2a, [0x00, 0x00, 0x00, 0x7f]),                  # Column Address Set (0-127)
    (0, 0x2b, [0x00, 0x00, 0x00, 0x9f]),                  # Row Address Set (0-159)
    (0, 0x2c, []),                                        # Memory Write
    (0, 0x29, []),                                        # Display On
    (0, 0x2c, []),                                        # Memory Write (start frame)
]


def build_firmware():
    buf = bytearray()
    buf += MAGIC
    buf += struct.pack('B', VERSION)

    for delay_ms, cmd, params in INIT_SEQ:
        if delay_ms > 0:
            # NOP (0x00) with 1 parameter = delay in ms
            buf += struct.pack('BB', 0x00, 0x01)
            buf += struct.pack('B', min(delay_ms, 255))

        buf += struct.pack('BB', cmd, len(params))
        buf += bytes(params)

    return bytes(buf)


def main():
    fw = build_firmware()
    out = 'udotech,bq268-st7735s-panel.bin'
    if len(sys.argv) > 1:
        out = sys.argv[1]

    with open(out, 'wb') as f:
        f.write(fw)

    print(f'{out}: {len(fw)} bytes')
    print(f'Install to /lib/firmware/{out}')


if __name__ == '__main__':
    main()

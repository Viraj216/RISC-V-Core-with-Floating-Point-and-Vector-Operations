#!/usr/bin/env python3
"""Send a raw binary to the board's UART boot loader.

Frame, 115200 8N1: 'L', little-endian length, payload, XOR of the payload.
The image must be a non-zero multiple of 4 bytes and at most 65536 bytes.
"""

import argparse
import sys


def frame(payload):
    n = len(payload)
    if n == 0 or n % 4 != 0 or n > 65536:
        raise SystemExit("payload must be a non-zero multiple of 4, at most 65536 bytes")
    checksum = 0
    for byte in payload:
        checksum ^= byte
    return bytes([0x4C]) + n.to_bytes(4, "little") + payload + bytes([checksum])


def main():
    parser = argparse.ArgumentParser(description="Load a raw binary over the UART boot loader")
    parser.add_argument("binary", help="raw image linked at address 0")
    parser.add_argument("port", nargs="?", help="serial port, for example COM5")
    parser.add_argument("--baud", type=int, default=115200)
    args = parser.parse_args()

    payload = open(args.binary, "rb").read()
    blob = frame(payload)
    checksum = blob[-1]
    print(f"image {len(payload)} bytes, checksum 0x{checksum:02X}, frame {len(blob)} bytes")

    if args.port is None:
        print("no port given; frame was not sent")
        return

    try:
        import serial
    except ImportError:
        raise SystemExit("pyserial is required to send: pip install pyserial")

    with serial.Serial(args.port, args.baud, timeout=2) as port:
        written = port.write(blob)
        port.flush()
    print(f"sent {written} bytes on {args.port}")
    print("waiting for L = LEDs 0001, receiving = 0002, error = 00E0, then the program owns the LEDs")


if __name__ == "__main__":
    sys.exit(main())

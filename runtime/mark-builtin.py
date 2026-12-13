"""Add Wine's DOS-stub marker to an unsigned PE DLL kept outside the prefix."""
import argparse
import struct
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("dll", type=Path)
args = parser.parse_args()
data = bytearray(args.dll.read_bytes())
marker = b"Wine builtin DLL"
if len(data) < 0x80 or data[:2] != b"MZ":
    parser.error(f"Invalid PE file: {args.dll}")

pe_offset, = struct.unpack_from("<I", data, 0x3c)
if pe_offset < 0x60 or data[pe_offset:pe_offset + 4] != b"PE\0\0":
    parser.error(f"PE has no space for Wine's DOS-stub marker: {args.dll}")

optional = pe_offset + 24
magic, = struct.unpack_from("<H", data, optional)
if magic not in (0x10b, 0x20b):
    parser.error(f"Unsupported PE optional header: {args.dll}")
directories = optional + (96 if magic == 0x10b else 112)
security_address, security_size = struct.unpack_from("<II", data, directories + 4 * 8)
if security_address or security_size:
    parser.error(f"Refusing to edit a signed PE file: {args.dll}")

data[0x40:0x60] = marker.ljust(32, b"\0")
# The DOS-stub change invalidates a nonzero optional PE checksum.
struct.pack_into("<I", data, optional + 64, 0)
args.dll.write_bytes(data)

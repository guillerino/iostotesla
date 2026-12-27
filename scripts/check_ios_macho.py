#!/usr/bin/env python3
"""Reject server builds that cannot target an iPhone 8 on iOS 16.6.1."""

import struct
import sys
from pathlib import Path


def check(path):
    data = Path(path).read_bytes()
    if len(data) < 32:
        raise ValueError("truncated Mach-O header")
    magic, cpu, subtype, filetype, ncmds, sizeofcmds, _, _ = struct.unpack_from(
        "<8I", data
    )
    if (magic, cpu, subtype, filetype) != (0xFEEDFACF, 0x0100000C, 0, 2):
        raise ValueError("expected a thin arm64 Mach-O executable")
    end = 32 + sizeofcmds
    if end > len(data):
        raise ValueError("truncated Mach-O load commands")
    offset = 32
    versions = []
    for _ in range(ncmds):
        if offset + 8 > end:
            raise ValueError("truncated Mach-O load command")
        command, size = struct.unpack_from("<II", data, offset)
        if size < 8 or offset + size > end:
            raise ValueError("invalid Mach-O load command size")
        if command == 0x32:
            if size < 24:
                raise ValueError("truncated LC_BUILD_VERSION")
            platform, minimum = struct.unpack_from("<II", data, offset + 8)
            versions.append((platform, minimum))
        offset += size
    if offset != end:
        raise ValueError("inconsistent Mach-O load command size")
    if len(versions) != 1 or versions[0][0] != 2:
        raise ValueError("expected exactly one iOS device LC_BUILD_VERSION")
    minimum = versions[0][1]
    if not 0 < minimum <= ((16 << 16) | (6 << 8) | 1):
        raise ValueError("minimum iOS version exceeds 16.6.1 or is missing")
    return f"{minimum >> 16}.{(minimum >> 8) & 255}.{minimum & 255}"


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: check_ios_macho.py EXECUTABLE")
    try:
        minimum = check(sys.argv[1])
    except (OSError, ValueError, struct.error) as error:
        sys.exit(f"iOS Mach-O verification failed: {error}")
    print(f"iOS arm64 executable; minimum iOS version {minimum}")

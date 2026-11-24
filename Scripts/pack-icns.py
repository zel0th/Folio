#!/usr/bin/env python3
"""Package PNG representations using the documented ICNS element container."""
from pathlib import Path
import struct
import sys

source, output = map(Path, sys.argv[1:3])
representations = [
    (b"icp4", "icon_16x16.png"),
    (b"ic11", "icon_16x16@2x.png"),
    (b"icp5", "icon_32x32.png"),
    (b"ic12", "icon_32x32@2x.png"),
    (b"ic07", "icon_128x128.png"),
    (b"ic13", "icon_128x128@2x.png"),
    (b"ic08", "icon_256x256.png"),
    (b"ic14", "icon_256x256@2x.png"),
    (b"ic09", "icon_512x512.png"),
    (b"ic10", "icon_512x512@2x.png"),
]
entries = []
for kind, filename in representations:
    data = (source / filename).read_bytes()
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError(f"Not a PNG: {filename}")
    entries.append(kind + struct.pack(">I", len(data) + 8) + data)
payload = b"".join(entries)
output.write_bytes(b"icns" + struct.pack(">I", len(payload) + 8) + payload)

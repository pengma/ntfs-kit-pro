#!/usr/bin/env bash
set -euo pipefail

if [ $# -lt 1 ]; then
  echo "用法: bash Scripts/png-to-icns.sh <高清图片路径.png|jpg>"
  exit 1
fi

SRC_IMG="$1"
python3 - "$SRC_IMG" "Assets/AppIcon.icns" <<'PY'
import os, struct, subprocess, sys, tempfile

src, out_icns = sys.argv[1], sys.argv[2]
chunks = [
    ("ic10", 1024),
    ("ic09", 512),
    ("ic14", 512),
    ("ic08", 256),
    ("ic13", 256),
    ("ic07", 128),
    ("ic12", 64),
    ("icp5", 32),
    ("ic11", 32),
    ("icp4", 16),
]

png_cache = {}
body = bytearray()
with tempfile.TemporaryDirectory() as tmp:
    for fourcc, px in chunks:
        if px not in png_cache:
            out_png = os.path.join(tmp, f"icon_{px}.png")
            subprocess.run(
                ["sips", "-z", str(px), str(px), "-s", "format", "png", src, "--out", out_png],
                check=True,
                stdout=subprocess.DEVNULL,
            )
            with open(out_png, "rb") as f:
                png_cache[px] = f.read()
        data = png_cache[px]
        body.extend(fourcc.encode("ascii"))
        body.extend(struct.pack(">I", 8 + len(data)))
        body.extend(data)

os.makedirs(os.path.dirname(out_icns), exist_ok=True)
with open(out_icns, "wb") as f:
    f.write(b"icns")
    f.write(struct.pack(">I", 8 + len(body)))
    f.write(body)

print(f"已生成超清 Retina 图标: {out_icns} ({8 + len(body)} bytes)")
PY

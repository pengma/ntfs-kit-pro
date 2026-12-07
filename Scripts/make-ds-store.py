#!/usr/bin/env python3
"""
Pure-Python macOS .DS_Store generator for custom DMG installer windows.
Writes a spec-compliant Apple Bud1 Buddy-allocator + DSDB B-tree .DS_Store with:
  - bwsp (borderless icon-view window bounds, no toolbar/sidebar/statusbar/pathbar)
  - icvp (128pt icons, custom backgroundImageAlias pointing to .background/background.png)
  - vstl (icon view 'icnv')
  - Iloc (exact pixel coordinates for App Basket.app and Applications, plus offscreen for hidden files)
"""

from __future__ import annotations

import datetime
import os
import plistlib
import struct
import sys


def mac_hfs_timestamp(dt: datetime.datetime | None = None) -> int:
    if dt is None:
        dt = datetime.datetime.now(datetime.timezone.utc)
    epoch = datetime.datetime(1904, 1, 1, tzinfo=datetime.timezone.utc)
    return max(0, int((dt - epoch).total_seconds()))


def build_alias_v2(volume_name: str, rel_parts: list[str]) -> bytes:
    """
    Build a path-based macOS Alias Manager v2 binary record for Finder icvp.backgroundImageAlias.
    Uses zeroed HFS+ CNIDs and timestamps so macOS resolves cleanly by relative POSIX path on ISO 9660 DMGs.
    """
    filename = rel_parts[-1]
    parent_dir = rel_parts[-2] if len(rel_parts) >= 2 else volume_name
    posix_rel = "/".join(rel_parts)
    hfs_path = volume_name + ":" + ":".join(rel_parts)
    vol_mount = "/Volumes/" + volume_name

    # Tagged variable data fields
    tags = bytearray()

    def add_tag(tag_id: int, data: bytes):
        tags.extend(struct.pack(">HH", tag_id, len(data)))
        tags.extend(data)
        if len(data) % 2 == 1:
            tags.append(0)

    # Tag 0: Parent directory name
    add_tag(0, parent_dir.encode("utf-8"))
    # Tag 2: Carbon HFS path
    add_tag(2, hfs_path.encode("utf-8"))
    # Tag 14: Unicode filename (uint16 char count + UTF-16BE)
    fn_u16 = filename.encode("utf-16-be")
    add_tag(14, struct.pack(">H", len(fn_u16) // 2) + fn_u16)
    # Tag 15: Unicode volume name (uint16 char count + UTF-16BE)
    vn_u16 = volume_name.encode("utf-16-be")
    add_tag(15, struct.pack(">H", len(vn_u16) // 2) + vn_u16)
    # Tag 18: Relative POSIX path from volume root (UTF-8)
    add_tag(18, posix_rel.encode("utf-8"))
    # Tag 19: Volume mount point POSIX path (UTF-8)
    add_tag(19, vol_mount.encode("utf-8"))
    # End of tags marker (0xFFFF, length 0)
    tags.extend(struct.pack(">HH", 0xFFFF, 0))

    # Fixed 150-byte Alias v2 header (zeroed CNIDs & dates -> pure path resolution across mount types)
    vol_bytes = volume_name.encode("utf-8")[:27]
    fn_bytes = filename.encode("utf-8")[:63]
    total_size = 150 + len(tags)

    header = bytearray()
    header.extend(b"\x00\x00\x00\x00")                         # 0..4: user type / app info
    header.extend(struct.pack(">H", total_size))               # 4..6: record size
    header.extend(struct.pack(">H", 2))                        # 6..8: version = 2
    header.extend(struct.pack(">H", 0))                        # 8..10: kind = 0 (file)
    header.append(len(vol_bytes))                              # 10..11: volume name len
    header.extend(vol_bytes.ljust(27, b"\x00"))                # 11..38: volume name (27B)
    header.extend(struct.pack(">I", 0))                        # 38..42: volume creation date (0 = wildcard)
    header.extend(b"\x00\x00")                                 # 42..44: filesystem signature (wildcard)
    header.extend(struct.pack(">H", 5))                        # 44..46: disk type (5 = other/ejectable)
    header.extend(struct.pack(">I", 0))                        # 46..50: parent folder CNID (0 = path search)
    header.append(len(fn_bytes))                               # 50..51: filename len
    header.extend(fn_bytes.ljust(63, b"\x00"))                 # 51..114: filename (63B)
    header.extend(struct.pack(">I", 0))                        # 114..118: file CNID (0 = path search)
    header.extend(struct.pack(">I", 0))                        # 118..122: file creation date (0 = wildcard)
    header.extend(b"PNGf")                                     # 122..126: file type
    header.extend(b"\x00\x00\x00\x00")                         # 126..130: file creator
    header.extend(struct.pack(">hh", -1, -1))                  # 130..134: nlvlFrom, nlvlTo
    header.extend(struct.pack(">I", 0))                        # 134..138: volume attributes (0 = generic)
    header.extend(struct.pack(">H", 0))                        # 138..140: volume fs id
    header.extend(b"\x00" * 10)                                # 140..150: reserved
    assert len(header) == 150

    return bytes(header) + bytes(tags)


def encode_ds_record(filename: str, struct_id: bytes, data_type: bytes, value: bytes) -> bytes:
    assert len(struct_id) == 4 and len(data_type) == 4
    fn_u16 = filename.encode("utf-16-be")
    out = bytearray()
    out.extend(struct.pack(">I", len(fn_u16) // 2))
    out.extend(fn_u16)
    out.extend(struct_id)
    out.extend(data_type)
    if data_type == b"blob":
        out.extend(struct.pack(">I", len(value)))
        out.extend(value)
    else:
        out.extend(value)
    return bytes(out)


def build_ds_store(
    volume_name: str,
    app_name: str,
    window_rect: tuple[int, int, int, int] = (200, 140, 660, 440),
    icon_size: float = 128.0,
    app_pos: tuple[int, int] = (205, 196),
    apps_pos: tuple[int, int] = (455, 196),
) -> bytes:
    wx, wy, ww, wh = window_rect

    bwsp_plist = plistlib.dumps(
        {
            "ContainerShowSidebar": False,
            "ShowPathbar": False,
            "ShowSidebar": False,
            "ShowStatusBar": False,
            "ShowTabView": False,
            "ShowToolbar": False,
            "WindowBounds": f"{{{{{wx}, {wy}}}, {{{ww}, {wh}}}}}",
        },
        fmt=plistlib.FMT_BINARY,
    )

    alias_blob = build_alias_v2(volume_name, [".background", "background.png"])
    icvp_plist = plistlib.dumps(
        {
            "arrangeBy": "none",
            "backgroundColorBlue": 1.0,
            "backgroundColorGreen": 1.0,
            "backgroundColorRed": 1.0,
            "backgroundImageAlias": alias_blob,
            "backgroundType": 2,
            "gridOffsetX": 0.0,
            "gridOffsetY": 0.0,
            "gridSpacing": 100.0,
            "iconSize": float(icon_size),
            "labelOnBottom": True,
            "showIconPreview": True,
            "showItemInfo": False,
            "textSize": 13.0,
            "viewOptionsVersion": 1,
        },
        fmt=plistlib.FMT_BINARY,
    )

    def iloc_blob(x: int, y: int) -> bytes:
        return struct.pack(">II", x, y) + b"\xff\xff\xff\xff\xff\xff\x00\x00"

    # All B-tree records: (filename, struct_id, data_type, raw_value)
    records = [
        (".", b"bwsp", b"blob", bwsp_plist),
        (".", b"icvp", b"blob", icvp_plist),
        (".", b"vstl", b"type", b"icnv"),
        (app_name, b"Iloc", b"blob", iloc_blob(*app_pos)),
        ("Applications", b"Iloc", b"blob", iloc_blob(*apps_pos)),
        (".background", b"Iloc", b"blob", iloc_blob(1200, 1200)),
        (".DS_Store", b"Iloc", b"blob", iloc_blob(1200, 1300)),
        (".VolumeIcon.icns", b"Iloc", b"blob", iloc_blob(1200, 1400)),
    ]

    # DS_Store B-tree requires strict case-insensitive filename sort, then struct_id sort
    records.sort(key=lambda r: (r[0].lower(), r[1]))

    # Build leaf B-tree node (Block 2, 4096 bytes = 2^12)
    page_size = 4096
    leaf = bytearray()
    leaf.extend(struct.pack(">II", 0, len(records)))  # next_node = 0, count = len(records)
    for fn, sid, dtype, val in records:
        leaf.extend(encode_ds_record(fn, sid, dtype, val))
    if len(leaf) > page_size:
        raise ValueError(f"DS_Store leaf node exceeded {page_size} bytes ({len(leaf)})")
    leaf.extend(b"\x00" * (page_size - len(leaf)))

    # Build DSDB superblock (Block 1, 32 bytes = 2^5)
    # root_node_block_id=2, tree_height=0, record_count=len(records), node_count=1, page_size=4096
    dsdb = struct.pack(">IIIII", 2, 0, len(records), 1, page_size).ljust(32, b"\x00")

    # Buddy allocator layout (offsets relative to byte 4 of the file):
    # Total allocator data space: 0x3000 (12288 bytes) — cleanly partitioned into power-of-2 buddy blocks:
    #   0x0000 .. 0x0020 (32B,  exp 5): header/reserved (32B)
    #   0x0020 .. 0x0040 (32B,  exp 5): Block 1 (DSDB superblock)
    #   0x0040 .. 0x0800: free buddy blocks (exp 6 @ 0x40, exp 7 @ 0x80, exp 8 @ 0x100, exp 9 @ 0x200, exp 10 @ 0x400)
    #   0x0800 .. 0x1000 (2048B, exp 11): Block 0 (allocator root block)
    #   0x1000 .. 0x2000 (4096B, exp 12): Block 2 (B-tree leaf node)
    #   0x2000 .. 0x3000: not allocated
    # Let's make total size 0x2000 (8192 bytes = 2^13) so every single byte is accounted for in the buddy tree!
    #   0x0000 (exp 5 = 32B):   Buddy header (file bytes 4..36)
    #   0x0020 (exp 5 = 32B):   Block 1 = DSDB superblock
    #   0x0040 (exp 6 = 64B):   free
    #   0x0080 (exp 7 = 128B):  free
    #   0x0100 (exp 8 = 256B):  free
    #   0x0200 (exp 9 = 512B):  free
    #   0x0400 (exp 10 = 1024B): free
    #   0x0800 (exp 11 = 2048B): Block 0 = Allocator root block
    #   0x1000 (exp 12 = 4096B): Block 2 = B-tree leaf node

    block0_addr = 0x0800 | 11  # offset 0x0800, size 2^11 = 2048
    block1_addr = 0x0020 | 5   # offset 0x0020, size 2^5  = 32
    block2_addr = 0x1000 | 12  # offset 0x1000, size 2^12 = 4096

    # Build Block 0 (Allocator root block, 2048 bytes):
    root_blk = bytearray()
    root_blk.extend(struct.pack(">II", 3, 0))  # 3 offsets, unknown=0
    root_blk.extend(struct.pack(">III", block0_addr, block1_addr, block2_addr))
    # Pad offset table to 256 entries (per Bud1 spec)
    root_blk.extend(b"\x00" * ((256 - 3) * 4))
    # TOC: 1 entry ("DSDB" -> block_id 1)
    root_blk.extend(struct.pack(">I", 1))
    root_blk.append(4)
    root_blk.extend(b"DSDB")
    root_blk.extend(struct.pack(">I", 1))
    # 32 free lists (exponents 0..31)
    free_by_exp = {
        6: [0x0040],
        7: [0x0080],
        8: [0x0100],
        9: [0x0200],
        10: [0x0400],
    }
    for exp in range(32):
        items = free_by_exp.get(exp, [])
        root_blk.extend(struct.pack(">I", len(items)))
        for off in items:
            root_blk.extend(struct.pack(">I", off))
    assert len(root_blk) <= 2048
    root_blk.extend(b"\x00" * (2048 - len(root_blk)))

    # Assemble Buddy space (8192 bytes)
    arena = bytearray(0x2000)
    # Bud1 header at arena[0..32] (file offset 4..36)
    bud1_hdr = (
        b"Bud1"
        + struct.pack(">III", 0x0800, 2048, 0x0800)
        + (b"\x00" * 16)
    )
    assert len(bud1_hdr) == 32
    arena[0x0000:0x0020] = bud1_hdr
    arena[0x0020:0x0040] = dsdb
    arena[0x0800:0x1000] = root_blk
    arena[0x1000:0x2000] = leaf

    return b"\x00\x00\x00\x01" + bytes(arena)


def verify_ds_store(data: bytes) -> dict:
    """Self-verify the generated .DS_Store by parsing Bud1 -> DSDB -> B-tree records."""
    assert data[:4] == b"\x00\x00\x00\x01", "Bad alignment header"
    assert data[4:8] == b"Bud1", "Bad Bud1 magic"
    root_off, root_sz, root_off2 = struct.unpack(">III", data[8:20])
    assert root_off == root_off2 and root_sz == 2048
    arena = data[4:]
    root = arena[root_off : root_off + root_sz]
    n_offsets = struct.unpack(">I", root[0:4])[0]
    offsets = [struct.unpack(">I", root[8 + i * 4 : 12 + i * 4])[0] for i in range(n_offsets)]
    toc_pos = 8 + 256 * 4
    toc_count = struct.unpack(">I", root[toc_pos : toc_pos + 4])[0]
    assert toc_count == 1
    klen = root[toc_pos + 4]
    key = root[toc_pos + 5 : toc_pos + 5 + klen]
    assert key == b"DSDB"
    dsdb_bid = struct.unpack(">I", root[toc_pos + 5 + klen : toc_pos + 9 + klen])[0]
    dsdb_off = offsets[dsdb_bid] & ~0x1F
    root_node_bid, height, rec_count, node_count, page_sz = struct.unpack(">IIIII", arena[dsdb_off : dsdb_off + 20])
    assert height == 0 and node_count == 1 and page_sz == 4096
    node_off = offsets[root_node_bid] & ~0x1F
    node = arena[node_off : node_off + page_sz]
    next_id, count = struct.unpack(">II", node[0:8])
    assert next_id == 0 and count == rec_count

    pos = 8
    parsed = {}
    for _ in range(count):
        fn_len = struct.unpack(">I", node[pos : pos + 4])[0]
        pos += 4
        fn = node[pos : pos + fn_len * 2].decode("utf-16-be")
        pos += fn_len * 2
        sid = node[pos : pos + 4].decode("ascii")
        dtype = node[pos + 4 : pos + 8].decode("ascii")
        pos += 8
        if dtype == "blob":
            blen = struct.unpack(">I", node[pos : pos + 4])[0]
            pos += 4
            val = node[pos : pos + blen]
            pos += blen
            if sid in ("bwsp", "icvp"):
                val = plistlib.loads(val)
            elif sid == "Iloc":
                val = struct.unpack(">II", val[:8])
        elif dtype == "type":
            val = node[pos : pos + 4].decode("ascii")
            pos += 4
        else:
            raise ValueError(f"Unsupported type {dtype}")
        parsed[(fn, sid)] = val
    return parsed


def main():
    if len(sys.argv) < 4:
        print("Usage: make_ds_store.py <output_.DS_Store> <volume_name> <app_bundle_name>", file=sys.stderr)
        sys.exit(1)
    out_path, vol_name, app_name = sys.argv[1], sys.argv[2], sys.argv[3]
    blob = build_ds_store(volume_name=vol_name, app_name=app_name)
    parsed = verify_ds_store(blob)
    with open(out_path, "wb") as fp:
        fp.write(blob)
    print(f"Generated & verified .DS_Store ({len(blob)} bytes, {len(parsed)} records) at {out_path}")


if __name__ == "__main__":
    main()

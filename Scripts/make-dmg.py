#!/usr/bin/env python3
"""
Pure-Python macOS UDIF (UDZO) .dmg builder using ISO 9660 + Rock Ridge (RRIP 1.12).
Used as a zero-dependency fallback when macOS hdiutil is unavailable in sandboxed shells.
Preserves exact UTF-8 filenames, POSIX executable bits (+x), code signatures, and symlinks (/Applications).
"""

import base64
import datetime
import os
import stat
import struct
import sys
import uuid
import zlib

SECTOR_SIZE = 2048


def both16(val: int) -> bytes:
    return struct.pack("<H", val) + struct.pack(">H", val)


def both32(val: int) -> bytes:
    return struct.pack("<I", val) + struct.pack(">I", val)


def iso_recording_date(dt: datetime.datetime) -> bytes:
    return struct.pack(
        "BBBBBBb",
        max(0, dt.year - 1900),
        dt.month,
        dt.day,
        dt.hour,
        dt.minute,
        dt.second,
        0,
    )


def iso_dec_date(dt: datetime.datetime) -> bytes:
    s = dt.strftime("%Y%m%d%H%M%S00").encode("ascii")
    return s + b"\x00"


def make_iso_name(name: str, is_dir: bool, used: set) -> bytes:
    cleaned = "".join(c if ("A" <= c <= "Z" or "0" <= c <= "9" or c == "_") else "_" for c in name.upper())
    if is_dir:
        base = (cleaned or "DIR")[:8]
        cand = base
        idx = 1
        while cand in used:
            suffix = f"_{idx}"
            cand = base[: 8 - len(suffix)] + suffix
            idx += 1
        used.add(cand)
        return cand.encode("ascii")
    else:
        parts = cleaned.rsplit(".", 1)
        base = (parts[0] or "FILE")[:8]
        ext = (parts[1][:3] if len(parts) > 1 else "")
        cand = f"{base}.{ext}" if ext else base
        idx = 1
        while cand in used:
            suffix = f"_{idx}"
            cand = f"{base[:8 - len(suffix)]}{suffix}" + (f".{ext}" if ext else "")
            idx += 1
        used.add(cand)
        return (cand + ";1").encode("ascii")


def rr_sp_entry() -> bytes:
    return b"SP" + struct.pack("BBBB", 7, 1, 0xBE, 0xEF) + b"\x00"


def rr_rr_entry(flags: int) -> bytes:
    return b"RR" + struct.pack("BBB", 5, 1, flags)


def rr_er_entry() -> bytes:
    ext_id = b"RRIP_1991A"
    ext_des = b"THE ROCK RIDGE INTERCHANGE PROTOCOL PROVIDES SUPPORT FOR POSIX FILE SYSTEM SEMANTICS"
    ext_src = b"PLEASE CONTACT DISC PUBLISHER FOR SPECIFICATION SOURCE."
    length = 8 + len(ext_id) + len(ext_des) + len(ext_src)
    return b"ER" + struct.pack("BBBBBB", length, 1, len(ext_id), len(ext_des), len(ext_src), 1) + ext_id + ext_des + ext_src


def rr_px_entry(mode: int, nlink: int, inode: int) -> bytes:
    # 36-byte RRIP 1.10/1.12 PX record (universally supported by macOS cd9660)
    return b"PX" + struct.pack("BB", 36, 1) + both32(mode) + both32(nlink) + both32(0) + both32(0)


def rr_nm_entry(name: str) -> bytes:
    raw = name.encode("utf-8")
    out = bytearray()
    # Split if > 240 bytes (standard RRIP continuation)
    pos = 0
    while pos < len(raw):
        chunk = raw[pos : pos + 200]
        pos += len(chunk)
        flags = 0x01 if pos < len(raw) else 0x00
        out += b"NM" + struct.pack("BBB", 5 + len(chunk), 1, flags) + chunk
    return bytes(out)


def rr_sl_entry(target: str) -> bytes:
    comps = bytearray()
    if target.startswith("/"):
        comps += struct.pack("BB", 0x08, 0)  # ROOT
        rest = target.lstrip("/")
    else:
        rest = target
    for part in rest.split("/"):
        if not part or part == ".":
            continue
        if part == "..":
            comps += struct.pack("BB", 0x04, 0)  # PARENT
        else:
            b = part.encode("utf-8")
            comps += struct.pack("BB", 0x00, len(b)) + b
    return b"SL" + struct.pack("BBB", 5 + len(comps), 1, 0) + bytes(comps)


def make_dir_record(
    lba: int,
    size: int,
    dt: datetime.datetime,
    flags: int,
    file_id: bytes,
    sys_use: bytes,
) -> bytes:
    rec = bytearray()
    rec.append(0)  # placeholder for len_dr
    rec.append(0)  # ext attr len
    rec += both32(lba)
    rec += both32(size)
    rec += iso_recording_date(dt)
    rec.append(flags)
    rec.append(0)  # file unit size
    rec.append(0)  # interleave gap
    rec += both16(1)  # volume sequence number
    rec.append(len(file_id))
    rec += file_id
    if len(file_id) % 2 == 0:
        rec.append(0)
    rec += sys_use
    if len(rec) % 2 == 1:
        rec.append(0)
    if len(rec) > 254:
        raise ValueError(f"ISO directory record too large ({len(rec)} bytes) for {file_id!r}")
    rec[0] = len(rec)
    return bytes(rec)


class Node:
    def __init__(self, name: str, iso_name: bytes, host_path: str, is_dir: bool, is_symlink: bool, mode: int, inode: int):
        self.name = name
        self.iso_name = iso_name
        self.host_path = host_path
        self.is_dir = is_dir
        self.is_symlink = is_symlink
        self.mode = mode
        self.inode = inode
        self.children: list[Node] = []
        self.parent: Node | None = None
        self.lba: int = 0
        self.size: int = 0
        self.link_target: str = ""
        self.dir_index: int = 0  # 1-based index in path table


def build_tree(src_dir: str) -> tuple[Node, list[Node], list[Node]]:
    next_inode = [2]
    all_dirs: list[Node] = []
    all_files: list[Node] = []

    root = Node("", b"\x00", src_dir, True, False, stat.S_IFDIR | 0o755, 1)
    root.parent = root

    def walk(node: Node):
        all_dirs.append(node)
        used = set()
        entries = sorted(os.listdir(node.host_path))
        for entry in entries:
            full = os.path.join(node.host_path, entry)
            st = os.lstat(full)
            ino = next_inode[0]
            next_inode[0] += 1

            if stat.S_ISLNK(st.st_mode):
                child = Node(entry, make_iso_name(entry, False, used), full, False, True, stat.S_IFLNK | 0o777, ino)
                child.link_target = os.readlink(full)
                child.parent = node
                node.children.append(child)
            elif stat.S_ISDIR(st.st_mode):
                child = Node(entry, make_iso_name(entry, True, used), full, True, False, stat.S_IFDIR | 0o755, ino)
                child.parent = node
                node.children.append(child)
            elif stat.S_ISREG(st.st_mode):
                perms = 0o755 if (st.st_mode & 0o111) else 0o644
                child = Node(entry, make_iso_name(entry, False, used), full, False, False, stat.S_IFREG | perms, ino)
                child.size = st.st_size
                child.parent = node
                node.children.append(child)
                all_files.append(child)

        # ISO 9660 requires directory entries sorted by ISO file identifier
        node.children.sort(key=lambda c: c.iso_name)
        for child in node.children:
            if child.is_dir:
                walk(child)

    walk(root)
    # Assign breadth-first directory indices for Path Tables
    bfs_dirs: list[Node] = []
    queue = [root]
    while queue:
        cur = queue.pop(0)
        cur.dir_index = len(bfs_dirs) + 1
        bfs_dirs.append(cur)
        for ch in cur.children:
            if ch.is_dir:
                queue.append(ch)
    return root, bfs_dirs, all_files


def pack_dir_records(node: Node, dt: datetime.datetime) -> bytes:
    out = bytearray()

    def append_rec(rec: bytes):
        rem = SECTOR_SIZE - (len(out) % SECTOR_SIZE)
        if rem < len(rec) and (len(out) % SECTOR_SIZE) != 0:
            out.extend(b"\x00" * rem)
        out.extend(rec)

    # "." entry (root includes mandatory SP + RR + ER so macOS cd9660 activates Rock Ridge!)
    if node.parent is node:
        dot_su = rr_sp_entry() + rr_rr_entry(0x01) + rr_px_entry(node.mode, 2, node.inode) + rr_er_entry()
    else:
        dot_su = rr_rr_entry(0x01) + rr_px_entry(node.mode, 2, node.inode)
    append_rec(make_dir_record(node.lba, node.size, dt, 0x02, b"\x00", dot_su))

    # ".." entry
    parent = node.parent or node
    dotdot_su = rr_rr_entry(0x01) + rr_px_entry(parent.mode, 2, parent.inode)
    append_rec(make_dir_record(parent.lba, parent.size, dt, 0x02, b"\x01", dotdot_su))

    for ch in node.children:
        hidden_flag = 0x01 if ch.name.startswith(".") else 0x00
        if ch.is_dir:
            su = rr_rr_entry(0x09) + rr_px_entry(ch.mode, 2, ch.inode) + rr_nm_entry(ch.name)
            append_rec(make_dir_record(ch.lba, ch.size, dt, 0x02 | hidden_flag, ch.iso_name, su))
        elif ch.is_symlink:
            su = rr_rr_entry(0x0D) + rr_px_entry(ch.mode, 1, ch.inode) + rr_nm_entry(ch.name) + rr_sl_entry(ch.link_target)
            append_rec(make_dir_record(0, 0, dt, hidden_flag, ch.iso_name, su))
        else:
            su = rr_rr_entry(0x09) + rr_px_entry(ch.mode, 1, ch.inode) + rr_nm_entry(ch.name)
            append_rec(make_dir_record(ch.lba, ch.size, dt, hidden_flag, ch.iso_name, su))

    if len(out) == 0:
        out.extend(b"\x00" * SECTOR_SIZE)
    elif len(out) % SECTOR_SIZE != 0:
        out.extend(b"\x00" * (SECTOR_SIZE - (len(out) % SECTOR_SIZE)))
    return bytes(out)


def build_path_table(bfs_dirs: list[Node], big_endian: bool) -> bytes:
    fmt32 = ">I" if big_endian else "<I"
    fmt16 = ">H" if big_endian else "<H"
    out = bytearray()
    for d in bfs_dirs:
        ident = b"\x00" if d.parent is d else d.iso_name
        parent_idx = 1 if d.parent is d else d.parent.dir_index
        out.append(len(ident))
        out.append(0)
        out += struct.pack(fmt32, d.lba)
        out += struct.pack(fmt16, parent_idx)
        out += ident
        if len(ident) % 2 == 1:
            out.append(0)
    return bytes(out)


def build_iso9660(src_dir: str, volume_name: str) -> bytes:
    dt = datetime.datetime.now(datetime.timezone.utc)
    root, bfs_dirs, all_files = build_tree(src_dir)

    # First pass: compute directory sizes (using placeholder LBAs)
    for d in bfs_dirs:
        d.size = len(pack_dir_records(d, dt))

    # Compute path table size
    pt_size = len(build_path_table(bfs_dirs, False))
    pt_sectors = max(1, (pt_size + SECTOR_SIZE - 1) // SECTOR_SIZE)

    l_table_lba = 18
    m_table_lba = l_table_lba + pt_sectors
    cur_lba = m_table_lba + pt_sectors

    # Assign directory LBAs
    for d in bfs_dirs:
        d.lba = cur_lba
        cur_lba += d.size // SECTOR_SIZE

    # Assign file LBAs
    for f in all_files:
        if f.size > 0:
            f.lba = cur_lba
            cur_lba += (f.size + SECTOR_SIZE - 1) // SECTOR_SIZE
        else:
            f.lba = 0

    total_sectors = cur_lba

    # Build real path tables
    l_table = build_path_table(bfs_dirs, False)
    m_table = build_path_table(bfs_dirs, True)

    # Assemble ISO image
    iso = bytearray(16 * SECTOR_SIZE)  # System Area (sectors 0..15)

    # Sector 16: Primary Volume Descriptor
    pvd = bytearray(SECTOR_SIZE)
    pvd[0] = 1
    pvd[1:6] = b"CD001"
    pvd[6] = 1
    pvd[8:40] = b"MACOS".ljust(32, b" ")
    vol_id = volume_name.encode("ascii", errors="ignore")[:32] or b"APP_BASKET"
    pvd[40:72] = vol_id.ljust(32, b" ")
    pvd[80:88] = both32(total_sectors)
    pvd[120:124] = both16(1)  # Volume Set Size
    pvd[124:128] = both16(1)  # Volume Sequence Number
    pvd[128:132] = both16(SECTOR_SIZE)
    pvd[132:140] = both32(pt_size)
    pvd[140:144] = struct.pack("<I", l_table_lba)
    pvd[148:152] = struct.pack(">I", m_table_lba)
    root_rec = make_dir_record(root.lba, root.size, dt, 0x02, b"\x00", b"")
    pvd[156 : 156 + len(root_rec)] = root_rec
    pvd[813:830] = iso_dec_date(dt)
    pvd[830:847] = iso_dec_date(dt)
    pvd[847:864] = b"0" * 16 + b"\x00"
    pvd[864:881] = b"0" * 16 + b"\x00"
    pvd[881] = 1
    iso.extend(pvd)

    # Sector 17: Volume Descriptor Set Terminator
    term = bytearray(SECTOR_SIZE)
    term[0] = 255
    term[1:6] = b"CD001"
    term[6] = 1
    iso.extend(term)

    # Path tables
    iso.extend(l_table.ljust(pt_sectors * SECTOR_SIZE, b"\x00"))
    iso.extend(m_table.ljust(pt_sectors * SECTOR_SIZE, b"\x00"))

    # Directory extents
    for d in bfs_dirs:
        data = pack_dir_records(d, dt)
        assert len(data) == d.size
        iso.extend(data)

    # File extents
    for f in all_files:
        if f.size == 0:
            continue
        with open(f.host_path, "rb") as fp:
            raw = fp.read()
        iso.extend(raw)
        rem = len(raw) % SECTOR_SIZE
        if rem != 0:
            iso.extend(b"\x00" * (SECTOR_SIZE - rem))

    assert len(iso) == total_sectors * SECTOR_SIZE
    return bytes(iso)


def wrap_udzo_dmg(raw_image: bytes, out_path: str):
    sector_size = 512
    assert len(raw_image) % sector_size == 0
    total_sectors = len(raw_image) // sector_size

    chunk_sectors = 256  # 128 KB per compressed chunk
    chunk_bytes = chunk_sectors * sector_size

    compressed_fork = bytearray()
    mish_chunks = bytearray()
    raw_crc = 0

    for sec_start in range(0, total_sectors, chunk_sectors):
        sec_cnt = min(chunk_sectors, total_sectors - sec_start)
        offset = sec_start * sector_size
        chunk = raw_image[offset : offset + sec_cnt * sector_size]
        raw_crc = zlib.crc32(chunk, raw_crc)

        comp_offset = len(compressed_fork)
        comp = zlib.compress(chunk, level=6)
        compressed_fork.extend(comp)

        # 40-byte BLKXChunkEntry: entry_type(4), comment(4), sector_number(8), sector_count(8), compressed_offset(8), compressed_length(8)
        mish_chunks.extend(
            struct.pack(">IIQQQQ", 0x80000005, 0, sec_start, sec_cnt, comp_offset, len(comp))
        )

    # Terminator chunk (0xFFFFFFFF)
    mish_chunks.extend(struct.pack(">IIQQQQ", 0xFFFFFFFF, 0, total_sectors, 0, len(compressed_fork), 0))
    num_chunks = (len(mish_chunks)) // 40

    raw_crc &= 0xFFFFFFFF
    data_crc = zlib.crc32(compressed_fork) & 0xFFFFFFFF

    # 204-byte BLKXTable (mish) header
    mish_checksum = struct.pack(">II", 2, 32) + struct.pack(">I", raw_crc) + (b"\x00" * 124)  # 136 bytes
    mish_header = (
        b"mish"
        + struct.pack(">IQQQII", 1, 0, total_sectors, 0, 512, 0)
        + (b"\x00" * 24)
        + mish_checksum
        + struct.pack(">I", num_chunks)
    )
    assert len(mish_header) == 204
    mish_blob = mish_header + bytes(mish_chunks)
    # Apple UDIF master checksum is CRC-32 of the concatenated 4-byte big-endian BLKX checksums
    master_crc = zlib.crc32(struct.pack(">I", raw_crc)) & 0xFFFFFFFF

    mish_b64 = base64.b64encode(mish_blob).decode("ascii")
    mish_b64_wrapped = "\n".join(mish_b64[i : i + 68] for i in range(0, len(mish_b64), 68))

    plist_xml = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
\t<key>resource-fork</key>
\t<dict>
\t\t<key>blkx</key>
\t\t<array>
\t\t\t<dict>
\t\t\t\t<key>Attributes</key>
\t\t\t\t<string>0x0050</string>
\t\t\t\t<key>CFName</key>
\t\t\t\t<string>Whole Disk (ISO 9660)</string>
\t\t\t\t<key>Data</key>
\t\t\t\t<data>
{mish_b64_wrapped}
\t\t\t\t</data>
\t\t\t\t<key>ID</key>
\t\t\t\t<string>0</string>
\t\t\t\t<key>Name</key>
\t\t\t\t<string>Whole Disk (ISO 9660)</string>
\t\t\t</dict>
\t\t</array>
\t</dict>
</dict>
</plist>
""".encode("utf-8")

    xml_offset = len(compressed_fork)
    xml_length = len(plist_xml)

    # Exact 512-byte Apple UDIF koly trailer
    data_fork_checksum = struct.pack(">II", 2, 32) + struct.pack(">I", data_crc) + (b"\x00" * 124)  # 136 bytes @ 80
    master_checksum = struct.pack(">II", 2, 32) + struct.pack(">I", master_crc) + (b"\x00" * 124)  # 136 bytes @ 352
    uid = uuid.uuid4().bytes

    koly = (
        b"koly"                                                          # 0..4
        + struct.pack(">III", 4, 512, 1)                                 # 4..16: version, header_size, flags
        + struct.pack(">QQQQQ", 0, 0, len(compressed_fork), 0, 0)        # 16..56: running/data/rsrc offsets & lengths
        + struct.pack(">II", 1, 1)                                       # 56..64: segment_number, segment_count
        + uid                                                            # 64..80: segment_id (UUID)
        + data_fork_checksum                                             # 80..216: data fork checksum (136B)
        + struct.pack(">QQ", xml_offset, xml_length)                     # 216..232: xml_offset, xml_length
        + (b"\x00" * 120)                                                # 232..352: reserved (120B)
        + master_checksum                                                # 352..488: master checksum (136B)
        + struct.pack(">IQ", 1, total_sectors)                           # 488..500: image_variant, sector_count
        + (b"\x00" * 12)                                                 # 500..512: reserved (12B)
    )
    assert len(koly) == 512

    with open(out_path, "wb") as fp:
        fp.write(compressed_fork)
        fp.write(plist_xml)
        fp.write(koly)


def main():
    if len(sys.argv) < 4:
        print("Usage: make_dmg.py <src_folder> <output.dmg> <volume_name>", file=sys.stderr)
        sys.exit(1)
    src_dir, out_dmg, vol_name = sys.argv[1], sys.argv[2], sys.argv[3]
    raw_iso = build_iso9660(src_dir, vol_name)
    wrap_udzo_dmg(raw_iso, out_dmg)
    print(f"Generated UDZO DMG at {out_dmg} ({os.path.getsize(out_dmg)} bytes)")


if __name__ == "__main__":
    main()

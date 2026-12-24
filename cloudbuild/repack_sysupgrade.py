#!/usr/bin/env python3
"""Repack BE6500 sysupgrade images with directory entry and OpenWrt fwtool metadata.

OpenWrt's platform_check_image expects a tar directory entry like
``sysupgrade-jdcloud_be6500/`` and the router's validate_firmware_image requires
an appended fwtool metadata trailer (REQUIRE_IMAGE_METADATA=1).
"""
from __future__ import annotations

import hashlib
import io
import json
import struct
import sys
import tarfile
import time
import zlib
from pathlib import Path

BOARD_DIR = "sysupgrade-jdcloud_be6500"

METADATA = {
    "metadata_version": "1.1",
    "compat_version": "1.0",
    "supported_devices": ["jdcloud,be6500"],
    "version": {
        "dist": "ImmortalWrt",
        "version": "24.10-SNAPSHOT",
        "revision": "r0-99ca940",
        "target": "qualcommax/ipq53xx",
        "board": "jdcloud_be6500",
    },
}


def build_tar(src: Path) -> bytes:
    with tarfile.open(src, "r:") as tin:
        members = {}
        for member in tin.getmembers():
            if member.isfile():
                fh = tin.extractfile(member)
                if fh is None:
                    raise RuntimeError(f"cannot read tar member: {member.name}")
                members[member.name] = (fh.read(), member)

    required = [f"{BOARD_DIR}/{name}" for name in ("CONTROL", "kernel", "root")]
    for name in required:
        if name not in members:
            raise RuntimeError(f"missing member: {name}")

    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode="w", format=tarfile.USTAR_FORMAT) as tout:
        dir_info = tarfile.TarInfo(f"{BOARD_DIR}/")
        dir_info.type = tarfile.DIRTYPE
        dir_info.mode = 0o755
        dir_info.uid = 0
        dir_info.gid = 0
        dir_info.uname = "root"
        dir_info.gname = "root"
        dir_info.mtime = int(time.time())
        tout.addfile(dir_info)

        for name in required:
            data, src_info = members[name]
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mode = 0o644
            info.uid = 0
            info.gid = 0
            info.uname = "root"
            info.gname = "root"
            info.mtime = int(src_info.mtime)
            tout.addfile(info, io.BytesIO(data))

    return out.getvalue()


def append_fwtool_metadata(image: bytes, metadata: dict) -> bytes:
    meta_bytes = json.dumps(
        metadata, ensure_ascii=False, separators=(",", ":")
    ).encode("utf-8")
    header = b"\x00" * 8  # struct fwimage_header { version=0, flags=0 }

    # fwtool starts with ~0 and does not apply the final xor.
    crc_value = zlib.crc32(image + header + meta_bytes) & 0xFFFFFFFF
    raw_crc = crc_value ^ 0xFFFFFFFF

    trailer_size = 8 + 16 + len(meta_bytes)
    trailer = (
        b"FWx0"
        + struct.pack(">I", raw_crc)
        + bytes((1, 0, 0, 0))  # type=FWIMAGE_INFO, 3 pad bytes
        + struct.pack(">I", trailer_size)
    )
    assert len(trailer) == 16, len(trailer)
    return image + header + meta_bytes + trailer


def main() -> int:
    if len(sys.argv) != 3:
        print(f"usage: {sys.argv[0]} <old.bin> <fixed.bin>", file=sys.stderr)
        return 2
    src = Path(sys.argv[1])
    dst = Path(sys.argv[2])
    tar_bytes = build_tar(src)
    fixed = append_fwtool_metadata(tar_bytes, METADATA)
    dst.write_bytes(fixed)
    print(json.dumps({
        "src": str(src),
        "dst": str(dst),
        "size": len(fixed),
        "sha256": hashlib.sha256(fixed).hexdigest(),
    }, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
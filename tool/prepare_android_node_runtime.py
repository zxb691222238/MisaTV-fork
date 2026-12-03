#!/usr/bin/env python3
"""Stage the verified Node.js runtime used by the full Android flavor.

The runtime is downloaded at build time, not committed as a large binary. Only
libnode.so, libc++_shared.so and DSH-Android's PIE Node launcher are copied into
jniLibs. TV builds deliberately do not receive these files.

Usage:
    python tool/prepare_android_node_runtime.py
    python tool/prepare_android_node_runtime.py --force
"""

from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import struct
import tarfile
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
RELEASE = "native-node24.22.1-c5b68634a6"
ARCHIVE_NAME = f"{RELEASE}.tar.gz"
ARCHIVE_URLS = (
    "https://github.com/jackwener/DSH-Android/releases/download/"
    f"{RELEASE}/{ARCHIVE_NAME}",
    # 部分构建网络无法稳定访问 GitHub Release 资产域名；哈希仍固定校验。
    "https://gh-proxy.com/https://github.com/jackwener/DSH-Android/releases/download/"
    f"{RELEASE}/{ARCHIVE_NAME}",
)
ARCHIVE_SHA256 = "0296ea617f56333bde16bf152806ac624605dd18142fb92b94f7f196723cde76"
ABI = "arm64-v8a"
FILES = {
    "libnode.so": "libnode.so",
    "libc++_shared.so": "libc++_shared.so",
    # Upstream's launcher is already a PIE executable linked to libnode.so.
    "libdshnode.so": "libnode_launcher.so",
}


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def download(cache: Path, force: bool) -> Path:
    archive = cache / ARCHIVE_NAME
    cache.mkdir(parents=True, exist_ok=True)
    if not force and archive.is_file() and sha256(archive) == ARCHIVE_SHA256:
        print(f"Using cached {ARCHIVE_NAME}")
        return archive

    partial = archive.with_suffix(archive.suffix + ".part")
    failures = []
    for url in ARCHIVE_URLS:
        partial.unlink(missing_ok=True)
        print(f"Downloading {url}")
        request = urllib.request.Request(
            url,
            headers={"User-Agent": "MisaTV-Android-runtime-builder"},
        )
        try:
            with urllib.request.urlopen(request, timeout=90) as response, partial.open(
                "wb"
            ) as output:
                shutil.copyfileobj(response, output, length=1024 * 1024)
            break
        except Exception as error:
            failures.append(f"{url}: {error}")
    else:
        partial.unlink(missing_ok=True)
        raise RuntimeError("Runtime archive download failed: " + "; ".join(failures))
    actual = sha256(partial)
    if actual != ARCHIVE_SHA256:
        partial.unlink(missing_ok=True)
        raise RuntimeError(
            f"Runtime archive SHA-256 mismatch: expected {ARCHIVE_SHA256}, got {actual}"
        )
    os.replace(partial, archive)
    return archive


def validate_elf(name: str, data: bytes) -> None:
    """Reject a library that Android cannot map or execute as our launcher."""
    if len(data) < 64 or data[:4] != b"\x7fELF" or data[4:6] != b"\x02\x01":
        raise RuntimeError(f"{name} is not a little-endian ELF64 file")
    elf_type, machine = struct.unpack_from("<HH", data, 16)
    if machine != 183 or elf_type != 3:
        raise RuntimeError(f"{name} is not an AArch64 PIE/shared object")
    phoff = struct.unpack_from("<Q", data, 32)[0]
    phentsize, phnum = struct.unpack_from("<HH", data, 54)
    if phentsize != 56 or phoff + phentsize * phnum > len(data):
        raise RuntimeError(f"{name} has an invalid ELF program-header table")

    loads = []
    interp = None
    dynamic = None
    android_api = None
    for index in range(phnum):
        offset = phoff + index * phentsize
        kind, _flags, file_offset, vaddr, _paddr, file_size, _mem_size, align = (
            struct.unpack_from("<IIQQQQQQ", data, offset)
        )
        if kind == 1:  # PT_LOAD
            if align < 0x4000:
                raise RuntimeError(f"{name} has a LOAD segment below 16 KB alignment")
            loads.append((vaddr, file_offset, file_size))
        elif kind == 3:  # PT_INTERP
            interp = data[file_offset : file_offset + file_size].rstrip(b"\0")
        elif kind == 2:  # PT_DYNAMIC
            dynamic = (file_offset, file_size)
        elif kind == 4:  # PT_NOTE: NT_ANDROID_TYPE_IDENT carries the minimum API.
            cursor = file_offset
            end = file_offset + file_size
            if end > len(data):
                raise RuntimeError(f"{name} has a PT_NOTE segment outside the file")
            while cursor + 12 <= end:
                namesz, descsz, note_type = struct.unpack_from(
                    "<III", data, cursor
                )
                name_offset = cursor + 12  # Elf64_Nhdr is three uint32 values.
                note_name = data[name_offset : name_offset + namesz].rstrip(b"\0")
                desc_offset = (name_offset + namesz + 3) & ~3
                desc_end = desc_offset + descsz
                if desc_end > end:
                    raise RuntimeError(f"{name} has a malformed ELF note")
                if (
                    note_name == b"Android"
                    and note_type == 1
                    and descsz >= 4
                ):
                    android_api = struct.unpack_from("<I", data, desc_offset)[0]
                cursor = (desc_end + 3) & ~3

    if name == "libnode_launcher.so":
        if interp != b"/system/bin/linker64":
            raise RuntimeError("Node launcher does not use Android's linker64")
        if b"_ZN4node5StartEiPPc\0" not in data:
            raise RuntimeError("Node launcher does not reference node::Start")
    elif interp is not None:
        raise RuntimeError(f"{name} unexpectedly contains an ELF interpreter")
    if name != "libc++_shared.so":
        if android_api is None or android_api < 29:
            raise RuntimeError(f"{name} is not marked for Android API 29+")

    if name == "libnode_launcher.so" and dynamic is not None:
        dyn_offset, dyn_size = dynamic
        tags = {}
        needed = []
        for offset in range(dyn_offset, dyn_offset + dyn_size, 16):
            tag, value = struct.unpack_from("<QQ", data, offset)
            if tag == 0:
                break
            tags[tag] = value
            if tag == 1:
                needed.append(value)
        strtab = tags.get(5)
        if strtab is not None:
            for vaddr, file_offset, file_size in loads:
                if vaddr <= strtab < vaddr + file_size:
                    strtab_offset = file_offset + strtab - vaddr
                    break
            else:
                raise RuntimeError("Node launcher DT_STRTAB is outside LOAD segments")
            library_names = [
                data[strtab_offset + index :].split(b"\0", 1)[0]
                for index in needed
            ]
            if b"libnode.so" not in library_names:
                raise RuntimeError("Node launcher is not linked to libnode.so")
            runpath = tags.get(29, tags.get(15))
            if (
                runpath is None
                or data[strtab_offset + runpath :].split(b"\0", 1)[0] != b"$ORIGIN"
            ):
                raise RuntimeError("Node launcher lacks RUNPATH $ORIGIN")


def stage(archive: Path, destination: Path) -> None:
    with tarfile.open(archive, "r:gz") as bundle:
        members = {member.name: member for member in bundle.getmembers()}
        sums_member = members.get("SHA256SUMS")
        if sums_member is None or not sums_member.isfile():
            raise RuntimeError("Runtime archive is missing SHA256SUMS")
        sums_stream = bundle.extractfile(sums_member)
        if sums_stream is None:
            raise RuntimeError("Cannot read runtime archive SHA256SUMS")
        expected = {}
        for raw_line in sums_stream.read().decode("utf-8").splitlines():
            digest, name = raw_line.split(maxsplit=1)
            expected[name.lstrip("*")] = digest.lower()

        selected: dict[str, bytes] = {}
        for source, target in FILES.items():
            name = f"{ABI}/{source}"
            member = members.get(name)
            if member is None or not member.isfile():
                raise RuntimeError(f"Runtime archive is missing {name}")
            stream = bundle.extractfile(member)
            if stream is None:
                raise RuntimeError(f"Cannot read {name}")
            data = stream.read()
            actual = hashlib.sha256(data).hexdigest()
            if expected.get(name) != actual:
                raise RuntimeError(f"Runtime member SHA-256 mismatch: {name}")
            validate_elf(target, data)
            selected[target] = data

    destination.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".node-stage-", dir=destination.parent) as temp:
        staging = Path(temp)
        for name, data in selected.items():
            output = staging / name
            output.write_bytes(data)
            output.chmod(0o755)
        for name in FILES.values():
            os.replace(staging / name, destination / name)
    for name in FILES.values():
        print(f"Staged {destination / name} ({sha256(destination / name)})")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--force", action="store_true", help="Download again")
    args = parser.parse_args()
    cache = ROOT / ".rtcache" / "android-node"
    destination = ROOT / "android" / "app" / "src" / "full" / "jniLibs" / ABI
    archive = download(cache, args.force)
    stage(archive, destination)
    print("Android ARM64 Node.js 24.22.1 runtime is ready (Android 10 / API 29+).")


if __name__ == "__main__":
    main()

"""校验 APK 内的 Node 运行时与 staged jniLibs 是同一份构建产物。

为什么比对 ELF build-id 而不是 sha256：
  release 构建时 AGP 会 strip 掉 jniLibs 里的调试符号。三个库里只有
  libc++_shared.so 带 .debug_* 段（实测 9290184 字节、6 个段），strip 之后
  字节内容必然变化；libnode.so / libnode_launcher.so 本来就没有调试段，
  哈希不变。所以逐字节 sha256 只在第三个库上失败，这不是运行时损坏。

  .note.gnu.build-id 在链接期生成、位于 ALLOC 段，strip 调试符号不动它，
  因此它才是「是否同一份链接产物」的稳定身份。
"""

import argparse
import struct
import sys
import zipfile
from pathlib import Path

LIBS = ("libnode.so", "libnode_launcher.so", "libc++_shared.so")
ABI = "arm64-v8a"


def build_id(data: bytes) -> str:
    """返回 ELF 的 GNU build-id；没有就返回 "none"。"""
    if data[:4] != b"\x7fELF":
        return "notelf"
    shoff = struct.unpack_from("<Q", data, 0x28)[0]
    shentsize = struct.unpack_from("<H", data, 0x3A)[0]
    shnum = struct.unpack_from("<H", data, 0x3C)[0]
    shstrndx = struct.unpack_from("<H", data, 0x3E)[0]
    if shnum == 0 or shstrndx >= shnum:
        return "none"
    shstr = struct.unpack_from("<Q", data, shoff + shstrndx * shentsize + 0x18)[0]
    for index in range(shnum):
        offset = shoff + index * shentsize
        name_offset = struct.unpack_from("<I", data, offset)[0]
        end = data.index(b"\x00", shstr + name_offset)
        if data[shstr + name_offset:end] != b".note.gnu.build-id":
            continue
        note_offset = struct.unpack_from("<Q", data, offset + 0x18)[0]
        note_size = struct.unpack_from("<Q", data, offset + 0x20)[0]
        note = data[note_offset:note_offset + note_size]
        if len(note) < 12:
            return "malformed"
        namesz, descsz = struct.unpack_from("<II", note, 0)
        return note[12 + ((namesz + 3) & ~3):][:descsz].hex()
    return "none"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    parser.add_argument("staged", type=Path, help="android/app/src/full/jniLibs/<abi>")
    args = parser.parse_args()

    if not args.apk.is_file():
        print(f"::error::找不到 APK：{args.apk}")
        return 1

    failed = False
    with zipfile.ZipFile(args.apk) as apk:
        names = set(apk.namelist())
        for lib in LIBS:
            entry = f"lib/{ABI}/{lib}"
            if entry not in names:
                print(f"::error::APK 缺少 {entry}")
                failed = True
                continue
            staged_file = args.staged / lib
            if not staged_file.is_file():
                print(f"::error::staged 运行时缺少 {staged_file}")
                failed = True
                continue
            expected = build_id(staged_file.read_bytes())
            actual = build_id(apk.read(entry))
            print(f"{lib} staged={expected[:16]} apk={actual[:16]}")
            if expected in ("none", "notelf", "malformed"):
                print(f"::error::无法从 staged {lib} 读出 build-id（{expected}）")
                failed = True
            elif expected != actual:
                print(f"::error::APK 内 {lib} 的 build-id 与已验证的运行时不一致")
                failed = True

    if failed:
        return 1
    print("APK 内 Node 运行时与 staged jniLibs 的 build-id 一致")
    return 0


if __name__ == "__main__":
    sys.exit(main())

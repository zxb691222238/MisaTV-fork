"""从 APK 的 AndroidManifest.xml 读取 extractNativeLibs 属性。

apkanalyzer manifest print 在不同 SDK 版本上输出格式不一致（有时省略
未显式声明的属性，有时直接失败），而 AGP 会把 extractNativeLibs 写进
二进制 manifest 的 application 节点。这里直接解析二进制 AXML，
只依赖 APK 本身，不依赖 SDK 工具是否可用。
"""

import struct
import sys
import zipfile
from pathlib import Path

ATTR_EXTRACT_NATIVE_LIBS = 0x010104EA  # android:extractNativeLibs


def _string_pool(data: bytes, offset: int) -> list:
    chunk_type, header_size, chunk_size = struct.unpack_from("<HHI", data, offset)
    assert chunk_type == 0x0001, "not a string pool: %#x" % chunk_type
    count, _styles, flags, strings_start, _styles_start = struct.unpack_from(
        "<IIIII", data, offset + 8
    )
    utf8 = bool(flags & 0x100)
    offsets = struct.unpack_from("<%dI" % count, data, offset + header_size)
    base = offset + strings_start
    out = []
    for rel in offsets:
        pos = base + rel
        if utf8:
            pos += 2 if data[pos] & 0x80 else 1
            n = data[pos]
            if n & 0x80:
                n = ((n & 0x7F) << 8) | data[pos + 1]
                pos += 1
            pos += 1
            out.append(data[pos:pos + n].decode("utf-8", "replace"))
        else:
            n = struct.unpack_from("<H", data, pos)[0]
            pos += 2
            if n & 0x8000:
                n = ((n & 0x7FFF) << 16) | struct.unpack_from("<H", data, pos)[0]
                pos += 2
            out.append(data[pos:pos + n * 2].decode("utf-16-le", "replace"))
    return out


def read_extract_native_libs(manifest: bytes):
    """返回 application 节点上的 extractNativeLibs；未声明返回 None。"""
    chunk_type, header_size, _size = struct.unpack_from("<HHI", manifest, 0)
    assert chunk_type == 0x0003, "not an AXML: %#x" % chunk_type
    offset = header_size
    strings = []
    resource_ids = []
    while offset < len(manifest):
        ctype, chsize, csize = struct.unpack_from("<HHI", manifest, offset)
        if ctype == 0x0001:
            strings = _string_pool(manifest, offset)
        elif ctype == 0x0180:
            count = (csize - chsize) // 4
            resource_ids = list(struct.unpack_from("<%dI" % count, manifest, offset + chsize))
        elif ctype == 0x0102:  # START_TAG
            name_idx = struct.unpack_from("<I", manifest, offset + 20)[0]
            attr_start, attr_size, attr_count = struct.unpack_from("<HHH", manifest, offset + 24)
            tag = strings[name_idx] if name_idx < len(strings) else ""
            if tag == "application":
                for index in range(attr_count):
                    a = offset + 16 + attr_start + index * attr_size
                    _ans, aname, raw, _tsz, _res0, dtype, adata = struct.unpack_from(
                        "<IIIHBBI", manifest, a
                    )
                    attr_name = strings[aname] if aname < len(strings) else ""
                    is_attr = attr_name == "extractNativeLibs" or (
                        aname < len(resource_ids)
                        and resource_ids[aname] == ATTR_EXTRACT_NATIVE_LIBS
                    )
                    if is_attr:
                        if raw != 0xFFFFFFFF and raw < len(strings):
                            return strings[raw].strip().lower() == "true"
                        return bool(adata)
                return None
        offset += csize
    return None


def main() -> int:
    apk = Path(sys.argv[1])
    with zipfile.ZipFile(apk) as z:
        manifest = z.read("AndroidManifest.xml")
    value = read_extract_native_libs(manifest)
    if value is None:
        print("::error::APK 的 application 节点没有声明 extractNativeLibs，Node 启动器无法执行")
        return 1
    if not value:
        print("::error::APK 的 extractNativeLibs=false，Node 启动器无法从 nativeLibraryDir 执行")
        return 1
    print("extractNativeLibs=true")
    return 0


if __name__ == "__main__":
    sys.exit(main())

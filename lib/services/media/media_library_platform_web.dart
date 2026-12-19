// Web：没有可直接读取的本机文件。
bool localMediaFileReadable(String path) => false;

bool localMediaPathWithin(String root, String path) => false;

String localMediaRootKey(String path) {
  var hash = 0x811c9dc5;
  for (final unit in path.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return 'dir:${hash.toRadixString(16).padLeft(8, '0')}';
}

String localMediaRootLabel(String path) => '浏览器目录';

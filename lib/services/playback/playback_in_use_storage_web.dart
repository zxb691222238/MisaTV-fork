// Web：没有跨窗口本地文件，保持进程内登记。
void writePlaybackInUsePaths(String owner, Set<String> paths) {}

void clearAllPlaybackInUsePaths() {}

Set<String> readPlaybackInUsePaths() => const <String>{};

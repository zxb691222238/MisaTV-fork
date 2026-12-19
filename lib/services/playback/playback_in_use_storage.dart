// MISA-06-01 A3：跨窗口在播文件登记（桌面端落临时目录，供主窗/子窗共享）。
//
// 每个窗口/进程只写自己的 owner 文件，读取时合并所有未过期文件；不写日志，
// 只保存本地文件路径与时间戳，不含 URL 查询串或凭据。
library;

export 'playback_in_use_storage_io.dart'
    if (dart.library.js_interop) 'playback_in_use_storage_web.dart';

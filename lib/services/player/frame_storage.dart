// 截图落盘的平台条件导入：IO 写应用支持目录，Web 明确不支持。
export 'frame_storage_io.dart'
    if (dart.library.js_interop) 'frame_storage_web.dart'
    if (dart.library.html) 'frame_storage_web.dart';

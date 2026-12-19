// 媒体库本机文件存在性与目录边界检查（条件导出入口）。
export 'media_library_platform_io.dart'
    if (dart.library.html) 'media_library_platform_web.dart';

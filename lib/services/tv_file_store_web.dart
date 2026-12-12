/// Web 版没有本地文件：导入导出统一不可用。
Future<String> exportTextFile(String name, String text) async => '';

Future<List<({String name, String path})>> listExportFiles(
  String suffix,
) async => const [];

Future<String?> readTextFile(String path) async => null;

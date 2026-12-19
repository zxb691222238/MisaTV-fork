// 媒体服务器剧集身份：从播放地址解析真实 itemId。
//
// 媒体库播放会话依赖 `/Videos/<itemId>/stream` 的路径解析；地址缺失标识、
// 被代理改写或使用非标准路径时必须返回空串，由调用方按“身份不明”处理，
// 绝不沿用上一集的 itemId 写到错误条目。
String mediaServerItemIdFromUrl(String url) {
  final text = url.trim();
  if (text.isEmpty) return '';
  final uri = Uri.tryParse(text);
  if (uri == null || !uri.hasAuthority) return '';
  final segments = uri.pathSegments;
  for (var i = 0; i + 1 < segments.length; i++) {
    final marker = segments[i].trim().toLowerCase();
    if (marker != 'videos' && marker != 'items') continue;
    final id = segments[i + 1].trim();
    if (id.isEmpty) return '';
    final lower = id.toLowerCase();
    if (lower == 'stream' || lower == 'download' || lower == 'original') {
      return '';
    }
    return id;
  }
  return '';
}

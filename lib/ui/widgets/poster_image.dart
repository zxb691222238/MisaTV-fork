import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/discover/cover_images.dart';

typedef PosterSource = (String, Map<String, String>);

/// 搜索和详情采用同一套补图策略。预览直接复用选中的原图，不再猜测地址。
class PosterImage extends StatefulWidget {
  const PosterImage({
    super.key,
    required this.name,
    required this.year,
    required this.sources,
    required this.placeholder,
    this.cacheWidth = 320,
    this.onPreview,
    this.lookup,
  });

  final String name;
  final String year;
  final List<PosterSource> sources;
  final Widget placeholder;
  final int cacheWidth;
  final ValueChanged<ImageProvider>? onPreview;
  final CoverLookup? lookup;

  @override
  State<PosterImage> createState() => _PosterImageState();
}

class _PosterImageState extends State<PosterImage> {
  final _network = <PosterSource>[];
  final _embedded = <String>[];
  int _generation = 0;
  final _lookupTitles = <String>[];
  final _triedUrls = <String>{};
  ImageProvider? _image;

  @override
  void initState() {
    super.initState();
    _reset();
  }

  @override
  void didUpdateWidget(PosterImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.name != widget.name ||
        oldWidget.year != widget.year ||
        oldWidget.sources.length != widget.sources.length ||
        widget.sources.asMap().entries.any((entry) {
          final old = oldWidget.sources[entry.key];
          return old.$1 != entry.value.$1 || !mapEquals(old.$2, entry.value.$2);
        })) {
      _reset();
    }
  }

  void _reset() {
    _generation++;
    _lookupTitles.clear();
    _triedUrls.clear();
    _network.clear();
    _embedded.clear();
    for (final (raw, headers) in widget.sources) {
      final url = raw.trim();
      if (url.isEmpty) continue;
      // 小雅等目录源会把站点图标作为内嵌封面返回，优先用按片名匹配的海报。
      if (url.startsWith('data:')) {
        if (!_embedded.contains(url)) _embedded.add(url);
      } else if (!_network.any(
        (s) => s.$1 == url && mapEquals(s.$2, headers),
      )) {
        _network.add((url, headers));
      }
    }
    final name = widget.name.trim();
    if (name.isNotEmpty) _lookupTitles.add(name);
    // 目录源有时附加拼音首字母。原名补图加载失败后再试去掉前缀的片名。
    if (_embedded.isNotEmpty && RegExp(r'^[A-Z][一-龥]').hasMatch(name)) {
      _lookupTitles.add(name.substring(1));
    }
    _advance();
  }

  void _advance() {
    _image = null;
    if (_network.isNotEmpty) {
      final (url, headers) = _network.removeAt(0);
      _triedUrls.add(url);
      _image = NetworkImage(
        doubanImageDisplayUrl(url),
        headers: headers.isEmpty || isDoubanImageUrl(url) ? null : headers,
      );
      return;
    }
    if (_lookupTitles.isNotEmpty) {
      unawaited(_lookup(_generation, _lookupTitles.removeAt(0)));
      return;
    }
    while (_embedded.isNotEmpty) {
      final raw = _embedded.removeAt(0);
      try {
        final data = UriData.parse(raw);
        if (!data.mimeType.startsWith('image/')) continue;
        final bytes = data.contentAsBytes();
        if (bytes.isEmpty) continue;
        _image = MemoryImage(bytes);
        return;
      } on FormatException {
        continue;
      }
    }
  }

  Future<void> _lookup(int generation, String title) async {
    String? url;
    try {
      url = await Future<String?>.sync(
        () =>
            widget.lookup?.call(title, widget.year) ??
            CoverImages.instance.resolve(title, year: widget.year),
      );
    } catch (_) {
      // 单次查询异常与没有匹配结果一样，继续尝试剩余候选。
    }
    if (!mounted || generation != _generation) return;
    if (url != null && url.isNotEmpty && !_triedUrls.contains(url)) {
      _network.add((url, const {}));
    }
    setState(_advance);
  }

  @override
  Widget build(BuildContext context) {
    final provider = _image;
    if (provider == null) return widget.placeholder;
    final preview = widget.onPreview;
    return Image(
      image: ResizeImage.resizeIfNeeded(widget.cacheWidth, null, provider),
      fit: BoxFit.cover,
      filterQuality: FilterQuality.low,
      frameBuilder: (context, child, frame, synchronous) {
        if (frame == null) return widget.placeholder;
        if (preview == null) return child;
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(onTap: () => preview(provider), child: child),
        );
      },
      errorBuilder: (_, _, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(provider, _image)) setState(_advance);
        });
        return widget.placeholder;
      },
    );
  }
}

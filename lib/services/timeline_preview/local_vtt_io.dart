/// Local same-directory WebVTT preview loader (dart:io implementation).
///
/// Internal to the timeline preview module; Web uses `local_vtt_stub.dart`.
/// Read-only: the index and images are only ever opened for reading.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'local_vtt_index.dart';
import 'timeline_preview_contract.dart';
import 'timeline_preview_internals.dart';

/// Creates the local same-directory VTT provider for [localVideoPath].
///
/// The index is discovered lazily on first use from `<video stem>.vtt`.
/// Returns `null` (no provider) when the path has no usable file stem.
TimelineUnitLoader? createLocalVttLoader({
  required String? localVideoPath,
  int maxWidth = 320,
  int maxHeight = 180,
}) {
  if (localVideoPath == null || localVideoPath.trim().isEmpty) return null;
  final String indexFileName = vttFileNameForVideo(localVideoPath);
  if (indexFileName.isEmpty) return null;
  return _LocalVttLoader(
    localVideoPath: localVideoPath,
    indexFileName: indexFileName,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );
}

class _LoadedVttImage {
  const _LoadedVttImage(this.bytes);
  final Uint8List bytes;
}

class _LocalVttLoader implements TimelineUnitLoader, TimelinePreviewReleasable {
  _LocalVttLoader({
    required this.localVideoPath,
    required this.indexFileName,
    required this.maxWidth,
    required this.maxHeight,
  });

  final String localVideoPath;
  final String indexFileName;
  final int maxWidth;
  final int maxHeight;

  bool _disposed = false;

  /// Lazily discovered index state, keyed by index file name. Kept for the
  /// lifetime of this loader (within one source) so absent/bad indexes are not
  /// re-read for every request. Null entries are never stored: total failures
  /// are cached as an empty-cue state.
  final Map<String, _VttIndexState> _indexes = <String, _VttIndexState>{};

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _indexes.clear();
  }

  _VttIndexState? _indexState() {
    if (_disposed) return null;
    final _VttIndexState? cached = _indexes[indexFileName];
    if (cached != null) return cached;
    final _VttIndexState built = _loadIndex();
    _indexes[indexFileName] = built;
    return built;
  }

  _VttIndexState _loadIndex() {
    try {
      final String? videoReal = _tryCanonicalPath(localVideoPath);
      final String? videoDir = videoReal != null
          ? _dirName(videoReal)
          : _tryCanonicalPath(_dirName(localVideoPath));
      if (videoDir == null) {
        return const _VttIndexState(indexRealPath: null, cues: <VttImageCue>[]);
      }
      final String? indexReal = _tryCanonicalPath(
        _joinPath(videoDir, indexFileName),
      );
      if (indexReal == null) {
        return const _VttIndexState(indexRealPath: null, cues: <VttImageCue>[]);
      }
      final String? indexParent = _tryCanonicalPath(_dirName(indexReal));
      if (indexParent == null || !_samePath(indexParent, videoDir)) {
        return const _VttIndexState(indexRealPath: null, cues: <VttImageCue>[]);
      }
      final File indexFile = File(indexReal);
      final int length = indexFile.lengthSync();
      if (length <= 0 || length > TimelineBudget.maxIndexBytes) {
        return _VttIndexState(
          indexRealPath: indexReal,
          cues: const <VttImageCue>[],
        );
      }
      final Uint8List raw = indexFile.readAsBytesSync();
      if (raw.isEmpty || raw.length > TimelineBudget.maxIndexBytes) {
        return _VttIndexState(
          indexRealPath: indexReal,
          cues: const <VttImageCue>[],
        );
      }
      final String text = utf8.decode(raw);
      final VttIndex? parsed = parseVttIndex(
        text,
        maxCues: TimelineBudget.maxIndexCues,
      );
      return _VttIndexState(
        indexRealPath: indexReal,
        cues: parsed?.cues ?? const <VttImageCue>[],
      );
    } catch (_) {
      return const _VttIndexState(indexRealPath: null, cues: <VttImageCue>[]);
    }
  }

  @override
  List<Object> tileIdentitiesFor(Duration target) {
    try {
      if (_disposed || target < Duration.zero) return const <Object>[];
      final _VttIndexState? state = _indexState();
      if (state == null || state.cues.isEmpty) return const <Object>[];
      final List<Object> identities = <Object>[];
      for (final VttImageCue cue in state.cues) {
        if (cue.covers(target)) identities.add(cue.identity);
      }
      return identities;
    } catch (_) {
      return const <Object>[];
    }
  }

  @override
  Future<Uint8List?> call(Duration target, TimelineCancel cancel) async {
    final TimelineLoadResult? result = await loadIdentified(target, cancel);
    return result?.bytes;
  }

  @override
  Future<TimelineLoadResult?> loadIdentified(
    Duration target,
    TimelineCancel cancel,
  ) async {
    if (_disposed || cancel.cancelled || target < Duration.zero) return null;
    if (maxWidth <= 0 ||
        maxHeight <= 0 ||
        maxWidth > TimelineBudget.maxCropOutputDimension ||
        maxHeight > TimelineBudget.maxCropOutputDimension) {
      return null;
    }
    final _VttIndexState? state = _indexState();
    if (state == null || state.cues.isEmpty) return null;
    VttImageCue? cue;
    for (final VttImageCue candidate in state.cues) {
      if (candidate.covers(target)) {
        cue = candidate;
        break;
      }
    }
    if (cue == null) return null;
    final String? realPath = _safeImagePath(
      indexRealPath: state.indexRealPath,
      cue: cue,
    );
    if (realPath == null || _disposed || cancel.cancelled) return null;

    final _LoadedVttImage? loaded = _readBoundedImage(realPath);
    if (loaded == null || _disposed || cancel.cancelled) return null;
    final Uint8List encoded = loaded.bytes;

    // Validate metadata before decoding so oversized images never allocate
    // pixel buffers, then crop/scale with the shared release-safe pipeline.
    final ({int width, int height})? size = await probeTimelineImageSize(
      encoded,
    );
    if (size == null || _disposed || cancel.cancelled) return null;

    int? cropX;
    int? cropY;
    int? cropW;
    int? cropH;
    if (cue.hasCrop) {
      cropX = cue.x;
      cropY = cue.y;
      cropW = cue.width;
      cropH = cue.height;
      if (cropX == null ||
          cropY == null ||
          cropW == null ||
          cropH == null ||
          cropX < 0 ||
          cropY < 0 ||
          cropW <= 0 ||
          cropH <= 0 ||
          cropX + cropW > size.width ||
          cropY + cropH > size.height) {
        return null;
      }
    }
    final Uint8List? png = await decodeAndEncodeTimelineImage(
      encoded,
      cropX: cropX,
      cropY: cropY,
      cropWidth: cropW,
      cropHeight: cropH,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
    if (_disposed || cancel.cancelled) return null;
    if (png == null || png.isEmpty) return null;
    return TimelineLoadResult(bytes: png, identity: cue.identity);
  }

  String? _safeImagePath({
    required String? indexRealPath,
    required VttImageCue cue,
  }) {
    try {
      final String relative = cue.imagePath;
      if (!isVttImageFileName(relative)) return null;
      if (relative.contains('/') || relative.contains('\\')) return null;
      final String? indexDir = indexRealPath == null
          ? _tryCanonicalPath(_dirName(localVideoPath))
          : _tryCanonicalPath(_dirName(indexRealPath));
      final String? videoReal = _tryCanonicalPath(localVideoPath);
      final String? videoDir = videoReal != null
          ? _tryCanonicalPath(_dirName(videoReal))
          : _tryCanonicalPath(_dirName(localVideoPath));
      if (indexDir == null || videoDir == null) return null;
      if (!_samePath(indexDir, videoDir)) return null;
      // Reject anything whose lexically normalised path escapes the directory.
      final String candidate = _joinPath(videoDir, relative);
      if (!_isDirectChild(_normalizePath(candidate), videoDir)) return null;
      // Reject symlink/junction escapes: the resolved file's real parent
      // directory must be the video's real directory itself.
      final String? resolved = resolveContainedVttImage(
        directoryRealPath: videoDir,
        relativePath: relative,
        resolveRealPath: _tryCanonicalPath,
        parentRealPath: (String real) => _tryCanonicalPath(_dirName(real)),
        samePath: _samePath,
        joinPath: _joinPath,
      );
      if (resolved == null) return null;
      if (!_isDirectChild(_normalizePath(resolved), videoDir)) return null;
      // Must resolve to a regular file inside the directory.
      final FileStat stat = FileStat.statSync(resolved);
      if (stat.type != FileSystemEntityType.file) return null;
      return resolved;
    } catch (_) {
      return null;
    }
  }

  _LoadedVttImage? _readBoundedImage(String realPath) {
    try {
      final File file = File(realPath);
      final int length = file.lengthSync();
      if (length <= 0 || length > TimelineBudget.maxImageBytes) return null;
      final Uint8List bytes = file.readAsBytesSync();
      if (bytes.isEmpty || bytes.length > TimelineBudget.maxImageBytes) {
        return null;
      }
      return _LoadedVttImage(bytes);
    } catch (_) {
      return null;
    }
  }

  static String _joinPath(String directory, String child) {
    if (directory.isEmpty) return child;
    final String last = directory.substring(directory.length - 1);
    if (last == '/' || last == '\\') return '$directory$child';
    return '$directory/$child';
  }

  static String _dirName(String path) {
    int separator = path.lastIndexOf('/');
    final int backslash = path.lastIndexOf('\\');
    if (backslash > separator) separator = backslash;
    if (separator < 0) return '.';
    if (separator == 0) return path.substring(0, 1);
    return path.substring(0, separator);
  }

  static String _normalizePath(String path) {
    final String unified = path.replaceAll('\\', '/');
    final List<String> parts = unified.split('/');
    final List<String> output = <String>[];
    for (final String part in parts) {
      if (part.isEmpty) {
        if (output.isEmpty) output.add('');
        continue;
      }
      if (part == '.') continue;
      if (part == '..') {
        if (output.length > 1) output.removeLast();
        continue;
      }
      output.add(part);
    }
    return output.join('/');
  }

  static String _dirPrefix(String directory) {
    final String dir = _normalizePath(directory);
    return dir.endsWith('/') ? dir : '$dir/';
  }

  static bool _isDirectChild(String normalizedPath, String directory) {
    final String prefix = _dirPrefix(directory);
    final String normalized = _normalizePath(normalizedPath);
    final bool inside = _caseInsensitive
        ? normalized.toLowerCase().startsWith(prefix.toLowerCase())
        : normalized.startsWith(prefix);
    if (!inside) return false;
    final String remainder = normalized.substring(prefix.length);
    return remainder.isNotEmpty && !remainder.contains('/');
  }

  static bool _samePath(String a, String b) {
    final String left = _normalizePath(a);
    final String right = _normalizePath(b);
    if (_caseInsensitive) return left.toLowerCase() == right.toLowerCase();
    return left == right;
  }

  static bool get _caseInsensitive => Platform.isWindows || Platform.isMacOS;

  static String? _tryCanonicalPath(String path) {
    if (path.isEmpty) return null;
    try {
      final FileSystemEntityType type = FileSystemEntity.typeSync(path);
      if (type == FileSystemEntityType.notFound) return null;
      final String resolved = type == FileSystemEntityType.directory
          ? Directory(path).resolveSymbolicLinksSync()
          : File(path).resolveSymbolicLinksSync();
      return resolved.isEmpty ? null : resolved;
    } catch (_) {
      return null;
    }
  }
}

class _VttIndexState {
  const _VttIndexState({required this.indexRealPath, required this.cues});

  final String? indexRealPath;
  final List<VttImageCue> cues;
}

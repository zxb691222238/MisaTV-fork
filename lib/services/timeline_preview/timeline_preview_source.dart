/// Built-in provider chain (interface v1):
/// 1. trickplay  2. chapter  3. local movie.vtt next to localVideoPath
/// 4. caller cached  5. onDemand (only when explicitly injected).
///
/// Every dependency in this file is either Dart, Flutter or this module.
library;

import 'dart:async';
import 'dart:typed_data';

import 'local_vtt_stub.dart'
    if (dart.library.io) 'local_vtt_io.dart'
    as local_vtt;
import 'timeline_preview_contract.dart';
import 'timeline_preview_internals.dart';

/// Creates the composite timeline source. Returns a [TimelineIdentifiedSource]
/// so the layer can coalesce by real image unit; callers only rely on
/// [TimelineSource]. The caller owns the returned source and must call
/// [TimelineSource.dispose] when switching items or closing the preview.
///
/// [chapter] receives a unit-aware loader (see `createChapterLoader`) or a
/// plain loader; plain loaders are keyed by exact target.
///
/// The provider parameters are typed `Object?` on purpose. A [TimelineLoader]
/// is a function type, so declaring these parameters as `TimelineLoader?`
/// would make Dart implicitly tear a supplied [TimelineUnitLoader] object down
/// to its `call` closure at the call boundary, erasing its unit-awareness
/// before [createTimelineSource] could detect it. Accepting `Object?` keeps
/// both a plain function and a unit loader intact; anything that is neither is
/// ignored. Every call site that passed a `TimelineLoader` still compiles.
TimelineSource createTimelineSource({
  Object? trickplay,
  Object? chapter,
  String? localVideoPath,
  Object? cached,
  Object? onDemand,
}) {
  final List<_ProviderEntry> providers = <_ProviderEntry>[];
  void addPlainOrUnit(Object? loader, String label) {
    if (loader == null) return;
    if (loader is TimelineUnitLoader) {
      providers.add(_ProviderEntry(label: label, unit: loader));
    } else if (loader is TimelineLoader) {
      providers.add(_ProviderEntry(label: label, plain: loader));
    }
  }

  addPlainOrUnit(trickplay, 'trickplay');
  addPlainOrUnit(chapter, 'chapter');
  final TimelineUnitLoader? vtt = local_vtt.createLocalVttLoader(
    localVideoPath: localVideoPath,
    maxWidth: TimelineBudget.maxDecodeWidth,
    maxHeight: TimelineBudget.maxDecodeHeight,
  );
  if (vtt != null) {
    providers.add(_ProviderEntry(label: 'vtt', unit: vtt, owned: true));
  }
  addPlainOrUnit(cached, 'cached');
  addPlainOrUnit(onDemand, 'onDemand');
  return _CompositeTimelineSource(providers);
}

class _ProviderEntry {
  _ProviderEntry({
    required this.label,
    this.unit,
    this.plain,
    this.owned = false,
  });

  final String label;
  final TimelineUnitLoader? unit;
  final TimelineLoader? plain;

  /// True for loaders created and owned by the composite source (local VTT).
  final bool owned;

  bool get isUnit => unit != null;
}

class _CompositeTimelineSource implements TimelineIdentifiedSource {
  _CompositeTimelineSource(this._providers);

  final List<_ProviderEntry> _providers;
  bool _disposed = false;

  /// Child tokens of provider calls currently in flight. [dispose] cancels
  /// them so cooperative providers stop and pending loads settle null.
  final Set<TimelineCancel> _activeChildren = <TimelineCancel>{};

  static String _exactIdentity(Duration target) =>
      'exact:${target.inMicroseconds}';

  List<Object> _unitCandidates(_ProviderEntry entry, Duration target) {
    final TimelineUnitLoader? unit = entry.unit;
    if (unit == null) return const <Object>[];
    try {
      final List<Object> raw = unit.tileIdentitiesFor(target);
      return raw;
    } catch (_) {
      return const <Object>[];
    }
  }

  @override
  List<Object> tileIdentitiesFor(Duration target) {
    try {
      if (_disposed) return const <Object>[];
      final List<Object> identities = <Object>[];
      final Set<Object> seen = <Object>{};
      bool hasPlain = false;
      for (final _ProviderEntry entry in _providers) {
        if (entry.isUnit) {
          for (final Object identity in _unitCandidates(entry, target)) {
            if (seen.add(identity)) identities.add(identity);
          }
        } else {
          hasPlain = true;
        }
      }
      // Plain loaders have unknown precision: one exact-target candidate,
      // placed after every unit-aware candidate and deduplicated to one entry.
      if (hasPlain) {
        final String exact = _exactIdentity(target);
        if (seen.add(exact)) identities.add(exact);
      }
      return identities;
    } catch (_) {
      return const <Object>[];
    }
  }

  @override
  Future<Uint8List?> load(Duration target, TimelineCancel cancel) async {
    final TimelineLoadResult? result = await loadIdentified(target, cancel);
    return result?.bytes;
  }

  @override
  Future<TimelineLoadResult?> loadIdentified(
    Duration target,
    TimelineCancel cancel,
  ) async {
    if (_disposed || cancel.cancelled) return null;
    // Snapshot so a dispose during an await never races the iteration.
    final List<_ProviderEntry> providers = List<_ProviderEntry>.of(
      _providers,
      growable: false,
    );
    for (final _ProviderEntry entry in providers) {
      if (_disposed || cancel.cancelled) return null;
      final TimelineLoadResult? result = entry.isUnit
          ? await _loadFromUnit(entry.unit!, target, cancel)
          : await _loadFromPlain(entry.plain!, target, cancel);
      if (_disposed || cancel.cancelled) return null;
      if (result != null && result.bytes.isNotEmpty) return result;
    }
    return null;
  }

  Future<TimelineLoadResult?> _loadFromUnit(
    TimelineUnitLoader unit,
    Duration target,
    TimelineCancel cancel,
  ) {
    return runBoundedProvider<TimelineLoadResult>(
      cancel: cancel,
      activeChildren: _activeChildren,
      timeout: TimelineBudget.providerTimeout,
      body: (TimelineCancel child) => unit.loadIdentified(target, child),
    ).then((TimelineLoadResult? result) {
      if (result == null || result.bytes.isEmpty) return null;
      return result;
    });
  }

  Future<TimelineLoadResult?> _loadFromPlain(
    TimelineLoader loader,
    Duration target,
    TimelineCancel cancel,
  ) {
    return runBoundedProvider<Uint8List>(
      cancel: cancel,
      activeChildren: _activeChildren,
      timeout: TimelineBudget.providerTimeout,
      body: (TimelineCancel child) => loader(target, child),
    ).then((Uint8List? bytes) {
      if (bytes == null || bytes.isEmpty) return null;
      return TimelineLoadResult(bytes: bytes, identity: _exactIdentity(target));
    });
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final List<TimelineCancel> pending = List<TimelineCancel>.of(
      _activeChildren,
    );
    _activeChildren.clear();
    for (final TimelineCancel child in pending) {
      if (child is TimelineCancelToken) {
        try {
          child.cancel();
        } catch (_) {
          // Disposal is best effort and must remain idempotent.
        }
      }
    }
    for (final _ProviderEntry entry in _providers) {
      if (entry.owned) {
        final Object? unit = entry.unit;
        if (unit is TimelinePreviewReleasable) {
          try {
            unit.dispose();
          } catch (_) {
            // Disposal is best effort and must remain idempotent.
          }
        }
      }
    }
  }
}

/// The timeline preview overlay (interface v1).
///
/// Purely visual: it never takes focus, never accepts pointers, never adds a
/// Slider or controller, and never seeks. The host positions it with
/// `Positioned.fill` inside the existing progress Stack.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../../services/timeline_preview/timeline_preview_contract.dart';
import 'timeline_preview_decode.dart';
import 'timeline_preview_painter.dart';

/// Displays the target time, caller marks and the preview image for [target].
class TimelinePreviewLayer extends StatefulWidget {
  const TimelinePreviewLayer({
    super.key,
    required this.sessionKey,
    required this.duration,
    required this.target,
    required this.trackInset,
    required this.spaceAbove,
    required this.marks,
    required this.source,
    this.lowMemory = false,
    this.onStats,
  });

  /// Opaque identity of the current playback item; changing it invalidates
  /// every in-flight load.
  final Object sessionKey;

  /// Total media duration; non-positive disables fetching and marks.
  final Duration duration;

  /// Current preview target (already derived by the host). `null` draws marks
  /// only and fetches nothing.
  final Duration? target;

  /// Horizontal inset of the visible track (currently 12 logical pixels).
  final double trackInset;

  /// Safe vertical space above the track centre for the callout.
  final double spaceAbove;

  /// Caller-supplied marks, in any order. Invalid ones are ignored.
  final List<TimelineMark> marks;

  /// Image source; `null` still shows the target time and marks.
  final TimelineSource? source;

  /// Low-memory mode shrinks the preview and the cache budget.
  final bool lowMemory;

  /// Optional diagnostics sink; called after each observed change.
  final TimelineStatsListener? onStats;

  @override
  State<TimelinePreviewLayer> createState() => _TimelinePreviewLayerState();
}

class _CacheEntry {
  _CacheEntry(this.bytes);

  final Uint8List bytes;
  ui.Image? image;
}

class _InFlight {
  _InFlight({
    required this.identity,
    required this.candidates,
    required this.target,
    required this.token,
    required this.epoch,
  });

  /// Identity that was requested (the cache slot the result is expected in).
  final Object identity;

  /// Candidate identities that were valid when the request started.
  final List<Object> candidates;
  final Duration target;
  final TimelineCancelToken token;
  final int epoch;
  Timer? timeout;
}

class _TimelinePreviewLayerState extends State<TimelinePreviewLayer> {
  static const Key _timeKey = Key('timeline-preview-time');
  static const Key _imageKey = Key('timeline-preview-image');
  static const double _minImageWidth = 48;
  static const double _minImageHeight = 27;
  static const double _badgeGap = 4;
  static const double _trackGap = 2;

  /// Encoded-byte LRU. The first key is the least recently used entry.
  final LinkedHashMap<Object, _CacheEntry> _entries =
      LinkedHashMap<Object, _CacheEntry>();

  /// Identities requested and currently unsettled, keyed by requested identity.
  final Map<Object, _InFlight> _inflight = <Object, _InFlight>{};

  /// Pending request identities for the latest target; the newest wanted one is
  /// at the end so [List.removeLast] pops by latest-target priority.
  final List<Object> _queue = <Object>[];

  /// Identities that failed in the current session. Never retried (chosen over
  /// "retry once" so bad bytes cannot cause a repeated decode/load loop).
  final Set<Object> _failed = <Object>{};

  Timer? _debounceTimer;
  int _epoch = 0;
  int _inputGen = 0;
  List<Object> _candidates = <Object>[];
  Duration? _effectiveTarget;
  Object? _displayedIdentity;

  /// A single oversize item (larger than the whole byte budget) is decoded and
  /// shown without entering the bounded cache.
  Object? _transientIdentity;
  ui.Image? _transientImage;

  int _cacheBytes = 0;
  int _sessionChanges = 0;
  int _requestsScheduled = 0;
  int _loadsStarted = 0;
  int _maxInFlight = 0;
  int _cancellations = 0;
  int _staleResultsDiscarded = 0;
  int _cacheHits = 0;
  int _cacheMisses = 0;
  int _cacheEvictions = 0;
  int _loadErrors = 0;
  bool _statsScheduled = false;

  int get _entryLimit => widget.lowMemory
      ? TimelineBudget.lowMemoryMaxCacheEntries
      : TimelineBudget.maxCacheEntries;

  int get _byteLimit => widget.lowMemory
      ? TimelineBudget.lowMemoryMaxCacheBytes
      : TimelineBudget.maxCacheBytes;

  int get _decodeMaxWidth => widget.lowMemory
      ? TimelineBudget.lowMemoryMaxDecodeWidth
      : TimelineBudget.maxDecodeWidth;

  int get _decodeMaxHeight => widget.lowMemory
      ? TimelineBudget.lowMemoryMaxDecodeHeight
      : TimelineBudget.maxDecodeHeight;

  @override
  void initState() {
    super.initState();
    _handleInputsChanged();
    _scheduleStats();
  }

  @override
  void didUpdateWidget(TimelinePreviewLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    bool reset = false;
    if (oldWidget.sessionKey != widget.sessionKey) {
      _sessionChanges++;
      reset = true;
    }
    if (!identical(oldWidget.source, widget.source)) {
      reset = true;
    }
    if (reset) _resetScope();
    final bool budgetChanged = oldWidget.lowMemory != widget.lowMemory;
    if (budgetChanged) {
      _enforceBudget();
    }
    final bool inputsChanged =
        reset ||
        oldWidget.target != widget.target ||
        oldWidget.duration != widget.duration ||
        budgetChanged;
    if (inputsChanged) {
      _handleInputsChanged();
    }
    _scheduleStats();
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    for (final _InFlight entry in _inflight.values.toList()) {
      _cancelInflight(entry);
    }
    _inflight.clear();
    _queue.clear();
    _clearCache();
    super.dispose();
  }

  // --- Derived inputs -----------------------------------------------------

  Duration? _computeEffectiveTarget() {
    final Duration? raw = widget.target;
    if (raw == null) return null;
    int us = raw.inMicroseconds;
    if (us < 0) us = 0;
    if (widget.duration > Duration.zero) {
      final int maxUs = widget.duration.inMicroseconds;
      if (us > maxUs) us = maxUs;
    }
    return Duration(microseconds: us);
  }

  void _updateCandidates() {
    final List<Object> next = <Object>[];
    final Duration? target = _effectiveTarget;
    final TimelineSource? source = widget.source;
    if (target != null && widget.duration > Duration.zero && source != null) {
      if (source is TimelineIdentifiedSource) {
        try {
          for (final Object identity in source.tileIdentitiesFor(target)) {
            if (!next.contains(identity)) next.add(identity);
          }
        } catch (_) {
          _loadErrors++;
        }
      } else {
        next.add('exact:${target.inMicroseconds}');
      }
    }
    _candidates = next;
  }

  void _handleInputsChanged() {
    _inputGen++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _effectiveTarget = _computeEffectiveTarget();
    _updateCandidates();
    if (_transientIdentity != null &&
        !_candidates.contains(_transientIdentity)) {
      _transientImage?.dispose();
      _transientImage = null;
      _transientIdentity = null;
    }
    // Requests that no longer belong to any current candidate are cancelled
    // right away; requests for identities shared with the new target are kept
    // (same-identity coalescing).
    final List<_InFlight> obsolete = _inflight.values
        .where((_InFlight e) => !_candidates.contains(e.identity))
        .toList();
    for (final _InFlight entry in obsolete) {
      _cancelInflight(entry);
    }
    // Queued work always belongs to an outdated target; the latest target
    // decides again after its own debounce.
    _queue.clear();

    final bool canFetch =
        _effectiveTarget != null &&
        widget.duration > Duration.zero &&
        widget.source != null &&
        _candidates.isNotEmpty;
    if (!canFetch) {
      _resolveDisplay();
      return;
    }
    if (_anyCandidateCached()) {
      // A cached candidate already covers this target: show it immediately and
      // do not spend a request on lower-value candidates.
      _cacheHits++;
      _resolveDisplay();
      return;
    }
    _cacheMisses++;
    _resolveDisplay();
    final int gen = _inputGen;
    _debounceTimer = Timer(TimelineBudget.debounce, () {
      _debounceTimer = null;
      if (!mounted || gen != _inputGen) return;
      _onDebounceFired();
    });
  }

  void _onDebounceFired() {
    if (!mounted) return;
    if (_effectiveTarget == null ||
        widget.source == null ||
        widget.duration <= Duration.zero ||
        _candidates.isEmpty) {
      return;
    }
    _requestsScheduled++;
    _pumpRequests();
    _scheduleStats();
  }

  bool _anyCandidateCached() {
    for (final Object id in _candidates) {
      if (_entries.containsKey(id) || id == _transientIdentity) return true;
    }
    return false;
  }

  bool _isWanted(Object identity) {
    if (!_candidates.contains(identity)) return false;
    if (_entries.containsKey(identity) || identity == _transientIdentity) {
      return false;
    }
    if (_failed.contains(identity)) return false;
    return true;
  }

  /// Starts the highest-priority still-wanted candidate of the latest target.
  ///
  /// [TimelineIdentifiedSource.loadIdentified] resolves a target through the
  /// source's own provider chain, so one request per target is enough; the
  /// remaining identities are cache candidates for the returned unit, not
  /// separate fetches. When both slots are busy the newest request waits in
  /// _queue (popped first); stale queue entries are dropped on target change.
  void _pumpRequests() {
    if (_effectiveTarget == null || widget.source == null) return;
    if (widget.duration <= Duration.zero) return;
    if (_anyCandidateCached()) return;
    Object? desired;
    for (final Object id in _candidates) {
      if (_isWanted(id)) {
        desired = id;
        break;
      }
    }
    if (desired == null) return;
    if (_inflight.containsKey(desired)) return;
    if (_inflight.length >= TimelineBudget.maxConcurrentLoads) {
      _queue.remove(desired);
      _queue.insert(0, desired);
      return;
    }
    _queue.remove(desired);
    _startLoad(desired);
  }

  void _startLoad(Object identity) {
    final Duration? target = _effectiveTarget;
    final TimelineSource? source = widget.source;
    if (target == null || source == null) return;
    if (!_isWanted(identity)) return;
    if (_inflight.containsKey(identity)) return;
    final TimelineCancelToken token = TimelineCancelToken();
    final _InFlight entry = _InFlight(
      identity: identity,
      candidates: List<Object>.unmodifiable(_candidates),
      target: target,
      token: token,
      epoch: _epoch,
    );
    _inflight[identity] = entry;
    _loadsStarted++;
    if (_inflight.length > _maxInFlight) _maxInFlight = _inflight.length;
    entry.timeout = Timer(TimelineBudget.loadTimeout, () => _onTimeout(entry));
    unawaited(_runLoad(entry, source, target));
  }

  Future<void> _runLoad(
    _InFlight entry,
    TimelineSource source,
    Duration target,
  ) async {
    try {
      if (source is TimelineIdentifiedSource) {
        final TimelineLoadResult? result = await source.loadIdentified(
          target,
          entry.token,
        );
        _onLoadSettled(entry, result?.identity, result?.bytes, failed: false);
      } else {
        final Uint8List? bytes = await source.load(target, entry.token);
        _onLoadSettled(entry, entry.identity, bytes, failed: false);
      }
    } catch (_) {
      _onLoadSettled(entry, null, null, failed: true);
    }
  }

  void _onTimeout(_InFlight entry) {
    if (!identical(_inflight[entry.identity], entry)) return;
    _inflight.remove(entry.identity);
    entry.timeout = null;
    if (!entry.token.cancelled) {
      _cancellations++;
      entry.token.cancel();
    }
    _failed.add(entry.identity);
    _loadErrors++;
    if (mounted) {
      _drainQueue();
      _scheduleStats();
    }
  }

  void _cancelInflight(_InFlight entry) {
    if (identical(_inflight[entry.identity], entry)) {
      _inflight.remove(entry.identity);
    }
    entry.timeout?.cancel();
    entry.timeout = null;
    if (!entry.token.cancelled) {
      _cancellations++;
      entry.token.cancel();
    }
  }

  void _drainQueue() {
    if (_effectiveTarget == null || widget.source == null) return;
    if (widget.duration <= Duration.zero) return;
    if (_anyCandidateCached()) {
      _queue.clear();
      return;
    }
    while (_inflight.length < TimelineBudget.maxConcurrentLoads &&
        _queue.isNotEmpty) {
      final Object id = _queue.removeAt(0);
      if (!_isWanted(id) || _inflight.containsKey(id)) continue;
      _startLoad(id);
    }
  }

  void _onLoadSettled(
    _InFlight entry,
    Object? identity,
    Uint8List? bytes, {
    required bool failed,
  }) {
    entry.timeout?.cancel();
    entry.timeout = null;
    if (identical(_inflight[entry.identity], entry)) {
      _inflight.remove(entry.identity);
    }
    if (!mounted) {
      _staleResultsDiscarded++;
      return;
    }
    if (entry.token.cancelled || entry.epoch != _epoch) {
      _staleResultsDiscarded++;
      _scheduleStats();
      return;
    }
    if (failed) {
      _failed.add(entry.identity);
      _loadErrors++;
      _drainQueue();
      _scheduleStats();
      return;
    }
    if (bytes == null) {
      // Missing preview: a failure for retry purposes, but not an error.
      _failed.add(entry.identity);
      _drainQueue();
      _scheduleStats();
      return;
    }
    if (bytes.isEmpty) {
      _failed.add(entry.identity);
      _loadErrors++;
      _drainQueue();
      _scheduleStats();
      return;
    }
    if (identity == null ||
        !entry.candidates.contains(identity) ||
        !_candidates.contains(identity)) {
      _staleResultsDiscarded++;
      _drainQueue();
      _scheduleStats();
      return;
    }
    if (_failed.contains(identity) || _entries.containsKey(identity)) {
      // Already failed earlier in this session, or already cached: keep the
      // existing state (no retry loop, no image churn).
      _drainQueue();
      _scheduleStats();
      return;
    }
    if (bytes.length > _byteLimit) {
      _adoptTransient(identity, bytes);
      _drainQueue();
      return;
    }
    final _CacheEntry cacheEntry = _CacheEntry(bytes);
    _entries[identity] = cacheEntry;
    _cacheBytes += bytes.length;
    _enforceBudget();
    _resolveDisplay();
    setState(() {});
    unawaited(_decodeEntry(identity, cacheEntry, bytes, _epoch));
    _drainQueue();
    _scheduleStats();
  }

  void _adoptTransient(Object identity, Uint8List bytes) {
    _transientImage?.dispose();
    _transientImage = null;
    _transientIdentity = identity;
    final int epoch = _epoch;
    unawaited(_decodeTransient(identity, bytes, epoch));
  }

  Future<void> _decodeEntry(
    Object identity,
    _CacheEntry entry,
    Uint8List bytes,
    int epoch,
  ) async {
    final ui.Image? image = await decodeTimelinePreview(
      bytes,
      maxWidth: _decodeMaxWidth,
      maxHeight: _decodeMaxHeight,
    );
    if (!mounted || epoch != _epoch) {
      image?.dispose();
      return;
    }
    if (image == null) {
      // Bad bytes: drop the entry, remember the identity as failed for this
      // session (no retry), and keep showing time. Not a cache eviction.
      if (identical(_entries[identity], entry)) {
        _entries.remove(identity);
        _cacheBytes -= entry.bytes.length;
        entry.image?.dispose();
        entry.image = null;
      }
      _failed.add(identity);
      _loadErrors++;
      _resolveDisplay();
      setState(() {});
      _scheduleStats();
      return;
    }
    if (!identical(_entries[identity], entry)) {
      // Evicted or cleared while decoding.
      image.dispose();
      return;
    }
    entry.image?.dispose();
    entry.image = image;
    _resolveDisplay();
    setState(() {});
    _scheduleStats();
  }

  Future<void> _decodeTransient(
    Object identity,
    Uint8List bytes,
    int epoch,
  ) async {
    final ui.Image? image = await decodeTimelinePreview(
      bytes,
      maxWidth: _decodeMaxWidth,
      maxHeight: _decodeMaxHeight,
    );
    if (!mounted ||
        epoch != _epoch ||
        identity != _transientIdentity ||
        !_candidates.contains(identity)) {
      image?.dispose();
      return;
    }
    if (image == null) {
      if (identity == _transientIdentity) _transientIdentity = null;
      _failed.add(identity);
      _loadErrors++;
      _scheduleStats();
      return;
    }
    _transientImage?.dispose();
    _transientImage = image;
    _resolveDisplay();
    setState(() {});
    _scheduleStats();
  }

  ui.Image? _imageFor(Object identity) {
    final _CacheEntry? entry = _entries[identity];
    if (entry?.image != null) return entry!.image;
    if (identity == _transientIdentity) return _transientImage;
    return null;
  }

  /// Recomputes [_displayedIdentity] from the current candidates.
  ///
  /// Keeps the current image while its identity is still a candidate; replaces
  /// it only with a higher-priority candidate that already has a decoded image.
  bool _resolveDisplay() {
    final Object? current = _displayedIdentity;
    bool changed = false;
    if (current != null &&
        (!_candidates.contains(current) || _imageFor(current) == null)) {
      _displayedIdentity = null;
      changed = true;
    }
    Object? best;
    for (final Object id in _candidates) {
      if (_imageFor(id) != null) {
        best = id;
        break;
      }
    }
    if (best != null) {
      final int currentIndex = _displayedIdentity == null
          ? -1
          : _candidates.indexOf(_displayedIdentity!);
      final int bestIndex = _candidates.indexOf(best);
      if (currentIndex < 0 || bestIndex < currentIndex) {
        _displayedIdentity = best;
        changed = true;
      }
    }
    final Object? displayed = _displayedIdentity;
    if (displayed != null && _entries.containsKey(displayed)) {
      final _CacheEntry? entry = _entries.remove(displayed);
      if (entry != null) _entries[displayed] = entry; // touch for LRU
    }
    return changed;
  }

  void _enforceBudget() {
    while (_entries.length > _entryLimit || _cacheBytes > _byteLimit) {
      if (_entries.isEmpty) break;
      Object? victim;
      for (final Object key in _entries.keys) {
        if (key != _displayedIdentity) {
          victim = key;
          break;
        }
      }
      victim ??= _entries.keys.first;
      final _CacheEntry? removed = _entries.remove(victim);
      if (removed == null) continue;
      _cacheBytes -= removed.bytes.length;
      _cacheEvictions++;
      if (_displayedIdentity == victim) _displayedIdentity = null;
      removed.image?.dispose();
      removed.image = null;
    }
    if (_displayedIdentity != null && _imageFor(_displayedIdentity!) == null) {
      _displayedIdentity = null;
    }
  }

  void _clearCache() {
    for (final _CacheEntry entry in _entries.values) {
      entry.image?.dispose();
      entry.image = null;
    }
    _entries.clear();
    _cacheBytes = 0;
    _transientImage?.dispose();
    _transientImage = null;
    _transientIdentity = null;
    _displayedIdentity = null;
  }

  void _resetScope() {
    _epoch++;
    _inputGen++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    for (final _InFlight entry in _inflight.values.toList()) {
      _cancelInflight(entry);
    }
    _inflight.clear();
    _queue.clear();
    _failed.clear();
    _clearCache();
  }

  TimelinePreviewStats _snapshot() {
    return TimelinePreviewStats(
      sessionChanges: _sessionChanges,
      requestsScheduled: _requestsScheduled,
      loadsStarted: _loadsStarted,
      maxInFlight: _maxInFlight,
      cancellations: _cancellations,
      staleResultsDiscarded: _staleResultsDiscarded,
      cacheHits: _cacheHits,
      cacheMisses: _cacheMisses,
      cacheEvictions: _cacheEvictions,
      cacheEntries: _entries.length,
      cacheBytes: _cacheBytes,
      loadErrors: _loadErrors,
      displayedTargetMs: _effectiveTarget?.inMilliseconds,
      displayedIdentity: _displayedIdentity,
    );
  }

  void _scheduleStats() {
    if (!mounted || widget.onStats == null) return;
    if (_statsScheduled) return;
    _statsScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _statsScheduled = false;
      if (!mounted) return;
      widget.onStats?.call(_snapshot());
    });
    final SchedulerPhase phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle) {
      WidgetsBinding.instance.scheduleFrame();
    }
  }

  // --- Rendering ----------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 0;
        final double height = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : 0;
        final List<Widget> children = _buildChildren(context, width, height);
        return IgnorePointer(
          child: ExcludeSemantics(
            child: Stack(clipBehavior: Clip.hardEdge, children: children),
          ),
        );
      },
    );
  }

  List<Widget> _buildChildren(
    BuildContext context,
    double width,
    double height,
  ) {
    Rect? imageRect;
    Rect? badgeRect;
    Widget? badge;
    Widget? image;
    final bool hasArea = width > 0 && height > 0;
    if (hasArea) {
      final double centerY = height / 2;
      final Duration? effectiveTarget = _effectiveTarget;
      final double safe = widget.spaceAbove.isFinite && widget.spaceAbove > 0
          ? widget.spaceAbove
          : 0;
      final double regionTop = math.max(0.0, centerY - safe);

      final bool trackValid =
          widget.trackInset.isFinite &&
          widget.trackInset >= 0 &&
          widget.trackInset <= width / 2 &&
          widget.duration > Duration.zero;
      double targetX = width / 2;
      if (trackValid && effectiveTarget != null) {
        final double ratio =
            (effectiveTarget.inMicroseconds / widget.duration.inMicroseconds)
                .clamp(0.0, 1.0);
        final double trackStart = widget.trackInset;
        final double trackEnd = width - widget.trackInset;
        targetX = (trackStart + (trackEnd - trackStart) * ratio).clamp(
          0.0,
          width,
        );
      }

      if (effectiveTarget != null) {
        final String label = formatTimelineTime(
          effectiveTarget,
          duration: widget.duration,
        );
        final TextScaler scaler =
            MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
        final TextDirection direction =
            Directionality.maybeOf(context) ?? TextDirection.ltr;
        final double padH = width >= 80 ? 6.0 : math.max(1.0, width / 10);
        final double padV = math.min(3.0, height / 8);
        final double maxTextWidth = math.max(0.0, width - padH * 2);

        TextStyle styleFor(double fontSize) => TextStyle(
          color: const Color(0xFFFFFFFF),
          fontSize: fontSize,
          fontWeight: FontWeight.w600,
          height: 1.2,
          decoration: TextDecoration.none,
        );
        double fontSize = 12;
        Size measure(double size) {
          final TextPainter painter = TextPainter(
            text: TextSpan(text: label, style: styleFor(size)),
            textDirection: direction,
            textScaler: scaler,
            maxLines: 1,
          )..layout();
          final Size measured = painter.size;
          painter.dispose();
          return measured;
        }

        Size textSize = measure(fontSize);
        while (textSize.width > maxTextWidth && fontSize > 6) {
          fontSize = math.max(6, fontSize - 0.5);
          textSize = measure(fontSize);
        }
        final double badgeWidth = math.min(textSize.width + padH * 2, width);
        final double badgeHeight = math.min(textSize.height + padV * 2, height);
        double badgeTop = centerY - badgeHeight - _trackGap;
        if (badgeTop < 0) badgeTop = 0;
        if (badgeTop + badgeHeight > height) {
          badgeTop = math.max(0.0, height - badgeHeight);
        }
        final double badgeLeft = (targetX - badgeWidth / 2).clamp(
          0.0,
          math.max(0.0, width - badgeWidth),
        );
        badgeRect = Rect.fromLTWH(badgeLeft, badgeTop, badgeWidth, badgeHeight);
        badge = Positioned.fromRect(
          rect: badgeRect,
          child: DecoratedBox(
            key: const Key('timeline-preview-badge'),
            decoration: BoxDecoration(
              color: const Color(0xCC1E1E1E),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: padH, vertical: padV),
              child: Center(
                child: Text(
                  label,
                  key: _timeKey,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.clip,
                  textScaler: scaler,
                  style: styleFor(fontSize),
                ),
              ),
            ),
          ),
        );

        final Object? displayed = _displayedIdentity;
        final ui.Image? decoded = displayed == null
            ? null
            : _imageFor(displayed);
        if (decoded != null && decoded.width > 0 && decoded.height > 0) {
          final double budgetWidth = _decodeMaxWidth.toDouble();
          final double budgetHeight = _decodeMaxHeight.toDouble();
          final double imageBottomLimit = badgeTop - _badgeGap;
          final double availableHeight = imageBottomLimit - regionTop;
          final double availableWidth = math.min(budgetWidth, width);
          if (availableHeight >= _minImageHeight &&
              availableWidth >= _minImageWidth) {
            final double imgW = decoded.width.toDouble();
            final double imgH = decoded.height.toDouble();
            double scale = math.min(
              availableWidth / imgW,
              math.min(budgetHeight, availableHeight) / imgH,
            );
            if (scale > 1.0) scale = 1.0;
            final double displayW = imgW * scale;
            final double displayH = imgH * scale;
            if (displayH >= _minImageHeight && displayW >= _minImageWidth) {
              final double imageLeft = (targetX - displayW / 2).clamp(
                0.0,
                math.max(0.0, width - displayW),
              );
              final double imageTop = imageBottomLimit - displayH;
              imageRect = Rect.fromLTWH(
                imageLeft,
                imageTop,
                displayW,
                displayH,
              );
              image = Positioned.fromRect(
                rect: imageRect,
                child: RawImage(
                  key: _imageKey,
                  image: decoded,
                  width: displayW,
                  height: displayH,
                  fit: BoxFit.contain,
                ),
              );
            }
          }
        }
      }
    }

    return <Widget>[
      Positioned.fill(
        child: CustomPaint(
          painter: TimelineMarksPainter(
            marks: widget.marks,
            duration: widget.duration,
            trackInset: widget.trackInset,
            imageRect: imageRect,
            badgeRect: badgeRect,
          ),
        ),
      ),
      ?image,
      ?badge,
    ];
  }
}

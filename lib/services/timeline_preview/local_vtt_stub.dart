/// Web stub for the local same-directory WebVTT provider.
///
/// The Web platform has no local filesystem path, so no local VTT provider is
/// created and the composite source simply moves on to cached/onDemand.
library;

import 'timeline_preview_contract.dart';

/// Returns `null` on the Web: local file discovery is unavailable.
TimelineUnitLoader? createLocalVttLoader({
  required String? localVideoPath,
  int maxWidth = 320,
  int maxHeight = 180,
}) {
  return null;
}

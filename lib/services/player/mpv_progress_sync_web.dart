class MpvProgressSync {
  MpvProgressSync._();
  static final MpvProgressSync instance = MpvProgressSync._();

  List<String> startSession({
    required Future<void> Function(int positionMs) onPositionMs,
  }) =>
      const [];

  void stop() {}
}

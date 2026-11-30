import 'dart:async';
import 'dart:io';

class MpvProgressSync {
  MpvProgressSync._();
  static final MpvProgressSync instance = MpvProgressSync._();

  Timer? _pollTimer;
  int _sessionId = 0;

  static const _luaScript = r'''
local out = mp.get_opt("misatv-out")
local function save()
  if not out or out == "" then return end
  local pos = mp.get_property_number("time-pos")
  if pos and pos > 0 then
    local f = io.open(out, "w")
    if f then
      f:write(tostring(math.floor(pos * 1000)))
      f:close()
    end
  end
end
mp.add_periodic_timer(3, save)
mp.register_event("shutdown", save)
''';

  List<String> startSession({
    required Future<void> Function(int positionMs) onPositionMs,
  }) {
    stop();
    final sid = ++_sessionId;
    try {
      final dir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}misatv_mpv_sync',
      );
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final luaFile = File(
        '${dir.path}${Platform.pathSeparator}misatv_progress.lua',
      );
      luaFile.writeAsStringSync(_luaScript);
      final outFile = File(
        '${dir.path}${Platform.pathSeparator}pos_$sid.txt',
      );
      if (outFile.existsSync()) outFile.deleteSync();
      final outPath = outFile.path.replaceAll('\\', '/');
      var lastMs = -1;
      var idleTicks = 0;
      _pollTimer = Timer.periodic(const Duration(seconds: 4), (_) async {
        if (sid != _sessionId) return;
        try {
          if (!outFile.existsSync()) {
            if (++idleTicks > 30) stop();
            return;
          }
          final raw = outFile.readAsStringSync().trim();
          final ms = int.tryParse(raw);
          if (ms != null && ms > 0 && ms != lastMs) {
            lastMs = ms;
            idleTicks = 0;
            await onPositionMs(ms);
          } else if (++idleTicks > 180) {
            stop();
          }
        } catch (_) {}
      });
      return [
        '--script=${luaFile.path}',
        '--script-opts=misatv-out=$outPath',
      ];
    } catch (_) {
      return const [];
    }
  }

  void stop() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }
}

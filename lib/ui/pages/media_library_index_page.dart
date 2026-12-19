// MISA-05-02 C0：私人媒体库索引页（成员门禁、离线状态、疑似移动、纠错与真实播放）。
import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../models/viewer_identity.dart';
import '../../services/media/local_media_scan_source.dart';
import '../../services/media/media_library_index.dart';
import '../../services/media/media_library_service.dart';
import '../../services/viewer/member_runtime.dart';
import '../../state/app_state.dart';
import '../widgets/media_library/local_media_playback.dart';
import '../widgets/media_library/media_library_panel.dart';

const String _libraryId = 'local';

Future<void> openMediaLibraryIndexPage(BuildContext context) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute(builder: (_) => const MediaLibraryIndexPage()),
  );
}

class MediaLibraryIndexPage extends StatefulWidget {
  const MediaLibraryIndexPage({super.key});

  @override
  State<MediaLibraryIndexPage> createState() => _MediaLibraryIndexPageState();
}

class _MediaLibraryIndexPageState extends State<MediaLibraryIndexPage> {
  MediaLibraryController? _controller;
  AppState? _app;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller != null) return;
    final app = AppScope.of(context);
    _app = app;
    final controller = MediaLibraryController(
      repository: MediaLibraryRepository(app.store, libraryId: _libraryId),
      libraryId: _libraryId,
      memberProvider: () => _currentMember(app),
      directoriesProvider: () => app.localMedia.dirs,
      sourceFactory: (directory, {authorized}) =>
          LocalDirectoryScanSource(directory, authorized: authorized),
    );
    _controller = controller;
    app.addListener(_onAppChanged);
    controller.load();
  }

  ViewerMemberRecord _currentMember(AppState app) {
    final runtime = app.viewerRuntime;
    final record = runtime?.memberById(app.activeViewerId);
    if (record != null) return record;
    return ViewerMemberRecord(
      id: app.activeViewerId,
      displayName: app.activeViewerId.isDefaultMember ? '默认成员' : '成员',
    );
  }

  void _onAppChanged() {
    final controller = _controller;
    if (controller == null) return;
    controller.refreshMember();
  }

  @override
  void dispose() {
    _app?.removeListener(_onAppChanged);
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _play(LocalMediaEntry entry) async {
    final app = _app;
    final controller = _controller;
    if (app == null || controller == null) return;
    final message = await playLocalMediaEntry(context, app, controller, entry);
    if (!mounted || message.isEmpty) return;
    controller.setMessage(message);
  }

  Future<void> _rename(String workId) async {
    final controller = _controller;
    if (controller == null) return;
    var year = 0;
    var title = '';
    for (final work in controller.index?.works ?? const <LocalMediaWork>[]) {
      if (work.workId == workId) {
        title = work.title;
        year = work.year;
        break;
      }
    }
    final text = TextEditingController(text: title);
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名作品'),
        content: TextField(
          controller: text,
          autofocus: true,
          decoration: const InputDecoration(labelText: '标题'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(text.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    text.dispose();
    if (value == null || value.isEmpty || !mounted) return;
    await controller.renameWork(workId, value, year: year);
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final app = _app;
    if (controller == null || app == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Scaffold(
      appBar: AppBar(title: const Text('私人媒体库')),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final index =
                controller.index ??
                LocalMediaIndex(
                  libraryId: _libraryId,
                  entries: const [],
                  corrections: const [],
                  aliases: const {},
                  updatedAtMs: 0,
                );
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
              children: [
                if (controller.member?.kind != ViewerKind.child)
                  SwitchListTile(
                    key: const Key('media-allow-child-members'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('允许儿童档案查看私人媒体库'),
                    subtitle: const Text('默认关闭；关闭时儿童档案看不到条目也无法播放'),
                    value: controller.settings.allowChildMembers,
                    onChanged: (value) =>
                        controller.setAllowChildMembers(value),
                  ),
                if (controller.message.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      controller.message,
                      key: const Key('media-library-message'),
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
                MediaLibraryPanel(
                  libraryName: '本地媒体库',
                  index: index,
                  scanning: controller.scanning,
                  report: controller.report,
                  roots: controller.roots,
                  moveCandidates: controller.moveCandidates,
                  blockedReason: controller.allowed
                      ? ''
                      : controller.blockedReason,
                  previewEntries: controller.previewEntries,
                  migrationNotices: controller.migrationNotices,
                  tv: false,
                  onScan: () => controller.scan(),
                  onCancel: controller.cancelScan,
                  onPlayEntry: _play,
                  onRenameWork: _rename,
                  onSplitVersion: (entry) => controller.splitVersion(entry),
                  onUnlinkVersion: (entry) => controller.unlinkVersion(entry),
                  onConfirmMove: (candidate) =>
                      controller.confirmMove(candidate),
                  onIgnoreMove: (candidate) => controller.ignoreMove(candidate),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

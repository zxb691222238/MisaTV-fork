// 04C 年度观看报告宿主：读取当前成员事件，接入 C 的纯汇总/报告页。
import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../core/app_variant.dart';
import '../../models/vod.dart';
import '../../state/app_state.dart';
import '../../services/viewing_stats/viewing_stats.dart';
import '../widgets/viewing_stats/viewing_stats_page.dart';

Future<void> openViewingStatsPage(BuildContext context) {
  return Navigator.of(
    context,
  ).push<void>(MaterialPageRoute(builder: (_) => const ViewingStatsHostPage()));
}

class ViewingStatsHostPage extends StatefulWidget {
  const ViewingStatsHostPage({super.key});

  @override
  State<ViewingStatsHostPage> createState() => _ViewingStatsHostPageState();
}

class _ViewingStatsHostPageState extends State<ViewingStatsHostPage> {
  List<ViewingEvent> _events = const [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 页面打开期间切成员/订阅、子窗口确认事件或返回后重开都要刷新。
    final app = AppScope.of(context);
    _events = app.loadViewingEventsForViewer(app.activeViewerId);
  }

  void _load(AppState app) {
    setState(() {
      _events = app.loadViewingEventsForViewer(app.activeViewerId);
    });
  }

  /// workId = `订阅|来源|作品`；标题只从当前档案的收藏/历史取。
  String _workTitle(AppState app, String workId) {
    final work = _workVodPart(workId);
    for (final fav in app.visibleFavorites) {
      if ('${fav.sourceKey}|${fav.vodId}' == work) return fav.displayTitle;
    }
    for (final item in app.visibleHistory) {
      if ('${item.sourceKey}|${item.vodId}' == work) return item.name;
    }
    return '受限或已删除的作品';
  }

  bool _allowsWork(AppState app, String workId) {
    final parts = _workVodPart(workId).split('|');
    if (parts.length < 2) return false;
    return app.familyAllowsVod(
      VodItem(id: parts.sublist(1).join('|'), name: '', sourceKey: parts.first),
      surface: 'history',
    );
  }

  String _workVodPart(String workId) {
    final index = workId.indexOf('|');
    if (index < 0 || index + 1 >= workId.length) return workId;
    return workId.substring(index + 1);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('年度观看报告'),
        actions: [
          TextButton(
            key: const Key('viewing-stats-refresh'),
            onPressed: () => _load(app),
            child: const Text('刷新'),
          ),
        ],
      ),
      body: SafeArea(
        child: ViewingStatsPage(
          key: ValueKey<String>(
            'viewing-stats-${app.followScope}-${_events.length}',
          ),
          events: _events,
          memberId: app.activeViewerId.value,
          workTitle: (workId) => _workTitle(app, workId),
          allowsWork: (workId) => _allowsWork(app, workId),
          nowMs: DateTime.now().millisecondsSinceEpoch,
          utcOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
          tv: kMisaTv,
        ),
      ),
    );
  }
}

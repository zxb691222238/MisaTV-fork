/// MISA-04-02 (B) widgets-only reminder panel tests.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/follow_center/follow_catalog.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_models.dart';
import 'package:kniephos/ui/widgets/follow_reminders/follow_reminder_panel.dart';

const _scope = 'viewer-default|';
const _workId = 'p1|siteA|X';

FollowReminderItem _item({
  String token = 'S-E17',
  String label = '第17集',
  FollowScheduleTrust trust = FollowScheduleTrust.none,
  String title = '合成剧 有更新',
}) => FollowReminderItem(
  key: '$_scope\u0000$_workId\u0000$token',
  scope: _scope,
  workId: _workId,
  workTitle: '合成剧',
  episodeToken: token,
  episodeLabel: label,
  schedule: FollowReminderSchedule(
    trust: trust,
    scheduledAt: trust == FollowScheduleTrust.none
        ? null
        : DateTime(2026, 12, 18, 20),
    detectedAt: DateTime(2026, 12, 18, 10),
  ),
  title: title,
  body: label,
  kidsMode: false,
);

Widget _app(Widget child) => WidgetsApp(
  color: const Color(0xFF000000),
  pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) {
    return PageRouteBuilder<T>(
      settings: settings,
      pageBuilder: (context, animation, secondaryAnimation) => builder(context),
    );
  },
  home: MediaQuery(
    data: const MediaQueryData(platformBrightness: Brightness.dark),
    child: child,
  ),
);

void main() {
  testWidgets('renders defaults, unscheduled works and pending items', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        FollowReminderPanel(
          scope: _scope,
          settings: const FollowReminderScopeSettings(),
          subscriptions: const <FollowReminderSubscription>[],
          works: const <FollowReminderWorkOption>[
            FollowReminderWorkOption(workId: _workId, title: '合成剧'),
            FollowReminderWorkOption(
              workId: 'p1|siteA|Y',
              title: '有排期剧',
              hasSchedule: true,
            ),
          ],
          permission: FollowNotificationPermission.granted,
          hint: FollowReminderHint.none,
          pending: <FollowReminderItem>[
            _item(trust: FollowScheduleTrust.confirmed),
            _item(token: 'S-E18', label: '第18集'),
          ],
          deliveredCount: 0,
          kidsMode: false,
          onToggleEnabled: () {},
          onToggleSubscription: (_) {},
          onToggleQuiet: () {},
          onDeliverNow: () {},
          onOpenItem: (_) {},
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey<String>('follow-reminders-panel')),
      findsOneWidget,
    );
    expect(find.text('本地提醒：已关闭'), findsOneWidget);
    expect(find.text('静默时段（23:00–07:00，跨午夜）：未开启'), findsOneWidget);
    expect(find.text('暂无排期 · 仍可订阅更新'), findsOneWidget);
    expect(find.text('待发提醒：2 条 · 已送达：0 条'), findsOneWidget);
    expect(find.text('第17集 · 可信排期'), findsOneWidget);
    expect(find.text('第18集 · 暂无排期（检测到新增）'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('follow-reminders-hint')),
      findsNothing,
    );
  });

  testWidgets('taps invoke host callbacks', (tester) async {
    var enabled = 0;
    var quiet = 0;
    var deliver = 0;
    final subscribed = <String>[];
    final opened = <FollowReminderItem>[];
    final item = _item(trust: FollowScheduleTrust.estimated);

    await tester.pumpWidget(
      _app(
        FollowReminderPanel(
          scope: _scope,
          settings: const FollowReminderScopeSettings(
            enabled: true,
            quietHours: FollowQuietHours(enabled: true),
          ),
          subscriptions: <FollowReminderSubscription>[
            FollowReminderSubscription(
              scope: _scope,
              workId: _workId,
              subscribedAt: 1,
              workTitle: '合成剧',
            ),
          ],
          works: const <FollowReminderWorkOption>[
            FollowReminderWorkOption(workId: _workId, title: '合成剧'),
          ],
          permission: FollowNotificationPermission.denied,
          hint: const FollowReminderHint(
            kind: FollowReminderHintKind.permissionDenied,
            message: '通知权限未开启：应用在前台时仅显示应用内提示',
          ),
          pending: <FollowReminderItem>[item],
          deliveredCount: 3,
          kidsMode: false,
          deliveryMessage: '未发送：permissionRevoked',
          onToggleEnabled: () => enabled++,
          onToggleSubscription: subscribed.add,
          onToggleQuiet: () => quiet++,
          onDeliverNow: () => deliver++,
          onOpenItem: opened.add,
        ),
      ),
    );

    expect(find.text('本地提醒：已开启'), findsOneWidget);
    expect(find.text('已订阅'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('follow-reminders-hint')),
      findsOneWidget,
    );
    expect(find.text('通知权限未开启：应用在前台时仅显示应用内提示'), findsOneWidget);
    expect(find.text('第17集 · 预计排期'), findsOneWidget);
    expect(find.text('未发送：permissionRevoked'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-enabled')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-quiet')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminder-sub-$_workId')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-reminders-deliver')),
    );
    await tester.tap(
      find.byKey(ValueKey<String>('follow-reminder-pending-${item.key}')),
    );
    await tester.pump();

    expect(enabled, 1);
    expect(quiet, 1);
    expect(subscribed, <String>[_workId]);
    expect(deliver, 1);
    expect(opened.length, 1);
    expect(opened.single.episodeToken, 'S-E17');
  });

  testWidgets('kids mode hides adult work title', (tester) async {
    await tester.pumpWidget(
      _app(
        FollowReminderPanel(
          scope: _scope,
          settings: const FollowReminderScopeSettings(enabled: true),
          subscriptions: const <FollowReminderSubscription>[],
          works: const <FollowReminderWorkOption>[
            FollowReminderWorkOption(workId: _workId, title: '成人剧名'),
          ],
          permission: FollowNotificationPermission.granted,
          hint: FollowReminderHint.none,
          pending: <FollowReminderItem>[_item().redacted()],
          deliveredCount: 0,
          kidsMode: true,
          onToggleEnabled: () {},
          onToggleSubscription: (_) {},
          onToggleQuiet: () {},
          onDeliverNow: () {},
          onOpenItem: (_) {},
        ),
      ),
    );
    expect(find.text('成人剧名'), findsNothing);
    expect(find.text('已订阅作品'), findsOneWidget);
    expect(find.text('追剧更新'), findsOneWidget);
    expect(find.text('有新的剧集更新 · 暂无排期（检测到新增）'), findsOneWidget);
  });
}

/// MISA-04-02 (B) screenshot evidence: episode 17 visible in the episode sheet
/// and the reminder panel (defaults, unscheduled work, trust labels, hint).
///
/// Screenshots are written only when `MISA_04_02_SHOT_DIR` is set.
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/follow_center/follow_catalog.dart';
import 'package:kniephos/services/follow_reminders/follow_reminder_models.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';
import 'package:kniephos/ui/widgets/follow_reminders/follow_reminder_panel.dart';

import 'follow_harness.dart';

const _scope = 'viewer-default|';
const _workId = 'p1|siteA|X';

Future<void> _writeShot(
  WidgetTester tester,
  String boundaryKey,
  String name,
) async {
  final dir = Platform.environment['MISA_04_02_SHOT_DIR'];
  if (dir == null || dir.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey<String>(boundaryKey)),
  );
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.0);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data?.buffer.asUint8List();
  });
  if (bytes == null) throw StateError('failed to encode screenshot $name');
  final outDir = Directory(dir)..createSync(recursive: true);
  File('${outDir.path}${Platform.pathSeparator}$name.png')
      .writeAsBytesSync(bytes);
}

FollowReminderItem _item({
  required String token,
  required String label,
  required FollowScheduleTrust trust,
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
  title: '合成剧 有更新',
  body: label,
  kidsMode: false,
);

void main() {
  setUpAll(loadFollowTestFonts);

  testWidgets('episode sheet shows episode 17 with watched progress', (
    tester,
  ) async {
    final host = FollowHost(
      scope: 's',
      works: <FollowWork>[
        followWork(
          id: 'w1',
          title: '合成剧',
          ended: false,
          episodes: <FollowEpisode>[
            for (var i = 1; i <= 17; i++)
              ep(
                id: 'S-E$i',
                order: i,
                label: '第$i集',
                watched: i <= 16 ? true : null,
              ),
          ],
        ),
      ],
    );
    await pumpFollowCenter(tester, host, size: const Size(1000, 860));
    await tester.tap(find.byKey(const ValueKey<String>('follow-episodes-w1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      find.byKey(const ValueKey<String>('follow-episode-row-S-E17')),
      findsOneWidget,
    );
    await _writeShot(tester, 'follow-shot-boundary', '04-02-b1-episode-17');
  });

  testWidgets('reminder panel shows defaults, unscheduled work and hint', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 980);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFF000000),
        pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) {
          return PageRouteBuilder<T>(
            settings: settings,
            pageBuilder: (context, animation, secondaryAnimation) =>
                builder(context),
          );
        },
        home: RepaintBoundary(
          key: const ValueKey<String>('reminder-shot-boundary'),
          child: DefaultTextStyle(
            style: const TextStyle(fontFamily: 'Microsoft YaHei UI'),
            child: MediaQuery(
              data: const MediaQueryData(platformBrightness: Brightness.dark),
              child: FollowReminderPanel(
                scope: _scope,
                settings: const FollowReminderScopeSettings(
                  enabled: true,
                  quietHours: FollowQuietHours(enabled: true),
                ),
                subscriptions: const <FollowReminderSubscription>[
                  FollowReminderSubscription(
                    scope: _scope,
                    workId: _workId,
                    subscribedAt: 1,
                    workTitle: '合成剧',
                  ),
                ],
                works: const <FollowReminderWorkOption>[
                  FollowReminderWorkOption(workId: _workId, title: '合成剧'),
                  FollowReminderWorkOption(
                    workId: 'p1|siteA|Y',
                    title: '有排期剧',
                    hasSchedule: true,
                  ),
                ],
                permission: FollowNotificationPermission.denied,
                hint: const FollowReminderHint(
                  kind: FollowReminderHintKind.permissionDenied,
                  message: '通知权限未开启：应用在前台时仅显示应用内提示；重新打开应用后会补查；真实后台通知不可用',
                ),
                pending: <FollowReminderItem>[
                  _item(
                    token: 'S-E17',
                    label: '第17集',
                    trust: FollowScheduleTrust.confirmed,
                  ),
                  _item(
                    token: 'S-E18',
                    label: '第18集',
                    trust: FollowScheduleTrust.estimated,
                  ),
                  _item(
                    token: 'S-E19',
                    label: '第19集',
                    trust: FollowScheduleTrust.none,
                  ),
                ],
                deliveredCount: 1,
                kidsMode: false,
                deliveryMessage: '未发送：permissionRevoked',
                onToggleEnabled: () {},
                onToggleSubscription: (_) {},
                onToggleQuiet: () {},
                onDeliverNow: () {},
                onOpenItem: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      find.byKey(const ValueKey<String>('follow-reminders-panel')),
      findsOneWidget,
    );
    await _writeShot(
      tester,
      'reminder-shot-boundary',
      '04-02-b4-reminder-panel',
    );
  });
}

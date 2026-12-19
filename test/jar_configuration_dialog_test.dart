import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kniephos/services/jar_spider/jar_spider.dart';
import 'package:kniephos/services/jar_spider/spider_host.dart';

import 'package:kniephos/models/spider_dialog.dart';
import 'package:kniephos/ui/widgets/spider_dialog_view.dart';

Future<JarSpiderHost> _startHost(String scenario) async {
  // flutter test runs in flutter_tester. Use the Dart SDK of this Flutter checkout.
  final root = Platform.environment['FLUTTER_ROOT'];
  final dart = root == null
      ? File(Platform.resolvedExecutable).uri
            .resolve('../../../dart-sdk/bin/dart.exe')
            .toFilePath()
      : '$root/bin/cache/dart-sdk/bin/dart.exe';
  final host = await JarSpiderHost.start(
    java: dart,
    argv: ['test/fixtures/jar_dialog_host.dart', scenario],
    timeout: const Duration(seconds: 10),
    allowEmptyResult: true,
  );
  addTearDown(host.close);
  return host;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('dialog commands preserve subsequent playback results', () async {
    final host = await _startHost('playback');
    const timeout = Duration(seconds: 10);
    await host.firstResult(timeout);
    final next = host.playAgain(['episode-2'], timeout: timeout);
    await host.sendUiCommand({'cmd': 'dismiss', 'dlg': 'settings'});
    expect(await next, 'episode-2');
    expect(await host.playAgain(['episode-3'], timeout: timeout), 'episode-3');
  });

  test('configuration dialog survives a blank action result', () async {
    final host = await _startHost('scan');
    final result = await host.firstResult(const Duration(seconds: 10));
    expect(result, isEmpty);

    final session = JarDialogSession(host, result)..start();
    addTearDown(session.close);
    final dialog = await session.dialogs.first.timeout(
      const Duration(seconds: 5),
      onTimeout: () => throw StateError('No dialog event: '),
    );
    expect(dialog.event.title, 'Scan');
    await dialog.host.click('confirm');
    await dialog.dismissed.timeout(
      const Duration(seconds: 5),
      onTimeout: () => throw StateError('No dismissal: '),
    );
    expect(session.nodeTexts.value['status'], 'Signed in');
    expect(host.alive, isTrue);
  }, skip: !Platform.isWindows);

  test('QR dismissal reloads LoginShow without a text notification', () async {
    Future<JarDialogSession> openList({required bool refreshed}) async {
      final host = await _startHost(refreshed ? 'refreshed' : 'list');
      final result = await host.firstResult(const Duration(seconds: 10));
      return JarDialogSession(
        host,
        result,
        reloadLoginList: refreshed ? null : () => openList(refreshed: true),
      )..start();
    }

    final session = await openList(refreshed: false);
    addTearDown(session.close);
    final updated = Completer<void>();
    session.nodeTexts.addListener(() => updated.complete());
    await updated.future.timeout(const Duration(seconds: 10));
    expect(session.nodeTexts.value, {'old': 'Signed in'});
  }, skip: !Platform.isWindows);

  test('cancel also closes dialogs on a dismiss-only host', () async {
    final host = await _startHost('legacy');
    final result = await host.firstResult(const Duration(seconds: 10));
    final session = JarDialogSession(host, result)..start();
    addTearDown(session.close);
    final dialog = await session.dialogs.first;
    await dialog.host.cancel(dialog.event.id);
    await dialog.dismissed.timeout(const Duration(seconds: 3));
    expect(host.alive, isTrue);
  }, skip: !Platform.isWindows);

  testWidgets('child scan can close while its settings dialog stays open', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Builder(
          builder: (value) {
            context = value;
            return const SizedBox();
          },
        ),
      ),
    );
    final nodeTexts = ValueNotifier<Map<String, String>>(const {});
    addTearDown(nodeTexts.dispose);
    final settingsClosed = Completer<void>();
    final scanClosed = Completer<void>();
    final host = _DialogHost();
    final settings = showSpiderDialog(
      context,
      const SpiderDialogEvent(
        id: 'settings',
        title: 'Settings',
        tree: SpiderDialogNode(
          id: 'status',
          type: 'TextView',
          text: 'Signed out',
          color: 0xFF000000,
        ),
      ),
      host,
      settingsClosed.future,
      nodeTexts: nodeTexts,
    );
    await tester.pumpAndSettle();

    final heading = tester.widget<Text>(find.text('Signed out'));
    final headingContext = tester.element(find.text('Signed out'));
    expect(
      heading.style?.color,
      Theme.of(headingContext).colorScheme.onSurface,
    );

    final scan = showSpiderDialog(
      context,
      const SpiderDialogEvent(id: 'scan', title: 'Scan'),
      host,
      scanClosed.future,
    );
    await tester.pumpAndSettle();
    expect(find.text('Scan'), findsOneWidget);

    nodeTexts.value = const {'status': 'Signed in'};
    scanClosed.complete();
    await tester.pumpAndSettle();
    expect(await scan, isTrue);
    expect(find.text('Scan'), findsNothing);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Signed out'), findsNothing);
    expect(find.text('Signed in'), findsOneWidget);

    settingsClosed.complete();
    await tester.pumpAndSettle();
    expect(await settings, isTrue);
    expect(find.text('Settings'), findsNothing);
  });
}

class _DialogHost implements SpiderDialogHost {
  @override
  Future<void> button(int which) async {}

  @override
  Future<void> cancel(String dialogId) async {}

  @override
  Future<void> check(String nodeId, bool checked) async {}

  @override
  Future<void> click(String nodeId) async {}

  @override
  Future<void> dismiss(String dialogId) async {}

  @override
  Future<void> input(String nodeId, String text) async {}
}

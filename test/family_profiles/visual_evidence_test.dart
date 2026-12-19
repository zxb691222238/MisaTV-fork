// 证据截图：桌面宽窗、手机窄屏、TV 焦点、编辑对话框与备份选择。
//
// 仅在设置 MISA_04C_SHOT_DIR 时写 PNG；否则只渲染并断言控件存在。
// 截图来自测试替身与合成数据，不代表真实档案切换、密码校验或备份写入。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/viewing_stats/viewing_stats.dart';
import 'package:kniephos/ui/widgets/family_profiles/family_profiles.dart';
import 'package:kniephos/ui/widgets/viewing_stats/viewing_stats_page.dart';

import 'family_test_support.dart';

const String _fontFamily = 'MisaEvidenceCjk';
const Key _boundaryKey = Key('family-evidence-boundary');

Future<void> _loadFont(String family, List<String> paths) async {
  for (final path in paths) {
    final file = File(path);
    if (!await file.exists()) continue;
    try {
      final bytes = await file.readAsBytes();
      final loader = FontLoader(family)
        ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      await loader.load();
      return;
    } catch (_) {
      // 字体加载失败不影响功能断言，只影响截图字形。
    }
  }
}

Future<void> _loadEvidenceFonts() async {
  await _loadFont(_fontFamily, const <String>[
    'C:/Windows/Fonts/simhei.ttf',
    'C:/Windows/Fonts/msyh.ttf',
  ]);
  // 测试环境默认不带 Material 图标字体，从本机 Flutter SDK 缓存加载。
  await _loadFont('MaterialIcons', <String>[
    if (Platform.environment['FLUTTER_ROOT'] case final root?)
      '$root/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
  ]);
}

Widget _app(Widget child, {required Brightness brightness}) {
  return RepaintBoundary(
    key: _boundaryKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: brightness,
        colorSchemeSeed: const Color(0xFF2F6B4F),
        fontFamily: _fontFamily,
      ),
      home: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: SingleChildScrollView(child: child),
          ),
        ),
      ),
    ),
  );
}

Widget _pageApp(Widget page, {required Brightness brightness}) {
  return RepaintBoundary(
    key: _boundaryKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: brightness,
        colorSchemeSeed: const Color(0xFF2F6B4F),
        fontFamily: _fontFamily,
      ),
      home: page,
    ),
  );
}

Future<void> _capture(
  WidgetTester tester,
  String fileName,
  List<String> written,
) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundaryKey),
  );
  // 真实图像编码与文件写入必须在 runAsync 中执行，否则会被测试假时钟挂起。
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  final dirPath = Platform.environment['MISA_04C_SHOT_DIR'];
  if (dirPath == null || dirPath.isEmpty || bytes == null) return;
  await tester.runAsync(() async {
    final directory = Directory(dirPath);
    if (!directory.existsSync()) directory.createSync(recursive: true);
    final file = File('${directory.path}/$fileName.png');
    await file.writeAsBytes(bytes);
    written.add(file.path);
    // 让日志可直接看到证据路径。
    // ignore: avoid_print
    print('shot: ${file.path}');
  });
}

void main() {
  final adultA = familyMember(id: 'a', name: '爸爸', isDefault: true);
  final adultB = familyMember(id: 'b', name: '妈妈');
  final childC = familyMember(
    id: 'c',
    name: '小明',
    child: true,
    maxRating: 12,
    allowSearch: false,
    allowDownloads: false,
  );
  final childD = familyMember(
    id: 'd',
    name: '小豆',
    child: true,
    maxRating: 6,
    allowSearch: false,
    allowDownloads: false,
  );

  testWidgets('渲染并输出宽窄/TV/密码取消/旧备份证据', (tester) async {
    await tester.runAsync(_loadEvidenceFonts);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final written = <String>[];

    // 1. 桌面宽窗，普通亮色，成人当前档案。
    tester.view.physicalSize = const Size(1280, 800);
    final wideRecorder = RequestRecorder();
    await tester.pumpWidget(
      _app(
        FamilyProfilesPanel(
          members: <FamilyMember>[adultA, adultB, childC, childD],
          activeId: 'a',
          deviceLimits: familyLimits(),
          hasGuardianPassword: true,
          tv: false,
          onRequest: wideRecorder.onRequest,
        ),
        brightness: Brightness.light,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-panel-wide')), findsOneWidget);
    await _capture(tester, 'C-wide-panel-light', written);

    // 2. 手机窄屏，暗色，儿童当前档案且未设置家长密码。
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpWidget(
      _app(
        FamilyProfilesPanel(
          members: <FamilyMember>[adultA, adultB, childC, childD],
          activeId: 'c',
          deviceLimits: familyLimits(),
          hasGuardianPassword: false,
          tv: false,
          onRequest: RequestRecorder().onRequest,
        ),
        brightness: Brightness.dark,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-panel-narrow')), findsOneWidget);
    expect(
      find.byKey(const Key('family-panel-password-warning')),
      findsOneWidget,
    );
    await _capture(tester, 'C-narrow-panel-dark-child', written);

    // 3. TV 大屏与焦点高亮。
    tester.view.physicalSize = const Size(1920, 1080);
    await tester.pumpWidget(
      _app(
        FamilyProfilesPanel(
          members: <FamilyMember>[adultA, adultB, childC, childD],
          activeId: 'a',
          deviceLimits: familyLimits(),
          hasGuardianPassword: true,
          tv: true,
          onRequest: RequestRecorder().onRequest,
        ),
        brightness: Brightness.dark,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-panel-wide')), findsOneWidget);
    await _capture(tester, 'C-tv-panel-focus', written);
    // TV 焦点节点可能在后续宿主快照中残留，清除后再拍普通窗口。
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();

    // 4. 编辑对话框：创建儿童档案并选择 16 级。
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpWidget(
      _app(
        FamilyProfilesPanel(
          members: <FamilyMember>[adultA, adultB],
          activeId: 'a',
          deviceLimits: familyLimits(),
          hasGuardianPassword: true,
          tv: false,
          onRequest: RequestRecorder().onRequest,
        ),
        brightness: Brightness.light,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('family-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('family-editor-name')), '小豆');
    await tester.ensureVisible(find.byKey(const Key('family-editor-child')));
    await tester.tap(find.byKey(const Key('family-editor-child')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const Key('family-editor-rating-16')),
    );
    await tester.tap(find.byKey(const Key('family-editor-rating-16')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-editor')), findsOneWidget);
    await _capture(tester, 'C-editor-create-child', written);

    // 5. 模拟家长验证取消后的提示（不是真实密码校验）。
    await tester.tap(find.byKey(const Key('family-editor-cancel')));
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      _app(
        FamilyProfilesPanel(
          members: <FamilyMember>[adultA, adultB, childC, childD],
          activeId: 'c',
          deviceLimits: familyLimits(),
          hasGuardianPassword: true,
          tv: false,
          onRequest: RequestRecorder(defaultResult: false).onRequest,
        ),
        brightness: Brightness.light,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('family-member-a')));
    await tester.pumpAndSettle();
    expect(find.text('未切换：已取消或未通过家长验证。'), findsOneWidget);
    await _capture(tester, 'C-panel-verify-cancelled', written);

    // 6. 旧版备份选择：窄屏暗色，只显示默认档案且未选择。
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpWidget(
      _app(
        FamilyBackupPicker(
          members: <FamilyMember>[adultA, adultB, childC],
          importing: true,
          sourceMemberId: null,
          legacy: true,
          tv: false,
          onConfirm: _neverConfirm,
        ),
        brightness: Brightness.dark,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-backup-blocked')), findsNothing);
    expect(find.byKey(const Key('family-backup-member-b')), findsNothing);
    await _capture(tester, 'C-backup-legacy-dark', written);

    // 7. 导入未知成员备份：阻断原因。
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpWidget(
      _app(
        FamilyBackupPicker(
          members: <FamilyMember>[adultA, adultB],
          importing: true,
          sourceMemberId: 'ghost',
          legacy: false,
          tv: false,
          onConfirm: _neverConfirm,
        ),
        brightness: Brightness.light,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-backup-blocked')), findsOneWidget);
    await _capture(tester, 'C-backup-unknown-blocked', written);

    // 8. 儿童明确许可：一位家长为指定儿童放行一件作品。
    tester.view.physicalSize = const Size(1280, 800);
    final allowanceBook = FamilyAllowanceBook.empty().grant((
      memberId: childC.id,
      profileId: 'profile-1',
      workId: 'siteA|X',
      grantedAtMs: 1,
    ));
    await tester.pumpWidget(
      _app(
        FamilyAllowedWorksPanel(
          members: <FamilyMember>[adultA, adultB, childC],
          activeId: adultA.id,
          profileId: 'profile-1',
          book: allowanceBook,
          candidates: const <FamilyAllowedWorkCandidate>[
            (workId: 'siteA|X', title: '合成剧', subtitle: '甲源'),
            (workId: 'siteB|Y', title: '另一部', subtitle: '乙源'),
          ],
          tv: false,
          nowMs: 1234,
          onGrant: (entry) async => true,
          onRevoke: (entry) async => true,
        ),
        brightness: Brightness.light,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-allowed-works-panel')), findsOneWidget);
    await _capture(tester, 'C-allowances-wide', written);

    // 9. 年度观看报告：受限作品已在汇总前剔除。
    final statsStart =
        DateTime.utc(2025, 12, 20, 12).millisecondsSinceEpoch - 480 * 60000;
    final statsEvents = <ViewingEvent>[
      (
        id: 'e1',
        memberId: childC.id,
        profileId: 'profile-1',
        workId: 'w1',
        episodeId: 'S1E1',
        sessionId: 's1',
        startedAtMs: statsStart,
        endedAtMs: statsStart + 600000,
        activeMs: 600000,
        utcOffsetMinutes: 480,
        source: 'player',
        incognito: false,
      ),
      (
        id: 'e2',
        memberId: childC.id,
        profileId: 'profile-1',
        workId: 'w2',
        episodeId: 'S1E2',
        sessionId: 's1',
        startedAtMs: statsStart + 700000,
        endedAtMs: statsStart + 1000000,
        activeMs: 300000,
        utcOffsetMinutes: 480,
        source: 'player',
        incognito: false,
      ),
      (
        id: 'e3',
        memberId: childC.id,
        profileId: 'profile-1',
        workId: 'w3',
        episodeId: 'S1E3',
        sessionId: 's1',
        startedAtMs: statsStart + 1100000,
        endedAtMs: statsStart + 2000000,
        activeMs: 900000,
        utcOffsetMinutes: 480,
        source: 'player',
        incognito: false,
      ),
      (
        id: 'e4',
        memberId: childC.id,
        profileId: 'profile-1',
        workId: 'w1',
        episodeId: 'S1E1',
        sessionId: 's2',
        startedAtMs: statsStart + 2100000,
        endedAtMs: statsStart + 2130000,
        activeMs: 30000,
        utcOffsetMinutes: 480,
        source: 'player',
        incognito: true,
      ),
    ];
    await tester.pumpWidget(
      _pageApp(
        ViewingStatsPage(
          events: statsEvents,
          memberId: childC.id,
          workTitle: (workId) => '作品-$workId',
          allowsWork: (workId) => workId != 'w3',
          nowMs: statsStart,
          utcOffsetMinutes: 480,
        ),
        brightness: Brightness.dark,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('viewing-stats-page')), findsOneWidget);
    expect(find.text('作品-w3'), findsNothing);
    await _capture(tester, 'C-viewing-stats-wide', written);

    // 10. 成员个人备份预览：旧进度包文案与排除项。
    tester.view.physicalSize = const Size(390, 844);
    final preview = MemberBackupDocument.empty(childC.id, nowMs: 1).preview();
    await tester.pumpWidget(
      _app(
        FamilyMemberBackupPreviewPanel(
          preview: preview,
          importing: true,
          legacyProgressBundle: true,
          tv: false,
          onConfirm: () async => false,
        ),
        brightness: Brightness.dark,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('family-member-backup-preview')),
      findsOneWidget,
    );
    await _capture(tester, 'C-member-backup-legacy', written);

    if (Platform.environment['MISA_04C_SHOT_DIR'] != null &&
        Platform.environment['MISA_04C_SHOT_DIR']!.isNotEmpty) {
      expect(written, hasLength(10));
      for (final path in written) {
        expect(File(path).existsSync(), isTrue, reason: path);
      }
    }
  });
}

Future<bool> _neverConfirm(String memberId) async => false;

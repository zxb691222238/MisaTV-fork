// 家庭档案面板：宽窄布局、触控/键盘/TV、保存防重入与迟到结果丢弃。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/family_profiles/family_profiles.dart';

import 'family_test_support.dart';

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

  Widget panel({
    List<FamilyMember>? members,
    String activeId = 'a',
    bool hasGuardianPassword = true,
    bool tv = false,
    required RequestRecorder recorder,
  }) {
    final list = members ?? <FamilyMember>[adultA, adultB];
    return FamilyProfilesPanel(
      members: list,
      activeId: activeId,
      deviceLimits: familyLimits(),
      hasGuardianPassword: hasGuardianPassword,
      tv: tv,
      onRequest: recorder.onRequest,
    );
  }

  Finder inSummary(String text) => find.descendant(
    of: find.byKey(const Key('family-active-summary')),
    matching: find.text(text),
  );

  testWidgets('宽窗渲染当前档案、成员列表与个人数据说明', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder();
    await tester.pumpWidget(
      familyHost(
        panel(members: <FamilyMember>[adultA, childC], recorder: recorder),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('family-panel-wide')), findsOneWidget);
    expect(find.byKey(const Key('family-active-summary')), findsOneWidget);
    expect(inSummary('爸爸'), findsOneWidget);
    expect(inSummary('当前'), findsOneWidget);
    expect(find.byKey(const Key('family-member-a')), findsOneWidget);
    expect(find.byKey(const Key('family-member-c')), findsOneWidget);
    expect(find.byKey(const Key('family-create')), findsOneWidget);
    expect(find.byKey(const Key('family-export')), findsOneWidget);
    expect(find.byKey(const Key('family-import')), findsOneWidget);
    expect(find.textContaining('设备订阅、网盘账号和下载文件的访问须另外授权'), findsOneWidget);
    expect(
      find.byKey(const Key('family-panel-password-warning')),
      findsNothing,
    );
  });

  testWidgets('窄屏使用单列布局', (tester) async {
    useScreen(tester, const Size(390, 844));
    final recorder = RequestRecorder();
    await tester.pumpWidget(
      familyHost(
        panel(members: <FamilyMember>[adultA, childC], recorder: recorder),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('family-panel-narrow')), findsOneWidget);
    expect(find.byKey(const Key('family-panel-wide')), findsNothing);
    expect(find.byKey(const Key('family-create')), findsOneWidget);
  });

  testWidgets('同名成员按 id 与附加标识区分', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final twinA = familyMember(
      id: 'c1aaa',
      name: '小明',
      child: true,
      maxRating: 12,
      allowSearch: false,
      allowDownloads: false,
    );
    final twinB = familyMember(
      id: 'c2bbb',
      name: '小明',
      child: true,
      maxRating: 6,
      allowSearch: false,
      allowDownloads: false,
    );
    final recorder = RequestRecorder();
    await tester.pumpWidget(
      familyHost(
        panel(
          members: <FamilyMember>[adultA, twinA, twinB],
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('小明'), findsNWidgets(2));
    expect(find.text('#1aaa'), findsOneWidget);
    expect(find.text('#2bbb'), findsOneWidget);
    expect(find.byKey(const Key('family-member-c1aaa')), findsOneWidget);
    expect(find.byKey(const Key('family-member-c2bbb')), findsOneWidget);
  });

  testWidgets('点击其他档案发起一次切换请求，当前成员由宿主决定', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder();
    await tester.pumpWidget(
      familyHost(
        panel(members: <FamilyMember>[adultA, adultB], recorder: recorder),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-member-b')));
    await tester.pumpAndSettle();

    expect(recorder.calls, hasLength(1));
    expect(recorder.calls.single.action, FamilyAction.switchMember);
    expect(recorder.calls.single.target.id, 'b');
    // 面板不自行切换：宿主未刷新前仍显示原活动档案。
    expect(inSummary('爸爸'), findsOneWidget);
    expect(inSummary('妈妈'), findsNothing);
  });

  testWidgets('切换失败显示提示且当前成员不变', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder(defaultResult: false);
    await tester.pumpWidget(
      familyHost(
        panel(members: <FamilyMember>[adultA, adultB], recorder: recorder),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-member-b')));
    await tester.pumpAndSettle();

    expect(find.text('未切换：已取消或未通过家长验证。'), findsOneWidget);
    expect(inSummary('爸爸'), findsOneWidget);
    expect(recorder.actions, <FamilyAction>[FamilyAction.switchMember]);
  });

  testWidgets('切换进行中防重复提交', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder();
    final completer = Completer<bool>();
    recorder.handler = (action, target) => completer.future;
    await tester.pumpWidget(
      familyHost(
        panel(members: <FamilyMember>[adultA, adultB], recorder: recorder),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-member-b')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('family-member-b')));
    await tester.pump();
    expect(recorder.calls, hasLength(1));

    completer.complete(false);
    await tester.pump();
    expect(find.text('未切换：已取消或未通过家长验证。'), findsOneWidget);
  });

  testWidgets('宿主回调异常按失败处理且不改变当前成员', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder();
    recorder.handler = (action, target) async {
      throw StateError('verification exploded');
    };
    await tester.pumpWidget(
      familyHost(
        panel(members: <FamilyMember>[adultA, adultB], recorder: recorder),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-member-b')));
    await tester.pumpAndSettle();

    expect(find.text('未切换：已取消或未通过家长验证。'), findsOneWidget);
    expect(inSummary('爸爸'), findsOneWidget);
    expect(recorder.calls, hasLength(1));
  });

  testWidgets('验证期间活动成员变化丢弃迟到结果', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder();
    final completer = Completer<bool>();
    recorder.handler = (action, target) => completer.future;
    await tester.pumpWidget(
      familyHost(
        panel(members: <FamilyMember>[adultA, adultB], recorder: recorder),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-member-b')));
    await tester.pump();
    expect(recorder.calls, hasLength(1));

    // 宿主在验证期间把活动档案改成 b（例如另一入口完成切换）。
    await tester.pumpWidget(
      familyHost(
        panel(
          members: <FamilyMember>[adultA, adultB],
          activeId: 'b',
          recorder: recorder,
        ),
      ),
    );
    await tester.pump();
    expect(inSummary('妈妈'), findsOneWidget);

    completer.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('未切换：已取消或未通过家长验证。'), findsNothing);
    expect(find.byKey(const Key('family-panel-notice')), findsNothing);
    expect(inSummary('妈妈'), findsOneWidget);
  });

  testWidgets('新建档案提交空 id、非默认身份和所选限制', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder();
    await tester.pumpWidget(
      familyHost(panel(members: <FamilyMember>[adultA], recorder: recorder)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-create')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-editor')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('family-editor-name')), '宝宝');
    await tester.ensureVisible(find.byKey(const Key('family-editor-child')));
    await tester.tap(find.byKey(const Key('family-editor-child')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const Key('family-editor-rating-16')),
    );
    await tester.tap(find.byKey(const Key('family-editor-rating-16')));
    await tester.ensureVisible(find.byKey(const Key('family-editor-search')));
    await tester.tap(find.byKey(const Key('family-editor-search')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-editor-save')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('family-editor')), findsNothing);
    expect(recorder.calls, hasLength(1));
    final call = recorder.calls.single;
    expect(call.action, FamilyAction.create);
    expect(call.target.id, isEmpty);
    expect(call.target.isDefault, isFalse);
    expect(call.target.name, '宝宝');
    expect(call.target.child, isTrue);
    expect(call.target.maxRating, 16);
    expect(call.target.allowSearch, isTrue);
    expect(call.target.allowDownloads, isFalse);
    expect(find.text('已保存新档案「宝宝」。'), findsOneWidget);
  });

  testWidgets('编辑保留稳定 id 与默认身份', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder();
    await tester.pumpWidget(
      familyHost(panel(members: <FamilyMember>[adultA], recorder: recorder)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-edit-a')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('family-editor-name')),
      '爸爸（新）',
    );
    await tester.tap(find.byKey(const Key('family-editor-save')));
    await tester.pumpAndSettle();

    final call = recorder.calls.single;
    expect(call.action, FamilyAction.edit);
    expect(call.target.id, 'a');
    expect(call.target.isDefault, isTrue);
    expect(call.target.name, '爸爸（新）');
    expect(call.target.avatarKey, familyDefaultAvatarKey);
  });

  testWidgets('取消编辑不发起请求也不改变当前成员', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder();
    await tester.pumpWidget(
      familyHost(panel(members: <FamilyMember>[adultA], recorder: recorder)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-edit-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('family-editor-cancel')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('family-editor')), findsNothing);
    expect(recorder.calls, isEmpty);
    expect(inSummary('爸爸'), findsOneWidget);
  });

  testWidgets('系统返回关闭编辑框且不发起请求，保存中返回被拦截', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder();
    await tester.pumpWidget(
      familyHost(panel(members: <FamilyMember>[adultA], recorder: recorder)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-edit-a')));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-editor')), findsNothing);
    expect(recorder.calls, isEmpty);

    final completer = Completer<bool>();
    recorder.handler = (action, target) => completer.future;
    await tester.tap(find.byKey(const Key('family-edit-a')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('family-editor-name')),
      '爸爸（新）',
    );
    await tester.tap(find.byKey(const Key('family-editor-save')));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byKey(const Key('family-editor')), findsOneWidget);

    completer.complete(false);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-editor')), findsOneWidget);
    expect(find.text('未保存：已取消或未通过家长验证，档案未改变。'), findsOneWidget);
  });

  testWidgets('保存被拒绝时保留对话框与草稿', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder(defaultResult: false);
    await tester.pumpWidget(
      familyHost(panel(members: <FamilyMember>[adultA], recorder: recorder)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('family-editor-name')), '宝宝');
    await tester.tap(find.byKey(const Key('family-editor-save')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('family-editor')), findsOneWidget);
    expect(find.text('未保存：已取消或未通过家长验证，档案未改变。'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('family-editor-name')))
          .controller
          ?.text,
      '宝宝',
    );
    expect(find.textContaining('已保存新档案'), findsNothing);
  });

  testWidgets('保存中防重入且成功后关闭对话框', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder();
    final completer = Completer<bool>();
    recorder.handler = (action, target) => completer.future;
    await tester.pumpWidget(
      familyHost(panel(members: <FamilyMember>[adultA], recorder: recorder)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('family-editor-name')), '宝宝');
    await tester.tap(find.byKey(const Key('family-editor-save')));
    await tester.pump();
    expect(recorder.calls, hasLength(1));
    expect(find.byType(CircularProgressIndicator), findsWidgets);

    await tester.tap(find.byKey(const Key('family-editor-save')));
    await tester.pump();
    expect(recorder.calls, hasLength(1));

    completer.complete(true);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-editor')), findsNothing);
    expect(find.text('已保存新档案「宝宝」。'), findsOneWidget);
  });

  testWidgets('保存期间宿主刷新时丢弃迟到成功结果', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder();
    final completer = Completer<bool>();
    recorder.handler = (action, target) => completer.future;
    await tester.pumpWidget(
      familyHost(
        panel(members: <FamilyMember>[adultA, adultB], recorder: recorder),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('family-editor-name')), '宝宝');
    await tester.tap(find.byKey(const Key('family-editor-save')));
    await tester.pump();

    await tester.pumpWidget(
      familyHost(
        panel(
          members: <FamilyMember>[adultA, adultB],
          activeId: 'b',
          recorder: recorder,
        ),
      ),
    );
    await tester.pump();
    completer.complete(true);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('family-editor')), findsNothing);
    expect(find.textContaining('已保存新档案'), findsNothing);
    expect(find.byKey(const Key('family-panel-notice')), findsNothing);
  });

  testWidgets('儿童档案禁用创建、编辑与导入入口，仍可发起切换', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder(defaultResult: false);
    await tester.pumpWidget(
      familyHost(
        panel(
          members: <FamilyMember>[adultA, childC],
          activeId: 'c',
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final createButton = tester.widget<FilledButton>(
      find.byKey(const Key('family-create')),
    );
    final importButton = tester.widget<OutlinedButton>(
      find.byKey(const Key('family-import')),
    );
    expect(createButton.onPressed, isNull);
    expect(importButton.onPressed, isNull);
    expect(find.byKey(const Key('family-edit-a')), findsNothing);
    expect(find.byKey(const Key('family-edit-c')), findsNothing);
    expect(find.byKey(const Key('family-export')), findsOneWidget);
    expect(find.textContaining('儿童档案不能创建、编辑或导入档案'), findsOneWidget);
    expect(inSummary('小明'), findsOneWidget);

    // 切换到成人档案：请求交给宿主；失败模拟家长验证取消。
    await tester.tap(find.byKey(const Key('family-member-a')));
    await tester.pumpAndSettle();
    expect(recorder.calls.single.action, FamilyAction.switchMember);
    expect(recorder.calls.single.target.id, 'a');
    expect(find.text('未切换：已取消或未通过家长验证。'), findsOneWidget);
    expect(inSummary('小明'), findsOneWidget);
  });

  testWidgets('未设置家长密码时提示保护，但不阻断离开儿童档案', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder(defaultResult: false);
    await tester.pumpWidget(
      familyHost(
        panel(
          members: <FamilyMember>[adultA, childC],
          activeId: 'c',
          hasGuardianPassword: false,
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('family-panel-password-warning')),
      findsOneWidget,
    );
    expect(find.textContaining('尚未设置家长保护密码'), findsOneWidget);
    expect(find.textContaining('避免无法离开儿童档案'), findsOneWidget);
    await tester.tap(find.byKey(const Key('family-member-a')));
    await tester.pumpAndSettle();
    expect(recorder.calls, hasLength(1));
    expect(inSummary('小明'), findsOneWidget);
  });

  testWidgets('当前档案无效或标识重复时停用操作', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final recorder = RequestRecorder();
    await tester.pumpWidget(
      familyHost(
        panel(
          members: <FamilyMember>[adultA, adultB],
          activeId: 'missing',
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-panel-error')), findsOneWidget);
    expect(find.textContaining('当前档案无效'), findsOneWidget);
    expect(find.byKey(const Key('family-create')), findsNothing);

    await tester.pumpWidget(
      familyHost(
        panel(
          members: <FamilyMember>[
            adultA,
            familyMember(id: 'a', name: '重复标识'),
          ],
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-panel-error')), findsOneWidget);
    expect(find.textContaining('重复的档案标识'), findsOneWidget);
    expect(find.byKey(const Key('family-create')), findsNothing);
  });

  testWidgets('TV 模式默认聚焦第一个可切换档案，回车即切换', (tester) async {
    useScreen(tester, const Size(1920, 1080));
    final recorder = RequestRecorder();
    await tester.pumpWidget(
      familyHost(
        panel(
          members: <FamilyMember>[adultA, adultB],
          tv: true,
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('family-panel-wide')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(recorder.calls, hasLength(1));
    expect(recorder.calls.single.action, FamilyAction.switchMember);
    expect(recorder.calls.single.target.id, 'b');
  });

  testWidgets('TV 键盘可从档案行移动到编辑按钮', (tester) async {
    useScreen(tester, const Size(1920, 1080));
    final recorder = RequestRecorder();
    await tester.pumpWidget(
      familyHost(
        panel(
          members: <FamilyMember>[adultA, adultB],
          tv: true,
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认焦点在 b 的档案行；向右应落到同一行的编辑按钮。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('family-editor')), findsOneWidget);
    expect(recorder.calls, isEmpty);
  });
}

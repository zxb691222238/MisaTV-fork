// 备份档案选择：导出成员、导入可信标识、旧包与阻断原因。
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

  Widget picker({
    List<FamilyMember>? members,
    bool importing = false,
    String? sourceMemberId,
    bool legacy = false,
    bool tv = false,
    required Future<bool> Function(String memberId) onConfirm,
  }) {
    return FamilyBackupPicker(
      members: members ?? <FamilyMember>[adultA, adultB],
      importing: importing,
      sourceMemberId: sourceMemberId,
      legacy: legacy,
      tv: tv,
      onConfirm: onConfirm,
    );
  }

  FilledButton confirmButton(WidgetTester tester) => tester
      .widget<FilledButton>(find.byKey(const Key('family-backup-confirm')));

  testWidgets('导出默认选中来源成员并可确认一次', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final calls = <String>[];
    await tester.pumpWidget(
      familyHost(
        picker(
          sourceMemberId: 'b',
          onConfirm: (memberId) async {
            calls.add(memberId);
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(confirmButton(tester).onPressed, isNotNull);
    await tester.tap(find.byKey(const Key('family-backup-confirm')));
    await tester.pumpAndSettle();

    expect(calls, <String>['b']);
    expect(find.text('已提交给主程序；导出结果以主程序写入为准。'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('family-backup-status')),
        matching: find.textContaining('完成'),
      ),
      findsNothing,
    );
  });

  testWidgets('导出可改选其他成员', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final calls = <String>[];
    await tester.pumpWidget(
      familyHost(
        picker(
          sourceMemberId: 'b',
          onConfirm: (memberId) async {
            calls.add(memberId);
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-backup-member-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('family-backup-confirm')));
    await tester.pumpAndSettle();

    expect(calls, <String>['a']);
  });

  testWidgets('导出失败显示未导出且不声称完成', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final calls = <String>[];
    await tester.pumpWidget(
      familyHost(
        picker(
          sourceMemberId: 'b',
          onConfirm: (memberId) async {
            calls.add(memberId);
            return false;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-backup-confirm')));
    await tester.pumpAndSettle();

    expect(calls, <String>['b']);
    expect(find.text('未导出：已取消或未通过校验。'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('family-backup-status')),
        matching: find.textContaining('完成'),
      ),
      findsNothing,
    );
  });

  testWidgets('确认进行中防重复提交', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final calls = <String>[];
    final completer = Completer<bool>();
    await tester.pumpWidget(
      familyHost(
        picker(
          sourceMemberId: 'b',
          onConfirm: (memberId) {
            calls.add(memberId);
            return completer.future;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('family-backup-confirm')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('family-backup-confirm')));
    await tester.pump();
    expect(calls, <String>['b']);

    completer.complete(false);
    await tester.pumpAndSettle();
    expect(find.text('未导出：已取消或未通过校验。'), findsOneWidget);
  });

  testWidgets('导入已配对备份锁定来源成员，其他成员不可选', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final calls = <String>[];
    await tester.pumpWidget(
      familyHost(
        picker(
          importing: true,
          sourceMemberId: 'b',
          onConfirm: (memberId) async {
            calls.add(memberId);
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('备份来源为其他档案，不能作为恢复目标'), findsOneWidget);
    await tester.tap(find.byKey(const Key('family-backup-member-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('family-backup-confirm')));
    await tester.pumpAndSettle();

    expect(calls, <String>['b']);
  });

  testWidgets('导入未知成员备份时阻止并说明原因', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final calls = <String>[];
    await tester.pumpWidget(
      familyHost(
        picker(
          importing: true,
          sourceMemberId: 'ghost',
          onConfirm: (memberId) async {
            calls.add(memberId);
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('family-backup-blocked')), findsOneWidget);
    expect(find.textContaining('未知档案'), findsOneWidget);
    expect(confirmButton(tester).onPressed, isNull);
    await tester.tap(find.byKey(const Key('family-backup-member-a')));
    await tester.pumpAndSettle();
    expect(confirmButton(tester).onPressed, isNull);
    expect(calls, isEmpty);
  });

  testWidgets('导入未配对备份时阻止', (tester) async {
    useScreen(tester, const Size(1280, 800));
    await tester.pumpWidget(
      familyHost(picker(importing: true, onConfirm: (memberId) async => true)),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('family-backup-blocked')), findsOneWidget);
    expect(find.textContaining('未配对'), findsOneWidget);
    expect(confirmButton(tester).onPressed, isNull);
  });

  testWidgets('旧版备份只显示默认档案且必须明确选择', (tester) async {
    useScreen(tester, const Size(390, 844));
    final calls = <String>[];
    await tester.pumpWidget(
      familyHost(
        picker(
          members: <FamilyMember>[adultA, adultB, childC],
          importing: true,
          legacy: true,
          onConfirm: (memberId) async {
            calls.add(memberId);
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('旧版备份没有档案标识'), findsOneWidget);
    expect(find.byKey(const Key('family-backup-member-a')), findsOneWidget);
    expect(find.byKey(const Key('family-backup-member-b')), findsNothing);
    expect(find.byKey(const Key('family-backup-member-c')), findsNothing);
    expect(confirmButton(tester).onPressed, isNull);

    await tester.ensureVisible(find.byKey(const Key('family-backup-confirm')));
    await tester.tap(find.byKey(const Key('family-backup-member-a')));
    await tester.pumpAndSettle();
    expect(confirmButton(tester).onPressed, isNotNull);
    await tester.tap(find.byKey(const Key('family-backup-confirm')));
    await tester.pumpAndSettle();

    expect(calls, <String>['a']);
    expect(find.text('已提交给主程序；恢复结果以主程序校验与写入为准。'), findsOneWidget);
  });

  testWidgets('旧版备份在当前无默认档案时阻止', (tester) async {
    useScreen(tester, const Size(1280, 800));
    await tester.pumpWidget(
      familyHost(
        picker(
          members: <FamilyMember>[adultB],
          importing: true,
          legacy: true,
          onConfirm: (memberId) async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('family-backup-blocked')), findsOneWidget);
    expect(find.textContaining('没有默认档案'), findsOneWidget);
    expect(confirmButton(tester).onPressed, isNull);
  });

  testWidgets('没有可用档案时阻止', (tester) async {
    useScreen(tester, const Size(1280, 800));
    await tester.pumpWidget(
      familyHost(
        picker(
          members: const <FamilyMember>[],
          importing: true,
          sourceMemberId: 'a',
          onConfirm: (memberId) async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('family-backup-blocked')), findsOneWidget);
    expect(find.textContaining('没有可用档案'), findsOneWidget);
    expect(confirmButton(tester).onPressed, isNull);
  });

  testWidgets('TV 键盘选择成员并确认', (tester) async {
    useScreen(tester, const Size(1920, 1080));
    final calls = <String>[];
    await tester.pumpWidget(
      familyHost(
        picker(
          members: <FamilyMember>[adultA],
          tv: true,
          onConfirm: (memberId) async {
            calls.add(memberId);
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认焦点在第一个可选成员；回车选中，Tab 到确认按钮。
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(calls, <String>['a']);
  });

  testWidgets('宿主刷新后丢弃迟到的备份确认结果', (tester) async {
    useScreen(tester, const Size(1280, 800));
    final calls = <String>[];
    final completer = Completer<bool>();
    await tester.pumpWidget(
      familyHost(
        picker(
          sourceMemberId: 'b',
          onConfirm: (memberId) {
            calls.add(memberId);
            return completer.future;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('family-backup-confirm')));
    await tester.pump();

    await tester.pumpWidget(
      familyHost(
        picker(
          sourceMemberId: 'a',
          onConfirm: (memberId) {
            calls.add(memberId);
            return completer.future;
          },
        ),
      ),
    );
    await tester.pump();
    completer.complete(true);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('family-backup-status')), findsNothing);
    expect(find.textContaining('已提交给主程序'), findsNothing);
  });
}

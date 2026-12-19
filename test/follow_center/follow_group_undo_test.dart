/// MISA-04-02 (B3) widget tests: group create/rename/delete/move and batch
/// status changes can be undone; failed undo rolls back and keeps state.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';

import 'follow_harness.dart';

Future<void> _enterField(WidgetTester tester, String key, String text) async {
  final field = find.descendant(
    of: find.byKey(ValueKey<String>(key)),
    matching: find.byType(EditableText),
  );
  await tester.tap(field);
  await tester.pump();
  await tester.enterText(field, text);
  await tester.pump();
}

FollowWork _work(String id, {String title = '连载剧'}) => followWork(
  id: id,
  title: title,
  ended: false,
  episodes: <FollowEpisode>[
    ep(id: '${id}_e1', order: 1, watched: true),
    ep(id: '${id}_e2', order: 2, watched: null),
  ],
);

void main() {
  setUpAll(loadFollowTestFonts);

  testWidgets('create group undo removes it; rename undo restores old name', (
    tester,
  ) async {
    final host = FollowHost(scope: 's', works: <FollowWork>[_work('w1')]);
    await pumpFollowCenter(tester, host);

    await tester.tap(find.byKey(const ValueKey<String>('follow-new-group')));
    await tester.pump();
    await _enterField(tester, 'follow-group-input', '周末');
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-group-confirm')),
    );
    await tester.pump();
    await tester.pump();
    expect(host.book.groups.map((g) => g.name), <String>['周末']);
    expect(find.text('已保存 · 已创建分组「周末」'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('follow-undo')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('follow-undo')));
    await tester.pump();
    await tester.pump();
    expect(host.book.groups, isEmpty);
    expect(find.text('已撤销'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('follow-undo')), findsNothing);

    // Create again and rename, then undo the rename.
    await tester.tap(find.byKey(const ValueKey<String>('follow-new-group')));
    await tester.pump();
    await _enterField(tester, 'follow-group-input', '周末');
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-group-confirm')),
    );
    await tester.pump();
    await tester.pump();
    final groupId = host.book.groups.single.id;
    await tester.tap(
      find.byKey(ValueKey<String>('follow-category-group-$groupId')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('follow-group-rename')));
    await tester.pump();
    await _enterField(tester, 'follow-group-input', '周末追');
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-group-confirm')),
    );
    await tester.pump();
    await tester.pump();
    expect(host.book.groupById(groupId)?.name, '周末追');
    expect(find.text('已保存 · 已重命名分组为「周末追」'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('follow-undo')));
    await tester.pump();
    await tester.pump();
    expect(host.book.groupById(groupId)?.name, '周末');
    expect(find.text('已撤销'), findsOneWidget);
  });

  testWidgets('delete group undo restores group, members and history', (
    tester,
  ) async {
    final book = FollowBook.empty()
        .createGroup(id: 'g1', name: '周末', at: 100)
        .setWorkGroup('w1', 'g1', at: 110)
        .setWorkStatus('w1', FollowStatus.watching, at: 120)
        .updateBaseline('w1', <String>{'w1_e1'}, at: 130);
    final host = FollowHost(
      scope: 's',
      works: <FollowWork>[_work('w1')],
      book: book,
    );
    await pumpFollowCenter(tester, host);
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-category-group-g1')),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey<String>('follow-group-delete')));
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-delete-confirm')),
    );
    await tester.pump();
    await tester.pump();
    expect(host.book.groupById('g1'), isNull);
    expect(host.book.groupIdFor('w1'), isNull);
    expect(host.book.explicitStatusFor('w1'), FollowStatus.watching);
    expect(host.book.hasBaseline('w1'), isTrue);
    expect(find.text('已保存 · 已删除分组「周末」'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('follow-undo')));
    await tester.pump();
    await tester.pump();
    expect(host.book.groupById('g1')?.name, '周末');
    expect(host.book.groupIdFor('w1'), 'g1');
    expect(host.book.explicitStatusFor('w1'), FollowStatus.watching);
    expect(host.book.hasBaseline('w1'), isTrue);
    expect(find.text('已撤销'), findsOneWidget);
    expect(find.text('周末 1'), findsOneWidget);
  });

  testWidgets('moving a work to a group can be undone', (tester) async {
    final book = FollowBook.empty()
        .createGroup(id: 'g1', name: '周末', at: 100)
        .createGroup(id: 'g2', name: '待看', at: 200)
        .setWorkGroup('w1', 'g1', at: 110);
    final host = FollowHost(
      scope: 's',
      works: <FollowWork>[_work('w1')],
      book: book,
    );
    await pumpFollowCenter(tester, host);
    await tester.tap(find.byKey(const ValueKey<String>('follow-move-w1')));
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-move-group-g2')),
    );
    await tester.pump();
    await tester.pump();
    expect(host.book.groupIdFor('w1'), 'g2');
    expect(find.text('已保存 · 已移动 1 部作品的分组'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('follow-undo')));
    await tester.pump();
    await tester.pump();
    expect(host.book.groupIdFor('w1'), 'g1');
    expect(find.text('已撤销'), findsOneWidget);
  });

  testWidgets('batch status move can be undone to previous explicit statuses', (
    tester,
  ) async {
    final book = FollowBook.empty()
        .setWorkStatus('w1', FollowStatus.wantToWatch, at: 100)
        .createGroup(id: 'g1', name: '周末', at: 100)
        .setWorkGroup('w1', 'g1', at: 110);
    final host = FollowHost(
      scope: 's',
      works: <FollowWork>[
        _work('w1'),
        _work('w2', title: '乙剧'),
      ],
      book: book,
    );
    await pumpFollowCenter(tester, host);
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-multiselect-toggle')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('follow-card-w1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('follow-card-w2')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('follow-batch-move')));
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-move-status-completed')),
    );
    await tester.pump();
    await tester.pump();
    expect(host.book.explicitStatusFor('w1'), FollowStatus.completed);
    expect(host.book.explicitStatusFor('w2'), FollowStatus.completed);
    expect(find.text('已保存 · 已更新 2 部作品的状态'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('follow-undo')));
    await tester.pump();
    await tester.pump();
    expect(host.book.explicitStatusFor('w1'), FollowStatus.wantToWatch);
    expect(host.book.explicitStatusFor('w2'), isNull);
    expect(find.text('已撤销'), findsOneWidget);
  });

  testWidgets('failed undo rolls back and never claims success', (
    tester,
  ) async {
    final book = FollowBook.empty()
        .createGroup(id: 'g1', name: '周末', at: 100)
        .setWorkGroup('w1', 'g1', at: 110);
    final host = FollowHost(
      scope: 's',
      works: <FollowWork>[_work('w1')],
      book: book,
    );
    await pumpFollowCenter(tester, host);
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-category-group-g1')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('follow-group-delete')));
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('follow-delete-confirm')),
    );
    await tester.pump();
    await tester.pump();
    expect(host.book.groupById('g1'), isNull);

    host.saveResult = false;
    await tester.tap(find.byKey(const ValueKey<String>('follow-undo')));
    await tester.pump();
    await tester.pump();
    expect(host.book.groupById('g1'), isNull);
    expect(find.text('保存失败，已恢复原状态'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('follow-undo')), findsNothing);
  });
}

// 跨源关联决定持久化：按成员（LocalStore 作用域键）+ 订阅（profile）隔离。
// - 人工拒绝优先：自动建议不能覆盖 rejected / 已人工决定的记录；
// - 拆分保留原始目标键；
// - 撤销栈有界并随决定一起落盘；
// - 无痕会话不写入任何持久化输出。
import 'dart:convert';

import '../../models/viewer_identity.dart';
import '../local_store.dart';
import 'episode_matcher.dart';

class AssociationDecision {
  const AssociationDecision({
    required this.id,
    required this.memberKey,
    required this.subscriptionKey,
    required this.canonicalKey,
    required this.pairKey,
    required this.siteKey,
    required this.flag,
    required this.episodeName,
    required this.state,
    required this.decidedBy,
    required this.updatedAtMs,
    this.sourceTitle = '',
    this.sourceSiteKey = '',
    this.sourceFlag = '',
    this.sourceEpisodeName = '',
    this.originalTargetKey,
  });

  final String id;
  final String memberKey;
  final String subscriptionKey;
  final String canonicalKey;
  final String pairKey;
  final String siteKey;
  final String flag;
  final String episodeName;
  final String sourceTitle;
  final String sourceSiteKey;
  final String sourceFlag;
  final String sourceEpisodeName;
  final AssociationState state;
  final AssociationEvidence decidedBy;
  final int updatedAtMs;
  final String? originalTargetKey;

  AssociationDecision copyWith({
    AssociationState? state,
    AssociationEvidence? decidedBy,
    int? updatedAtMs,
    String? originalTargetKey,
  }) => AssociationDecision(
    id: id,
    memberKey: memberKey,
    subscriptionKey: subscriptionKey,
    canonicalKey: canonicalKey,
    pairKey: pairKey,
    siteKey: siteKey,
    flag: flag,
    episodeName: episodeName,
    sourceTitle: sourceTitle,
    sourceSiteKey: sourceSiteKey,
    sourceFlag: sourceFlag,
    sourceEpisodeName: sourceEpisodeName,
    state: state ?? this.state,
    decidedBy: decidedBy ?? this.decidedBy,
    updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    originalTargetKey: originalTargetKey ?? this.originalTargetKey,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'memberKey': memberKey,
    'subscriptionKey': subscriptionKey,
    'canonicalKey': canonicalKey,
    'pairKey': pairKey,
    'siteKey': siteKey,
    'flag': flag,
    'episodeName': episodeName,
    'sourceTitle': sourceTitle,
    'sourceSiteKey': sourceSiteKey,
    'sourceFlag': sourceFlag,
    'sourceEpisodeName': sourceEpisodeName,
    'state': state.name,
    'decidedBy': decidedBy.name,
    'updatedAtMs': updatedAtMs,
    if (originalTargetKey != null) 'originalTargetKey': originalTargetKey,
    'localOnly': true,
    'containsAddress': false,
  };

  static AssociationDecision? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final id = map['id'];
    final member = map['memberKey'];
    final pairKey = map['pairKey'];
    if (id is! String || id.isEmpty) return null;
    if (member is! String || member.isEmpty) return null;
    if (pairKey is! String || pairKey.isEmpty) return null;
    final state = AssociationState.values.firstWhere(
      (e) => e.name == map['state'],
      orElse: () => AssociationState.candidate,
    );
    final evidence = AssociationEvidence.values.firstWhere(
      (e) => e.name == map['decidedBy'],
      orElse: () => AssociationEvidence.weakEvidence,
    );
    return AssociationDecision(
      id: id,
      memberKey: member,
      subscriptionKey: (map['subscriptionKey'] ?? 'profile').toString(),
      canonicalKey: (map['canonicalKey'] ?? '').toString(),
      pairKey: pairKey,
      siteKey: (map['siteKey'] ?? '').toString(),
      flag: (map['flag'] ?? '').toString(),
      episodeName: (map['episodeName'] ?? '').toString(),
      sourceTitle: (map['sourceTitle'] ?? '').toString(),
      sourceSiteKey: (map['sourceSiteKey'] ?? '').toString(),
      sourceFlag: (map['sourceFlag'] ?? '').toString(),
      sourceEpisodeName: (map['sourceEpisodeName'] ?? '').toString(),
      state: state,
      decidedBy: evidence,
      updatedAtMs: (map['updatedAtMs'] as num?)?.toInt() ?? 0,
      originalTargetKey: map['originalTargetKey'] is String
          ? map['originalTargetKey'] as String
          : null,
    );
  }
}

class AssociationStoreData {
  const AssociationStoreData({
    this.decisions = const [],
    this.undoStack = const [],
  });

  final List<AssociationDecision> decisions;
  final List<List<AssociationDecision>> undoStack;
}

class AssociationStore {
  AssociationStore(this.store);
  final LocalStore store;

  static const int maxUndo = 20;

  AssociationStoreData loadSync() {
    final raw = store.readScopedString(LocalStore.kAssociations);
    if (raw == null || raw.isEmpty) return const AssociationStoreData();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const AssociationStoreData();
      final map = Map<String, dynamic>.from(decoded);
      final decisions = <AssociationDecision>[];
      final rawList = map['decisions'];
      if (rawList is List) {
        for (final item in rawList) {
          final d = AssociationDecision.tryFromJson(item);
          if (d != null) decisions.add(d);
        }
      }
      final undo = <List<AssociationDecision>>[];
      final rawUndo = map['undo'];
      if (rawUndo is List) {
        for (final frame in rawUndo) {
          if (frame is! List) continue;
          final items = <AssociationDecision>[];
          for (final item in frame) {
            final d = AssociationDecision.tryFromJson(item);
            if (d != null) items.add(d);
          }
          undo.add(items);
        }
      }
      return AssociationStoreData(decisions: decisions, undoStack: undo);
    } catch (_) {
      return const AssociationStoreData();
    }
  }

  Future<bool> _save(AssociationStoreData data) async {
    if (data.decisions.isEmpty && data.undoStack.isEmpty) {
      return store.writeScopedString(LocalStore.kAssociations, '{}');
    }
    return store.writeScopedString(
      LocalStore.kAssociations,
      jsonEncode({
        'version': 1,
        'decisions': data.decisions.map((e) => e.toJson()).toList(),
        'undo': [
          for (final frame in data.undoStack.take(maxUndo))
            frame.map((e) => e.toJson()).toList(),
        ],
      }),
    );
  }

  /// 仅取当前成员 + 当前订阅的关联账本。
  AssociationBook bookFor({
    required String memberKey,
    required String subscriptionKey,
  }) {
    final book = AssociationBook();
    for (final d in loadSync().decisions) {
      if (d.memberKey != memberKey) continue;
      if (d.subscriptionKey != subscriptionKey) continue;
      book.record(memberKey: memberKey, pairKey: d.pairKey, state: d.state);
    }
    return book;
  }

  /// 人工决定（拒绝/拆分/确认）：推入撤销栈并落盘；无痕不持久化。
  Future<AssociationStoreData> humanDecision(
    AssociationDecision decision, {
    bool incognito = false,
  }) async {
    final current = loadSync();
    var next = decision.copyWith(
      decidedBy: AssociationEvidence.human,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (next.state == AssociationState.split &&
        next.originalTargetKey == null) {
      next = next.copyWith(originalTargetKey: next.pairKey);
    }
    if (incognito) {
      // 无痕：不落盘、不改写持久化决定。
      return current;
    }
    final decisions = List<AssociationDecision>.of(current.decisions);
    final idx = decisions.indexWhere((e) => e.id == next.id);
    if (idx >= 0) {
      decisions[idx] = next;
    } else {
      decisions.add(next);
    }
    final undo = [
      current.decisions,
      ...current.undoStack,
    ].take(maxUndo).toList();
    final data = AssociationStoreData(decisions: decisions, undoStack: undo);
    await _save(data);
    return data;
  }

  /// 自动建议：人工拒绝/拆分/已人工确认的记录不会被自动覆盖。
  Future<AssociationStoreData> applyAutomaticSuggestion(
    AssociationDecision suggestion, {
    bool incognito = false,
  }) async {
    final current = loadSync();
    if (incognito) return current;
    final idx = current.decisions.indexWhere((e) => e.id == suggestion.id);
    if (idx >= 0) {
      final existing = current.decisions[idx];
      if (existing.decidedBy == AssociationEvidence.human ||
          existing.state == AssociationState.rejected ||
          existing.state == AssociationState.split ||
          existing.state == AssociationState.confirmed) {
        return current;
      }
      // 可信元数据只能推进到候选。
      if (suggestion.decidedBy != AssociationEvidence.trustedMetadata ||
          suggestion.state != AssociationState.candidate) {
        return current;
      }
      final decisions = List<AssociationDecision>.of(current.decisions);
      decisions[idx] = existing.copyWith(
        state: AssociationState.candidate,
        decidedBy: AssociationEvidence.trustedMetadata,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      final data = AssociationStoreData(
        decisions: decisions,
        undoStack: current.undoStack,
      );
      await _save(data);
      return data;
    }
    if (suggestion.decidedBy != AssociationEvidence.trustedMetadata ||
        suggestion.state != AssociationState.candidate) {
      return current;
    }
    final decisions = [...current.decisions, suggestion];
    // 自动建议不是人工决定：不推入人工撤销栈，避免撤销一次把自动候选撤掉。
    final data = AssociationStoreData(
      decisions: decisions,
      undoStack: current.undoStack,
    );
    await _save(data);
    return data;
  }

  Future<AssociationStoreData> undo() async {
    final current = loadSync();
    if (current.undoStack.isEmpty) return current;
    final previous = current.undoStack.first;
    final data = AssociationStoreData(
      decisions: previous,
      undoStack: current.undoStack.skip(1).toList(),
    );
    await _save(data);
    return data;
  }
}

/// 规范作品键：含订阅上下文与片名/年份/类型，避免跨订阅聚合。
String canonicalWorkKey({
  required String subscriptionKey,
  required String name,
  required String year,
  required String type,
}) {
  String norm(String v) =>
      v.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');
  return '$subscriptionKey|${norm(name)}|${norm(year)}|${norm(type)}';
}

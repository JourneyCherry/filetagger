import 'dart:convert';

import 'package:drift/drift.dart';

import '../../domain/entities/file_node.dart';
import '../../domain/entities/folder_manage_mode.dart';
import '../../domain/entities/node_kind.dart';
import '../../domain/entities/tag_value_type.dart';
import '../../domain/repositories/file_node_repository.dart';
import '../../domain/usecases/folder_index_scope.dart';
import '../../domain/usecases/keyword_name.dart';
import '../../domain/usecases/move_tracker.dart';
import '../db/app_database.dart';
import '../fs/node_renamer.dart';

/// [FileNodeRepository]의 Drift 구현. 도메인 엔티티 ↔ 테이블 row를 매핑한다.
class DriftFileNodeRepository implements FileNodeRepository {
  DriftFileNodeRepository(this._db);

  final AppDatabase _db;

  @override
  Stream<List<FileNode>> watchAll() {
    final query = _db.select(_db.fileNodes)
      ..orderBy([(t) => OrderingTerm(expression: t.path)]);
    return query.watch().map((rows) => rows.map(_toEntity).toList());
  }

  @override
  Future<Map<String, FileNode>> indexByPath() async {
    // 디스크 노드만 담는다. 키워드는 스캐너가 볼 대상도, 외부 앱이 경로로 지목할
    // 대상도 아니며, 같은 이름의 파일과 경로 자리를 다투게 해서도 안 된다.
    final rows = await (_db.select(
      _db.fileNodes,
    )..where((t) => t.kind.equalsValue(NodeKind.keyword).not())).get();
    return {for (final r in rows) r.path: _toEntity(r)};
  }

  @override
  Future<void> applyPartialScan(List<FileNode> observed) async {
    if (observed.isEmpty) return;
    // upsert만 한다. 아직 스캔이 끝나지 않아 "이번 스캔에서 관측되지 않은 노드"를
    // 알 수 없으므로, 사라진 노드 판정은 여기서 절대 하지 않는다.
    final seenAt = DateTime.now();
    await _db.batch((batch) => _upsertNodes(batch, observed, seenAt));
  }

  /// 스캔이 내놓은 노드들을 경로 기준으로 upsert한다. 스캔 규모가 수천 건이라
  /// 문장을 하나씩 왕복시키지 않고 배치로 묶어 보낸다.
  void _upsertNodes(Batch batch, List<FileNode> nodes, DateTime seenAt) {
    for (final node in nodes) {
      final companion = _toCompanion(node, seenAt);
      batch.insert(
        _db.fileNodes,
        companion,
        onConflict: DoUpdate(
          (_) => companion,
          // 유일성이 (종류, 경로)이므로 충돌 대상도 둘을 함께 지목한다.
          target: [_db.fileNodes.kind, _db.fileNodes.path],
        ),
      );
    }
  }

  @override
  Future<void> applyScan(
    List<FileNode> scanned, {
    required FolderManageMode rootManageMode,
    required Set<String> priorPaths,
    required Set<String> unreadableDirs,
    required DateTime scanStartedAt,
  }) async {
    // 경로 기준 upsert 후 사라진 노드를 정리한다. 정리 전에 (1) 스캔이 못 읽은 폴더의
    // 서브트리를 판정에서 통째로 빼고, (2) 태그된 사라진 노드를 내용 시그니처로 새
    // 노드에 자동 재연결하고, (3) 그래도 태그가 남은 노드는 삭제 대신 "연결 끊김"으로
    // 보존한다. 단 (4) 더 이상 관리되지 않는(범위 밖) 서브트리의 노드는 연결 끊김
    // 이라도 보존하지 않고 제거.
    final seenAt = DateTime.now();
    await _db.transaction(() async {
      // 스캔 전 인덱스 스냅샷(이동 추적용). **키워드는 빼고 본다** — 스캐너가 결코
      // 내놓지 않는 노드라, 여기 섞이면 매 스캔마다 "사라진 노드"로 판정되어
      // 지워진다(태그가 없으면 보존 대상도 아니다).
      final before = await (_db.select(
        _db.fileNodes,
      )..where((t) => t.kind.equalsValue(NodeKind.keyword).not())).get();
      final scannedPaths = {for (final n in scanned) n.path};

      // 같은 경로로 다시 나타난 노드는 upsert가 missingSince를 지워 되살린다.
      await _db.batch((batch) => _upsertNodes(batch, scanned, seenAt));

      final disappeared = before
          .where((r) => !scannedPaths.contains(r.path))
          // **내 시작 뒤에 관측 도장이 찍힌 노드는 판정에서 뺀다.** 누군가(다른 스캔,
          // 중첩 흡수)가 나보다 나중에 그것을 보았다는 뜻이라, 내가 못 봤다는 것은
          // 그 노드에 대해 낡은 관측이다. 스냅샷 없이 겹치는 스캔들이 서로의 발견을
          // 지우지 않게 하는 자리다(`before`는 upsert 전에 읽으므로 내 도장은 섞이지
          // 않는다).
          .where((r) => r.lastSeenAt.isBefore(scanStartedAt))
          .toList();
      if (disappeared.isEmpty) return;

      // 스캔이 나열하지 못한 폴더의 서브트리(폴더 자신 포함)는 이번 스캔이 확인하지
      // 못한 자리다. "관측되지 않았다"가 사라졌다는 근거가 되지 못하므로 삭제·범위
      // 판정에서 통째로 빼고, 확인하지 못했음을 연결 끊김으로 **표시만** 한다 —
      // 태그 유무를 따지지 않는다. 인덱스에서 조용히 빠지면 사용자는 파일이 지워진
      // 것으로 읽는다.
      final unverified = <FileNodeRow>[];
      final judged = <FileNodeRow>[];
      for (final row in disappeared) {
        (isUnderUnreadableDir(row.path, unreadableDirs) ? unverified : judged)
            .add(row);
      }
      await _markMissing(unverified.map((r) => r.id).toList(), seenAt);
      if (judged.isEmpty) return;

      // 사라진 노드가 아직 인덱싱 범위 안인지(=부모 폴더가 직속 내용을 인덱싱하는지).
      // 범위 밖(부모가 불투명이 되었거나 함께 사라짐)이면 되살아나거나 재연결될 수
      // 없으므로 연결 끊김이라도 보존하지 않는다.
      final indexing = indexingFolderPaths(scanned, rootManageMode);
      bool inScope(FileNodeRow r) => indexing.contains(parentDirPath(r.path));

      // 새로 추가된 노드(이번 스캔에서 처음 본 경로). 이동 재연결의 짝 후보다.
      //
      // 기준은 지금 저장된 것이 아니라 **스캔 시작 시점의 경로**다 — 스캔 도중
      // applyPartialScan이 미리 반영한 노드는 이미 저장되어 있어, 지금 것만 보면
      // 새로 나타난 노드가 하나도 없는 것처럼 보인다(이동 재연결이 통째로 죽는다).
      final appeared = scanned
          .where((n) => !priorPaths.contains(n.path))
          .toList();

      // 이미 보존(연결 끊김) 중인 노드는 사용자가 재연결/제거하거나 파일이
      // 되돌아올 때까지 유지하되, 범위를 벗어난 것은 유지하지 않는다.
      final alreadyMissing = judged
          .where((r) => r.missingSince != null && inScope(r))
          .map((r) => r.id)
          .toSet();
      // 범위 안에서 새로 사라진 노드만 이동 재연결·보존 대상이다. 범위 밖으로
      // 밀려난 노드는 아래에서 그냥 제거된다.
      final newlyInScope = judged
          .where((r) => r.missingSince == null && inScope(r))
          .toList();

      // 새로 사라진 태그 노드를 내용 시그니처로 자동 재연결(옮긴 파일).
      if (appeared.isNotEmpty) {
        await _relinkMoves(newlyInScope, appeared);
      }

      // 자동 재연결 후에도 태그가 남은 노드는 삭제하지 않고 연결 끊김으로 보존한다.
      // **지운 것인지 옮긴 것인지를 앱이 대신 판단하지 않는다** — 조용히 지우면 되돌릴
      // 기회가 없고, 표식으로 남겨 두면 사용자가 재연결하거나 제거하면 된다. 태그가
      // 없는 노드는 잃을 것이 없으므로 그대로 정리한다.
      final newlyPreserved = await _taggedNodeIds(
        newlyInScope.map((r) => r.id).toList(),
      );
      await _markMissing(newlyPreserved.toList(), seenAt);

      final preserved = {...alreadyMissing, ...newlyPreserved};
      final toDelete = judged
          .map((r) => r.id)
          .where((id) => !preserved.contains(id))
          .toList();
      if (toDelete.isNotEmpty) {
        await (_db.delete(
          _db.fileNodes,
        )..where((t) => t.id.isIn(toDelete))).go();
      }
    });
  }

  /// 아직 표시가 없는 노드에만 연결 끊김 시각을 적는다. 이미 표시된 노드는 그대로
  /// 두어 **처음 끊긴 때**가 유지되게 한다(매 스캔마다 갱신하면 언제부터인지 잃는다).
  Future<void> _markMissing(List<int> nodeIds, DateTime seenAt) async {
    if (nodeIds.isEmpty) return;
    await (_db.update(_db.fileNodes)
          ..where((t) => t.id.isIn(nodeIds) & t.missingSince.isNull()))
        .write(FileNodesCompanion(missingSince: Value(seenAt)));
  }

  @override
  Future<void> reconnectNode({
    required int missingNodeId,
    required int targetNodeId,
  }) async {
    await _db.transaction(() async {
      // 보존 노드의 태그를 사용자가 고른 원본 노드로 옮기고 보존 노드는 정리.
      await (_db.update(_db.tagAssignments)
            ..where((t) => t.fileNodeId.equals(missingNodeId)))
          .write(TagAssignmentsCompanion(fileNodeId: Value(targetNodeId)));
      await _retargetLinks(missingNodeId, targetNodeId);
      await (_db.delete(
        _db.fileNodes,
      )..where((t) => t.id.equals(missingNodeId))).go();
    });
  }

  @override
  Future<void> renameNode({
    required String oldPath,
    required String newPath,
  }) async {
    // 인덱스 전체를 훑어 이름 변경에 영향받는 경로(자기 자신 + 폴더면 하위)를
    // 재기록한다. LIKE의 '_'/'%' 오매칭을 피하려 SQL 패턴 대신 순수 헬퍼로 가른다.
    // 키워드는 경로가 아니라 이름을 담아 디스크 rename과 무관하므로 제외한다(이름이
    // 우연히 같은 키워드가 파일을 따라 개명되면 안 된다).
    await _db.transaction(() async {
      final rows = await (_db.select(
        _db.fileNodes,
      )..where((t) => t.kind.equalsValue(NodeKind.keyword).not())).get();
      // 폴더를 개명하면 하위 전체가 바뀌므로 갱신을 배치로 묶어 한 번에 보낸다.
      await _db.batch((batch) {
        for (final row in rows) {
          final updated = rewriteRenamedPath(row.path, oldPath, newPath);
          if (updated == null || updated == row.path) continue;
          batch.update(
            _db.fileNodes,
            FileNodesCompanion(path: Value(updated)),
            where: (t) => t.id.equals(row.id),
          );
        }
      });
    });
  }

  @override
  Future<void> removeNode(int nodeId) async {
    // FK(onDelete cascade)로 태그 부여 기록도 함께 정리된다.
    await (_db.delete(_db.fileNodes)..where((t) => t.id.equals(nodeId))).go();
  }

  @override
  Future<void> removeNodes(List<int> nodeIds) async {
    if (nodeIds.isEmpty) return;
    // 문장 하나로 묶어 보낸다 — 여럿을 한 번에 지우는 것이 이 메서드의 존재 이유다.
    await (_db.delete(_db.fileNodes)..where((t) => t.id.isIn(nodeIds))).go();
  }

  @override
  Future<Map<String, FileNode>> keywordIndexByName() async {
    final rows = await (_db.select(
      _db.fileNodes,
    )..where((t) => t.kind.equalsValue(NodeKind.keyword))).get();
    return {for (final r in rows) r.path: _toEntity(r)};
  }

  @override
  Future<({FileNode? node, KeywordNameError? error})> createKeyword(
    String name,
  ) async {
    final normalized = normalizeKeywordName(name);
    final clean = normalized.name;
    if (clean == null) return (node: null, error: normalized.error);
    return _db.transaction(() async {
      if (await _keywordIdForName(clean) != null) {
        return (node: null, error: KeywordNameError.duplicate);
      }
      final row = await _db
          .into(_db.fileNodes)
          .insertReturning(
            FileNodesCompanion.insert(
              path: clean,
              kind: NodeKind.keyword,
              // 스캔이 관측하는 노드가 아니지만 컬럼이 값을 요구한다. 만든 시각을
              // 넣어 두면 정렬·진단에서 "언제 생긴 키워드인지"가 남는다.
              lastSeenAt: DateTime.now(),
            ),
          );
      return (node: _toEntity(row), error: null);
    });
  }

  @override
  Future<KeywordNameError?> renameKeyword({
    required int nodeId,
    required String name,
  }) async {
    final normalized = normalizeKeywordName(name);
    final clean = normalized.name;
    if (clean == null) return normalized.error;
    return _db.transaction(() async {
      final taken = await _keywordIdForName(clean);
      // 자기 자신과 같은 이름이면(대소문자·공백만 다듬은 경우) 중복이 아니다.
      if (taken != null && taken != nodeId) return KeywordNameError.duplicate;
      await (_db.update(_db.fileNodes)..where(
            (t) => t.id.equals(nodeId) & t.kind.equalsValue(NodeKind.keyword),
          ))
          .write(FileNodesCompanion(path: Value(clean)));
      return null;
    });
  }

  /// 그 이름을 이미 쓰고 있는 키워드의 id. 없으면 null.
  Future<int?> _keywordIdForName(String name) async {
    final row =
        await (_db.select(_db.fileNodes)
              ..where(
                (t) =>
                    t.path.equals(name) & t.kind.equalsValue(NodeKind.keyword),
              )
              ..limit(1))
            .getSingleOrNull();
    return row?.id;
  }

  @override
  Future<void> setManageMode({
    required int nodeId,
    required FolderManageMode mode,
  }) async {
    // 폴더의 명시적 override만 갱신한다. 범위가 줄어 사라질 하위 노드(및 태그)의
    // 정리는 호출부가 이어서 도는 재스캔이 처리한다(사라진 노드 제거). 범위가
    // 늘면(관리/재귀) 재스캔이 새 하위를 인덱싱한다.
    await (_db.update(_db.fileNodes)..where(
          (t) => t.id.equals(nodeId) & t.kind.equalsValue(NodeKind.directory),
        ))
        .write(FileNodesCompanion(manageMode: Value(mode)));
  }

  @override
  Future<void> setManageModeByPath({
    required String path,
    required FolderManageMode mode,
  }) async {
    await (_db.update(_db.fileNodes)..where(
          (t) => t.path.equals(path) & t.kind.equalsValue(NodeKind.directory),
        ))
        .write(FileNodesCompanion(manageMode: Value(mode)));
  }

  /// 사라진 태그된 노드를 새로 나타난 동일-내용 노드에 재연결한다. 옛 노드는
  /// 곧 정리(delete)되므로, 그 전에 태그 부여 기록을 새 노드로 옮긴다.
  Future<void> _relinkMoves(
    List<FileNodeRow> candidates,
    List<FileNode> appeared,
  ) async {
    // 재연결은 태그를 잃지 않으려는 것이므로 태그된 노드만 후보로 본다.
    final taggedIds = await _taggedNodeIds(
      candidates.map((r) => r.id).toList(),
    );
    if (taggedIds.isEmpty) return;
    final tagged = candidates
        .where((r) => taggedIds.contains(r.id))
        .map(_toEntity)
        .toList();

    final moves = const MoveTracker().match(tagged, appeared);

    final rowByPath = {for (final r in candidates) r.path: r};
    for (final entry in moves.entries) {
      final oldRow = rowByPath[entry.key.path]!;
      final newId = await _idForPath(entry.value.path);
      if (newId == null) continue;
      await (_db.update(_db.tagAssignments)
            ..where((t) => t.fileNodeId.equals(oldRow.id)))
          .write(TagAssignmentsCompanion(fileNodeId: Value(newId)));
      await _retargetLinks(oldRow.id, newId);
      // 폴더가 옮겨졌으면 관리 방식을 새 노드로 이관해, 옮긴 뒤에도 같은 방식으로
      // 다뤄지게 한다(관리 폴더는 다음 스캔에서 내부가 다시 인덱싱된다).
      if (oldRow.kind == NodeKind.directory && oldRow.manageMode != null) {
        await (_db.update(_db.fileNodes)..where((t) => t.id.equals(newId)))
            .write(FileNodesCompanion(manageMode: Value(oldRow.manageMode)));
      }
    }
  }

  /// [fromId]를 가리키던 링크 값을 [toId]로 옮긴다.
  ///
  /// 재연결은 "같은 대상이 자리만 옮겼다"는 판정이라, 그 대상을 **가리키던** 다른
  /// 노드의 링크도 함께 따라가야 한다. 링크 값은 대상의 노드 id인데 옛 노드는 곧
  /// 지워지므로, 옮기지 않으면 그 링크들이 미해결로 떨어진다. 노드 자신의 부여를
  /// 옮긴 **뒤에** 불러야 자기 자신을 가리키던 링크도 함께 옮겨진다.
  ///
  /// 미해결 링크는 건드리지 않는다 — 그 값은 노드 id가 아니라 바깥에서 받은 원문이라,
  /// 글자가 우연히 같아도 이 노드를 가리킨 것이 아니다. 옮긴 결과 같은 노드·같은 태그에
  /// 같은 값이 둘이 되면(다중값 링크가 옛 자리와 새 자리를 함께 가리키던 경우) 옛 쪽을
  /// 지운다 — 같은 값을 두 번 부여할 길은 없다.
  Future<void> _retargetLinks(int fromId, int toId) async {
    final linkDefIds = [
      for (final d in await (_db.select(
        _db.tagDefinitions,
      )..where((t) => t.valueType.equalsValue(TagValueType.link))).get())
        d.id,
    ];
    if (linkDefIds.isEmpty) return;
    final from = '$fromId';
    final to = '$toId';
    final rows =
        await (_db.select(_db.tagAssignments)..where(
              (t) =>
                  t.tagDefinitionId.isIn(linkDefIds) &
                  t.valueUnresolved.equals(false) &
                  t.value.isIn([from, to]),
            ))
            .get();
    // 이미 새 자리를 가리키는 (노드, 태그) — 옮겨 오면 겹치는 자리다.
    final pointingAtTarget = {
      for (final r in rows)
        if (r.value == to) (r.fileNodeId, r.tagDefinitionId),
    };
    for (final row in rows) {
      if (row.value != from) continue;
      final key = (row.fileNodeId, row.tagDefinitionId);
      if (pointingAtTarget.contains(key)) {
        await (_db.delete(
          _db.tagAssignments,
        )..where((t) => t.id.equals(row.id))).go();
        continue;
      }
      await (_db.update(_db.tagAssignments)..where((t) => t.id.equals(row.id)))
          .write(TagAssignmentsCompanion(value: Value(to)));
      pointingAtTarget.add(key);
    }
  }

  /// 주어진 노드 id들 중 태그가 하나라도 부여된 것들의 id 집합.
  Future<Set<int>> _taggedNodeIds(List<int> nodeIds) async {
    if (nodeIds.isEmpty) return {};
    final query = _db.selectOnly(_db.tagAssignments, distinct: true)
      ..addColumns([_db.tagAssignments.fileNodeId])
      ..where(_db.tagAssignments.fileNodeId.isIn(nodeIds));
    final rows = await query.get();
    return rows
        .map((r) => r.read(_db.tagAssignments.fileNodeId))
        .whereType<int>()
        .toSet();
  }

  /// 경로로 디스크 노드의 id를 찾는다(방금 upsert된 새 노드의 id 조회용).
  /// 같은 이름의 키워드가 있어도 그쪽을 집지 않도록 종류로 가른다.
  Future<int?> _idForPath(String path) async {
    final row =
        await (_db.select(_db.fileNodes)
              ..where(
                (t) =>
                    t.path.equals(path) &
                    t.kind.equalsValue(NodeKind.keyword).not(),
              )
              ..limit(1))
            .getSingleOrNull();
    return row?.id;
  }

  FileNode _toEntity(FileNodeRow row) => FileNode(
    id: row.id,
    path: row.path,
    kind: row.kind,
    size: row.size,
    modifiedAt: row.modifiedAt,
    contentHashPrefix: row.contentHashPrefix,
    missingSince: row.missingSince,
    manageMode: row.manageMode,
    childSignature: row.childSignature,
    childFileCount: row.childFileCount,
    imageWidth: row.imageWidth,
    imageHeight: row.imageHeight,
    childImageNames: _decodeImageNames(row.childImageNames),
    hasNestedWorkspace: row.hasNestedWorkspace,
  );

  FileNodesCompanion _toCompanion(FileNode node, DateTime seenAt) =>
      FileNodesCompanion.insert(
        path: node.path,
        kind: node.kind,
        size: Value(node.size),
        modifiedAt: Value(node.modifiedAt),
        contentHashPrefix: Value(node.contentHashPrefix),
        lastSeenAt: seenAt,
        manageMode: Value(node.manageMode),
        childSignature: Value(node.childSignature),
        childFileCount: Value(node.childFileCount),
        imageWidth: Value(node.imageWidth),
        imageHeight: Value(node.imageHeight),
        childImageNames: Value(_encodeImageNames(node.childImageNames)),
        hasNestedWorkspace: Value(node.hasNestedWorkspace),
        // 스캐너가 만든 노드는 실제 존재하므로 연결 끊김 상태를 항상 해제한다
        // (같은 경로로 되살아난 보존 노드의 missingSince를 upsert가 지운다).
        missingSince: const Value(null),
      );
}

/// 폴더가 기억한 직속 이미지 이름 목록의 저장 표현. 비었으면 컬럼을 비워 둔다 —
/// "없음"과 "빈 목록"을 가를 이유가 없다.
String? _encodeImageNames(List<String> names) =>
    names.isEmpty ? null : jsonEncode(names);

/// 저장 표현을 목록으로 되돌린다. 우리가 쓴 값만 들어오는 자리지만, 깨진 값 하나로
/// 인덱스 전체 로드가 끊기지 않도록 못 읽으면 빈 목록으로 둔다(다음 스캔이 덮는다).
List<String> _decodeImageNames(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return [
      for (final name in decoded)
        if (name is String) name,
    ];
  } on FormatException {
    return const [];
  }
}

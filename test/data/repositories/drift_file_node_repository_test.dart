import 'package:drift/drift.dart' show BooleanExpressionOperators, Value;
import 'package:drift/native.dart';
import 'package:filetagger/data/db/app_database.dart';
import 'package:filetagger/data/repositories/drift_file_node_repository.dart';
import 'package:filetagger/domain/entities/file_node.dart';
import 'package:filetagger/domain/entities/folder_manage_mode.dart';
import 'package:filetagger/domain/entities/node_kind.dart';
import 'package:filetagger/domain/entities/tag_value_type.dart';
import 'package:flutter_test/flutter_test.dart';

/// 스캔 정합이 **겹치는 스캔들 사이에서** 무엇을 사라진 것으로 보는지에 대한 가드레일.
///
/// 스캔의 관측은 스냅샷이 아니라 구간이라, 늦게 끝난 스캔이 더 오래된 관측을 들고 있을
/// 수 있다. 그때 "내가 못 본 것은 사라졌다"로 덮으면 남이 방금 넣은 노드가 지워진다.
void main() {
  late AppDatabase db;
  late DriftFileNodeRepository nodes;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    nodes = DriftFileNodeRepository(db);
  });

  tearDown(() async => db.close());

  Future<int> insertFile(String path, {required DateTime lastSeenAt}) => db
      .into(db.fileNodes)
      .insert(
        FileNodesCompanion.insert(
          path: path,
          kind: NodeKind.file,
          lastSeenAt: lastSeenAt,
        ),
      );

  Future<FileNodeRow?> rowOf(String path) => (db.select(
    db.fileNodes,
  )..where((t) => t.path.equals(path))).getSingleOrNull();

  /// 아무것도 관측하지 못한 스캔의 정합. [startedAt]이 사라짐 판정의 기준이다.
  Future<void> reconcileEmptyScan(DateTime startedAt) => nodes.applyScan(
    const [],
    rootManageMode: FolderManageMode.managed,
    priorPaths: const {},
    unreadableDirs: const {},
    scanStartedAt: startedAt,
  );

  test('내 시작 뒤에 관측된 노드는 사라진 것으로 보지 않는다', () async {
    final now = DateTime.now();
    // 다른 스캔이 내 시작보다 나중에 이 노드를 보고 도장을 찍어 둔 모습.
    await insertFile('a.png', lastSeenAt: now);

    await reconcileEmptyScan(now.subtract(const Duration(minutes: 1)));

    final row = await rowOf('a.png');
    expect(row, isNotNull, reason: '남의 최신 관측을 내 낡은 관측으로 지우면 안 된다');
    // 연결 끊김 표시조차 남기지 않는다 — 사라진 적이 없다.
    expect(row!.missingSince, isNull);
  });

  test('아무도 새로 보지 못한 노드는 그대로 정리된다', () async {
    final now = DateTime.now();
    await insertFile(
      'a.png',
      lastSeenAt: now.subtract(const Duration(hours: 1)),
    );

    await reconcileEmptyScan(now);

    // 태그가 없는 노드는 잃을 것이 없으므로 보존 대상도 아니다.
    expect(await rowOf('a.png'), isNull);
  });

  test('기준 시각과 같은 초에 찍힌 도장은 남기는 쪽으로 읽는다', () async {
    // 저장된 도장은 초 정밀도라 같은 초 안의 앞뒤를 가릴 수 없다. 잘못 남기면 다음
    // 스캔이 정리하지만, 잘못 지우면 태그가 함께 사라진다.
    final second = DateTime(2026, 1, 2, 3, 4, 5);
    await insertFile('a.png', lastSeenAt: second);

    await reconcileEmptyScan(second);

    expect(await rowOf('a.png'), isNotNull);
  });

  test('태그가 붙은 노드는 지우지 않고 연결 끊김으로 보존한다', () async {
    final now = DateTime.now();
    final id = await insertFile(
      'a.png',
      lastSeenAt: now.subtract(const Duration(hours: 1)),
    );
    final tag = await db
        .into(db.tagDefinitions)
        .insertReturning(
          TagDefinitionsCompanion.insert(
            name: '평점',
            valueType: TagValueType.number,
          ),
        );
    await db
        .into(db.tagAssignments)
        .insert(
          TagAssignmentsCompanion.insert(
            fileNodeId: id,
            tagDefinitionId: tag.id,
            value: const Value('5'),
          ),
        );

    await reconcileEmptyScan(now);

    final row = await rowOf('a.png');
    expect(row, isNotNull);
    expect(row!.missingSince, isNotNull);
  });

  test('다음 스캔이 폴더 관측을 되살리는 데 쓰는 값이 저장했다 읽어도 그대로다', () async {
    // 직속 구성이 그대로인 폴더는 다시 나열하지 않고 저장값을 되살리므로, 하나라도
    // 왕복에서 빠지면 그 관측이 조용히 사라진다(중첩 여부가 빠지면 병합 결정이 지워진다).
    final modified = DateTime(2026, 1, 2, 3, 4, 5);
    await nodes.applyPartialScan([
      FileNode(
        path: 'box',
        kind: NodeKind.directory,
        modifiedAt: modified,
        childSignature: 'sig',
        childFileCount: 3,
        childImageNames: const ['a.png', 'b.png'],
        hasNestedWorkspace: true,
      ),
    ]);

    final box = (await nodes.indexByPath())['box']!;
    expect(box.modifiedAt, modified);
    expect(box.childSignature, 'sig');
    expect(box.childFileCount, 3);
    expect(box.childImageNames, ['a.png', 'b.png']);
    expect(box.hasNestedWorkspace, isTrue);
  });

  group('재연결하면 가리키던 링크도 따라간다', () {
    final longAgo = DateTime(2000);

    Future<int> defineTag(
      String name,
      TagValueType type, {
      bool allowMultiple = false,
    }) async =>
        (await db
                .into(db.tagDefinitions)
                .insertReturning(
                  TagDefinitionsCompanion.insert(
                    name: name,
                    valueType: type,
                    allowMultiple: Value(allowMultiple),
                  ),
                ))
            .id;

    Future<void> assign(
      int nodeId,
      int tagId,
      String value, {
      bool unresolved = false,
    }) => db
        .into(db.tagAssignments)
        .insert(
          TagAssignmentsCompanion.insert(
            fileNodeId: nodeId,
            tagDefinitionId: tagId,
            value: Value(value),
            valueUnresolved: Value(unresolved),
          ),
        );

    /// [nodeId]에 붙은 [tagId]의 값들(미해결 여부와 함께).
    Future<List<(String?, bool)>> valuesOf(int nodeId, int tagId) async => [
      for (final a
          in await (db.select(db.tagAssignments)..where(
                (t) =>
                    t.fileNodeId.equals(nodeId) &
                    t.tagDefinitionId.equals(tagId),
              ))
              .get())
        (a.value, a.valueUnresolved),
    ];

    test('원본 찾기: 자기 태그와 함께, 남이 가리키던 링크도 새 노드로 옮긴다', () async {
      final missing = await insertFile('old.png', lastSeenAt: longAgo);
      await (db.update(db.fileNodes)..where((t) => t.id.equals(missing))).write(
        FileNodesCompanion(missingSince: Value(longAgo)),
      );
      final target = await insertFile('new.png', lastSeenAt: longAgo);
      final referrer = await insertFile('cover.txt', lastSeenAt: longAgo);
      final stranger = await insertFile('note.txt', lastSeenAt: longAgo);

      final rating = await defineTag('평점', TagValueType.number);
      final cover = await defineTag('표지', TagValueType.link);
      await assign(missing, rating, '5');
      await assign(referrer, cover, '$missing');
      // 미해결 링크는 노드 id가 아니라 바깥 원문이다 — 글자가 같아도 이 노드가 아니다.
      await assign(stranger, cover, '$missing', unresolved: true);

      await nodes.reconnectNode(missingNodeId: missing, targetNodeId: target);

      expect(await valuesOf(target, rating), [('5', false)]);
      expect(await valuesOf(referrer, cover), [('$target', false)]);
      expect(await valuesOf(stranger, cover), [('$missing', true)]);
      expect(await rowOf('old.png'), isNull);
    });

    test('옛 자리와 새 자리를 함께 가리키던 다중값 링크는 하나로 접힌다', () async {
      final missing = await insertFile('old.png', lastSeenAt: longAgo);
      final target = await insertFile('new.png', lastSeenAt: longAgo);
      final referrer = await insertFile('list.txt', lastSeenAt: longAgo);
      final refs = await defineTag(
        '참고',
        TagValueType.link,
        allowMultiple: true,
      );
      await assign(referrer, refs, '$missing');
      await assign(referrer, refs, '$target');

      await nodes.reconnectNode(missingNodeId: missing, targetNodeId: target);

      expect(await valuesOf(referrer, refs), [('$target', false)]);
    });

    test('스캔이 옮긴 파일을 알아보면 가리키던 링크도 따라간다', () async {
      final modified = DateTime(2026, 1, 2, 3, 4, 5);
      final moved = await db
          .into(db.fileNodes)
          .insert(
            FileNodesCompanion.insert(
              path: 'a.png',
              kind: NodeKind.file,
              lastSeenAt: longAgo,
              size: const Value(10),
              contentHashPrefix: const Value('h'),
              modifiedAt: Value(modified),
            ),
          );
      final referrer = await insertFile('cover.txt', lastSeenAt: longAgo);
      final rating = await defineTag('평점', TagValueType.number);
      final cover = await defineTag('표지', TagValueType.link);
      await assign(moved, rating, '5');
      await assign(referrer, cover, '$moved');

      // a.png가 b.png로 이름이 바뀐 뒤의 스캔.
      await nodes.applyScan(
        [
          const FileNode(path: 'cover.txt', kind: NodeKind.file),
          FileNode(
            path: 'b.png',
            kind: NodeKind.file,
            size: 10,
            contentHashPrefix: 'h',
            modifiedAt: modified,
          ),
        ],
        rootManageMode: FolderManageMode.managed,
        priorPaths: const {'a.png', 'cover.txt'},
        unreadableDirs: const {},
        scanStartedAt: DateTime.now(),
      );

      final renamed = (await rowOf('b.png'))!.id;
      expect(await rowOf('a.png'), isNull);
      expect(await valuesOf(renamed, rating), [('5', false)]);
      expect(await valuesOf(referrer, cover), [('$renamed', false)]);
    });
  });
}

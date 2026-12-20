import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:filetagger/cli/cli_output.dart';
import 'package:filetagger/cli/cli_runner.dart';
import 'package:filetagger/data/db/app_database.dart';
import 'package:filetagger/data/repositories/drift_file_node_repository.dart';
import 'package:filetagger/domain/entities/node_kind.dart';
import 'package:filetagger/domain/entities/tag_value_type.dart';
import 'package:flutter_test/flutter_test.dart';

/// `node reconnect`가 무엇을 잇고 무엇을 거부하는지에 대한 가드레일.
///
/// 노드는 스캔 없이 인덱스에 직접 심는다 — 재연결은 인덱스만 고치는 명령이라 디스크에
/// 파일이 있는지는 묻지 않는다.
void main() {
  late Directory temp;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('filetagger_cli_node');
    expect(await runCli(['init', '-C', temp.path]), exitOk);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  /// 관리 폴더의 DB를 열어 [body]를 돌리고 닫는다. 콘솔 명령 사이에서만 연다.
  Future<T> withDb<T>(Future<T> Function(AppDatabase db) body) async {
    final db = AppDatabase.forWorkspace(temp.path);
    try {
      return await body(db);
    } finally {
      await db.close();
    }
  }

  Future<int> insertNode(
    AppDatabase db,
    String path, {
    NodeKind kind = NodeKind.file,
    bool missing = false,
  }) => db
      .into(db.fileNodes)
      .insert(
        FileNodesCompanion.insert(
          path: path,
          kind: kind,
          lastSeenAt: DateTime(2000),
          missingSince: Value(missing ? DateTime(2000) : null),
        ),
      );

  Future<int> defineTag(AppDatabase db, String name, TagValueType type) async =>
      (await db
              .into(db.tagDefinitions)
              .insertReturning(
                TagDefinitionsCompanion.insert(name: name, valueType: type),
              ))
          .id;

  Future<void> assign(AppDatabase db, int nodeId, int tagId, String value) => db
      .into(db.tagAssignments)
      .insert(
        TagAssignmentsCompanion.insert(
          fileNodeId: nodeId,
          tagDefinitionId: tagId,
          value: Value(value),
        ),
      );

  Future<List<String?>> valuesOf(AppDatabase db, int nodeId) async => [
    for (final a in await (db.select(
      db.tagAssignments,
    )..where((t) => t.fileNodeId.equals(nodeId))).get())
      a.value,
  ];

  Future<bool> exists(AppDatabase db, int nodeId) async =>
      await (db.select(
        db.fileNodes,
      )..where((t) => t.id.equals(nodeId))).getSingleOrNull() !=
      null;

  Future<int> reconnect(int missing, int target) =>
      runCli(['node', 'reconnect', '$missing', '$target', '-C', temp.path]);

  test('태그와 가리키던 링크를 대상으로 옮기고 연결 끊긴 노드를 지운다', () async {
    late int missing, target, referrer, rating, cover;
    await withDb((db) async {
      missing = await insertNode(db, 'old.png', missing: true);
      // 종류는 묻지 않는다 — 파일이 폴더로 바뀌었어도 부르는 쪽이 안다.
      target = await insertNode(db, 'moved', kind: NodeKind.directory);
      referrer = await insertNode(db, 'cover.txt');
      rating = await defineTag(db, '평점', TagValueType.number);
      cover = await defineTag(db, '표지', TagValueType.link);
      await assign(db, missing, rating, '5');
      await assign(db, referrer, cover, '$missing');
    });

    expect(await reconnect(missing, target), exitOk);

    await withDb((db) async {
      expect(await valuesOf(db, target), ['5']);
      expect(await valuesOf(db, referrer), ['$target']);
      expect(await exists(db, missing), isFalse);
    });
  });

  test('연결 끊긴 노드가 아니면 거부하고 손대지 않는다', () async {
    late int source, target;
    await withDb((db) async {
      source = await insertNode(db, 'a.png');
      target = await insertNode(db, 'b.png');
    });

    expect(await reconnect(source, target), exitRejected);

    await withDb((db) async {
      expect(await exists(db, source), isTrue);
      expect(await exists(db, target), isTrue);
    });
  });

  test('대상이 키워드거나 연결 끊긴 노드면 거부한다', () async {
    late int missing, keyword, otherMissing;
    await withDb((db) async {
      missing = await insertNode(db, 'old.png', missing: true);
      otherMissing = await insertNode(db, 'gone.png', missing: true);
      keyword = (await DriftFileNodeRepository(
        db,
      ).createKeyword('k')).node!.id!;
    });

    expect(await reconnect(missing, keyword), exitRejected);
    expect(await reconnect(missing, otherMissing), exitRejected);

    await withDb((db) async => expect(await exists(db, missing), isTrue));
  });

  test('대상에 이미 태그가 있으면 거부하고 어느 쪽 부여도 건드리지 않는다', () async {
    late int missing, target;
    await withDb((db) async {
      missing = await insertNode(db, 'old.png', missing: true);
      target = await insertNode(db, 'new.png');
      final rating = await defineTag(db, '평점', TagValueType.number);
      await assign(db, missing, rating, '5');
      await assign(db, target, rating, '3');
    });

    expect(await reconnect(missing, target), exitRejected);

    await withDb((db) async {
      expect(await valuesOf(db, missing), ['5']);
      expect(await valuesOf(db, target), ['3']);
    });
  });

  test('없는 노드는 거부하고, 인자 수가 맞지 않으면 사용법 오류다', () async {
    late int missing;
    await withDb(
      (db) async => missing = await insertNode(db, 'old.png', missing: true),
    );

    expect(await reconnect(missing, missing + 1000), exitRejected);
    expect(
      await runCli(['node', 'reconnect', '$missing', '-C', temp.path]),
      exitUsage,
    );
  });
}

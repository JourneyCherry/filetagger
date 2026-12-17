import 'dart:io';

import 'package:filetagger/cli/cli_command.dart';
import 'package:filetagger/cli/cli_output.dart';
import 'package:filetagger/cli/cli_runner.dart';
import 'package:filetagger/data/db/app_database.dart';
import 'package:filetagger/data/db/database_connection.dart';
import 'package:filetagger/data/repositories/drift_file_node_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temp;

  setUp(
    () => temp = Directory.systemTemp.createTempSync('filetagger_cli_init'),
  );
  tearDown(() => temp.deleteSync(recursive: true));

  test('관리 폴더가 아닌 폴더를 관리 폴더로 만든다', () async {
    expect(isWorkspace(temp.path), isFalse);

    expect(await runCli(['init', '-C', temp.path]), exitOk);

    expect(isWorkspace(temp.path), isTrue);
    // 만든 뒤에는 관리 폴더를 여는 명령이 그대로 선다.
    expect(await runCli(['status', '-C', temp.path]), exitOk);
  });

  test('--scan을 주면 만든 뒤 곧바로 훑는다', () async {
    File(p.join(temp.path, 'a.txt')).writeAsStringSync('a');

    expect(await runCli(['init', '-C', temp.path, '--scan']), exitOk);

    expect(await _indexedNames(temp.path), contains('a.txt'));
  });

  test('--scan을 주지 않으면 훑지 않는다', () async {
    // 콘솔은 시킨 자리에서만 훑는다.
    File(p.join(temp.path, 'a.txt')).writeAsStringSync('a');

    expect(await runCli(['init', '-C', temp.path]), exitOk);

    expect(await _indexedNames(temp.path), isEmpty);
  });

  test('이미 관리 폴더면 --scan을 주어도 훑지 않고 실패한다', () async {
    expect(await runCli(['init', '-C', temp.path]), exitOk);
    File(p.join(temp.path, 'a.txt')).writeAsStringSync('a');

    expect(await runCli(['init', '-C', temp.path, '--scan']), exitRejected);

    expect(await _indexedNames(temp.path), isEmpty);
  });

  test('이미 관리 폴더면 실패하고 손대지 않는다', () async {
    expect(await runCli(['init', '-C', temp.path]), exitOk);
    final db = File(databaseFilePath(temp.path));
    final before = db.readAsBytesSync();

    expect(await runCli(['init', '-C', temp.path]), exitRejected);

    expect(db.readAsBytesSync(), before);
  });

  test('없는 폴더는 만들지 않는다', () async {
    // 경로를 잘못 적었을 때 폴더째 새로 생기면 안 된다.
    final missing = p.join(temp.path, 'missing');

    expect(await runCli(['init', '-C', missing]), exitNoWorkspace);

    expect(Directory(missing).existsSync(), isFalse);
  });

  test('인자를 받지 않는다', () async {
    expect(await runCli(['init', '-C', temp.path, 'extra']), exitUsage);
    expect(Directory(filetaggerDirPath(temp.path)).existsSync(), isFalse);
  });

  test('다른 명령은 관리 폴더가 아닌 자리에 관리 폴더를 만들지 않는다', () async {
    // 관리 폴더가 생기는 자리는 init 하나뿐이다.
    expect(await runCli(['status', '-C', temp.path]), exitNoWorkspace);
    expect(Directory(filetaggerDirPath(temp.path)).existsSync(), isFalse);
  });
}

/// [root]의 인덱스에 든 디스크 노드들의 이름.
Future<Set<String>> _indexedNames(String root) async {
  final db = AppDatabase.forWorkspace(root);
  try {
    final index = await DriftFileNodeRepository(db).indexByPath();
    return {for (final path in index.keys) p.basename(path)};
  } finally {
    await db.close();
  }
}

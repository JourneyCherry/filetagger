/// `node` — 노드 **자체**를 다룬다.
///
/// 디스크 노드(파일·폴더)는 스캔이 세우고 지우므로 여기서 만들거나 이름을 바꾸지
/// 않는다 — 이름 바꾸기는 디스크 rename이라 태그 도구가 파일을 옮기는 통로가 된다.
/// 콘솔이 손대는 것은 **앱만 만들 수 있는 키워드**와, 디스크에서 사라졌지만 아직 추적
/// 중인 **연결 끊긴 노드의 정리**다. 화면의 '키워드' 메뉴와 '연결 끊긴 항목 제거'가
/// 하는 일과 같다.
///
/// 지목은 `list`와 같이 **노드 id**다. 만들 때만 이름을 받는다(아직 id가 없다).
library;

import 'dart:io';

import '../data/repositories/drift_file_node_repository.dart';
import '../data/repositories/drift_tag_repository.dart';
import '../domain/entities/file_node.dart';
import '../domain/entities/tag_value_type.dart';
import '../domain/usecases/keyword_name.dart';
import '../l10n/console_strings.dart';
import 'cli_command.dart';
import 'cli_output.dart';
import 'tag_commands.dart'
    show actionAdded, actionDeleted, actionKept, actionUpdated;

class NodeCommand extends CliCommandGroup {
  NodeCommand(this.strings)
    : super([
        _NodeAddCommand(strings),
        _NodeModifyCommand(strings),
        _NodeDeleteCommand(strings),
      ]);

  final ConsoleStrings strings;

  @override
  String get name => 'node';

  @override
  String get description => strings.nodeDescription;
}

/// 키워드를 만든다.
///
/// **같은 이름이 이미 있으면 그대로 두고 성공한다**(`tag add`와 같은 규칙) — 스크립트가
/// 앞에 그냥 두고, 낸 id를 다음 명령에 넘길 수 있게 한다.
class _NodeAddCommand extends CliCommand {
  _NodeAddCommand(super.strings);

  @override
  String get name => 'add';

  @override
  String get description => strings.nodeAddDescription;

  @override
  String get invocation =>
      '$executableName node add <${strings.tokenKeywordName}>';

  @override
  Future<int> run() async {
    if (rest.length != 1) usageException(strings.needKeywordName);
    final raw = rest.first;

    return withWorkspace((root, db) async {
      final nodes = DriftFileNodeRepository(db);
      final normalized = normalizeKeywordName(raw);
      final name = normalized.name;
      if (name == null) return _nameInvalid(raw, normalized.error);

      final existing = (await nodes.keywordIndexByName())[name];
      if (existing != null) {
        return _emit(existing, verb: strings.verbKept, action: actionKept);
      }
      final created = await nodes.createKeyword(name);
      final node = created.node;
      if (node == null) return _nameInvalid(raw, created.error);
      return _emit(node, verb: strings.verbAdded, action: actionAdded);
    });
  }

  int _nameInvalid(String raw, KeywordNameError? error) =>
      _keywordNameFailure(this, raw, error);

  int _emit(FileNode node, {required String verb, required String action}) {
    if (asJson) {
      writeJson({...nodeToJson(node), _kAction: action});
    } else {
      stdout.writeln('$verb\t${node.id}\t${node.path}');
    }
    return exitOk;
  }
}

/// 키워드의 이름을 바꾼다. 다른 종류의 노드는 받지 않는다.
class _NodeModifyCommand extends CliCommand {
  _NodeModifyCommand(super.strings);

  @override
  String get name => 'modify';

  @override
  String get description => strings.nodeModifyDescription;

  @override
  String get invocation =>
      '$executableName node modify <${strings.tokenNodeId}>'
      ' <${strings.tokenNewName}>';

  @override
  Future<int> run() async {
    if (rest.length != 2) usageException(strings.needNodeAndName);
    final id = parseId(rest[0]);
    final raw = rest[1];

    return withWorkspace((root, db) async {
      final nodes = DriftFileNodeRepository(db);
      final node = (await nodes.watchAll().first)
          .where((n) => n.id == id)
          .firstOrNull;
      if (node == null) return _noSuchNode(this, id);
      if (!node.isKeyword) {
        return fail(
          exitRejected,
          ConsoleFailure.notKeyword,
          strings.notKeyword('$id'),
          subject: '$id',
        );
      }

      final error = await nodes.renameKeyword(nodeId: id, name: raw);
      if (error != null) return _keywordNameFailure(this, raw, error);

      // 저장된 것은 다듬은 이름이다 — 적어 보낸 원문이 아니라 그것을 낸다.
      final renamed = normalizeKeywordName(raw).name ?? raw;
      if (asJson) {
        writeJson({
          ...nodeToJson(node),
          _kPath: renamed,
          _kAction: actionUpdated,
        });
      } else {
        stdout.writeln('${strings.verbUpdated}\t$id\t$renamed');
      }
      return exitOk;
    });
  }
}

/// 키워드나 연결 끊긴 노드를 지운다.
///
/// **디스크에 있는 노드는 거부한다** — 지워 봐야 다음 스캔이 새 id로 되살리고, 그
/// 사이 붙어 있던 태그만 사라진다. 연결 끊긴 노드는 아직 추적 중이라 태그를 받지
/// 않을 뿐 지우는 것은 사용자가 정할 일이다(화면의 '연결 끊긴 항목 제거').
///
/// **하나라도 거부되면 아무것도 지우지 않는다.** 되돌릴 수 없는 조작이라, 일부만
/// 지워진 채 끝나면 무엇이 남았는지를 부르는 쪽이 다시 맞춰 봐야 한다.
class _NodeDeleteCommand extends CliCommand {
  _NodeDeleteCommand(super.strings);

  @override
  String get name => 'delete';

  @override
  String get description => strings.nodeDeleteDescription;

  @override
  String get invocation =>
      '$executableName node delete <${strings.tokenNodeId}>...';

  @override
  Future<int> run() async {
    if (rest.isEmpty) usageException(strings.needNodeIds);
    final ids = [for (final raw in rest) parseId(raw)];

    return withWorkspace((root, db) async {
      final nodes = DriftFileNodeRepository(db);
      final byId = {
        for (final n in await nodes.watchAll().first)
          if (n.id != null) n.id!: n,
      };

      final targets = <FileNode>[];
      for (final id in ids.toSet()) {
        final node = byId[id];
        if (node == null) return _noSuchNode(this, id);
        if (!node.isKeyword && !node.isMissing) {
          return fail(
            exitRejected,
            ConsoleFailure.nodeConnected,
            strings.nodeConnected('$id'),
            subject: '$id',
          );
        }
        targets.add(node);
      }

      // 함께 사라지는 것을 **지우기 전에** 센다. 지운 노드에 붙어 있던 부여는 함께
      // 사라지고, 남은 노드에서 지운 것을 가리키던 링크는 미해결로 남는다.
      final gone = {for (final n in targets) n.id!};
      final removed = <int, int>{};
      final broken = <int, int>{};
      for (final a in await DriftTagRepository(db).watchAssignments().first) {
        if (gone.contains(a.fileNodeId)) {
          removed[a.fileNodeId] = (removed[a.fileNodeId] ?? 0) + 1;
          continue;
        }
        if (a.definition.valueType != TagValueType.link || a.valueUnresolved) {
          continue;
        }
        final target = int.tryParse(a.value ?? '');
        if (target != null && gone.contains(target)) {
          broken[target] = (broken[target] ?? 0) + 1;
        }
      }

      await nodes.removeNodes(gone.toList());

      if (asJson) {
        writeJson([
          for (final n in targets)
            {
              ...nodeToJson(n),
              _kAction: actionDeleted,
              _kRemovedAssignments: removed[n.id] ?? 0,
              _kBrokenLinks: broken[n.id] ?? 0,
            },
        ]);
      } else {
        for (final n in targets) {
          stdout.writeln(
            '${strings.verbDeleted}\t${n.id}\t${n.path}\t${n.kind.name}\t'
            '${strings.labelRemovedAssignments} ${removed[n.id] ?? 0}\t'
            '${strings.labelBrokenLinks} ${broken[n.id] ?? 0}',
          );
        }
      }
      return exitOk;
    });
  }
}

/// 노드 하나의 기계용 표현.
Map<String, dynamic> nodeToJson(FileNode node) => {
  _kId: node.id,
  _kPath: node.path,
  _kKind: node.kind.name,
  // 참일 때만 낸다 — 대부분의 노드에 뜻이 없는 칸이다.
  if (node.isMissing) _kDisconnected: true,
};

int _noSuchNode(CliCommand command, int id) => command.fail(
  exitRejected,
  ConsoleFailure.noSuchTarget,
  command.strings.noSuchNode('$id'),
  subject: '$id',
);

/// 키워드 이름을 세우지 못한 실패. 이미 쓰인 이름과 규칙 위반을 가른다 — 앞은 고칠
/// 것이 이름이 아니라 대상이다.
int _keywordNameFailure(
  CliCommand command,
  String raw,
  KeywordNameError? error,
) {
  final strings = command.strings;
  if (error == KeywordNameError.duplicate) {
    return command.fail(
      exitRejected,
      ConsoleFailure.nameTaken,
      strings.keywordNameTaken(raw),
      subject: raw,
    );
  }
  final rule = (error ?? KeywordNameError.empty).name;
  return command.fail(
    exitRejected,
    ConsoleFailure.keywordNameInvalid,
    strings.keywordNameInvalid(raw, rule),
    subject: rule,
  );
}

const String _kId = 'id';
const String _kPath = 'path';
const String _kKind = 'kind';
const String _kDisconnected = 'disconnected';
const String _kAction = 'action';
const String _kRemovedAssignments = 'removedAssignments';
const String _kBrokenLinks = 'brokenLinks';

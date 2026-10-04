/// `list` — 파일에 붙은 **부여**를 다룬다.
///
/// 정의(`tag`)와 갈라져 있으므로 여기서는 태그를 만들지 않는다. 없는 태그를 지목하면
/// 거부되고, `tag add`로 먼저 세우라고 답한다 — 부여하는 자리마다 정의의 성질을 함께
/// 적게 두면 같은 태그가 부르는 곳에 따라 다른 성질로 태어난다.
///
/// 대상은 **노드 id**로 지목하거나 `--filter`로 **집합을 지목**하고, 태그도 id로
/// 지목한다. 파일·폴더·키워드를 가르는 옵션은 없다 — id 하나가 종류까지 정확히 짚는다.
/// 조건 문법은 화면의 조건 줄과 같다.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../data/commands/command_export.dart';
import '../data/commands/command_json.dart';
import '../data/db/app_database.dart';
import '../data/repositories/drift_file_node_repository.dart';
import '../data/repositories/drift_tag_repository.dart';
import '../domain/entities/assigned_tag.dart';
import '../domain/entities/external_tag_command.dart';
import '../domain/entities/file_node.dart';
import '../domain/entities/file_tree_node.dart';
import '../domain/entities/node_tag_command.dart';
import '../domain/entities/system_tag.dart';
import '../domain/entities/tag_value_type.dart';
import '../domain/usecases/build_grouped_tree.dart';
import '../domain/usecases/export_tag_commands.dart';
import '../l10n/console_strings.dart';
import '../l10n/system_tag_names.dart';
import 'cli_command.dart';
import 'cli_output.dart';
import 'output_window.dart';
import 'query_options.dart';
import 'workspace_query.dart';

class ListCommand extends CliCommandGroup {
  ListCommand(this.strings)
    : super([
        _ListAddCommand(strings),
        _ListModifyCommand(strings),
        _ListDeleteCommand(strings),
        _ListShowCommand(strings),
      ]);

  final ConsoleStrings strings;

  @override
  String get name => 'list';

  @override
  String get description => strings.listDescription;
}

/// 대상을 지목하는 명령들의 공통 앞머리.
abstract class _TargetCommand extends CliCommand {
  _TargetCommand(super.strings) {
    addFilterOption(argParser, strings);
  }

  /// 문법을 물어본 실행인지. **인자 검사보다 앞선다** — 문법을 모르니 묻는 것이라
  /// "인자가 모자란다"를 먼저 내면 답이 되지 않는다.
  bool get wantsFilterHelp => argResults![optFilterHelp] as bool;

  /// 조건 문법을 내고 끝낸다.
  int emitFilterHelp() {
    stdout.writeln(filterHelpText(strings));
    return exitOk;
  }

  /// 조건을 읽어 낸다. 읽지 못한 조각이 있으면 사유를 내고 null을 준다.
  QueryResolved? resolveConditions(WorkspaceQueryData data) {
    final spec = resolveQuery(argResults!, definitions: data.definitions);
    switch (spec) {
      case QueryResolved():
        return spec;
      case QueryUnreadable(:final problems):
        for (final problem in problems) {
          fail(
            exitUsage,
            ConsoleFailure.badCondition,
            '${strings.labelBadCondition}\t$problem',
            subject: problem,
          );
        }
        return null;
    }
  }
}

/// 부여를 고치는 명령들의 공통 골격.
///
/// 셋의 차이는 [operation] 하나뿐이다 — 나머지는 모두 같은 [NodeTagCommand]를 세워
/// 명령 파일과 같은 해석기에 넘긴다. 판정 규칙이 콘솔·명령 파일에 갈라져 있지 않은
/// 것이 이 배치의 요점이다. **집합 지목도 같다** — 고른 노드마다 명령 하나를 세울
/// 뿐이고, 고른 것을 **id 그대로** 넘기므로 키워드든 파일이든 다시 찾을 일이 없다.
///
/// 링크 값도 **대상 노드의 id**다. 키워드·경로를 가르거나 없으면 만드는 옵션을 두지
/// 않는다 — 그 갈래는 이름·경로로 지목하는 명령 파일의 것이다.
abstract class _WriteCommand extends _TargetCommand {
  _WriteCommand(super.strings) {
    addAutoScanOption(argParser, strings, help: strings.optScanFirstHelp);
  }

  ExternalCommandOperation get operation;

  @override
  String get invocation {
    final tail = '<${strings.tokenTagId}> [${strings.tokenValue}]';
    return '$executableName list $name <${strings.tokenNodeId}> $tail\n'
        '       $executableName list $name'
        ' --$optFilter <${strings.tokenCondition}> $tail';
  }

  @override
  Future<int> run() async {
    if (wantsFilterHelp) return emitFilterHelp();

    // 대상을 어떻게 지목했는지로 위치 인자의 자리가 하나 밀린다.
    final byFilter = argResults!.wasParsed(optFilter);
    final wanted = byFilter ? 1 : 2;
    if (rest.length < wanted || rest.length > wanted + 1) {
      usageException(byFilter ? strings.needTagId : strings.needNodeAndTag);
    }

    final nodeId = byFilter ? null : parseId(rest.first);
    final tagId = parseId(rest[wanted - 1]);
    final value = rest.length > wanted ? rest[wanted] : null;

    return withWorkspace((root, db) async {
      // 인덱스에 없는 것은 아직 추적하지 않는 것이라 태그를 붙일 자리가 아니다 —
      // 보류가 없으므로 훑기로 했다면 **손대기 전에** 훑는다. 조건도 그래야 새 파일이
      // 후보에 든다.
      if (autoScan && !await scanWorkspace(root, db)) return exitIoError;

      final List<int> targets;
      if (nodeId != null) {
        targets = [nodeId];
      } else {
        final data = await loadQueryData(db, localeName: localeName);
        final conditions = resolveConditions(data);
        if (conditions == null) return exitUsage;
        final chosen = _select(data, conditions);
        // 아무것도 고르지 못한 조건을 성공으로 넘기면, 오타 난 조건이 "다 됐다"로
        // 보인다. 판정할 것이 없었음을 그대로 말한다.
        if (chosen.isEmpty) {
          return fail(exitRejected, ConsoleFailure.noMatch, strings.noMatch);
        }
        targets = [for (final node in chosen) node.id!];
      }

      final results = await applyNodeCommands(
        root,
        db,
        [
          for (final target in targets)
            NodeTagCommand(
              nodeId: target,
              tagId: tagId,
              operation: operation,
              value: value,
            ),
        ],
        // 상대 이미지 경로는 명령을 친 사람이 서 있는 자리를 기준으로 푼다.
        imageBaseDir: Directory.current.path,
      );
      return reportNodes(results);
    });
  }

  /// 조건에 걸린 노드들. 연결 끊긴 노드도 든다 — 조회(`show`)가 고르는 것과 같은
  /// 집합이어야, 본 목록이 그대로 손댈 목록이 된다.
  List<FileNode> _select(WorkspaceQueryData data, QueryResolved conditions) => [
    for (final node in data.nodes)
      if (node.id != null &&
          conditions.filter.matches(
            data.assignmentsByFile[node.id] ?? const [],
          ))
        node,
  ];
}

class _ListAddCommand extends _WriteCommand {
  _ListAddCommand(super.strings);

  @override
  String get name => 'add';

  @override
  String get description => strings.listAddDescription;

  @override
  ExternalCommandOperation get operation => ExternalCommandOperation.add;
}

class _ListModifyCommand extends _WriteCommand {
  _ListModifyCommand(super.strings);

  @override
  String get name => 'modify';

  @override
  String get description => strings.listModifyDescription;

  @override
  ExternalCommandOperation get operation => ExternalCommandOperation.replace;
}

class _ListDeleteCommand extends _WriteCommand {
  _ListDeleteCommand(super.strings);

  @override
  String get name => 'delete';

  @override
  String get description => strings.listDeleteDescription;

  @override
  ExternalCommandOperation get operation => ExternalCommandOperation.remove;
}

/// 붙은 태그를 낸다 — 대상 하나의 태그이거나, 조건에 걸린 대상들의 목록이다.
///
/// 위치 인자를 주면 앞이고, 주지 않으면 뒤다. 둘을 겹쳐 쓸 수는 없다.
class _ListShowCommand extends _TargetCommand {
  _ListShowCommand(super.strings) {
    addSortGroupOptions(argParser, strings);
    addWindowOptions(argParser, strings);
    addCountOption(argParser, strings);
    argParser
      ..addFlag(_optSystem, defaultsTo: true, help: strings.optSystemHelp)
      ..addFlag(_optExport, negatable: false, help: strings.optExportHelp)
      ..addOption(
        _optExportTo,
        valueHelp: strings.tokenFile,
        help: strings.optExportToHelp,
      );
  }

  @override
  String get name => 'show';

  @override
  String get description => strings.listShowDescription;

  @override
  String get invocation =>
      '$executableName list show <${strings.tokenNodeId}>\n'
      '       $executableName list show'
      ' [--$optFilter <${strings.tokenCondition}>]'
      ' [--$optSort <${strings.tokenCriterion}>]'
      ' [--$optGroup <${strings.tokenCriterion}>]';

  /// 붙은 태그를 **다른 관리 폴더에 먹일 수 있는 명령 목록**으로 낼지.
  ///
  /// 한때는 `--json`이 늘 이 모양이었다. 조회 하나에 적용 방침(`op`·`missing…`)까지
  /// 실려 "무엇이 붙어 있나"를 묻는 쪽이 읽을 것이 아니었으므로, 기본은 부여를 그대로
  /// 비추는 모양이 되고 명령 목록은 이 옵션으로 옮겼다.
  bool get asExport => (argResults![_optExport] as bool) || exportPath != null;

  /// 명령 목록을 놓을 자리. 주지 않으면 표준출력으로 간다.
  ///
  /// **자리를 지목해야 이미지를 함께 보낼 수 있다** — 이미지 값은 캐시 키라, 받는 쪽이
  /// 그 파일을 명령 파일 **옆에서** 찾는다. 표준출력에는 옆이 없다.
  String? get exportPath => argResults![_optExportTo] as String?;

  /// 표준출력으로 내보낸 것은 명령 **파일** 자체라 늘 기계용이다 — `--$optJson`을 따로
  /// 적지 않아도 되고, 적지 않았다고 사람용 줄(머리글·갯수)이 섞여 파일을 망가뜨려서도
  /// 안 된다. 자리를 지목했으면 표준출력에 남는 것은 결과 보고뿐이라 그렇지 않다.
  @override
  bool get asJson => (asExport && exportPath == null) || super.asJson;

  /// 조회에 시스템 태그를 함께 낼지. 기본은 함께 내는 것이다 — 줄마다 출처가 적혀 있어
  /// 받는 쪽이 가릴 수 있다.
  ///
  /// **내보내기에는 닿지 않는다.** 시스템 태그는 밖에서 부여할 수 없어 받는 쪽이 이름으로
  /// 거부하므로, 명령 목록에 담아 봐야 통째로 실패할 항목만 는다(내보내기 자신도 담지
  /// 않는다 — [buildExportCommands]). 여기서 갈래를 두면 "주면 들어간다"는 거짓말이 된다.
  bool get includeSystem => argResults![_optSystem] as bool;

  @override
  Future<int> run() async {
    if (wantsFilterHelp) return emitFilterHelp();
    if (rest.length > 1) usageException(strings.oneTargetOnly);
    final hasConditions =
        argResults!.wasParsed(optFilter) ||
        argResults!.wasParsed(optSort) ||
        argResults!.wasParsed(optGroup);
    if (rest.isNotEmpty && hasConditions) {
      usageException(strings.targetOrFilter);
    }
    final nodeId = rest.isEmpty ? null : parseId(rest.first);

    final spec = resolveWindow(argResults!, strings);
    if (spec case WindowUnreadable(:final message)) {
      return fail(exitUsage, ConsoleFailure.badWindow, message);
    }
    final window = (spec as WindowResolved).window;

    return withWorkspace((root, db) async {
      if (nodeId == null) return _showSet(root, db, window);
      return _showOne(root, db, nodeId, window);
    });
  }

  /// 대상 하나에 붙은 태그.
  ///
  /// 인덱스의 부여를 통째로 읽지 않는다 — 한 항목을 묻는 명령이 폴더 전체의 부여를
  /// 끌어올 이유가 없다.
  Future<int> _showOne(
    String root,
    AppDatabase db,
    int id,
    OutputWindow window,
  ) async {
    final tags = DriftTagRepository(db);
    final nodesById = {
      for (final n in await DriftFileNodeRepository(db).watchAll().first)
        if (n.id != null) n.id!: n,
    };

    final node = nodesById[id];
    if (node == null) {
      return fail(
        exitRejected,
        ConsoleFailure.noSuchTarget,
        strings.noSuchNode('$id'),
        subject: '$id',
      );
    }

    final stored = {id: await tags.assignmentsOfFile(id)};

    if (asExport) {
      // 데려온 키워드의 **부여도 읽어야** 그 키워드가 또 가리키는 것을 따라갈 수
      // 있으므로, 더 들어올 것이 없을 때까지 번갈아 돈다. 한 항목을 묻는 명령이
      // 폴더 전체의 부여를 끌어오지 않는다는 결정은 그대로다 — 읽는 것은 실제로
      // 데려가는 노드뿐이다.
      var chosen = <FileNode>[node];
      while (true) {
        for (final n in chosen) {
          final nid = n.id;
          if (nid == null || stored.containsKey(nid)) continue;
          stored[nid] = await tags.assignmentsOfFile(nid);
        }
        final expanded = withLinkedKeywords(
          nodes: chosen,
          assignmentsByFile: stored,
          nodesById: nodesById,
        );
        if (expanded.length == chosen.length) break;
        chosen = expanded;
      }

      final exported = buildExportCommands(
        nodes: chosen,
        assignmentsByFile: stored,
        nodesById: nodesById,
        tagIds: exportableTagIds(nodes: chosen, assignmentsByFile: stored),
        includeValues: true,
        includeImages: true,
      );
      final commands = window.apply(exported.commands);
      return _emitExport(
        root,
        commands,
        referencedImageKeys(exported.imageKeys, commands),
      );
    }

    // 링크 값은 **대상 id 그대로** 낸다 — 콘솔은 노드를 id로 지목하므로, 보이는 값이
    // 곧 `list delete`에 줄 값이어야 한다. 화면처럼 이름으로 풀지 않는다.
    final own = rawLinkAssignments(stored[id]!, nodesById.keys.toSet());

    // 시스템 태그는 저장된 것이 아니라 **여기서 계산해** 낸다.
    final system = includeSystem
        ? systemAssignmentsFor(
            node,
            definitions: systemTagDefinitionsFor(localeName),
            assignments: own,
          )
        : const <AssignedTag>[];

    // 두 갈래를 한 목록으로 이어 자른다 — 자르는 것은 "내는 줄"이지 갈래가 아니다.
    final rows = window.apply(<TagRow>[
      for (final a in own) TagRow(node, a, system: false),
      for (final a in system) TagRow(node, a, system: true),
    ]);

    if (!writeCount(rows.length)) return exitOk;
    if (asJson) {
      writeJson([for (final row in rows) row.toJson()]);
    } else {
      writeHeader([
        strings.columnName,
        strings.columnValue,
        strings.columnValueType,
        strings.columnSource,
        strings.columnTagId,
        strings.columnId,
      ]);
      for (final row in rows) {
        stdout.writeln(row.line(strings));
      }
    }
    return exitOk;
  }

  /// 조건에 걸린 대상들.
  ///
  /// **태그가 아니라 대상을 낸다** — 이어지는 파이프가 경로를 받아 다음 명령에 넘기는
  /// 것이 이 형태의 쓰임이다. 어느 태그가 붙어 있는지는 대상 하나를 물어 본다.
  Future<int> _showSet(String root, AppDatabase db, OutputWindow window) async {
    final data = await loadQueryData(db, localeName: localeName);
    final conditions = resolveConditions(data);
    if (conditions == null) return exitUsage;

    // 그룹이 비어 있으면 정렬된 평면 목록이 나오므로, 두 모양을 한 길로 만든다.
    //
    // 연결 끊긴 노드도 낸다 — 아직 추적 중인 노드라 화면 목록에도 남아 있고, 그 id를
    // 알아야 `node delete`로 지울 수 있다. 연결 여부는 따로 싣지 않는다 — 시스템 태그
    // '연결 끊김'이 조건으로도, 노드 하나의 조회로도 그것을 낸다.
    final tree = const BuildGroupedTree()(
      files: data.nodes,
      assignmentsByFile: data.assignmentsByFile,
      filter: conditions.filter,
      grouping: conditions.grouping,
      sort: conditions.sort,
      definitionsById: data.definitionsById,
    );

    // 명령 목록은 평면이라 트리 모양을 쓰지 않는다. 그래도 트리를 딛는 것은 **낼
    // 차례가 정렬·묶기를 따르게** 하려는 것이다 — `--$optSort`로 앞에 세운 것이
    // 조회와 내보내기에서 달라지면 자르는 자리가 둘로 갈린다.
    if (asExport) return _exportSet(root, data, tree, window);

    // 자르는 것은 **맨 윗줄들**이다. 묶어서 낼 때 그 아래 딸린 것까지 세면 "몇 개를
    // 볼지"가 트리 모양에 따라 흔들린다.
    final roots = window.apply(tree);
    // **세는 것은 파일이지 줄이 아니다** — 묶어서 낼 때 그룹 머리글까지 세면 같은
    // 집합인데도 `--$optGroup`을 주었는지에 따라 수가 달라진다.
    if (!writeCount(countTreeNodes(roots))) return exitOk;
    if (asJson) {
      writeJson(_treeToJson(roots, data));
    } else {
      _writeTree(roots, data, depth: 0);
    }
    return exitOk;
  }

  /// 조건에 걸린 대상들의 부여를 명령 목록으로 낸다.
  ///
  /// **자르는 것은 대상이지 명령이 아니다** — 명령을 자르면 한 대상의 태그가 반만
  /// 건너가 받는 쪽에 성치 않은 항목이 앉는다. 대신 **세는 것은 명령**이다(낼 것의
  /// 수이고, 대상 수는 내보내기를 빼면 그대로 나온다).
  ///
  /// 딛는 것은 **저장된 부여**다 — 시스템 태그가 얹히지 않은, 링크가 대상 id 그대로인
  /// 목록이라야 내보내기가 그 id를 받는 쪽이 읽을 지목으로 되돌릴 수 있다.
  Future<int> _exportSet(
    String root,
    WorkspaceQueryData data,
    List<TreeItem> tree,
    OutputWindow window,
  ) async {
    // 다중값 태그로 묶으면 같은 대상이 여러 버킷에 들어 트리에 여러 번 나온다 —
    // 명령은 대상마다 한 벌이면 되므로 처음 만난 자리만 남긴다.
    final seen = <int>{};
    final targets = window.apply(<FileNode>[
      for (final node in treeNodesInOrder(tree))
        if (node.id != null && seen.add(node.id!)) node,
    ]);

    final stored = data.storedAssignmentsByFile;
    // 링크가 가리키는 것은 **고른 밖에도 있다** — 대상을 이름으로 되돌리는 표는
    // 인덱스 전부여야 한다.
    final nodesById = {
      for (final node in data.nodes)
        if (node.id != null) node.id!: node,
    };
    // 자른 **뒤에** 키워드를 데려온다 — 자르는 것은 조건에 걸린 대상이고, 키워드는
    // 값이 가리키는 것을 성립시키려 딸려 가는 것이라 그 셈에 들지 않는다.
    final chosen = withLinkedKeywords(
      nodes: targets,
      assignmentsByFile: stored,
      nodesById: nodesById,
    );
    final exported = buildExportCommands(
      nodes: chosen,
      assignmentsByFile: stored,
      nodesById: nodesById,
      tagIds: exportableTagIds(nodes: chosen, assignmentsByFile: stored),
      includeValues: true,
      includeImages: true,
    );

    // 자른 것은 대상 쪽이라 명령도 이미지도 고른 것을 그대로 따른다.
    return _emitExport(root, exported.commands, exported.imageKeys);
  }

  /// 세운 명령 목록을 내보낸다 — 자리를 지목했으면 파일로, 아니면 표준출력으로.
  ///
  /// 두 갈래가 내는 **명령 목록은 같다**. 다른 것은 이미지뿐이라, 가르는 자리를 하나로
  /// 둔다.
  Future<int> _emitExport(
    String root,
    List<ExternalTagCommand> commands,
    Set<String> imageKeys,
  ) async {
    final path = exportPath;
    if (path == null) {
      // 이미지가 조용히 빠지면 받는 쪽에서 그 태그만 실패한다. 꾸밈이 아니라 **빠진
      // 것을 알리는 통지**라 기계용 실행에도 낸다 — 표준출력은 그대로 명령 파일이다.
      if (imageKeys.isNotEmpty) {
        stderr.writeln(strings.imagesNotBundled(imageKeys.length));
      }
      if (!writeCount(commands.length)) return exitOk;
      writeJson([for (final c in commands) commandToJson(c)]);
      return exitOk;
    }

    final file = p.absolute(path);
    final ExportWriteResult written;
    try {
      written = await writeCommandExport(
        filePath: file,
        exported: ExportedCommands(commands: commands, imageKeys: imageKeys),
        workspaceRoot: root,
      );
    } on FileSystemException {
      return fail(
        exitIoError,
        ConsoleFailure.fileWriteFailed,
        strings.fileWriteFailed(file),
        subject: file,
      );
    }

    if (!writeCount(written.commands)) return exitOk;
    if (asJson) {
      writeJson({
        _kPath: file,
        _kCommands: written.commands,
        _kImages: written.images,
      });
    } else {
      // 갯수 줄이 이미 명령 수를 말했으므로 여기서는 딸려 간 것만 말한다.
      stdout.writeln('${strings.labelImages}\t${written.images}');
    }
    return exitOk;
  }

  void _writeTree(
    List<TreeItem> items,
    WorkspaceQueryData data, {
    required int depth,
  }) {
    final indent = _indentUnit * depth;
    for (final item in items) {
      switch (item) {
        case FileTreeNode(:final node):
          // **id를 맨 앞에** 둔다 — 다음 명령이 받는 인자가 id라, 줄의 첫 칸을 집으면
          // 그대로 넘길 수 있다. 경로는 사람이 알아보는 자리다.
          stdout.writeln(
            '$indent${node.id ?? strings.labelNone}\t${node.path}',
          );
        case GroupHeaderNode(
          :final tagDefinitionId,
          :final value,
          :final itemCount,
        ):
          final name = data.definitionsById[tagDefinitionId]?.name ?? '';
          stdout.writeln(
            '$indent$name: ${value ?? strings.labelUnclassified} ($itemCount)'
            '\t$tagDefinitionId',
          );
      }
      _writeTree(item.children, data, depth: depth + 1);
    }
  }

  List<Map<String, dynamic>> _treeToJson(
    List<TreeItem> items,
    WorkspaceQueryData data,
  ) => [
    for (final item in items)
      switch (item) {
        FileTreeNode(:final node) => {
          _kPath: node.path,
          _kKind: node.kind.name,
          if (node.id != null) _kId: node.id,
          if (item.children.isNotEmpty)
            _kChildren: _treeToJson(item.children, data),
        },
        GroupHeaderNode(
          :final tagDefinitionId,
          :final value,
          :final itemCount,
        ) =>
          {
            _kGroup: data.definitionsById[tagDefinitionId]?.name,
            _kTagId: tagDefinitionId,
            _kValue: value,
            _kCount: itemCount,
            if (item.children.isNotEmpty)
              _kChildren: _treeToJson(item.children, data),
          },
      },
  ];
}

/// 대상 하나에 붙은 태그 한 줄. 사람용·기계용 두 표현을 함께 들어, 자르는 자리가
/// 갈래를 가리지 않아도 되게 한다.
///
/// **두 갈래가 같은 모양이다** — 시스템 태그도 사용자 태그와 같은 열·키를 갖는다.
/// 갈래는 `system` 한 칸이 말한다. 예전처럼 모양을 갈라 두면 한 배열에 스키마 둘이
/// 섞여 받는 쪽이 가리지 못한다.
class TagRow {
  const TagRow(this.node, this.tag, {required this.system});

  final FileNode node;
  final AssignedTag tag;
  final bool system;

  /// 저장된 부여를 짚는 내부 식별자. 계산으로만 서는 시스템 태그에는 없다.
  int? get assignmentId => tag.assignment.id;

  /// 낼 값. **label은 값을 갖지 않는다** — 사용자 태그는 비어 있고 시스템 태그는 붙어
  /// 있다는 표식으로 빈 글자를 들고 오는데, 그 차이를 그대로 내면 받는 쪽이 같은 값
  /// 유형을 두 모양으로 파싱해야 한다. 값이 뜻을 갖지 않는 자리이므로 한쪽으로 눕힌다.
  String? get value =>
      tag.definition.valueType == TagValueType.label ? null : tag.value;

  Map<String, dynamic> toJson() => {
    _kPath: node.path,
    // **대상의 종류는 기계용에만 싣는다.** 줄마다 같은 값이라 사람이 읽는 표에서는
    // 잡음이지만, 객체 하나가 홀로 건너가는 자리에서는 `path`가 파일 경로인지 키워드
    // 이름인지를 이것 없이는 가릴 수 없다(조건으로 고른 목록도 같은 칸을 낸다).
    _kKind: node.kind.name,
    _kTag: tag.definition.name,
    _kTagId: tag.tagDefinitionId,
    _kValueType: tag.definition.valueType.name,
    if (value != null) _kValue: value,
    _kSystem: system,
    if (assignmentId != null) _kId: assignmentId,
    // 참일 때만 낸다 — 대부분의 부여에 뜻이 없는 칸이다.
    if (tag.valueUnresolved) _kUnresolved: true,
  };

  String line(ConsoleStrings strings) => [
    tag.definition.name,
    value ?? strings.labelNone,
    tag.definition.valueType.name,
    system ? strings.labelSystem : strings.labelUser,
    '${tag.tagDefinitionId}',
    assignmentId == null ? strings.labelNone : '$assignmentId',
  ].join('\t');
}

/// [keys] 중 [commands]가 실제로 가리키는 것만.
///
/// 낼 명령을 잘라 낸 뒤에 쓴다 — 잘려 나간 명령의 이미지까지 옮기면 받는 폴더에 아무도
/// 가리키지 않는 파일이 남는다. 키가 곧 값이라 값 유형을 다시 따질 것 없이 맞대면 된다.
Set<String> referencedImageKeys(
  Set<String> keys,
  List<ExternalTagCommand> commands,
) => keys.intersection({
  for (final c in commands)
    if (c.value != null) c.value!,
});

const String _optSystem = 'system';
const String _optExport = 'export';
const String _optExportTo = 'export-to';

const String _kPath = 'path';
const String _kKind = 'kind';
const String _kTag = 'tag';
const String _kTagId = 'tagId';
const String _kValue = 'value';
const String _kValueType = 'valueType';
const String _kSystem = 'system';
const String _kUnresolved = 'unresolved';
const String _kId = 'id';
const String _kGroup = 'group';
const String _kCount = 'count';
const String _kChildren = 'children';
const String _kCommands = 'commands';
const String _kImages = 'images';

const String _indentUnit = '  ';

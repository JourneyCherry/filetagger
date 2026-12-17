/// `init` — 아직 관리 폴더가 아닌 폴더를 관리 폴더로 만든다.
///
/// **콘솔에서 관리 폴더가 생기는 자리는 여기 하나뿐이다.** 다른 명령은 관리 폴더가
/// 아니면 손대지 않고 끝난다([CliCommand.resolveRoot]) — 오타 난 경로에 빈 관리 폴더가
/// 생기면 안 되므로, 만드는 일은 그 뜻을 분명히 적은 이 명령이 맡는다.
///
/// **이미 관리 폴더면 실패한다**(사용자 결정). 가리킨 자리가 만들려던 곳이 아닐 수
/// 있다(설정의 기본 관리 폴더를 따라간 경우 등) — 조용히 넘어가면 그것을 알 길이 없다.
///
/// **없는 폴더는 만들지 않는다.** 경로를 잘못 적었을 때 폴더째 새로 생기지 않게 하려는
/// 것으로, 다른 명령이 관리 폴더를 먼저 확인하는 것과 같은 취지다.
///
/// **시키지 않으면 훑지 않는다**(`--scan`). 콘솔은 시킨 자리에서만 훑는다 — 주지
/// 않으면 인덱스는 비어 있고, 뒤에 `scan`이 채운다. 주면 훑은 결과를 `scan`과 같은
/// 모양으로 낸다([ScanReport]).
///
/// **중첩을 막지 않는다.** 다른 관리 폴더의 안이나 위라도 만든다 — 앱이 폴더를 열 때와
/// 같고, 중첩은 스캔이 알린다.
library;

import 'dart:io';

import '../data/db/app_database.dart';
import '../l10n/console_strings.dart';
import 'cli_command.dart';
import 'cli_output.dart';
import 'scan_command.dart';

class InitCommand extends CliCommand with ScanReport {
  InitCommand(ConsoleStrings strings) : super(strings) {
    argParser.addFlag(optScan, negatable: false, help: strings.optInitScanHelp);
  }

  @override
  String get name => 'init';

  @override
  String get description => strings.initDescription;

  @override
  String get invocation => '$executableName $name';

  bool get _scan => argResults![optScan] as bool;

  @override
  Future<int> run() async {
    if (rest.isNotEmpty) usageException(strings.takesNoArguments(name));

    final root = workspacePath;
    if (isWorkspace(root)) {
      return fail(
        exitRejected,
        ConsoleFailure.alreadyWorkspace,
        strings.alreadyWorkspace(root),
        subject: root,
      );
    }
    if (!Directory(root).existsSync()) {
      return fail(
        exitNoWorkspace,
        ConsoleFailure.folderMissing,
        strings.folderMissing(root),
        subject: root,
      );
    }

    return withDatabase(root, (db) async {
      if (!await _create(db)) {
        return fail(
          exitIoError,
          ConsoleFailure.workspaceCreateFailed,
          strings.workspaceCreateFailed(root),
          subject: root,
        );
      }

      // 사람용은 훑기 **전에** 만든 것을 알린다 — 훑다 실패해도 관리 폴더는 이미
      // 섰으므로, 다시 `init`할 것이 아니라 `scan`할 차례임을 알아야 한다. 기계용은
      // 실패 사유(`workspaceUnreadable`)가 만들기 실패와 갈려 같은 것을 말한다.
      if (!asJson) stdout.writeln(strings.workspaceCreated(root));
      if (_scan) return scanAndReport(root, db);
      if (asJson) writeJson({_kRoot: root});
      return exitOk;
    });
  }

  /// 태그 DB를 만들고 스키마를 세운다. 만들지 못했으면 거짓이다.
  ///
  /// 연결은 처음 쓸 때 열리므로 질의 하나로 연다 — 그때 `.filetagger/`와 DB 파일이
  /// 생기고 스키마가 선다. 앱이 폴더를 열 때 거치는 것과 같은 길이다.
  Future<bool> _create(AppDatabase db) async {
    try {
      await db.customSelect('SELECT 1').get();
      return true;
    } on Exception {
      return false;
    }
  }
}

/// 만든 뒤 곧바로 한 번 훑는 옵션.
const String optScan = 'scan';

const String _kRoot = 'root';

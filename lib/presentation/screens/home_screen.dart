import 'dart:io' show FileSystemException;
import 'dart:ui' show AppExitType;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

import '../../core/platform.dart';
import '../../data/db/schema_probe.dart';
import '../../data/fs/default_app_opener.dart';
import '../../data/fs/node_renamer.dart';
import '../../data/fs/reveal_in_file_manager.dart';
import '../../data/commands/command_export.dart';
import '../../data/commands/command_json.dart';
import '../../data/commands/file_command_environment.dart';
import '../../data/thumbnails/ui_image_downscaler.dart';
import '../../domain/entities/assigned_tag.dart';
import '../../domain/entities/external_tag_command.dart';
import '../../domain/entities/file_node.dart';
import '../../domain/entities/file_tree_node.dart';
import '../../domain/entities/folder_manage_mode.dart';
import '../../domain/entities/nested_merge_resolution.dart';
import '../../domain/entities/scan_progress.dart';
import '../../domain/entities/system_tag.dart';
import '../../domain/entities/tag_definition.dart';
import '../../domain/entities/tag_value_type.dart';
import '../../domain/entities/view_mode.dart';
import '../../domain/entities/workspace_view_settings.dart';
import '../../domain/repositories/workspace_scanner.dart';
import '../../domain/usecases/apply_external_commands.dart';
import '../../domain/usecases/export_tag_commands.dart';
import '../../domain/usecases/folder_index_scope.dart';
import '../../l10n/system_tag_names.dart';
import '../../l10n/app_localizations.dart';
import '../commands/app_commands.dart';
import '../commands/command_scope.dart';
import '../common/ctrl_wheel_zoom.dart';
import '../common/file_detail_view.dart';
import '../common/file_icon_view.dart';
import '../common/file_list_view.dart';
import '../common/flat_tree.dart';
import '../common/navigation_cursor.dart';
import '../common/pointer_presence.dart';
import '../common/preview_split.dart';
import '../common/scan_progress_label.dart';
import '../common/selection_controller.dart';
import '../common/type_ahead.dart';
import '../providers/database_provider.dart';
import '../providers/file_node_provider.dart';
import '../providers/file_view_provider.dart';
import '../providers/nested_workspace_provider.dart';
import '../providers/node_reveal_provider.dart';
import '../providers/page_row_step_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/system_tag_provider.dart';
import '../providers/tag_provider.dart';
import '../providers/thumbnail_provider.dart';
import '../providers/workspace_provider.dart';
import '../tag_visuals.dart';
import '../shells/command_context_menu.dart';
import '../shells/desktop_shell.dart';
import '../shells/menu_model.dart';
import '../shells/mobile_sheets.dart';
import '../shells/mobile_shell.dart';
import '../widgets/app_about_dialog.dart';
import '../widgets/dialog_utils.dart';
import '../widgets/export_dialog.dart';
import '../widgets/import_result_dialog.dart';
import '../widgets/folder_manage_menu.dart';
import '../widgets/help_dialog.dart';
import '../widgets/keyword_dialog.dart';
import '../widgets/name_tag_dialog.dart';
import '../widgets/subtitle_tag_dialog.dart';
import '../widgets/preview_pane.dart';
import '../widgets/reconnect_dialog.dart';
import '../widgets/tag_assign_dialog.dart';
import '../widgets/tag_manage_dialog.dart';
import '../widgets/tag_order_dialog.dart';
import '../widgets/tag_value_prompt.dart';
import '../widgets/thumbnail_tag_dialog.dart';
import '../widgets/type_ahead_overlay.dart';
import '../widgets/update_check_dialog.dart';
import 'tag_management_screen.dart';

/// 커서 세로 이동이 선택을 어떻게 함께 바꾸는지: single=그 항목만, range=앵커에서
/// 범위, cursorOnly=선택 불변(커서만).
enum _CursorMove { single, range, cursorOnly }

/// 관리 폴더를 열어 스캔한 파일/폴더 목록을 보여주는 메인 화면.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  bool _scanning = false;
  bool _picking = false;

  /// watcher가 트리거한 백그라운드 재스캔이 진행 중인지. 전면 스피너를 띄우지
  /// 않으며(_scanning과 별개), 재스캔 중복 실행을 막는 데 쓴다. 대신 상태표시줄에
  /// 표시해, 목록이 저절로 바뀌는 동안 사용자가 "지금 뭔가 돌고 있다"를 알 수 있게 한다.
  bool _backgroundScanning = false;

  /// 진행 중인 스캔이 마지막으로 알려 온 진행 상태. 스캔이 없으면 null이다.
  /// 큰 폴더에서 스캔이 멈춘 것처럼 보이지 않도록 화면에 그대로 보여 준다.
  ScanProgress? _scanProgress;

  /// 지금 유효한 워크스페이스의 세대. 폴더를 닫거나 다른 폴더를 열 때마다 올라간다.
  ///
  /// 스캔은 시작할 때의 세대를 쥐고 있다가 끝날 때 다시 비교한다. 세대가 달라졌으면
  /// **화면 상태도 후속 작업도 건드리지 않는다** — 그 결과는 이미 없는 폴더의 것이라,
  /// 늦게 도착해 새 폴더의 진행 표시를 지우면 안 된다.
  int _workspaceEpoch = 0;

  /// 지금 도는 스캔들의 취소 손잡이. 수동 스캔과 백그라운드 재스캔이 겹칠 수 있어
  /// 하나가 아니라 집합으로 쥔다.
  final Set<ScanCancellation> _activeScans = {};

  /// 프리뷰 창을 목록 옆(또는 위)에 표시할지. 보기 토글로 전환한다.
  bool _previewVisible = true;

  /// 도구모음의 조건 프리셋·필터·정렬·그룹 줄을 보일지(데스크톱 '보기' 메뉴 토글).
  /// 숨겨도 조건·기준 자체는 그대로 적용된다 — 자리만 접는다(프리셋도 지워지지 않는다).
  bool _presetBarVisible = true;
  bool _filterBarVisible = true;
  bool _sortBarVisible = true;
  bool _groupBarVisible = true;

  /// 목록 행에서 태그를 프리뷰처럼 바로 고칠 수 있게 할지(데스크톱 '보기' 메뉴 토글).
  bool _listEditEnabled = false;

  /// 모바일 선택 모드(롱프레스로 진입, 선택이 비면 빠져나온다). 이 동안 탭은
  /// 프리뷰 대신 선택 토글이 되고 행 끝에 체크박스가 붙는다. 데스크톱은 보조키로
  /// 다중 선택하므로 늘 false다.
  bool _selectionMode = false;

  /// 지금 재스캔을 걸 수 없는지. 이미 도는 스캔이 있거나 폴더 선택기가 떠 있으면
  /// 다시 걸 자리가 아니다.
  ///
  /// **폴더 열기·닫기는 여기 매이지 않는다** — 스캔이 도는 동안에도 폴더를 바꾸거나
  /// 닫을 수 있어야 하고(그러지 못하면 큰 폴더에서 앱을 끄는 수밖에 없다), 진행 중인
  /// 스캔은 취소로 접는다.
  bool get _busy => _scanning || _picking;

  @override
  void dispose() {
    // 화면이 사라지면 스캔 결과를 받을 자리도 없다. 남겨 두면 isolate가 끝날 때까지
    // 디스크를 계속 두드린다.
    for (final cancel in _activeScans) {
      cancel.cancel();
    }
    _activeScans.clear();
    super.dispose();
  }

  Future<void> _openFolder() async {
    // 스캔 중에도 열 수 있다 — 막는 것은 피커가 이미 떠 있는 경우뿐이다.
    if (_picking) return;
    // 피커가 닫힐 때까지 트리거를 비활성화해 재진입(중복 다이얼로그)을 막는다.
    setState(() => _picking = true);
    String? path;
    try {
      path = await getDirectoryPath();
    } finally {
      if (mounted) setState(() => _picking = false);
    }
    if (path == null) return;
    await _openWorkspace(path);
  }

  /// 폴더를 현재 워크스페이스로 열고, 최근 목록을 갱신한 뒤 스캔한다. 앞 폴더를
  /// 스캔하는 중이었으면 그것을 먼저 접는다.
  Future<void> _openWorkspace(String path) async {
    _endWorkspace();
    _clearSelection();
    ref.read(workspaceRootProvider.notifier).state = path;
    await ref.read(recentFoldersProvider.notifier).touch(path);
    await _scan();
  }

  /// 현재 열린 폴더를 닫고 최근 폴더 목록(메인)으로 돌아간다. 워크스페이스 루트를
  /// 비우면 DB·목록·보기 설정(펼침 상태 포함) provider가 자동으로 해제·초기화된다.
  /// 화면 로컬 상태(선택)는 여기서 함께 비운다.
  void _closeWorkspace() {
    if (_picking) return;
    _endWorkspace();
    _clearSelection();
    ref.read(workspaceRootProvider.notifier).state = null;
  }

  /// 지금 폴더에 매인 작업을 모두 접는다(폴더를 닫거나 다른 폴더로 옮겨 갈 때).
  ///
  /// 세대를 올려 **이미 도는 스캔의 결과 반영 자격을 먼저 뺏고**, 그다음 취소를
  /// 보낸다. 순서가 중요하다 — 취소 신호가 isolate에 닿기까지는 시간이 걸리는데,
  /// 그 사이에 스캔이 제 힘으로 끝나 버려도 세대가 이미 달라 아무것도 건드리지
  /// 못한다. 진행 표시는 여기서 곧바로 걷는다(닫았는데 스피너가 남으면 안 된다).
  void _endWorkspace() {
    _workspaceEpoch++;
    for (final cancel in _activeScans) {
      cancel.cancel();
    }
    _activeScans.clear();
    _scanning = false;
    _backgroundScanning = false;
    _scanProgress = null;
    if (mounted) setState(() {});
  }

  Future<void> _scan() async {
    final usecase = ref.read(scanWorkspaceProvider);
    final root = ref.read(workspaceRootProvider);
    if (usecase == null || root == null) return;

    final epoch = _workspaceEpoch;
    final cancel = ScanCancellation();
    _activeScans.add(cancel);
    // **표시를 먼저 세운다.** 설정을 기다리는 동안에도, 앞 스캔이 접히기를 기다리는
    // 동안에도 이 스캔은 이미 예약된 것이다 — 그 사이에 들어온 조용한 재스캔이 이
    // 플래그를 보고 물러나야 같은 폴더를 겹쳐 훑지 않는다.
    setState(() {
      _scanning = true;
      _scanProgress = null;
    });
    try {
      // **저장된 보기 설정이 실린 뒤에 모드를 읽는다.** 폴더를 열면 곧바로 여기로
      // 오는데 그때 설정은 아직 디스크에서 오는 중이고, 기다리지 않으면 기본값
      // (비재귀)으로 훑어 하위가 통째로 인덱싱 범위 밖이 된다 — 태그가 붙어 있어도
      // 정리된다.
      await ref.read(viewSettingsProvider.notifier).ensureLoaded();
      if (!mounted || epoch != _workspaceEpoch) return;
      final result = await usecase(
        root,
        rootManageMode: ref.read(rootManageModeProvider),
        cancel: cancel,
        onProgress: (progress) => _reportScanProgress(epoch, progress),
      );
      if (!mounted || epoch != _workspaceEpoch) return;
      await _reconcileNestedDecisions(result.nestedFiletaggerDirs);
    } on ScanCancelledException {
      // 실패가 아니라 우리가 시킨 중단이다 — 알릴 것이 없다.
    } on WorkspaceUnreadableException catch (e) {
      // 원인이 분명한 실패라 예외 원문 대신 무엇이 일어났는지로 알린다. 정합이 돌지
      // 않았으므로 태그도 목록도 그대로임을 함께 말해 준다.
      if (mounted && epoch == _workspaceEpoch) {
        _showSnack(
          AppLocalizations.of(context).homeScanRootUnreadable(e.workspaceRoot),
        );
      }
    } catch (e) {
      if (mounted && epoch == _workspaceEpoch) {
        _showSnack(AppLocalizations.of(context).homeScanFailed('$e'));
      }
    } finally {
      _activeScans.remove(cancel);
      // 폴더가 바뀐 뒤라면 진행 표시는 새 스캔의 것이다 — 걷어 내면 안 된다.
      if (mounted && epoch == _workspaceEpoch) {
        setState(() {
          _scanning = false;
          _scanProgress = null;
        });
      }
    }
  }

  /// 스캐너가 알려 온 진행 상태를 화면에 반영한다. 보고 간격은 스캐너가 조절하므로
  /// 여기서는 그대로 받아 그린다. 화면이 사라진 뒤나 폴더가 바뀐 뒤에 온 보고는
  /// 버린다 — 취소가 isolate에 닿기까지 남은 보고가 더 건너올 수 있다.
  void _reportScanProgress(int epoch, ScanProgress progress) {
    if (!mounted || epoch != _workspaceEpoch) return;
    setState(() => _scanProgress = progress);
  }

  /// watcher가 감지한 디스크 변화에 맞춰 조용히 재스캔한다. 전면 스피너를 띄우지
  /// 않고(목록은 Drift 스트림으로 갱신됨), 병합 프롬프트도 반복하지 않는다.
  /// 다른 스캔이 진행 중이면 건너뛴다(다음 변화 신호가 다시 트리거한다).
  Future<void> _backgroundScan() async {
    if (_scanning || _backgroundScanning) return;
    final usecase = ref.read(scanWorkspaceProvider);
    final root = ref.read(workspaceRootProvider);
    if (usecase == null || root == null) return;

    final epoch = _workspaceEpoch;
    final cancel = ScanCancellation();
    _activeScans.add(cancel);
    // 전면 스캔과 같은 이유로 플래그를 먼저 세운다 — 기다리는 동안 들어온 다음 변화
    // 신호가 이것을 보고 물러난다.
    setState(() {
      _backgroundScanning = true;
      _scanProgress = null;
    });
    try {
      // 전면 스캔과 같은 이유로 설정이 실릴 때까지 기다린다 — watcher 신호는 폴더를
      // 연 직후에도 온다.
      await ref.read(viewSettingsProvider.notifier).ensureLoaded();
      if (!mounted || epoch != _workspaceEpoch) return;
      await usecase(
        root,
        rootManageMode: ref.read(rootManageModeProvider),
        cancel: cancel,
        onProgress: (progress) => _reportScanProgress(epoch, progress),
      );
    } catch (_) {
      // 백그라운드 재스캔 실패·취소는 조용히 무시한다(다음 변화 때 재시도).
    } finally {
      _activeScans.remove(cancel);
      if (epoch != _workspaceEpoch) {
        // 폴더가 바뀐 뒤다 — 화면 상태는 이미 새 폴더의 것이라 손대지 않는다.
      } else if (mounted) {
        setState(() {
          _backgroundScanning = false;
          _scanProgress = null;
        });
      } else {
        _backgroundScanning = false;
      }
    }
  }

  void _clearSelection() {
    ref.read(selectionControllerProvider.notifier).clear();
    ref.read(navigationCursorProvider.notifier).clear();
    _exitSelectionMode();
  }

  void _exitSelectionMode() {
    if (_selectionMode && mounted) setState(() => _selectionMode = false);
  }

  /// 선택을 개별 토글한다(체크박스·롱프레스·Ctrl 클릭). 마지막 선택이 풀리면
  /// 모바일 선택 모드에서 함께 빠져나온다.
  void _toggleNode(int id) {
    ref.read(selectionControllerProvider.notifier).toggle(id);
    if (ref.read(selectionControllerProvider).isEmpty) _exitSelectionMode();
  }

  /// 폴더 펼침/접힘을 뒤집는다(워크스페이스 보기 설정에 저장된다).
  void _toggleExpand(String path) =>
      ref.read(viewSettingsProvider.notifier).toggleExpandedFolder(path);

  /// 표시 중인(펼쳐진) 모든 행을 선택한다. 표시 순서는 목록 렌더와 같은
  /// [flatTreeProvider]에서 얻어 Shift 범위 선택과 어긋나지 않게 한다.
  void _selectAll() {
    final ids = _orderedNodeIds();
    ref.read(selectionControllerProvider.notifier).selectAll(ids);
    if (ids.isEmpty) {
      _exitSelectionMode();
    } else if (!isDesktopPlatform && !_selectionMode) {
      setState(() => _selectionMode = true);
    }
  }

  /// [node]를 OS로 연다. 파일은 확장자에 OS가 연결해 둔 앱으로 실행하고, 폴더는 파일
  /// 관리자에서 그 폴더 안을 연다('탐색기에서 열기'와 같다). 키워드·연결 끊긴 노드는
  /// 디스크에 자리가 없어 열 것이 없다(무동작 — 명령도 비활성이다).
  Future<void> _openNode(FileNode node) async {
    if (node.isMissing || node.isKeyword) return;
    final l10n = _l10n;
    final root = ref.read(workspaceRootProvider);
    if (root == null) return;
    if (node.isDirectory) {
      await _reveal(root, node);
      return;
    }
    final opened = await const DefaultAppOpener().open(
      workspaceRoot: root,
      relPath: node.path,
    );
    if (!opened) _showSnack(l10n.homeNoAppForFile(node.name));
  }

  /// 선택한 단일 항목을 연다(Enter·메뉴).
  Future<void> _openSelected() async {
    final node = _singleExistingSelected;
    if (node != null) await _openNode(node);
  }

  /// 선택한 폴더의 펼침/접힘을 뒤집는다(메뉴·전용 단축키). 방향이 정해진 펼치기·접기는
  /// [_expandCursorRow]·[_collapseCursorRow]가 맡는다.
  void _toggleExpandSelected() {
    final node = _expandableSelected;
    if (node != null) _toggleExpand(node.path);
  }

  /// 커서(없으면 단일 선택)가 놓인 행의 펼침 키. 그룹 헤더면 합성 키, 폴더면 경로다.
  /// 펼칠 것이 없는 행(파일·자식 없는 폴더·빈 헤더)이면 null.
  String? _expandKeyAtCursor() {
    final flat = _currentFlat();
    if (flat == null) return null;
    final i = _cursorRowIndex(flat);
    if (i < 0 || i >= flat.rows.length) return null;
    final row = flat.rows[i];
    return row.expandable ? row.expandKey : null;
  }

  /// 오른쪽 방향키가 부르는 펼치기. 이미 펼쳐져 있으면 아무 일도 하지 않는다 —
  /// 토글이 아니라 방향이 뜻을 갖는 트리 관용이다.
  void _expandCursorRow() {
    final key = _expandKeyAtCursor();
    if (key == null) return;
    if (ref.read(expandedFoldersProvider).contains(key)) return;
    _toggleExpand(key);
    _requestCursorReveal();
  }

  /// 커서는 그대로인데 목록 모양이 바뀌는 자리에서, 커서 행을 다시 화면에 붙들어 둔다.
  /// 여닫으면 행이 무더기로 생기거나 사라져 스크롤 위치가 밀리고, 그 바람에 커서 행이
  /// 화면 밖으로 나가면 무엇을 가리키고 있었는지 알 수 없게 된다. 이미 보이는 행이면
  /// 목록이 아무 일도 하지 않으므로 넉넉히 불러도 된다.
  void _requestCursorReveal() =>
      ref.read(navigationCursorProvider.notifier).requestReveal();

  /// 왼쪽 방향키의 첫 뜻인 접기. 커서 행이 지금 펼쳐져 보이면 접고 true를 낸다.
  /// 접을 것이 없으면 false라 부르는 쪽이 상위로 올라간다.
  ///
  /// 필터가 걸려 목록이 통째로 펴진 동안에는 접지 않는다 — 접어 봐야 화면이 그대로라
  /// 왼쪽 키가 죽은 것처럼 보이므로, 그 상태에서는 상위 이동에 자리를 내준다.
  bool _collapseCursorRow() {
    final flat = _currentFlat();
    if (flat == null) return false;
    final i = _cursorRowIndex(flat);
    if (i < 0) return false;
    final row = flat.rows[i];
    if (!row.expandable || !row.expanded) return false;
    if (!ref.read(fileFilterProvider).isEmpty) return false;
    _toggleExpand(row.expandKey);
    _requestCursorReveal();
    return true;
  }

  /// 왼쪽 방향키의 두 번째 뜻: 커서를 그 행이 속한 **상위 행**(그룹 헤더, 폴더 계층을
  /// 쓸 때는 폴더)으로 올린다. 최상위 행이라 올라갈 자리가 없으면 아무 일도 하지 않는다.
  void _moveCursorToParentRow() {
    final flat = _currentFlat();
    if (flat == null) return;
    final parent = parentRowIndex(flat.rows, _cursorRowIndex(flat));
    if (parent < 0) return;
    _placeCursorOnRow(flat, parent);
  }

  /// 여럿을 골라 둔 채로 왼쪽 방향키를 눌렀을 때의 뜻: **선택을 풀고 첫 선택 노드가
  /// 속한 상위 행**(대개 그룹 헤더)으로 커서를 올린다. 처리했으면 true.
  ///
  /// 고른 것이 여럿이면 접기·올라가기가 어느 행을 기준으로 삼을지 정해지지 않는데,
  /// 표시 순서의 **첫 노드**로 못박으면 서로 다른 그룹에 걸쳐 골랐어도 갈 곳이 하나가
  /// 된다([FlatTree.firstRowIndexOfAny]). 골라 둔 것을 훑고 나서 그 묶음 밖으로
  /// 나오는 길이라, 접기보다 앞에 둔다.
  ///
  /// 올라갈 상위 행이 없으면(첫 선택이 최상위 행) **선택을 건드리지 않고** false를
  /// 돌려준다 — 커서가 눈에 보이게 움직이지도 않았는데 선택만 사라지면, 되돌릴 수 없는
  /// 손실로 보인다.
  bool _escapeMultiSelectionToParentRow() {
    if (ref.read(selectionControllerProvider).length < 2) return false;
    final flat = _currentFlat();
    if (flat == null) return false;
    final first = flat.firstRowIndexOfAny(
      ref.read(selectionControllerProvider).selectedIds,
    );
    if (first < 0) return false;
    final parent = parentRowIndex(flat.rows, first);
    if (parent < 0) return false;
    _placeCursorOnRow(flat, parent);
    return true;
  }

  /// [flat]의 [rowIndex] 행에 커서를 놓고 선택도 그 행으로 맞춘다 — 노드 행이면 그것만
  /// 선택하고(골라 둔 것이 여럿이었어도 이 하나로 줄어든다), 그룹 헤더 행이면 비운다.
  ///
  /// 헤더에서 비우는 것은 "고를 수 없어서 아무것도 고르지 못했다"는 결과다. 커서 이동은
  /// 선택도 함께 옮기는 것이 규칙인데 헤더만 예외로 이전 선택을 남겨 두면, 커서와 선택이
  /// 서로 다른 행에 남아 어느 것이 지금 자리인지 알 수 없게 된다.
  void _placeCursorOnRow(FlatTree flat, int rowIndex) {
    final row = flat.rows[rowIndex];
    final cursorCtl = ref.read(navigationCursorProvider.notifier);
    final selCtl = ref.read(selectionControllerProvider.notifier);
    final nodeIndex = row.nodeIndex;
    if (nodeIndex == null) {
      cursorCtl.moveToHeader(row.expandKey);
      selCtl.clear();
      return;
    }
    final id = flat.nodes[nodeIndex].id;
    if (id == null) return;
    cursorCtl.moveTo(id);
    selCtl.selectSingle(id);
  }

  /// [node]의 프리뷰를 드러낸다. 분할이 가능한 폭이면 분할 창을 켜고, 좁으면
  /// 바텀시트로 띄운다.
  void _showPreview(FileNode node) {
    if (_splitAllowed) {
      if (!_previewVisible) setState(() => _previewVisible = true);
      return;
    }
    _showPreviewSheet(node);
  }

  Future<void> _showPreviewSheet(FileNode node) {
    return showPreviewSheet(
      context,
      preview: PreviewPane(
        node: node,
        selectedCount: 1,
        onEditAssignment: _editAssignmentFromList,
        onRemoveAssignment: _removeAssignment,
        onAddTag: () => _addTagToNode(node),
      ),
    );
  }

  /// 프리뷰를 목록 옆에 나란히 둘 만한 폭인지. 데스크톱은 창을 줄여도 분할을
  /// 유지한다(분할선을 끌어 프리뷰를 접을 수 있으므로).
  bool get _splitAllowed =>
      isDesktopPlatform || prefersSplitPane(MediaQuery.sizeOf(context).width);

  /// 분할 프리뷰가 지금 화면에 떠 있는지(좁은 폭에서는 시트가 대신한다).
  bool get _splitVisible => _previewVisible && _splitAllowed;

  /// '프리뷰 보기' 명령. 분할을 쓸 수 없는 폭에서는 단일 선택의 프리뷰 시트를 연다.
  void _togglePreview() {
    if (!_splitAllowed) {
      final node = _singleSelectedNode;
      if (node != null) _showPreviewSheet(node);
      return;
    }
    setState(() => _previewVisible = !_previewVisible);
  }

  /// 도구모음의 조건 줄을 접었다 편다. 조건은 그대로 적용된 채 자리만 감춘다.
  void _toggleFilterBar() =>
      setState(() => _filterBarVisible = !_filterBarVisible);

  void _toggleSortBar() => setState(() => _sortBarVisible = !_sortBarVisible);

  /// 도구모음의 그룹 기준 줄을 접었다 편다. 기준은 그대로 적용된 채 자리만 감춘다.
  void _toggleGroupBar() =>
      setState(() => _groupBarVisible = !_groupBarVisible);

  /// 도구모음의 조건 프리셋 줄을 접었다 편다. 저장된 프리셋은 그대로 남는다.
  void _togglePresetBar() =>
      setState(() => _presetBarVisible = !_presetBarVisible);

  /// 목록 행의 태그를 프리뷰처럼 바로 고칠 수 있게 켜고 끈다.
  void _toggleListEdit() =>
      setState(() => _listEditEnabled = !_listEditEnabled);

  /// 행 탭/클릭 해석. 보조키가 눌려 있으면 플랫폼과 무관하게 탐색기식으로 읽는다
  /// (Shift=범위, Ctrl/Cmd=개별 토글) — 모바일에 하드웨어 키보드를 붙인 경우의
  /// 입력 적응이다. 보조키가 없으면 데스크톱은 단일 선택, 모바일은 선택 모드일 때만
  /// 토글하고 아니면 단일 선택 후 프리뷰를 연다. 선택 상태 변경은
  /// [SelectionController]에 위임한다.
  void _onTapNode(List<FileNode> items, int index) {
    final node = items[index];
    final id = node.id;
    if (id == null) return;
    // 선택을 어떻게 바꾸든 커서는 늘 누른 행으로 간다. 커서는 선택과 별개지만 "지금 이
    // 행"을 가리키는 것은 같아서, 옮겨 두지 않으면 다음 방향키가 옛 자리에서 출발해
    // 선택이 엉뚱한 곳으로 뛴다(눌러 놓고 방향키를 누르면 화면 밖으로 사라진다).
    ref.read(navigationCursorProvider.notifier).moveTo(id);
    final keys = HardwareKeyboard.instance;
    final controller = ref.read(selectionControllerProvider.notifier);

    if (keys.isShiftPressed) {
      controller.selectRange(_orderedIdsOf(items), id);
      return;
    }
    if (keys.isControlPressed || keys.isMetaPressed) {
      _toggleNode(id);
      return;
    }
    if (_selectionMode) {
      _toggleNode(id);
      return;
    }
    controller.selectSingle(id);
    if (!isDesktopPlatform && !node.isDirectory) _showPreview(node);
  }

  /// 목록 보기의 그룹 헤더 행 탭. 커서를 그 행으로 옮기고, 선택은 아래 규칙을 따른다.
  void _onTapHeader(String expandKey) {
    ref.read(navigationCursorProvider.notifier).moveToHeader(expandKey);
    _onTapHeaderTile();
  }

  /// 그룹 헤더 탭이 **선택에** 남기는 결과: 골라 둔 것을 비운다 — 단일 탭은 "이것만
  /// 고른다"는 뜻이고, 헤더는 고를 수 없으니 고르려다 아무것도 고르지 못한 결과만 남는다.
  /// 방향키로 헤더에 올라섰을 때와 같은 규칙이다([_moveCursor]).
  ///
  /// 보조키를 짚었으면(범위·개별 토글) 단일 선택의 뜻이 아니므로 선택을 건드리지 않고,
  /// 모바일 선택 모드의 탭도 토글이라 고르던 것을 지우지 않는다. 커서는 뷰마다 제 것을
  /// 쥐고 있어(목록은 provider, 아이콘 보기는 자기 상태) 각자 옮기고, 여기서는 두 보기가
  /// 나눠 쓰는 선택 규칙만 맡는다.
  void _onTapHeaderTile() {
    final keys = HardwareKeyboard.instance;
    if (keys.isShiftPressed || keys.isControlPressed || keys.isMetaPressed) {
      return;
    }
    if (_selectionMode) return;
    ref.read(selectionControllerProvider.notifier).clear();
  }

  /// 행 롱프레스: 선택 모드로 들어가며 그 행을 선택에 넣는다(모바일 전용).
  void _onLongPressNode(List<FileNode> items, int index) {
    final id = items[index].id;
    if (id == null) return;
    if (!_selectionMode) setState(() => _selectionMode = true);
    _toggleNode(id);
  }

  List<int> _orderedIdsOf(List<FileNode> items) => [
    for (final n in items)
      if (n.id != null) n.id!,
  ];

  // ── 키보드 목록·태그 내비게이션 ──────────────────────────────────────────
  // 커서(navigationCursorProvider)는 선택과 별개의 "지금 방향키가 가리키는 자리"다.
  // 목록 보기에서만 의미가 있어(좌우 태그 이동은 칩이 행에 늘어선 목록 전용) 명령
  // 활성도 목록 보기로 가둔다.

  /// 지금 표시 중인 평면 트리(목록 렌더가 쓰는 것과 같은 것). 아직 없으면 null.
  FlatTree? _currentFlat() => ref.read(flatTreeProvider).valueOrNull;

  /// 표시 순서의 선택 가능한 노드 id들(커서 세로 이동·범위 선택의 순서 기준).
  List<int> _orderedNodeIds() => _currentFlat()?.nodeIds ?? const [];

  /// [nodeId] 행에 보이는 태그(표시 순서·표시 술어를 목록 행과 똑같이 적용).
  List<AssignedTag> _visibleTagsOf(int nodeId) => visibleOrderedTags(
    ref.read(effectiveAssignmentsByFileProvider)[nodeId] ?? const [],
    ref.read(effectiveTagDisplayOrderProvider),
    ref.read(tagChipVisibleProvider),
  );

  FileNode? _nodeById(int id) => ref.read(fileNodesByIdProvider)[id];

  /// 커서가 놓인 표시 행의 인덱스. 커서가 없으면 단일 선택 행을 기준으로 삼고, 그것도
  /// 없으면 -1. 노드는 **첫 등장**을 기준으로 한다(다중값 그룹에선 같은 노드가 여러
  /// 버킷에 나온다 — 선택의 앵커 해석과 같은 근사).
  int _cursorRowIndex(FlatTree flat) {
    final cursor = ref.read(navigationCursorProvider);
    final headerKey = cursor.headerKey;
    if (headerKey != null) {
      return flat.rows.indexWhere(
        (r) => r.nodeIndex == null && r.expandKey == headerKey,
      );
    }
    final id =
        cursor.nodeId ?? ref.read(selectionControllerProvider).singleOrNull;
    if (id == null) return -1;
    return flat.rows.indexWhere((r) {
      final i = r.nodeIndex;
      return i != null && flat.nodes[i].id == id;
    });
  }

  /// 커서를 세로로 [delta]칸(위 -1/아래 +1) 옮긴다. [mode]에 따라 선택도 함께
  /// 바꾼다: single=그 항목만 선택, range=앵커에서 범위 선택, cursorOnly=선택 불변.
  ///
  /// 이동 단위는 노드가 아니라 **표시 행**이라 그룹 헤더도 지나간다. 헤더는 선택 대상이
  /// 아니므로 거기 서면 아무것도 선택되지 않는데, 단일 이동일 때는 **골라 둔 것을
  /// 비운다** — "이 행만 고른다"고 했다가 고를 수 없는 자리에 선 결과다. 범위 선택은
  /// 헤더를 건너뛰며 이어져야 하고 커서만 이동은 애초에 선택을 건드리지 않으므로, 그 둘은
  /// 헤더에서도 선택을 그대로 둔다.
  /// Page Up/Down. 창에 담기는 **행 수만큼** 옮긴다 — 행 높이가 고르지 않아 그 수는
  /// 자리마다 다르고, 셈하려면 창 크기와 사이 행들의 실제 길이를 알아야 한다. 그것을 아는
  /// 것은 목록 위젯이라 셈만 받아 오고([pageRowStepProvider]) 커서·선택은 여기서 옮긴다.
  void _movePageCursor(int delta, _CursorMove mode) {
    final flat = _currentFlat();
    if (flat == null || flat.rows.isEmpty) return;
    final step = ref.read(pageRowStepProvider).step;
    final index = _cursorRowIndex(flat);
    // 목록이 아직 서지 않았거나 커서가 없으면 방향키와 같이 진입점을 고른다.
    if (step == null || index < 0) {
      _moveCursor(delta, mode);
      return;
    }
    final target = step(index, delta);
    if (target == null || target == index) return;
    _moveCursor(target - index, mode);
  }

  void _moveCursor(int delta, _CursorMove mode) {
    final flat = _currentFlat();
    if (flat == null || flat.rows.isEmpty) return;
    final next = stepRowCursor(_cursorRowIndex(flat), flat.rows.length, delta);
    if (next < 0 || next >= flat.rows.length) return;
    final row = flat.rows[next];
    final cursorCtl = ref.read(navigationCursorProvider.notifier);
    final nodeIndex = row.nodeIndex;
    if (nodeIndex == null) {
      cursorCtl.moveToHeader(row.expandKey);
      if (mode == _CursorMove.single) {
        ref.read(selectionControllerProvider.notifier).clear();
      }
      return;
    }
    final id = flat.nodes[nodeIndex].id;
    if (id == null) return;
    cursorCtl.moveTo(id);
    final selCtl = ref.read(selectionControllerProvider.notifier);
    switch (mode) {
      case _CursorMove.single:
        selCtl.selectSingle(id);
      case _CursorMove.range:
        selCtl.selectRange(flat.nodeIds, id);
      case _CursorMove.cursorOnly:
        break;
    }
  }

  /// 좌우 방향키. Enter처럼 커서 위치로 뜻이 갈린다 — 태그 칸에 들어가 있으면 칸을
  /// 옮기고, 행 레벨이면 트리 관용대로 펼치기·접기다. 첫 칸에서 왼쪽은 행 레벨로
  /// 돌아오므로 한 번 더 누르면 접기가 된다.
  ///
  /// 왼쪽은 두 뜻을 사다리처럼 잇는다: 펼쳐진 행이면 접고, **접힌 행이나 펼칠 것이 없는
  /// 행이면 그 행이 속한 상위 행으로 올라간다**. 눌러 나가면 접기와 올라가기가 번갈아
  /// 일어나 그룹 계층을 거슬러 오르고, 최상위에 닿으면 반응이 없다. 단 **여럿을 골라
  /// 두었으면 접기보다 먼저 그 묶음에서 빠져나온다**([_escapeMultiSelectionToParentRow]).
  void _moveCursorHorizontal(int delta) {
    if (ref.read(navigationCursorProvider).tagColumn != null) {
      _moveTag(delta);
      return;
    }
    if (delta > 0) {
      _expandCursorRow();
      return;
    }
    if (_escapeMultiSelectionToParentRow()) return;
    if (_collapseCursorRow()) return;
    _moveCursorToParentRow();
  }

  /// Tab. 커서 행의 태그 칸을 드나든다(행 레벨↔첫 칸). 좌우가 펼침을 맡으므로 태그
  /// 칸으로 들어가는 문은 이 키가 낸다.
  void _toggleTagFocus() {
    final cursor = ref.read(navigationCursorProvider);
    if (cursor.headerKey != null) return; // 헤더 행에는 태그 칸이 없다.
    final nodeId =
        cursor.nodeId ?? ref.read(selectionControllerProvider).singleOrNull;
    if (nodeId == null) return;
    final ctl = ref.read(navigationCursorProvider.notifier);
    if (cursor.nodeId == nodeId && cursor.tagColumn != null) {
      ctl.setTagColumn(null);
      return;
    }
    if (cursor.nodeId != nodeId) ctl.moveTo(nodeId);
    final tags = _visibleTagsOf(nodeId);
    final hasAdd = isDesktopPlatform && _listEditEnabled;
    ctl.setTagColumn(stepTagColumn(null, tags.length, hasAdd, 1));
  }

  /// 커서 행 안에서 태그 칸을 좌우로 [delta]칸 옮긴다. '+' 추가 슬롯은 목록 수정이
  /// 켜진(추가 버튼이 보이는) 때만 닿는다.
  void _moveTag(int delta) {
    final cursor = ref.read(navigationCursorProvider);
    final nodeId =
        cursor.nodeId ?? ref.read(selectionControllerProvider).singleOrNull;
    if (nodeId == null) return;
    final tags = _visibleTagsOf(nodeId);
    final hasAdd = isDesktopPlatform && _listEditEnabled;
    // 커서가 다른 행(또는 없음)이면 이 행에서 새로 시작하므로 현재 칸을 null로 본다.
    final currentColumn = cursor.nodeId == nodeId ? cursor.tagColumn : null;
    final next = stepTagColumn(currentColumn, tags.length, hasAdd, delta);
    final ctl = ref.read(navigationCursorProvider.notifier);
    if (cursor.nodeId != nodeId) ctl.moveTo(nodeId);
    ctl.setTagColumn(next);
  }

  /// 행 레벨 활성(Enter). **그룹화가 노드 종류보다 앞선다** — 펼칠 수 있는 행이면
  /// (그룹 헤더와, 폴더 계층으로 묶였을 때의 폴더) 여닫기 토글이고, 아니면 그 노드를
  /// 연다. 목록 보기의 더블클릭·아이콘 보기의 활성과 같은 규칙이다.
  void _activateCursorRow() {
    final key = _expandKeyAtCursor();
    if (key != null) {
      _toggleExpand(key);
      _requestCursorReveal();
      return;
    }
    _openSelected();
  }

  /// Enter. 태그 칸이면 값 수정('+'이면 태그 추가), 행 레벨이면 커서==단일선택일 때
  /// 활성, 아니면 그 항목을 선택으로 확정한다. 목록 보기가 아니면 곧바로 열기로
  /// 떨어진다(그 뷰들은 펼침이라는 개념이 없거나 자기 활성을 따로 갖는다).
  void _onConfirmCursor() {
    final cursor = ref.read(navigationCursorProvider);
    if (ref.read(viewModeProvider) != ViewMode.list) {
      _openSelected();
      return;
    }
    // 그룹 헤더 행에는 선택도 태그 칸도 없어 여닫기만 뜻이 있다. 커서가 아예 없으면
    // 단일 선택 행을 기준으로 삼는다(_expandKeyAtCursor가 그 폴백을 쥔다).
    final nodeId = cursor.nodeId;
    if (cursor.headerKey != null || nodeId == null) {
      _activateCursorRow();
      return;
    }
    final col = cursor.tagColumn;
    if (col == null) {
      if (ref.read(selectionControllerProvider).singleOrNull == nodeId) {
        _activateCursorRow();
      } else {
        ref.read(selectionControllerProvider.notifier).selectSingle(nodeId);
      }
      return;
    }
    final tags = _visibleTagsOf(nodeId);
    if (col < tags.length) {
      // 시스템 읽기전용 태그는 _editAssignmentFromList가 스스로 무동작 처리한다.
      _editAssignmentFromList(tags[col]);
      return;
    }
    final node = _nodeById(nodeId);
    if (node != null) _addTagToNode(node);
  }

  /// 빠른 탐색(글자를 이어 쳐 그 글자로 시작하는 항목으로 건너뛰기). 커서를 옮기고
  /// 방향키와 같이 그 항목만 선택한다 — 표시 이름 기준이라 이름 태그로 갈아 낀 이름이
  /// 있으면 화면에 보이는 그 글자로 찾는다.
  ///
  /// **접혀 있어 지금 안 보이는 항목도 찾는다** — 대상은 "필터를 통과한 것"이지 "지금
  /// 화면에 있는 것"이 아니다. 그래서 접힘을 무시하고 편 순서로 훑고, 맞은 항목이
  /// 숨어 있으면 그 자리에 이르는 조상(그룹 헤더·폴더)만 펼쳐 드러낸다.
  ///
  /// 목록 보기 전용이다. 아이콘·자세히 보기는 자기 포커스를 쥐고 각자 처리한다(그
  /// 보기가 떠 있는 동안 이 통로로는 글자가 오지 않지만, 포커스가 본문으로 돌아온
  /// 사이에 엉뚱한 목록의 커서를 움직이지 않도록 함께 막는다).
  void _typeAhead(String character) {
    if (ref.read(viewModeProvider) != ViewMode.list) return;
    final roots = ref.read(fileTreeProvider).valueOrNull;
    if (roots == null) return;
    final full = flattenTree(roots, expandedFolders: const {}, expandAll: true);
    if (full.rows.isEmpty) return;
    final displayNames = ref.read(displayNameByIdProvider);
    // 그룹 헤더는 빈 이름으로 넘겨 후보에서 빠지되 자리는 지킨다(인덱스가 행 순서다).
    final names = [
      for (final row in full.rows)
        if (row.item case FileTreeNode(:final node))
          displayNames[node.id] ?? node.name
        else
          '',
    ];
    final target = ref
        .read(typeAheadProvider.notifier)
        .type(character, names: names, current: _typeAheadOrigin(full.rows));
    if (target == null) return;
    final nodeIndex = full.rows[target].nodeIndex;
    if (nodeIndex == null) return; // 헤더는 빈 이름이라 맞을 수 없다.
    final id = full.nodes[nodeIndex].id;
    if (id == null) return;
    _revealRow(full.rows, target, id);
    ref.read(navigationCursorProvider.notifier).moveTo(id);
    ref.read(selectionControllerProvider.notifier).selectSingle(id);
  }

  /// 빠른 탐색이 훑기 시작할 자리: 커서가 놓인 행(그룹 헤더도 포함)의 위치. 커서가
  /// 없으면 단일 선택 행을, 그것도 없으면 -1이라 목록 처음부터 훑는다.
  int _typeAheadOrigin(List<TreeRow> rows) {
    final cursor = ref.read(navigationCursorProvider);
    final headerKey = cursor.headerKey;
    if (headerKey != null) {
      return rows.indexWhere(
        (r) => r.nodeIndex == null && r.expandKey == headerKey,
      );
    }
    final id =
        cursor.nodeId ?? ref.read(selectionControllerProvider).singleOrNull;
    if (id == null) return -1;
    return rows.indexWhere((r) {
      final item = r.item;
      return item is FileTreeNode && item.node.id == id;
    });
  }

  /// 찾은 행이 접힌 조상 아래 숨어 있으면 그 조상들만 펼쳐 드러낸다. 이미 보이는
  /// 행이면 펼침 상태를 건드리지 않는다 — 저장된 펼침 집합이 공연히 불어나지 않게
  /// 하기 위함이다.
  void _revealRow(List<TreeRow> rows, int index, int nodeId) {
    final visible = _currentFlat();
    if (visible != null && visible.nodes.any((n) => n.id == nodeId)) return;
    final keys = ancestorExpandKeys(rows, index);
    if (keys.isEmpty) return;
    ref.read(viewSettingsProvider.notifier).expandFolders(keys);
  }

  /// Ctrl+Enter. 커서 항목을 다중 선택에 넣거나 뺀다(이미 선택돼 있으면 해제). 커서를
  /// Ctrl+방향으로 선택과 떼어 놓은 채 키보드만으로 다중 선택을 구성할 때 쓴다.
  void _toggleCursorSelection() {
    final nodeId = ref.read(navigationCursorProvider).nodeId;
    if (nodeId == null) return;
    ref.read(selectionControllerProvider.notifier).toggle(nodeId);
  }

  /// Delete. 커서가 가리키는 태그를 제거한다(시스템 태그·'+' 슬롯·행 레벨은 무동작).
  void _deleteFocusedTag() {
    final cursor = ref.read(navigationCursorProvider);
    final nodeId = cursor.nodeId;
    final col = cursor.tagColumn;
    if (nodeId == null || col == null) return;
    final tags = _visibleTagsOf(nodeId);
    if (col >= tags.length) return; // '+' 슬롯
    final tag = tags[col];
    if (isSystemTagId(tag.tagDefinitionId)) return; // 시스템 태그는 제거 불가
    _removeAssignment(tag);
    // 마지막 태그를 지우면 남은 마지막 태그로, 다 지웠으면 행 레벨로 물러난다.
    final newCount = tags.length - 1;
    final int? clamped = newCount == 0
        ? null
        : (col >= newCount ? newCount - 1 : col);
    ref.read(navigationCursorProvider.notifier).setTagColumn(clamped);
  }

  /// Ctrl+E. 커서가 가리키는 태그값을 수정한다('+' 슬롯이면 태그 추가). Delete가
  /// 커서 태그를 제거하는 것과 대칭인, 행 레벨 확정(Enter)과 분리된 값 편집 진입점.
  void _editFocusedTag() {
    final cursor = ref.read(navigationCursorProvider);
    final nodeId = cursor.nodeId;
    final col = cursor.tagColumn;
    if (nodeId == null || col == null) return;
    final tags = _visibleTagsOf(nodeId);
    if (col < tags.length) {
      // 시스템 읽기전용 태그는 _editAssignmentFromList가 스스로 무동작 처리한다.
      _editAssignmentFromList(tags[col]);
      return;
    }
    final node = _nodeById(nodeId);
    if (node != null) _addTagToNode(node); // '+' 슬롯
  }

  /// 행 우클릭: 선택 밖의 행이면 그 행만 선택한 뒤(탐색기와 같은 관용) 새 선택
  /// 기준으로 명령 활성 상태를 다시 구해 컨텍스트 메뉴를 띄운다.
  ///
  /// 성격이 같은 조작(키워드 다루기, 폴더 관리 방식)은 **하위 메뉴로 접는다** — 첫 층을
  /// 짧게 두고, 어느 대상에 걸리는 항목인지를 그 이름이 알린다. 키워드 하위 메뉴는 어느
  /// 행에서 눌러도 자리를 지키고(만들기는 선택과 무관하다), 편집·삭제는 우클릭한 것이
  /// 키워드가 아니면 회색으로 남는다 — 항목이 사라졌다 나타나면 어디에 무엇이 있는지
  /// 외울 수 없기 때문이다. 폴더 관리는 폴더가 아닌 행엔 걸 것이 없어 아예 내지 않는다.
  Future<void> _onSecondaryTapNode(
    List<FileNode> items,
    int index,
    Offset globalPosition,
  ) async {
    final node = items[index];
    final id = node.id;
    if (id == null) return;
    final controller = ref.read(selectionControllerProvider.notifier);
    if (!ref.read(selectionControllerProvider).contains(id)) {
      controller.selectSingle(id);
    }

    final handlers = _handlers(
      ref.read(selectionControllerProvider),
      ref.read(workspaceRootProvider) != null,
    );
    final missing = _singleMissingSelected != null;
    final resolved = _resolvedModeOf(node);
    if (!mounted) return;
    await showCommandContextMenu(
      context: context,
      globalPosition: globalPosition,
      handlers: handlers,
      items: [
        const MenuCommand(AppCommandId.openNode),
        const MenuCommand(AppCommandId.toggleExpand),
        const MenuDivider(),
        // 연결 끊긴 노드 하나면 태그 부여 대신 원본 찾기로 안내한다.
        if (missing)
          const MenuCommand(AppCommandId.reconnect)
        else
          const MenuCommand(AppCommandId.assignTags),
        // 고른 것 중에 연결 끊긴 항목이 있을 때만 낸다 — 여럿을 골랐을 때도 닿아야
        // 하므로 단일 선택을 보는 위 조건과 따로 건다.
        if (handlers.removeMissing != null)
          const MenuCommand(AppCommandId.removeMissing),
        // 키워드는 디스크에 자리가 없어 탐색기에서 열 수 없다.
        if (!node.isKeyword)
          const MenuCommand(AppCommandId.revealInFileManager),
        MenuSubmenu(_l10n.menuKeyword, const [
          MenuCommand(AppCommandId.createKeyword),
          MenuCommand(AppCommandId.editKeyword),
          MenuCommand(AppCommandId.deleteKeyword),
        ]),
        if (resolved != null)
          MenuSubmenu(
            _l10n.menuFolderManageOptions,
            folderManageMenuNodes(
              l10n: _l10n,
              resolved: resolved,
              onSelected: (action) => _onFolderManage(node, resolved, action),
            ),
          ),
        const MenuDivider(),
        const MenuCommand(AppCommandId.exportSelection),
        const MenuDivider(),
        const MenuCommand(AppCommandId.selectAll),
        const MenuCommand(AppCommandId.clearSelection),
      ],
    );
  }

  /// 선택이 정확히 하나면 그 노드. 아니면 null.
  FileNode? get _singleSelectedNode {
    final single = ref.read(selectionControllerProvider).singleOrNull;
    if (single == null) return null;
    return _nodeById(single);
  }

  /// 선택이 정확히 연결 끊긴(보존) 노드 하나면 그 노드를 반환한다. 이때
  /// '태그 부여' 자리가 '원본 파일 찾기'로 바뀐다.
  FileNode? get _singleMissingSelected {
    final node = _singleSelectedNode;
    return node != null && node.isMissing ? node : null;
  }

  /// 선택 중 연결이 끊긴 노드들. 하나 이상이면 일괄 제거 명령이 선다(단일 선택만
  /// 보는 [_singleMissingSelected]와 달리 여럿을 한 번에 다룬다).
  List<FileNode> get _missingSelected {
    final selection = ref.read(selectionControllerProvider);
    if (selection.isEmpty) return const [];
    return [
      for (final id in selection.selectedIds)
        if (_nodeById(id) case final node?)
          if (node.isMissing) node,
    ];
  }

  /// 선택이 정확히 디스크에 실재하는 노드 하나면 그 노드. 탐색기에서 열기처럼
  /// 실제 파일을 필요로 하는 명령의 활성 조건이다. 키워드는 디스크에 자리가 없어
  /// 연결이 끊긴 것이 아니어도 여기 들지 않는다.
  FileNode? get _singleExistingSelected {
    final node = _singleSelectedNode;
    return node != null && !node.isMissing && !node.isKeyword ? node : null;
  }

  /// 선택이 정확히 펼칠 수 있는 폴더 하나면 그 폴더. 펼치기/접기 명령의 활성 조건이다.
  /// 그룹 헤더는 선택 대상이 아니라 여기 들지 않는다(헤더는 마우스로만 여닫는다).
  FileNode? get _expandableSelected {
    final node = _singleSelectedNode;
    return node != null && node.isDirectory && !node.isMissing ? node : null;
  }

  /// 선택이 정확히 키워드 하나면 그 키워드. 키워드 편집·삭제의 활성 조건이다.
  FileNode? get _singleSelectedKeyword {
    final node = _singleSelectedNode;
    return node != null && node.isKeyword ? node : null;
  }

  /// 키워드를 새로 만든다. 이름이 비었거나 겹치면 사유를 알리고 만들지 않는다.
  Future<void> _createKeyword() async {
    final repo = ref.read(fileNodeRepositoryProvider);
    if (repo == null) return;
    final name = await showKeywordDialog(
      context,
      title: _l10n.keywordCreateTitle,
      confirmLabel: _l10n.keywordCreateConfirm,
    );
    if (name == null) return;
    final created = await repo.createKeyword(name);
    final error = created.error;
    if (error != null) {
      _showSnack(keywordNameErrorMessage(_l10n, error));
      return;
    }
    final id = created.node?.id;
    if (id == null) return;
    // 키워드를 만드는 것은 거기에 태그를 붙이려는 것이 대부분이라, 만든 것을 곧바로
    // 선택·커서 자리로 둔다 — 목록에서 방금 만든 것을 다시 찾아 고르지 않아도 된다.
    ref.read(selectionControllerProvider.notifier).selectSingle(id);
    ref.read(navigationCursorProvider.notifier).moveTo(id);
  }

  /// 고른 키워드의 이름을 고친다(키워드는 이름이 전부다). 규칙 위반·중복이면 알린다.
  Future<void> _editKeyword() async {
    final keyword = _singleSelectedKeyword;
    final nodeId = keyword?.id;
    final repo = ref.read(fileNodeRepositoryProvider);
    if (keyword == null || nodeId == null || repo == null) return;

    final name = await showKeywordDialog(
      context,
      title: _l10n.keywordEditTitle,
      confirmLabel: _l10n.commonSave,
      initialName: keyword.name,
    );
    if (name == null) return;
    final error = await repo.renameKeyword(nodeId: nodeId, name: name);
    if (error != null) _showSnack(keywordNameErrorMessage(_l10n, error));
  }

  /// 고른 키워드를 지운다. 사용자가 만들어 둔 자산이라 확인을 한 번 거친다.
  Future<void> _deleteKeyword() async {
    final keyword = _singleSelectedKeyword;
    final nodeId = keyword?.id;
    final repo = ref.read(fileNodeRepositoryProvider);
    if (keyword == null || nodeId == null || repo == null) return;
    if (!await confirmKeywordDelete(context, keyword.name)) return;
    await repo.removeNode(nodeId);
  }

  /// 선택한 항목을 OS 파일 관리자에서 연다. 파일은 부모 폴더에서 고른 채로 보이고,
  /// 폴더는 그 안이 보이게 열린다.
  Future<void> _revealSelected() async {
    final node = _singleExistingSelected;
    final root = ref.read(workspaceRootProvider);
    if (node == null || root == null) return;
    await _reveal(root, node);
  }

  Future<void> _reveal(String workspaceRoot, FileNode node) async {
    final l10n = _l10n;
    try {
      await const FileManagerRevealer().reveal(
        workspaceRoot: workspaceRoot,
        relPath: node.path,
        isDirectory: node.isDirectory,
      );
    } on RevealUnsupportedError {
      _showSnack(l10n.revealUnsupported);
    } catch (e) {
      _showSnack(l10n.homeRevealFailed('$e'));
    }
  }

  /// 저장 대화상자에 채워 넣을 기본 이름. 날짜를 붙여 여러 번 내보내도 앞의 것을
  /// 덮어쓸지 묻지 않게 한다(파일 이름이라 구분자 없이 붙인다).
  static final DateFormat _exportStamp = DateFormat('yyyyMMdd');

  String get _exportFileName =>
      'filetagger-${_exportStamp.format(DateTime.now())}.json';

  /// 고른 항목의 태그를 명령 파일 하나로 내보낸다(이미지는 그 옆에 함께).
  ///
  /// **내보내기에 별도 형식이 없다** — 명령 표현이 이미 "이 항목에 이 태그를 붙여라"를
  /// 말할 수 있어, 받는 쪽은 콘솔의 `import`로 그 파일을 그대로 먹으면 된다.
  Future<void> _exportSelection() async {
    final root = ref.read(workspaceRootProvider);
    if (root == null) return;
    final selection = ref.read(selectionControllerProvider);
    final byId = ref.read(fileNodesByIdProvider);
    final selected = [
      for (final id in selection.selectedIds)
        if (byId[id] != null) byId[id]!,
    ];
    if (selected.isEmpty) return;

    // 값이 캐시 키·노드 id 그대로인 원본 맵을 쓴다 — 내보내기가 그것을 경로·이름으로
    // 직접 풀고, 이미지는 캐시 키로 파일을 찾아야 한다.
    final assignments = ref.read(effectiveAssignmentsByFileProvider);
    // 고른 것이 링크로 가리키는 키워드를 함께 데려간다 — 그러지 않으면 받는 쪽에
    // 이름만 있는 키워드가 서고 그 태그는 사라진다.
    final nodes = withLinkedKeywords(
      nodes: selected,
      assignmentsByFile: assignments,
      nodesById: byId,
    );
    final candidateIds = exportableTagIds(
      nodes: nodes,
      assignmentsByFile: assignments,
    );
    final definitions = {
      for (final d
          in ref.read(tagDefinitionsProvider).valueOrNull ??
              const <TagDefinition>[])
        if (d.id != null) d.id!: d,
    };
    final candidates = [
      for (final id in candidateIds)
        if (definitions[id] != null) definitions[id]!,
    ]..sort((a, b) => a.name.compareTo(b.name));

    final options = await showExportDialog(
      context,
      candidates: candidates,
      nodeCount: nodes.length,
    );
    if (options == null) return;

    final exported = buildExportCommands(
      nodes: nodes,
      assignmentsByFile: assignments,
      nodesById: byId,
      tagIds: options.tagIds,
      includeValues: options.includeValues,
      includeImages: options.includeImages,
    );
    final l10n = _l10n;
    if (exported.commands.isEmpty) {
      _showSnack(l10n.exportNothingToExport);
      return;
    }

    final location = await getSaveLocation(
      suggestedName: _exportFileName,
      acceptedTypeGroups: [
        XTypeGroup(label: l10n.exportFileTypeLabel, extensions: const ['json']),
      ],
    );
    if (location == null) return;

    try {
      final result = await writeCommandExport(
        // 확장자가 없으면 붙여 준다 — 받는 쪽은 `.json`을 기대하므로, 이름만 적고 만
        // 파일은 받는 쪽에서 조용히 무시된다.
        filePath: location.path.toLowerCase().endsWith('.json')
            ? location.path
            : '${location.path}.json',
        exported: exported,
        workspaceRoot: root,
      );
      _showSnack(
        result.images == 0
            ? l10n.exportDone(result.commands)
            : l10n.exportDoneWithImages(result.commands, result.images),
      );
    } catch (e) {
      _showSnack(l10n.exportFailed('$e'));
    }
  }

  /// 내보낸 명령 파일을 골라 이 워크스페이스에 적용한다(내보내기의 짝).
  ///
  /// **판정은 콘솔의 가져오기와 같은 해석기가 한다** — 입구가 둘이어도 규칙은 하나다.
  /// 상대 이미지 경로는 **고른 파일이 놓인 폴더**를 기준으로 푼다(내보내기가 이미지를
  /// 파일 옆에 캐시 키 이름 그대로 두기 때문이다).
  Future<void> _importTags() async {
    final root = ref.read(workspaceRootProvider);
    final nodes = ref.read(fileNodeRepositoryProvider);
    final tags = ref.read(tagRepositoryProvider);
    if (root == null || nodes == null || tags == null) return;
    final l10n = _l10n;

    final file = await openFile(
      acceptedTypeGroups: [
        XTypeGroup(label: l10n.exportFileTypeLabel, extensions: const ['json']),
      ],
    );
    if (file == null) return;

    final String text;
    try {
      text = await file.readAsString();
    } catch (e) {
      if (mounted) _showSnack(l10n.importReadFailed('$e'));
      return;
    }

    // 읽기는 예외를 던지지 않는다 — 형식 오류도 항목 하나의 판정일 뿐이라 나머지
    // 항목의 처리를 막지 않는다.
    final records = decodeCommandFile(text);
    final commands = <ExternalTagCommand>[
      for (final record in records)
        if (record case ParsedCommand(:final command)) command,
    ];
    final unreadable = [
      for (final record in records)
        if (record is UnreadableCommand) record,
    ].length;

    if (commands.isEmpty && unreadable == 0) {
      if (mounted) _showSnack(l10n.importNothingToApply);
      return;
    }

    final results = await ApplyExternalCommands(
      nodes: nodes,
      tags: tags,
      environment: FileCommandEnvironment(
        root,
        imageBaseDir: p.dirname(file.path),
        downscale: downscaleImageWithUi,
      ),
      systemTagNames: allSystemTagNames,
    )(commands, rootManageMode: ref.read(rootManageModeProvider));

    if (!mounted) return;
    // 전부 붙었으면 볼 것이 없다 — 다이얼로그를 띄우는 대신 한 줄로 알린다.
    if (unreadable == 0 && results.every((r) => r is CommandApplied)) {
      _showSnack(l10n.importAllApplied(results.length));
      return;
    }
    await showImportResultDialog(
      context,
      results: results,
      unreadable: unreadable,
    );
  }

  /// 보존 노드의 원본 파일을 사용자가 골라 태그를 수동 재연결한다. 후보는
  /// 태그가 하나도 없는 실제(연결 안 끊긴) 노드다.
  Future<void> _reconnectSelected() async {
    final missing = _singleMissingSelected;
    if (missing == null || missing.id == null) return;

    final items = ref.read(fileNodesProvider).valueOrNull ?? const [];
    final assignmentsByFile =
        ref.read(assignmentsByFileProvider).valueOrNull ?? const {};
    final candidates = items
        .where(
          (n) =>
              !n.isMissing &&
              n.id != null &&
              (assignmentsByFile[n.id] ?? const []).isEmpty,
        )
        .toList();

    final action = await showReconnectDialog(
      context,
      missing: missing,
      candidates: candidates,
    );
    final repo = ref.read(fileNodeRepositoryProvider);
    if (repo == null) return;
    switch (action) {
      case null:
        return;
      case ReconnectToTarget(:final target):
        if (target.id == null) return;
        await repo.reconnectNode(
          missingNodeId: missing.id!,
          targetNodeId: target.id!,
        );
      case ReconnectRemove():
        await repo.removeNode(missing.id!);
    }
    if (mounted) _clearSelection();
  }

  /// 고른 항목 중 연결 끊긴 것을 태그째 한 번에 제거한다. 되돌릴 수 없으므로 수를
  /// 밝혀 한 번 확인을 거친다. 연결이 끊기지 않은 항목은 함께 골라도 건드리지 않는다.
  Future<void> _removeMissingSelected() async {
    final missing = _missingSelected;
    final ids = [
      for (final node in missing)
        if (node.id case final id?) id,
    ];
    final repo = ref.read(fileNodeRepositoryProvider);
    if (ids.isEmpty || repo == null) return;
    if (!await confirmMissingRemove(context, ids.length)) return;
    await repo.removeNodes(ids);
    if (mounted) _clearSelection();
  }

  Future<void> _assignToSelection() async {
    final selection = ref.read(selectionControllerProvider);
    if (selection.isEmpty) return;
    final ids = selection.selectedIds.toList();
    String title;
    if (ids.length == 1) {
      title = _nodeById(ids.first)?.name ?? _l10n.assignTitleSingleFile;
    } else {
      title = _l10n.assignTitleFiles(ids.length);
    }
    await showTagAssignDialog(context, fileNodeIds: ids, title: title);
  }

  /// 목록의 태그 칩을 눌러 그 부여 기록의 값을 바로 수정한다(다이얼로그 없이).
  /// 시스템 태그면 사용자 태그 편집 경로로 가지 않고, 수정 가능한 '파일 이름'만
  /// rename 흐름으로 넘긴다(읽기전용 시스템 태그는 애초에 눌러지지 않는다).
  Future<void> _editAssignmentFromList(AssignedTag a) async {
    if (isSystemTagId(a.tagDefinitionId)) {
      if (systemTagById(a.tagDefinitionId) == SystemTag.fileName) {
        await _renameNodeById(a.assignment.fileNodeId);
      }
      return;
    }
    // 이미지 태그는 바로 파일 선택기를 열지 않고, 태그 추가/수정 다이얼로그로 열어
    // 현재 이미지를 확인한 뒤 바꿀 수 있게 한다.
    if (a.definition.valueType == TagValueType.image) {
      final node = ref.read(fileNodesByIdProvider)[a.assignment.fileNodeId];
      await showTagAssignDialog(
        context,
        fileNodeIds: [a.assignment.fileNodeId],
        title: node?.name ?? a.definition.name,
        preselectTagId: a.tagDefinitionId,
      );
      return;
    }
    final result = await promptTagValue(
      context,
      ref,
      a.definition,
      initial: a.value,
    );
    if (result == null) return;
    final assignmentId = a.assignment.id;
    if (assignmentId == null) return;
    await ref
        .read(tagRepositoryProvider)
        ?.updateAssignmentValue(
          assignmentId: assignmentId,
          value: result.value,
        );
  }

  /// '파일 이름' 시스템 태그 편집: 새 이름을 받아 디스크에서 rename하고 인덱스
  /// 경로를 맞춘다. fs 실패(권한·중복 이름 등)는 스낵바로 알린다. 키워드는 디스크에
  /// 실체가 없어 rename을 건너뛰고 저장된 이름만 고친다.
  Future<void> _renameNodeById(int nodeId) async {
    final node = _nodeById(nodeId);
    if (node == null) return;
    final l10n = _l10n;
    final root = ref.read(workspaceRootProvider);
    final repo = ref.read(fileNodeRepositoryProvider);
    if (root == null || repo == null) return;

    final newName = await _promptRename(node.name);
    if (newName == null) return;
    final trimmed = newName.trim();
    if (trimmed.isEmpty || trimmed == node.name) return;
    if (trimmed.contains('/') || trimmed.contains(r'\')) {
      _showSnack(l10n.renamePathSeparator);
      return;
    }

    if (node.isKeyword) {
      final error = await ref
          .read(fileNodeRepositoryProvider)
          ?.renameKeyword(nodeId: nodeId, name: trimmed);
      if (error != null) _showSnack(keywordNameErrorMessage(l10n, error));
      return;
    }

    final newPath = siblingPath(node.path, trimmed);
    try {
      await const NodeRenamer().rename(
        workspaceRoot: root,
        oldRelPath: node.path,
        newRelPath: newPath,
        isDirectory: node.isDirectory,
      );
    } on NodeRenameException catch (e) {
      // 앱이 미리 막은 실패는 사유가 정해져 있어 그대로 옮긴다.
      _showSnack(switch (e.error) {
        NodeRenameError.targetExists => l10n.renameTargetExists,
      });
      return;
    } on FileSystemException catch (e) {
      // OS가 거부한 실패는 그쪽 문구가 곧 사유다(운영체제 언어를 따른다).
      _showSnack(l10n.renameFailed(e.message));
      return;
    }
    await repo.renameNode(oldPath: node.path, newPath: newPath);
  }

  /// 새 이름 입력 다이얼로그. 취소하면 null.
  Future<String?> _promptRename(String initial) {
    final controller = TextEditingController(text: initial);
    final l10n = _l10n;
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.renameTitle),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            labelText: l10n.renameNewName,
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: Text(l10n.renameConfirm),
          ),
        ],
      ),
    );
  }

  /// 이 화면이 쓰는 번역본. 비동기 흐름에서는 await 전에 받아 둔다 — 끝난 뒤에는
  /// 화면이 이미 사라졌을 수 있다.
  AppLocalizations get _l10n => AppLocalizations.of(context);

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  /// 프리뷰 창에서 태그 칩의 x 버튼으로 그 부여 기록을 해제한다.
  Future<void> _removeAssignment(AssignedTag a) async {
    final assignmentId = a.assignment.id;
    if (assignmentId == null) return;
    await ref.read(tagRepositoryProvider)?.unassign(assignmentId);
  }

  /// 프리뷰 창의 '+' 버튼으로 이 노드에 태그를 새로 부여한다(부여 다이얼로그).
  Future<void> _addTagToNode(FileNode node) async {
    if (node.id == null) return;
    await showTagAssignDialog(
      context,
      fileNodeIds: [node.id!],
      title: node.name,
    );
  }

  /// 데스크톱 컨텍스트 메뉴에서 폴더 관리 방식을 골랐을 때. 바뀔 게 없는 선택
  /// (이미 그 모드)이면 아무 것도 하지 않는다.
  void _onFolderManage(
    FileNode node,
    FolderManageMode resolved,
    FolderManageAction action,
  ) {
    final next = nextManageMode(resolved, action);
    if (next != null) _applyFolderMode(node, next);
  }

  /// 폴더 노드면 상속까지 반영한 관리 모드, 아니면(파일·보존 노드) null.
  FolderManageMode? _resolvedModeOf(FileNode node) =>
      node.isDirectory && !node.isMissing
      ? (ref.read(folderResolvedModesProvider)[node.path] ??
            FolderManageMode.managed)
      : null;

  /// 모바일: 폴더 관리 방식을 바텀시트에서 고른다(데스크톱 컨텍스트 메뉴에 대응).
  Future<void> _openFolderManageSheet(
    FileNode node,
    FolderManageMode resolved,
  ) async {
    final mode = await showFolderManageSheet(
      context,
      folderName: node.name,
      resolved: resolved,
    );
    if (mode == null || mode == resolved) return;
    await _applyFolderMode(node, mode);
  }

  /// 폴더의 관리 방식 override를 [newMode]로 바꾼다. 범위가 줄어 사라질 하위(태그
  /// 포함)가 있으면 경고 후 확인받고, 확정되면 override를 저장한 뒤 재스캔한다
  /// (재스캔이 확대 시 새 하위 인덱싱, 축소 시 사라진 하위 정리를 함께 처리).
  Future<void> _applyFolderMode(FileNode node, FolderManageMode newMode) async {
    final repo = ref.read(fileNodeRepositoryProvider);
    if (repo == null || node.id == null) return;

    final dropped = _droppedByOverride(node.path, newMode);
    final taggedCount = _countTaggedIn(dropped);
    if (taggedCount > 0) {
      final ok = await _confirmScopeReduction(node.name, taggedCount);
      if (ok != true) return;
    }
    await repo.setManageMode(nodeId: node.id!, mode: newMode);
    await _backgroundScan();
  }

  /// 루트 폴더의 관리 방식(재귀 여부)을 바꾼다. 루트는 불투명이 없어 두 갈래다.
  Future<void> _setRootRecursive(bool recursive) async {
    final current = ref.read(rootManageModeProvider);
    final newMode = recursive
        ? FolderManageMode.managedRecursive
        : FolderManageMode.managed;
    if (newMode == current) return;

    final dropped = _droppedByRootMode(newMode);
    final taggedCount = _countTaggedIn(dropped);
    if (taggedCount > 0) {
      final ok = await _confirmScopeReduction(
        _l10n.scopeRootFolder,
        taggedCount,
      );
      if (ok != true) return;
    }
    ref.read(viewSettingsProvider.notifier).updateRootManageMode(newMode);
    // 폴더 override를 바꾸는 쪽과 같은 자리에서 새 범위를 반영한다 — 바꾼 쪽이
    // 재스캔까지 부르므로, 값이 바뀌는 것만 보고 훑는 구독은 두지 않는다(뷰 설정이
    // 디스크에서 실릴 때도 값은 바뀌는데, 그때는 훑을 일이 아니다).
    await _backgroundScan();
  }

  /// 폴더 [changedPath]의 override를 [newMode]로 바꿀 때 더 이상 인덱싱되지 않을
  /// 노드 경로들.
  Set<String> _droppedByOverride(String changedPath, FolderManageMode newMode) {
    final nodes = ref.read(fileNodesProvider).valueOrNull ?? const [];
    final rootMode = ref.read(rootManageModeProvider);
    final overrides = <String, FolderManageMode?>{
      for (final n in nodes)
        if (n.isDirectory) n.path: n.manageMode,
    };
    overrides[changedPath] = newMode;
    return droppedNodePaths(nodes, rootMode, overrides);
  }

  /// 루트 모드를 [newRootMode]로 바꿀 때 더 이상 인덱싱되지 않을 노드 경로들.
  Set<String> _droppedByRootMode(FolderManageMode newRootMode) {
    final nodes = ref.read(fileNodesProvider).valueOrNull ?? const [];
    final overrides = <String, FolderManageMode?>{
      for (final n in nodes)
        if (n.isDirectory) n.path: n.manageMode,
    };
    return droppedNodePaths(nodes, newRootMode, overrides);
  }

  /// [paths] 중 태그가 하나라도 부여된 노드 수(범위 축소 경고용).
  int _countTaggedIn(Set<String> paths) {
    if (paths.isEmpty) return 0;
    final nodes = ref.read(fileNodesProvider).valueOrNull ?? const [];
    final assignmentsByFile =
        ref.read(assignmentsByFileProvider).valueOrNull ?? const {};
    var count = 0;
    for (final n in nodes) {
      final id = n.id;
      if (id == null || !paths.contains(n.path)) continue;
      if ((assignmentsByFile[id] ?? const []).isNotEmpty) count++;
    }
    return count;
  }

  /// 관리 범위를 줄여 하위 태그가 함께 제거됨을 경고한다(태그 삭제와 같은 패턴).
  Future<bool?> _confirmScopeReduction(String targetName, int taggedCount) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = _l10n;
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: Icon(Icons.warning_amber_rounded, color: scheme.error),
        title: Text(l10n.scopeReductionTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.scopeReductionTarget(targetName)),
            const SizedBox(height: 12),
            Text(
              l10n.scopeReductionWarning(taggedCount),
              style: TextStyle(color: scheme.error),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.scopeReductionConfirm),
          ),
        ],
      ),
    );
  }

  /// 스캔이 관측한 중첩 태거 목록([detectedDirs])을 확정 기록과 맞춘다.
  ///
  /// - 기록에는 있으나 이번에 관측되지 않은(제거·이동된) 태거의 확정 기록은 지운다
  ///   — 같은 위치에 다시 생기면 사용자에게 다시 묻도록.
  /// - 아직 처리하지 않은(새로 발견된) 태거만 병합 프롬프트를 띄운다.
  Future<void> _reconcileNestedDecisions(List<String> detectedDirs) async {
    final repo = ref.read(nestedWorkspaceRepositoryProvider);
    if (repo == null) return;

    final decided = await repo.decidedPaths();
    final detected = detectedDirs.toSet();

    for (final path in decided) {
      if (!detected.contains(path)) await repo.remove(path);
    }

    final undecided = detectedDirs.where((d) => !decided.contains(d)).toList();
    if (undecided.isNotEmpty && mounted) {
      await _promptMerge(undecided);
    }
  }

  /// 중첩된 `.filetagger/`를 발견했을 때, 폴더별로 처리 방식(흡수/독립/무시)을
  /// 묻고 적용한다. 흡수는 하위 버전이 현재보다 높으면(해석 불가) 비활성화된다.
  /// '나중에'로 넘긴 폴더는 확정 기록을 남기지 않아 다음 스캔에서 다시 묻는다.
  Future<void> _promptMerge(List<String> nestedDirs) async {
    final root = ref.read(workspaceRootProvider);
    final resolver = ref.read(resolveNestedWorkspaceProvider);
    if (root == null || resolver == null) return;
    final parentVersion = ref.read(databaseProvider)?.schemaVersion;
    // 다이얼로그가 떠 있는 동안에도 폴더를 닫거나 바꿀 수 있다. 그러면 여기 쥔
    // 루트·해결기는 이미 없는 폴더의 것이라, 세대가 달라지는 순간 손을 뗀다.
    final epoch = _workspaceEpoch;

    var appliedAny = false;
    for (final dir in nestedDirs) {
      if (!mounted || epoch != _workspaceEpoch) break;
      final childAbs = p.joinAll([root, ...dir.split('/')]);
      final childVersion = await readWorkspaceSchemaVersion(childAbs);
      // 하위 버전이 현재보다 높으면 스키마를 해석할 수 없어 흡수를 막는다(내부 DB를
      // 읽지 않는 독립/무시는 계속 허용).
      final canAbsorb =
          parentVersion != null &&
          childVersion != null &&
          childVersion <= parentVersion;
      if (!mounted || epoch != _workspaceEpoch) break;

      final resolution = await showDialog<NestedMergeResolution>(
        context: context,
        builder: (_) => _NestedMergeDialog(
          childRelPath: dir,
          canAbsorb: canAbsorb,
          childVersion: childVersion,
          parentVersion: parentVersion,
        ),
      );
      if (resolution == null) continue; // 나중에.
      await resolver(parentRoot: root, resolution: resolution);
      appliedAny = true;
    }

    // 관리 방식 변경·흡수 결과를 반영해 프롬프트 없이 한 번 재스캔한다.
    if (appliedAny && mounted && epoch == _workspaceEpoch) {
      final usecase = ref.read(scanWorkspaceProvider);
      final rootMode = ref.read(rootManageModeProvider);
      if (usecase != null) {
        final cancel = ScanCancellation();
        _activeScans.add(cancel);
        try {
          await usecase(root, rootManageMode: rootMode, cancel: cancel);
        } catch (_) {
          // 재조정 스캔 실패·취소는 조용히 둔다(다음 변화 때 다시 반영).
        } finally {
          _activeScans.remove(cancel);
        }
      }
    }
  }

  /// 지금 상태에서 실행할 수 있는 명령들의 핸들러. 실행할 수 없는 명령은 null로
  /// 두어 단축키·메뉴·버튼이 함께 비활성화된다.
  CommandHandlers _handlers(SelectionState selection, bool hasWorkspace) {
    // 자세히 모드는 정렬·그룹 줄을 쓰지 않으므로 그 토글 명령을 비활성화한다.
    final detailMode = ref.read(viewModeProvider) == ViewMode.detail;
    // 키보드 커서 내비게이션은 목록 보기에서만 의미가 있다(좌우 태그 이동은 칩이 행에
    // 늘어선 목록 전용). 커서·태그 확정/제거는 커서 상태를 함께 본다.
    final navigable =
        hasWorkspace && ref.read(viewModeProvider) == ViewMode.list;
    final cursor = ref.read(navigationCursorProvider);
    return CommandHandlers(
      openFolder: _picking ? null : _openFolder,
      closeFolder: (!hasWorkspace || _picking) ? null : _closeWorkspace,
      rescan: (!hasWorkspace || _busy) ? null : _scan,
      selectAll: hasWorkspace ? _selectAll : null,
      clearSelection: selection.isEmpty ? null : _clearSelection,
      openNode: _singleExistingSelected == null ? null : _openSelected,
      toggleExpand: _expandableSelected == null ? null : _toggleExpandSelected,
      assignTags: selection.isEmpty ? null : _assignToSelection,
      reconnect: _singleMissingSelected == null ? null : _reconnectSelected,
      removeMissing: _missingSelected.isEmpty ? null : _removeMissingSelected,
      revealInFileManager: _singleExistingSelected == null
          ? null
          : _revealSelected,
      // 내보낼 대상은 지금 고른 것이다. 저장 위치 선택기가 데스크톱 전용이라 거기서만
      // 활성한다(모바일은 백업 경로를 따로 두기로 되어 있다 — TODO.md).
      exportSelection: (selection.isNotEmpty && isDesktopPlatform)
          ? _exportSelection
          : null,
      // 가져오기의 대상은 파일 안에 적혀 있어 목록의 선택과 무관하다. 내보내기와 같은
      // 자리(데스크톱 '파일' 메뉴)에 두므로 활성 조건도 같은 결로 맞춘다.
      importTags: (hasWorkspace && isDesktopPlatform) ? _importTags : null,
      manageTags: hasWorkspace ? _openTagManagement : null,
      // 썸네일 태그 다이얼로그는 데스크톱 크롬(태그 메뉴)에만 있다.
      manageThumbnailTags: (hasWorkspace && isDesktopPlatform)
          ? () => showThumbnailTagDialog(context)
          : null,
      // 이름·부제 태그도 같은 자리(데스크톱 '태그' 메뉴)에 산다.
      manageNameTags: (hasWorkspace && isDesktopPlatform)
          ? () => showNameTagDialog(context)
          : null,
      manageSubtitleTags: (hasWorkspace && isDesktopPlatform)
          ? () => showSubtitleTagDialog(context)
          : null,
      // 데스크톱은 표시 순서를 태그 관리 다이얼로그가 함께 다룬다.
      tagDisplayOrder: (hasWorkspace && !isDesktopPlatform)
          ? () => showTagOrderDialog(context)
          : null,
      // 키워드 만들기는 워크스페이스만 있으면 되고(선택과 무관), 편집·삭제는 고른
      // 것이 정확히 키워드 하나일 때만 뜻이 있다.
      createKeyword: hasWorkspace ? _createKeyword : null,
      editKeyword: _singleSelectedKeyword == null ? null : _editKeyword,
      deleteKeyword: _singleSelectedKeyword == null ? null : _deleteKeyword,
      // 도움말·정보·업데이트 확인은 폴더를 열기 전에도 써야 하므로 워크스페이스에
      // 매이지 않는다.
      help: () => showHelpDialog(context),
      checkForUpdates: () => showUpdateCheckDialog(context, ref),
      about: () => showAppAboutDialog(context),
      // 도구모음·목록 수정 토글은 데스크톱 셸의 크롬에만 있다.
      toggleFilterBar: (hasWorkspace && isDesktopPlatform)
          ? _toggleFilterBar
          : null,
      toggleSortBar: (hasWorkspace && isDesktopPlatform && !detailMode)
          ? _toggleSortBar
          : null,
      toggleListEdit: (hasWorkspace && isDesktopPlatform)
          ? _toggleListEdit
          : null,
      // 그룹 줄 토글은 데스크톱 셸의 크롬에만 있다(모바일은 시트에 늘 함께 뜬다).
      toggleGrouping: (hasWorkspace && isDesktopPlatform && !detailMode)
          ? _toggleGroupBar
          : null,
      // 프리셋 줄은 자세히 모드에서도 뜬다 — 그 모드가 무시하는 정렬·그룹까지 담지만,
      // 필터는 그대로 걸리고 목록으로 돌아갔을 때의 조건도 함께 맞춰지기 때문이다.
      togglePresetBar: (hasWorkspace && isDesktopPlatform)
          ? _togglePresetBar
          : null,
      togglePreview: hasWorkspace ? _togglePreview : null,
      moveCursorUp: navigable
          ? () => _moveCursor(-1, _CursorMove.single)
          : null,
      moveCursorDown: navigable
          ? () => _moveCursor(1, _CursorMove.single)
          : null,
      extendSelectionUp: navigable
          ? () => _moveCursor(-1, _CursorMove.range)
          : null,
      extendSelectionDown: navigable
          ? () => _moveCursor(1, _CursorMove.range)
          : null,
      moveCursorPageUp: navigable
          ? () => _movePageCursor(-1, _CursorMove.single)
          : null,
      moveCursorPageDown: navigable
          ? () => _movePageCursor(1, _CursorMove.single)
          : null,
      extendSelectionPageUp: navigable
          ? () => _movePageCursor(-1, _CursorMove.range)
          : null,
      extendSelectionPageDown: navigable
          ? () => _movePageCursor(1, _CursorMove.range)
          : null,
      moveCursorUpNoSelect: navigable
          ? () => _moveCursor(-1, _CursorMove.cursorOnly)
          : null,
      moveCursorDownNoSelect: navigable
          ? () => _moveCursor(1, _CursorMove.cursorOnly)
          : null,
      cursorLeft: navigable ? () => _moveCursorHorizontal(-1) : null,
      cursorRight: navigable ? () => _moveCursorHorizontal(1) : null,
      // 태그 칸은 '목록에서 수정'이 켜져 있을 때만 키보드로 드나든다. 고른 것이
      // 여럿이면 어느 행의 태그를 말하는지가 정해지지 않아 함께 막는다. 비활성이면
      // Tab이 소비되지 않아 평소의 포커스 이동이 그대로 산다.
      toggleTagFocus: (navigable && _listEditEnabled && selection.length <= 1)
          ? _toggleTagFocus
          : null,
      // Enter는 목록 밖(아이콘·자세히)에서도 선택 항목을 열도록 커서·선택 어느
      // 하나라도 있으면 활성화한다(핸들러가 보기 모드를 보고 갈래를 정한다).
      confirmCursor: (!cursor.isEmpty || selection.singleOrNull != null)
          ? _onConfirmCursor
          : null,
      toggleCursorSelection: (navigable && cursor.nodeId != null)
          ? _toggleCursorSelection
          : null,
      deleteFocusedTag: (navigable && cursor.tagColumn != null)
          ? _deleteFocusedTag
          : null,
      editFocusedTag: (navigable && cursor.tagColumn != null)
          ? _editFocusedTag
          : null,
      viewModeList: hasWorkspace ? () => _setViewMode(ViewMode.list) : null,
      viewModeIcon: hasWorkspace ? () => _setViewMode(ViewMode.icon) : null,
      viewModeDetail: hasWorkspace ? () => _setViewMode(ViewMode.detail) : null,
      exitApp: _exitApp,
    );
  }

  void _setViewMode(ViewMode mode) =>
      ref.read(viewSettingsProvider.notifier).updateViewMode(mode);

  /// 앱을 종료한다. **창의 X와 같은 경로**로 요청해(`System.exitApplication`) 종료 전
  /// 정리를 함께 거친다 — 두 길의 뜻이 갈리면 한쪽으로 끝냈을 때만 DB가 닫힌다.
  ///
  /// `SystemNavigator.pop()`은 쓰지 않는다: 그 명령은 Android·iOS의 화면 스택을
  /// 걷어내는 것이라 데스크톱 임베더가 처리하지 않아 **아무 일도 일어나지 않는다**.
  Future<void> _exitApp() async {
    await ServicesBinding.instance.exitApplication(AppExitType.cancelable);
  }

  /// 태그 관리를 연다. 데스크톱은 화면 전환 없이 다이얼로그로(생성·편집·삭제·표시
  /// 순서를 한 자리에서), 모바일은 전용 화면으로 간다.
  void _openTagManagement() {
    if (isDesktopPlatform) {
      showTagManageDialog(context);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => escDismissiblePage(const TagManagementScreen()),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final workspaceRoot = ref.watch(workspaceRootProvider);
    // DB는 폴더가 열릴 때 생성/연결된다. 여기서 watch해 생명주기를 활성화한다.
    ref.watch(databaseProvider);
    // 밖에서(콘솔 등) 들어온 변경을 알아채는 감시를 살려 둔다.
    ref.watch(workspaceChangeWatchProvider);
    // 커스텀 이미지 캐시 청소기를 살려 둔다(부여가 사라진 캐시 파일 정리).
    ref.watch(thumbnailGcProvider);
    // 선택이 바뀌면 목록 하이라이트·프리뷰·명령 활성 상태가 함께 갱신된다.
    final selection = ref.watch(selectionControllerProvider);
    // 커서가 바뀌면 Enter/Delete 명령 활성 상태(_handlers)가 함께 갱신되도록 구독한다.
    ref.watch(navigationCursorProvider);
    // 보기 모드가 바뀌면 커서는 뜻을 잃으므로(목록 전용) 비운다.
    ref.listen(viewModeProvider, (prev, next) {
      if (prev != next) ref.read(navigationCursorProvider.notifier).clear();
    });
    final handlers = _handlers(selection, workspaceRoot != null);

    // 디스크 변화(watcher, 디바운스됨)를 구독해 백그라운드 재스캔을 트리거한다.
    ref.listen(workspaceChangesProvider, (_, next) {
      next.whenData((_) => _backgroundScan());
    });

    // 링크 캡슐 더블탭 등의 "노드로 이동" 요청을 받아 그 노드로 옮긴다.
    ref.listen(nodeRevealProvider, (_, next) {
      if (next != null) _revealNode(next.nodeId);
    });

    final body = workspaceRoot != null
        ? _buildContentArea(selection)
        : _buildRecentFolders(handlers, ref.watch(recentFoldersProvider));

    if (!isDesktopPlatform) {
      return MobileShell(
        handlers: handlers,
        workspaceRoot: workspaceRoot,
        selectionCount: selection.length,
        scanning: _scanning,
        backgroundScanning: _backgroundScanning,
        onOpenFilterSheet: () => showFilterSortSheet(context),
        onCharacter: _typeAhead,
        // 빈 상태(최근 폴더)만 여백을 준다. 목록은 화면 끝까지 채운다.
        body: workspaceRoot != null
            ? body
            : Padding(padding: const EdgeInsets.all(16), child: body),
      );
    }

    // 자세히 모드는 자체 헤더 정렬을 쓰고 그룹화를 무시하므로 정렬·그룹 줄을 숨긴다
    // (사용자 토글값은 그대로 두어 다른 모드로 돌아오면 복원된다).
    final detailMode = ref.watch(viewModeProvider) == ViewMode.detail;
    return DesktopShell(
      handlers: handlers,
      workspaceRoot: workspaceRoot,
      onOpenRecent: _picking ? null : _openWorkspace,
      onSetRootRecursive: workspaceRoot == null ? null : _setRootRecursive,
      onOpenHelpTab: (tab) => showHelpDialog(context, initial: tab),
      onCharacter: _typeAhead,
      scanning: _scanning,
      backgroundScanning: _backgroundScanning,
      scanProgress: _scanProgress,
      previewVisible: _previewVisible,
      presetBarVisible: _presetBarVisible,
      filterBarVisible: _filterBarVisible,
      sortBarVisible: _sortBarVisible && !detailMode,
      groupBarVisible: _groupBarVisible && !detailMode,
      listEditEnabled: _listEditEnabled,
      body: body,
    );
  }

  /// 목록과, 분할로 켜져 있으면 프리뷰 창을 함께 배치한다. 좁은 폭에서는 분할
  /// 대신 프리뷰를 시트로 띄우므로 여기서는 목록만 그린다.
  Widget _buildContentArea(SelectionState selection) {
    // Ctrl(⌘)+휠은 목록 위에서만 크기를 조절한다(프리뷰는 제외). 세 모드가 같은
    // 자리를 나눠 쓰므로 래퍼도 목록 쪽에만 두른다.
    final list = CtrlWheelZoom(
      onZoom: _onListZoom,
      child: _buildFileList(selection),
    );
    if (!_splitVisible) return list;
    return PreviewSplitView(list: list, preview: _buildPreviewPane());
  }

  /// Ctrl(⌘)+휠 한 칸에 현재 보기 모드의 크기 배율을 한 단계 조절한다. 위로 굴리면
  /// (음수 델타) 확대, 아래로 굴리면 축소. 모드별로 따로 저장된다.
  void _onListZoom(double dy) {
    final settings = ref.read(viewSettingsProvider);
    final mode = settings.viewMode;
    final step = dy > 0 ? -kViewScaleStep : kViewScaleStep;
    ref
        .read(viewSettingsProvider.notifier)
        .updateViewScale(mode, settings.scaleFor(mode) + step);
  }

  /// 선택이 정확히 하나일 때 그 노드를 미리본다. 없거나 여럿이면 노드는 null이고
  /// 프리뷰 창이 안내(빈 상태/"N개 선택됨")를 대신 보인다.
  Widget _buildPreviewPane() {
    final byId = ref.watch(fileNodesByIdProvider);
    final selection = ref.read(selectionControllerProvider);
    final single = selection.singleOrNull;
    final target = single == null ? null : byId[single];
    return PreviewPane(
      node: target,
      selectedCount: selection.length,
      onEditAssignment: _editAssignmentFromList,
      onRemoveAssignment: _removeAssignment,
      onAddTag: target == null ? () {} : () => _addTagToNode(target),
    );
  }

  /// 스캔 중 **아직 보여 줄 노드가 없을 때** 목록 자리에 놓는 표시. 스피너만 두면
  /// 큰 폴더에서 멈춘 것과 구별되지 않으므로, 지금까지 훑은 양과 훑고 있는 폴더를
  /// 함께 보인다. 노드가 하나라도 들어오면 목록이 이 자리를 넘겨받는다.
  Widget _buildScanningIndicator() {
    final progress = _scanProgress;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(scanProgressLabel(_l10n, progress)),
          if (progress != null && progress.currentPath.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              progress.currentPath,
              style: Theme.of(context).textTheme.bodySmall,
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFileList(SelectionState selection) {
    final desktop = isDesktopPlatform;
    // 스캔 중이라도 이미 인덱싱된 노드는 그대로 보여 준다 — 스캔이 관측하는 대로
    // 인덱스에 미리 반영되고 지난 스캔의 것도 남아 있으므로, 큰 폴더에서도 목록이
    // 먼저 서고 스캔은 그 위를 고쳐 나간다(필터·정렬·그룹은 늘 쓰던 파생 경로가
    // 그대로 건다). 기준은 **인덱스가 비었는지**다 — 지금 걸린 조건이 아무것도 못
    // 내는 것은 목록이 제자리에서 알릴 일이지 스캔 표시가 가릴 일이 아니다.
    if (_scanning && ref.watch(indexedNodeCountProvider) == 0) {
      return _buildScanningIndicator();
    }
    // 세 보기 모드는 같은 프리뷰·선택 자리를 나눠 쓰고 표현만 다르다. 아이콘·자세히는
    // 아직 자리표시자다(Phase 3·4에서 구현).
    final Widget content;
    switch (ref.watch(viewModeProvider)) {
      case ViewMode.list:
        content = _buildListMode(selection, desktop);
      case ViewMode.icon:
        content = _buildIconMode(desktop);
      case ViewMode.detail:
        content = _buildDetailMode(desktop);
    }
    // 당겨서 재스캔(모바일에는 상시 '다시 스캔' 버튼이 없다). 목록이 빌 때는 스캔
    // 표시가 자리를 대신하므로 RefreshIndicator를 그 바깥에 두어 살려 둔다.
    // 빠른 탐색 표시는 세 모드가 나눠 쓰는 자리라 가장 바깥에 한 번만 덧댄다.
    return TypeAheadOverlay(
      child: desktop
          ? content
          : RefreshIndicator(onRefresh: _scan, child: content),
    );
  }

  Widget _buildListMode(SelectionState selection, bool desktop) {
    return FileListView(
      onTapNode: _onTapNode,
      onTapHeader: _onTapHeader,
      // 행 더블클릭은 그 항목을 골라 연다(펼칠 수 있는 행은 뷰가 여닫는다).
      onOpenNode: _openNodeFromView,
      onLongPressNode: desktop ? null : _onLongPressNode,
      // 우클릭은 정밀 포인터가 있을 때만 연다(마우스를 붙인 모바일도 포함).
      onSecondaryTapNode: ref.watch(pointerPresenceProvider)
          ? _onSecondaryTapNode
          : null,
      onEditAssignment: _editAssignmentFromList,
      // '목록에서 수정'을 켜면 행의 태그 칩이 프리뷰 창처럼 해제·추가까지 받는다.
      inlineEdit: desktop && _listEditEnabled,
      onRemoveAssignment: _removeAssignment,
      onAddTag: _addTagToNode,
      // 데스크톱은 폴더 관리 방식을 우클릭 컨텍스트 메뉴로 옮겨 행 끝을 비운다.
      trailingBuilder: desktop
          ? null
          : (node, mode) => _mobileTrailing(selection, node, mode),
      tileWrapper: desktop ? null : _swipeActions,
      // FAB에 마지막 행이 가리지 않도록 아래를 비워 둔다.
      padding: desktop ? EdgeInsets.zero : const EdgeInsets.only(bottom: 88),
    );
  }

  Widget _buildIconMode(bool desktop) {
    return FileIconView(
      onTapNode: _onTapNode,
      onTapHeader: _onTapHeaderTile,
      // 파일 더블클릭/Enter는 그 파일을 골라 연다(폴더·그룹은 뷰가 파고든다).
      onOpenNode: _openNodeFromView,
      onLongPressNode: desktop ? null : _onLongPressNode,
      onSecondaryTapNode: ref.watch(pointerPresenceProvider)
          ? _onSecondaryTapNode
          : null,
      padding: desktop ? EdgeInsets.zero : const EdgeInsets.only(bottom: 88),
    );
  }

  Widget _buildDetailMode(bool desktop) {
    return FileDetailView(
      onTapNode: _onTapNode,
      onOpenNode: _openNodeFromView,
      onLongPressNode: desktop ? null : _onLongPressNode,
      onSecondaryTapNode: ref.watch(pointerPresenceProvider)
          ? _onSecondaryTapNode
          : null,
      padding: desktop ? EdgeInsets.zero : const EdgeInsets.only(bottom: 88),
    );
  }

  /// 아이콘·자세히 뷰에서 항목을 더블클릭/Enter 했을 때: 그 항목을 단일 선택하고
  /// 연다(목록 보기의 Enter와 같은 동작).
  void _openNodeFromView(FileNode node) {
    final id = node.id;
    if (id == null) return;
    ref.read(selectionControllerProvider.notifier).selectSingle(id);
    _openNode(node);
  }

  /// 링크 캡슐이 요청한 노드로 이동한다: 그 노드를 단일 선택하고 파일이면 프리뷰를
  /// 연다. 목록 보기라면 숨어 있던 자리를 드러내고 커서까지 옮긴다.
  ///
  /// **커서를 옮기는 것이 목록을 스크롤시킨다** — 선택만으로는 화면이 따라오지 않는다
  /// (목록은 커서의 드러내기 번호를 보고 움직인다, [NavigationCursor.revealSerial]).
  ///
  /// 아이콘·자세히 보기는 각자 커서를 쥐고 있어 같은 신호를 **스스로** 받아 처리한다
  /// ([FileIconView]·[FileDetailView]). 여기서 펼침·커서를 건드리는 것은 목록 보기의
  /// 몫뿐이다 — 다른 보기가 떠 있을 때 저장되는 펼침 집합을 불리지 않기 위함이다.
  void _revealNode(int id) {
    final node = ref.read(fileNodesByIdProvider)[id];
    if (node == null) return;
    if (ref.read(viewModeProvider) == ViewMode.list) _revealNodeInList(id);
    ref.read(selectionControllerProvider.notifier).selectSingle(id);
    if (!node.isDirectory && !node.isMissing) _showPreview(node);
  }

  /// 목록 보기에서 [id] 노드가 놓인 행을 드러내고 커서를 세운다.
  ///
  /// 접힘을 무시하고 편 트리에서 그 행을 찾는 것은 **조상이 폴더만이 아니어서**다 —
  /// 그룹화가 걸려 있으면 그 노드를 감싸는 것은 폴더가 아니라 그룹 헤더고, 경로를
  /// 쪼개 만든 폴더 키로는 열리지 않는다. 빠른 탐색이 숨은 항목을 드러내는 것과 같은
  /// 길을 쓴다([_revealRow]).
  ///
  /// **필터에 걸려 목록에 아예 없으면 아무것도 하지 않는다** — 사용자가 건 조건을 앱이
  /// 몰래 풀지 않는다. 선택과 프리뷰는 그대로 걸리므로 무엇을 가리켰는지는 볼 수 있다.
  void _revealNodeInList(int id) {
    final roots = ref.read(fileTreeProvider).valueOrNull;
    if (roots == null) return;
    final full = flattenTree(roots, expandedFolders: const {}, expandAll: true);
    final index = full.rows.indexWhere((r) {
      final item = r.item;
      return item is FileTreeNode && item.node.id == id;
    });
    if (index < 0) return;
    _revealRow(full.rows, index, id);
    ref.read(navigationCursorProvider.notifier).moveTo(id);
  }

  /// 모바일 행 끝: 선택 모드면 체크박스, 아니면 폴더의 관리 방식 시트 버튼.
  Widget? _mobileTrailing(
    SelectionState selection,
    FileNode node,
    FolderManageMode? resolvedMode,
  ) {
    final id = node.id;
    if (_selectionMode) {
      return Checkbox(
        value: id != null && selection.contains(id),
        onChanged: id == null ? null : (_) => _toggleNode(id),
      );
    }
    if (resolvedMode == null) return null;
    return IconButton(
      icon: const Icon(Icons.more_vert),
      tooltip: _l10n.tooltipFolderManageMode,
      onPressed: () => _openFolderManageSheet(node, resolvedMode),
    );
  }

  /// 모바일 스와이프 액션: 오른쪽으로 밀면 태그 부여. 행을 지우는 제스처가 아니므로
  /// 액션을 실행한 뒤 늘 제자리로 되돌린다. 선택 모드에서는 체크 조작과 겹치지
  /// 않도록 스와이프를 끈다.
  Widget _swipeActions(FileNode node, Widget tile) {
    final id = node.id;
    if (_selectionMode || id == null) return tile;
    return Dismissible(
      key: ValueKey(id),
      direction: DismissDirection.startToEnd,
      background: _swipeBackground(AppCommandId.assignTags),
      confirmDismiss: (_) async {
        await _addTagToNode(node);
        return false;
      },
      child: tile,
    );
  }

  Widget _swipeBackground(AppCommandId id) {
    final command = commandOf(id);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.secondaryContainer,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Icon(command.icon, color: scheme.onSecondaryContainer),
    );
  }

  /// 열린 폴더가 없을 때의 빈 상태: 폴더 열기 버튼 + 최근 폴더 목록.
  Widget _buildRecentFolders(
    CommandHandlers handlers,
    AsyncValue<List<String>> recentFolders,
  ) {
    final openFolder = commandOf(AppCommandId.openFolder);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FilledButton.icon(
          onPressed: handlers.openFolder,
          icon: Icon(openFolder.icon),
          label: Text(openFolder.label(_l10n)),
        ),
        const SizedBox(height: 24),
        Text(
          _l10n.homeRecentFolders,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        Expanded(
          child: recentFolders.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Text(_l10n.homeSettingsLoadFailed('$e')),
            data: (folders) => folders.isEmpty
                ? Text(_l10n.homeNoRecentFolders)
                : ListView.builder(
                    itemCount: folders.length,
                    itemBuilder: (context, index) {
                      final folder = folders[index];
                      return ListTile(
                        leading: const Icon(Icons.folder),
                        title: Text(folder),
                        onTap: _picking ? null : () => _openWorkspace(folder),
                        trailing: IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => ref
                              .read(recentFoldersProvider.notifier)
                              .remove(folder),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

/// 중첩된 하위 태거 하나에 대해 처리 방식(흡수/독립/무시)을 고르는 다이얼로그.
/// '적용'이면 [NestedMergeResolution], '나중에'면 null을 돌려준다.
class _NestedMergeDialog extends StatefulWidget {
  const _NestedMergeDialog({
    required this.childRelPath,
    required this.canAbsorb,
    required this.childVersion,
    required this.parentVersion,
  });

  final String childRelPath;

  /// 하위 버전이 현재 버전 이하라 흡수(내부 DB 해석)가 가능한지.
  final bool canAbsorb;

  final int? childVersion;
  final int? parentVersion;

  @override
  State<_NestedMergeDialog> createState() => _NestedMergeDialogState();
}

class _NestedMergeDialogState extends State<_NestedMergeDialog> {
  // 데이터를 옮기지 않는 비파괴 기본값(독립)으로 시작한다.
  NestedMergeAction _action = NestedMergeAction.independent;

  // 흡수 후 원본 제거는 되돌릴 수 없어, 기본은 하위 태거를 남기는 쪽(무시 전환)이다.
  bool _removeSource = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final l10n = AppLocalizations.of(context);

    return AlertDialog(
      title: Text(l10n.nestedTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.nestedPrompt),
            const SizedBox(height: 8),
            Text(
              widget.childRelPath,
              style: textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            RadioGroup<NestedMergeAction>(
              groupValue: _action,
              onChanged: (v) => setState(() {
                if (v != null) _action = v;
              }),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RadioListTile<NestedMergeAction>(
                    value: NestedMergeAction.absorb,
                    enabled: widget.canAbsorb,
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.nestedAbsorb),
                    subtitle: Text(
                      widget.canAbsorb
                          ? l10n.nestedAbsorbDetail
                          : l10n.nestedAbsorbBlocked,
                    ),
                  ),
                  RadioListTile<NestedMergeAction>(
                    value: NestedMergeAction.independent,
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.nestedIndependent),
                    subtitle: Text(l10n.nestedIndependentDetail),
                  ),
                  RadioListTile<NestedMergeAction>(
                    value: NestedMergeAction.ignore,
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.nestedIgnore),
                    subtitle: Text(l10n.nestedIgnoreDetail),
                  ),
                ],
              ),
            ),
            if (_action == NestedMergeAction.absorb && widget.canAbsorb) ...[
              const Divider(),
              CheckboxListTile(
                value: _removeSource,
                onChanged: (v) => setState(() => _removeSource = v ?? false),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(l10n.nestedRemoveSource),
                subtitle: Text(
                  _removeSource
                      ? l10n.nestedRemoveSourceOn
                      : l10n.nestedRemoveSourceOff,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.nestedLater),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(
            NestedMergeResolution(
              childRelPath: widget.childRelPath,
              action: _action,
              removeSource:
                  _action == NestedMergeAction.absorb && _removeSource,
            ),
          ),
          child: Text(l10n.nestedApply),
        ),
      ],
    );
  }
}

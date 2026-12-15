import 'package:drift/drift.dart';

import '../../domain/entities/folder_manage_mode.dart';
import '../../domain/entities/nested_tagger_mode.dart';
import '../../domain/entities/node_kind.dart';
import '../../domain/entities/tag_value_type.dart';

/// 태그의 종류(이름·값 유형·색상). 라벨/키-값 태그를 [valueType] 하나로
/// 통합 표현한다.
///
/// 생성되는 row 클래스는 도메인 엔티티와 이름이 겹치지 않도록 `Row` 접미사를
/// 붙인다(도메인은 순수 엔티티 이름을 그대로 쓴다).
@DataClassName('TagDefinitionRow')
class TagDefinitions extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 사용자에게 보이는 태그 이름. 중복 정의를 막는다.
  TextColumn get name => text().unique()();

  /// 값 해석 방식. 이름 기반으로 저장해 enum 순서 변경에 영향받지 않는다.
  TextColumn get valueType => textEnum<TagValueType>()();

  /// 표시용 색상(ARGB). 미지정 가능.
  IntColumn get color => integer().nullable()();

  /// 한 파일에 이 태그를 여러 번 부여할 수 있는지. 태그 생성 시 사용자가 정한다.
  /// 불가면 (파일,태그)당 1회로 재부여 시 값이 갱신되고, 허용이면 다중 부여를
  /// 허용한다. 유형에 따라 달라 DB 유니크 인덱스로 못 걸어 저장소가 강제한다.
  BoolColumn get allowMultiple =>
      boolean().withDefault(const Constant(false))();
}

/// 인덱스에 실린 노드(스캔된 파일/폴더 + 사용자가 만든 키워드). 경로 외에 이동
/// 추적용 메타(크기·수정시각·부분 해시)를 함께 보관한다.
@DataClassName('FileNodeRow')
class FileNodes extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 관리 폴더 루트 기준 경로. 키워드는 경로가 아니라 이름을 담는다.
  TextColumn get path => text()();

  /// 노드 종류(파일/디렉토리/키워드). 이름 기반 저장.
  TextColumn get kind => textEnum<NodeKind>()();

  /// 파일 크기. 폴더 등 의미 없는 경우 미지정.
  IntColumn get size => integer().nullable()();

  DateTimeColumn get modifiedAt => dateTime().nullable()();

  /// 이동 추적 시 동일 파일 후보를 가리기 위한 내용 부분 해시.
  TextColumn get contentHashPrefix => text().nullable()();

  /// 폴더의 관리 방식(불투명/관리). 폴더 노드에만 설정된다. 이름 기반 저장.
  /// 처음 발견되는 폴더는 불투명이 기본이며, null은 파일(또는 방식 미지정)이다.
  TextColumn get manageMode => textEnum<FolderManageMode>().nullable()();

  /// 폴더 이동 추적용, 직속 자식 구성의 부분 시그니처. 폴더 노드에만 채워진다.
  TextColumn get childSignature => text().nullable()();

  /// 폴더가 직속으로 담고 있는 파일의 수. 폴더 노드에만 채워진다. 시스템 태그
  /// '내부 파일 수량'의 원본.
  IntColumn get childFileCount => integer().nullable()();

  /// 이미지 파일의 가로·세로 픽셀 수. 스캐너가 헤더를 파싱해 채운다. 이미지가
  /// 아니거나 크기를 못 읽으면 미지정이며, 둘은 늘 함께 채워지거나 함께 빈다.
  /// 시스템 태그 '이미지 너비'·'이미지 높이'의 원본.
  ///
  /// 옛 스키마는 둘을 한 문자열로 합쳐 담았다. 숫자로 갈라 둬야 대소 비교와
  /// 크기순 정렬이 글자 비교로 무너지지 않는다.
  IntColumn get imageWidth => integer().nullable()();
  IntColumn get imageHeight => integer().nullable()();

  /// 내부를 인덱싱하지 않는 폴더가 기억해 둔 직속 이미지 파일 이름들. 그 파일들은
  /// 노드로 실리지 않으므로 폴더 썸네일이 여기서 재료를 찾는다. 목록은 JSON 배열
  /// 한 문자열로 담아 이름에 어떤 글자가 들어와도 갈라지지 않게 한다.
  TextColumn get childImageNames => text().nullable()();

  /// 폴더가 직속으로 자체 `.filetagger/`를 가졌는지(중첩 워크스페이스의 소유 폴더).
  /// 다시 나열하지 않는 폴더의 병합 후보 관측을 되살리는 데 쓴다. "모름"이 없어
  /// nullable로 두지 않는다 — 파일·키워드와 아직 나열하지 않은 폴더는 거짓이다.
  BoolColumn get hasNestedWorkspace =>
      boolean().withDefault(const Constant(false))();

  /// 마지막 스캔에서 관측된 시각. 삭제 감지/정리에 쓰인다.
  DateTimeColumn get lastSeenAt => dateTime()();

  /// 태그가 달린 채로 스캔에서 사라졌지만(이동+수정 등으로 자동 재연결 실패)
  /// 태그를 잃지 않으려 보존한 "연결 끊김" 상태의 시각. null이면 정상(존재)
  /// 노드다. 파일이 같은 경로로 다시 나타나거나 사용자가 수동 재연결하면 지워진다.
  DateTimeColumn get missingSince => dateTime().nullable()();

  /// 같은 노드를 한 번만 인덱싱하되, **유일성은 종류 안에서만** 요구한다. 키워드는
  /// 디스크 경로가 아니라 이름을 [path]에 담으므로, 같은 이름의 파일이 있어도
  /// 서로를 밀어내지 않아야 한다.
  @override
  List<Set<Column<Object>>> get uniqueKeys => [
    {kind, path},
  ];
}

/// 파일 노드에 태그를 부여한 기록(N:M). 값은 [TagDefinitions.valueType]에
/// 따라 해석되는 문자열로 저장한다.
@DataClassName('TagAssignmentRow')
class TagAssignments extends Table {
  IntColumn get id => integer().autoIncrement()();

  IntColumn get fileNodeId =>
      integer().references(FileNodes, #id, onDelete: KeyAction.cascade)();

  IntColumn get tagDefinitionId =>
      integer().references(TagDefinitions, #id, onDelete: KeyAction.cascade)();

  /// 부여된 값. label 유형 등 값이 없으면 미지정.
  TextColumn get value => text().nullable()();

  /// 링크 값이 대상 노드를 가리키지 못하는 상태(미해결 링크)인지. 참이면 [value]는
  /// 노드 id가 아니라 외부에서 받은 원래 문자열이다. 값 안에 표식을 섞지 않는 이유는
  /// 도메인 엔티티([TagAssignment.valueUnresolved])에 적어 두었다.
  ///
  /// 세 값이 필요 없어 nullable로 두지 않는다 — "모름"이라는 상태가 없고, 링크가
  /// 아닌 부여는 늘 거짓이다.
  BoolColumn get valueUnresolved =>
      boolean().withDefault(const Constant(false))();
}

/// 중첩 워크스페이스(자체 `.filetagger/`를 가진 하위 폴더)에 대해 사용자가 확정한
/// 병합 상태의 기록. 병합 프롬프트를 반복하지 않도록 스캔이 이 목록을 걸러낸다.
///
/// 폴더의 실제 인덱싱 동작은 [FileNodes.manageMode]가 정하므로 여기엔 중복 저장하지
/// 않고, 확정 사실과 유형만 남긴다.
@DataClassName('NestedWorkspaceRow')
class NestedWorkspaces extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// 관리 폴더 루트 기준, `.filetagger/`를 소유한 하위 폴더의 상대 경로.
  TextColumn get path => text().unique()();

  /// 확정된 병합 유형. 이름 기반 저장.
  TextColumn get mode => textEnum<NestedTaggerMode>()();
}

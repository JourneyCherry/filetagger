import 'folder_manage_mode.dart';
import 'node_kind.dart';

/// 인덱스에 실린 노드 하나(스캔된 파일·폴더, 또는 사용자가 만든 키워드).
///
/// 파일·폴더는 관리 폴더 루트 기준의 상대 경로로 식별하며, 저장 계층(Drift row)과
/// 독립된 순수 도메인 표현이다. 경로 구분자는 플랫폼·저장 위치와 무관하게 항상
/// '/'로 정규화해 폴더를 다른 OS로 옮겨도 안정적으로 매칭되게 한다.
///
/// 키워드([NodeKind.keyword])는 디스크에 실체가 없어 경로 계층에 속하지 않는다. 이름을
/// 그대로 [path]에 두므로 목록에서는 루트 직속으로 나타나며, 경로 유일성은 종류
/// 안에서만 요구된다(같은 이름의 파일과 키워드가 공존할 수 있다).
class FileNode {
  const FileNode({
    this.id,
    required this.path,
    required this.kind,
    this.size,
    this.modifiedAt,
    this.contentHashPrefix,
    this.missingSince,
    this.manageMode,
    this.childSignature,
    this.childFileCount,
    this.imageWidth,
    this.imageHeight,
    this.childImageNames = const [],
    this.hasNestedWorkspace = false,
  });

  /// 저장소가 부여한 식별자. 아직 저장 전이면 null.
  final int? id;

  /// 관리 폴더 루트 기준 상대 경로('/' 구분). 키워드는 경로가 아니라 이름이다.
  final String path;

  final NodeKind kind;

  /// 파일 크기(바이트). 디스크 파일이 아니면 null.
  final int? size;

  /// 파일시스템이 기록한 마지막 수정 시각. 파일은 내용이, 폴더는 **직속 항목 구성**
  /// (생성·삭제·이름 변경)이 마지막으로 바뀐 때다 — 파일 내용이나 더 깊은 곳의 변경은
  /// 폴더의 값을 움직이지 않는다. 시스템 태그 '수정 시각'의 원본.
  ///
  /// 폴더에서는 이 값이 **"저장된 직속 나열 결과가 이 시각까지 유효하다"는 보증**을
  /// 겸한다: 다음 스캔은 값이 그대로인 불투명 폴더를 다시 나열하지 않고 저장값을
  /// 쓴다. 그래서 나열과 같은 순간에 바뀌어 보증할 수 없는 폴더는 값을 비워 둔다
  /// (다음 스캔이 다시 나열해 채운다). 키워드는 늘 null이다.
  final DateTime? modifiedAt;

  /// 이동 추적용 내용 부분 해시. 스캐너가 파일 앞부분을 읽어 채운다.
  final String? contentHashPrefix;

  /// 태그를 보존한 채 "연결 끊김" 상태로 남은 시각. null이면 실제 존재하는
  /// 노드다. 사라진 태그된 노드가 자동 재연결되지 못했을 때 설정된다.
  final DateTime? missingSince;

  /// 폴더의 관리 방식(내부 인덱싱 여부). 폴더 노드에만 채워지며 그 외는 null.
  /// 처음 발견되는 폴더는 [FolderManageMode.opaque]가 기본이다.
  final FolderManageMode? manageMode;

  /// 폴더 이동 추적용, 직속 자식 구성의 부분 시그니처. 폴더 노드에만 채워진다.
  /// 내용 해시가 없는 폴더를 이동 후에도 동일 폴더로 알아보기 위해 스캐너가
  /// 직속 자식 이름 구성으로 계산한다. 자식이 없으면(빈 폴더) null이다.
  final String? childSignature;

  /// 폴더가 직속으로 담고 있는 **파일**의 수(하위 폴더와 그 안은 세지 않는다).
  /// 폴더 노드에만 채워지며 그 외는 null이다. 시스템 태그 '내부 파일 수량'의 원본.
  ///
  /// 내부를 인덱싱하지 않는 불투명 폴더에도 채워진다 — 스캐너는 이동 시그니처를
  /// 만드느라 어차피 직속 자식 목록을 만들므로, 세는 데 드는 파일시스템 접근이 없다.
  final int? childFileCount;

  /// 이미지 파일의 가로 픽셀 수. 스캐너가 이미지 헤더를 파싱해 채운다. 이미지가
  /// 아니거나 크기를 못 읽으면 null이다. 시스템 태그 '이미지 너비'의 원본.
  ///
  /// [imageHeight]와 **따로 담는 것은 의도**다 — 합쳐 두면 크기순 정렬·비교 필터가
  /// 글자 비교로 무너지고, 둘을 견주는 파생값(화면비 등)을 세울 자리가 없다.
  final int? imageWidth;

  /// 이미지 파일의 세로 픽셀 수. 채워지는 조건은 [imageWidth]와 같다(둘은 늘 함께
  /// 채워지거나 함께 비어 있다). 시스템 태그 '이미지 높이'의 원본.
  final int? imageHeight;

  /// 내부를 인덱싱하지 않는 폴더가 기억해 둔 **직속 이미지 파일 이름**들(이름순,
  /// 겹쳐 쌓기 상한까지). 그 파일들은 노드로 실리지 않아 인덱스만 봐서는 폴더가
  /// 무엇을 담았는지 알 수 없는데, 폴더 썸네일은 그 이름만 있으면 그린다.
  ///
  /// 경로가 아니라 **이름**으로 담는 것은 의도다 — 폴더가 옮겨져도 그대로 쓰인다.
  /// 내부가 인덱싱되는 폴더는 그 자식들이 이미 노드로 있으므로 비운다(같은 사실을
  /// 두 자리에 두지 않는다).
  final List<String> childImageNames;

  /// 폴더가 직속으로 자체 `.filetagger/`를 가졌는지(중첩 워크스페이스의 소유 폴더).
  /// 폴더 노드에만 의미가 있다.
  ///
  /// 스캔 결과의 병합 후보는 나열에서 나오는데, 직속 구성이 그대로인 폴더는 다시
  /// 나열하지 않으므로 **이 관측을 저장해 두었다가 되살려야** 한다 — 빠뜨리면 그
  /// 폴더에 대해 사용자가 내린 병합 결정이 "사라진 태거"의 것으로 읽혀 지워진다.
  final bool hasNestedWorkspace;

  /// 디스크에 있는 디렉토리인지.
  bool get isDirectory => kind == NodeKind.directory;

  /// **디스크에 있는 일반 파일**인지. "폴더가 아님"과 다르다 — 키워드는 둘 다
  /// 아니므로, 파일 실체를 전제하는 동작(열기·해시·확장자·자기 이미지 썸네일)은
  /// 이 값을 물어야 한다.
  bool get isFile => kind == NodeKind.file;

  /// 디스크에 남지 않고 DB에만 있는 키워드인지.
  bool get isKeyword => kind == NodeKind.keyword;

  /// 파일이 사라져 태그만 보존 중인지(수동 재연결 대상).
  bool get isMissing => missingSince != null;

  /// 목록 표시에 쓰는 마지막 경로 세그먼트. 정렬·표시가 노드마다 되풀이해 묻는
  /// 자리라 조각 목록을 만들지 않고 마지막 구분자 뒤만 잘라 낸다.
  String get name {
    final slash = path.lastIndexOf('/');
    return slash < 0 ? path : path.substring(slash + 1);
  }
}

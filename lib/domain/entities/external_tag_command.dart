import 'tag_value_type.dart';

/// 밖에서(콘솔 명령·명령 파일) 들어온 태그 조작 하나.
///
/// 입구가 여럿이어도 **판정은 하나**여야 하므로, 어느 입구로 들어왔든 이 표현으로
/// 접혀 같은 해석기를 지난다.
///
/// 이 엔티티는 **표현**일 뿐 유효성을 판정하지 않는다. 대상 노드·태그 정의를 실제로
/// 찾아보는 판정(시스템 태그 제외, 값 유형 대조, 없는 태그 처리 등)은 적용 유즈케이스가
/// 한다 — 여기서 알 수 있는 것은 형식뿐이다.
class ExternalTagCommand {
  const ExternalTagCommand({
    required this.targetPath,
    required this.tagName,
    this.operation = ExternalCommandOperation.add,
    this.value,
    this.missingTag = MissingTagPolicy.fail,
    this.createValueType,
    this.targetKind = ExternalNodeKind.file,
    this.valueKind = ExternalNodeKind.file,
    this.missingKeyword = MissingKeywordPolicy.fail,
    this.missingLink = MissingLinkPolicy.fail,
    this.createAllowMultiple,
    this.createColor,
  });

  /// 대상의 **워크스페이스 루트 기준 상대 경로**(또는 [targetKind]가 키워드면 그
  /// 키워드의 이름). 절대 경로를 쓰지 않는 이유는 관리 폴더가 통째로 이동·복사되기
  /// 때문이다(그때 절대 경로는 모두 깨진다).
  ///
  /// 디스크 노드를 지목하는 수단은 이 경로뿐이다 — 크기·해시 같은 대조 필드를 두지
  /// 않는다. 그 대가로 "지워진 파일 자리에 생긴 새 파일에 태그가 붙는" 오적용은
  /// 감수한다.
  final String targetPath;

  /// 태그를 **이름으로** 지목한다. 외부 앱은 DB의 정의 id를 알 수 없다.
  final String tagName;

  final ExternalCommandOperation operation;

  /// 태그값. 값 없는 태그(label)이거나 태그 전체를 제거할 때는 null이다.
  ///
  /// 해석은 태그의 값 유형에 달렸고 적용 시점에 이뤄진다 — 특히 image는 **외부
  /// 이미지 파일의 경로**(앱이 캐시에 등록해 캐시 키로 바꾼다), link는 **대상의
  /// 워크스페이스 상대 경로**(앱이 노드 id로 해석한다)다. 외부 앱은 캐시 키도 노드
  /// id도 모르기 때문이다.
  final String? value;

  /// 지목한 이름의 태그가 없을 때의 처리. **전역 설정이 아니라 명령별**로 가르는
  /// 이유는, 규율 있는 확장과 아무 확장이 한 워크스페이스에 섞일 수 있어서다.
  final MissingTagPolicy missingTag;

  /// [MissingTagPolicy.create]로 태그를 만들 때 쓸 값 유형. 기본값을 두지 않는
  /// 이유는 오타 하나가 유령 태그를 만들기 때문이다(없으면 생성이 실패한다).
  ///
  /// 태그가 이미 있다면 대조에 쓰인다 — 다르면 강제 변환하지 않고 실패한다.
  final TagValueType? createValueType;

  /// [targetPath]를 무엇으로 읽을지. 키워드는 디스크에 없어 경로로 지목할 수 없으므로,
  /// 경로와 이름을 가르는 판별이 필요하다(생략하면 경로).
  final ExternalNodeKind targetKind;

  /// link 값([value])이 가리키는 대상을 무엇으로 읽을지. **[targetKind]와 따로 두는
  /// 이유**는 둘이 대개 다르기 때문이다 — 그림 **파일**에 작가 **키워드**를 링크로
  /// 거는 것이 이 값의 주 용도다.
  final ExternalNodeKind valueKind;

  /// 지목한 키워드가 없을 때의 처리. 대상([targetPath])과 링크 값 **양쪽에 함께**
  /// 적용된다 — 두 자리에서 뜻이 같아 필드를 나눌 이유가 없다.
  final MissingKeywordPolicy missingKeyword;

  /// link 값이 가리키는 대상을 찾지 못했을 때의 처리. [missingKeyword]와 자리가
  /// 겹치지 않는다 — 그쪽은 "없으면 만들까"이고 이쪽은 **만들지 않기로 한 뒤**
  /// "그래도 값을 남길까"라, 키워드 링크에서는 생성이 먼저 판정되고 이 정책이 뒤를
  /// 받는다. 파일 링크에는 생성이라는 선택지가 없어 이 정책만 걸린다.
  final MissingLinkPolicy missingLink;

  /// [MissingTagPolicy.create]로 태그를 만들 때의 다중 부여 허용. null이면 단일값
  /// 태그로 만든다.
  ///
  /// **적으면 그대로 존중한다** — 오타가 유령 태그를 만드는 것을 막는 가드는 "필드를
  /// 안 받는 것"이 아니라 [createValueType]처럼 "기본값을 두지 않는 것"이다. 받지
  /// 않으면 다중값 태그를 내보내 되받을 때 값 여럿이 마지막 하나로 조용히 접힌다
  /// (단일값 태그는 재부여가 갱신이므로).
  final bool? createAllowMultiple;

  /// [MissingTagPolicy.create]로 태그를 만들 때의 표시 색상(ARGB). null이면 미지정.
  final int? createColor;

  @override
  bool operator ==(Object other) =>
      other is ExternalTagCommand &&
      other.targetPath == targetPath &&
      other.tagName == tagName &&
      other.operation == operation &&
      other.value == value &&
      other.missingTag == missingTag &&
      other.createValueType == createValueType &&
      other.targetKind == targetKind &&
      other.valueKind == valueKind &&
      other.missingKeyword == missingKeyword &&
      other.missingLink == missingLink &&
      other.createAllowMultiple == createAllowMultiple &&
      other.createColor == createColor;

  @override
  int get hashCode => Object.hash(
    targetPath,
    tagName,
    operation,
    value,
    missingTag,
    createValueType,
    targetKind,
    valueKind,
    missingKeyword,
    missingLink,
    createAllowMultiple,
    createColor,
  );
}

/// 외부 명령이 노드를 지목하는 방식.
///
/// 앱 안의 [NodeKind]와 이름을 맞추되 **별개의 열거**다 — 이쪽은 공개 계약이라
/// 내부 열거를 고쳐도 형식이 따라 흔들리면 안 되고, 파일과 폴더를 가르지도 않는다.
enum ExternalNodeKind {
  /// 워크스페이스 루트 기준 상대 경로로 찾는다(기본값).
  file,

  /// [file]과 같다. 인덱스는 경로 하나로 파일·폴더를 함께 찾으므로 앱은 둘을
  /// 구분하지 않지만, 외부 앱이 뜻을 적어 두고 싶을 때를 위해 받는다.
  directory,

  /// 키워드의 **이름**으로 찾는다.
  keyword,
}

/// 지목한 키워드가 없을 때 어떻게 할지.
enum MissingKeywordPolicy {
  /// 만들지 않고 실패로 남긴다(기본값).
  fail,

  /// 그 이름의 키워드를 만들어 진행한다. 키워드는 이름이 전부라 만들 때 더 받을
  /// 것이 없다.
  create,
}

/// link 값이 가리키는 대상을 찾지 못했을 때 어떻게 할지.
enum MissingLinkPolicy {
  /// 부여하지 않고 실패로 남긴다(기본값 — 오타 난 경로가 조용히 값으로 굳지 않게).
  fail,

  /// 적어 보낸 원문(상대 경로·키워드 이름)을 값으로 두고 **미해결 링크**로 표시한다
  /// ([TagAssignment.valueUnresolved]). 태그 묶음을 통째로 옮길 때 대상이 아직(또는
  /// 영영) 없는 링크를 버리지 않기 위한 것 — 버리면 사용자가 나중에 재연결할 기회가
  /// 사라진다.
  keep,
}

/// 명령이 태그 부여에 가하는 조작.
///
/// 다중 부여를 허용하지 않는 태그에서는 [add]와 [replace]가 같은 결과가 된다
/// (부여 저장소가 upsert로 처리한다). 둘을 가르는 것은 다중값 태그다.
///
/// 이름으로 저장해 값 순서가 바뀌어도 영향받지 않는다(태그 유형 저장과 같은 원칙).
enum ExternalCommandOperation {
  /// 값을 부여한다. 다중값 태그면 기존 값을 남긴 채 하나 더 붙는다.
  add,

  /// 그 태그의 기존 부여를 모두 걷어내고 이 값 하나로 둔다.
  replace,

  /// 부여를 제거한다. 값을 주면 그 값의 부여만, 주지 않으면 그 태그의 부여 전부.
  remove,
}

/// 지목한 이름의 태그가 워크스페이스에 없을 때 어떻게 할지.
enum MissingTagPolicy {
  /// 만들지 않고 실패로 남긴다(기본값 — 오타가 유령 태그가 되지 않게).
  fail,

  /// 명령이 지정한 값 유형으로 태그를 만들어 진행한다.
  create,
}

/// 명령이 적용되지 못한 이유. 밖에서 기계적으로 분기할 수 있도록 이름으로 낸다
/// (값 순서 변경에 영향받지 않는다).
///
/// **"보류"는 여기 없다** — 디스크에는 있는데 인덱스에만 없는 대상(스캔이 아직 잡지
/// 못한 것)은 사유가 아니라 별도의 판정이다. 기다려도 달라지지 않는 것만 여기 든다.
enum CommandFailureReason {
  /// 항목을 명령으로 읽지 못했다(JSON이 아니거나, 필수 필드가 없거나, 모르는 이름).
  malformed,

  /// 대상 경로가 디스크에 없다. 파일을 먼저 쓰고 나서 태그를 거는 것이 약속이므로,
  /// 곧 나타나기를 기다리지 않고 즉시 실패로 본다.
  ///
  /// 키워드 대상도 이 사유를 쓴다. 키워드는 앱이 만들어야만 존재하므로 **기다릴 경합이
  /// 없어 보류가 아예 없다** — 없으면(그리고 [MissingKeywordPolicy.create]도 아니면)
  /// 곧바로 실패다.
  targetMissing,

  /// 디스크에는 있으나 관리 범위 밖이라(불투명 폴더 안 등) 인덱스에 들어올 수 없다.
  targetNotManaged,

  /// 시스템 태그는 외부 조작 대상이 아니다 — 자동 파생이고, 이름 태그는 편집이
  /// 디스크 rename이라 태그를 거는 명령이 파일을 옮기는 통로가 된다.
  systemTag,

  /// 그 이름의 태그가 없고 명령이 [MissingTagPolicy.create]도 아니다.
  tagMissing,

  /// 태그를 만들어야 하는데 값 유형이 없거나 모르는 이름이다.
  valueTypeMissing,

  /// 이미 있는 태그의 값 유형이 명령이 요구한 것과 다르다(강제 변환하지 않는다).
  valueTypeMismatch,

  /// 값을 태그의 값 유형으로 해석하지 못했다(숫자·날짜 형식, 없는 이미지 파일,
  /// 가리키는 노드가 없는 링크 등).
  invalidValue,
}

/// 사유만으로는 갈리지 않는 세부 갈래. [CommandFailureReason] 하나가 성격이 다른
/// 실패 여럿을 덮을 때, 무엇을 고쳐야 하는지 짚어 주는 자리다.
///
/// **문장이 아니라 갈래로 두는 이유**는 이 계층이 순수 Dart라 번역본을 얻을 길이
/// 없기 때문이다(`ARCHITECTURE.md`의 "domain은 이름을 짓지 않는다"). 사유를 문장으로
/// 적어 두면 어느 언어로 낼지를 domain이 정해 버려, 콘솔이 고른 언어와 어긋난다.
/// 받는 쪽(화면·콘솔)이 이 이름을 그대로 보인다.
///
/// **사유와 1:1로 갈리는 실패에는 붙이지 않는다** — 사유가 이미 말한 것을 되풀이할
/// 뿐이라, 그런 자리는 세부가 없다(null).
enum CommandFailureDetail {
  /// 대상 경로가 관리 폴더 안의 상대 경로가 아니다.
  pathOutsideWorkspace,

  /// 키워드 이름이 규칙에 어긋난다. 어긋난 갈래는 함께 실린 원문이 말한다.
  keywordNameInvalid,

  /// 그 이름의 키워드가 없다(파일 대상이 없는 것과 가른다).
  keywordMissing,

  /// 그 경로에 파일은 없지만 **같은 이름의 키워드는 있다**. 키워드는 경로 계층 밖이라
  /// 대상 종류로만 가리므로, 종류를 바로잡으면 그대로 서는 자리다.
  keywordWithSameName,

  /// 값을 숫자로 읽지 못했다.
  notNumber,

  /// 값을 날짜로 읽지 못했다.
  notDate,

  /// 이미지를 캐시에 등록하지 못했다(이미지로 읽히지 않거나 읽을 수 없다).
  imageUnusable,

  /// 링크가 가리키는 키워드를 찾지 못했다.
  linkKeywordMissing,

  /// 링크가 가리키는 노드를 찾지 못했다.
  linkTargetMissing,

  /// 링크 값이 관리 폴더 안의 상대 경로가 아니다.
  linkPathOutsideWorkspace,

  /// 노드 id를 받는 자리(id로 지목한 링크 값)에 정수가 아닌 것이 왔다.
  notNodeId,
}

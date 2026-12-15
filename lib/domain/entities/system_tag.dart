import 'assigned_tag.dart';
import 'file_node.dart';
import 'tag_assignment.dart';
import 'tag_definition.dart';
import 'tag_value_type.dart';

/// OS/파일 자체에서 파생되는 자동 태그의 카탈로그.
///
/// 사용자 정의 태그와 달리 DB에 저장되지 않고 [FileNode]에서 **계산**으로만
/// 존재한다. 값은 항상 계산되어 필터/정렬에 참여하고, 표시 여부만 워크스페이스
/// 보기 설정으로 토글한다. 태그 시스템 전체가 `int` 식별자와 [AssignedTag]로
/// 태그를 소비하므로, 시스템 태그는 **안정적인 음수 id**를 가진 합성 태그로 만들어
/// 필터/정렬/표시에 그대로 녹아들게 한다.
///
/// [id]는 저장·직렬화(필터·정렬 참조)에 쓰이므로 값을 바꾸지 않는다. **없앤 태그의
/// id도 다시 쓰지 않는다** — 저장된 필터·정렬·프리셋이 그 id를 여전히 가리킬 수 있어,
/// 재사용하면 옛 참조가 엉뚱한 태그로 되살아난다. 사라진 id를 가리키는 참조는 불러올
/// 때 걸러진다.
///
/// 쓰였다가 없앤 id: -4(이미지 크기 — 가로·세로를 한 문자열에 합쳐 담던 태그로,
/// [imageWidth]·[imageHeight]로 갈라졌다).
enum SystemTag {
  /// 파일 크기(바이트). 폴더는 값 없음.
  fileSize(id: -1, valueType: TagValueType.number),

  /// 마지막 수정 시각. 파일은 내용이, 폴더는 직속 항목 구성(생성·삭제·이름 변경)이
  /// 마지막으로 바뀐 때다([FileNode.modifiedAt]). 키워드는 값 없음이고, 폴더도 막
  /// 바뀌어 스캔이 그 시각을 보증하지 못한 동안은 값 없음이다.
  modifiedTime(id: -2, valueType: TagValueType.date),

  /// 파일 확장자(점 제외, 소문자). 폴더·확장자 없는 파일은 값 없음.
  extension(id: -3, valueType: TagValueType.text),

  /// 이미지의 가로 픽셀 수. 이미지가 아니거나 크기를 못 읽으면 값 없음.
  ///
  /// [imageHeight]와 **따로 서는 것이 요점**이다 — 합쳐 두면 글자로 비교되어 크기순
  /// 정렬도, "너비가 얼마 이상" 같은 조건도 설 수 없다.
  imageWidth(id: -9, valueType: TagValueType.number),

  /// 이미지의 세로 픽셀 수. 붙는 조건은 [imageWidth]와 같다(둘은 늘 함께 붙거나
  /// 함께 없다).
  imageHeight(id: -10, valueType: TagValueType.number),

  /// 이미지의 화면비(너비÷높이). [imageWidth]·[imageHeight]가 둘 다 있어야 붙는다.
  ///
  /// 저장 컬럼이 없는 **파생값**이다 — 너비·높이를 따로 세워 둔 덕에 새 스캔도 새
  /// 컬럼도 없이 계산만으로 선다(그 둘을 가른 결정이 이 태그의 출처다). 가로로 길수록
  /// 값이 크므로 오름차순은 세로 → 가로, 내림차순은 가로 → 세로 순이 된다.
  ///
  /// 소수 자릿수를 [_aspectRatioFractionDigits]로 끊는 것은 표시를 고르게 하는 동시에
  /// **같은 화면비끼리 한 값으로 접히게** 하려는 것이다 — 픽셀 수가 조금 달라도 같은
  /// 비율이면 그룹·필터에서 한 덩어리가 된다.
  aspectRatio(id: -11, valueType: TagValueType.number),

  /// 노드 이름. **수정 가능** — 디스크 노드는 값 편집 시 실제 rename되고, 키워드는
  /// 디스크에 실체가 없어 저장된 이름만 바뀐다.
  fileName(id: -5, valueType: TagValueType.text, editable: true),

  /// 폴더가 직속으로 담은 파일 수. **폴더에만 붙으므로 디렉토리 표식을 겸한다** —
  /// 파일·키워드는 값 없음이라 '있음'으로 폴더만, '제외'로 파일만 걸러낼 수 있다.
  /// 빈 폴더도 0을 값으로 가져(값 없음이 아니다) 그 갈래가 수량과 무관하게 선다.
  childFileCount(id: -6, valueType: TagValueType.number),

  /// 키워드 표식(label). 디스크에 실체가 없는 노드에만 붙는다. [childFileCount]가
  /// 폴더에 대해 그러하듯 노드 종류를 가르는 층위이며, '제외'로 키워드를 목록에서
  /// 감추는 것이 이 태그의 주 용도다.
  keyword(id: -7, valueType: TagValueType.label),

  /// 미해결 링크 표식(label). 대상을 가리키지 못하는 링크 태그를 **하나라도** 가진
  /// 노드에 붙는다. 다른 시스템 태그와 달리 노드 자신이 아니라 그 노드의 **부여
  /// 목록**에서 나오며, 사라진 대상을 찾아 재연결하거나 지우는 자리를 찾는 수단이다.
  unresolvedLink(id: -8, valueType: TagValueType.label),

  /// 연결 끊김 표식(label). 디스크에서 사라졌지만 아직 추적 중인 노드에 붙는다.
  /// 목록은 이것을 빨간 이름과 아이콘으로도 알리지만, 태그로 두어야 조건으로 골라 모으고
  /// (재연결·정리할 자리 찾기) 콘솔의 조회에도 같은 이름으로 실린다.
  disconnected(id: -12, valueType: TagValueType.label);

  const SystemTag({
    required this.id,
    required this.valueType,
    this.editable = false,
  });

  /// 안정적 음수 식별자(저장·직렬화용).
  final int id;

  final TagValueType valueType;

  /// 값 편집이 원본(파일명 등)에 반영되어 실제로 바뀌는지. false면 읽기 전용.
  final bool editable;

  /// [node]에 대한 이 시스템 태그의 값. 해당 노드에 의미가 없으면(폴더의 크기 등)
  /// null을 돌려 "그 노드엔 이 시스템 태그가 없음"을 나타낸다.
  ///
  /// [assignments]는 그 노드에 붙은 부여 목록으로, **노드만 봐서는 알 수 없는**
  /// 시스템 태그([unresolvedLink])가 쓴다. 링크 해석이 끝난 목록을 넘겨야 한다
  /// ([resolveLinkAssignments]) — 떠 버린 id는 해석 시점에야 드러나기 때문이다.
  String? valueFor(FileNode node, {List<AssignedTag> assignments = const []}) {
    switch (this) {
      case SystemTag.fileSize:
        final size = node.size;
        return (!node.isFile || size == null) ? null : size.toString();
      case SystemTag.modifiedTime:
        return node.modifiedAt?.toIso8601String();
      case SystemTag.extension:
        // 파일 이름에서만 뽑는다. 키워드 이름이 확장자처럼 끝나도(예: 그림.png)
        // 파일이 아니므로 확장자를 갖지 않는다.
        return node.isFile ? _extensionOf(node.name) : null;
      case SystemTag.imageWidth:
        return node.imageWidth?.toString();
      case SystemTag.imageHeight:
        return node.imageHeight?.toString();
      case SystemTag.aspectRatio:
        final width = node.imageWidth;
        final height = node.imageHeight;
        // 한쪽이라도 없거나 양수가 아니면 비율이 성립하지 않는다(헤더가 깨진 이미지).
        if (width == null || height == null || width <= 0 || height <= 0) {
          return null;
        }
        return (width / height).toStringAsFixed(_aspectRatioFractionDigits);
      case SystemTag.fileName:
        return node.name;
      case SystemTag.childFileCount:
        if (!node.isDirectory) return null;
        // 스캔 전(컬럼 신설 직후 등)이라 수량을 모르는 폴더도 값을 비우지 않는다 —
        // 비우면 '있음'으로 폴더만 거르던 필터에서 그 폴더들만 조용히 빠진다.
        // 다음 스캔이 실제 수량으로 덮는다.
        return (node.childFileCount ?? 0).toString();
      case SystemTag.keyword:
        return node.isKeyword ? '' : null;
      case SystemTag.unresolvedLink:
        return assignments.any((a) => a.valueUnresolved) ? '' : null;
      case SystemTag.disconnected:
        return node.isMissing ? '' : null;
    }
  }

  /// 저장값을 **화면에 보일 모양**으로 바꾼 것. 대부분은 저장값 그대로이고, 화면비만
  /// 나눗셈 결과 대신 `가로:세로`로 되살린다 — 필터·정렬·그룹은 저장값(소수)을 그대로
  /// 쓰므로 수로 견주는 성질은 그대로다([_aspectRatioAsFraction]).
  String displayValue(String value) => switch (this) {
    SystemTag.aspectRatio => _aspectRatioAsFraction(value) ?? value,
    _ => value,
  };
}

/// [SystemTag.aspectRatio] 값을 끊는 소수 자릿수. 값의 단일 출처이며, 자릿수를
/// 좁힐수록 서로 가까운 비율이 같은 값으로 접혀 그룹이 굵어진다.
const int _aspectRatioFractionDigits = 2;

/// [_aspectRatioAsFraction]이 고를 분모의 상한. 값의 단일 출처이며, 키울수록 낯선
/// 비율까지 정확히 맞추지만 그만큼 읽기 어려운 정수쌍이 나온다.
const int _aspectRatioMaxDenominator = 16;

/// 소수로 저장된 화면비를 `가로:세로`로 되살린다. 수로 읽히지 않으면 null.
///
/// 저장값은 소수 자릿수를 끊은 것이라 원래 픽셀 수는 알 수 없다. 그래서 **분모가
/// [_aspectRatioMaxDenominator] 이하인 분수 중 저장값에 가장 가까운 것**을 고른다 —
/// 흔한 화면비는 익숙한 정수쌍으로 되살아나고, 낯선 비율도 뜻이 통하는 쌍으로 앉는다.
/// 오차가 같으면 먼저 본 쪽(분모가 작은 쪽)이 남아 늘 기약분수로 나온다.
String? _aspectRatioAsFraction(String value) {
  final ratio = double.tryParse(value);
  if (ratio == null || ratio <= 0) return null;
  var bestWidth = 1;
  var bestHeight = 1;
  var bestError = double.infinity;
  for (var height = 1; height <= _aspectRatioMaxDenominator; height++) {
    final width = (ratio * height).round();
    if (width <= 0) continue;
    final error = (width / height - ratio).abs();
    if (error >= bestError) continue;
    bestError = error;
    bestWidth = width;
    bestHeight = height;
  }
  return '$bestWidth:$bestHeight';
}

/// 파일 이름에서 확장자(점 제외, 소문자)를 뽑는다. 점이 없거나 끝이 점이면 null.
/// 선두 점만 있는 이름(예: `.gitignore`)은 확장자로 보지 않는다.
String? _extensionOf(String name) {
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return null;
  return name.substring(dot + 1).toLowerCase();
}

/// 식별자 → 시스템 태그. [systemTagById]가 나눠 쓴다.
final Map<int, SystemTag> _tagsById = {
  for (final t in SystemTag.values) t.id: t,
};

/// 식별자가 시스템 태그의 것(음수)인지.
bool isSystemTagId(int id) => id < 0;

/// **쓰였다가 없앤** 시스템 태그의 id인지 — 음수이면서 지금의 카탈로그에 없는 것.
///
/// 없앤 id는 다시 쓰지 않는다는 규칙 덕에 따로 목록을 들 필요가 없다. 이 갈래는
/// 사용자가 지운 태그와 **성격이 다르다**: 사용자 태그는 실수로 지웠을 수 있어 저장된
/// 참조를 남겨 두지만(불러올 때만 걸러 낸다), 없앤 시스템 태그는 **영영 돌아오지
/// 않으므로** 남겨 둘 값이 없다 — 보기 설정과 조건 프리셋에서 걷어내는 것이
/// [purgeRetiredFromViewSettings]·[purgeRetiredFromPresets]이다.
bool isRetiredSystemTagId(int id) => isSystemTagId(id) && _tagsById[id] == null;

/// [node]에 붙은 이 부여를 칩에서 눌러 값을 편집할 수 있는지. 시스템 태그는 수정
/// 가능한 것(파일 이름)만, 사용자 태그는 값을 갖는 것만 편집 가능하다.
///
/// 연결 끊긴 노드의 시스템 태그는 편집할 수 없다 — 그 편집은 디스크의 원본을 고치는
/// 것인데(파일 이름이면 실제 rename) 원본이 디스크에 없다. 사용자 태그는 노드에 매인
/// 것이라 연결이 끊겨도 그대로 편집된다.
bool isEditableAssignment(AssignedTag tag, {required FileNode node}) {
  if (isSystemTagId(tag.tagDefinitionId)) {
    if (node.isMissing) return false;
    return systemTagById(tag.tagDefinitionId)?.editable ?? false;
  }
  return tag.definition.hasValue;
}

/// 식별자로 시스템 태그를 찾는다. 없으면 null.
SystemTag? systemTagById(int id) => _tagsById[id];

/// 표시 이름 [name]을 입힌 시스템 태그 하나의 정의(항상 시스템 소유).
///
/// 이름은 표시 언어를 타므로 이 계층이 스스로 짓지 못하고 받는다. 화면(번역본에서)과
/// 콘솔(이름표 표에서) 양쪽이 이름만 달리 구해 **같은 모양**을 세우도록 조립은 여기
/// 하나에 둔다.
TagDefinition systemTagDefinitionNamed(SystemTag tag, String name) =>
    TagDefinition(
      id: tag.id,
      name: name,
      valueType: tag.valueType,
      isSystem: true,
    );

/// [node]가 가지는 시스템 태그의 부여 기록(값 있는 것만). 저장된 노드에만 붙인다 —
/// 아직 저장 전(id 없음) 노드는 부여가 가리킬 자리가 없어 제외한다. 합성 부여이므로
/// [TagAssignment.id]는 null이다.
///
/// **연결 끊긴 노드도 받는다.** 크기·수정 시각·확장자 등은 디스크에서 사라지기 전 마지막
/// 으로 본 값이다. 빼면 [SystemTag.disconnected]가 정작 그 노드들에 붙지 않아 연결 끊김
/// 조건이 아무것도 못 고르고, 이름·확장자로 찾을 때도 재연결할 노드가 빠진다. 연결 끊긴
/// 노드에서 원본을 고치는 편집은 [isEditableAssignment]가 막는다.
///
/// [assignments]는 그 노드의 **사용자 태그 부여 목록**이다. 시스템 태그 대부분은
/// 노드 하나만 보고 계산되지만 [SystemTag.unresolvedLink]는 부여를 봐야 알 수 있어,
/// 계산 경로가 여기까지 넓다. 넘기지 않으면 그런 태그는 붙지 않는다.
///
/// [definitions]는 표시용 정의다. 이름이 표시 언어에 따라 갈리므로 이 계층이 스스로
/// 짓지 않고 받는다 — 순수 Dart라 번역본을 얻을 길이 없기 때문이다.
List<AssignedTag> systemAssignmentsFor(
  FileNode node, {
  required Map<SystemTag, TagDefinition> definitions,
  List<AssignedTag> assignments = const [],
}) {
  final nodeId = node.id;
  if (nodeId == null) return const [];
  final result = <AssignedTag>[];
  for (final t in SystemTag.values) {
    final value = t.valueFor(node, assignments: assignments);
    if (value == null) continue;
    result.add(
      AssignedTag(
        assignment: TagAssignment(
          fileNodeId: nodeId,
          tagDefinitionId: t.id,
          value: value,
        ),
        definition: definitions[t]!,
      ),
    );
  }
  return result;
}

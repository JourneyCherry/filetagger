import 'external_tag_command.dart';

/// 콘솔이 **id로** 지목한 태그 조작 하나.
///
/// [ExternalTagCommand]와 갈라 둔 이유는 지목하는 수단이 다르기 때문이다. 그쪽은
/// 명령 파일의 표현이라 **다른 워크스페이스에서도 뜻이 서야** 해서 경로·이름으로
/// 지목하고, 이쪽은 같은 DB를 상대로 한 실행 안에서만 쓰여 **정확히 그 노드·그 태그**를
/// 짚는다. id는 DB마다 따로 매겨지므로 이 표현은 파일로 건너가지 않는다.
///
/// 판정 규칙(값 유형 해석·멱등·시스템 태그 거부)은 같은 해석기가 함께 쥔다
/// ([ApplyExternalCommands.applyById]).
class NodeTagCommand {
  const NodeTagCommand({
    required this.nodeId,
    required this.tagId,
    this.operation = ExternalCommandOperation.add,
    this.value,
  });

  final int nodeId;
  final int tagId;
  final ExternalCommandOperation operation;

  /// 태그값. 해석은 태그의 값 유형에 달렸다 — link는 **대상 노드의 id**, image는
  /// 외부 이미지 파일의 경로다. 값 없는 태그이거나 태그 전체를 제거할 때는 null이다.
  final String? value;

  @override
  bool operator ==(Object other) =>
      other is NodeTagCommand &&
      other.nodeId == nodeId &&
      other.tagId == tagId &&
      other.operation == operation &&
      other.value == value;

  @override
  int get hashCode => Object.hash(nodeId, tagId, operation, value);
}

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// [from] 행에서 **한 화면** 떨어진 행을 셈한다([delta]는 +1 아래·-1 위). 아직 잴 수
/// 없으면 null.
typedef PageRowStep = int? Function(int from, int delta);

/// 목록 보기가 채우고 셸이 읽는 셈 자리.
///
/// **왜 신호로 떼어 두는가**: Page 키가 갈 자리는 창 크기와 그 사이 행들의 실제 길이를
/// 알아야 셈할 수 있고, 그것을 아는 것은 목록 위젯뿐이다. 반면 목록 보기의 커서와 선택은
/// 셸이 쥔다(그룹 헤더에 선 때의 선택 규칙 등이 셸의 몫이다). 셸이 위젯을 직접 붙들지
/// 않도록 셈만 여기에 올려 둔다. 다른 보기들은 제 커서를 스스로 쥐어 이 자리를 쓰지 않는다.
///
/// **프로바이더 상태가 아니라 그릇 하나를 두고 그 안의 값만 바꾼다.** 셈이 바뀌는 것은
/// 누구도 다시 그릴 일이 아니고, 위젯이 서고 사라지는 자리(initState·dispose)에서
/// 프로바이더 상태를 바꾸는 것은 Riverpod가 막기 때문이다.
class PageRowStepSlot {
  PageRowStep? _step;

  /// 지금 올려진 셈. 목록이 떠 있지 않으면 null.
  PageRowStep? get step => _step;

  void provide(PageRowStep step) => _step = step;

  /// 올려 둔 셈을 거둔다. **올린 것과 같은 셈일 때만** 거두어, 목록이 새로 섰다가 옛
  /// 목록이 뒤늦게 사라질 때 새 것을 지우지 않는다.
  void withdraw(PageRowStep step) {
    if (_step == step) _step = null;
  }
}

final pageRowStepProvider = Provider<PageRowStepSlot>((_) => PageRowStepSlot());

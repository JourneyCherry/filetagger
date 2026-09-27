import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:super_sliver_list/super_sliver_list.dart' show ListController;

import '../theme.dart';
import 'navigation_cursor.dart';

/// 한 행이 스크롤 방향으로 차지하는 구간(앞머리 좌표와 길이).
typedef RowSpan = ({double leading, double extent});

/// 커서가 놓인 **칸**(한 행 안의 태그 칩 등)을 가장 가까운 뷰포트로 밀어 넣는다.
///
/// 행 단위 드러내기와 달리 요청 손잡이가 없다. 행은 스크롤에 따라 생겼다 사라져 "다시
/// 만들어진 것"과 "새 커서"를 가릴 수 없지만, 칸이 든 가로 스크롤은 그 행과 함께 새로
/// 만들어져 늘 처음 자리에서 시작하므로 — 다시 드러내도 그 줄의 가로 위치만 제자리로
/// 돌아올 뿐, 사용자가 보던 세로 위치를 뺏지 않는다.
class RevealWhileFocused extends StatefulWidget {
  const RevealWhileFocused({
    super.key,
    required this.active,
    required this.child,
  });

  /// 커서가 이 칸에 있는지.
  final bool active;

  final Widget child;

  @override
  State<RevealWhileFocused> createState() => _RevealWhileFocusedState();
}

class _RevealWhileFocusedState extends State<RevealWhileFocused> {
  @override
  void initState() {
    super.initState();
    if (widget.active) _reveal();
  }

  @override
  void didUpdateWidget(RevealWhileFocused old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _reveal();
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) revealSelfInNearestViewport(context);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// [context]가 놓인 위젯을 **가장 가까운 뷰포트** 안으로 모자란 만큼만 민다. 레이아웃이
/// 끝난 뒤에 불러야 한다(위치를 재야 한다).
///
/// **가장 가까운 뷰포트 하나만** 민다(조상 전부가 아니라). 자세히 표는 칸이 세로 리스트뷰
/// 안, 그 리스트뷰가 다시 가로 스크롤 안에 있어 — `Scrollable.ensureVisible`은 가로까지
/// 함께 옮겨 버린다.
void revealSelfInNearestViewport(BuildContext context) {
  final render = context.findRenderObject();
  if (render is! RenderBox || !render.attached) return;
  final scrollable = Scrollable.maybeOf(context);
  final viewport = RenderAbstractViewport.maybeOf(render);
  if (scrollable == null || viewport == null) return;
  final pos = scrollable.position;
  final target = minimalRevealOffset(pos, viewport, render);
  if (target == null) return; // 이미 온전히 보인다.
  scrollToReveal(pos, target);
}

/// [row]가 온전히 보이도록 스크롤을 **모자란 만큼만** 옮길 목적지. 이미 보이면 null.
///
/// 렌더 객체의 실제 자리를 물어 [minimalRevealTarget]에 넘긴다 — 이미 만들어져 있는
/// 것만 쓸 수 있는 길이라, 아직 없는 행은 [CursorRevealMixin]이 셈으로 짚는다.
double? minimalRevealOffset(
  ScrollPosition pos,
  RenderAbstractViewport viewport,
  RenderObject row,
) => minimalRevealTarget(
  pos,
  viewport.getOffsetToReveal(row, 0).offset,
  viewport.getOffsetToReveal(row, 1).offset,
);

/// 행 앞머리를 뷰포트 앞머리에 맞추는 위치가 [leading], 행 끝을 뷰포트 끝에 맞추는
/// 위치가 [trailing]일 때, 그 행이 온전히 보이도록 **모자란 만큼만** 옮길 목적지.
/// 이미 보이면 null.
///
/// 지금 위치가 둘 사이에 있으면 그 행은 온전히 보인다. 벗어난 쪽 끝으로만 옮긴다.
///
/// **가운데로 맞추지 않는 것이 요점이다** — 커서 행을 늘 가운데 두면 방향키를 누를 때마다
/// 목록 전체가 한 칸씩 흐르고 커서는 화면 한가운데 붙박이가 되어, 커서가 움직이지 않는
/// 것처럼 보인다.
double? minimalRevealTarget(
  ScrollPosition pos,
  double leading,
  double trailing,
) {
  final at = pos.pixels;
  if (trailing > leading) {
    // 행이 뷰포트보다 크다(온전히 담을 수 없다). 이미 화면을 채우고 있으면 그대로 두고,
    // 아니면 앞머리부터 보인다.
    return (at >= leading && at <= trailing) ? null : leading;
  }
  if (at > leading) return leading; // 행이 위로 벗어났다.
  if (at < trailing) return trailing; // 행이 아래로 벗어났다.
  return null;
}

/// [target]으로 스크롤을 옮긴다(범위 안으로 가두고, 이미 제자리면 두고 본다).
void scrollToReveal(ScrollPosition pos, double target) {
  final clamped = target.clamp(pos.minScrollExtent, pos.maxScrollExtent);
  if ((clamped - pos.pixels).abs() < 1) return; // 이미 제자리
  // 데스크톱은 stateChangeDuration이 0이라 애니메이션 없이 곧바로 이동한다.
  if (stateChangeDuration == Duration.zero) {
    pos.jumpTo(clamped);
  } else {
    pos.animateTo(
      clamped,
      duration: stateChangeDuration,
      curve: Curves.easeInOut,
    );
  }
}

/// [index] 행이 차지하는 스크롤 구간. **목록이 재어 둔 행 길이를 앞에서부터 더해** 구한다
/// — 어림이 아니라 그 목록이 스스로 쓰는 값이라, 아직 화면에 만들어지지 않은 행도 정확히
/// 짚는다. 사이의 행을 짓지 않고 먼 자리로 건너뛸 수 있는 까닭이 이것이다.
///
/// [leadingPadding]은 목록 바깥 여백의 앞쪽 몫이다. 행들이 놓인 슬리버가 그만큼 밀려
/// 시작하므로 빼놓으면 구간이 통째로 어긋난다.
RowSpan? superListRowSpan(
  ListController list,
  int index,
  double leadingPadding,
) {
  if (!list.isAttached) return null;
  if (index < 0 || index >= list.numberOfItems) return null;
  var leading = leadingPadding;
  for (var i = 0; i < index; i++) {
    leading += list.extentForIndex(i).$1;
  }
  return (leading: leading, extent: list.extentForIndex(index).$1);
}

/// 줄 높이가 고른 격자에서 [row]번째 줄이 차지하는 스크롤 구간. 격자는 항목이 아니라
/// **줄**을 단위로 오르내리고, 줄 높이가 델리게이트에 못박혀 있어 셈이 곧 정확하다.
RowSpan gridRowSpan(
  int row,
  double rowExtent,
  double rowSpacing,
  double leadingPadding,
) => (
  leading: leadingPadding + row * (rowExtent + rowSpacing),
  extent: rowExtent,
);

/// 한 번의 드러내기에 쓸 수 있는 프레임 수. 어림이 매 프레임 나아지는 동안 같은 행을
/// 다시 겨누므로 프레임 수로 한도를 둔다.
const int _maxRevealFrames = 12;

/// 커서 행 드러내기를 뷰에 붙이는 손잡이. 커서를 옮긴 쪽이 [requestCursorReveal]을 부른다.
///
/// **부르는 쪽만 움직인다.** 행 위젯은 이 일에 손대지 않는다 — 가상화 목록의 행은 스크롤에
/// 따라 만들어졌다 버려지므로, 행이 스스로 드러내면 휠로 그 행이 다시 만들어질 때마다
/// 화면을 자기 쪽으로 끌어당겨 굴리던 스크롤이 튄다. 뷰가 [cursorRowSpan]으로 행의 자리를
/// 직접 짚으므로 행이 만들어져 있을 필요도 없다.
///
/// **되풀이가 남아 있는 까닭은 아직 재지 않은 행의 길이가 어림값이기 때문이다.** 목록은
/// 어림으로 행을 놓았다가 옮겨 가 실제로 재면 길이를 고치므로, 첫 겨냥이 빗나갈 수 있다.
/// 다만 되풀이는 **한쪽으로만 수렴한다**: 한 번 옮길 때마다 그 근처 행이 실제 값으로
/// 바뀌어 다음 겨냥이 더 정확해진다. 예전에 화면이 떨린 것은 목록 전체 길이의 평균으로
/// 겨누어 **어림이 두 자리를 왕복했기** 때문이고, 행마다 따로 재어 쌓는 지금 셈에는 그
/// 왕복이 없다.
mixin CursorRevealMixin<T extends StatefulWidget> on State<T> {
  /// 행들이 놓인 스크롤 컨트롤러.
  ScrollController get revealScrollController;

  /// 커서가 놓인 표시 행의 위치. 커서가 없거나 목록에 없으면 -1.
  int get cursorRowIndex;

  /// [index] 행이 차지하는 스크롤 구간. 아직 잴 수 없으면 null(그때는 두고 본다 —
  /// 커서를 옮긴 쪽이 다음 번에 다시 부른다).
  RowSpan? cursorRowSpan(int index);

  /// 커서에서 **한 화면** 떨어진 행(Page Up/Down이 갈 자리). 창 크기와 사이 행들의 실제
  /// 길이로 셈하므로 행 높이가 고르지 않아도 화면에 담기는 만큼 옮긴다. 아직 잴 수 없으면
  /// null(그때는 부르는 쪽이 아무 일도 하지 않는다).
  int? pageRowFrom(int index, int delta) {
    final controller = revealScrollController;
    if (!controller.hasClients) return null;
    final pos = controller.position;
    if (!pos.hasViewportDimension) return null;
    return pageRowCursor(
      index,
      delta,
      pos.viewportDimension,
      (i) => cursorRowSpan(i)?.extent,
    );
  }

  /// 커서 행을 화면에 드러낸다. **레이아웃이 끝나야 구간을 잴 수 있어** 프레임 끝으로
  /// 미룬다(커서를 옮긴 쪽은 대개 build 중이거나 키 입력을 받는 중이다).
  void requestCursorReveal() {
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _settleReveal(_maxRevealFrames),
    );
  }

  /// 온전히 보일 때까지 프레임마다 다시 겨눈다. 예산을 다 쓰면 그만둔다.
  ///
  /// **더 옮길 데가 없어 보이는 것으로는 멈추지 않는다** — 목록 끝에 붙어 있어도 다음
  /// 프레임에 행 길이가 실제 값으로 바뀌며 끝이 더 뒤로 물러날 수 있다. 그때 멈추면 커서
  /// 행을 한 발 앞에 두고 포기한다.
  void _settleReveal(int framesLeft) {
    if (!mounted || !revealCursorRow() || framesLeft <= 0) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _settleReveal(framesLeft - 1),
    );
  }

  /// 커서 행이 온전히 보이도록 모자란 만큼만 옮긴다. **아직 드러나지 않아 더 볼 일이
  /// 남았으면** true.
  ///
  /// 수렴하는 동안은 애니메이션 없이 곧바로 옮긴다 — 매 프레임 다시 겨누는데 애니메이션을
  /// 걸면 스스로와 다투어 기어간다.
  bool revealCursorRow() {
    final controller = revealScrollController;
    if (!controller.hasClients) return false;
    final pos = controller.position;
    if (!pos.hasPixels || !pos.hasContentDimensions) return false;
    final index = cursorRowIndex;
    if (index < 0) return false;
    final span = cursorRowSpan(index);
    if (span == null) return false;
    final target = minimalRevealTarget(
      pos,
      span.leading,
      span.leading + span.extent - pos.viewportDimension,
    );
    if (target == null) return false; // 이미 온전히 보인다.
    final clamped = target.clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if ((clamped - pos.pixels).abs() >= 1) pos.jumpTo(clamped);
    return true;
  }
}

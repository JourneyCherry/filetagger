import 'package:filetagger/presentation/common/focus_reveal.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter_test/flutter_test.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

/// 뷰포트 높이와 목록 크기. 기대 스크롤 위치를 손으로 셀 수 있게 고정한다.
const double _viewport = 300;
const int _rowCount = 200;

/// 목록 바깥 여백의 앞쪽 몫. **0이 아닌 것이 요점이다** — 구간 셈이 이것을 빼먹으면
/// 자리가 통째로 어긋나는데, 0이면 그 실수가 드러나지 않는다.
const double _padTop = 24;

/// 고른 목록의 행 높이.
const double _rowHeight = 40;

/// 들쭉날쭉한 목록의 행 높이(뒤쪽이 훨씬 깊다).
double _unevenHeight(int index) => index < _rowCount ~/ 2 ? _rowHeight : 120;

/// 고른 목록에서 [index] 행 앞머리의 스크롤 좌표(손으로 센 기대값).
double _leadingOf(int index) => _padTop + index * _rowHeight;

/// 커서 행을 밖에서 조종할 수 있는 목록.
///
/// **[uneven]이 거짓이면 행 높이가 고르고, 어림값도 그 높이로 맞춰 준다** — 그러면 아직
/// 만들어지지 않은 행의 자리까지 손으로 셀 수 있어 드러내기 셈 자체를 겨눌 수 있다.
/// 참이면 높이가 들쭉날쭉한데 어림값은 목록 전체에 하나뿐이라(패키지는 어림 콜백을
/// 항목마다 부르지 않는다) **어림이 크게 빗나간 상태**가 된다 — 그래도 드러내는지를 본다.
class _Rows extends StatefulWidget {
  const _Rows({
    required this.controller,
    required this.listController,
    this.uneven = false,
    this.built,
  });

  final ScrollController controller;
  final ListController listController;
  final bool uneven;

  /// 만들어진 행 번호를 담는다(사이 행을 짓지 않는지 보려면 이것을 본다).
  final Set<int>? built;

  @override
  State<_Rows> createState() => _RowsState();
}

class _RowsState extends State<_Rows> with CursorRevealMixin<_Rows> {
  int _cursor = 0;

  @override
  ScrollController get revealScrollController => widget.controller;

  @override
  int get cursorRowIndex => _cursor;

  @override
  RowSpan? cursorRowSpan(int index) =>
      superListRowSpan(widget.listController, index, _padTop);

  void moveCursor(int index) {
    setState(() => _cursor = index);
    requestCursorReveal();
  }

  /// 커서를 그대로 둔 채 다시 그린다(드러내기를 부르지 않는다).
  void rebuild() => setState(() {});

  double _heightOf(int index) =>
      widget.uneven ? _unevenHeight(index) : _rowHeight;

  @override
  Widget build(BuildContext context) => SuperListView.builder(
    controller: widget.controller,
    listController: widget.listController,
    padding: const EdgeInsets.only(top: _padTop),
    itemCount: _rowCount,
    extentEstimation: widget.uneven ? null : (_, _) => _rowHeight,
    itemBuilder: (context, index) {
      widget.built?.add(index);
      return SizedBox(height: _heightOf(index), child: Text('행 $index'));
    },
  );
}

/// [_Rows]를 뷰포트에 띄우고 그 상태를 낸다.
Future<_RowsState> _pump(
  WidgetTester tester, {
  required ScrollController controller,
  required ListController listController,
  bool uneven = false,
  Set<int>? built,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          height: _viewport,
          child: _Rows(
            controller: controller,
            listController: listController,
            uneven: uneven,
            built: built,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.state<_RowsState>(find.byType(_Rows));
}

/// 그 행이 창 안에 온전히 보이는지.
bool _visible(WidgetTester tester, int index) {
  final finder = find.text('행 $index');
  if (finder.evaluate().isEmpty) return false;
  final box = tester.renderObject<RenderBox>(finder);
  final top = box.localToGlobal(Offset.zero).dy;
  return top >= 0 && top + box.size.height <= _viewport;
}

void main() {
  late ScrollController controller;
  late ListController listController;

  setUp(() {
    controller = ScrollController();
    listController = ListController();
  });
  tearDown(() {
    controller.dispose();
    listController.dispose();
  });

  Future<_RowsState> pumpEven(WidgetTester tester) =>
      _pump(tester, controller: controller, listController: listController);

  group('minimalRevealTarget', () {
    testWidgets('벗어난 쪽 끝으로만 옮기고, 이미 보이면 두고 본다', (tester) async {
      await pumpEven(tester);
      final pos = controller.position;
      expect(pos.pixels, 0);
      // 아래로 벗어난 행(앞머리 1000, 길이 40) → 끝을 뷰포트 끝에 맞춘다.
      expect(
        minimalRevealTarget(pos, 1000, 1040 - _viewport),
        1040 - _viewport,
      );
      // 지금 위치를 구간 사이에 두는 행 → 이미 온전히 보인다.
      expect(minimalRevealTarget(pos, 0, 40 - _viewport), isNull);
      // 위로 벗어난 행: 지금 위치가 그 앞머리보다 뒤에 있다.
      pos.jumpTo(500);
      await tester.pumpAndSettle();
      expect(minimalRevealTarget(pos, 200, 240 - _viewport), 200);
    });

    testWidgets('뷰포트보다 큰 행은 화면을 채우고 있으면 두고, 아니면 앞머리부터 보인다', (tester) async {
      await pumpEven(tester);
      final pos = controller.position;
      // 앞머리 100에 길이 500이라 끝맞춤 자리(300)가 앞맞춤 자리보다 뒤에 온다.
      expect(minimalRevealTarget(pos, 100, 300), 100); // 지금(0)은 구간 밖
      pos.jumpTo(200);
      await tester.pumpAndSettle();
      expect(minimalRevealTarget(pos, 100, 300), isNull); // 이미 화면을 채운다
    });
  });

  group('superListRowSpan', () {
    testWidgets('목록 여백까지 셈에 넣어 실제 자리와 맞는다', (tester) async {
      await pumpEven(tester);
      // 깔려 있는 행의 실제 자리를 렌더 트리에서 물어 견준다.
      final box = tester.renderObject<RenderBox>(find.text('행 2'));
      final actual = RenderAbstractViewport.of(
        box,
      ).getOffsetToReveal(box, 0).offset;
      final span = superListRowSpan(listController, 2, _padTop);
      expect(span?.leading, actual);
      expect(span?.leading, _leadingOf(2));
      expect(span?.extent, _rowHeight);
    });

    testWidgets('아직 만들어지지 않은 행도 목록이 쓰는 값으로 짚는다', (tester) async {
      await pumpEven(tester);
      final span = superListRowSpan(listController, 150, _padTop);
      expect(span?.leading, _leadingOf(150));
      expect(span?.extent, _rowHeight);
    });

    testWidgets('행 범위 밖이거나 붙은 목록이 없으면 잴 것이 없다', (tester) async {
      final loose = ListController();
      addTearDown(loose.dispose);
      expect(superListRowSpan(loose, 0, 0), isNull); // 아직 목록에 붙지 않았다
      await pumpEven(tester);
      expect(superListRowSpan(listController, -1, _padTop), isNull);
      expect(superListRowSpan(listController, _rowCount, _padTop), isNull);
    });
  });

  group('gridRowSpan', () {
    test('줄 높이와 줄 간격, 목록 여백을 쌓아 그 줄의 구간을 낸다', () {
      expect(gridRowSpan(0, 80, 8, 24), (leading: 24.0, extent: 80.0));
      expect(gridRowSpan(3, 80, 8, 24), (leading: 24 + 3 * 88.0, extent: 80.0));
    });

    testWidgets('실제 격자가 줄을 놓는 자리와 맞는다', (tester) async {
      // 셈이 맞는지는 손으로 검산해도 알 수 없다 — 격자 델리게이트가 줄 간격을 줄
      // **사이**에만 두는지 끝에도 두는지 같은 것이 여기서 갈린다. 그래서 진짜 격자에
      // 물어 견준다.
      const rowExtent = 80.0;
      const spacing = 8.0;
      const columns = 3;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: columns * (rowExtent + spacing),
              height: _viewport,
              child: GridView.builder(
                controller: controller,
                padding: const EdgeInsets.only(top: _padTop),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: rowExtent + spacing,
                  mainAxisExtent: rowExtent,
                  crossAxisSpacing: spacing,
                  mainAxisSpacing: spacing,
                ),
                itemCount: 60,
                itemBuilder: (context, index) => Text('칸 $index'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 둘째 줄의 첫 칸으로 그 줄의 실제 자리를 읽는다.
      final box = tester.renderObject<RenderBox>(find.text('칸 $columns'));
      final actual = RenderAbstractViewport.of(
        box,
      ).getOffsetToReveal(box, 0).offset;
      expect(gridRowSpan(1, rowExtent, spacing, _padTop).leading, actual);
    });
  });

  group('pageRowFrom', () {
    test('창에 담기는 행 수를 셈한다', () {
      // harness의 창과 행 높이로 손으로 센 값(일곱 줄이 들어가고 여덟 줄이면 넘친다).
      expect((_viewport / _rowHeight).floor(), 7);
    });

    testWidgets('한 화면에 담기는 행 수만큼 옮긴다', (tester) async {
      final state = await pumpEven(tester);
      expect(state.pageRowFrom(0, 1), 7);
      expect(state.pageRowFrom(10, -1), 3);
    });

    testWidgets('목록 끝에서 멈춘다', (tester) async {
      final state = await pumpEven(tester);
      expect(state.pageRowFrom(_rowCount - 1, 1), _rowCount - 1);
      expect(state.pageRowFrom(0, -1), 0);
      expect(state.pageRowFrom(_rowCount - 3, 1), _rowCount - 1);
    });

    testWidgets('옮긴 자리를 드러내면 그 행이 온전히 보인다', (tester) async {
      // Page 키가 부르는 길과 같은 순서: 셈 → 커서 → 드러내기.
      final state = await pumpEven(tester);
      final target = state.pageRowFrom(0, 1)!;
      state.moveCursor(target);
      await tester.pumpAndSettle();
      expect(_visible(tester, target), isTrue);
    });
  });

  group('CursorRevealMixin', () {
    testWidgets('아래로 벗어난 커서 행은 끝만 걸치게 끌어온다', (tester) async {
      final state = await pumpEven(tester);
      state.moveCursor(20);
      await tester.pumpAndSettle();
      // 끝을 뷰포트 끝에 맞춘 자리 — 가운데가 아니다.
      expect(controller.offset, _leadingOf(20) + _rowHeight - _viewport);
      expect(_visible(tester, 20), isTrue);
    });

    testWidgets('위로 벗어난 커서 행은 앞머리를 뷰포트 앞머리에 맞춘다', (tester) async {
      final state = await pumpEven(tester);
      state.moveCursor(60);
      await tester.pumpAndSettle();
      state.moveCursor(10);
      await tester.pumpAndSettle();
      expect(controller.offset, _leadingOf(10));
      expect(_visible(tester, 10), isTrue);
    });

    testWidgets('이미 온전히 보이는 행이면 움직이지 않는다', (tester) async {
      final state = await pumpEven(tester);
      state.moveCursor(1); // 맨 앞에서 이미 보인다
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
    });

    testWidgets('부르지 않으면 다시 그려도 스크롤을 뺏지 않는다', (tester) async {
      // 예전에는 행 위젯이 요청을 받아 스스로 움직여, "다시 만들어진 것"과 "새 커서"를
      // 가리는 손잡이가 따로 필요했다. 지금은 부르는 쪽만 움직인다.
      final state = await pumpEven(tester);
      state.moveCursor(60);
      await tester.pumpAndSettle();
      expect(controller.offset, isNot(0));

      controller.jumpTo(0); // 휠로 굴려 커서 행을 화면 밖에 둔다
      await tester.pumpAndSettle();
      state.rebuild(); // 커서는 그대로인 채 다시 그린다
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
    });

    testWidgets('어림이 크게 빗나간 목록에서도 먼 행을 드러낸다', (tester) async {
      // **되풀이가 왜 남아 있는지를 보여 주는 자리다.** 목록은 아직 재지 않은 행을 하나의
      // 어림값으로 놓는데, 여기서는 뒤쪽 행이 그 값의 몇 배라 첫 겨냥이 크게 빗나간다.
      // 한 번 옮기면 그 구간이 실제 값으로 바뀌어 다음 겨냥이 정확해진다.
      final built = <int>{};
      final state = await _pump(
        tester,
        controller: controller,
        listController: listController,
        uneven: true,
        built: built,
      );
      built.clear();

      state.moveCursor(_rowCount - 1);
      await tester.pumpAndSettle();

      expect(_visible(tester, _rowCount - 1), isTrue);
      // 사이의 행을 짓지 않고 건너뛴다(먼 탐색을 빠르게 만든 바로 그 성질이다).
      expect(built, isNot(contains(_rowCount ~/ 4)));
    });

    testWidgets('들쭉날쭉한 목록에서 깊은 쪽에서 얕은 쪽으로 되돌아와도 드러낸다', (tester) async {
      final state = await _pump(
        tester,
        controller: controller,
        listController: listController,
        uneven: true,
      );
      state.moveCursor(_rowCount - 1);
      await tester.pumpAndSettle();
      state.moveCursor(5);
      await tester.pumpAndSettle();
      expect(_visible(tester, 5), isTrue);
    });
  });
}

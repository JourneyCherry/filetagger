import 'package:filetagger/presentation/common/type_ahead.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('findTypeAheadMatch', () {
    const names = ['apple', 'Banana', 'avocado', 'cherry'];

    test('시작 위치부터 훑어 첫 매치를 낸다', () {
      expect(findTypeAheadMatch(names, 'a', 0), 0);
      expect(findTypeAheadMatch(names, 'a', 1), 2);
    });

    test('끝에 닿으면 처음으로 돌아 한 바퀴를 다 돈다', () {
      expect(findTypeAheadMatch(names, 'a', 3), 0);
    });

    test('대소문자를 가리지 않는다', () {
      expect(findTypeAheadMatch(names, 'b', 0), 1);
      expect(findTypeAheadMatch(names, 'BAN', 0), 1);
    });

    test('시작이 아니라 가운데에 있는 글자는 맞지 않는다', () {
      expect(findTypeAheadMatch(names, 'nana', 0), isNull);
    });

    test('빈 이름은 결코 맞지 않는다(검색 대상이 아닌 자리)', () {
      expect(findTypeAheadMatch(const ['', 'a', ''], 'a', 0), 1);
      expect(findTypeAheadMatch(const ['', ''], 'a', 0), isNull);
    });

    test('빈 목록·빈 검색어·없는 이름은 null', () {
      expect(findTypeAheadMatch(const [], 'a', 0), isNull);
      expect(findTypeAheadMatch(names, '', 0), isNull);
      expect(findTypeAheadMatch(names, 'z', 0), isNull);
    });

    test('시작 위치가 음수거나 목록을 넘어도 셈이 무너지지 않는다', () {
      expect(findTypeAheadMatch(names, 'a', -1), 0);
      expect(findTypeAheadMatch(names, 'a', names.length), 0);
    });
  });

  group('TypeAheadController', () {
    ({ProviderContainer container, TypeAheadController controller}) open() {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      return (
        container: container,
        controller: container.read(typeAheadProvider.notifier),
      );
    }

    /// 글자를 차례로 쳐 가며 커서를 따라간다(커서 없는 상태에서 시작). 이어 치기 규칙을
    /// 컨트롤러가 통째로 쥐고 있으므로 검사도 이 길로 한다.
    List<int?> typeAll(
      TypeAheadController controller,
      List<String> names,
      String characters,
    ) {
      final targets = <int?>[];
      var current = -1;
      for (final ch in characters.split('')) {
        final target = controller.type(ch, names: names, current: current);
        targets.add(target);
        if (target != null) current = target;
      }
      return targets;
    }

    test('친 글자가 검색어로 남고 대상 인덱스를 낸다', () {
      const names = ['apple', 'banana', 'cherry'];
      final (:container, :controller) = open();
      expect(controller.type('b', names: names, current: -1), 1);
      expect(container.read(typeAheadProvider), 'b');
      controller.clear();
      expect(container.read(typeAheadProvider), '');
    });

    test('첫 글자로 친 공백은 받지 않는다(검색이 시작되지 않는다)', () {
      const names = ['apple', 'banana', 'cherry'];
      final (:container, :controller) = open();
      expect(controller.type(' ', names: names, current: -1), isNull);
      expect(container.read(typeAheadProvider), '');
    });

    test('이어 친 글자는 검색어를 좁힌다', () {
      const names = ['apple', 'banana', 'cherry'];
      final (:container, :controller) = open();
      expect(typeAll(controller, names, 'ch'), [2, 2]);
      expect(container.read(typeAheadProvider), 'ch');
    });

    test('같은 글자를 거듭 쳐도 검색어를 늘린다', () {
      // **차례로 돌지 않는다.** 0으로 채운 번호 이름에서 `007`을 치려면 둘째 `0`이 검색어를
      // 늘려야 한다 — 늘리지 않고 다음 `0…`으로 돌면 이어 친 `7`이 `07`이 되어 `070`에
      // 닿고, 원하는 것을 칠 방법이 아예 없어진다.
      const names = ['001', '002', '007', '070', '100'];
      final (:container, :controller) = open();
      expect(typeAll(controller, names, '007'), [0, 0, 2]);
      expect(container.read(typeAheadProvider), '007');
    });

    test('맞는 동안은 제자리에 머문다', () {
      // 첫 글자에서 **다음** 항목부터 훑으면 커서가 엉뚱한 데로 튀었다 글자를 더 쳐야
      // 돌아온다. 지금 자리부터 훑으므로 apple에 있는 채로 a를 쳐도 움직이지 않는다.
      const names = ['apple', 'avocado', 'banana'];
      final controller = open().controller;
      expect(controller.type('a', names: names, current: 0), 0);
      expect(controller.type('p', names: names, current: 0), 0);
    });

    test('지금 자리에 맞는 것이 없으면 뒤로 훑고 끝에서 처음으로 돌아온다', () {
      const names = ['apple', 'avocado', 'banana'];
      final controller = open().controller;
      expect(controller.type('b', names: names, current: 0), 2);
      controller.clear();
      expect(controller.type('a', names: names, current: 2), 0);
    });

    test('맞는 것이 없으면 null이지만 검색어는 남는다(친 것이 보여야 한다)', () {
      const names = ['apple', 'banana', 'cherry'];
      final (:container, :controller) = open();
      expect(typeAll(controller, names, 'az'), [0, null]);
      expect(container.read(typeAheadProvider), 'az');
    });
  });
}

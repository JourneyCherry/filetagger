import 'package:args/args.dart';
import 'package:filetagger/cli/query_options.dart';
import 'package:filetagger/domain/entities/file_filter.dart';
import 'package:filetagger/domain/entities/file_grouping.dart';
import 'package:filetagger/domain/entities/file_sort.dart';
import 'package:filetagger/domain/entities/system_tag.dart';
import 'package:filetagger/domain/entities/tag_definition.dart';
import 'package:filetagger/domain/entities/tag_value_type.dart';
import 'package:filetagger/domain/usecases/filter_query_text.dart';
import 'package:filetagger/domain/usecases/query_text_syntax.dart';
import 'package:filetagger/domain/usecases/sort_query_text.dart';
import 'package:filetagger/l10n/console_strings.dart';
import 'package:filetagger/l10n/system_tag_names.dart';
import 'package:flutter_test/flutter_test.dart';

const String _locale = 'ko';

final List<TagDefinition> _definitions = [
  const TagDefinition(id: 1, name: '작가', valueType: TagValueType.text),
  const TagDefinition(id: 2, name: '별점', valueType: TagValueType.number),
  ...systemTagLookupDefinitions(_locale),
];

QuerySpec _resolve(List<String> args) {
  final parser = ArgParser();
  addFilterOption(parser, consoleStringsFor(_locale));
  addSortGroupOptions(parser, consoleStringsFor(_locale));
  return resolveQuery(parser.parse(args), definitions: _definitions);
}

/// 시스템 태그 하나를 조건 문법으로 적은 것(음수라 탈출이 붙는다).
String _system(SystemTag tag) => idToken(tag.id);

void main() {
  group('읽지 못한 조각', () {
    test('조건에 오타가 있으면 통째로 거부한다', () {
      final spec = _resolve(['--filter', '99==1']);

      // 조용히 버리면 고르는 집합이 뒤집힌 채 명령이 돈다.
      expect(spec, isA<QueryUnreadable>());
      expect((spec as QueryUnreadable).problems.single, contains('99'));
    });

    test('어긋난 조각이 어느 옵션의 것인지 말한다', () {
      final spec = _resolve(['--sort', '99']);

      expect((spec as QueryUnreadable).problems.single, contains('--sort'));
    });

    test('성한 조각이 섞여 있어도 거부한다', () {
      final spec = _resolve(['--filter', '1==김 99']);

      expect(spec, isA<QueryUnreadable>());
    });
  });

  group('선 조건', () {
    test('주지 않은 조건은 비어 있다', () {
      final spec = _resolve([]) as QueryResolved;

      expect(spec.filter.isEmpty, isTrue);
      expect(spec.sort.isEmpty, isTrue);
      expect(spec.grouping.isEmpty, isTrue);
      // 조건이 빈 것과 아예 주지 않은 것은 다르다 — 앞은 "전부", 뒤는 "다른 방법으로
      // 지목한다"는 뜻이다.
      expect(spec.hasFilter, isFalse);
    });

    test('빈 조건을 주면 전부를 뜻한다', () {
      final spec = _resolve(['--filter', '']) as QueryResolved;

      expect(spec.filter.isEmpty, isTrue);
      expect(spec.hasFilter, isTrue);
    });

    test('정렬은 적은 차례를 지킨다', () {
      final spec = _resolve(['--sort', '2 1']) as QueryResolved;

      expect([for (final k in spec.sort.keys) k.tagDefinitionId], [2, 1]);
    });
  });

  group('id로 적는다', () {
    test('태그를 id로 짚는다', () {
      final spec = _resolve(['--filter', '1==김']) as QueryResolved;

      expect(spec.filter.conditions.single.tagDefinitionId, 1);
    });

    test('이름은 받지 않는다', () {
      // 콘솔은 노드·태그를 id로 지목한다 — 조건만 이름을 받으면 규칙이 둘로 갈린다.
      expect(_resolve(['--filter', '작가==김']), isA<QueryUnreadable>());
      final name = systemTagNamesFor(_locale)[SystemTag.extension]!;
      expect(_resolve(['--filter', '$name==jpg']), isA<QueryUnreadable>());
    });

    test('시스템 태그의 음수 id는 탈출하거나 인용해 적는다', () {
      final escaped =
          _resolve(['--filter', '${_system(SystemTag.extension)}==jpg'])
              as QueryResolved;
      final quoted =
          _resolve([
                '--filter',
                '$kQueryQuote${SystemTag.extension.id}$kQueryQuote==jpg',
              ])
              as QueryResolved;

      expect(
        escaped.filter.conditions.single.tagDefinitionId,
        SystemTag.extension.id,
      );
      expect(
        quoted.filter.conditions.single.tagDefinitionId,
        SystemTag.extension.id,
      );
    });

    test('맨 앞의 접두사는 여전히 제외·내림차순이다', () {
      // 탈출하지 않은 음수 id는 "그 양수 id를 제외"로 읽힌다 — 이것이 탈출이 필요한 이유다.
      final filter =
          _resolve([
                '--filter',
                '$kFilterExcludePrefix${_system(SystemTag.keyword)}',
              ])
              as QueryResolved;
      final sort =
          _resolve([
                '--sort',
                '$kSortDescendingPrefix${_system(SystemTag.fileSize)}',
              ])
              as QueryResolved;

      final condition = filter.filter.conditions.single;
      expect(condition.tagDefinitionId, SystemTag.keyword.id);
      expect(condition.exclude, isTrue);
      expect(sort.sort.keys.single.tagDefinitionId, SystemTag.fileSize.id);
      expect(sort.sort.keys.single.direction, SortDirection.descending);
    });
  });

  group('폴더 계층', () {
    String token() => idToken(kFolderHierarchyGroupId);

    test('그룹에서는 폴더 계층 키가 id로 선다', () {
      final spec = _resolve(['--group', token()]) as QueryResolved;

      expect(spec.grouping.hasFolderHierarchy, isTrue);
      expect(spec.grouping.keys.single, isA<FolderHierarchyGroupKey>());
    });

    test('필터에서는 폴더 계층이 태그로 풀리지 않는다', () {
      final spec = _resolve(['--filter', token()]);

      // 풀리면 있지도 않은 태그를 가리키는 조건이 조용히 선다.
      expect(spec, isA<QueryUnreadable>());
    });
  });

  group('문법 안내', () {
    final help = filterHelpText(consoleStringsFor(_locale));

    test('연산자 토큰을 하나도 빠뜨리지 않는다', () {
      // 안내가 토큰 표에서 뽑아 쓰는지를 지킨다 — 손으로 적기 시작하면 문법을
      // 고쳤을 때 안내만 옛것으로 남는다.
      for (final op in FilterOperator.values) {
        final token = filterOperatorToken(op);
        if (token == null) continue;
        expect(help, contains(token));
      }
    });

    test('제외·정렬 방향·별칭도 코드가 쥔 기호 그대로 낸다', () {
      expect(help, contains(kFilterExcludePrefix));
      expect(help, contains(kSortDescendingPrefix));
      expect(help, contains(kSortRandomPrefix));
      for (final alias in filterOperatorAliases.keys) {
        expect(help, contains(alias));
      }
    });

    test('폴더 계층 키와 음수 id 표기를 코드가 쥔 값으로 낸다', () {
      expect(help, contains(idToken(kFolderHierarchyGroupId)));
      expect(help, contains(kQueryEscape));
    });
  });
}

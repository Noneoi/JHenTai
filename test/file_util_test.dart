import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/utils/file_util.dart';

void main() {
  test('cached natural ordering agrees with the original comparator', () {
    const titles = [
      '',
      'Volume 0',
      'Volume 2',
      'Volume 02',
      'volume 2',
      'Volume 10',
      'Volume 2:😀3',
      'Volume 2/😀12',
      'Volume 9223372036854775807',
      'Volume 9223372036854775808',
      'Volume 0018446744073709551616',
      'Volume ٢',
      'Volume ２',
      'Édition 12',
      'e\u0301dition 12',
      '画集 𝟠-05',
      '画集 𝟠-5',
    ];
    final compare = FileUtil.cachedNaturalComparator();
    final compareTitles = FileUtil.cachedNaturalComparator((title) => title.toLowerCase());
    for (final a in titles) {
      for (final b in titles) {
        expect(compare(a, b), FileUtil.naturalCompare(a, b), reason: '$a and $b');
        expect(compareTitles(a, b), FileUtil.naturalCompare(a.toLowerCase(), b.toLowerCase()), reason: '$a and $b after lowercasing');
      }
    }
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:pictoiq_mobile/shared/share_order.dart';

void main() {
  test('items follow the order they are shown on screen', () {
    final shown = {'c': 0, 'a': 1, 'b': 2};
    expect(inShownOrder(['a', 'b', 'c'], (id) => id, shown), ['c', 'a', 'b']);
  });

  test('items not on screen come last and keep their own order', () {
    final shown = {'b': 0};
    expect(
      inShownOrder(['x', 'a', 'b', 'y'], (id) => id, shown),
      ['b', 'x', 'a', 'y'],
    );
  });

  test('a single-photo group stays where it is shown, not after the others', () {
    // Two-photo groups g1 and g3 with a single photo g2 between them.
    final shown = {'g1': 0, 'g2': 1, 'g3': 2};
    expect(
      inShownOrder(['g3', 'g1', 'g2'], (id) => id, shown),
      ['g1', 'g2', 'g3'],
    );
  });
}

/// Puts [items] in the order they are shown on screen.
///
/// [shownIndex] maps an item's id to its position on the results screen.
/// Items that are not on screen keep their relative order after the shown
/// ones. The sort is stable, so equal positions keep their input order.
List<T> inShownOrder<T>(
  Iterable<T> items,
  String Function(T item) idOf,
  Map<String, int> shownIndex,
) {
  const notShown = 1 << 30;
  final indexed = [
    for (final (position, item) in items.indexed) (position, item),
  ];
  indexed.sort((a, b) {
    final byShown = (shownIndex[idOf(a.$2)] ?? notShown).compareTo(
      shownIndex[idOf(b.$2)] ?? notShown,
    );
    return byShown != 0 ? byShown : a.$1.compareTo(b.$1);
  });
  return [for (final entry in indexed) entry.$2];
}

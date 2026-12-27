enum DetailAction { read, download, favorite, rating, archive, hh, similar, torrent }

class DetailActionSettings {
  const DetailActionSettings.defaults()
      : order = DetailAction.values,
        hidden = const {};

  DetailActionSettings(Iterable<DetailAction> order, Iterable<DetailAction> hidden)
      : order = List.unmodifiable({...order, ...DetailAction.values}),
        hidden = Set.unmodifiable(hidden);

  final List<DetailAction> order;
  final Set<DetailAction> hidden;

  factory DetailActionSettings.fromConfig(Object? value) {
    if (value is! Map) {
      return const DetailActionSettings.defaults();
    }
    final names = DetailAction.values.asNameMap();
    Iterable<DetailAction> actions(Object? list) => list is List ? list.map((name) => names[name]).nonNulls : const [];
    return DetailActionSettings(actions(value['order']), actions(value['hidden']));
  }

  Map<String, Object> toConfig() => {
        'order': [for (final action in order) action.name],
        'hidden': [for (final action in hidden) action.name],
      };
}

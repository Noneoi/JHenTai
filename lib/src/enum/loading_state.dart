/// Tag translation and search ordering persist these values by index.
enum LoadingState {
  /// No load is pending.
  idle,
  loading,
  error,

  /// The first page was empty.
  noData,

  /// All available pages have been loaded.
  noMore,
  success,
}

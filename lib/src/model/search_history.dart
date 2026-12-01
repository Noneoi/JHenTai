class SearchHistory {
  final String rawKeyword;
  final String? translatedKeyword;

  const SearchHistory({
    required this.rawKeyword,
    this.translatedKeyword,
  });
}

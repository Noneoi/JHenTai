enum RanklistType {
  allTime(11),
  year(12),
  month(13),
  day(15);

  const RanklistType(this.siteParameter);

  final int siteParameter;
}

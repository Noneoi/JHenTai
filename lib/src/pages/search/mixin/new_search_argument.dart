import '../../../model/search_config.dart';
import '../../../model/search_resume_position.dart';
import '../../../setting/preference_setting.dart';

class NewSearchArgument {
  final String? keyword;
  final SearchBehaviour? keywordSearchBehaviour;

  final SearchConfig? rewriteSearchConfig;
  final SearchResumeSite? searchSite;
  final SearchResumePosition? resumePosition;
  final int? resumeSiteRevision;

  const NewSearchArgument({
    this.keyword,
    this.keywordSearchBehaviour,
    this.rewriteSearchConfig,
    this.searchSite,
    this.resumePosition,
    this.resumeSiteRevision,
  }) : assert((keyword != null && keywordSearchBehaviour != null) || rewriteSearchConfig != null || resumePosition != null);
}

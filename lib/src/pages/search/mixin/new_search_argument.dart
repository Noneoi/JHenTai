import '../../../model/search_config.dart';
import '../../../model/search_resume_position.dart';
import '../../../setting/preference_setting.dart';

class NewSearchArgument {
  final String? keyword;
  final SearchBehaviour? keywordSearchBehaviour;

  final SearchConfig? rewriteSearchConfig;
  final SearchResumePosition? resumePosition;

  const NewSearchArgument({
    this.keyword,
    this.keywordSearchBehaviour,
    this.rewriteSearchConfig,
    this.resumePosition,
  }) : assert((keyword != null && keywordSearchBehaviour != null) || rewriteSearchConfig != null || resumePosition != null);
}

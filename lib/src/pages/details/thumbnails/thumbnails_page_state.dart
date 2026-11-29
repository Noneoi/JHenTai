import '../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../model/thumbnail_group.dart';
import '../../../widget/loading_state_indicator.dart';

class ThumbnailsPageState with Scroll2TopStateMixin {
  int initialPageIndex;
  int pageCount;
  final List<ThumbnailGroup> groups = [];
  final Set<int> _loadedIndices = {};
  LoadingState previousState = LoadingState.idle;
  LoadingState nextState = LoadingState.idle;

  ThumbnailsPageState(this.initialPageIndex, this.pageCount);

  bool get hasPrevious => groups.isNotEmpty && groups.first.index > 0 && previousState != LoadingState.noMore;
  int get nextIndex => groups.isEmpty ? initialPageIndex : groups.last.index + 1;

  void replaceWindow(int index) {
    initialPageIndex = index;
    groups.clear();
    _loadedIndices.clear();
    previousState = LoadingState.idle;
    nextState = LoadingState.idle;
  }

  void insertGroup(ThumbnailGroup group, {required bool previous}) {
    final images = group.images.where((entry) => _loadedIndices.add(entry.imageIndex)).toList();
    final visibleGroup = images.length == group.images.length ? group : ThumbnailGroup(group.index, images, range: group.range);
    if (previous) {
      groups.insert(0, visibleGroup);
    } else {
      groups.add(visibleGroup);
    }
  }
}

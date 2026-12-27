import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:get/get_state_manager/src/simple/get_state.dart';
import 'package:jhentai/src/widget/fade_slide_widget.dart';

import 'multi_select_download_page_logic_mixin.dart';
import 'multi_select_download_page_state_mixin.dart';

mixin MultiSelectDownloadPageMixin on StatelessWidget {
  MultiSelectDownloadPageLogicMixin get multiSelectDownloadPageLogic;

  MultiSelectDownloadPageStateMixin get multiSelectDownloadPageState;

  Widget buildBottomAppBar() {
    return GetBuilder<MultiSelectDownloadPageLogicMixin>(
      id: multiSelectDownloadPageLogic.bottomAppbarId,
      init: multiSelectDownloadPageLogic,
      global: false,
      builder: (_) => FadeSlideWidget(
        show: multiSelectDownloadPageState.inMultiSelectMode,
        axis: Axis.vertical,
        child: LayoutBuilder(builder: _buildActions),
      ),
    );
  }

  Widget _buildActions(BuildContext context, BoxConstraints constraints) {
    final actions = buildBottomAppBarButtons();
    final close = IconButton(icon: const Icon(Icons.close), onPressed: multiSelectDownloadPageLogic.exitSelectMode);
    final available = constraints.maxWidth - MediaQuery.paddingOf(context).horizontal;
    final count = actions.length + 1;
    if (available >= count * kMinInteractiveDimension + 32) {
      return BottomAppBar(child: Row(children: [...actions, const Spacer(), close]));
    }

    // Balance the rows without shrinking the touch targets or hiding actions.
    final capacity = (available / kMinInteractiveDimension).floor().clamp(1, count);
    final rows = (count / capacity).ceil();
    final groups = [...actions, close].slices((count / rows).ceil());
    return BottomAppBar(
      height: rows * kMinInteractiveDimension + 16,
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        children: [
          for (final buttons in groups) Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: buttons),
        ],
      ),
    );
  }

  List<Widget> buildBottomAppBarButtons();
}

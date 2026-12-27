import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/download/mixin/basic/multi_select/multi_select_download_page_mixin.dart';

import '../../../../mixin/scroll_to_top_logic_mixin.dart';
import '../../../../mixin/scroll_to_top_page_mixin.dart';
import '../../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../../routes/routes.dart';
import '../../../../utils/route_util.dart';
import '../../download_base_page.dart';
import '../basic/multi_select/multi_select_download_page_logic_mixin.dart';
import '../basic/multi_select/multi_select_download_page_state_mixin.dart';
import 'archive_download_page_logic_mixin.dart';
import 'archive_download_page_state_mixin.dart';

mixin ArchiveDownloadPageMixin on StatelessWidget implements Scroll2TopPageMixin, MultiSelectDownloadPageMixin {
  ArchiveDownloadPageLogicMixin get archiveDownloadPageLogic;

  ArchiveDownloadPageStateMixin get archiveDownloadPageState;

  @override
  Scroll2TopLogicMixin get scroll2TopLogic => archiveDownloadPageLogic;

  @override
  Scroll2TopStateMixin get scroll2TopState => archiveDownloadPageState;

  @override
  MultiSelectDownloadPageLogicMixin get multiSelectDownloadPageLogic => archiveDownloadPageLogic;

  @override
  MultiSelectDownloadPageStateMixin get multiSelectDownloadPageState => archiveDownloadPageState;

  Widget buildArchiveMenu(BuildContext context, DownloadPageBodyType target, {bool Function()? canSelect}) {
    final logic = archiveDownloadPageLogic;
    final toList = target == DownloadPageBodyType.list;

    PopupMenuItem<VoidCallback> item(IconData icon, String label, VoidCallback action) {
      return PopupMenuItem(
        value: action,
        child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(icon), const SizedBox(width: 12), Text(label.tr)]),
      );
    }

    return PopupMenuButton<VoidCallback>(
      itemBuilder: (_) => [
        item(toList ? Icons.view_list : Icons.grid_view, toList ? 'switch2ListMode' : 'switch2GridMode', () {
          DownloadPageBodyTypeChangeNotification(bodyType: target).dispatch(context);
        }),
        item(Icons.done_all, 'multiSelect', () {
          if (canSelect?.call() ?? true) {
            logic.enterSelectMode();
          }
        }),
        item(Icons.play_arrow, 'resumeAllTasks', logic.handleResumeAllTasks),
        item(Icons.pause, 'pauseAllTasks', logic.handlePauseAllTasks),
        item(Icons.search, 'search', () => toRoute(Routes.downloadSearch)),
      ],
      onSelected: (action) => action(),
    );
  }

  @override
  List<Widget> buildBottomAppBarButtons() {
    return [
      IconButton(icon: const Icon(Icons.done_all), onPressed: archiveDownloadPageLogic.selectAllItem),
      IconButton(icon: const Icon(Icons.play_arrow), onPressed: archiveDownloadPageLogic.handleMultiResumeTasks),
      IconButton(icon: const Icon(Icons.pause), onPressed: archiveDownloadPageLogic.handleMultiPauseTasks),
      IconButton(icon: const Icon(Icons.bookmark), onPressed: archiveDownloadPageLogic.handleMultiChangeGroup),
      IconButton(icon: const Icon(Icons.delete), onPressed: archiveDownloadPageLogic.handleMultiDelete),
      IconButton(icon: const Icon(Icons.smart_toy_outlined), onPressed: archiveDownloadPageLogic.handleChangeParseSource),
    ];
  }
}

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../service/local_tag_subscription_service.dart';

class SelectedTagSearchActions extends StatelessWidget {
  const SelectedTagSearchActions({super.key, required this.count, required this.issue, required this.onSearch, this.onCancel});

  final int count;
  final LocalTagSearchIssue? issue;
  final VoidCallback? onSearch;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final hint = switch (issue) {
      LocalTagSearchIssue.tooManyTags => 'localTagTooMany'.trParams({'limit': '${LocalTagSubscriptionService.maxSearchTags}'}),
      LocalTagSearchIssue.queryTooLong => 'localTagQueryTooLong'.trParams({'limit': '${LocalTagSubscriptionService.maxSearchLength}'}),
      LocalTagSearchIssue.invalidTag => 'localTagInvalid'.tr,
      LocalTagSearchIssue.emptySelection || null => null,
    };
    final search = FilledButton.icon(
      onPressed: onSearch,
      icon: const Icon(Icons.search),
      label: Text('localTagSearchSelected'.trParams({'count': '$count'})),
    );
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (hint != null) Semantics(liveRegion: true, child: Text(hint, textAlign: TextAlign.center)),
      if (onCancel == null)
        search
      else
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [search, TextButton(onPressed: onCancel, child: Text('cancel'.tr))],
        ),
    ]);
  }
}

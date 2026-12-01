import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

import '../database/dao/tag_dao.dart';
import '../database/database.dart';
import '../enum/eh_namespace.dart';
import '../model/search_tag.dart';
import '../utils/toast_util.dart';

EHNamespace? _tagNamespace(TagData tag) {
  final namespace = EHNamespace.findNameSpaceFromDescOrAbbr(tag.searchIdentity?.namespace);
  return namespace == EHNamespace.rows || tag.key.trim().isEmpty ? null : namespace;
}

Uri? tagTranslationContributionUri(TagData tag) {
  final namespace = _tagNamespace(tag);
  if (namespace == null) {
    return null;
  }
  return switch (namespace) {
    EHNamespace.parody ||
    EHNamespace.character ||
    EHNamespace.group ||
    EHNamespace.artist ||
    EHNamespace.cosplayer =>
      Uri.https('ehtt.vercel.app', '/edit/${namespace.desc}/*new', {'namespace': namespace.desc, 'raw': tag.key}),
    _ => Uri.https('github.com', '/EhTagTranslation/Database').replace(fragment: '参与翻译'),
  };
}

class TagTranslationActions extends StatefulWidget {
  const TagTranslationActions({super.key, required this.tag});

  final TagData tag;

  static bool canInspect(TagData tag) => _tagNamespace(tag) != null;

  @override
  State<TagTranslationActions> createState() => _TagTranslationActionsState();
}

class _TagTranslationActionsState extends State<TagTranslationActions> {
  late final uri = tagTranslationContributionUri(widget.tag);
  late final lookup = TagDao.missingTranslation(widget.tag.searchIdentity!.namespace, widget.tag.key);
  late final missing = lookup.watchSingle();

  Future<void> _open(Uri uri) async {
    try {
      if (!await lookup.getSingle() || !mounted || ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {
      // The library or the external browser can become unavailable while the dialog is open.
    }
    if (mounted) {
      toast('couldNotOpenTranslationLink'.tr);
    }
  }

  @override
  Widget build(BuildContext context) {
    final link = uri;
    if (link == null) {
      return const SizedBox.shrink();
    }
    return Wrap(
      alignment: WrapAlignment.center,
      children: [
        TextButton.icon(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: widget.tag.key));
            if (mounted) {
              toast('hasCopiedToClipboard'.tr);
            }
          },
          icon: const Icon(Icons.copy_outlined, size: 17),
          label: Text('copyOriginalTagKey'.tr),
        ),
        if (widget.tag.tagName?.trim().isNotEmpty != true)
          StreamBuilder<bool>(
            stream: missing,
            builder: (context, snapshot) => snapshot.data == true
                ? TextButton.icon(
                    onPressed: () => _open(link),
                    icon: const Icon(Icons.open_in_new, size: 17),
                    label: Text((link.host == 'ehtt.vercel.app' ? 'openTagTranslationEditor' : 'openTagTranslationGuide').tr),
                  )
                : const SizedBox.shrink(),
          ),
      ],
    );
  }
}

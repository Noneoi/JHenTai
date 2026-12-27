import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../service/macos_reader_language.dart';
import 'reader_text_session.dart';

class ReaderTextPanel extends StatelessWidget {
  const ReaderTextPanel({super.key, required this.session, required this.onClose});

  final ReaderTextSession session;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      minimum: const EdgeInsets.all(8),
      child: LayoutBuilder(builder: (context, bounds) {
        return Align(
          alignment: bounds.maxWidth >= 640 ? Alignment.centerRight : Alignment.bottomCenter,
          child: SizedBox(
            width: math.min(420, bounds.maxWidth),
            height: math.min(480, bounds.maxHeight * 0.78),
            child: Material(
              color: Theme.of(context).colorScheme.surface,
              elevation: 12,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: Shortcuts(
                shortcuts: const {
                  SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
                  SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
                },
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
                      child: Row(children: [
                        Expanded(
                            child: Text('readerTextTitle'.trParams({'page': '${session.index + 1}'}),
                                style: Theme.of(context).textTheme.titleMedium)),
                        ListenableBuilder(
                          listenable: session,
                          builder: (context, _) => session.action == null
                              ? const SizedBox.shrink()
                              : IconButton(
                                  tooltip: (session.action == ReaderTextAction.speak ? 'stop' : 'cancel').tr,
                                  icon: const Icon(Icons.stop_circle_outlined),
                                  onPressed: session.stop,
                                ),
                        ),
                        IconButton(
                            autofocus: true,
                            tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                            onPressed: () {
                              if (!session.isDisposed) {
                                onClose();
                              }
                            },
                            icon: const Icon(Icons.close)),
                      ]),
                    ),
                    const Divider(height: 1),
                    Expanded(child: ListenableBuilder(listenable: session, builder: (context, _) => _body(context))),
                  ],
                ),
              ),
            ),
          ),
        );
      }),
    );
  }

  Widget _body(BuildContext context) {
    final text = session.text;
    final action = session.action;
    final message = switch (session.status) {
      ReaderTextStatus.noText => 'readerTextEmpty',
      ReaderTextStatus.changed || ReaderTextStatus.unavailable => 'readerTextUnavailable',
      ReaderTextStatus.unsupported => 'readerTextUnsupported',
      ReaderTextStatus.oldSystem => 'readerTextOldSystem',
      ReaderTextStatus.missingLanguagePack => 'readerTextPack',
      ReaderTextStatus.noVoice => 'readerTextVoice',
      ReaderTextStatus.failed => 'readerTextFailed',
      _ => null,
    };
    final busy = switch (action) {
      ReaderTextAction.recognize => 'readerTextRecognizing',
      ReaderTextAction.speak => 'readerTextSpeaking',
      ReaderTextAction.translate => 'readerTextTranslating',
      null => null,
    };
    final heading = Theme.of(context).textTheme.titleSmall;
    return ListView(
      primary: false,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        Text('readerTextSource'.tr, style: heading),
        Wrap(spacing: 8, children: [
          for (final language in ReaderTextLanguage.values)
            ChoiceChip(
                label: Text(language.name.tr), selected: session.source == language, onSelected: (_) => session.chooseSource(language)),
        ]),
        if (text == null) ...[
          Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text('readerTextHint'.tr)),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              onPressed: session.source == null || action == ReaderTextAction.recognize ? null : session.recognize,
              icon: const Icon(Icons.text_fields),
              label: Text('readerTextRecognize'.tr),
            ),
          ),
        ] else ...[
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 4, children: [
            FilledButton.icon(
              onPressed: () => session.readAloud(),
              icon: const Icon(Icons.volume_up_outlined),
              label: Text('readerTextReadPage'.tr),
            ),
            OutlinedButton(
              onPressed: session.selected.isEmpty ? null : () => session.readAloud(selectionOnly: true),
              child: Text('readerTextReadLines'.trParams({'count': '${session.selected.length}'})),
            ),
            if (session.source == ReaderTextLanguage.japanese && session.translation == null)
              OutlinedButton.icon(
                onPressed: action == ReaderTextAction.translate ? null : session.translate,
                icon: const Icon(Icons.translate),
                label: Text('readerTextTranslate'.tr),
              ),
          ]),
        ],
        if (busy != null)
          Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Semantics(liveRegion: true, child: Text(busy.tr))),
        if (message != null)
          Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Semantics(liveRegion: true, child: Text(message.tr))),
        if (session.translation case final translated?) ...[
          const Divider(),
          Row(children: [
            Expanded(child: Text('readerTextTranslation'.tr, style: heading)),
            IconButton(tooltip: 'readerTextHideTranslation'.tr, icon: const Icon(Icons.close), onPressed: session.dismissTranslation),
          ]),
          SelectableText(translated),
        ],
        if (text != null) ...[
          const Divider(),
          Text('readerTextOriginal'.trParams({'language': session.source!.name.tr}), style: heading),
          for (final (index, line) in text.lines.indexed)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(line),
              value: session.selected.contains(index),
              onChanged: (value) => session.selectLine(index, value == true),
            ),
        ],
      ],
    );
  }
}

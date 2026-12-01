import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../setting/read_setting.dart';
import '../../read/layout/base/reader_original_pages.dart';
import '../../read/read_page_logic.dart';

class ReaderAppearanceSettings extends StatelessWidget {
  const ReaderAppearanceSettings({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(header: true, child: Text('readerAppearance'.tr, style: theme.textTheme.titleMedium)),
          const SizedBox(height: 12),
          Text('readerBackground'.tr),
          const SizedBox(height: 4),
          Obx(() => Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final background in ReaderBackground.values)
                    ChoiceChip(
                      avatar: DecoratedBox(
                        decoration: BoxDecoration(
                          color: background.color,
                          shape: BoxShape.circle,
                          border: Border.all(color: theme.colorScheme.outline),
                        ),
                        child: const SizedBox.square(dimension: 18),
                      ),
                      checkmarkColor: background == ReaderBackground.white ? Colors.black : Colors.white,
                      label: Text(background.labelKey.tr),
                      selected: readSetting.readerBackground.value == background,
                      onSelected: (selected) {
                        if (selected) {
                          readSetting.saveReaderBackground(background);
                        }
                      },
                    ),
                ],
              )),
          const SizedBox(height: 12),
          Obx(() {
            final brightness = readSetting.readerImageBrightness.value;
            final label = 'readerImageBrightness'.tr;
            return Column(
              children: [
                Row(children: [Expanded(child: Text(label)), Text('$brightness%')]),
                Semantics(
                  label: label,
                  child: Slider(
                    value: brightness.toDouble(),
                    max: 100,
                    divisions: 100,
                    label: '$brightness%',
                    semanticFormatterCallback: (value) => '${value.round()}%',
                    onChanged: (value) => readSetting.readerImageBrightness.value = value.round(),
                    onChangeEnd: (value) => readSetting.saveReaderImageBrightness(value.round()),
                  ),
                ),
              ],
            );
          }),
          if (ReaderOriginalPages.isSupported) ...[
            Obx(() => SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('trimReaderMargins'.tr),
                  subtitle: Text('trimReaderMarginsHint'.tr),
                  value: readSetting.trimReaderMargins.value,
                  onChanged: readSetting.saveTrimReaderMargins,
                )),
            if (Get.isRegistered<ReadPageLogic>()) _pageOverrides(Get.find<ReadPageLogic>()),
          ],
          const Divider(),
        ],
      ),
    );
  }

  Widget _pageOverrides(ReadPageLogic reader) {
    return Obx(() {
      if (!readSetting.trimReaderMargins.value) {
        return const SizedBox.shrink();
      }
      return ValueListenableBuilder<List<int>>(
        valueListenable: reader.state.visibleImageIndices,
        builder: (context, visible, _) {
          final indices = visible.isEmpty ? [reader.state.readPageInfo.currentImageIndex] : visible;
          return Column(children: [
            for (final index in indices)
              Obx(() => CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('keepReaderPageMargins'.trParams({'page': '${index + 1}'})),
                    value: reader.keepPageMargins.contains(index),
                    onChanged: (keep) {
                      if (keep == true) {
                        reader.keepPageMargins.add(index);
                      } else {
                        reader.keepPageMargins.remove(index);
                      }
                    },
                  )),
          ]);
        },
      );
    });
  }
}

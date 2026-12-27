import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../config/ui_config.dart';
import '../../../extension/widget_extension.dart';
import '../../../model/jh_layout.dart';
import '../../../routes/routes.dart';
import '../../../setting/style_setting.dart';
import '../../../utils/route_util.dart';
import '../setting_controls.dart';

class SettingStylePage extends StatelessWidget {
  const SettingStylePage({super.key});

  static const _themes = [ThemeMode.light, ThemeMode.dark, ThemeMode.system];
  static const _lists = [
    ListMode.flat,
    ListMode.flatWithoutTags,
    ListMode.listWithTags,
    ListMode.listWithoutTags,
    ListMode.waterfallFlowSmall,
    ListMode.waterfallFlowMedium,
    ListMode.waterfallFlowBig,
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(centerTitle: true, title: Text('styleSetting'.tr)),
      body: Obx(() {
        final style = styleSetting;
        return ListView(
          padding: const EdgeInsets.only(top: 16),
          children: [
            settingDropdown('themeMode', style.themeMode.value, _themes, style.saveThemeMode,
                label: (mode) => mode == ThemeMode.system ? 'followSystem'.tr : mode.name.tr),
            ListTile(
              title: Text('themeColor'.tr),
              trailing: const Icon(Icons.keyboard_arrow_right),
              onTap: () => toRoute(Routes.themeColor),
            ),
            settingDropdown('listStyle', style.listMode.value, _lists, style.saveListMode),
            if (style.isInWaterFlowListMode)
              _columns('crossAxisCountInWaterFallFlow', style.crossAxisCountInWaterFallFlow.value, style.saveCrossAxisCountInWaterFallFlow).fadeIn(),
            ListTile(
              title: Text('pageListStyle'.tr),
              trailing: const Icon(Icons.keyboard_arrow_right),
              onTap: () => toRoute(Routes.pageListStyle),
            ),
            _columns('crossAxisCountInGridDownloadPageForGroup', style.crossAxisCountInGridDownloadPageForGroup.value,
                style.saveCrossAxisCountInGridDownloadPageForGroup),
            _columns('crossAxisCountInGridDownloadPageForGallery', style.crossAxisCountInGridDownloadPageForGallery.value,
                style.saveCrossAxisCountInGridDownloadPageForGallery),
            _columns('crossAxisCountInDetailPage', style.crossAxisCountInDetailPage.value, style.saveCrossAxisCountInDetailPage),
            if (!style.isInWaterFlowListMode)
              settingSwitch('moveCover2RightSide', style.moveCover2RightSide, style.saveMoveCover2RightSide, hint: 'needRestart'.tr).fadeIn(),
            settingSwitch('layoutFollowOrientation', style.layoutFollowOrientation, switchLayoutFollowOrientation, hint: 'layoutFollowOrientationHint'.tr),
            if (!style.layoutFollowOrientation.value)
              _layout('layoutMode', style.layout.value, switchLayoutMode)
            else ...[
              _layout('portraitLayout', style.portraitLayout.value, switchPortraitLayoutMode, orientation: Orientation.portrait).fadeIn(),
              _layout('landscapeLayout', style.landscapeLayout.value, switchLandscapeLayoutMode, orientation: Orientation.landscape).fadeIn(),
            ],
          ],
        ).withListTileTheme(context);
      }),
    );
  }

  // Null is the selectable automatic mode, not a dismissed menu.
  Widget _columns(String title, int? value, ValueChanged<int?> save) {
    const choices = [2, 3, 4, 5, 6];
    return settingControl(title, (context, stacked) {
      return DropdownButton<int?>(
        value: value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        isExpanded: stacked,
        onChanged: save,
        items: [
          DropdownMenuItem(child: Text('auto'.tr), value: null),
          for (final count in choices) DropdownMenuItem(value: count, child: Text('$count'.tr)),
          if (value != null && !choices.contains(value)) DropdownMenuItem(value: value, child: Text('$value')),
        ],
      );
    });
  }

  Widget _layout(String title, LayoutMode preferred, ValueChanged<LayoutMode> change, {Orientation? orientation}) {
    final layouts = {for (final layout in JHLayout.allLayouts) layout.mode: layout};
    final current = orientation == null ? styleSetting.actualLayout : preferred;
    return settingControl(
      title,
      (context, stacked) {
        final unsupported = TextStyle(color: UIConfig.settingPageLayoutSelectorUnSupportColor(context));
        return DropdownButton<LayoutMode>(
          value: layouts.containsKey(current) ? current : null,
          elevation: 4,
          alignment: AlignmentDirectional.centerEnd,
          isExpanded: stacked,
          itemHeight: stacked ? null : kMinInteractiveDimension,
          onChanged: (mode) {
            if (mode != null) {
              change(mode);
            }
          },
          items: layouts.values.map((layout) {
            final enabled = orientation == null ? layout.isSupported() : layout.isSupportedIn(orientation);
            return DropdownMenuItem(value: layout.mode, enabled: enabled, child: Text(layout.name, style: enabled ? null : unsupported));
          }).toList(),
        );
      },
      hint: layouts[preferred]?.desc,
      inlineWidth: 560,
    );
  }
}

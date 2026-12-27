import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/string_extension.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../../../routes/routes.dart';
import '../../../service/archive_download_service.dart';
import '../../../service/gallery_download/download_directory_migration.dart';
import '../../../service/gallery_download/gallery_download_service.dart';
import '../../../service/gallery_download/mac_download_notification_service.dart';
import '../../../service/log.dart';
import '../../../utils/permission_util.dart';
import '../../../utils/route_util.dart';
import '../../../widget/eh_download_dialog.dart';
import '../setting_controls.dart';
import 'macos_download_preferences.dart';

class SettingDownloadPage extends StatefulWidget {
  const SettingDownloadPage({Key? key}) : super(key: key);

  @override
  State<SettingDownloadPage> createState() => _SettingDownloadPageState();
}

class _SettingDownloadPageState extends State<SettingDownloadPage> with SafeSetStateMixin {
  LoadingState changeDownloadPathState = LoadingState.idle;

  final ScrollController scrollController = ScrollController();

  @override
  void dispose() {
    super.dispose();
    scrollController.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(centerTitle: true, title: Text('downloadSetting'.tr)),
      body: Obx(
        () => EHWheelSpeedController(
          controller: scrollController,
          child: ListView(
            controller: scrollController,
            padding: const EdgeInsets.only(top: 16),
            children: _tiles(),
          ).withListTileTheme(context),
        ),
      ),
    );
  }

  List<Widget> _tiles() {
    final settings = downloadSetting;
    return [
      _buildDownloadPath(),
      if (!GetPlatform.isIOS) _buildResetDownloadPath(),
      _buildExtraGalleryScanPath(),
      if (GetPlatform.isDesktop) _buildSingleImageSavePath(),
      settingSwitch(
        'downloadOriginalImageByDefault',
        settings.downloadOriginalImageByDefault,
        (value) {
          if (!userSetting.hasLoggedIn()) {
            toast('needLoginToOperate'.tr);
            return;
          }
          settings.saveDownloadOriginalImageByDefault(value);
        },
        hint: UIConfig.isMacOS ? 'originalImageQuotaHint'.tr : null,
      ),
      if (UIConfig.isMacOS)
        const MacGalleryGroupPreference()
      else
        _group('defaultGalleryGroup', settings.defaultGalleryGroup, () => galleryDownloadService.allGroups, settings.saveDefaultGalleryGroup),
      settingSwitch('prioritizeRecentGalleryGroups', settings.prioritizeRecentGalleryGroups, settings.savePrioritizeRecentGalleryGroups,
          hint: UIConfig.isMacOS ? 'recentGalleryGroupOrderHint'.tr : null),
      _group('defaultArchiveGroup', settings.defaultArchiveGroup, () => archiveDownloadService.allGroups, settings.saveDefaultArchiveGroup),
      ListTile(
        title: Text('archiveBotSettings'.tr),
        subtitle: Text('archiveBotSettingsHint'.tr),
        trailing: const Icon(Icons.keyboard_arrow_right),
        onTap: () => toRoute(Routes.archiveBotSettings),
      ),
      if (UIConfig.isMacOS) const MacActiveGalleryLimitPreference(),
      settingDropdown('downloadTaskConcurrency', settings.downloadTaskConcurrency.value,
          _choices(const [2, 4, 6, 8, 10], settings.downloadTaskConcurrency.value), settings.saveDownloadTaskConcurrency),
      if (UIConfig.isMacOS && MacDownloadNotificationService.isSupported) const MacDownloadNotificationsPreference(),
      _speedLimit(settings),
      settingSwitch('downloadAllGalleriesOfSamePriority', settings.downloadAllGalleriesOfSamePriority, settings.saveDownloadAllGalleriesOfSamePriority,
          hint: '${'downloadAllGalleriesOfSamePriorityHint'.tr} | ${'needRestart'.tr}'),
      settingSwitch('useJH2UpdateGallery', settings.useJH2UpdateGallery, settings.saveUseJH2UpdateGallery),
      settingDropdown(
        'archiveDownloadIsolateCount',
        settings.archiveDownloadIsolateCount.value,
        [for (int i = 1; i <= DownloadSetting.maxArchiveIsolates; i++) i],
        settings.saveArchiveDownloadIsolateCount,
        hint: 'archiveDownloadIsolateCountHint'.tr,
      ),
      settingSwitch('manageArchiveDownloadConcurrency', settings.manageArchiveDownloadConcurrency, settings.saveManageArchiveDownloadConcurrency,
          hint: 'manageArchiveDownloadConcurrencyHint'.tr),
      settingSwitch('deleteArchiveFileAfterDownload', settings.deleteArchiveFileAfterDownload, settings.saveDeleteArchiveFileAfterDownload),
      ListTile(
        title: Text('restoreDownloadTasks'.tr),
        subtitle: Text('restoreDownloadTasksHint'.tr),
        onTap: _restore,
      ),
      settingSwitch('restoreTasksAutomatically', settings.restoreTasksAutomatically, settings.saveRestoreTasksAutomatically,
          hint: 'restoreTasksAutomaticallyHint'.tr),
    ];
  }

  Widget _buildDownloadPath() {
    return ListTile(
      title: Text('downloadPath'.tr),
      subtitle: Text(downloadSetting.downloadPath.value.breakWord),
      trailing: changeDownloadPathState == LoadingState.loading ? const CupertinoActivityIndicator() : null,
      onTap: () {
        if (!GetPlatform.isIOS) {
          toast('changeDownloadPathHint'.tr, isShort: false);
        }
      },
      onLongPress: _handleChangeDownloadPath,
    );
  }

  Widget _buildResetDownloadPath() {
    return ListTile(
      title: Text('resetDownloadPath'.tr),
      subtitle: Text('longPress2Reset'.tr),
      onLongPress: _handleResetDownloadPath,
    );
  }

  Widget _buildExtraGalleryScanPath() {
    return ListTile(
      title: Text('extraGalleryScanPath'.tr),
      subtitle: Text('extraGalleryScanPathHint'.tr),
      trailing: const Icon(Icons.keyboard_arrow_right),
      onTap: () => toRoute(Routes.extraGalleryScanPath),
    );
  }

  Widget _buildSingleImageSavePath() {
    return ListTile(
      title: Text('singleImageSavePath'.tr),
      subtitle: Text(downloadSetting.singleImageSavePath.value.breakWord),
      trailing: const Icon(Icons.keyboard_arrow_right),
      onTap: _handleChangeSingleImageSavePath,
    );
  }

  Widget _group(String title, RxnString group, ValueGetter<List<String>> candidates, ValueChanged<String?> save) {
    final current = group.value;
    return LayoutBuilder(builder: (context, constraints) {
      return ListTile(
        title: Text(title.tr),
        subtitle: Text('longPress2Reset'.tr),
        trailing: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.4),
          child: Text(current ?? '', style: UIConfig.settingPageListTileTrailingTextStyle(context), maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        onTap: () async {
          final result = await showDialog<({String group, bool downloadOriginalImage})>(
            context: context,
            builder: (_) => EHDownloadDialog(title: 'chooseGroup'.tr, currentGroup: group.value, candidates: candidates()),
          );
          if (result != null) {
            save(result.group);
          }
        },
        onLongPress: () => save(null),
      );
    }).marginOnly(right: 12);
  }

  // Old configs can contain positive values outside the current presets.
  List<T> _choices<T>(List<T> presets, T current) => presets.contains(current) ? presets : [...presets, current];

  Widget _speedLimit(DownloadSetting settings) {
    final maximum = settings.maximum.value;
    final interval = settings.period.value;
    final counts = _choices(const [1, 2, 3, 5, 10, 99], maximum);
    final periods = _choices(const [Duration(seconds: 1), Duration(seconds: 2), Duration(seconds: 3)], interval);
    String label(Duration value) => value.inMilliseconds % 1000 == 0 ? '${value.inSeconds}s' : '${value.inMilliseconds}ms';
    final longValues = maximum.toString().length > 5 || label(interval).length > 6;

    return settingControl(
      'speedLimit',
      (context, stacked) => Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          DropdownButton<int>(
            value: maximum,
            isExpanded: longValues,
            itemHeight: longValues ? null : kMinInteractiveDimension,
            elevation: 4,
            alignment: AlignmentDirectional.bottomEnd,
            onChanged: (next) {
              if (next != null) {
                settings.saveMaximum(next);
              }
            },
            items: [for (final count in counts) DropdownMenuItem(value: count, child: Text('$count'))],
          ),
          Text('${'images'.tr} ${'per'.tr}', style: UIConfig.settingPageListTileTrailingTextStyle(context)),
          DropdownButton<Duration>(
            value: interval,
            isExpanded: longValues,
            itemHeight: longValues ? null : kMinInteractiveDimension,
            elevation: 4,
            alignment: AlignmentDirectional.bottomEnd,
            onChanged: (next) {
              if (next != null) {
                settings.savePeriod(next);
              }
            },
            items: [for (final period in periods) DropdownMenuItem(value: period, child: Text(label(period)))],
          ),
        ],
      ),
      hint: 'speedLimitHint'.tr,
      inlineWidth: longValues ? double.infinity : 560,
    );
  }

  Future<void> _handleChangeDownloadPath({bool reset = false}) async {
    if (GetPlatform.isIOS || changeDownloadPathState == LoadingState.loading) {
      return;
    }
    final migration = DownloadDirectoryMigration();
    setState(() => changeDownloadPathState = LoadingState.loading);
    try {
      await requestStoragePermission();
      if (!mounted) {
        return;
      }
      final selected = reset ? downloadSetting.defaultDownloadPath : await FilePicker.platform.getDirectoryPath();
      if (!mounted || selected == null || selected == downloadSetting.downloadPath.value) {
        return;
      }
      var refreshed = await migration.change(selected, reset: reset);
      try {
        await localGalleryService.refreshLocalGalleries();
      } catch (error, stack) {
        log.error('Failed to refresh local galleries after changing the download path', error, stack);
        refreshed = false;
      }
      if (!refreshed) {
        toast('refreshGalleryFailed'.tr);
      }
    } catch (error, stack) {
      log.error('Could not change download directory', error, stack);
      toast('operationFailed'.tr);
    } finally {
      setStateSafely(() => changeDownloadPathState = LoadingState.idle);
    }
  }

  Future<void> _handleResetDownloadPath() => _handleChangeDownloadPath(reset: true);

  Future<void> _handleChangeSingleImageSavePath() async {
    if (GetPlatform.isMacOS) {
      try {
        await downloadSetting.chooseMacSingleImageSaveDirectory();
      } on Exception catch (e, stack) {
        log.error('Pick single image save path failed', e, stack);
        toast('invalidPath'.tr, isShort: false);
      }
      return;
    }

    String oldPath = downloadSetting.singleImageSavePath.value;
    String? newPath;

    /// choose new path
    try {
      newPath = await FilePicker.platform.getDirectoryPath();
    } on Exception catch (e) {
      log.error('Pick single image save path failed', e);
    }

    if (newPath == null || newPath == oldPath) {
      return;
    }

    /// check permission
    if (!checkPermissionForPath(newPath)) {
      toast('invalidPath'.tr, isShort: false);
      return;
    }

    downloadSetting.saveSingleImageSavePath(newPath);
  }

  Future<void> _restore() async {
    log.info('Restore download task.');

    int restoredGalleryCount = await galleryDownloadService.restoreTasks();
    int restoredArchiveCount = await archiveDownloadService.restoreTasks();

    toast(
      '${'restoredGalleryCount'.tr}: $restoredGalleryCount\n${'restoredArchiveCount'.tr}: $restoredArchiveCount',
      isShort: false,
    );
  }
}

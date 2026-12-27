import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:path/path.dart';

import '../service/log.dart';
import '../setting/read_setting.dart';

void openThirdPartyViewer(String dirPath) {
  final viewerPath = readSetting.thirdPartyViewerPath.value;
  if (viewerPath == null || viewerPath.isEmpty) {
    toast('internalError'.tr);
    return;
  }

  runThirdPartyViewer(() => Process.run(
        basename(viewerPath),
        [dirPath],
        workingDirectory: dirname(viewerPath),
        runInShell: true,
      ));
}

@visibleForTesting
Future<void> runThirdPartyViewer(Future<ProcessResult> Function() launch) async {
  final ProcessResult result;
  try {
    result = await launch();
  } catch (error) {
    // ProcessException.toString() includes the command and gallery path.
    final detail = error is ProcessException ? error.message : error.runtimeType;
    toast('${'internalError'.tr} $detail');
    log.error('Third-party viewer failed to start (${error.runtimeType})');
    return;
  }

  final stderr = result.stderr as String;
  if (stderr.isNotEmpty || result.exitCode != 0) {
    toast('${'internalError'.tr} ${stderr.isEmpty ? result.exitCode : stderr}');
    log.error('Third-party viewer reported an error (exit ${result.exitCode})');
  }
}

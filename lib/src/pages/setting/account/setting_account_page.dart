import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import '../../../routes/routes.dart';
import '../../../utils/route_util.dart';
import '../../../network/eh_request.dart';
import '../../../widget/eh_alert_dialog.dart';
import '../../../service/local_config_service.dart';
import '../../../service/log.dart';
import '../../../utils/toast_util.dart';

Future<void> confirmLogout() async {
  final client = ehRequest;
  final current = client.captureSession();
  if (await Get.dialog<bool>(EHDialog(title: '${'logout'.tr} ?')) != true) {
    return;
  }
  if (!UIConfig.isMacOS) {
    return ehRequest.requestLogout();
  }
  if (!current()) {
    return;
  }
  try {
    await client.requestLogout();
  } catch (error) {
    log.warning('Logout failed: ${error.runtimeType}');
    if (current() && Get.context?.mounted == true) {
      toast((error == PreferenceSaveFailure.sessionChanged ? 'favoriteSourceChanged' : 'saveFailed').tr);
    }
  }
}

class SettingAccountPage extends StatelessWidget {
  const SettingAccountPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(centerTitle: true, title: Text('accountSetting'.tr)),
      body: Obx(
        () => ListView(
          padding: const EdgeInsets.only(top: 12),
          children: [
            if (!userSetting.hasLoggedIn()) _buildLogin(),
            if (userSetting.hasLoggedIn()) ...[
              _buildLogout(context).marginOnly(bottom: 12),
              _buildCookiePage(),
            ],
          ],
        ).withListTileTheme(context),
      ),
    );
  }

  Widget _buildLogin() {
    return ListTile(
      title: Text('login'.tr),
      trailing: IconButton(onPressed: () => toRoute(Routes.login), icon: const Icon(Icons.keyboard_arrow_right)),
      onTap: () => toRoute(Routes.login),
    );
  }

  Widget _buildLogout(BuildContext context) {
    return ListTile(
      title: Text('${'youHaveLoggedInAs'.tr}${userSetting.nickName.value ?? userSetting.userName.value!}'),
      onTap: confirmLogout,
      trailing: IconButton(
        icon: const Icon(Icons.logout),
        color: UIConfig.alertColor(context),
        onPressed: confirmLogout,
      ),
    );
  }

  Widget _buildCookiePage() {
    return ListTile(
      title: Text('showCookie'.tr),
      trailing: const Icon(Icons.keyboard_arrow_right),
      onTap: () => toRoute(Routes.cookie),
    );
  }
}

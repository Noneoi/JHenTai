import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';

class BlankPage extends StatelessWidget {
  const BlankPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (UIConfig.isMacOS) {
      final theme = Theme.of(context);
      return Material(
        color: theme.colorScheme.surface,
        child: Center(
          child: ExcludeFocus(
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.all(20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.auto_stories_outlined, size: 44, color: theme.colorScheme.primary),
                  const SizedBox(height: 16),
                  Text('emptyDetailsTitle'.tr, textAlign: TextAlign.center, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Text('emptyDetailsHint'.tr,
                      textAlign: TextAlign.center, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ]),
              ),
            ),
          ),
        ),
      );
    }
    return Material(
      color: UIConfig.backGroundColor(context),
      child: Center(
        child: Text(
          'J',
          style: TextStyle(color: UIConfig.jHentaiIconColor(context), fontSize: 120, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}

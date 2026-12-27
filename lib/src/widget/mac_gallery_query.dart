import 'package:flutter/material.dart';
import 'package:get/get.dart';

InputDecoration macGalleryQueryDecoration(
  BuildContext context, {
  required String hint,
  required VoidCallback? onSubmit,
  VoidCallback? onClear,
  Key? submitKey,
  Key? clearKey,
}) {
  final colors = Theme.of(context).colorScheme;
  const iconConstraints = BoxConstraints.tightFor(width: 36, height: 36);
  final border = OutlineInputBorder(borderRadius: BorderRadius.circular(8));
  return InputDecoration(
    hintText: hint,
    hintMaxLines: 1,
    hintStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
    filled: true,
    fillColor: colors.surfaceContainerLowest,
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(vertical: 8),
    border: border,
    enabledBorder: border.copyWith(borderSide: BorderSide(color: colors.outlineVariant)),
    prefixIconConstraints: iconConstraints,
    suffixIconConstraints: iconConstraints,
    prefixIcon: IconButton(
      key: submitKey,
      tooltip: 'search'.tr,
      padding: EdgeInsets.zero,
      icon: const Icon(Icons.search, size: 20),
      onPressed: onSubmit,
    ),
    suffixIcon: onClear == null
        ? null
        : IconButton(
            key: clearKey,
            tooltip: 'clearKey'.tr,
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.cancel_outlined, size: 18),
            onPressed: onClear,
          ),
  );
}

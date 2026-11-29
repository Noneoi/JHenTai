import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';

import '../../setting/ranklist_setting.dart';

class RanklistTimingDialog extends StatefulWidget {
  const RanklistTimingDialog({super.key});

  @override
  State<RanklistTimingDialog> createState() => _RanklistTimingDialogState();
}

class _RanklistTimingDialogState extends State<RanklistTimingDialog> {
  late final _decimal = NumberFormat.decimalPattern(Localizations.localeOf(context).toString()).symbols.DECIMAL_SEP;
  late final _interval = TextEditingController(text: _seconds(ranklistSetting.timing.value.requestInterval));
  late final _cooldown = TextEditingController(text: _seconds(ranklistSetting.timing.value.fallbackCooldown));
  bool _saving = false;
  bool _saveFailed = false;

  String _seconds(Duration time) => RanklistSetting.formatSeconds(time, decimalSeparator: _decimal);
  Duration? _read(TextEditingController field) => RanklistSetting.parseSeconds(field.text, decimalSeparator: _decimal);

  @override
  void dispose() {
    _interval.dispose();
    _cooldown.dispose();
    super.dispose();
  }

  void _edit(VoidCallback change) {
    setState(() {
      change();
      _saveFailed = false;
    });
  }

  Future<void> _save(RanklistTiming timing) async {
    if (_saving) {
      return;
    }
    setState(() => _saving = true);
    try {
      await ranklistSetting.saveTiming(timing);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveFailed = true;
        });
      }
      return;
    }
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final interval = _read(_interval);
    final cooldown = _read(_cooldown);
    const defaults = RanklistSetting.defaults;
    return PopScope<void>(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        title: Text('rankTimingTitle'.tr),
        content: SizedBox(
          width: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('rankTimingHint'.trParams({'example': _seconds(const Duration(milliseconds: 500))})),
              const SizedBox(height: 16),
              _field(
                label: 'rankTimingInterval'.trParams({'time': '${defaults.requestInterval.inSeconds} ${'rankSecondsUnit'.tr}'}),
                controller: _interval,
                value: interval,
                presets: [const Duration(seconds: 1), defaults.requestInterval, const Duration(seconds: 10)],
              ),
              const SizedBox(height: 16),
              _field(
                label: 'rankTimingFallback'.trParams({'time': '${defaults.fallbackCooldown.inMinutes} ${'rankMinutesUnit'.tr}'}),
                controller: _cooldown,
                value: cooldown,
                presets: [const Duration(minutes: 1), defaults.fallbackCooldown, const Duration(minutes: 15)],
              ),
              TextButton.icon(
                onPressed: _saving
                    ? null
                    : () => _edit(() {
                          _interval.text = _seconds(defaults.requestInterval);
                          _cooldown.text = _seconds(defaults.fallbackCooldown);
                        }),
                icon: const Icon(Icons.restore),
                label: Text('rankRestoreTiming'.tr),
              ),
              if (_saveFailed)
                Semantics(
                  liveRegion: true,
                  child: Text('saveFailed'.tr, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: _saving ? null : () => Navigator.of(context).pop(), child: Text('cancel'.tr)),
          FilledButton(
            onPressed: _saving || interval == null || cooldown == null ? null : () => _save((requestInterval: interval, fallbackCooldown: cooldown)),
            child: Text(MaterialLocalizations.of(context).saveButtonLabel),
          ),
        ],
      ),
    );
  }

  Widget _field({
    required String label,
    required TextEditingController controller,
    required Duration? value,
    required List<Duration> presets,
  }) {
    final secondsUnit = 'rankSecondsUnit'.tr;
    final theme = Theme.of(context);
    final fractionalInput = controller.text.contains('.') || controller.text.contains(',');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExcludeSemantics(child: Text(label, style: theme.textTheme.titleSmall)),
        const SizedBox(height: 6),
        Semantics(
          label: '$label ($secondsUnit)',
          child: TextField(
            controller: controller,
            enabled: !_saving,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) => setState(() => _saveFailed = false),
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              isDense: true,
              suffixText: secondsUnit,
              helperText: value != null && fractionalInput ? '${value.inMilliseconds} ${'rankMillisecondsUnit'.tr}' : null,
              error: value == null
                  ? Text('rankTimingInvalid'.trParams({
                      'min': _seconds(const Duration(milliseconds: RanklistSetting.minMilliseconds)),
                      'max': _seconds(const Duration(milliseconds: RanklistSetting.maxMilliseconds)),
                    }))
                  : null,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          children: [
            for (final preset in presets)
              ChoiceChip(
                label: Text(preset.inSeconds < 60 ? '${preset.inSeconds} $secondsUnit' : '${preset.inMinutes} ${'rankMinutesUnit'.tr}'),
                selected: value == preset,
                onSelected: _saving ? null : (_) => _edit(() => controller.text = _seconds(preset)),
              ),
          ],
        ),
      ],
    );
  }
}

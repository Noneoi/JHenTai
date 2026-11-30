import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../database/database.dart';
import '../service/local_tag_subscription_service.dart';
import '../utils/snack_util.dart';

class LocalTagSubscriptionButton extends StatefulWidget {
  final TagData tag;

  const LocalTagSubscriptionButton({super.key, required this.tag});

  @override
  State<LocalTagSubscriptionButton> createState() => _LocalTagSubscriptionButtonState();
}

class _LocalTagSubscriptionButtonState extends State<LocalTagSubscriptionButton> {
  late Future<bool> _saved = localTagSubscriptionService.contains(widget.tag);
  bool _writing = false;

  Future<void> _change(bool save) async {
    if (_writing) {
      return;
    }
    setState(() => _writing = true);
    try {
      if (save) {
        await localTagSubscriptionService.add(widget.tag);
      } else {
        await localTagSubscriptionService.remove(widget.tag);
      }
      if (mounted) {
        setState(() => _saved = Future.value(save));
      }
    } catch (_) {
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        snack('localTagSubscriptions'.tr, 'localTagUpdateFailed'.tr);
      }
    } finally {
      if (mounted) {
        setState(() => _writing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _saved,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          final invalid = snapshot.error is ArgumentError;
          return TextButton.icon(
            onPressed: invalid ? null : () => setState(() => _saved = localTagSubscriptionService.contains(widget.tag)),
            icon: Icon(invalid ? Icons.info_outline : Icons.refresh),
            label: Text((invalid ? 'localTagInvalid' : 'localTagRetryLoad').tr),
          );
        }
        final saved = snapshot.data == true;
        return TextButton.icon(
          onPressed: snapshot.connectionState == ConnectionState.done && !_writing ? () => _change(!saved) : null,
          icon: Icon(saved ? Icons.local_offer : Icons.local_offer_outlined),
          label: Text((saved ? 'localTagRemove' : 'localTagSubscribe').tr),
        );
      },
    );
  }
}

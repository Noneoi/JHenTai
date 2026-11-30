import 'package:flutter/material.dart';
import 'package:get/get.dart';

class ReadLaterMenuEntry extends PopupMenuEntry<int> {
  const ReadLaterMenuEntry({super.key, required this.canAdd, required this.loadSaved, required this.onChange});

  final bool canAdd;
  final Future<bool> Function() loadSaved;
  final ValueChanged<bool> onChange;

  @override
  double get height => kMinInteractiveDimension;

  @override
  bool represents(int? value) => false;

  @override
  State<ReadLaterMenuEntry> createState() => _ReadLaterMenuEntryState();
}

class _ReadLaterMenuEntryState extends State<ReadLaterMenuEntry> {
  late final _saved = widget.loadSaved();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _saved,
      builder: (context, snapshot) {
        final saved = snapshot.data;
        final (label, icon) = switch (saved) {
          true => ('removeFromReadLater', Icons.bookmark_remove_outlined),
          false => ('addToReadLater', Icons.bookmark_add_outlined),
          null when snapshot.hasError => ('readLaterLoadFailed', Icons.error_outline),
          null => ('loading', Icons.more_horiz),
        };
        return PopupMenuItem<int>(
          enabled: saved == true || (saved == false && widget.canAdd),
          onTap: saved == null ? null : () => widget.onChange(!saved),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(child: Text(label.tr)),
              Icon(icon),
            ],
          ),
        );
      },
    );
  }
}

import 'package:flutter/material.dart';
import 'package:get/get.dart';

class SearchNameDialog extends StatefulWidget {
  const SearchNameDialog({super.key, required this.title, required this.label, required this.initialName, this.fieldKey, this.confirmKey});

  final String title;
  final String label;
  final Key? fieldKey;
  final Key? confirmKey;

  final String initialName;

  @override
  State<SearchNameDialog> createState() => _SearchNameDialogState();
}

class _SearchNameDialogState extends State<SearchNameDialog> {
  late final _name = TextEditingController(text: widget.initialName)..selection = TextSelection(baseOffset: 0, extentOffset: widget.initialName.length);
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _confirm() {
    if (_name.value.isComposingRangeValid && !_name.value.composing.isCollapsed) {
      return;
    }
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'pleaseInputValidName'.tr);
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: widget.fieldKey,
        controller: _name,
        autofocus: true,
        decoration: InputDecoration(labelText: widget.label, errorText: _error),
        onEditingComplete: () {},
        onSubmitted: (_) => _confirm(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text('cancel'.tr)),
        TextButton(key: widget.confirmKey, onPressed: _confirm, child: Text('OK'.tr)),
      ],
    );
  }
}

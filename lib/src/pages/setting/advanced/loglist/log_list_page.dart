import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';
import 'package:path/path.dart';

import '../../../../routes/routes.dart';
import '../../../../utils/route_util.dart';

class LogListPage extends StatefulWidget {
  const LogListPage({Key? key}) : super(key: key);

  @override
  _LogListPageState createState() => _LogListPageState();
}

class _LogListPageState extends State<LogListPage> {
  final scrollController = ScrollController();
  late Future<List<File>> logs = _loadLogs();

  Future<List<File>> _loadLogs() async => (await log.listLogs())..sort((a, b) => b.path.compareTo(a.path));

  void _reload() {
    setState(() {
      logs = _loadLogs();
    });
  }

  @override
  void dispose() {
    super.dispose();
    scrollController.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(centerTitle: true, title: Text('logList'.tr)),
      body: FutureBuilder<List<File>>(
        future: logs,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(child: IconButton(icon: const Icon(Icons.refresh), onPressed: _reload));
          }
          final files = snapshot.data;
          if (files == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return EHWheelSpeedController(
            controller: scrollController,
            child: ListView.builder(
              controller: scrollController,
              itemCount: files.length,
              itemBuilder: (context, index) {
                final file = files[index];
                return ListTile(
                  title: Text(basename(file.path)),
                  onTap: () {
                    if (log.isLogFile(file)) {
                      toRoute(Routes.log, arguments: file);
                    } else {
                      _reload();
                    }
                  },
                );
              },
            ).withListTileTheme(context).enableMouseDrag(withScrollBar: true),
          );
        },
      ),
    );
  }
}

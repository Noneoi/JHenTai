import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../exception/eh_site_exception.dart';
import '../../extension/dio_exception_extension.dart';
import '../../model/gallery_image_page_url.dart';
import '../../routes/routes.dart';
import '../../service/log.dart';
import '../../utils/route_util.dart';
import '../../widget/loading_state_indicator.dart';
import 'gallery_image_page_logic.dart';

class GalleryImagePage extends StatefulWidget {
  const GalleryImagePage({super.key});

  @override
  State<GalleryImagePage> createState() => _GalleryImagePageState();
}

class _GalleryImagePageState extends State<GalleryImagePage> {
  late final ModalRoute<dynamic> _route = ModalRoute.of(context)!;
  late final _argument = _route.settings.arguments as GalleryImagePageArgument;
  GalleryImagePageUrl get _link => _argument.galleryImagePageUrl;
  CancelToken? _request;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _open();
      }
    });
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  Future<void> _open() async {
    if (_request != null) {
      return;
    }
    final unavailable = 'linkedPageUnavailable'.trParams({'page': '${_link.pageNo}'});
    if (!isRouteVisible(_route)) {
      setState(() => _error = unavailable);
      return;
    }
    final request = _request = CancelToken();
    final stopWatching = RouteDepartureObserver.watch(_route, () {
      request.cancel();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(_request, request)) {
          setState(() {
            _request = null;
            _error = unavailable;
          });
        }
      });
    });
    if (_error != null) {
      setState(() => _error = null);
    }
    String message = unavailable;
    try {
      final details = await resolveGalleryImageLink(_link, request);
      if (_argument.readerClosed != null) {
        await _argument.readerClosed;
      }
      if (!mounted || request.isCancelled) {
        return;
      }
      if (details != null && isRouteVisible(_route)) {
        // Replace only this transition. The source route stays in its own navigator.
        _request = null;
        _route.navigator!.pushReplacementNamed(Routes.details, arguments: details);
        return;
      }
    } catch (e, stack) {
      if (!mounted || request.isCancelled) {
        return;
      }
      log.error('Failed to open linked gallery page', e, stack);
      final reason = e is EHSiteException ? e.message : e is DioException ? e.errorMsg : null;
      if (reason != null && reason.isNotEmpty) {
        message += '\n$reason';
      }
    } finally {
      stopWatching();
    }
    setState(() {
      _request = null;
      _error = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    return Scaffold(
      appBar: AppBar(),
      body: error == null
          ? const LoadingStateIndicator(loadingState: LoadingState.loading)
          : Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(error, textAlign: TextAlign.center),
                  TextButton.icon(onPressed: _open, icon: const Icon(Icons.refresh), label: Text('refresh'.tr)),
                ],
              ),
            ),
    );
  }
}

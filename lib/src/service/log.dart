import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../exception/upload_exception.dart';
import 'jh_service.dart';
import '../utils/byte_util.dart';
import '../utils/darwin_file.dart';
import '../utils/file_util.dart';

LogService log = LogService();

class LogService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  String? logDirPath;

  static final _timestamp = DateFormat('yyyy-MM-dd_HH-mm-ss', 'en_US');
  static final _logName = RegExp(r'^(\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d)(?:_(?:error|download))?\.log$');

  late Logger _console;
  late _LogFile _regular, _warnings, _downloads;
  List<_LogFile> _files = const [];
  Future<void>? _starting;
  Future<void>? _clearing;
  Set<Type>? _startupErrors;

  bool get waitingForSettings => _startupErrors != null;

  void beginStartup() => _startupErrors = {};

  void finishStartup() {
    final errors = _startupErrors;
    _startupErrors = null;
    if (errors != null && errors.isNotEmpty && advancedSetting.enableLogging.value) {
      error('Startup error types: ${errors.join(', ')}', null, StackTrace.empty);
    }
  }

  LogPrinter devPrinter = PrettyPrinter(stackTraceBeginIndex: 0, methodCount: 6, levelEmojis: {Level.trace: '✔ '});
  LogPrinter prodPrinterWithBox = PrettyPrinter(stackTraceBeginIndex: 0, methodCount: 6, colors: false, printTime: true, levelEmojis: {Level.trace: '✔ '});
  LogPrinter prodPrinterWithoutBox =
      PrettyPrinter(stackTraceBeginIndex: 0, methodCount: 6, colors: false, noBoxingByDefault: true, levelEmojis: {Level.trace: '✔ '});

  @override
  List<JHLifeCircleBean> get initDependencies => [pathService];

  @override
  Future<void> doInitBean() async {
    PlatformDispatcher.instance.onError = (error, stack) {
      if (error is NotUploadException) {
        return true;
      }

      log.error('Global Error', error, stack);
      return false;
    };

    FlutterError.onError = (FlutterErrorDetails details) {
      if (details.exception is NotUploadException) {
        return;
      }

      log.error('Global Error', details.exception, details.stack);
    };
  }

  @override
  Future<void> doAfterBeanReady() async {}

  void trace(Object msg, [bool withStack = false]) => _log(Level.trace, msg, null, withStack ? null : StackTrace.empty);

  void debug(Object msg, [bool withStack = false]) => _log(Level.debug, msg, null, withStack ? null : StackTrace.empty);

  void info(Object msg, [bool withStack = false]) => _log(Level.info, msg, null, withStack ? null : StackTrace.empty);

  void warning(Object msg, [Object? error, bool withStack = false]) => _log(Level.warning, msg, error, withStack ? null : StackTrace.empty);

  void error(Object msg, [Object? error, StackTrace? stackTrace]) => _log(Level.error, msg, error, stackTrace);

  void download(Object msg) => _log(Level.trace, msg, null, StackTrace.empty, download: true);

  Future<void> _start() async {
    try {
      _console = Logger(printer: devPrinter);
      _regular = _LogFile(this, '', HybridPrinter(prodPrinterWithBox, trace: prodPrinterWithoutBox, debug: prodPrinterWithoutBox, info: prodPrinterWithoutBox));
      _warnings = _LogFile(this, '_error', prodPrinterWithBox);
      _downloads = _LogFile(this, '_download', prodPrinterWithoutBox);
      final files = [_regular, _warnings, _downloads];
      await Future.wait([_console.init, for (final file in files) file.logger.init]);
      _files = files;
    } catch (error) {
      // A failed logger must not trigger its own global error handler.
      debugPrint('Log initialization failed: ${error.runtimeType}');
    }
  }

  void _log(Level level, Object msg, Object? error, StackTrace? stack, {bool download = false, bool allowVerbose = true}) {
    // Never retain messages, exception objects or stacks before the setting is known.
    final errors = _startupErrors;
    if (errors != null) {
      if (level == Level.error && errors.length < 8) {
        errors.add(error is Type ? error : (error ?? msg).runtimeType);
      }
      return;
    }
    final verbose = allowVerbose && advancedSetting.enableVerboseLogging.value;
    if (!advancedSetting.enableLogging.value || (level == Level.trace && !verbose)) {
      return;
    }

    void emit(bool detailed) {
      try {
        _console.log(level, msg, error: error, stackTrace: stack);
        (download ? _downloads : _regular).logger.log(level, msg, error: error, stackTrace: stack);
        if (detailed && level.index >= Level.warning.index) {
          _warnings.logger.log(level, msg, error: error, stackTrace: stack);
        }
      } catch (failure) {
        debugPrint('Log formatting failed: ${failure.runtimeType}');
      }
    }

    // Keep calls on either side of a clear in order. Warm calls need no Future.
    final clearing = _clearing;
    if (clearing != null) {
      clearing.whenComplete(() => _log(level, msg, error, stack, download: download, allowVerbose: verbose)).ignore();
    } else if (_files.isEmpty) {
      _starting ??= _start().whenComplete(() {
        _starting = null;
      });
      _starting!.then((_) {
        final detailed = verbose && advancedSetting.enableVerboseLogging.value;
        if (_files.isNotEmpty && advancedSetting.enableLogging.value && (level != Level.trace || detailed)) {
          emit(detailed);
        }
      }).ignore();
    } else {
      emit(verbose);
    }
  }

  Future<void> uploadError(dynamic throwable, {dynamic stackTrace, Map<String, dynamic>? extraInfos}) async {
    /// sentry is removed
  }

  Directory? _directory({bool create = false}) {
    String root;
    try {
      root = logDirPath ?? path.join(pathService.getVisibleDir().path, 'logs');
    } on MissingPlatformDirectoryException {
      return null;
    }
    if (!path.isAbsolute(root) || root.contains('\x00') || path.split(root).contains('..') || FileUtil.hasLinkedParent(root)) {
      return null;
    }
    root = path.normalize(root);
    // Only expand the standard system aliases. Never resolve an arbitrary
    // replacement link to a writable path between validation and opening.
    if (Platform.isMacOS && (root.startsWith('/var/') || root.startsWith('/tmp/'))) {
      root = '/private$root';
    }
    final dir = Directory(root);
    if (create && FileSystemEntity.typeSync(root, followLinks: false) == FileSystemEntityType.notFound) {
      dir.createSync();
    }
    if (FileSystemEntity.typeSync(root, followLinks: false) != FileSystemEntityType.directory) {
      return null;
    }
    return dir;
  }

  RandomAccessFile _open(String suffix) {
    final directory = _directory(create: true);
    if (directory == null) {
      throw const FileSystemException('Log directory unavailable');
    }
    logDirPath = directory.path;
    final name = '${_timestamp.format(DateTime.now())}$suffix.log';
    final file = File(path.join(directory.path, name));
    if (Platform.isMacOS) {
      return _MacLog.open(file.path);
    }
    final type = FileSystemEntity.typeSync(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      file.createSync(exclusive: true);
    } else if (type != FileSystemEntityType.file) {
      throw FileSystemException('Unexpected log file type', file.path);
    }
    return file.openSync(mode: FileMode.writeOnlyAppend);
  }

  static int? _logSize(File file, int? fd) {
    final name = path.basename(file.path);
    final match = _logName.firstMatch(name);
    if (match == null || _timestamp.tryParseStrict(match[1]!, true) == null) {
      return null;
    }
    if (Platform.isMacOS) {
      return _MacLog.size(fd == null ? file.path : name, fd ?? DarwinFile.currentDirectory);
    }
    if (FileSystemEntity.typeSync(file.path, followLinks: false) != FileSystemEntityType.file) {
      return null;
    }
    final stat = file.statSync();
    return stat.type == FileSystemEntityType.file ? stat.size : null;
  }

  bool isLogFile(File file) => _directory()?.path == file.parent.path && _logSize(file, null) != null;

  // Listing, size and cleanup use the same non-recursive scan. Pin the
  // parent for stat and unlink so a directory replacement cannot redirect them.
  Future<void> _visitLogs(void Function(File file, int size, int? fd) visit) async {
    final dir = _directory();
    if (dir == null) {
      return;
    }
    final fd = Platform.isMacOS ? DarwinFile.openNoFollow(dir.path, DarwinFile.directory) : null;
    try {
      await for (final entry in dir.list(followLinks: false)) {
        if (entry is File) {
          final size = _logSize(entry, fd);
          if (size != null) {
            visit(entry, size, fd);
          }
        }
      }
    } finally {
      if (fd != null) {
        DarwinFile.close(fd);
      }
    }
  }

  Future<void> _flush() async {
    await _clearing;
    await _starting;
    for (final file in _files) {
      await file.writing;
    }
  }

  Future<List<File>> listLogs() async {
    await _flush();
    final files = <File>[];
    await _visitLogs((file, _, __) => files.add(file));
    return files;
  }

  Future<String> getSize() async {
    await _flush();
    int total = 0;
    await _visitLogs((_, size, __) => total += size);
    return byte2String(total.toDouble());
  }

  Future<void> clear() => _clearing ??= _clear().whenComplete(() {
        _clearing = null;
      });

  Future<void> _clear() async {
    await _starting;
    await Future.wait([for (final file in _files) file.close()]);
    await _visitLogs((file, _, fd) {
      if (fd != null) {
        DarwinFile.unlink(fd, path.basename(file.path));
      } else if (!FileUtil.hasLinkedParent(file.path)) {
        file.deleteSync();
      }
    });
  }
}

// Open/create in one no-follow operation and verify the handle, not a second
// lookup of a path that may have changed. Only the duplicate survives the call.
abstract final class _MacLog {
  static final _system = ffi.DynamicLibrary.process();
  static final _open =
      _system.lookupFunction<ffi.Int Function(ffi.Pointer<Utf8>, ffi.Int, ffi.VarArgs<(ffi.Int,)>), int Function(ffi.Pointer<Utf8>, int, int)>('open');
  static final _stat = _system.lookupFunction<ffi.Int Function(ffi.Int, ffi.Pointer<DarwinStat>), int Function(int, ffi.Pointer<DarwinStat>)>(
      ffi.Abi.current() == ffi.Abi.macosX64 ? 'fstat\$INODE64' : 'fstat');

  static bool _regular(DarwinStat stat) => stat.mode & 0xf000 == 0x8000 && stat.links == 1;

  static RandomAccessFile open(String name) => using((arena) {
        // O_NOFOLLOW_ANY | O_CLOEXEC | O_CREAT | O_APPEND | O_NONBLOCK | O_RDWR
        const flags = 0x20000000 | 0x01000000 | 0x200 | 8 | 4 | 2;
        final fd = _open(name.toNativeUtf8(allocator: arena), flags, 0x180);
        if (fd < 0) {
          throw FileSystemException('Cannot open log file', name);
        }
        try {
          final stat = arena<DarwinStat>();
          if (_stat(fd, stat) != 0 || !_regular(stat.ref)) {
            throw FileSystemException('Unsafe log file', name);
          }
          return File('/dev/fd/$fd').openSync(mode: FileMode.append);
        } finally {
          DarwinFile.close(fd);
        }
      });

  static int? size(String name, int fd) => using((arena) {
        final stat = arena<DarwinStat>();
        final result = DarwinFile.statAt(fd, name.toNativeUtf8(allocator: arena), stat, DarwinFile.noFollowAt);
        return result == 0 && _regular(stat.ref) ? stat.ref.size : null;
      });
}

// FileOutput opens its stream asynchronously without exposing open/write
// failures. Keep one verified handle and drain bursts in order instead.
class _LogFile extends LogOutput {
  _LogFile(this.service, this.suffix, LogPrinter printer) {
    logger = Logger(printer: printer, filter: EHLogFilter(), output: this);
  }

  final LogService service;
  final String suffix;
  late final Logger logger;
  final _lines = StringBuffer();
  RandomAccessFile? _file;
  Future<void>? writing;

  @override
  void output(OutputEvent event) {
    final first = _lines.isEmpty;
    _lines
      ..writeAll(event.lines, '\n')
      ..writeln();
    if (first) {
      writing = _writeBatch(writing);
    }
  }

  // A reader can wait for the current batch without waiting for later traffic.
  Future<void> _writeBatch(Future<void>? previous) async {
    await previous;
    final text = _lines.toString();
    _lines.clear();
    try {
      final file = _file ??= service._open(suffix);
      await file.writeString(text);
    } on FileSystemException {
      // Logging failures must not re-enter the global error handler.
      _file?.close().ignore();
      _file = null;
    } finally {
      if (_lines.isEmpty) {
        writing = null;
      }
    }
  }

  Future<void> close() async {
    await writing;
    final file = _file;
    _file = null;
    await file?.close();
  }
}

class EHLogFilter extends ProductionFilter {
  @override
  bool shouldLog(LogEvent event) => super.shouldLog(event) && (event.level != Level.trace || advancedSetting.enableVerboseLogging.value);
}

import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';

/// Simple file-based logging service for Open Android DeX.
///
/// Writes log entries to `open_android_dex.log` in the project root
/// (or current working directory). Helps debug issues without needing
/// to capture terminal output.
class LogService {
  static final LogService _instance = LogService._internal();
  factory LogService() => _instance;
  LogService._internal();

  static const _logFileName = 'open_android_dex.log';
  RandomAccessFile? _logFile;
  final StreamController<String> _logController =
      StreamController<String>.broadcast();
  bool _initialized = false;

  /// Initialize the log file. Call once at app startup.
  Future<void> init() async {
    if (_initialized) return;
    try {
      final dir = Directory.current;
      final logFile = File('${dir.path}/$_logFileName');
      _logFile = await logFile.open(mode: FileMode.writeOnlyAppend);
      _initialized = true;
      await write('_log_start', '=== Open Android DeX log started ===');
    } catch (e) {
      debugPrint('LogService init failed: $e');
    }
  }

  /// Write a log entry with a tag and message.
  /// Async to properly serialize RandomAccessFile writes and avoid
  /// "async operation pending" errors from concurrent writes.
  Future<void> write(String tag, String message) async {
    if (!_initialized) return;
    final timestamp = DateTime.now().toIso8601String();
    final line = '[$timestamp] [$tag] $message\n';
    debugPrint(line.trim());
    try {
      await _logFile?.writeString(line);
      await _logFile?.flush();
    } catch (e) {
      debugPrint('LogService write failed: $e');
    }
    _logController.add(line.trim());
  }

  /// Convenience: info level log (fire-and-forget)
  void i(String tag, String message) => unawaited(write(tag, 'INFO: $message'));

  /// Convenience: warning level log (fire-and-forget)
  void w(String tag, String message) =>
      unawaited(write(tag, 'WARNING: $message'));

  /// Convenience: error level log (fire-and-forget)
  void e(String tag, String message) =>
      unawaited(write(tag, 'ERROR: $message'));

  /// Stream of log entries for UI display (optional).
  Stream<String> get logStream => _logController.stream;

  /// Close the log file. Call on app shutdown.
  Future<void> close() async {
    try {
      await _logFile?.close();
      _logFile = null;
      _initialized = false;
    } catch (_) {}
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'log_service.dart';
import 'platform_adapter.dart';

/// ⚠️ PHONE SAFETY ⚠️
/// This file manages scrcpy streaming sessions via ADB.
/// NEVER add `wm size`, `wm density`, or `settings put global` commands here.
/// Those can permanently alter your phone's display and are unsafe.
/// See RULES.md for the complete phone safety policy.
/// All display control uses scrcpy's built-in --new-display flag only.

enum ScrcpyDisplayMode {
  /// Uses scrcpy 3+ / 5+ new-display to create an isolated Android virtual display.
  /// The phone's primary screen is not woken or disturbed.
  virtualDisplay,

  /// Standard display mirroring targeting Display 0, turning the phone screen off.
  mirrorPrimary,
}

class ResolutionPreset {
  final String id;
  final String label;
  final int? width;
  final int? height;
  final int? dpi;
  final bool isAuto;

  const ResolutionPreset({
    required this.id,
    required this.label,
    this.width,
    this.height,
    this.dpi,
    this.isAuto = false,
  });
}

class ScrcpyStreamSession {
  final String id;
  final String packageName;
  final String serial;
  final ScrcpyDisplayMode mode;
  final String pipePath;
  Process? process;
  bool isRunning;
  int targetWidth;
  int targetHeight;
  int dpi;
  int? displayId;

  ScrcpyStreamSession({
    required this.id,
    required this.packageName,
    required this.serial,
    required this.pipePath,
    this.mode = ScrcpyDisplayMode.virtualDisplay,
    this.process,
    this.isRunning = false,
    this.targetWidth = 720,
    this.targetHeight = 1280,
    this.dpi = 240,
    this.displayId,
  });
}

class ScrcpyStreamService {
  static final ScrcpyStreamService _instance = ScrcpyStreamService._internal();
  factory ScrcpyStreamService() => _instance;
  ScrcpyStreamService._internal();

  static const List<ResolutionPreset> presets = [
    ResolutionPreset(
      id: 'auto',
      label: 'Auto (Fit Window)',
      isAuto: true,
    ),
    ResolutionPreset(
      id: '1080p',
      label: '1080p FHD (1920x1080 @ 240 DPI)',
      width: 1920,
      height: 1080,
      dpi: 240,
    ),
    ResolutionPreset(
      id: '16_10',
      label: '16:10 Widescreen (1920x1200 @ 240 DPI)',
      width: 1920,
      height: 1200,
      dpi: 240,
    ),
    ResolutionPreset(
      id: '720p',
      label: '720p HD (1280x720 @ 160 DPI)',
      width: 1280,
      height: 720,
      dpi: 160,
    ),
    ResolutionPreset(
      id: '900p',
      label: '900p HD+ (1600x900 @ 200 DPI)',
      width: 1600,
      height: 900,
      dpi: 200,
    ),
    ResolutionPreset(
      id: '2k',
      label: '2K QHD (2560x1440 @ 280 DPI)',
      width: 2560,
      height: 1440,
      dpi: 280,
    ),
    ResolutionPreset(
      id: 'tablet',
      label: 'Tablet Widescreen (1280x800 @ 200 DPI)',
      width: 1280,
      height: 800,
      dpi: 200,
    ),
    ResolutionPreset(
      id: 'phone',
      label: 'Phone Portrait (1080x2400 @ 420 DPI)',
      width: 1080,
      height: 2400,
      dpi: 420,
    ),
    ResolutionPreset(
      id: 'custom',
      label: 'Custom Resolution',
    ),
  ];

  ResolutionPreset activePreset = presets[0];
  int? customWidth;
  int? customHeight;
  int? customDpi;
  /// Caps the encoded video stream resolution for lower latency (default 1280).
  /// Set to 0 to disable downscaling and stream at the full virtual display size.
  int maxSize = 1280;
  int maxFps = 60;

  void setResolutionPreset(ResolutionPreset preset,
      {int? customW, int? customH, int? customD}) {
    activePreset = preset;
    if (customW != null) customWidth = customW;
    if (customH != null) customHeight = customH;
    if (customD != null) customDpi = customD;
  }

  void clearCustomResolution() {
    activePreset = presets[0];
    customWidth = null;
    customHeight = null;
    customDpi = null;
  }

  final Map<String, ScrcpyStreamSession> _activeSessions = {};
  final Map<String, Future<ScrcpyStreamSession?>> _inFlightStarts = {};
  static int _nextPort = 27183;

  final _sessionStateController =
      StreamController<ScrcpyStreamSession>.broadcast();
  Stream<ScrcpyStreamSession> get onSessionStateChanged =>
      _sessionStateController.stream;

  ScrcpyStreamSession? getSession(String windowId) => _activeSessions[windowId];

  /// Starts or restarts a streaming session for a window.
  Future<ScrcpyStreamSession?> startSession({
    required String windowId,
    required String packageName,
    required String serial,
    ScrcpyDisplayMode mode = ScrcpyDisplayMode.virtualDisplay,
    int width = 720,
    int height = 1280,
    int dpi = 240,
    int? maxSize,
    int? maxFps,
    String? customPipePath,
  }) async {
    LogService().i(
      'scrcpy',
      'startSession: window=$windowId, app=$packageName, serial=$serial, mode=$mode, ${width}x$height/$dpi',
    );

    // Wait for any existing in-flight start for this window to finish
    while (_inFlightStarts.containsKey(windowId)) {
      await _inFlightStarts[windowId];
    }

    int effectiveWidth = width;
    int effectiveHeight = height;
    int effectiveDpi = dpi;

    if (!activePreset.isAuto) {
      if (activePreset.width != null) {
        effectiveWidth = activePreset.width!;
      } else if (customWidth != null) {
        effectiveWidth = customWidth!;
      }

      if (activePreset.height != null) {
        effectiveHeight = activePreset.height!;
      } else if (customHeight != null) {
        effectiveHeight = customHeight!;
      }

      if (activePreset.dpi != null) {
        effectiveDpi = activePreset.dpi!;
      } else if (customDpi != null) {
        effectiveDpi = customDpi!;
      }
    }

    final future = () async {
      final session = await _doStartSession(
        windowId: windowId,
        packageName: packageName,
        serial: serial,
        mode: mode,
        width: effectiveWidth,
        height: effectiveHeight,
        dpi: effectiveDpi,
        maxSize: maxSize,
        maxFps: maxFps,
        customPipePath: customPipePath,
      );

      // Virtual display is forced for desktop view — no fallback to phone screen mirroring.
      // If virtual display fails, the session simply does not start (app stays off the phone).
      // Shorter verification wait so apps launch faster.
      if (mode == ScrcpyDisplayMode.virtualDisplay &&
          session?.process != null) {
        final quickExit = await Future.any([
          session!.process!.exitCode.then((code) => code != 0 ? code : null),
          Future.delayed(const Duration(milliseconds: 150), () => null),
        ]);
        if (quickExit != null) {
          LogService().e(
            'scrcpy',
            'startSession FAILED: window=$windowId, app=$packageName, exitCode=$quickExit — virtual display failed, no fallback to phone screen',
          );
          session.isRunning = false;
          _activeSessions.remove(windowId);
          cleanupPipe(windowId, session.pipePath);
          return null;
        }

        // Wait for scrcpy to report the virtual display ID.
        // Without it, input events would go to Display 0 (phone) instead of the virtual display.
        await Future.any([
          Future.doWhile(() async {
            await Future.delayed(const Duration(milliseconds: 100));
            return session.displayId == null;
          }).timeout(const Duration(seconds: 3), onTimeout: () => false),
          Future.delayed(const Duration(seconds: 3), () => true),
        ]);
        if (session.displayId == null) {
          LogService().e(
            'scrcpy',
            'startSession FAILED: window=$windowId, app=$packageName — no virtual display ID after 3s timeout, stopping session',
          );
          session.isRunning = false;
          try {
            await PlatformAdapter.killProcess(session.process!);
          } catch (_) {}
          _activeSessions.remove(windowId);
          cleanupPipe(windowId, session.pipePath);
          return null;
        }
      }

      if (session?.isRunning == true) {
        LogService().i(
          'scrcpy',
          'startSession OK: window=$windowId, app=$packageName, displayId=${session!.displayId}, mode=$mode',
        );
      }

      return session;
    }();
    _inFlightStarts[windowId] = future;
    try {
      return await future;
    } finally {
      _inFlightStarts.remove(windowId);
    }
  }

  Future<ScrcpyStreamSession?> _doStartSession({
    required String windowId,
    required String packageName,
    required String serial,
    required ScrcpyDisplayMode mode,
    required int width,
    required int height,
    required int dpi,
    int? maxSize,
    int? maxFps,
    String? customPipePath,
  }) async {
    // 1. Gracefully stop any existing session for this window and wait for port cooldown
    await stopSession(windowId);

    // Ensure desktop landscape resolution for ALL apps.
    // Android apps detect display dimensions and DPI to decide mobile vs desktop UI.
    // Phone portrait (720x1280) triggers mobile layouts. Use desktop landscape (1920x1080 min).
    var evenW = (width & ~1).clamp(1920, 3840);
    var evenH = (height & ~1).clamp(1080, 2160);
    // Force landscape orientation — width must be >= height.
    if (evenW < evenH) {
      final temp = evenW;
      evenW = evenH;
      evenH = temp;
    }

    final safeId = windowId.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final pipePath = customPipePath ??
        PlatformAdapter.getStreamPipePath('${safeId}_$timestamp');

    // 2. Ensure a clean, fresh FIFO pipe or streaming channel if not pre-created
    if (customPipePath == null) {
      await PlatformAdapter.createStreamPipe(pipePath);
    }

    final session = ScrcpyStreamSession(
      id: windowId,
      packageName: packageName,
      serial: serial,
      pipePath: pipePath,
      mode: mode,
      targetWidth: evenW,
      targetHeight: evenH,
      dpi: dpi,
    );

    final portBase = _nextPort;
    _nextPort += 4;
    if (_nextPort > 28000) _nextPort = 27183;

    final effectiveMaxSize = maxSize ?? this.maxSize;
    final effectiveMaxFps = maxFps ?? this.maxFps;

    // Run scrcpy with --no-window so no separate SDL window is opened on Hyprland!
    final args = <String>[
      '-s',
      serial,
      '-p',
      '$portBase:${portBase + 3}',
      '--no-window',
      '--record=$pipePath',
      '--record-format=mkv',
      '-b',
      '8M',
      '--max-fps=$effectiveMaxFps',
      '--stay-awake',
      '--no-audio',
      '--video-buffer=0',
      // scrcpy expects comma-separated key[:type]=value pairs; combining both preserves i-frame-interval.
      '--video-codec-options=i-frame-interval=1,low-latency=1',
      '--start-app=+$packageName',
    ];

    if (effectiveMaxSize > 0) {
      args.add('--max-size=$effectiveMaxSize');
    }

    if (mode == ScrcpyDisplayMode.virtualDisplay) {
      args.add('--new-display=${evenW}x$evenH/$dpi');
      args.add('--no-vd-system-decorations');
      args.add('--no-vd-destroy-content');
    } else {
      args.add('--turn-screen-off');
    }

    // SAFETY: We do NOT modify any phone system settings via ADB.
    // No wm size, wm density, or settings put global commands are ever run.
    // The only display control is scrcpy's built-in --new-display flag,
    // which creates an isolated virtual display without touching the phone's
    // physical screen settings. This prevents accidental damage to your device.

    try {
      debugPrint(
          '[ScrcpyStreamService] Starting headless scrcpy pipe stream (${width}x$height) to $pipePath');
      final proc = await Process.start(
        PlatformAdapter.scrcpyExecutable,
        args,
        environment: PlatformAdapter.scrcpyEnvironment,
      );

      LogService().i(
        'scrcpy',
        'process started: window=$windowId, app=$packageName, args=${args.join(' ')}',
      );

      void handleOutput(String line) {
        final match = RegExp(r'New display:.*\(id=(\d+)\)').firstMatch(line);
        if (match != null) {
          final id = int.tryParse(match.group(1)!);
          if (id != null) {
            session.displayId = id;
            debugPrint(
                '[ScrcpyStreamService] Parsed virtual display id=$id for window $windowId');
            _sessionStateController.add(session);
          }
        }
      }

      proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        debugPrint('[scrcpy stdout] $line');
        handleOutput(line);
      });
      proc.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        debugPrint('[scrcpy stderr] $line');
        handleOutput(line);
      });

      if (mode == ScrcpyDisplayMode.mirrorPrimary) {
        session.displayId = 0;
      }

      session.process = proc;
      session.isRunning = true;
      _activeSessions[windowId] = session;
      _sessionStateController.add(session);

      proc.exitCode.then((code) {
        LogService().i(
          'scrcpy',
          'process exited: window=$windowId, app=$packageName, exitCode=$code',
        );
        session.isRunning = false;
        _activeSessions.remove(windowId);
        _sessionStateController.add(session);
      });

      // Brief delay to allow scrcpy to open the FIFO pipe for writing
      await Future.delayed(const Duration(milliseconds: 300));

      if (session.displayId == null &&
          mode == ScrcpyDisplayMode.virtualDisplay) {
        final fallbackId = await getVirtualDisplayId(serial);
        if (fallbackId != null) {
          session.displayId = fallbackId;
          debugPrint(
              '[ScrcpyStreamService] Fallback resolved virtual display id=$fallbackId for window $windowId');
          _sessionStateController.add(session);
        }
      }

      return session;
    } catch (e) {
      debugPrint('[ScrcpyStreamService] Failed to start scrcpy: $e');
      session.isRunning = false;
      return null;
    }
  }

  /// Stops an active session with graceful process termination and port cooldown.
  Future<void> stopSession(String windowId) async {
    final session = _activeSessions.remove(windowId);
    if (session != null) {
      LogService().i(
        'scrcpy',
        'stopSession: window=$windowId, app=${session.packageName}, serial=${session.serial}',
      );
      final proc = session.process;
      if (proc != null) {
        try {
          await PlatformAdapter.killProcess(proc);
        } catch (e) {
          LogService().e(
            'scrcpy',
            'stopSession: exception killing process for window=$windowId: $e',
          );
        }
      }

      session.isRunning = false;
      _sessionStateController.add(session);

      // Cooldown delay so ADB daemon and Android 16 stack release port bindings
      await Future.delayed(const Duration(milliseconds: 250));
    }
  }

  /// Permanently removes the FIFO pipe file when window is destroyed.
  void cleanupPipe(String windowId, [String? specificPipe]) {
    final safeId = windowId.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
    PlatformAdapter.cleanupStreamPipes(safeId, specificPipe);
  }

  /// Queries ADB for any active scrcpy virtual display ID
  Future<int?> getVirtualDisplayId(String serial) async {
    try {
      final res = await Process.run(PlatformAdapter.adbExecutable,
          ['-s', serial, 'shell', 'dumpsys', 'display']);
      final out = res.stdout as String;
      final matches = RegExp(r'displayId=(\d+)[^,\n]*uniqueId=[^,\n]*scrcpy')
          .allMatches(out);
      if (matches.isNotEmpty) {
        return int.tryParse(matches.last.group(1)!);
      }
    } catch (_) {}
    return null;
  }

  /// Stops all active sessions (e.g. when app closes).
  Future<void> stopAll([String? serial]) async {
    for (final id in _activeSessions.keys.toList()) {
      await stopSession(id);
      cleanupPipe(id);
    }
    // Recovery cleanup for global policy_control only (permitted by RULES.md).
    // No settings put, wm size, or wm density commands are run.
    if (serial != null) {
      try {
        await Process.run(PlatformAdapter.adbExecutable, [
          '-s',
          serial,
          'shell',
          'settings',
          'delete',
          'global',
          'policy_control'
        ]);
      } catch (_) {}
    }
  }
}

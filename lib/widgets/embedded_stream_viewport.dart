import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/dex_window.dart';
import '../services/adb_service.dart';
import '../services/log_service.dart';
import '../services/platform_adapter.dart';
import '../services/scrcpy_stream_service.dart';
import '../services/texture_stream_channel.dart';
import '../services/touch_input_service.dart';
import 'app_icon_widget.dart';

/// Embedded viewport widget that renders the live interactive screen area
/// for an Android application inside a resizable desktop window.
class EmbeddedStreamViewport extends StatefulWidget {
  final DexWindow window;
  final Size desktopSize;

  const EmbeddedStreamViewport({
    super.key,
    required this.window,
    required this.desktopSize,
  });

  @override
  State<EmbeddedStreamViewport> createState() => _EmbeddedStreamViewportState();
}

class _EmbeddedStreamViewportState extends State<EmbeddedStreamViewport> {
  final _touchInput = TouchInputService();
  final _streamService = ScrcpyStreamService();
  final _adb = AdbService();
  final _focusNode = FocusNode();

  ScrcpyDisplayMode _currentMode = ScrcpyDisplayMode.virtualDisplay;
  bool _isStreaming = false;
  bool _isAdapting = false;
  static const bool _preserveAspect = true;
  double _streamAspect = 16 / 10;
  String _statusMessage = 'Connecting stream...';
  int? _textureId;

  /// Input is gated to prevent touch/scroll events from going to the phone's
  /// Display 0 before the virtual display ID is confirmed.
  ///
  /// Once scrcpy reports a virtual display ID, all input is routed there.
  /// Before that, input is still allowed (without -d flag) so the mouse
  /// doesn't feel unresponsive during startup.
  bool get _isInputReady {
    if (_adb.isDemoMode) return true;
    final session = _streamService.getSession(widget.window.id);
    if (session == null) return false;
    if (!session.isRunning) return false;
    // Allow input even if displayId is pending — touch_input_service handles
    // null displayId by omitting the -d flag (sends to default display).
    return true;
  }

  Timer? _resizeDebounceTimer;
  double? _lastAdaptedWidth;
  double? _lastAdaptedHeight;

  /// Track the Flutter window dimensions (not scrcpy target) to avoid
  /// restarting scrcpy on every widget rebuild. Only restart on maximize/
  /// restore or significant user-initiated resize.
  double? _lastWindowWidth;
  double? _lastWindowHeight;

  StreamSubscription? _sessionSub;
  StreamSubscription? _deviceSub;

  @override
  void initState() {
    super.initState();
    _lastWindowWidth = widget.window.width;
    _lastWindowHeight = widget.window.height;
    _startStream();

    _deviceSub = _adb.onDeviceStateChanged.listen((connected) {
      if (connected && !_isStreaming && mounted) {
        _startStream();
      }
    });

    _sessionSub = _streamService.onSessionStateChanged.listen((session) {
      if (session.id == widget.window.id && mounted) {
        setState(() {
          _isStreaming = session.isRunning;
          _statusMessage = session.isRunning
              ? (_currentMode == ScrcpyDisplayMode.virtualDisplay
                  ? 'Virtual Display Active'
                  : 'Phone Screen Mirrored (Off)')
              : 'Stream Disconnected';
        });
      }
    });
  }

  @override
  void didUpdateWidget(covariant EmbeddedStreamViewport oldWidget) {
    super.didUpdateWidget(oldWidget);

    final widthDiff =
        (widget.window.width - (_lastWindowWidth ?? widget.window.width)).abs();
    final heightDiff =
        (widget.window.height - (_lastWindowHeight ?? widget.window.height))
            .abs();
    final maximizeChanged =
        widget.window.isMaximized != oldWidget.window.isMaximized;

    if (maximizeChanged || widthDiff > 50 || heightDiff > 50) {
      // Only restart stream on maximize/restore or significant user resize.
      // The video scales smoothly during normal drag — no scrcpy restart needed.
      _lastWindowWidth = widget.window.width;
      _lastWindowHeight = widget.window.height;
      LogService().i(
        'viewport',
        'didUpdateWidget: wDiff=${widthDiff.toInt()}, hDiff=${heightDiff.toInt()}, maximized=$maximizeChanged -> restarting stream',
      );
      _resizeDebounceTimer?.cancel();
      _resizeDebounceTimer = Timer(const Duration(milliseconds: 400), () {
        if (mounted) {
          _startStream();
        }
      });
    }
  }

  @override
  void dispose() {
    _resizeDebounceTimer?.cancel();
    _sessionSub?.cancel();
    _deviceSub?.cancel();
    _focusNode.dispose();
    if (_textureId != null) {
      TextureStreamChannel.stopStream(_textureId!);
    }
    _streamService.stopSession(widget.window.id);
    _streamService.cleanupPipe(widget.window.id);
    super.dispose();
  }

  Future<void> _startStream() async {
    if (_isAdapting) return;
    _isAdapting = true;
    if (mounted) setState(() {});

    LogService().i(
      'viewport',
      '_startStream: window=${widget.window.id}, app=${widget.window.app.packageName}, w=${widget.window.width.toInt()}, h=${widget.window.height.toInt()}, mode=$_currentMode',
    );

    try {
      if (_adb.isDemoMode) {
        if (mounted) {
          setState(() {
            _isStreaming = true;
            _statusMessage = 'Demo Simulation Active';
            _isAdapting = false;
          });
        }
        return;
      }

      final serial = _adb.selectedDeviceSerial;
      if (serial == null) {
        if (mounted) {
          setState(() {
            _isStreaming = false;
            _statusMessage = 'No ADB device connected';
            _isAdapting = false;
          });
        }
        return;
      }

      if (mounted) {
        setState(() {
          _statusMessage = 'Adapting resolution...';
        });
      }

      // Enforce desktop landscape minimum so apps always render desktop UI,
      // even when the window is small. The video scales to fit the window,
      // but the virtual display stays desktop-sized (1920x1080 minimum).
      // Chrome/Firefox check display dimensions to decide mobile vs desktop UI.
      int targetW = (widget.window.width.toInt() & ~1).clamp(1920, 3840);
      int targetH = ((widget.window.height - 36).toInt() & ~1).clamp(1080, 2160);
      // Force landscape orientation — width must be >= height.
      if (targetW < targetH) {
        final temp = targetW;
        targetW = targetH;
        targetH = temp;
      }
      int dpi = 240;

      final preset = _streamService.activePreset;
      if (!preset.isAuto) {
        if (preset.width != null) {
          targetW = preset.width!;
        } else if (_streamService.customWidth != null) {
          targetW = _streamService.customWidth!;
        }

        if (preset.height != null) {
          targetH = preset.height!;
        } else if (_streamService.customHeight != null) {
          targetH = _streamService.customHeight!;
        }

        if (preset.dpi != null) {
          dpi = preset.dpi!;
        } else if (_streamService.customDpi != null) {
          dpi = _streamService.customDpi!;
        }
      }

      _streamAspect = targetW / targetH;

      final oldTexId = _textureId;

      // 1. Prepare streaming pipe and register native texture listener FIRST
      // This ensures named pipe / socket is listening before scrcpy attempts to connect
      final safeId = widget.window.id.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final pipePath =
          PlatformAdapter.getStreamPipePath('${safeId}_$timestamp');
      await PlatformAdapter.createStreamPipe(pipePath);

      final texId = await TextureStreamChannel.startStream(
        path: pipePath,
        width: targetW,
        height: targetH,
      );

      // Force virtual display for ALL apps — desktop view only, never phone screen.
      // Android 10–13: --new-display is not supported, but we still attempt virtualDisplay
      // so apps never open on the phone's physical Display 0.
      _currentMode = ScrcpyDisplayMode.virtualDisplay;

      // 2. Start headless scrcpy session connecting directly to the listening stream
      final session = await _streamService.startSession(
        windowId: widget.window.id,
        packageName: widget.window.app.packageName,
        serial: serial,
        mode: _currentMode,
        width: targetW,
        height: targetH,
        dpi: dpi,
        customPipePath: pipePath,
      );

      if (mounted) {
        _lastWindowWidth = widget.window.width;
        _lastWindowHeight = widget.window.height;
        setState(() {
          if (session?.isRunning ?? false) {
            _textureId = texId;
          } else {
            _textureId ??= texId;
          }
          _isStreaming = session?.isRunning ?? false;
          _statusMessage = _isStreaming
              ? (_currentMode == ScrcpyDisplayMode.virtualDisplay
                  ? 'Virtual Display Active'
                  : 'Phone Screen Mirrored')
              : 'Connecting stream...';
        });
      }

      // 3. Safely stop old texture stream after Flutter widget has adopted new textureId
      if (oldTexId != null &&
          oldTexId != texId &&
          (session?.isRunning ?? false)) {
        TextureStreamChannel.stopStream(oldTexId);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isAdapting = false;
        });
      }
    }
  }

  Offset _mapLocalToVideo(Offset local, BoxConstraints constraints) {
    if (!_preserveAspect) {
      return local;
    }

    final boxW = constraints.maxWidth;
    final boxH = constraints.maxHeight;
    final boxAspect = boxW / boxH;

    double renderW, renderH, padX, padY;
    if (boxAspect > _streamAspect) {
      renderH = boxH;
      renderW = renderH * _streamAspect;
      padX = (boxW - renderW) / 2;
      padY = 0;
    } else {
      renderW = boxW;
      renderH = renderW / _streamAspect;
      padX = 0;
      padY = (boxH - renderH) / 2;
    }

    final clampedX = (local.dx - padX).clamp(0.0, renderW);
    final clampedY = (local.dy - padY).clamp(0.0, renderH);

    final normX = renderW > 0 ? (clampedX / renderW) : 0.0;
    final normY = renderH > 0 ? (clampedY / renderH) : 0.0;

    final targetW = constraints.maxWidth;
    final targetH = constraints.maxHeight;

    return Offset(normX * targetW, normY * targetH);
  }

  void _onPointerDown(PointerDownEvent e, BoxConstraints constraints) {
    _focusNode.requestFocus();
    final mapped = _mapLocalToVideo(e.localPosition, constraints);
    if (_adb.isDemoMode) return;
    _touchInput.onPointerDown(
      pointerId: e.pointer,
      localX: mapped.dx,
      localY: mapped.dy,
    );
  }

  void _onPointerMove(PointerMoveEvent e, BoxConstraints constraints) {
    if (_adb.isDemoMode) return;
    if (!_isInputReady) return;
    final mapped = _mapLocalToVideo(e.localPosition, constraints);
    final session = _streamService.getSession(widget.window.id);
    final devW = session?.targetWidth ?? widget.window.width.toInt();
    final devH = session?.targetHeight ?? widget.window.height.toInt();
    final serial = session?.serial ?? _adb.selectedDeviceSerial;
    _touchInput.onPointerMove(
      pointerId: e.pointer,
      serial: serial,
      displayId: session?.displayId,
      currentX: mapped.dx,
      currentY: mapped.dy,
      viewportWidth: constraints.maxWidth,
      viewportHeight: constraints.maxHeight,
      deviceWidth: devW,
      deviceHeight: devH,
    );
  }

  void _onPointerUp(PointerUpEvent e, BoxConstraints constraints) {
    if (_adb.isDemoMode) return;
    if (!_isInputReady) return;
    final mapped = _mapLocalToVideo(e.localPosition, constraints);
    final session = _streamService.getSession(widget.window.id);
    final devW = session?.targetWidth ?? widget.window.width.toInt();
    final devH = session?.targetHeight ?? widget.window.height.toInt();
    final serial = session?.serial ?? _adb.selectedDeviceSerial;
    _touchInput.onPointerUp(
      pointerId: e.pointer,
      serial: serial,
      displayId: session?.displayId,
      endX: mapped.dx,
      endY: mapped.dy,
      viewportWidth: constraints.maxWidth,
      viewportHeight: constraints.maxHeight,
      deviceWidth: devW,
      deviceHeight: devH,
    );
  }

  void _onPointerCancel(PointerCancelEvent e, BoxConstraints constraints) {
    if (_adb.isDemoMode) return;
    _touchInput.onPointerCancel(pointerId: e.pointer);
  }

  void _onPointerPanZoomStart(
      PointerPanZoomStartEvent e, BoxConstraints constraints) {
    _focusNode.requestFocus();
    if (_adb.isDemoMode) return;
    if (!_isInputReady) return;
    final mapped = _mapLocalToVideo(e.localPosition, constraints);
    final session = _streamService.getSession(widget.window.id);
    final devW = session?.targetWidth ?? widget.window.width.toInt();
    final devH = session?.targetHeight ?? widget.window.height.toInt();
    final serial = session?.serial ?? _adb.selectedDeviceSerial;
    _touchInput.onPointerPanZoomStart(
      serial: serial,
      displayId: session?.displayId,
      localX: mapped.dx,
      localY: mapped.dy,
      viewportWidth: constraints.maxWidth,
      viewportHeight: constraints.maxHeight,
      deviceWidth: devW,
      deviceHeight: devH,
    );
  }

  void _onPointerPanZoomUpdate(
      PointerPanZoomUpdateEvent e, BoxConstraints constraints) {
    if (_adb.isDemoMode) return;
    if (!_isInputReady) return;
    final mapped = _mapLocalToVideo(e.localPosition, constraints);
    final session = _streamService.getSession(widget.window.id);
    final devW = session?.targetWidth ?? widget.window.width.toInt();
    final devH = session?.targetHeight ?? widget.window.height.toInt();
    final serial = session?.serial ?? _adb.selectedDeviceSerial;
    _touchInput.onPointerPanZoomUpdate(
      serial: serial,
      displayId: session?.displayId,
      panDelta: e.panDelta,
      localX: mapped.dx,
      localY: mapped.dy,
      viewportWidth: constraints.maxWidth,
      viewportHeight: constraints.maxHeight,
      deviceWidth: devW,
      deviceHeight: devH,
    );
  }

  void _onPointerPanZoomEnd(
      PointerPanZoomEndEvent e, BoxConstraints constraints) {
    if (_adb.isDemoMode) return;
    if (!_isInputReady) return;
    final session = _streamService.getSession(widget.window.id);
    final devW = session?.targetWidth ?? widget.window.width.toInt();
    final devH = session?.targetHeight ?? widget.window.height.toInt();
    final serial = session?.serial ?? _adb.selectedDeviceSerial;
    _touchInput.onPointerPanZoomEnd(
      serial: serial,
      displayId: session?.displayId,
      viewportWidth: constraints.maxWidth,
      viewportHeight: constraints.maxHeight,
      deviceWidth: devW,
      deviceHeight: devH,
    );
  }

  void _onPointerSignal(PointerSignalEvent e, BoxConstraints constraints) {
    if (e is PointerScrollEvent) {
      if (!_isInputReady) return;
      final mapped = _mapLocalToVideo(e.localPosition, constraints);
      final session = _streamService.getSession(widget.window.id);
      final devW = session?.targetWidth ?? widget.window.width.toInt();
      final devH = session?.targetHeight ?? widget.window.height.toInt();
      final serial = session?.serial ?? _adb.selectedDeviceSerial;
      _touchInput.sendScroll(
        serial: serial,
        displayId: session?.displayId,
        scrollDeltaX: e.scrollDelta.dx,
        scrollDeltaY: e.scrollDelta.dy,
        localX: mapped.dx,
        localY: mapped.dy,
        viewportWidth: constraints.maxWidth,
        viewportHeight: constraints.maxHeight,
        deviceWidth: devW,
        deviceHeight: devH,
      );
    }
  }

  KeyEventResult _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    if (_adb.isDemoMode) {
      return KeyEventResult.handled;
    }

    final serial = _adb.selectedDeviceSerial;
    if (serial == null) return KeyEventResult.ignored;

    final session = _streamService.getSession(widget.window.id);
    final displayId = session?.displayId;

    final key = event.logicalKey;

    // Check functional and navigation keys
    int? keyCode;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      keyCode = 66; // KEYCODE_ENTER
    } else if (key == LogicalKeyboardKey.backspace) {
      keyCode = 67; // KEYCODE_DEL
    } else if (key == LogicalKeyboardKey.delete) {
      keyCode = 112; // KEYCODE_FORWARD_DEL
    } else if (key == LogicalKeyboardKey.tab) {
      keyCode = 61; // KEYCODE_TAB
    } else if (key == LogicalKeyboardKey.space) {
      keyCode = 62; // KEYCODE_SPACE
    } else if (key == LogicalKeyboardKey.escape) {
      keyCode = 111; // KEYCODE_ESCAPE
    } else if (key == LogicalKeyboardKey.arrowUp) {
      keyCode = 19; // KEYCODE_DPAD_UP
    } else if (key == LogicalKeyboardKey.arrowDown) {
      keyCode = 20; // KEYCODE_DPAD_DOWN
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      keyCode = 21; // KEYCODE_DPAD_LEFT
    } else if (key == LogicalKeyboardKey.arrowRight) {
      keyCode = 22; // KEYCODE_DPAD_RIGHT
    } else if (key == LogicalKeyboardKey.pageUp) {
      keyCode = 92; // KEYCODE_PAGE_UP
    } else if (key == LogicalKeyboardKey.pageDown) {
      keyCode = 93; // KEYCODE_PAGE_DOWN
    } else if (key == LogicalKeyboardKey.home) {
      keyCode = 122; // KEYCODE_MOVE_HOME
    } else if (key == LogicalKeyboardKey.end) {
      keyCode = 123; // KEYCODE_MOVE_END
    }

    if (keyCode != null) {
      _touchInput.sendKeyEvent(serial, keyCode, displayId: displayId);
      return KeyEventResult.handled;
    }

    // Direct printable character input
    if (event.character != null && event.character!.isNotEmpty) {
      _touchInput.sendText(serial, event.character!, displayId: displayId);
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  Widget _buildCroppedTexture() {
    return Texture(textureId: _textureId!);
  }

  @override
  Widget build(BuildContext context) {
    final win = widget.window;

    return Container(
      color: const Color(0xFF090D14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return Focus(
            focusNode: _focusNode,
            autofocus: true,
            onKeyEvent: (node, event) => _handleKeyEvent(event),
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) => _onPointerDown(e, constraints),
              onPointerMove: (e) => _onPointerMove(e, constraints),
              onPointerUp: (e) => _onPointerUp(e, constraints),
              onPointerCancel: (e) => _onPointerCancel(e, constraints),
              onPointerSignal: (e) => _onPointerSignal(e, constraints),
              onPointerPanZoomStart: (e) =>
                  _onPointerPanZoomStart(e, constraints),
              onPointerPanZoomUpdate: (e) =>
                  _onPointerPanZoomUpdate(e, constraints),
              onPointerPanZoomEnd: (e) => _onPointerPanZoomEnd(e, constraints),
              child: Stack(
                children: [
                  // Viewport Canvas: Clean Cropped Live Texture or Connecting Indicator
                  if (_textureId != null)
                    Positioned.fill(
                      child: win.isMaximized
                          ? // When maximized, fill entire window without aspect ratio
                            // constraint to eliminate black bars on sides
                            _buildCroppedTexture()
                          : Center(
                              child: _preserveAspect
                                  ? AspectRatio(
                                      aspectRatio: _streamAspect,
                                      child: _buildCroppedTexture(),
                                    )
                                  : _buildCroppedTexture(),
                            ),
                    )
                  else
                    Container(
                      width: double.infinity,
                      height: double.infinity,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            const Color(0xFF0F172A),
                            win.app.gradientColors.first.withOpacity(0.15),
                            const Color(0xFF080C14),
                          ],
                        ),
                      ),
                      child: Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            AppIconWidget(
                              app: win.app,
                              size: 72,
                              borderRadius: 18,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              win.app.name,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: _isStreaming
                                        ? const Color(0xFF10B981)
                                        : const Color(0xFFEF4444),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  _statusMessage,
                                  style: TextStyle(
                                    color: _isStreaming
                                        ? const Color(0xFF6EE7B7)
                                        : const Color(0xFF94A3B8),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Connecting live screen engine...',
                              style: TextStyle(
                                color: Colors.white.withOpacity(0.4),
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

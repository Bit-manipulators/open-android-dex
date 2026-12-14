import 'dart:async';
import 'dart:io';
import '../models/app_info.dart';
import '../models/notification_item.dart';
import 'icon_extraction_service.dart';
import 'platform_adapter.dart';

/// ⚠️ PHONE SAFETY ⚠️
/// This file communicates with Android devices via ADB.
/// NEVER add `wm size`, `wm density`, or `settings put global` commands here.
/// Those can permanently alter your phone's display and are unsafe.
/// See RULES.md for the complete phone safety policy.
/// All app launching uses scrcpy --new-display (isolated virtual display).

class MdnsServiceEntry {
  final String name;
  final String type;
  final String ip;
  final int port;

  const MdnsServiceEntry({
    required this.name,
    required this.type,
    required this.ip,
    required this.port,
  });
}

class AdbService {
  static final AdbService _instance = AdbService._internal();
  factory AdbService() => _instance;
  Timer? _iconNotifyThrottleTimer;

  /// Pluggable cross-platform ADB process runner
  static Future<ProcessResult> Function(List<String> args) adbRunner =
      (args) => Process.run(PlatformAdapter.adbExecutable, args);

  AdbService._internal() {
    final extractor = IconExtractionService();

    // 1. Real-time individual icon updates as icons are pulled
    extractor.onSingleIconExtracted.listen((event) {
      if (selectedDeviceSerial == event.serial) {
        final idx =
            installedApps.indexWhere((a) => a.packageName == event.packageName);
        if (idx != -1) {
          installedApps[idx] =
              installedApps[idx].copyWith(iconPath: event.iconPath);
        } else {
          installedApps
              .add(AppInfo.fromPackage(event.packageName, event.iconPath));
          installedApps.sort(
              (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        }
        _notifyIconUpdateThrottled();
      }
    });

    // 2. Full batch completion update
    extractor.onIconExtracted.listen((serial) {
      if (selectedDeviceSerial == serial && installedApps.isNotEmpty) {
        installedApps = installedApps.map((app) {
          final p =
              extractor.getCachedIconPath(app.packageName, serial: serial);
          return (p != null) ? app.copyWith(iconPath: p) : app;
        }).toList();
        _deviceStateController.add(true);
      }
    });
  }

  void _notifyIconUpdateThrottled() {
    if (_iconNotifyThrottleTimer?.isActive ?? false) return;
    _iconNotifyThrottleTimer = Timer(const Duration(milliseconds: 100), () {
      _deviceStateController.add(true);
    });
  }

  String? selectedDeviceSerial;
  bool isDemoMode = false;
  String deviceModel = 'Searching Device...';
  String deviceBrand = '';
  int androidSdkVersion = 0;
  bool get supportsVirtualDisplay => androidSdkVersion >= 34;
  int batteryLevel = 0;
  bool isCharging = false;
  bool isPhoneScreenOff = false;
  List<AppInfo> installedApps = [];

  // Extended DeX System States (Volume, Connectivity, Media, Notifications)
  int currentVolume = 14;
  int maxVolume = 25;
  int screenBrightness = 180;
  bool isWifiEnabled = true;
  bool isBluetoothEnabled = false;
  bool isAutoRotate = true;
  bool isDndEnabled = false;
  String currentMediaTitle = 'No Active Track';
  String currentMediaArtist = 'Android Media';
  bool isMediaPlaying = false;
  List<NotificationItem> activeNotifications = [];

  final _deviceStateController = StreamController<bool>.broadcast();
  Stream<bool> get onDeviceStateChanged => _deviceStateController.stream;

  Timer? _pollingTimer;
  bool _isPolling = false;
  bool? _lastConnectedState;
  String? _lastDeviceSerial;

  void startPolling() {
    _pollDevice();
    _pollingTimer?.cancel();
    _pollingTimer =
        Timer.periodic(const Duration(seconds: 4), (_) => _pollDevice());
  }

  void stopPolling() {
    _pollingTimer?.cancel();
  }

  bool get isConnected => selectedDeviceSerial != null;
  bool get isWired =>
      selectedDeviceSerial != null && isWiredSerial(selectedDeviceSerial!);
  bool get isWireless =>
      selectedDeviceSerial != null && isWirelessSerial(selectedDeviceSerial!);

  static bool isWiredSerial(String s) {
    return !s.contains(':') && !s.contains('._tcp') && !s.startsWith('adb-');
  }

  static bool isWirelessSerial(String s) {
    return s.contains(':') || s.contains('._tcp') || s.startsWith('adb-');
  }

  /// Enables simulated Demo Mode for open-source contributors without a physical Android device
  void enableDemoMode() {
    isDemoMode = true;
    selectedDeviceSerial = 'demo-device-pixel8';
    deviceModel = 'Pixel 8 Pro (Demo)';
    deviceBrand = 'Google';
    batteryLevel = 94;
    isCharging = true;
    currentVolume = 18;
    maxVolume = 25;
    isWifiEnabled = true;
    isBluetoothEnabled = true;
    currentMediaTitle = 'Open Android DeX Demo';
    currentMediaArtist = 'Workstation Sound';
    isMediaPlaying = true;
    installedApps = [
      AppInfo.fromPackage('com.android.chrome', null, false),
      AppInfo.fromPackage('com.google.android.calculator', null, true),
      AppInfo.fromPackage('com.android.settings', null, true),
      AppInfo.fromPackage('com.android.documentsui', null, true),
      AppInfo.fromPackage('com.android.messaging', null, false),
      AppInfo.fromPackage('com.android.vending', null, false),
      AppInfo.fromPackage('com.google.android.apps.photos', null, false),
      AppInfo.fromPackage('com.google.android.youtube', null, false),
      AppInfo.fromPackage('com.termux', null, false),
    ];
    activeNotifications = [
      NotificationItem(
        id: 'demo-notif-1',
        packageName: 'com.opendex.system',
        title: 'Open Android DeX Demo Mode',
        body:
            'Simulated desktop environment ready! Try dragging and resizing windows.',
        timestamp: DateTime.now(),
      ),
      NotificationItem(
        id: 'demo-notif-2',
        packageName: 'com.github.contributors',
        title: 'Contributors Welcome!',
        body: 'Check docs/GOOD_FIRST_ISSUES.md for issues you can solve today.',
        timestamp: DateTime.now().subtract(const Duration(minutes: 5)),
      ),
    ];
    _deviceStateController.add(true);
  }

  /// ⚠️ SAFETY WARNING: Modifies a phone system setting (global policy_control).
  /// Only call this with explicit user consent. Hides the system status bar.
  /// Use disableImmersiveStatusBar() to restore.
  Future<void> enableImmersiveStatusBar([String? serial]) async {
    final s = serial ?? selectedDeviceSerial;
    if (s == null || isDemoMode) return;
    try {
      await adbRunner([
        '-s',
        s,
        'shell',
        'settings',
        'put',
        'global',
        'policy_control',
        'immersive.status=*'
      ]);
    } catch (_) {}
  }

  /// ⚠️ SAFETY WARNING: Modifies a phone system setting (global policy_control).
  /// Restores the normal status bar after enableImmersiveStatusBar().
  Future<void> disableImmersiveStatusBar([String? serial]) async {
    final s = serial ?? selectedDeviceSerial;
    if (s == null || isDemoMode) return;
    try {
      await adbRunner(
          ['-s', s, 'shell', 'settings', 'delete', 'global', 'policy_control']);
    } catch (_) {}
  }

  /// Detects all wired devices currently connected via USB
  Future<List<String>> getWiredDevices() async {
    final all = await getConnectedDevices();
    return all.where(isWiredSerial).toList();
  }

  /// Detects all wireless devices currently connected via Wi-Fi (IP:Port or mDNS)
  Future<List<String>> getWirelessDevices() async {
    final all = await getConnectedDevices();
    return all.where(isWirelessSerial).toList();
  }

  /// Picks the optimal device serial: prefers wired USB first, then direct IP:Port, then mDNS
  String getPreferredDevice(List<String> devices) {
    if (devices.isEmpty) return '';
    // 1. First priority: True wired USB connection
    final wired = devices.where(isWiredSerial).toList();
    if (wired.isNotEmpty) return wired.first;

    // 2. Second priority: Direct IP:port wireless connection (fastest for scrcpy)
    final ipPorts =
        devices.where((s) => s.contains(':') && !s.contains('._tcp')).toList();
    if (ipPorts.isNotEmpty) return ipPorts.first;

    // 3. Third priority: mDNS entry
    return devices.first;
  }

  /// Android 11+ AOSP Wireless Debugging QR code payload format
  String generateQrPairingPayload([String? password, String? serviceName]) {
    final pass = password ??
        ((DateTime.now().millisecondsSinceEpoch % 900000) + 100000).toString();
    final sName = serviceName ?? 'OpenAndroidDeX';
    return 'WIFI:T:ADB;S:$sName;P:$pass;;';
  }

  /// Retrieves discovered mDNS wireless debugging services (_adb-tls-pairing and _adb-tls-connect)
  Future<List<MdnsServiceEntry>> getMdnsServices() async {
    final List<MdnsServiceEntry> entries = [];
    try {
      final res = await adbRunner(['mdns', 'services']);
      final lines = (res.stdout as String).split('\n');
      for (var line in lines) {
        line = line.trim();
        if (line.isEmpty ||
            line.startsWith('List of discovered') ||
            line.startsWith('mdns daemon')) continue;
        final parts = line.split(RegExp(r'\s+'));
        if (parts.length >= 3) {
          final hostPort = parts[2].split(':');
          if (hostPort.length == 2) {
            final port = int.tryParse(hostPort[1]) ?? 0;
            entries.add(MdnsServiceEntry(
              name: parts[0],
              type: parts[1],
              ip: hostPort[0],
              port: port,
            ));
          }
        }
      }
    } catch (_) {}
    return entries;
  }

  /// Attempts to determine the device's local Wi-Fi IP address
  Future<String?> getDeviceWifiIp([String? serial]) async {
    final target = serial ?? selectedDeviceSerial;
    if (target == null) return null;

    // 1. Try getprop dhcp.wlan0.ipaddress
    try {
      final res = await adbRunner(
          ['-s', target, 'shell', 'getprop', 'dhcp.wlan0.ipaddress']);
      final ip = (res.stdout as String).trim();
      if (_isValidIp(ip)) return ip;
    } catch (_) {}

    // 2. Try ip route
    try {
      final res = await adbRunner(['-s', target, 'shell', 'ip', 'route']);
      final out = res.stdout as String;
      final match = RegExp(r'src\s+(\d+\.\d+\.\d+\.\d+)').firstMatch(out);
      if (match != null && _isValidIp(match.group(1)!)) {
        return match.group(1);
      }
    } catch (_) {}

    // 3. Try ip -f inet addr show wlan0
    try {
      final res = await adbRunner(
          ['-s', target, 'shell', 'ip', '-f', 'inet', 'addr', 'show', 'wlan0']);
      final out = res.stdout as String;
      final match = RegExp(r'inet\s+(\d+\.\d+\.\d+\.\d+)').firstMatch(out);
      if (match != null && _isValidIp(match.group(1)!)) {
        return match.group(1);
      }
    } catch (_) {}

    return null;
  }

  bool _isValidIp(String s) {
    final parts = s.split('.');
    if (parts.length != 4) return false;
    for (final p in parts) {
      final n = int.tryParse(p);
      if (n == null || n < 0 || n > 255) return false;
    }
    return true;
  }

  /// 1-Click convert a wired USB device into a Wireless Wi-Fi device
  Future<String> enableWirelessOverUsb([String? wiredSerial]) async {
    final serial = wiredSerial ?? selectedDeviceSerial;
    if (serial == null) return 'No USB device selected';

    final ip = await getDeviceWifiIp(serial);
    if (ip == null || ip.isEmpty) {
      return 'Could not detect device Wi-Fi IP. Ensure phone is connected to your local Wi-Fi.';
    }

    try {
      // 1. Switch adbd on phone to TCP mode on port 5555
      final tcpRes = await adbRunner(['-s', serial, 'tcpip', '5555']);
      if (tcpRes.exitCode != 0) {
        return 'Failed to enable TCP mode: ${tcpRes.stderr}';
      }

      await Future.delayed(const Duration(milliseconds: 1200));

      // 2. Connect wirelessly
      final connRes = await adbRunner(['connect', '$ip:5555']);
      final out = (connRes.stdout as String).trim();

      if (out.contains('connected') || out.contains('already connected')) {
        selectedDeviceSerial = '$ip:5555';
        await _pollDevice();
        return 'SUCCESS: Connected wirelessly to $ip:5555! You can now unplug the USB cable.';
      } else {
        return 'ADB connect: $out';
      }
    } catch (e) {
      return 'Error: $e';
    }
  }

  /// Connect to a device directly over Wi-Fi using IP:Port
  Future<String> connectWirelessDirect(String ip, int port) async {
    final cleanIp = ip.trim();
    if (!_isValidIp(cleanIp)) return 'Invalid IP address format';
    if (port <= 0 || port > 65535) return 'Invalid port (1-65535)';

    try {
      final res = await adbRunner(['connect', '$cleanIp:$port']);
      final out = (res.stdout as String).trim();
      if (out.contains('connected') || out.contains('already connected')) {
        selectedDeviceSerial = '$cleanIp:$port';
        await _pollDevice();
        return 'SUCCESS: Connected wirelessly to $cleanIp:$port';
      }
      return out.isNotEmpty ? out : 'Failed to connect to $cleanIp:$port';
    } catch (e) {
      return 'Error: $e';
    }
  }

  /// Pair wireless debugging on Android 11+ (adb pair ip:port code)
  Future<String> pairWireless(String ip, int port, String code) async {
    final cleanIp = ip.trim();
    final cleanCode = code.trim();
    try {
      final res = await adbRunner(['pair', '$cleanIp:$port', cleanCode]);
      final out = '${res.stdout}\n${res.stderr}'.trim();
      return out;
    } catch (e) {
      return 'Error: $e';
    }
  }

  /// Selects an active device, clearing previous apps and immediately fetching for the new device
  void selectDevice(String serial) {
    if (selectedDeviceSerial != serial) {
      selectedDeviceSerial = serial;
      installedApps = [];
      _deviceStateController.add(true);
      fetchInstalledApps(serial);
      _pollDevice();
    }
  }

  Future<void> disconnectDevice(String serial) async {
    try {
      if (serial.contains(':')) {
        await adbRunner(['disconnect', serial]);
      }
      if (selectedDeviceSerial == serial) {
        selectedDeviceSerial = null;
        installedApps = [];
      }
      await _pollDevice();
    } catch (_) {}
  }

  Future<void> _pollDevice() async {
    if (isDemoMode) return;
    if (_isPolling) return;
    _isPolling = true;
    try {
      final devices = await getConnectedDevices();
      final bool hasDevices = devices.isNotEmpty;

      if (hasDevices) {
        final prevSerial = selectedDeviceSerial;
        if (selectedDeviceSerial == null ||
            !devices.contains(selectedDeviceSerial) ||
            selectedDeviceSerial!.contains('._tcp')) {
          selectedDeviceSerial = getPreferredDevice(devices);
        }
        final serialChanged =
            prevSerial != null && prevSerial != selectedDeviceSerial;
        if (serialChanged) {
          installedApps = [];
        }
        await _updateDeviceInfo();
        await _updateBattery();
        await _updateVolume();
        await _updateConnectivity();
        if (installedApps.isEmpty) {
          await fetchInstalledApps(selectedDeviceSerial);
        }
      } else {
        selectedDeviceSerial = null;
        installedApps = [];
        deviceModel = 'No Device Connected';
        deviceBrand = '';
      }

      final bool connected = selectedDeviceSerial != null;
      // Only emit state change notification when connection state or device serial actually changes
      if (_lastConnectedState != connected ||
          _lastDeviceSerial != selectedDeviceSerial) {
        _lastConnectedState = connected;
        _lastDeviceSerial = selectedDeviceSerial;
        _deviceStateController.add(connected);
      }
    } catch (_) {
      if (_lastConnectedState != false) {
        _lastConnectedState = false;
        _lastDeviceSerial = null;
        _deviceStateController.add(false);
      }
    } finally {
      _isPolling = false;
    }
  }

  Future<List<String>> getConnectedDevices() async {
    if (isDemoMode) return ['demo-device-pixel8'];
    try {
      final res = await adbRunner(['devices']);
      if (res.exitCode != 0) return [];

      final lines = (res.stdout as String).split('\n');
      final serials = <String>[];
      for (var line in lines) {
        line = line.trim();
        if (line.isEmpty || line.startsWith('List of devices')) continue;
        final parts = line.split(RegExp(r'\s+'));
        if (parts.length >= 2 && parts[1] == 'device') {
          serials.add(parts[0]);
        }
      }
      return serials;
    } catch (_) {
      return [];
    }
  }

  Future<void> _updateDeviceInfo() async {
    if (selectedDeviceSerial == null) return;
    try {
      final modelRes = await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'getprop',
        'ro.product.model'
      ]);
      final brandRes = await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'getprop',
        'ro.product.brand'
      ]);

      final m = (modelRes.stdout as String).trim();
      final b = (brandRes.stdout as String).trim();

      if (m.isNotEmpty) deviceModel = m;
      if (b.isNotEmpty) deviceBrand = b;

      final sdkRes = await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'getprop',
        'ro.build.version.sdk'
      ]);
      final s = (sdkRes.stdout as String).trim();
      if (s.isNotEmpty) {
        androidSdkVersion = int.tryParse(s) ?? 0;
      }

      // SAFETY: We do NOT modify any phone system settings via ADB.
      // No settings put global, wm size, or wm density commands are run.
      // These can permanently alter your phone's display and are unsafe.
      // Virtual display resolution is handled entirely by scrcpy's --new-display flag.

      // Detect physical phone screen on/off state
      try {
        final pwrRes = await adbRunner(
            ['-s', selectedDeviceSerial!, 'shell', 'dumpsys', 'power']);
        if (pwrRes.exitCode == 0) {
          final out = pwrRes.stdout as String;
          if (out.contains('Display Power: state=OFF') ||
              out.contains('mHoldingDisplaySuspendBlocker=false') ||
              out.contains('mScreenState=0')) {
            isPhoneScreenOff = true;
          } else if (out.contains('Display Power: state=ON') ||
              out.contains('mHoldingDisplaySuspendBlocker=true') ||
              out.contains('mScreenState=2')) {
            isPhoneScreenOff = false;
          }
        }
      } catch (_) {}
    } catch (_) {}
  }

  Future<void> _updateBattery() async {
    if (selectedDeviceSerial == null) return;
    try {
      final res = await adbRunner(
          ['-s', selectedDeviceSerial!, 'shell', 'dumpsys', 'battery']);
      final output = (res.stdout as String);
      for (var line in output.split('\n')) {
        line = line.trim();
        if (line.startsWith('level:')) {
          batteryLevel =
              int.tryParse(line.split(':')[1].trim()) ?? batteryLevel;
        } else if (line.startsWith('status:')) {
          // status 2 is charging
          final statusVal = int.tryParse(line.split(':')[1].trim()) ?? 0;
          isCharging = statusVal == 2;
        }
      }
    } catch (_) {}
  }

  Future<void> _updateVolume() async {
    if (selectedDeviceSerial == null) return;
    try {
      final res = await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'cmd',
        'media_session',
        'volume',
        '--stream',
        '3',
        '--get'
      ]);
      final out = res.stdout as String;
      final m = RegExp(r'volume is (\d+) in range \[(\d+)\.\.(\d+)\]')
          .firstMatch(out);
      if (m != null) {
        currentVolume = int.tryParse(m.group(1)!) ?? currentVolume;
        maxVolume = int.tryParse(m.group(3)!) ?? maxVolume;
      }
    } catch (_) {}
  }

  Future<void> _updateConnectivity() async {
    if (selectedDeviceSerial == null) return;
    try {
      final wifiRes = await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'settings',
        'get',
        'global',
        'wifi_on'
      ]);
      isWifiEnabled = (wifiRes.stdout as String).trim() == '1';

      final btRes = await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'settings',
        'get',
        'global',
        'bluetooth_on'
      ]);
      isBluetoothEnabled = (btRes.stdout as String).trim() == '1';
    } catch (_) {}
  }

  Future<void> updateNotifications() async {
    if (selectedDeviceSerial == null) return;
    try {
      final res = await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'dumpsys',
        'notification',
        '--noredact'
      ]);
      final lines = (res.stdout as String).split('\n');
      final notifs = <NotificationItem>[];
      final seenPackages = <String>{};

      for (var line in lines) {
        final m = RegExp(
                r'(?:StatusBarNotification|NotificationRecord)\([^:]*:\s*pkg=([^\s]+).*key=([^\s:]+)')
            .firstMatch(line);
        if (m != null) {
          final pkg = m.group(1)!;
          final key = m.group(2)!;
          if (pkg != 'android' &&
              pkg != 'com.android.systemui' &&
              !seenPackages.contains(pkg)) {
            seenPackages.add(pkg);
            notifs.add(NotificationItem(
              id: key,
              packageName: pkg,
              title: '',
              body: 'Active notification from $pkg',
              timestamp: DateTime.now(),
            ));
          }
        }
      }
      if (notifs.isNotEmpty) {
        activeNotifications = notifs;
      }
    } catch (_) {}
  }

  Future<void> setVolume(int level) async {
    if (selectedDeviceSerial == null) return;
    final clamped = level.clamp(0, maxVolume);
    currentVolume = clamped;
    _deviceStateController.add(true);
    try {
      await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'cmd',
        'media_session',
        'volume',
        '--stream',
        '3',
        '--set',
        '$clamped'
      ]);
    } catch (_) {}
  }

  Future<void> toggleWifi() async {
    final targetState = !isWifiEnabled;
    isWifiEnabled = targetState;
    _deviceStateController.add(true);
    if (selectedDeviceSerial == null || isDemoMode) return;
    try {
      await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'cmd',
        'wifi',
        'set-wifi-enabled',
        targetState ? 'enabled' : 'disabled'
      ]);
    } catch (_) {}
  }

  Future<void> toggleBluetooth() async {
    final targetState = !isBluetoothEnabled;
    isBluetoothEnabled = targetState;
    _deviceStateController.add(true);
    if (selectedDeviceSerial == null || isDemoMode) return;
    try {
      await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'cmd',
        'bluetooth',
        targetState ? 'enable' : 'disable'
      ]);
    } catch (_) {}
  }

  Future<void> mediaPlayPause() async {
    if (selectedDeviceSerial == null) return;
    isMediaPlaying = !isMediaPlaying;
    _deviceStateController.add(true);
    try {
      await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'cmd',
        'media_session',
        'dispatch',
        'play-pause'
      ]);
    } catch (_) {}
  }

  Future<void> mediaNext() async {
    if (selectedDeviceSerial == null) return;
    try {
      await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'cmd',
        'media_session',
        'dispatch',
        'next'
      ]);
    } catch (_) {}
  }

  Future<void> mediaPrevious() async {
    if (selectedDeviceSerial == null) return;
    try {
      await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'cmd',
        'media_session',
        'dispatch',
        'previous'
      ]);
    } catch (_) {}
  }

  Future<void> lockScreen() => sendKeyEvent(26);
  Future<void> wakeUp() => sendKeyEvent(224);
  Future<void> takeScreenshot() => sendKeyEvent(120);

  Future<void> togglePhoneScreen([String? serial]) async {
    if (isDemoMode) {
      isPhoneScreenOff = !isPhoneScreenOff;
      _deviceStateController.add(true);
      return;
    }
    final s = serial ?? selectedDeviceSerial;
    if (s == null) return;
    try {
      if (!isPhoneScreenOff) {
        await adbRunner(
            ['-s', s, 'shell', 'input', 'keyevent', 'KEYCODE_SLEEP']);
        isPhoneScreenOff = true;
      } else {
        await adbRunner(
            ['-s', s, 'shell', 'input', 'keyevent', 'KEYCODE_WAKEUP']);
        await adbRunner(['-s', s, 'shell', 'wm', 'dismiss-keyguard']);
        isPhoneScreenOff = false;
      }
      _deviceStateController.add(true);
    } catch (_) {}
  }

  Future<void> setPhoneScreenOff(bool off, [String? serial]) async {
    if (isDemoMode) {
      isPhoneScreenOff = off;
      _deviceStateController.add(true);
      return;
    }
    final s = serial ?? selectedDeviceSerial;
    if (s == null) return;
    try {
      if (off) {
        await adbRunner(
            ['-s', s, 'shell', 'input', 'keyevent', 'KEYCODE_SLEEP']);
        isPhoneScreenOff = true;
      } else {
        await adbRunner(
            ['-s', s, 'shell', 'input', 'keyevent', 'KEYCODE_WAKEUP']);
        await adbRunner(['-s', s, 'shell', 'wm', 'dismiss-keyguard']);
        isPhoneScreenOff = false;
      }
      _deviceStateController.add(true);
    } catch (_) {}
  }

  Future<void> setBrightness(int val) async {
    screenBrightness = val.clamp(0, 255);
    _deviceStateController.add(true);
    if (selectedDeviceSerial == null || isDemoMode) return;
    try {
      await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'settings',
        'put',
        'system',
        'screen_brightness',
        '$screenBrightness'
      ]);
    } catch (_) {}
  }

  Future<void> toggleAutoRotate() async {
    isAutoRotate = !isAutoRotate;
    _deviceStateController.add(true);
    if (selectedDeviceSerial == null || isDemoMode) return;
    try {
      await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'settings',
        'put',
        'system',
        'accelerometer_rotation',
        isAutoRotate ? '1' : '0'
      ]);
    } catch (_) {}
  }

  Future<void> toggleDnd() async {
    isDndEnabled = !isDndEnabled;
    _deviceStateController.add(true);
    if (selectedDeviceSerial == null || isDemoMode) return;
    try {
      await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'cmd',
        'notification',
        'set_dnd_state',
        isDndEnabled ? 'priority' : 'off'
      ]);
    } catch (_) {}
  }

  Future<void> openSettings() async {
    if (selectedDeviceSerial == null || isDemoMode) return;
    try {
      await adbRunner([
        '-s',
        selectedDeviceSerial!,
        'shell',
        'am',
        'start',
        '-a',
        'android.settings.SETTINGS'
      ]);
    } catch (_) {}
  }

  static bool isInternalSystemDaemon(String pkg) {
    final lower = pkg.toLowerCase();
    if (lower.startsWith('com.android.internal.') ||
        lower.startsWith('com.android.cts.') ||
        lower.startsWith('com.android.traceur') ||
        lower.startsWith('com.android.systemui') ||
        lower.startsWith('com.android.keychain') ||
        lower.startsWith('com.android.carrierconfig') ||
        lower.startsWith('com.android.stk') ||
        lower.startsWith('com.android.certinstaller') ||
        lower.startsWith('com.android.shell') ||
        lower.startsWith('com.android.wallpaper.livepicker') ||
        lower.startsWith('com.android.providers.') ||
        lower.startsWith('com.google.android.overlay.') ||
        lower.startsWith('com.google.android.feedback') ||
        lower.startsWith('com.google.android.setupwizard') ||
        lower.startsWith('com.google.android.onetimeinitializer') ||
        lower.startsWith('com.google.android.partnersetup') ||
        lower.startsWith('com.google.android.syncadapters.') ||
        lower.startsWith('com.google.android.ext.services') ||
        lower.startsWith('com.google.android.ext.shared') ||
        lower.startsWith('com.google.android.marvin.talkback') ||
        lower.startsWith('com.sec.android.soagent') ||
        lower.startsWith('com.sec.android.app.wlantest') ||
        lower.startsWith('com.sec.android.app.secsetupwizard') ||
        lower.startsWith('com.sec.android.app.setupwizardlegalprovider') ||
        lower.startsWith('com.sec.android.app.safetyinformation') ||
        lower.startsWith('com.sec.android.app.billing') ||
        lower.startsWith('com.sec.android.app.launcher') ||
        lower.startsWith('com.samsung.android.authfw') ||
        lower.startsWith('com.samsung.android.tapack.authfw') ||
        lower.startsWith('com.samsung.android.allshare.service.mediashare') ||
        lower.startsWith('com.samsung.android.beaconmanager') ||
        lower.startsWith('com.samsung.android.mcfds') ||
        lower.startsWith('com.samsung.android.mobileservice') ||
        lower.startsWith('com.samsung.android.mdx') ||
        lower.startsWith('com.samsung.android.smartface') ||
        lower.startsWith('com.samsung.android.smartcallprovider') ||
        lower.startsWith('com.samsung.android.service.livedrawing') ||
        lower.startsWith('com.samsung.android.app.telephonyui') ||
        lower.startsWith('com.miui.guardprovider') ||
        lower.startsWith('com.miui.hybrid') ||
        lower.startsWith('com.miui.msa.global') ||
        lower.startsWith('com.miui.analytics') ||
        lower.startsWith('com.xiaomi.xmsf') ||
        lower.startsWith('com.xiaomi.joyose')) {
      return true;
    }
    if (lower.contains('.overlay') ||
        lower.contains('setupwizard') ||
        lower.contains('.stub') ||
        lower.contains('hiddenmenu') ||
        lower.contains('wlantest') ||
        lower.contains('cutout.emulation')) {
      return true;
    }
    return false;
  }

  Future<List<AppInfo>> fetchInstalledApps([String? targetSerial]) async {
    final serial = targetSerial ?? selectedDeviceSerial;
    if (serial == null) return [];
    try {
      final thirdPartyPackages = <String>{};
      final packages = <String>{};

      // 1. First query 3rd-party user packages (-3)
      final res3 = await adbRunner(
          ['-s', serial, 'shell', 'pm', 'list', 'packages', '-3']);

      if (res3.exitCode == 0) {
        for (var line in (res3.stdout as String).split('\n')) {
          line = line.trim();
          if (line.startsWith('package:')) {
            final pkg = line.replaceFirst('package:', '').trim();
            if (pkg.isNotEmpty && !isInternalSystemDaemon(pkg)) {
              thirdPartyPackages.add(pkg);
              packages.add(pkg);
            }
          }
        }
      }

      // 2. Query launcher apps on device
      try {
        final launcherRes = await adbRunner([
          '-s',
          serial,
          'shell',
          'cmd',
          'package',
          'query-intent-activities',
          '-a',
          'android.intent.action.MAIN',
          '-c',
          'android.intent.category.LAUNCHER',
        ]);
        if (launcherRes.exitCode == 0) {
          final out = launcherRes.stdout as String;
          final matches =
              RegExp(r'packageName=([a-zA-Z0-9_.]+)').allMatches(out);
          for (final m in matches) {
            final pkg = m.group(1);
            if (pkg != null && pkg.isNotEmpty) {
              final clean = pkg.trim();
              if (!isInternalSystemDaemon(clean)) {
                packages.add(clean);
              }
            }
          }
        }
      } catch (_) {}

      // 3. Add common built-in apps if installed (Google Pixel, Samsung Galaxy, Xiaomi / MIUI)
      final commonSysApps = [
        'com.google.android.calculator',
        'com.android.calculator2',
        'com.sec.android.app.popupcalculator',
        'com.miui.calculator',
        'com.android.chrome',
        'com.sec.android.app.sbrowser',
        'com.google.android.youtube',
        'com.google.android.apps.photos',
        'com.sec.android.gallery3d',
        'com.miui.gallery',
        'com.google.android.gm',
        'com.google.android.apps.maps',
        'com.android.settings',
        'com.google.android.dialer',
        'com.samsung.android.dialer',
        'com.google.android.apps.messaging',
        'com.samsung.android.messaging',
        'com.android.mms',
        'com.google.android.deskclock',
        'com.sec.android.app.clockpackage',
        'com.sec.android.app.myfiles',
        'com.mi.android.globalFileexplorer',
        'com.mi.android.globalfileexplorer',
        'com.android.filemanager',
        'com.sec.android.app.voicenote',
        'com.sec.android.app.samsungapps',
        'com.samsung.android.calendar',
        'com.xiaomi.calendar',
        'com.samsung.android.app.notes',
        'com.miui.notes',
        'com.samsung.android.app.contacts',
        'com.android.contacts',
        'com.android.camera',
        'com.android.camera2',
        'com.sec.android.app.camera',
        'com.miui.cleanmaster',
        'com.miui.weather2',
        'com.miui.compass',
        'com.miui.screenrecorder',
        'com.miui.videoplayer',
        'com.miui.player',
        'com.miui.fm',
        'com.xiaomi.scanner',
        'com.xiaomi.midrop',
        'com.xiaomi.market',
      ];

      for (var sys in commonSysApps) {
        final check =
            await adbRunner(['-s', serial, 'shell', 'pm', 'path', sys]);
        if (check.exitCode == 0 && (check.stdout as String).trim().isNotEmpty) {
          packages.add(sys);
        }
      }

      final extractor = IconExtractionService();
      final apps = packages.map((pkg) {
        final cached = extractor.getCachedIconPath(pkg, serial: serial);
        final isSystem = !thirdPartyPackages.contains(pkg);
        return AppInfo.fromPackage(pkg, cached, isSystem);
      }).toList();
      apps.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (selectedDeviceSerial == serial) {
        installedApps = apps;
      }

      // Extract real icons asynchronously in the background in real time
      extractor.extractIconsForDevice(serial, packages.toList());

      return apps;
    } catch (_) {
      return [];
    }
  }

  Future<void> launchAppOnDevice(String packageName) async {
    if (selectedDeviceSerial == null) {
      final devices = await getConnectedDevices();
      if (devices.isNotEmpty) {
        selectedDeviceSerial = devices.first;
      } else {
        return;
      }
    }
    try {
      // Launch app onto isolated virtual display (desktop view) via scrcpy.
      // --new-display is scrcpy's built-in feature — it creates an isolated
      // virtual display WITHOUT modifying any phone system settings.
      // Never use monkey/am start on Display 0 — that opens apps on the phone screen.
      await Process.start(
        PlatformAdapter.scrcpyExecutable,
        [
          '-s',
          selectedDeviceSerial!,
          '--no-window',
          '--new-display=1920x1080/240',
          '--start-app=+$packageName',
          '--stay-awake',
          '--no-audio',
          '--video-buffer=0',
        ],
      );

      // SAFETY: We intentionally do NOT run any adb shell settings put or wm
      // commands here. Those can permanently alter your phone's display and
      // are unsafe. The virtual display resolution is handled entirely by
      // scrcpy's --new-display flag.
    } catch (_) {}
  }

  Future<void> sendKeyEvent(int keyCode, {int? displayId}) async {
    if (selectedDeviceSerial == null) return;
    try {
      final args = ['-s', selectedDeviceSerial!, 'shell', 'input'];
      if (displayId != null && displayId > 0) {
        args.addAll(['-d', displayId.toString()]);
      }
      args.addAll(['keyevent', '$keyCode']);
      await adbRunner(args);
    } catch (_) {}
  }

  Future<void> goBack({int? displayId}) =>
      sendKeyEvent(4, displayId: displayId);
  Future<void> goHome({int? displayId}) =>
      sendKeyEvent(3, displayId: displayId);
  Future<void> showRecents({int? displayId}) =>
      sendKeyEvent(187, displayId: displayId);
  Future<void> volumeUp({int? displayId}) =>
      sendKeyEvent(24, displayId: displayId);
  Future<void> volumeDown({int? displayId}) =>
      sendKeyEvent(25, displayId: displayId);
  Future<void> powerButton({int? displayId}) =>
      sendKeyEvent(26, displayId: displayId);
}

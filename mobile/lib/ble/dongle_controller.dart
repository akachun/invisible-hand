import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../protocol/hangul_encoder.dart';
import '../protocol/hid_protocol.dart';

enum ConnectionPhase {
  disconnected,
  scanning,
  connecting,
  connected,
}

class DiscoveredDongle {
  const DiscoveredDongle({
    required this.device,
    required this.name,
    required this.rssi,
  });

  final BluetoothDevice device;
  final String name;
  final int rssi;
}

/// Real-time EMA throughput & ETA tracker for high-speed binary streaming.
/// Adapts automatically to actual BLE/USB link speed and ignores Stage-1 pauses.
class LiveThroughputTracker {
  static const double _fallbackBytesPerSec = 8192.0;

  int _totalBytes = 0;
  int _sentBytes = 0;
  int _windowStartBytes = 0;
  DateTime? _windowStartTime;
  double _emaBytesPerSec = 0.0;

  int get totalBytes => _totalBytes;
  int get sentBytes => _sentBytes;
  double get bytesPerSec => _emaBytesPerSec;
  bool get hasMeasurement => _emaBytesPerSec > 0.0;

  void reset() {
    _totalBytes = 0;
    _sentBytes = 0;
    _windowStartBytes = 0;
    _windowStartTime = null;
    _emaBytesPerSec = 0.0;
  }

  void start(int totalBytes, {DateTime? now}) {
    _totalBytes = totalBytes < 0 ? 0 : totalBytes;
    _sentBytes = 0;
    _windowStartBytes = 0;
    _windowStartTime = now ?? DateTime.now();
    _emaBytesPerSec = 0.0;
  }

  /// Marks a pause (e.g. waiting for Stage-1 receiver `"IHGO"` handshake)
  /// so stall durations never drag down the measured streaming throughput.
  void resetWindow({DateTime? now}) {
    _windowStartBytes = _sentBytes;
    _windowStartTime = now ?? DateTime.now();
  }

  void recordSent(int totalSentBytes, {DateTime? now}) {
    final t = now ?? DateTime.now();
    _sentBytes = totalSentBytes.clamp(0, _totalBytes);
    final winStart = _windowStartTime;
    if (winStart == null) {
      _windowStartTime = t;
      _windowStartBytes = _sentBytes;
      return;
    }

    final elapsedMs = t.difference(winStart).inMilliseconds;
    // Ignore long pauses (e.g. waiting for PC C# compile) without poisoning EMA
    if (elapsedMs > 4000 && _sentBytes == _windowStartBytes) {
      _windowStartTime = t;
      return;
    }

    if (elapsedMs >= 400) {
      final deltaBytes = _sentBytes - _windowStartBytes;
      if (deltaBytes > 0) {
        final instantBps = (deltaBytes * 1000.0) / elapsedMs;
        if (_emaBytesPerSec <= 0.0) {
          _emaBytesPerSec = instantBps;
        } else {
          _emaBytesPerSec = (0.35 * instantBps) + (0.65 * _emaBytesPerSec);
        }
      }
      _windowStartTime = t;
      _windowStartBytes = _sentBytes;
    }
  }

  Duration estimateRemaining({int donglePendingBytes = 0}) {
    final unsent = (_totalBytes - _sentBytes).clamp(0, _totalBytes);
    final remaining = unsent + (donglePendingBytes > 0 ? donglePendingBytes : 0);
    if (remaining <= 0) return Duration.zero;
    final bps = _emaBytesPerSec > 50.0 ? _emaBytesPerSec : _fallbackBytesPerSec;
    return Duration(milliseconds: ((remaining * 1000.0) / bps).round());
  }

  static String formatSpeed(double bytesPerSec) {
    if (bytesPerSec <= 0) return '측정 중...';
    if (bytesPerSec < 1024) return '${bytesPerSec.round()} B/s';
    return '${(bytesPerSec / 1024.0).toStringAsFixed(1)} KB/s';
  }
}

class DongleController extends ChangeNotifier {
  static const _prefLastDeviceId = 'ih_last_device_id';
  static const _prefTargetOs = 'ih_target_os';
  static const _prefImeSwitch = 'ih_ime_switch';
  static const _prefInitialIme = 'ih_initial_ime';
  static const _prefPressMs = 'ih_press_ms';
  static const _prefGapMs = 'ih_gap_ms';
  static const _prefImeGapMs = 'ih_ime_gap_ms';
  static const _prefEnterGapMs = 'ih_enter_gap_ms';
  static const _prefRestoreIme = 'ih_restore_ime';
  static const _prefEnsureCapsOff = 'ih_ensure_caps_off';
  static const _prefPerOsConfig = 'ih_per_os_config_v1';
  static const _prefDongleAliases = 'ih_dongle_aliases_v1';
  static const _prefDongleOsMap = 'ih_dongle_os_map_v1';

  ConnectionPhase _phase = ConnectionPhase.disconnected;
  ConnectionPhase get phase => _phase;

  BluetoothDevice? _device;
  BluetoothDevice? get device => _device;

  BluetoothCharacteristic? _hidCmdChar;
  BluetoothCharacteristic? _asciiBurstChar;
  BluetoothCharacteristic? _controlChar;
  BluetoothCharacteristic? _statusChar;

  bool get supportsAsciiBurst => _asciiBurstChar != null;
  bool get supportsVendorHid =>
      isConnected && _asciiBurstChar != null && _status.vendorHidEnabled;

  DongleStatus _status = DongleStatus.empty();
  DongleStatus get status => _status;

  final List<DiscoveredDongle> _scanResults = [];
  List<DiscoveredDongle> get scanResults => List.unmodifiable(_scanResults);

  String? _lastError;
  String? get lastError => _lastError;

  String? _infoMessage;
  String? get infoMessage => _infoMessage;

  bool _isSending = false;
  bool get isSending => _isSending;

  bool _keepScreenAwake = true;
  bool get keepScreenAwake => _keepScreenAwake;

  bool _abortFlag = false;
  bool get wasAborted => _abortFlag;
  double _sendProgress = 0.0;
  double get sendProgress => _sendProgress;

  int _totalJobOps = 0;
  int _sentJobOps = 0;
  double _avgMsPerOp = 35.0;

  int _statusSeq = 0;
  bool _isVendorHidStreaming = false;
  bool get isVendorHidStreaming => _isVendorHidStreaming;

  final LiveThroughputTracker _vendorHidTracker = LiveThroughputTracker();
  int get vendorHidTotalBytes => _vendorHidTracker.totalBytes;
  int get vendorHidSentBytes => _vendorHidTracker.sentBytes;
  int get vendorHidDeliveredBytes =>
      (_vendorHidTracker.sentBytes - _status.burstUsed)
          .clamp(0, _vendorHidTracker.totalBytes);
  double get liveBytesPerSec => _vendorHidTracker.bytesPerSec;
  bool get isWaitingForVendorPeer =>
      _isVendorHidStreaming &&
      (_status.queueUsed > 0 ||
          (!_vendorHidTracker.hasMeasurement &&
              _vendorHidTracker.sentBytes > 0 &&
              _status.burstFree < 8192));

  /// Estimates encoding stats & duration for [text] using current settings.
  EncodingResult estimateText(String text) {
    return HangulHidEncoder.encodeText(
      text,
      initialIme: _initialIme,
      imeSwitchKey: _imeSwitchKey,
      pressMs: _pressMs,
      gapMs: _gapMs,
      imeGapMs: _imeGapMs,
      enterGapMs: _enterGapMs,
      ensureCapsOff: _ensureCapsOff,
      restoreInitialIme: _restoreInitialIme,
    );
  }

  /// Live estimated remaining time combining unsent app ops + dongle's queued/burst ops.
  Duration get estimatedRemainingDuration {
    if (_isVendorHidStreaming) {
      return _vendorHidTracker.estimateRemaining(
        donglePendingBytes: _status.burstUsed,
      );
    }
    final unsentOps =
        _isSending ? (_totalJobOps - _sentJobOps).clamp(0, _totalJobOps) : 0;
    final donglePendingOps = _status.totalPendingKeys;
    final remainingOps = unsentOps + donglePendingOps;
    if (remainingOps <= 0) return Duration.zero;
    return Duration(milliseconds: (remainingOps * _avgMsPerOp).round());
  }

  /// Overall progress (0.0..1.0) reflecting BLE streaming, HID queue, and 64KB ASCII spool.
  double get overallTypingProgress {
    if (_isVendorHidStreaming) {
      final total = _vendorHidTracker.totalBytes;
      if (total <= 0) return _sendProgress;
      return (vendorHidDeliveredBytes / total).clamp(0.0, 1.0);
    }
    if (_totalJobOps <= 0) return _sendProgress;
    final unsentOps =
        _isSending ? (_totalJobOps - _sentJobOps).clamp(0, _totalJobOps) : 0;
    final remaining =
        (unsentOps + _status.totalPendingKeys).clamp(0, _totalJobOps);
    return ((_totalJobOps - remaining) / _totalJobOps).clamp(0.0, 1.0);
  }

  int _negotiatedMtu = 185;

  // User-configurable typing settings
  TargetOs _targetOs = TargetOs.windows;
  TargetOs get targetOs => _targetOs;

  ImeSwitchKey _imeSwitchKey = ImeSwitchKey.winRightAlt;
  ImeSwitchKey get imeSwitchKey => _imeSwitchKey;

  ImeMode _initialIme = ImeMode.english;
  ImeMode get initialIme => _initialIme;

  int _pressMs = TypingProfile.normal.pressMs;
  int get pressMs => _pressMs;

  int _gapMs = TypingProfile.normal.gapMs;
  int get gapMs => _gapMs;

  int _imeGapMs = TypingProfile.normal.imeGapMs;
  int get imeGapMs => _imeGapMs;

  int _enterGapMs = TypingProfile.normal.enterGapMs;
  int get enterGapMs => _enterGapMs;

  bool _restoreInitialIme = true;
  bool get restoreInitialIme => _restoreInitialIme;

  bool _ensureCapsOff = true;
  bool get ensureCapsOff => _ensureCapsOff;

  // Per-OS saved settings so switching Windows <-> macOS never resets user customizations
  final Map<TargetOs, ImeSwitchKey> _osImeSwitch = {
    TargetOs.windows: ImeSwitchKey.winRightAlt,
    TargetOs.macos: ImeSwitchKey.macCapsLock,
  };
  final Map<TargetOs, bool> _osEnsureCapsOff = {
    TargetOs.windows: true,
    TargetOs.macos: false,
  };
  final Map<TargetOs, ImeMode> _osInitialIme = {
    TargetOs.windows: ImeMode.english,
    TargetOs.macos: ImeMode.english,
  };

  // Per-dongle metadata (remoteId -> alias / last used TargetOs)
  final Map<String, String> _dongleAliases = {};
  final Map<String, TargetOs> _dongleOsMap = {};

  String? _lastDeviceId;
  String? get lastDeviceId => _lastDeviceId;

  String displayNameForDongle(String remoteId, String fallbackName) {
    final alias = _dongleAliases[remoteId];
    if (alias != null && alias.trim().isNotEmpty) {
      return alias.trim();
    }
    return fallbackName.isNotEmpty ? fallbackName : IhProtocol.deviceName;
  }

  String? aliasForDongle(String remoteId) => _dongleAliases[remoteId];

  TargetOs? savedOsForDongle(String remoteId) => _dongleOsMap[remoteId];

  Future<void> setDongleAlias(String remoteId, String alias) async {
    final trimmed = alias.trim();
    if (trimmed.isEmpty) {
      _dongleAliases.remove(remoteId);
    } else {
      _dongleAliases[remoteId] = trimmed;
    }
    notifyListeners();
    await _saveSettings();
  }

  StreamSubscription<List<ScanResult>>? _scanSub;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  StreamSubscription<List<int>>? _statusSub;
  StreamSubscription<int>? _mtuSub;

  bool get isConnected =>
      _phase == ConnectionPhase.connected && _hidCmdChar != null;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _lastDeviceId = prefs.getString(_prefLastDeviceId);

    // 1) Load per-OS saved profiles first
    final perOsRaw = prefs.getString(_prefPerOsConfig);
    if (perOsRaw != null) {
      try {
        final decoded = jsonDecode(perOsRaw) as Map<String, dynamic>;
        for (final os in TargetOs.values) {
          final entry = decoded[os.name];
          if (entry is Map<String, dynamic>) {
            final imeIdx = entry['imeSwitch'] as int?;
            if (imeIdx != null &&
                imeIdx >= 0 &&
                imeIdx < ImeSwitchKey.values.length) {
              _osImeSwitch[os] = ImeSwitchKey.values[imeIdx];
            }
            final caps = entry['ensureCapsOff'];
            if (caps is bool) {
              _osEnsureCapsOff[os] = caps;
            }
            final initImeIdx = entry['initialIme'] as int?;
            if (initImeIdx != null &&
                initImeIdx >= 0 &&
                initImeIdx < ImeMode.values.length) {
              _osInitialIme[os] = ImeMode.values[initImeIdx];
            }
          }
        }
      } catch (_) {
        // Ignore malformed legacy prefs
      }
    }

    // 2) Load per-dongle aliases and OS mappings
    final aliasRaw = prefs.getString(_prefDongleAliases);
    if (aliasRaw != null) {
      try {
        final decoded = jsonDecode(aliasRaw) as Map<String, dynamic>;
        _dongleAliases
          ..clear()
          ..addAll(decoded.map((k, v) => MapEntry(k, v.toString())));
      } catch (_) {}
    }

    final dongleOsRaw = prefs.getString(_prefDongleOsMap);
    if (dongleOsRaw != null) {
      try {
        final decoded = jsonDecode(dongleOsRaw) as Map<String, dynamic>;
        _dongleOsMap.clear();
        decoded.forEach((k, v) {
          if (v is int && v >= 0 && v < TargetOs.values.length) {
            _dongleOsMap[k] = TargetOs.values[v];
          }
        });
      } catch (_) {}
    }

    // 3) Load active TargetOs & apply its remembered profile
    final osIndex = prefs.getInt(_prefTargetOs);
    if (osIndex != null && osIndex >= 0 && osIndex < TargetOs.values.length) {
      _targetOs = TargetOs.values[osIndex];
    }

    if (perOsRaw != null) {
      _applyOsProfileToActive(_targetOs);
    } else {
      // Migrate legacy single-slot settings cleanly into current OS profile
      final imeKeyIndex = prefs.getInt(_prefImeSwitch);
      if (imeKeyIndex != null &&
          imeKeyIndex >= 0 &&
          imeKeyIndex < ImeSwitchKey.values.length) {
        _imeSwitchKey = ImeSwitchKey.values[imeKeyIndex];
      } else {
        _imeSwitchKey = _targetOs.defaultImeKey;
      }

      final initImeIndex = prefs.getInt(_prefInitialIme);
      if (initImeIndex != null &&
          initImeIndex >= 0 &&
          initImeIndex < ImeMode.values.length) {
        _initialIme = ImeMode.values[initImeIndex];
      }

      _ensureCapsOff =
          prefs.getBool(_prefEnsureCapsOff) ?? (_targetOs == TargetOs.windows);

      _osImeSwitch[_targetOs] = _imeSwitchKey;
      _osInitialIme[_targetOs] = _initialIme;
      _osEnsureCapsOff[_targetOs] = _ensureCapsOff;
    }

    _pressMs = prefs.getInt(_prefPressMs) ?? TypingProfile.normal.pressMs;
    _gapMs = prefs.getInt(_prefGapMs) ?? TypingProfile.normal.gapMs;
    _imeGapMs = prefs.getInt(_prefImeGapMs) ?? TypingProfile.normal.imeGapMs;
    _enterGapMs =
        prefs.getInt(_prefEnterGapMs) ?? TypingProfile.normal.enterGapMs;
    _restoreInitialIme = prefs.getBool(_prefRestoreIme) ?? true;

    notifyListeners();
  }

  void _applyOsProfileToActive(TargetOs os) {
    _imeSwitchKey = _osImeSwitch[os] ?? os.defaultImeKey;
    _ensureCapsOff = _osEnsureCapsOff[os] ?? (os == TargetOs.windows);
    _initialIme = _osInitialIme[os] ?? ImeMode.english;
  }

  Future<void> _saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_prefTargetOs, _targetOs.index);
    await prefs.setInt(_prefImeSwitch, _imeSwitchKey.index);
    await prefs.setInt(_prefInitialIme, _initialIme.index);
    await prefs.setInt(_prefPressMs, _pressMs);
    await prefs.setInt(_prefGapMs, _gapMs);
    await prefs.setInt(_prefImeGapMs, _imeGapMs);
    await prefs.setInt(_prefEnterGapMs, _enterGapMs);
    await prefs.setBool(_prefRestoreIme, _restoreInitialIme);
    await prefs.setBool(_prefEnsureCapsOff, _ensureCapsOff);

    final perOsMap = <String, Map<String, dynamic>>{};
    for (final os in TargetOs.values) {
      perOsMap[os.name] = {
        'imeSwitch': (_osImeSwitch[os] ?? os.defaultImeKey).index,
        'ensureCapsOff': _osEnsureCapsOff[os] ?? (os == TargetOs.windows),
        'initialIme': (_osInitialIme[os] ?? ImeMode.english).index,
      };
    }
    await prefs.setString(_prefPerOsConfig, jsonEncode(perOsMap));
    await prefs.setString(_prefDongleAliases, jsonEncode(_dongleAliases));
    await prefs.setString(
      _prefDongleOsMap,
      jsonEncode(_dongleOsMap.map((k, v) => MapEntry(k, v.index))),
    );
  }

  Future<void> setTargetOs(TargetOs os) async {
    if (_targetOs != os) {
      // Save current OS settings before switching
      _osImeSwitch[_targetOs] = _imeSwitchKey;
      _osEnsureCapsOff[_targetOs] = _ensureCapsOff;
      _osInitialIme[_targetOs] = _initialIme;

      _targetOs = os;
      _applyOsProfileToActive(os);
    }

    if (_device != null) {
      _dongleOsMap[_device!.remoteId.str] = os;
    }

    notifyListeners();
    await _saveSettings();
  }

  Future<void> setImeSwitchKey(ImeSwitchKey key) async {
    _imeSwitchKey = key;
    _osImeSwitch[_targetOs] = key;
    notifyListeners();
    await _saveSettings();
  }

  Future<void> setInitialIme(ImeMode mode) async {
    _initialIme = mode;
    _osInitialIme[_targetOs] = mode;
    notifyListeners();
    await _saveSettings();
  }

  Future<void> setRestoreInitialIme(bool value) async {
    _restoreInitialIme = value;
    notifyListeners();
    await _saveSettings();
  }

  Future<void> setEnsureCapsOff(bool value) async {
    _ensureCapsOff = value;
    _osEnsureCapsOff[_targetOs] = value;
    notifyListeners();
    await _saveSettings();
  }

  Future<void> applyProfile(TypingProfile profile) async {
    _pressMs = profile.pressMs;
    _gapMs = profile.gapMs;
    _imeGapMs = profile.imeGapMs;
    _enterGapMs = profile.enterGapMs;
    notifyListeners();
    await _saveSettings();
    await _syncDefaultDelaysToDongle();
  }

  Future<void> setCustomDelays({int? pressMs, int? gapMs}) async {
    if (pressMs != null) _pressMs = pressMs.clamp(5, 80);
    if (gapMs != null) _gapMs = gapMs.clamp(5, 120);
    notifyListeners();
    await _saveSettings();
    await _syncDefaultDelaysToDongle();
  }

  Future<bool> _ensureBlePermissions() async {
    if (Platform.isAndroid) {
      final statuses = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
      ].request();

      final scanOk = statuses[Permission.bluetoothScan]?.isGranted ?? false;
      final connOk = statuses[Permission.bluetoothConnect]?.isGranted ?? false;
      if (!scanOk || !connOk) {
        _lastError = '블루투스(근처 기기) 권한을 허용해 주세요.';
        notifyListeners();
        return false;
      }
    }
    return true;
  }

  Future<void> startScan({bool autoConnectLast = false}) async {
    _lastError = null;
    _infoMessage = null;

    if (!await _ensureBlePermissions()) return;

    final adapterState = await FlutterBluePlus.adapterState.first;
    if (adapterState != BluetoothAdapterState.on) {
      _lastError = '스마트폰의 블루투스를 켜 주세요.';
      notifyListeners();
      return;
    }

    _scanResults.clear();
    _phase = ConnectionPhase.scanning;
    notifyListeners();

    await _scanSub?.cancel();
    _scanSub = FlutterBluePlus.onScanResults.listen((results) {
      var changed = false;
      for (final r in results) {
        final advName = r.advertisementData.advName;
        final devName =
            advName.isNotEmpty ? advName : r.device.platformName;
        final hasServiceUuid = r.advertisementData.serviceUuids.any(
          (u) => u.str.toLowerCase() == IhProtocol.serviceUuid,
        );
        final matchesName = devName
            .toLowerCase()
            .contains(IhProtocol.deviceName.toLowerCase());

        if (!matchesName && !hasServiceUuid) continue;

        final displayName =
            devName.isNotEmpty ? devName : IhProtocol.deviceName;
        final idx = _scanResults
            .indexWhere((d) => d.device.remoteId == r.device.remoteId);
        final item = DiscoveredDongle(
          device: r.device,
          name: displayName,
          rssi: r.rssi,
        );
        if (idx >= 0) {
          _scanResults[idx] = item;
        } else {
          _scanResults.add(item);
        }
        changed = true;

        if (autoConnectLast &&
            _lastDeviceId != null &&
            r.device.remoteId.str == _lastDeviceId) {
          stopScan();
          connectToDevice(r.device);
          return;
        }
      }
      if (changed) {
        _scanResults.sort((a, b) => b.rssi.compareTo(a.rssi));
        notifyListeners();
      }
    });

    try {
      await FlutterBluePlus.startScan(
        timeout: const Duration(seconds: 8),
        androidUsesFineLocation: false,
      );
      await FlutterBluePlus.isScanning.where((v) => !v).first;
    } catch (e) {
      _lastError = '스캔 오류: $e';
    } finally {
      if (_phase == ConnectionPhase.scanning) {
        _phase = ConnectionPhase.disconnected;
        if (_scanResults.isEmpty && _lastError == null) {
          _infoMessage = 'InvisibleHand 동글을 찾지 못했습니다. 동글 전원을 확인해 주세요.';
        }
        notifyListeners();
      }
    }
  }

  Future<void> stopScan() async {
    if (FlutterBluePlus.isScanningNow) {
      await FlutterBluePlus.stopScan();
    }
    await _scanSub?.cancel();
    _scanSub = null;
    if (_phase == ConnectionPhase.scanning) {
      _phase = ConnectionPhase.disconnected;
      notifyListeners();
    }
  }

  Future<void> connectToDevice(BluetoothDevice target) async {
    _lastError = null;
    _infoMessage = null;
    await stopScan();

    _phase = ConnectionPhase.connecting;
    _device = target;
    notifyListeners();

    try {
      await target.connect(
        license: License.nonprofit,
        timeout: const Duration(seconds: 15),
        mtu: Platform.isAndroid ? 517 : null,
      );

      _connSub?.cancel();
      _connSub = target.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected) {
          _handleDisconnected();
        }
      });

      if (target.mtuNow >= 23) {
        _negotiatedMtu = target.mtuNow;
      }
      _mtuSub?.cancel();
      _mtuSub = target.mtu.listen((mtu) {
        if (mtu >= 23) {
          _negotiatedMtu = mtu;
        }
      });

      // On Android, explicitly create bond first so Passkey dialog triggers cleanly
      if (Platform.isAndroid) {
        final bondState = await target.bondState.first;
        if (bondState != BluetoothBondState.bonded) {
          _infoMessage = '페어링 팝업에 Passkey(기본 482910)를 입력해 주세요.';
          notifyListeners();
          await target.createBond();
        }
      }

      final services = await target.discoverServices();
      BluetoothService? ihService;
      for (final s in services) {
        if (s.uuid.str.toLowerCase() == IhProtocol.serviceUuid) {
          ihService = s;
          break;
        }
      }

      if (ihService == null) {
        throw Exception('InvisibleHand GATT 서비스를 찾을 수 없습니다.');
      }

      _hidCmdChar = null;
      _asciiBurstChar = null;
      _controlChar = null;
      _statusChar = null;

      for (final c in ihService.characteristics) {
        final u = c.uuid.str.toLowerCase();
        if (u == IhProtocol.charHidCmdUuid) _hidCmdChar = c;
        if (u == IhProtocol.charAsciiBurstUuid) _asciiBurstChar = c;
        if (u == IhProtocol.charControlUuid) _controlChar = c;
        if (u == IhProtocol.charStatusUuid) _statusChar = c;
      }

      if (_hidCmdChar == null || _controlChar == null) {
        throw Exception('필수 GATT 특성(HID_CMD/CONTROL)이 누락되었습니다.');
      }

      if (_statusChar != null) {
        // On iOS, read an encrypted characteristic FIRST so CoreBluetooth triggers
        // on-demand pairing cleanly before writing to the CCCD descriptor (setNotifyValue).
        try {
          final initialBytes = await _statusChar!.read();
          if (initialBytes.length >= 8) {
            _status = DongleStatus.fromBytes(initialBytes);
          }
        } catch (_) {
          // Proceed to setNotifyValue even if initial read timed out
        }

        await _statusChar!.setNotifyValue(true);
        await _statusSub?.cancel();
        _statusSub = _statusChar!.onValueReceived.listen((bytes) {
          if (bytes.length >= 8) {
            _status = DongleStatus.fromBytes(bytes);
            _statusSeq++;
            notifyListeners();
          }
        });
      }

      _phase = ConnectionPhase.connected;
      _lastDeviceId = target.remoteId.str;

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefLastDeviceId, _lastDeviceId!);

      // Auto-apply this dongle's remembered PC OS profile if available,
      // otherwise remember the currently active OS for this dongle.
      final rememberedOs = _dongleOsMap[_lastDeviceId!];
      final label = displayNameForDongle(_lastDeviceId!, target.platformName);
      if (rememberedOs != null) {
        if (_targetOs != rememberedOs) {
          _osImeSwitch[_targetOs] = _imeSwitchKey;
          _osEnsureCapsOff[_targetOs] = _ensureCapsOff;
          _osInitialIme[_targetOs] = _initialIme;
          _targetOs = rememberedOs;
          _applyOsProfileToActive(rememberedOs);
          await _saveSettings();
        }
        _infoMessage = '$label 연결 완료! (${rememberedOs.label} 설정 자동 적용)';
      } else {
        _dongleOsMap[_lastDeviceId!] = _targetOs;
        await _saveSettings();
        _infoMessage = '$label 연결 완료!';
      }

      await _syncDefaultDelaysToDongle();
      notifyListeners();
    } catch (e) {
      _lastError = '연결 실패: $e';
      try {
        await target.disconnect();
      } catch (_) {}
      _handleDisconnected(preserveError: true);
    }
  }

  Future<void> disconnect() async {
    final dev = _device;
    if (dev != null) {
      try {
        await dev.disconnect();
      } catch (_) {}
    }
    _handleDisconnected();
  }

  void _handleDisconnected({bool preserveError = false}) {
    _connSub?.cancel();
    _connSub = null;
    _statusSub?.cancel();
    _statusSub = null;
    _mtuSub?.cancel();
    _mtuSub = null;

    _hidCmdChar = null;
    _asciiBurstChar = null;
    _controlChar = null;
    _statusChar = null;
    _device = null;
    _isSending = false;
    _isVendorHidStreaming = false;
    _vendorHidTracker.reset();
    _abortFlag = true;
    _sendProgress = 0.0;
    _status = DongleStatus.empty();
    _phase = ConnectionPhase.disconnected;
    if (!preserveError) {
      _infoMessage = '연결이 해제되었습니다.';
    }
    notifyListeners();
  }

  Future<void> _syncDefaultDelaysToDongle() async {
    if (!isConnected || _controlChar == null) return;
    try {
      await _controlChar!.write(
        IhProtocol.buildSetDelayControl(_pressMs, _gapMs),
        withoutResponse: false,
      );
    } catch (_) {}
  }

  /// Pings dongle to refresh STATUS immediately (useful right after phone wakes from sleep).
  Future<void> refreshStatus() async {
    if (!isConnected || _controlChar == null) return;
    try {
      await _controlChar!.write(
        IhProtocol.buildPingStatusControl(),
        withoutResponse: false,
      );
    } catch (_) {}
  }

  /// Sends a single quick key (Enter, Tab, Esc, Backspace, IME switch, etc.).
  Future<void> sendQuickKey(
    int modifier,
    int usageId, {
    int? gapMs,
  }) async {
    if (!isConnected || _hidCmdChar == null) return;
    _lastError = null;
    try {
      final op = gapMs != null
          ? EncodedHidOp.tapKeyEx(
              modifier,
              usageId,
              pressMs: 20,
              gapMs: gapMs,
            )
          : EncodedHidOp.tapKey(modifier, usageId);
      await _hidCmdChar!.write(op.bytes, withoutResponse: false);
    } catch (e) {
      _lastError = '키 전송 실패: $e';
      notifyListeners();
    }
  }

  /// Immediately stops typing and flushes the dongle's queue.
  Future<void> abortTyping() async {
    _abortFlag = true;
    _isSending = false;
    _isVendorHidStreaming = false;
    _vendorHidTracker.reset();
    _sendProgress = 0.0;
    _totalJobOps = 0;
    _sentJobOps = 0;
    await _setWakelock(false);
    notifyListeners();

    if (_controlChar != null && _phase == ConnectionPhase.connected) {
      try {
        await _controlChar!.write(
          IhProtocol.buildAbortControl(),
          withoutResponse: false,
        );
        _infoMessage = '타이핑을 즉시 중단했습니다.';
      } catch (e) {
        _lastError = '중단 명령 실패: $e';
      }
      notifyListeners();
    }
  }

  Future<void> _setWakelock(bool enable) async {
    if (!_keepScreenAwake && enable) return;
    try {
      await WakelockPlus.toggle(enable: enable);
    } catch (_) {
      // Ignore in widget tests / unsupported platforms
    }
  }

  Future<void> setKeepScreenAwake(bool value) async {
    _keepScreenAwake = value;
    if (!value) {
      await _setWakelock(false);
    }
    notifyListeners();
  }

  Future<void> _setHighPriorityConnection(bool high) async {
    final dev = _device;
    if (dev == null || !Platform.isAndroid) return;
    try {
      await dev.requestConnectionPriority(
        connectionPriorityRequest:
            high ? ConnectionPriority.high : ConnectionPriority.balanced,
      );
      if (high) {
        await Future.delayed(const Duration(milliseconds: 50));
      }
    } catch (_) {
      // Ignore on unsupported devices or tests
    }
  }

  /// High-throughput pipelined writer into the dongle's 64KB `ASCII_BURST` ring buffer.
  /// Sends bursts of `WRITE_NR` (withoutResponse: true) terminated by a `WRITE_WITH_RESP`
  /// ATT sync barrier every [windowChunks] packets (~12KB at MTU 517), preventing OS BLE queue
  /// drops while achieving 10-20 KB/s throughput.
  Future<bool> _streamToAsciiBurst(
    Uint8List data, {
    required bool isVendorHid,
    int windowChunks = 24,
    void Function(int sentBytes)? onChunkSent,
  }) async {
    final burstChar = _asciiBurstChar;
    if (burstChar == null) return false;

    final maxBurstChunk = (_negotiatedMtu - 3).clamp(20, 509);
    final supportsWriteNr = burstChar.properties.writeWithoutResponse;
    var useWriteNr = supportsWriteNr;

    var offset = 0;
    var chunksInWindow = 0;
    var lastSeenStatusSeq = _statusSeq;
    var inFlightSinceStatus = 0;
    var lastUiNotify = DateTime.now();

    while (offset < data.length) {
      if (_abortFlag || !isConnected) return false;

      if (_statusSeq != lastSeenStatusSeq) {
        lastSeenStatusSeq = _statusSeq;
        inFlightSinceStatus = 0;
      }

      final end = (offset + maxBurstChunk > data.length)
          ? data.length
          : offset + maxBurstChunk;
      final slice = data.sublist(offset, end);

      // Strict credit-based flow control against the dongle's 64KB ring buffer
      // (keeps >= 4KB reserve + tracks un-reported in-flight bytes since last STATUS notify)
      const safetyReserve = 4096;
      var effectiveFree = _status.burstFree - inFlightSinceStatus;
      if (effectiveFree < slice.length + safetyReserve) {
        var waitTicks = 0;
        var pausedForStage1 = false;
        while (!_abortFlag && isConnected) {
          if (_statusSeq != lastSeenStatusSeq) {
            lastSeenStatusSeq = _statusSeq;
            inFlightSinceStatus = 0;
          }
          effectiveFree = _status.burstFree - inFlightSinceStatus;
          if (effectiveFree >= slice.length + safetyReserve) {
            break;
          }
          if (isVendorHid && _status.queueUsed > 0) {
            pausedForStage1 = true;
          }
          if (waitTicks % 8 == 0 && _controlChar != null) {
            try {
              await _controlChar!.write(
                IhProtocol.buildPingStatusControl(),
                withoutResponse: false,
              );
            } catch (_) {}
          }
          await Future.delayed(const Duration(milliseconds: 30));
          waitTicks++;
        }
        if (_abortFlag || !isConnected) return false;
        if (isVendorHid && (pausedForStage1 || waitTicks > 20)) {
          // Reset measurement window after a buffer-full / Stage-1 handshake pause
          _vendorHidTracker.resetWindow();
        }
        chunksInWindow = 0;
      }

      final isLastChunk = end >= data.length;
      final isSyncBarrier =
          isLastChunk || !useWriteNr || chunksInWindow >= windowChunks - 1;

      if (isSyncBarrier) {
        await burstChar.write(slice, withoutResponse: false);
        chunksInWindow = 0;
      } else {
        try {
          await burstChar.write(slice, withoutResponse: true);
          chunksInWindow++;
        } catch (_) {
          // Safe automatic fallback if a platform BLE stack rejects WRITE_NR
          useWriteNr = false;
          await burstChar.write(slice, withoutResponse: false);
          chunksInWindow = 0;
        }
      }

      offset = end;
      inFlightSinceStatus += slice.length;
      if (isVendorHid) {
        _vendorHidTracker.recordSent(offset);
      }
      onChunkSent?.call(offset);

      final now = DateTime.now();
      if (isLastChunk || now.difference(lastUiNotify).inMilliseconds >= 150) {
        lastUiNotify = now;
        notifyListeners();
      }
    }
    return !_abortFlag && isConnected;
  }

  /// Waits until the ESP32-S3 dongle drains BOTH its HID queue AND 64KB ASCII burst spool.
  Future<bool> waitForDongleIdle({
    Duration timeout = const Duration(minutes: 15),
  }) async {
    final deadline = DateTime.now().add(timeout);
    var ticks = 0;
    while (!_abortFlag && isConnected && DateTime.now().isBefore(deadline)) {
      if (!_status.queueBusy &&
          !_status.rawHidActive &&
          _status.totalPendingKeys == 0) {
        return true;
      }
      if (ticks % 4 == 0 && _controlChar != null) {
        try {
          await _controlChar!.write(
            IhProtocol.buildPingStatusControl(),
            withoutResponse: false,
          );
        } catch (_) {}
      }
      await Future.delayed(const Duration(milliseconds: 150));
      ticks++;
    }
    return !_abortFlag && isConnected;
  }

  /// Streams a pure ASCII script (e.g. Base64 batch terminal command).
  /// Uses the v0.3.0 ultra-fast 64KB `ASCII_BURST` spool (zero Shift stagger, 1-2ms USB pace)
  /// when supported by the dongle, or falls back cleanly to `HID_CMD` on older firmware.
  Future<bool> sendAsciiScript(
    String script, {
    required int pressMs,
    required int gapMs,
    required int enterGapMs,
    bool rollover = false,
    bool ensureEnglish = true,
    bool waitUntilIdle = true,
  }) async {
    if (!isConnected || _hidCmdChar == null) {
      _lastError = '먼저 InvisibleHand 동글을 연결해 주세요.';
      notifyListeners();
      return false;
    }
    if (script.isEmpty) return true;

    _lastError = null;
    _abortFlag = false;
    _isSending = true;
    _sendProgress = 0.0;
    notifyListeners();

    await _setWakelock(true);
    try {
      if (_asciiBurstChar != null) {
        // ---- v0.4.0 ULTRA-FAST ASCII_BURST PATH (64KB Autonomous Spool + Rollover) ----
        if (_controlChar != null) {
          await _controlChar!.write(
            IhProtocol.buildSetBurstTimingControl(
              pressMs,
              gapMs,
              enterGapMs,
              rollover: rollover,
            ),
            withoutResponse: false,
          );
        }

        // Send tiny preamble on HID_CMD (priority 1 on dongle) to ensure CapsLock OFF & English IME
        if (ensureEnglish) {
          final preambleOps = <EncodedHidOp>[];
          if (_ensureCapsOff) {
            preambleOps.add(EncodedHidOp.ensureCaps(false));
          }
          if (_initialIme == ImeMode.korean) {
            preambleOps.add(
              EncodedHidOp.tapKeyEx(
                _imeSwitchKey.modifier,
                _imeSwitchKey.usageId,
                pressMs: 20,
                gapMs: _imeGapMs,
              ),
            );
          }
          if (preambleOps.isNotEmpty) {
            final packed = HangulHidEncoder.packIntoChunks(preambleOps);
            for (final c in packed) {
              await _hidCmdChar!.write(c.payload, withoutResponse: false);
            }
          }
        }

        final rawBytes = Uint8List.fromList(utf8.encode(script.replaceAll('\r', '')));
        final totalBytes = rawBytes.length;
        _totalJobOps = totalBytes;
        _sentJobOps = 0;
        _avgMsPerOp = (2.0 + pressMs + gapMs);
        notifyListeners();

        await _setHighPriorityConnection(true);
        try {
          final ok = await _streamToAsciiBurst(
            rawBytes,
            isVendorHid: false,
            onChunkSent: (sent) {
              _sentJobOps = sent;
              _sendProgress = (sent / totalBytes).clamp(0.0, 1.0);
            },
          );
          if (!ok) return false;
        } finally {
          await _setHighPriorityConnection(false);
        }

        if (waitUntilIdle && !_abortFlag && isConnected) {
          await Future.delayed(const Duration(milliseconds: 120));
          final idleOk = await waitForDongleIdle();
          if (!idleOk) return false;
        }
        return !_abortFlag && isConnected;
      }

      // ---- LEGACY FALLBACK PATH (v0.1.x / v0.2.x firmware without ASCII_BURST) ----
      if (_controlChar != null) {
        await _controlChar!.write(
          IhProtocol.buildSetDelayControl(
            pressMs.clamp(5, 200),
            gapMs.clamp(5, 500),
          ),
          withoutResponse: false,
        );
      }

      final encoded = HangulHidEncoder.encodeText(
        script,
        initialIme: ensureEnglish ? _initialIme : ImeMode.english,
        imeSwitchKey: _imeSwitchKey,
        pressMs: pressMs.clamp(5, 200),
        gapMs: gapMs.clamp(5, 500),
        imeGapMs: _imeGapMs,
        enterGapMs: enterGapMs,
        ensureCapsOff: _ensureCapsOff,
        restoreInitialIme: ensureEnglish ? _restoreInitialIme : false,
      );

      if (encoded.ops.isEmpty) return true;

      final maxPayload = (_negotiatedMtu - 3).clamp(20, 200);
      final chunks = HangulHidEncoder.packIntoChunks(
        encoded.ops,
        maxPayloadBytes: maxPayload,
        maxOpsPerChunk: 40,
      );

      var sentOps = 0;
      final totalOps = encoded.ops.length;
      _totalJobOps = totalOps;
      _sentJobOps = 0;
      _avgMsPerOp = totalOps > 0
          ? (encoded.estimatedDuration.inMilliseconds / totalOps)
          : (pressMs + gapMs + 2).toDouble();
      notifyListeners();

      for (final chunk in chunks) {
        if (_abortFlag || !isConnected) return false;

        var waitTicks = 0;
        while (!_abortFlag &&
            isConnected &&
            _status.queueFree < chunk.opCount + 64) {
          if (waitTicks % 5 == 0 && _controlChar != null) {
            try {
              await _controlChar!.write(
                IhProtocol.buildPingStatusControl(),
                withoutResponse: false,
              );
            } catch (_) {}
          }
          await Future.delayed(const Duration(milliseconds: 100));
          waitTicks++;
        }
        if (_abortFlag || !isConnected) return false;

        await _hidCmdChar!.write(chunk.payload, withoutResponse: false);
        sentOps += chunk.opCount;
        _sentJobOps = sentOps;
        _sendProgress = (sentOps / totalOps).clamp(0.0, 1.0);
        notifyListeners();

        await Future.delayed(const Duration(milliseconds: 25));
      }

      if (waitUntilIdle && !_abortFlag && isConnected) {
        await Future.delayed(const Duration(milliseconds: 120));
        final idleOk = await waitForDongleIdle();
        if (!idleOk) return false;
      }

      return !_abortFlag && isConnected;
    } catch (e) {
      _lastError = '배치 전송 오류: $e';
      return false;
    } finally {
      _isSending = false;
      await _syncDefaultDelaysToDongle();
      await _setWakelock(false);
      notifyListeners();
    }
  }

  /// Two-stage autonomous transfer for Windows PowerShell WinForms TextBox mode:
  /// - Stage 1 (`HID_CMD` Priority 1, rock-solid 10/12ms): types the short WinForms
  ///   popup command into PowerShell + presses Enter + executes `OP_DELAY(stageDelayMs)`
  ///   while the native Win32 TextBox pops up and grabs focus.
  /// - Stage 2 (`ASCII_BURST` Priority 2, 64KB spool): blasts the entire Base64 payload
  ///   straight into the native Win32 TextBox (zero ConPTY/PSReadLine!) + final Enter.
  /// Because ESP32-S3 drains Priority 1 (`queue_`) strictly before Priority 2 (`burstBuf_`),
  /// both stages load into dongle RAM in ~3 seconds and execute 100% autonomously!
  Future<bool> sendTwoStageAsciiScript({
    required String stage1Command,
    required int stageDelayMs,
    required String stage2BurstPayload,
    required int burstPressMs,
    required int burstGapMs,
    required int burstEnterGapMs,
    bool rollover = false,
    int stage1PressMs = 10,
    int stage1GapMs = 12,
    bool ensureEnglish = true,
    bool waitUntilIdle = true,
  }) async {
    if (!isConnected || _hidCmdChar == null) {
      _lastError = '먼저 InvisibleHand 동글을 연결해 주세요.';
      notifyListeners();
      return false;
    }

    _lastError = null;
    _abortFlag = false;
    _isSending = true;
    _sendProgress = 0.0;
    notifyListeners();

    await _setWakelock(true);
    try {
      // Configure Stage-1 HID_CMD safe speed & Stage-2 ASCII_BURST turbo speed
      if (_controlChar != null) {
        await _controlChar!.write(
          IhProtocol.buildSetDelayControl(
            stage1PressMs.clamp(5, 200),
            stage1GapMs.clamp(5, 500),
          ),
          withoutResponse: false,
        );
        if (_asciiBurstChar != null) {
          await _controlChar!.write(
            IhProtocol.buildSetBurstTimingControl(
              burstPressMs,
              burstGapMs,
              burstEnterGapMs,
              rollover: rollover,
            ),
            withoutResponse: false,
          );
        }
      }

      // Encode Stage-1 command + popup startup delay onto Priority-1 HID_CMD queue
      final encoded1 = HangulHidEncoder.encodeText(
        stage1Command,
        initialIme: ensureEnglish ? _initialIme : ImeMode.english,
        imeSwitchKey: _imeSwitchKey,
        pressMs: stage1PressMs,
        gapMs: stage1GapMs,
        imeGapMs: _imeGapMs,
        enterGapMs: 60,
        ensureCapsOff: _ensureCapsOff,
        restoreInitialIme: false,
      );
      final stage1Ops = <EncodedHidOp>[
        ...encoded1.ops,
        EncodedHidOp.delay(stageDelayMs.clamp(500, 5000)),
      ];

      final stage2Bytes = utf8.encode(stage2BurstPayload.replaceAll('\r', ''));
      final totalUnits = stage1Ops.length + stage2Bytes.length;
      _totalJobOps = totalUnits;
      _sentJobOps = 0;
      _avgMsPerOp = rollover
          ? (1.2 + burstPressMs)
          : (2.0 + burstPressMs + burstGapMs);
      notifyListeners();

      final maxPayload = (_negotiatedMtu - 3).clamp(20, 200);
      final stage1Chunks = HangulHidEncoder.packIntoChunks(
        stage1Ops,
        maxPayloadBytes: maxPayload,
        maxOpsPerChunk: 40,
      );

      var sentUnits = 0;
      for (final chunk in stage1Chunks) {
        if (_abortFlag || !isConnected) return false;

        var waitTicks = 0;
        while (!_abortFlag &&
            isConnected &&
            _status.queueFree < chunk.opCount + 64) {
          if (waitTicks % 4 == 0 && _controlChar != null) {
            try {
              await _controlChar!.write(
                IhProtocol.buildPingStatusControl(),
                withoutResponse: false,
              );
            } catch (_) {}
          }
          await Future.delayed(const Duration(milliseconds: 100));
          waitTicks++;
        }
        if (_abortFlag || !isConnected) return false;

        await _hidCmdChar!.write(chunk.payload, withoutResponse: false);
        sentUnits += chunk.opCount;
        _sentJobOps = sentUnits;
        _sendProgress =
            totalUnits > 0 ? (sentUnits / totalUnits).clamp(0.0, 1.0) : 1.0;
        notifyListeners();
      }

      if (_asciiBurstChar != null) {
        // Stage 2: Load entire Base64 payload into Priority-2 64KB ASCII_BURST spool
        final baseSent = sentUnits;
        await _setHighPriorityConnection(true);
        try {
          final ok = await _streamToAsciiBurst(
            Uint8List.fromList(stage2Bytes),
            isVendorHid: false,
            onChunkSent: (sent) {
              sentUnits = baseSent + sent;
              _sentJobOps = sentUnits;
              _sendProgress =
                  totalUnits > 0 ? (sentUnits / totalUnits).clamp(0.0, 1.0) : 1.0;
            },
          );
          if (!ok) return false;
        } finally {
          await _setHighPriorityConnection(false);
        }
      } else {
        // Legacy v1 fallback without ASCII_BURST
        final encoded2 = HangulHidEncoder.encodeText(
          stage2BurstPayload,
          initialIme: ImeMode.english,
          imeSwitchKey: _imeSwitchKey,
          pressMs: burstPressMs.clamp(5, 200),
          gapMs: burstGapMs.clamp(5, 500),
          imeGapMs: _imeGapMs,
          enterGapMs: burstEnterGapMs,
          ensureCapsOff: false,
          restoreInitialIme: false,
        );
        final stage2Chunks = HangulHidEncoder.packIntoChunks(
          encoded2.ops,
          maxPayloadBytes: maxPayload,
          maxOpsPerChunk: 40,
        );
        for (final chunk in stage2Chunks) {
          if (_abortFlag || !isConnected) return false;
          var waitTicks = 0;
          while (!_abortFlag &&
              isConnected &&
              _status.queueFree < chunk.opCount + 64) {
            if (waitTicks % 5 == 0 && _controlChar != null) {
              try {
                await _controlChar!.write(
                  IhProtocol.buildPingStatusControl(),
                  withoutResponse: false,
                );
              } catch (_) {}
            }
            await Future.delayed(const Duration(milliseconds: 100));
            waitTicks++;
          }
          if (_abortFlag || !isConnected) return false;
          await _hidCmdChar!.write(chunk.payload, withoutResponse: false);
          sentUnits += chunk.opCount;
          _sentJobOps = sentUnits;
          _sendProgress =
              totalUnits > 0 ? (sentUnits / totalUnits).clamp(0.0, 1.0) : 1.0;
          notifyListeners();
          await Future.delayed(const Duration(milliseconds: 25));
        }
      }

      if (waitUntilIdle && !_abortFlag && isConnected) {
        await Future.delayed(const Duration(milliseconds: 120));
        final idleOk = await waitForDongleIdle();
        if (!idleOk) return false;
      }
      return !_abortFlag && isConnected;
    } catch (e) {
      _lastError = '2단계 배치 전송 오류: $e';
      return false;
    } finally {
      _isSending = false;
      if (waitUntilIdle) {
        await _syncDefaultDelaysToDongle();
      }
      await _setWakelock(false);
      notifyListeners();
    }
  }

  /// High-speed Vendor HID Binary Stream (10-30 KB/s, unlimited file size!):
  /// 1. Types [receiverScript] via Priority-1 `HID_CMD` at rock-solid 8/10ms into PowerShell.
  /// 2. Arms `CTRL_START_RAW_HID(binaryData.length)` so once Stage-1 finishes typing and PC
  ///    sends `"IHGO"` on Vendor HID Report ID 6, the dongle streams raw binary packets.
  /// 3. Streams raw [binaryData] continuously into `ASCII_BURST` ring buffer with flow control.
  Future<bool> sendVendorHidBatch({
    required String receiverScript,
    required Uint8List binaryData,
    bool ensureEnglish = true,
  }) async {
    if (!isConnected ||
        _hidCmdChar == null ||
        _controlChar == null ||
        _asciiBurstChar == null) {
      _lastError = 'Vendor HID를 지원하는 동글(v0.5.0+)에 먼저 연결해 주세요.';
      notifyListeners();
      return false;
    }
    if (binaryData.isEmpty) return true;

    _lastError = null;
    _abortFlag = false;
    _isSending = true;
    _sendProgress = 0.0;
    notifyListeners();

    await _setWakelock(true);
    try {
      // Stage 1: Type compact PowerShell Vendor HID receiver via HID_CMD at safe 8/10ms
      await _controlChar!.write(
        IhProtocol.buildSetDelayControl(8, 10),
        withoutResponse: false,
      );

      final encoded1 = HangulHidEncoder.encodeText(
        receiverScript,
        initialIme: ensureEnglish ? _initialIme : ImeMode.english,
        imeSwitchKey: _imeSwitchKey,
        pressMs: 8,
        gapMs: 10,
        imeGapMs: _imeGapMs,
        enterGapMs: 60,
        ensureCapsOff: _ensureCapsOff,
        restoreInitialIme: false,
      );

      // Phase 1 (Stage 1): Track exact keystroke progress while typing receiver script
      final stage1TotalOps = encoded1.ops.length;
      _isVendorHidStreaming = false;
      _vendorHidTracker.reset();
      _totalJobOps = stage1TotalOps;
      _sentJobOps = 0;
      _avgMsPerOp = 21.0; // 8ms press + 10ms gap + ~3ms Shift settle
      notifyListeners();

      final maxPayload = (_negotiatedMtu - 3).clamp(20, 200);
      final stage1Chunks = HangulHidEncoder.packIntoChunks(
        encoded1.ops,
        maxPayloadBytes: maxPayload,
        maxOpsPerChunk: 40,
      );

      var sentOps = 0;
      var lastStage1Notify = DateTime.now();
      for (final chunk in stage1Chunks) {
        if (_abortFlag || !isConnected) return false;

        var waitTicks = 0;
        while (!_abortFlag &&
            isConnected &&
            _status.queueFree < chunk.opCount + 64) {
          if (waitTicks % 4 == 0) {
            try {
              await _controlChar!.write(
                IhProtocol.buildPingStatusControl(),
                withoutResponse: false,
              );
            } catch (_) {}
          }
          await Future.delayed(const Duration(milliseconds: 100));
          waitTicks++;
        }
        if (_abortFlag || !isConnected) return false;

        await _hidCmdChar!.write(chunk.payload, withoutResponse: false);
        sentOps += chunk.opCount;
        _sentJobOps = sentOps;
        _sendProgress = stage1TotalOps > 0
            ? (sentOps / stage1TotalOps).clamp(0.0, 1.0)
            : 1.0;
        final now = DateTime.now();
        if (sentOps >= stage1TotalOps ||
            now.difference(lastStage1Notify).inMilliseconds >= 150) {
          lastStage1Notify = now;
          notifyListeners();
        }
      }

      // Stage 2: Arm Raw Vendor HID mode on dongle (executes strictly AFTER Stage-1 queue drains!)
      await _controlChar!.write(
        IhProtocol.buildStartRawHidControl(binaryData.length),
        withoutResponse: false,
      );

      // Phase 2 (Stage 3): Stream raw binary archive bytes via pipelined WRITE_NR + live EMA ETA
      _isVendorHidStreaming = true;
      _vendorHidTracker.start(binaryData.length);
      _sendProgress = 0.0;
      notifyListeners();

      await _setHighPriorityConnection(true);
      try {
        final ok = await _streamToAsciiBurst(
          binaryData,
          isVendorHid: true,
          onChunkSent: (sent) {
            _sendProgress = (sent / binaryData.length).clamp(0.0, 1.0);
          },
        );
        if (!ok) return false;
      } finally {
        await _setHighPriorityConnection(false);
      }

      // Wait for dongle to finish transmitting all packets + EOF to PC
      await Future.delayed(const Duration(milliseconds: 150));
      return await waitForDongleIdle(timeout: const Duration(minutes: 5));
    } catch (e) {
      _lastError = 'Vendor HID 전송 오류: $e';
      try {
        await _controlChar?.write(
          IhProtocol.buildStopRawHidControl(),
          withoutResponse: false,
        );
      } catch (_) {}
      return false;
    } finally {
      _isSending = false;
      _isVendorHidStreaming = false;
      await _syncDefaultDelaysToDongle();
      await _setWakelock(false);
      notifyListeners();
    }
  }

  /// Encodes [text] (Korean + English + punctuation) and streams it to the dongle
  /// with queue flow control.
  Future<void> sendText(String text) async {
    if (!isConnected || _hidCmdChar == null) {
      _lastError = '먼저 InvisibleHand 동글을 연결해 주세요.';
      notifyListeners();
      return;
    }
    if (text.isEmpty) return;

    _lastError = null;
    _infoMessage = null;
    _abortFlag = false;
    _isSending = true;
    _sendProgress = 0.0;
    notifyListeners();

    await _setWakelock(true);
    try {
      await _syncDefaultDelaysToDongle();

      final encoded = HangulHidEncoder.encodeText(
        text,
        initialIme: _initialIme,
        imeSwitchKey: _imeSwitchKey,
        pressMs: _pressMs,
        gapMs: _gapMs,
        imeGapMs: _imeGapMs,
        enterGapMs: _enterGapMs,
        ensureCapsOff: _ensureCapsOff,
        restoreInitialIme: _restoreInitialIme,
      );

      if (encoded.ops.isEmpty) {
        _infoMessage = '전송 가능한 문자가 없습니다.';
        _isSending = false;
        notifyListeners();
        return;
      }

      final maxPayload = (_negotiatedMtu - 3).clamp(20, 200);
      final chunks = HangulHidEncoder.packIntoChunks(
        encoded.ops,
        maxPayloadBytes: maxPayload,
        maxOpsPerChunk: 32,
      );

      var sentOps = 0;
      final totalOps = encoded.ops.length;
      _totalJobOps = totalOps;
      _sentJobOps = 0;
      _avgMsPerOp = totalOps > 0
          ? (encoded.estimatedDuration.inMilliseconds / totalOps)
          : (_pressMs + _gapMs + 2).toDouble();
      notifyListeners();

      for (final chunk in chunks) {
        if (_abortFlag || !isConnected) break;

        // Strict flow control for arbitrarily large documents (e.g. long Markdown files):
        // Never overflow the dongle's ring buffer; actively ping STATUS every 500ms while waiting.
        var waitTicks = 0;
        while (!_abortFlag &&
            isConnected &&
            _status.queueFree < chunk.opCount + 64) {
          if (waitTicks % 5 == 0 && _controlChar != null) {
            try {
              await _controlChar!.write(
                IhProtocol.buildPingStatusControl(),
                withoutResponse: false,
              );
            } catch (_) {}
          }
          await Future.delayed(const Duration(milliseconds: 100));
          waitTicks++;
        }
        if (_abortFlag || !isConnected) break;

        await _hidCmdChar!.write(chunk.payload, withoutResponse: false);
        sentOps += chunk.opCount;
        _sentJobOps = sentOps;
        _sendProgress = (sentOps / totalOps).clamp(0.0, 1.0);
        notifyListeners();

        // Gentle pacing between BLE writes so USB HID task stays completely unstressed
        await Future.delayed(const Duration(milliseconds: 35));
      }

      if (!_abortFlag) {
        if (!_restoreInitialIme) {
          _initialIme = encoded.finalIme;
          _osInitialIme[_targetOs] = encoded.finalIme;
          await _saveSettings();
        }
        final skippedNote = encoded.skippedChars > 0
            ? ' (미지원 문자 ${encoded.skippedChars}자 생략)'
            : '';
        _infoMessage = '전송 완료! (${encoded.ops.length}키)$skippedNote';
      }
    } catch (e) {
      _lastError = '전송 오류: $e';
    } finally {
      _isSending = false;
      await _setWakelock(false);
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _connSub?.cancel();
    _statusSub?.cancel();
    _mtuSub?.cancel();
    super.dispose();
  }
}

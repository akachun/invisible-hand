import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  ConnectionPhase _phase = ConnectionPhase.disconnected;
  ConnectionPhase get phase => _phase;

  BluetoothDevice? _device;
  BluetoothDevice? get device => _device;

  BluetoothCharacteristic? _hidCmdChar;
  BluetoothCharacteristic? _controlChar;
  BluetoothCharacteristic? _statusChar;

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

  bool _abortFlag = false;
  double _sendProgress = 0.0;
  double get sendProgress => _sendProgress;

  int _totalJobOps = 0;
  int _sentJobOps = 0;
  double _avgMsPerOp = 35.0;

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

  /// Live estimated remaining time combining unsent app ops + dongle's queued ops.
  Duration get estimatedRemainingDuration {
    final unsentOps =
        _isSending ? (_totalJobOps - _sentJobOps).clamp(0, _totalJobOps) : 0;
    final donglePendingOps = _status.queueUsed;
    final remainingOps = unsentOps + donglePendingOps;
    if (remainingOps <= 0) return Duration.zero;
    return Duration(milliseconds: (remainingOps * _avgMsPerOp).round());
  }

  /// Overall progress (0.0..1.0) reflecting both BLE streaming and dongle typing queue.
  double get overallTypingProgress {
    if (_totalJobOps <= 0) return _sendProgress;
    final unsentOps =
        _isSending ? (_totalJobOps - _sentJobOps).clamp(0, _totalJobOps) : 0;
    final remaining = (unsentOps + _status.queueUsed).clamp(0, _totalJobOps);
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

  String? _lastDeviceId;
  String? get lastDeviceId => _lastDeviceId;

  StreamSubscription<List<ScanResult>>? _scanSub;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  StreamSubscription<List<int>>? _statusSub;
  StreamSubscription<int>? _mtuSub;

  bool get isConnected =>
      _phase == ConnectionPhase.connected && _hidCmdChar != null;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _lastDeviceId = prefs.getString(_prefLastDeviceId);

    final osIndex = prefs.getInt(_prefTargetOs);
    if (osIndex != null && osIndex >= 0 && osIndex < TargetOs.values.length) {
      _targetOs = TargetOs.values[osIndex];
    }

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

    _pressMs = prefs.getInt(_prefPressMs) ?? TypingProfile.normal.pressMs;
    _gapMs = prefs.getInt(_prefGapMs) ?? TypingProfile.normal.gapMs;
    _imeGapMs = prefs.getInt(_prefImeGapMs) ?? TypingProfile.normal.imeGapMs;
    _enterGapMs =
        prefs.getInt(_prefEnterGapMs) ?? TypingProfile.normal.enterGapMs;
    _restoreInitialIme = prefs.getBool(_prefRestoreIme) ?? true;
    _ensureCapsOff =
        prefs.getBool(_prefEnsureCapsOff) ?? (_targetOs == TargetOs.windows);

    notifyListeners();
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
  }

  Future<void> setTargetOs(TargetOs os) async {
    _targetOs = os;
    _imeSwitchKey = os.defaultImeKey;
    _ensureCapsOff = (os == TargetOs.windows);
    notifyListeners();
    await _saveSettings();
  }

  Future<void> setImeSwitchKey(ImeSwitchKey key) async {
    _imeSwitchKey = key;
    notifyListeners();
    await _saveSettings();
  }

  Future<void> setInitialIme(ImeMode mode) async {
    _initialIme = mode;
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
        mtu: Platform.isAndroid ? 256 : null,
      );

      _connSub?.cancel();
      _connSub = target.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected) {
          _handleDisconnected();
        }
      });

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
      _controlChar = null;
      _statusChar = null;

      for (final c in ihService.characteristics) {
        final u = c.uuid.str.toLowerCase();
        if (u == IhProtocol.charHidCmdUuid) _hidCmdChar = c;
        if (u == IhProtocol.charControlUuid) _controlChar = c;
        if (u == IhProtocol.charStatusUuid) _statusChar = c;
      }

      if (_hidCmdChar == null || _controlChar == null) {
        throw Exception('필수 GATT 특성(HID_CMD/CONTROL)이 누락되었습니다.');
      }

      if (_statusChar != null) {
        await _statusChar!.setNotifyValue(true);
        await _statusSub?.cancel();
        _statusSub = _statusChar!.onValueReceived.listen((bytes) {
          if (bytes.length >= 8) {
            _status = DongleStatus.fromBytes(bytes);
            notifyListeners();
          }
        });

        try {
          final initialBytes = await _statusChar!.read();
          if (initialBytes.length >= 8) {
            _status = DongleStatus.fromBytes(initialBytes);
          }
        } catch (_) {
          // Ignore initial read failure; notifications will arrive shortly
        }
      }

      _phase = ConnectionPhase.connected;
      _infoMessage = '연결 완료!';
      _lastDeviceId = target.remoteId.str;

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefLastDeviceId, _lastDeviceId!);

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
    _controlChar = null;
    _statusChar = null;
    _device = null;
    _isSending = false;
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
    _sendProgress = 0.0;
    _totalJobOps = 0;
    _sentJobOps = 0;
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

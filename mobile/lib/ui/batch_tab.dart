import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../batch/batch_transfer.dart';
import '../ble/dongle_controller.dart';
import '../protocol/hangul_encoder.dart';
import '../protocol/hid_protocol.dart';

class BatchTransferTab extends StatefulWidget {
  const BatchTransferTab({
    super.key,
    required this.controller,
    required this.onEnterDimMode,
  });

  final DongleController controller;
  final VoidCallback onEnterDimMode;

  @override
  State<BatchTransferTab> createState() => _BatchTransferTabState();
}

class _BatchTransferTabState extends State<BatchTransferTab> {
  final TextEditingController _dirController = TextEditingController(
    text: BatchTransferBuilder.defaultOutputDirName(),
  );

  List<BatchFileItem> _files = [];
  BatchPlan? _plan;
  BatchShell _shell = BatchShell.windowsPowerShell;
  BatchSpeedProfile _speed = BatchSpeedProfile.fast;
  int _chunkSizeChars = BatchTransferBuilder.defaultChunkBase64Chars;

  bool _runningBatch = false;
  bool _initSent = false;
  bool _finalized = false;
  String? _batchStatus;
  String? _batchError;
  DateTime? _transferStartedAt;
  Timer? _uiTicker;
  bool _showCommandPreview = false;
  bool _showChunkChips = false;
  bool _sortBySize = true;
  bool _useVendorHid = true;
  bool _vendorHidLoadedInShell = false;

  String _formatClock(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  void _applyFileSort() {
    if (_sortBySize) {
      _files.sort((a, b) => b.size.compareTo(a.size));
    } else {
      _files.sort((a, b) => a.path.compareTo(b.path));
    }
  }

  DongleController get _ctrl => widget.controller;

  @override
  void initState() {
    super.initState();
    _shell = _ctrl.targetOs == TargetOs.macos
        ? BatchShell.macosTerminal
        : BatchShell.windowsPowerShell;
    _ctrl.addListener(_onCtrlChanged);
    _uiTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted &&
          (_runningBatch ||
              _ctrl.isVendorHidStreaming ||
              _ctrl.status.burstUsed > 0)) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _uiTicker?.cancel();
    _ctrl.removeListener(_onCtrlChanged);
    _dirController.dispose();
    super.dispose();
  }

  void _onCtrlChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _pickZipFile() async {
    _batchError = null;
    _batchStatus = null;
    try {
      final picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['zip'],
      );
      if (picked == null) return;

      final bytes = await picked.readAsBytes();
      if (bytes.isEmpty) {
        setState(() => _batchError = 'ZIP 파일을 읽을 수 없습니다.');
        return;
      }

      final items = BatchTransferBuilder.inspectZipBytes(bytes);
      if (items.isEmpty) {
        setState(() => _batchError = 'ZIP 내부에 유효한 파일이 없습니다.');
        return;
      }

      _files = items;
      _dirController.text = BatchTransferBuilder.defaultOutputDirName();
      _rebuildPlan();
    } catch (e) {
      setState(() => _batchError = 'ZIP 열기 실패: $e');
    }
  }

  Future<void> _pickMultipleFiles() async {
    _batchError = null;
    _batchStatus = null;
    try {
      final pickedFiles = await FilePicker.pickFiles();
      if (pickedFiles.isEmpty) return;

      final items = <BatchFileItem>[];
      final usedNames = <String>{};
      for (final f in pickedFiles) {
        final bytes = await f.readAsBytes();
        var name = BatchTransferBuilder.sanitizePath(f.name) ?? 'file.bin';
        if (!usedNames.add(name)) {
          name = '${usedNames.length}_$name';
        }
        items.add(BatchFileItem(path: name, bytes: bytes));
      }

      if (items.isEmpty) {
        setState(() => _batchError = '선택한 파일을 읽을 수 없습니다.');
        return;
      }

      _files = items;
      _dirController.text = BatchTransferBuilder.defaultOutputDirName();
      _rebuildPlan();
    } catch (e) {
      setState(() => _batchError = '파일 선택 실패: $e');
    }
  }

  void _rebuildPlan() {
    _initSent = false;
    _finalized = false;
    _batchError = null;
    _batchStatus = null;

    if (_files.where((f) => f.selected).isEmpty) {
      setState(() => _plan = null);
      return;
    }

    try {
      final plan = BatchTransferBuilder.buildPlan(
        files: _files,
        shell: _shell,
        outputDir: _dirController.text,
        chunkBase64Chars: _chunkSizeChars,
      );
      setState(() {
        _plan = plan;
        _showChunkChips = plan.chunks.length <= 12;
      });
    } catch (e) {
      setState(() {
        _plan = null;
        _batchError = '배치 생성 오류: $e';
      });
    }
  }

  Duration _estimateScriptDuration(String script) {
    if (_ctrl.supportsAsciiBurst || !_ctrl.isConnected) {
      return BatchTransferBuilder.estimateBurstDuration(script, _speed);
    }
    final res = HangulHidEncoder.encodeText(
      script,
      initialIme: ImeMode.english,
      imeSwitchKey: _ctrl.imeSwitchKey,
      pressMs: _speed.pressMs.clamp(5, 200),
      gapMs: _speed.gapMs.clamp(5, 500),
      imeGapMs: _ctrl.imeGapMs,
      enterGapMs: _speed.enterGapMs,
    );
    return res.estimatedDuration;
  }

  /// High-speed Vendor HID Binary Stream (10-30 KB/s, unlimited file size!):
  /// Types the compact C# `IH.V` receiver once (or quick 380-char invoke if already loaded),
  /// then streams raw compressed `.tar.bz2`/`.tar.gz` bytes directly over Vendor HID Report ID 6!
  Future<void> _runVendorHidTransfer() async {
    final plan = _plan;
    if (plan == null || !_ctrl.isConnected || _runningBatch) return;
    final script = _vendorHidLoadedInShell
        ? plan.vendorHidQuickScript
        : plan.vendorHidReceiverScript;
    if (script == null) return;

    final startedAt = DateTime.now();
    final startLabel = _formatClock(startedAt);
    setState(() {
      _runningBatch = true;
      _batchError = null;
      _transferStartedAt = startedAt;
      _initSent = false;
      _finalized = false;
      for (final c in plan.chunks) {
        c.state = BatchChunkState.sending;
      }
      _batchStatus = _vendorHidLoadedInShell
          ? '[$startLabel 시작] 초고속 Vendor HID 바이너리 전송 중 (${BatchTransferBuilder.formatBytes(plan.compressedBytes)})...'
          : '[$startLabel 시작] 1단계: PowerShell Vendor HID 수신기 로드 중 (~45초) → 완료 즉시 바이너리 고속 전송...';
    });

    try {
      final ok = await _ctrl.sendVendorHidBatch(
        receiverScript: script,
        binaryData: plan.archiveBytes,
        ensureEnglish: true,
      );

      if (!ok) {
        setState(() {
          for (final c in plan.chunks) {
            c.state = BatchChunkState.failed;
          }
          _batchError =
              _ctrl.lastError ?? 'Vendor HID 전송이 중단되었습니다. (보안 정책으로 차단 시 옵션을 끄고 키보드 모드를 사용해 주세요.)';
        });
        return;
      }

      final elapsed = DateTime.now().difference(startedAt);
      final elapsedSec = elapsed.inMilliseconds / 1000.0;
      final avgSpeed = elapsedSec > 0.1
          ? LiveThroughputTracker.formatSpeed(plan.compressedBytes / elapsedSec)
          : '';
      setState(() {
        _initSent = true;
        _finalized = true;
        _vendorHidLoadedInShell = true;
        for (final c in plan.chunks) {
          c.state = BatchChunkState.done;
        }
        _batchStatus =
            '[$startLabel 시작 · 총 ${HangulHidEncoder.formatDurationKo(elapsed)} 소요'
            '${avgSpeed.isNotEmpty ? ' · 평균 $avgSpeed' : ''}] '
            'Vendor HID 바이너리 전송 완료! PC에서 "OK_EXTRACTED: ${plan.outputDir}"를 확인하세요.';
      });
    } finally {
      if (mounted) setState(() => _runningBatch = false);
    }
  }

  Duration _estimateVendorHidDuration(BatchPlan plan) {
    final scriptLen = _vendorHidLoadedInShell
        ? (plan.vendorHidQuickScript?.length ?? 380)
        : (plan.vendorHidReceiverScript?.length ?? 2800);
    // Stage-1 typing at 8/10ms (~22ms/char) + ~2s C# compile + BLE/HID binary stream (~10KB/s)
    final stage1Sec = (scriptLen * 0.022).round() + (_vendorHidLoadedInShell ? 1 : 2);
    final binarySec = (plan.compressedBytes / 10240).ceil().clamp(1, 3600);
    return Duration(seconds: stage1Sec + binarySec);
  }

  /// Autonomous 64KB Spool Mode: pushes entire script into ESP32-S3 RAM in seconds,
  /// allowing the user to lock/turn off the phone screen while the dongle finishes solo!
  Future<void> _runAutonomousSpool() async {
    final plan = _plan;
    if (plan == null || !_ctrl.isConnected || _runningBatch) return;

    final startedAt = DateTime.now();
    final startLabel = _formatClock(startedAt);
    setState(() {
      _runningBatch = true;
      _batchError = null;
      _transferStartedAt = startedAt;
      _initSent = false;
      _finalized = false;
      for (final c in plan.chunks) {
        c.state = BatchChunkState.sending;
      }
      _batchStatus = '[$startLabel 시작] 동글 64KB 버퍼로 전체 작업 고속 적재 중...';
    });

    try {
      final bool ok;
      if (plan.autonomousSetupCommand != null &&
          plan.autonomousBurstPayload != null) {
        ok = await _ctrl.sendTwoStageAsciiScript(
          stage1Command: plan.autonomousSetupCommand!,
          stageDelayMs: plan.autonomousDelayMs,
          stage2BurstPayload: plan.autonomousBurstPayload!,
          burstPressMs: _speed.pressMs,
          burstGapMs: _speed.gapMs,
          burstEnterGapMs: _speed.enterGapMs,
          rollover: _speed.rollover,
          ensureEnglish: true,
          waitUntilIdle: false, // Return immediately once spooled to dongle RAM!
        );
      } else {
        ok = await _ctrl.sendAsciiScript(
          plan.fullScript,
          pressMs: _speed.pressMs,
          gapMs: _speed.gapMs,
          enterGapMs: _speed.enterGapMs,
          rollover: _speed.rollover,
          ensureEnglish: true,
          waitUntilIdle: false, // Return immediately once spooled to dongle RAM!
        );
      }

      if (!ok) {
        setState(() {
          for (final c in plan.chunks) {
            c.state = BatchChunkState.failed;
          }
          _batchError = '동글 스풀 적재 중 중단되었습니다.';
        });
        return;
      }

      setState(() {
        _initSent = true;
        _finalized = true;
        for (final c in plan.chunks) {
          c.state = BatchChunkState.done;
        }
        final loadSec = DateTime.now().difference(startedAt).inSeconds;
        _batchStatus =
            '[$startLabel 시작 · 스풀 적재 ${loadSec}초 완료] 이제 폰 화면을 꺼도 동글이 끝까지 단독 타이핑합니다. (PC 완료 시 소요시간 & 속도 자동 출력)';
      });
    } finally {
      if (mounted) setState(() => _runningBatch = false);
    }
  }

  Duration _estimateTotalPlanDuration(BatchPlan plan) {
    if (plan.autonomousSetupCommand != null &&
        plan.autonomousBurstPayload != null) {
      final stage1Ms = plan.autonomousSetupCommand!.length * 26 +
          plan.autonomousDelayMs;
      final stage2Ms =
          _estimateScriptDuration(plan.autonomousBurstPayload!).inMilliseconds;
      return Duration(milliseconds: stage1Ms + stage2Ms);
    }
    var totalMs = _estimateScriptDuration(plan.initCommand).inMilliseconds +
        _estimateScriptDuration(plan.finalizeCommand).inMilliseconds +
        600; // pause between init / chunks / finalize
    for (final c in plan.chunks) {
      totalMs += _estimateScriptDuration(c.command).inMilliseconds + 350;
    }
    return Duration(milliseconds: totalMs);
  }

  Duration _estimateRemainingPlanDuration(BatchPlan plan) {
    var totalMs = 0;
    if (!_initSent) {
      totalMs += _estimateScriptDuration(plan.initCommand).inMilliseconds + 300;
    }
    for (final c in plan.chunks) {
      if (c.state != BatchChunkState.done) {
        totalMs += _estimateScriptDuration(c.command).inMilliseconds + 350;
      }
    }
    if (!_finalized) {
      totalMs +=
          _estimateScriptDuration(plan.finalizeCommand).inMilliseconds + 300;
    }
    return Duration(milliseconds: totalMs);
  }

  Future<void> _runBatch({required bool resumeOnly}) async {
    final plan = _plan;
    if (plan == null || !_ctrl.isConnected || _runningBatch) return;

    final startedAt = DateTime.now();
    final startLabel = _formatClock(startedAt);
    setState(() {
      _runningBatch = true;
      _batchError = null;
      _transferStartedAt = startedAt;
      _batchStatus = '[$startLabel 시작] 배치 전송 준비 중...';
      if (!resumeOnly) {
        _initSent = false;
        _finalized = false;
        for (final c in plan.chunks) {
          c.state = BatchChunkState.pending;
        }
      }
    });

    try {
      // 1) Init (always safe non-rollover speed in terminal prompt)
      if (!_initSent) {
        setState(() => _batchStatus = '임시 파일 정리 명령 전송 중...');
        final ok = await _ctrl.sendAsciiScript(
          plan.initCommand,
          pressMs: _speed.pressMs < 6 ? 6 : _speed.pressMs,
          gapMs: _speed.gapMs < 8 ? 8 : _speed.gapMs,
          enterGapMs: _speed.enterGapMs,
          rollover: false,
          ensureEnglish: true,
        );
        if (!ok) {
          setState(() => _batchError = '초기화 단계에서 중단되었습니다.');
          return;
        }
        _initSent = true;
        await Future.delayed(const Duration(milliseconds: 300));
      }

      // 2) Chunks
      for (final chunk in plan.chunks) {
        if (resumeOnly && chunk.state == BatchChunkState.done) continue;

        setState(() {
          chunk.state = BatchChunkState.sending;
          _batchStatus =
              '청크 ${chunk.index}/${plan.chunks.length} 전송 중 (${chunk.fileName})...';
        });

        final bool ok;
        if (chunk.popupSetupCommand != null && chunk.popupPayload != null) {
          ok = await _ctrl.sendTwoStageAsciiScript(
            stage1Command: chunk.popupSetupCommand!,
            stageDelayMs: chunk.popupDelayMs,
            stage2BurstPayload: chunk.popupPayload!,
            burstPressMs: _speed.pressMs,
            burstGapMs: _speed.gapMs,
            burstEnterGapMs: _speed.enterGapMs,
            rollover: _speed.rollover,
            ensureEnglish: false, // already English from init
          );
        } else {
          ok = await _ctrl.sendAsciiScript(
            chunk.command,
            pressMs: _speed.pressMs,
            gapMs: _speed.gapMs,
            enterGapMs: _speed.enterGapMs,
            rollover: _speed.rollover,
            ensureEnglish: false, // already English from init
          );
        }

        if (!ok) {
          setState(() {
            chunk.state = BatchChunkState.failed;
            _batchError =
                '청크 #${chunk.index}에서 중단되었습니다. "이어서 전송"으로 #${chunk.index}부터 재개할 수 있습니다.';
          });
          return;
        }

        setState(() => chunk.state = BatchChunkState.done);
        await Future.delayed(const Duration(milliseconds: 350));
      }

      // 3) Finalize (safe non-rollover speed in terminal prompt)
      setState(() => _batchStatus = 'SHA-256 검증 및 압축 해제 명령 전송 중...');
      final finOk = await _ctrl.sendAsciiScript(
        plan.finalizeCommand,
        pressMs: _speed.pressMs < 6 ? 6 : _speed.pressMs,
        gapMs: _speed.gapMs < 8 ? 8 : _speed.gapMs,
        enterGapMs: _speed.enterGapMs,
        rollover: false,
        ensureEnglish: false,
      );

      if (!finOk) {
        setState(() => _batchError = '마무리 명령 전송이 중단되었습니다. "압축 해제만 재실행"을 눌러주세요.');
        return;
      }

      setState(() {
        _finalized = true;
        final elapsed = DateTime.now().difference(startedAt);
        _batchStatus =
            '[$startLabel 시작 · 총 ${HangulHidEncoder.formatDurationKo(elapsed)} 소요] 전송 완료! PC 터미널에서 "OK_EXTRACTED: ${plan.outputDir}" 메시지를 확인하세요.';
      });
    } finally {
      if (mounted) {
        setState(() => _runningBatch = false);
      }
    }
  }

  Future<void> _resendSingleChunk(BatchChunk chunk) async {
    if (!_ctrl.isConnected || _runningBatch) return;
    setState(() {
      _runningBatch = true;
      _batchError = null;
      chunk.state = BatchChunkState.sending;
      _batchStatus = '청크 #${chunk.index} 단독 재전송 중...';
    });
    try {
      final bool ok;
      if (chunk.popupSetupCommand != null && chunk.popupPayload != null) {
        ok = await _ctrl.sendTwoStageAsciiScript(
          stage1Command: chunk.popupSetupCommand!,
          stageDelayMs: chunk.popupDelayMs,
          stage2BurstPayload: chunk.popupPayload!,
          burstPressMs: _speed.pressMs,
          burstGapMs: _speed.gapMs,
          burstEnterGapMs: _speed.enterGapMs,
          rollover: _speed.rollover,
          ensureEnglish: true,
        );
      } else {
        ok = await _ctrl.sendAsciiScript(
          chunk.command,
          pressMs: _speed.pressMs,
          gapMs: _speed.gapMs,
          enterGapMs: _speed.enterGapMs,
          rollover: _speed.rollover,
          ensureEnglish: true,
        );
      }
      setState(() {
        chunk.state = ok ? BatchChunkState.done : BatchChunkState.failed;
        _batchStatus =
            ok ? '청크 #${chunk.index} 재전송 완료!' : null;
        if (!ok) _batchError = '청크 #${chunk.index} 재전송 실패';
      });
    } finally {
      if (mounted) setState(() => _runningBatch = false);
    }
  }

  Future<void> _runFinalizeOnly() async {
    final plan = _plan;
    if (plan == null || !_ctrl.isConnected || _runningBatch) return;
    setState(() {
      _runningBatch = true;
      _batchError = null;
      _batchStatus = 'SHA-256 검증 및 압축 해제 명령 재실행 중...';
    });
    try {
      final ok = await _ctrl.sendAsciiScript(
        plan.finalizeCommand,
        pressMs: _speed.pressMs < 6 ? 6 : _speed.pressMs,
        gapMs: _speed.gapMs < 8 ? 8 : _speed.gapMs,
        enterGapMs: _speed.enterGapMs,
        rollover: false,
        ensureEnglish: true,
      );
      setState(() {
        _finalized = ok;
        _batchStatus = ok
            ? '검증 및 압축 해제 명령 완료! (폴더: ${plan.outputDir})'
            : null;
        if (!ok) _batchError = '마무리 명령 전송이 중단되었습니다.';
      });
    } finally {
      if (mounted) setState(() => _runningBatch = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final plan = _plan;
    final doneChunks =
        plan?.chunks.where((c) => c.state == BatchChunkState.done).length ?? 0;
    final hasPartialProgress =
        plan != null && (doneChunks > 0 || _initSent) && !_finalized;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        _buildGuideCard(cs),
        const SizedBox(height: 12),
        _buildPickerCard(cs),
        if (_batchError != null) ...[
          const SizedBox(height: 12),
          _banner(_batchError!, true, cs),
        ],
        if (_batchStatus != null) ...[
          const SizedBox(height: 12),
          _banner(_batchStatus!, false, cs),
        ],
        if (_files.isNotEmpty) ...[
          const SizedBox(height: 12),
          _buildFilesCard(cs),
        ],
        if (plan != null) ...[
          const SizedBox(height: 12),
          _buildShellAndSpeedCard(cs, plan),
          const SizedBox(height: 12),
          _buildExecutionCard(cs, plan, doneChunks, hasPartialProgress),
        ],
      ],
    );
  }

  Widget _banner(String msg, bool isError, ColorScheme cs) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: isError ? cs.errorContainer : cs.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            isError ? Icons.error_outline : Icons.info_outline,
            size: 18,
            color: isError ? cs.onErrorContainer : cs.onSecondaryContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              msg,
              style: TextStyle(
                fontSize: 13,
                color: isError ? cs.onErrorContainer : cs.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGuideCard(ColorScheme cs) {
    return Card(
      elevation: 0,
      color: cs.primaryContainer.withValues(alpha: 0.45),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.terminal, color: cs.primary, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'ZIP 또는 여러 파일을 최대 압축 → Base64 순수 ASCII로 변환해 PC 터미널에서 일괄 생성합니다. '
                '전송 전 PC에서 대상 폴더의 터미널(PowerShell / CMD / Terminal)에 커서를 두세요.',
                style: TextStyle(fontSize: 12.5, color: cs.onSurface),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPickerCard(ColorScheme cs) {
    return Card(
      elevation: 0,
      color: cs.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '1. 전송할 파일 선택',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _runningBatch ? null : _pickZipFile,
                    icon: const Icon(Icons.folder_zip_outlined),
                    label: const Text('ZIP 파일 열기'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _runningBatch ? null : _pickMultipleFiles,
                    icon: const Icon(Icons.file_copy_outlined),
                    label: const Text('파일 여러 개 선택'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilesCard(ColorScheme cs) {
    final selectedFiles = _files.where((f) => f.selected).toList();
    final selectedCount = selectedFiles.length;
    final selectedBytes =
        selectedFiles.fold<int>(0, (sum, f) => sum + f.size);
    final mediaCount = _files.where((f) => f.isMediaOrBinary).length;

    return Card(
      elevation: 0,
      color: cs.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '포함된 파일 ($selectedCount / ${_files.length}개 · ${BatchTransferBuilder.formatBytes(selectedBytes)})',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13.5,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.code, size: 15),
                  label: Text(
                    mediaCount > 0
                        ? '코드만 선택 (미디어·바이너리 $mediaCount개 제외)'
                        : '코드만 선택',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  onPressed: _runningBatch
                      ? null
                      : () {
                          for (final f in _files) {
                            f.selected = !f.isBloat && !f.isMediaOrBinary;
                          }
                          _rebuildPlan();
                        },
                ),
                ActionChip(
                  avatar: Icon(
                    _sortBySize ? Icons.sort : Icons.sort_by_alpha,
                    size: 15,
                  ),
                  label: Text(
                    _sortBySize ? '용량 큰 순' : '이름순',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  onPressed: _runningBatch
                      ? null
                      : () {
                          setState(() {
                            _sortBySize = !_sortBySize;
                            _applyFileSort();
                          });
                        },
                ),
                ActionChip(
                  label: Text(
                    _files.every((f) => f.selected) ? '전체 해제' : '전체 선택',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  onPressed: _runningBatch
                      ? null
                      : () {
                          final allSelected =
                              _files.every((f) => f.selected);
                          for (final f in _files) {
                            f.selected = !allSelected;
                          }
                          _rebuildPlan();
                        },
                ),
              ],
            ),
            const SizedBox(height: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _files.length,
                itemBuilder: (ctx, idx) {
                  final f = _files[idx];
                  final sharePct = (f.selected && selectedBytes > 0)
                      ? ' (${(f.size * 100 / selectedBytes).toStringAsFixed(0)}%)'
                      : '';
                  final tag = f.isBloat
                      ? ' · [빌드/의존성]'
                      : f.isMediaOrBinary
                          ? ' · [미디어/바이너리]'
                          : '';
                  return CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: f.selected,
                    onChanged: _runningBatch
                        ? null
                        : (v) {
                            f.selected = v ?? false;
                            _rebuildPlan();
                          },
                    title: Text(
                      f.path,
                      style: const TextStyle(fontSize: 12.5),
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${BatchTransferBuilder.formatBytes(f.size)}$sharePct$tag',
                      style: TextStyle(
                        fontSize: 11,
                        color: (f.isBloat || f.isMediaOrBinary)
                            ? cs.tertiary
                            : cs.onSurfaceVariant,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildShellAndSpeedCard(ColorScheme cs, BatchPlan plan) {
    final totalEta = _estimateTotalPlanDuration(plan);
    final pct = (plan.compressionRatio * 100).toStringAsFixed(0);

    return Card(
      elevation: 0,
      color: cs.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '2. 대상 터미널 & 압축/속도 설정',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<BatchShell>(
              key: ValueKey(_shell),
              initialValue: _shell,
              decoration: const InputDecoration(
                labelText: '대상 PC 터미널 종류',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: BatchShell.values
                  .map(
                    (s) => DropdownMenuItem(
                      value: s,
                      child: Text('${s.label} — ${s.subtitle}',
                          style: const TextStyle(fontSize: 13)),
                    ),
                  )
                  .toList(),
              onChanged: _runningBatch
                  ? null
                  : (v) {
                      if (v != null) {
                        _shell = v;
                        _rebuildPlan();
                      }
                    },
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _dirController,
              enabled: !_runningBatch,
              onChanged: (_) => _rebuildPlan(),
              decoration: const InputDecoration(
                labelText: 'PC에 생성될 폴더명 (영문/숫자)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            if (_shell == BatchShell.windowsPowerShell) ...[
              Container(
                decoration: BoxDecoration(
                  color: _useVendorHid && _ctrl.supportsVendorHid
                      ? cs.primaryContainer.withValues(alpha: 0.45)
                      : cs.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  children: [
                    SwitchListTile(
                      dense: true,
                      value: _useVendorHid,
                      onChanged: _runningBatch
                          ? null
                          : (v) => setState(() => _useVendorHid = v),
                      title: const Text(
                        '초고속 Vendor HID 모드 (단방향 IN-Only · ~13KB/s)',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                      subtitle: Text(
                        _ctrl.supportsVendorHid
                            ? '동글 지원됨 · Output=0 읽기 전용(IN-Only) 단방향 바이너리 전송 (차단 PC에서는 끄기)'
                            : (_ctrl.isConnected
                                ? '동글에 v0.6.0+ 펌웨어 업데이트 시 활성화됩니다 (현재는 순수 키보드 모드로 동작)'
                                : '동글 연결 후 자동 감지됩니다 (보안 차단 PC에서는 끄고 순수 키보드 사용)'),
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                    if (_useVendorHid)
                      CheckboxListTile(
                        dense: true,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: _vendorHidLoadedInShell,
                        onChanged: _runningBatch
                            ? null
                            : (v) => setState(
                                () => _vendorHidLoadedInShell = v ?? false),
                        title: const Text(
                          '같은 PowerShell 창에 수신기 이미 로드됨 (2번째 전송부터 ~5초 컷)',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
            const Text('전송 속도 (순수 키보드 모드용)', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: BatchSpeedProfile.presets.map((p) {
                return ChoiceChip(
                  label: Text('${p.name} (${p.subtitle})'),
                  selected: _speed == p,
                  onSelected: _runningBatch
                      ? null
                      : (_) => setState(() => _speed = p),
                );
              }).toList(),
            ),
            const SizedBox(height: 10),
            const Text('청크 분할 단위 (이어받기 단위)', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                (label: '보통 (4.8KB)', size: 4800),
                (label: '크게 (9.6KB)', size: 9600),
                (label: '초대형 (14.4KB)', size: 14400),
              ].map((opt) {
                return ChoiceChip(
                  label: Text(opt.label),
                  selected: _chunkSizeChars == opt.size,
                  onSelected: _runningBatch
                      ? null
                      : (_) {
                          _chunkSizeChars = opt.size;
                          _rebuildPlan();
                        },
                );
              }).toList(),
            ),
            const Divider(height: 22),
            Row(
              children: [
                Icon(Icons.analytics_outlined, size: 18, color: cs.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '원본 ${BatchTransferBuilder.formatBytes(plan.originalBytes)} → '
                    '${plan.archiveFormat} ${BatchTransferBuilder.formatBytes(plan.compressedBytes)} ($pct%) · '
                    '${plan.encodingLabel} · 청크 ${plan.chunks.length}개 · '
                    '예상 ${HangulHidEncoder.formatDurationKo(totalEta)}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: cs.primary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'SHA-256: ${plan.sha256Hex.substring(0, 16)}...',
              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExecutionCard(
    ColorScheme cs,
    BatchPlan plan,
    int doneChunks,
    bool hasPartialProgress,
  ) {
    final canStart = _ctrl.isConnected && !_runningBatch && !_ctrl.isSending;
    final remainingEta = _estimateRemainingPlanDuration(plan);

    return Card(
      elevation: 0,
      color: cs.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '3. 배치 전송 실행 ($doneChunks / ${plan.chunks.length} 청크 완료)',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                ),
                if (_runningBatch)
                  TextButton.icon(
                    onPressed: widget.onEnterDimMode,
                    icon: const Icon(Icons.dark_mode_outlined, size: 16),
                    label: const Text('절전 화면'),
                  ),
              ],
            ),
            if (_runningBatch ||
                _ctrl.isVendorHidStreaming ||
                _ctrl.status.burstUsed > 0) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: _ctrl.overallTypingProgress),
              const SizedBox(height: 4),
              Text(
                () {
                  final elapsedPrefix = _transferStartedAt == null
                      ? ''
                      : '[시작 ${_formatClock(_transferStartedAt!)} · 경과 ${HangulHidEncoder.formatDurationKo(DateTime.now().difference(_transferStartedAt!))}] ';
                  if (_ctrl.isVendorHidStreaming) {
                    final delivered = BatchTransferBuilder.formatBytes(
                      _ctrl.vendorHidDeliveredBytes,
                    );
                    final total = BatchTransferBuilder.formatBytes(
                      _ctrl.vendorHidTotalBytes,
                    );
                    if (_ctrl.isWaitingForVendorPeer) {
                      return '${elapsedPrefix}PC 수신기 준비 중... (버퍼 적재 ${BatchTransferBuilder.formatBytes(_ctrl.vendorHidSentBytes)} / $total)';
                    }
                    final speedStr = LiveThroughputTracker.formatSpeed(
                      _ctrl.liveBytesPerSec,
                    );
                    final etaStr = HangulHidEncoder.formatDurationKo(
                      _ctrl.estimatedRemainingDuration,
                    );
                    return '$elapsedPrefix초고속 스트리밍 중 · $speedStr · $delivered / $total · 남은 약 $etaStr';
                  }
                  return _ctrl.status.burstUsed > 0
                      ? '$elapsedPrefix동글 단독 타이핑 중... 남은 ${HangulHidEncoder.formatDurationKo(_ctrl.estimatedRemainingDuration)} (잔여 ${_ctrl.status.burstUsed}자)'
                      : '$elapsedPrefix남은 전체 예상: ${HangulHidEncoder.formatDurationKo(remainingEta)} (대기 ${_ctrl.status.totalPendingKeys}키)';
                }(),
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
            ],
            const SizedBox(height: 12),
            if (_useVendorHid &&
                _ctrl.supportsVendorHid &&
                plan.vendorHidReceiverScript != null) ...[
              FilledButton.icon(
                onPressed: canStart ? _runVendorHidTransfer : null,
                icon: const Icon(Icons.rocket_launch),
                label: Text(
                  '초고속 Vendor HID 전송 (${BatchTransferBuilder.formatBytes(plan.compressedBytes)} · 약 ${HangulHidEncoder.formatDurationKo(_estimateVendorHidDuration(plan))})',
                ),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
              const SizedBox(height: 8),
            ],
            if (_ctrl.supportsAsciiBurst && plan.fitsInDongleSpool) ...[
              FilledButton.icon(
                onPressed: canStart ? _runAutonomousSpool : null,
                icon: const Icon(Icons.bolt),
                label: Text(
                  '동글 64KB 스풀 고속 전송 (폰 화면 꺼도 완주 · ${HangulHidEncoder.formatDurationKo(_estimateTotalPlanDuration(plan))})',
                ),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 13),
                ),
              ),
              const SizedBox(height: 8),
            ],
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed:
                        canStart ? () => _runBatch(resumeOnly: false) : null,
                    icon: const Icon(Icons.play_arrow),
                    label: Text(
                      '청크 순차 전송 (${HangulHidEncoder.formatDurationKo(_estimateTotalPlanDuration(plan))})',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _ctrl.isConnected &&
                          (_runningBatch || _ctrl.status.queueBusy)
                      ? _ctrl.abortTyping
                      : null,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('중단'),
                  style: FilledButton.styleFrom(
                    backgroundColor: cs.error,
                    foregroundColor: cs.onError,
                  ),
                ),
              ],
            ),
            if (hasPartialProgress) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed:
                          canStart ? () => _runBatch(resumeOnly: true) : null,
                      icon: const Icon(Icons.fast_forward),
                      label: Text(
                        '미완료 청크부터 이어서 전송 (${HangulHidEncoder.formatDurationKo(remainingEta)})',
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (doneChunks == plan.chunks.length) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: canStart ? _runFinalizeOnly : null,
                icon: const Icon(Icons.verified_outlined),
                label: const Text('SHA-256 검증 & 압축 해제만 재실행'),
              ),
            ],
            const Divider(height: 20),
            Builder(
              builder: (context) {
                final failedChunks = plan.chunks
                    .where((c) => c.state == BatchChunkState.failed)
                    .length;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => setState(
                          () => _showChunkChips = !_showChunkChips),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            vertical: 6, horizontal: 2),
                        child: Row(
                          children: [
                            Icon(
                              _showChunkChips
                                  ? Icons.expand_less
                                  : Icons.expand_more,
                              size: 18,
                              color: cs.onSurfaceVariant,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '청크 개별 목록 ($doneChunks/${plan.chunks.length} 완료'
                                '${failedChunks > 0 ? ' · 실패 $failedChunks' : ''})',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: failedChunks > 0
                                      ? cs.error
                                      : cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Text(
                              _showChunkChips ? '접기' : '펼치기',
                              style: TextStyle(
                                fontSize: 12,
                                color: cs.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_showChunkChips) ...[
                      const SizedBox(height: 6),
                      if (plan.chunks.length <= 30)
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: plan.chunks.map((c) {
                            final (icon, color) = switch (c.state) {
                              BatchChunkState.done =>
                                (Icons.check_circle, Colors.green),
                              BatchChunkState.sending =>
                                (Icons.sync, cs.primary),
                              BatchChunkState.failed =>
                                (Icons.error, cs.error),
                              BatchChunkState.pending =>
                                (Icons.hourglass_empty, cs.outline),
                            };
                            return ActionChip(
                              avatar: Icon(icon, size: 16, color: color),
                              label: Text('#${c.index}'),
                              tooltip: '탭하여 청크 #${c.index}만 단독 재전송',
                              onPressed: canStart
                                  ? () => _resendSingleChunk(c)
                                  : null,
                            );
                          }).toList(),
                        )
                      else
                        SizedBox(
                          height: 180,
                          child: GridView.builder(
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 86,
                              mainAxisExtent: 34,
                              crossAxisSpacing: 6,
                              mainAxisSpacing: 6,
                            ),
                            itemCount: plan.chunks.length,
                            itemBuilder: (ctx, idx) {
                              final c = plan.chunks[idx];
                              final (icon, color) = switch (c.state) {
                                BatchChunkState.done =>
                                  (Icons.check_circle, Colors.green),
                                BatchChunkState.sending =>
                                  (Icons.sync, cs.primary),
                                BatchChunkState.failed =>
                                  (Icons.error, cs.error),
                                BatchChunkState.pending =>
                                  (Icons.hourglass_empty, cs.outline),
                              };
                              return OutlinedButton.icon(
                                onPressed: canStart
                                    ? () => _resendSingleChunk(c)
                                    : null,
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  visualDensity: VisualDensity.compact,
                                ),
                                icon: Icon(icon, size: 14, color: color),
                                label: Text(
                                  '#${c.index}',
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                              );
                            },
                          ),
                        ),
                    ],
                  ],
                );
              },
            ),
            const SizedBox(height: 4),
            TextButton.icon(
              onPressed: () =>
                  setState(() => _showCommandPreview = !_showCommandPreview),
              icon: Icon(
                _showCommandPreview ? Icons.expand_less : Icons.expand_more,
              ),
              label: const Text('실행 명령어 미리보기'),
            ),
            if (_showCommandPreview)
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: cs.surface,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SelectableText(
                  '--- INIT ---\n${plan.initCommand}\n'
                  '--- CHUNK #1 (of ${plan.chunks.length}) ---\n'
                  '${plan.chunks.first.command.substring(0, plan.chunks.first.command.length.clamp(0, 260))}...\n\n'
                  '--- FINALIZE ---\n${plan.finalizeCommand}',
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

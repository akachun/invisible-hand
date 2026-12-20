import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../batch/batch_transfer.dart';
import '../ble/dongle_controller.dart';
import '../protocol/hangul_encoder.dart';
import '../protocol/hid_protocol.dart';
import 'batch_tab.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.controller});

  final DongleController controller;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final TextEditingController _textController = TextEditingController();
  bool _showAdvanced = false;
  String _clipboardPreviewText = '';
  int _tabIndex = 0;
  bool _dimMode = false;

  DongleController get _ctrl => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ctrl.addListener(_onControllerChanged);
    _refreshClipboardEstimate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ctrl.removeListener(_onControllerChanged);
    _textController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshClipboardEstimate();
      _ctrl.refreshStatus();
    }
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshClipboardEstimate() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text ?? '';
      if (mounted && text != _clipboardPreviewText) {
        setState(() => _clipboardPreviewText = text);
      }
    } catch (_) {
      // Ignore clipboard read errors when clipboard contains non-text content
    }
  }

  Future<void> _loadClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    _clipboardPreviewText = text;
    if (text.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('클립보드가 비어 있습니다.')),
      );
      setState(() {});
      return;
    }
    _textController.text = text;
    _textController.selection = TextSelection.fromPosition(
      TextPosition(offset: text.length),
    );
    setState(() {});
  }

  Future<void> _sendClipboardNow() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    _clipboardPreviewText = text;
    if (text.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('클립보드가 비어 있습니다.')),
      );
      setState(() {});
      return;
    }
    _textController.text = text;
    setState(() {});
    await _ctrl.sendText(text);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final busy = _ctrl.isSending || _ctrl.status.queueBusy;

    return Stack(
      children: [
        Scaffold(
          appBar: AppBar(
            title: const Text('Invisible Hand'),
            centerTitle: false,
            actions: [
              if (_tabIndex == 1)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ActionChip(
                    avatar: Icon(
                      _ctrl.isConnected
                          ? Icons.bluetooth_connected
                          : Icons.bluetooth_disabled,
                      size: 16,
                      color: _ctrl.isConnected ? Colors.green : colorScheme.outline,
                    ),
                    label: Text(
                      _ctrl.isConnected ? '연결됨' : '미연결',
                      style: const TextStyle(fontSize: 12),
                    ),
                    onPressed: () => setState(() => _tabIndex = 0),
                  ),
                ),
              if (_ctrl.isConnected && _tabIndex == 0)
                TextButton.icon(
                  onPressed: _ctrl.disconnect,
                  icon: const Icon(Icons.bluetooth_disabled, size: 18),
                  label: const Text('해제'),
                ),
            ],
          ),
          body: SafeArea(
            child: IndexedStack(
              index: _tabIndex,
              children: [
                ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                  children: [
                    _buildConnectionCard(colorScheme),
                    const SizedBox(height: 12),
                    if (_ctrl.lastError != null)
                      _buildBanner(_ctrl.lastError!, true),
                    if (_ctrl.infoMessage != null)
                      _buildBanner(_ctrl.infoMessage!, false),
                    _buildTypingCard(colorScheme, busy),
                    const SizedBox(height: 12),
                    _buildQuickKeysCard(colorScheme),
                    const SizedBox(height: 12),
                    _buildSettingsCard(colorScheme),
                  ],
                ),
                BatchTransferTab(
                  controller: _ctrl,
                  onEnterDimMode: () => setState(() => _dimMode = true),
                ),
              ],
            ),
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tabIndex,
            onDestinationSelected: (i) => setState(() => _tabIndex = i),
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.keyboard_outlined),
                selectedIcon: Icon(Icons.keyboard),
                label: '텍스트 · 클립보드',
              ),
              NavigationDestination(
                icon: Icon(Icons.folder_zip_outlined),
                selectedIcon: Icon(Icons.folder_zip),
                label: 'ZIP 배치 전송',
              ),
            ],
          ),
        ),
        if (_dimMode) _buildOledDimOverlay(busy),
      ],
    );
  }

  Widget _buildOledDimOverlay(bool busy) {
    final remaining = _ctrl.estimatedRemainingDuration;
    return Material(
      color: Colors.black,
      child: SafeArea(
        child: InkWell(
          onDoubleTap: () => setState(() => _dimMode = false),
          child: SizedBox.expand(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(
                    Icons.bedtime_outlined,
                    color: Colors.white38,
                    size: 40,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    busy ? 'OLED 절전 전송 모드 (화면 유지 중)' : '전송 완료',
                    style: const TextStyle(
                      color: Colors.white60,
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (busy) ...[
                    LinearProgressIndicator(
                      value: _ctrl.overallTypingProgress,
                      backgroundColor: Colors.white12,
                      color: Colors.white54,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      () {
                        if (_ctrl.isVendorHidStreaming) {
                          final speed = LiveThroughputTracker.formatSpeed(
                            _ctrl.liveBytesPerSec,
                          );
                          final done = BatchTransferBuilder.formatBytes(
                            _ctrl.vendorHidDeliveredBytes,
                          );
                          final total = BatchTransferBuilder.formatBytes(
                            _ctrl.vendorHidTotalBytes,
                          );
                          return remaining > Duration.zero
                              ? '$speed · $done / $total · 남은 약 ${HangulHidEncoder.formatDurationKo(remaining)}'
                              : '바이너리 스트리밍 마무리 중... ($done / $total)';
                        }
                        return remaining > Duration.zero
                            ? '남은 시간 ${HangulHidEncoder.formatDurationKo(remaining)} · 대기 ${_ctrl.status.queueUsed}키'
                            : '타이핑 마무리 중...';
                      }(),
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 13,
                      ),
                    ),
                  ],
                  const SizedBox(height: 40),
                  OutlinedButton(
                    onPressed: () => setState(() => _dimMode = false),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white54,
                      side: const BorderSide(color: Colors.white24),
                    ),
                    child: const Text('일반 화면으로 복귀'),
                  ),
                  if (busy) ...[
                    const SizedBox(height: 16),
                    TextButton(
                      onPressed: () async {
                        await _ctrl.abortTyping();
                        if (mounted) setState(() => _dimMode = false);
                      },
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.redAccent.withValues(alpha: 0.7),
                      ),
                      child: const Text('전송 즉시 중단'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBanner(String text, bool isError) {
    final bg = isError
        ? Theme.of(context).colorScheme.errorContainer
        : Theme.of(context).colorScheme.secondaryContainer;
    final fg = isError
        ? Theme.of(context).colorScheme.onErrorContainer
        : Theme.of(context).colorScheme.onSecondaryContainer;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            isError ? Icons.error_outline : Icons.info_outline,
            color: fg,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: fg, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showRenameDongleDialog(
    String remoteId,
    String fallbackName,
  ) async {
    final currentAlias = _ctrl.aliasForDongle(remoteId) ?? '';
    final textCtrl = TextEditingController(text: currentAlias);

    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('동글 별명 설정'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'ID: $remoteId',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(ctx).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: textCtrl,
              autofocus: true,
              decoration: InputDecoration(
                hintText: '예: 회사 Windows 동글, 집 Mac 동글',
                labelText: '별명 (비우면 기본 이름 사용)',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: textCtrl.clear,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(textCtrl.text),
            child: const Text('저장'),
          ),
        ],
      ),
    );

    textCtrl.dispose();
    if (result != null) {
      await _ctrl.setDongleAlias(remoteId, result);
    }
  }

  Widget _buildConnectionCard(ColorScheme cs) {
    final phase = _ctrl.phase;
    final connected = _ctrl.isConnected;
    final connectedId = _ctrl.device?.remoteId.str;
    final connectedName = connectedId != null
        ? _ctrl.displayNameForDongle(
            connectedId,
            _ctrl.device?.platformName ?? IhProtocol.deviceName,
          )
        : IhProtocol.deviceName;

    final (statusText, statusColor, statusIcon) = switch (phase) {
      ConnectionPhase.connected => (
          '동글 연결됨 ($connectedName)',
          Colors.green,
          Icons.bluetooth_connected,
        ),
      ConnectionPhase.scanning => (
          'InvisibleHand 동글 검색 중...',
          cs.primary,
          Icons.bluetooth_searching,
        ),
      ConnectionPhase.connecting => (
          '동글에 연결 / 페어링 중...',
          Colors.orange,
          Icons.sync,
        ),
      ConnectionPhase.disconnected => (
          '연결된 동글 없음',
          cs.outline,
          Icons.bluetooth_disabled,
        ),
    };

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
                Icon(statusIcon, color: statusColor),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    statusText,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                    ),
                  ),
                ),
                if (connected && connectedId != null)
                  IconButton(
                    tooltip: '동글 별명 설정',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _showRenameDongleDialog(
                      connectedId,
                      _ctrl.device?.platformName ?? IhProtocol.deviceName,
                    ),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                  ),
                if (!connected)
                  FilledButton.tonal(
                    onPressed: phase == ConnectionPhase.scanning
                        ? _ctrl.stopScan
                        : () => _ctrl.startScan(autoConnectLast: false),
                    child: Text(
                      phase == ConnectionPhase.scanning ? '중지' : '동글 스캔',
                    ),
                  ),
              ],
            ),
            if (connected) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _statusChip(
                    icon: Icons.usb,
                    label: _ctrl.status.usbMounted ? 'PC USB 준비됨' : 'USB 미연결',
                    active: _ctrl.status.usbMounted,
                    activeColor: Colors.green,
                  ),
                  _statusChip(
                    icon: Icons.keyboard_capslock,
                    label: _ctrl.status.capsLock ? 'CapsLock ON' : 'CapsLock OFF',
                    active: _ctrl.status.capsLock,
                    activeColor: Colors.amber.shade800,
                  ),
                  if (_ctrl.status.queueBusy)
                    _statusChip(
                      icon: Icons.keyboard,
                      label: '대기 키 ${_ctrl.status.queueUsed}개',
                      active: true,
                      activeColor: cs.primary,
                    ),
                ],
              ),
            ],
            if (!connected && _ctrl.scanResults.isNotEmpty) ...[
              const Divider(height: 20),
              ..._ctrl.scanResults.map((item) {
                final remoteId = item.device.remoteId.str;
                final displayName =
                    _ctrl.displayNameForDongle(remoteId, item.name);
                final savedOs = _ctrl.savedOsForDongle(remoteId);
                final osBadge =
                    savedOs != null ? ' • ${savedOs.label}' : '';
                return ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.keyboard_alt_outlined),
                  title: Text(
                    displayName,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    '$remoteId • ${item.rssi} dBm$osBadge',
                    style: const TextStyle(fontSize: 12),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: '별명 설정',
                        visualDensity: VisualDensity.compact,
                        onPressed: () =>
                            _showRenameDongleDialog(remoteId, item.name),
                        icon: const Icon(Icons.edit_outlined, size: 18),
                      ),
                      FilledButton(
                        onPressed: phase == ConnectionPhase.connecting
                            ? null
                            : () => _ctrl.connectToDevice(item.device),
                        child: const Text('연결'),
                      ),
                    ],
                  ),
                );
              }),
            ],
          ],
        ),
      ),
    );
  }

  Widget _statusChip({
    required IconData icon,
    required String label,
    required bool active,
    required Color activeColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: active ? activeColor.withValues(alpha: 0.14) : Colors.black12,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: active ? activeColor : Colors.black54),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: active ? activeColor : Colors.black54,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTypingCard(ColorScheme cs, bool busy) {
    final canSend = _ctrl.isConnected && !_ctrl.isSending;
    final clipEstimate = _clipboardPreviewText.isNotEmpty
        ? _ctrl.estimateText(_clipboardPreviewText)
        : null;
    final editorText = _textController.text;
    final editorEstimate =
        editorText.isNotEmpty ? _ctrl.estimateText(editorText) : null;
    final remaining = _ctrl.estimatedRemainingDuration;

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
                  child: FilledButton.icon(
                    onPressed: canSend ? _sendClipboardNow : null,
                    icon: const Icon(Icons.content_paste_go),
                    label: const Text('클립보드 즉시 전송'),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: _loadClipboard,
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 14,
                    ),
                  ),
                  child: const Text('불러오기'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(Icons.schedule, size: 15, color: cs.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      clipEstimate != null
                          ? '클립보드: ${_clipboardPreviewText.length}자 (${clipEstimate.ops.length}키) · 예상 ${HangulHidEncoder.formatDurationKo(clipEstimate.estimatedDuration)}'
                          : '클립보드 텍스트 없음 (복사 후 새로고침)',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  InkWell(
                    onTap: _refreshClipboardEstimate,
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.refresh,
                        size: 16,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _textController,
              maxLines: 5,
              minLines: 3,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: '전송할 한글/영문/기호 텍스트를 입력하거나 클립보드에서 불러오세요...',
                filled: true,
                fillColor: cs.surface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                suffixIcon: editorText.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _textController.clear();
                          setState(() {});
                        },
                      )
                    : null,
              ),
            ),
            if (editorEstimate != null) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.timer_outlined, size: 14, color: cs.primary),
                  const SizedBox(width: 5),
                  Text(
                    '불러온 텍스트: ${editorText.length}자 (${editorEstimate.ops.length}키) · 예상 소요 ${HangulHidEncoder.formatDurationKo(editorEstimate.estimatedDuration)}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: cs.primary,
                    ),
                  ),
                ],
              ),
            ],
            if (busy) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: _ctrl.overallTypingProgress),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      remaining > Duration.zero
                          ? '타이핑 진행 중... 남은 시간 ${HangulHidEncoder.formatDurationKo(remaining)} (동글 대기 ${_ctrl.status.queueUsed}키)'
                          : '타이핑 마무리 중...',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => setState(() => _dimMode = true),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.dark_mode_outlined, size: 15),
                    label: const Text('절전 화면', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: canSend && editorText.isNotEmpty
                        ? () => _ctrl.sendText(editorText)
                        : null,
                    icon: const Icon(Icons.keyboard_return),
                    label: Text(
                      editorEstimate != null
                          ? '전송 (${HangulHidEncoder.formatDurationKo(editorEstimate.estimatedDuration)})'
                          : '입력 텍스트 전송',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed:
                      _ctrl.isConnected && busy ? _ctrl.abortTyping : null,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('중단'),
                  style: FilledButton.styleFrom(
                    backgroundColor: cs.error,
                    foregroundColor: cs.onError,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickKeysCard(ColorScheme cs) {
    final enabled = _ctrl.isConnected;
    return Card(
      elevation: 0,
      color: cs.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '빠른 특수키',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _quickKeyBtn(
                  '한/영',
                  enabled
                      ? () => _ctrl.sendQuickKey(
                            _ctrl.imeSwitchKey.modifier,
                            _ctrl.imeSwitchKey.usageId,
                            gapMs: _ctrl.imeGapMs,
                          )
                      : null,
                ),
                _quickKeyBtn(
                  'Enter',
                  enabled
                      ? () => _ctrl.sendQuickKey(0, IhProtocol.keyEnter)
                      : null,
                ),
                _quickKeyBtn(
                  'Tab',
                  enabled
                      ? () => _ctrl.sendQuickKey(0, IhProtocol.keyTab)
                      : null,
                ),
                _quickKeyBtn(
                  'Backspace',
                  enabled
                      ? () => _ctrl.sendQuickKey(0, IhProtocol.keyBackspace)
                      : null,
                ),
                _quickKeyBtn(
                  'Esc',
                  enabled
                      ? () => _ctrl.sendQuickKey(0, IhProtocol.keyEscape)
                      : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _quickKeyBtn(String label, VoidCallback? onPressed) {
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
      child: Text(label),
    );
  }

  Widget _buildSettingsCard(ColorScheme cs) {
    return Card(
      elevation: 0,
      color: cs.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'PC 환경 및 타이핑 속도',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const SizedBox(width: 82, child: Text('대상 PC OS')),
                Expanded(
                  child: SegmentedButton<TargetOs>(
                    segments: TargetOs.values
                        .map((o) => ButtonSegment(value: o, label: Text(o.label)))
                        .toList(),
                    selected: {_ctrl.targetOs},
                    onSelectionChanged: (s) => _ctrl.setTargetOs(s.first),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                const SizedBox(width: 82, child: Text('PC 현재 IME')),
                Expanded(
                  child: SegmentedButton<ImeMode>(
                    segments: ImeMode.values
                        .map((m) => ButtonSegment(value: m, label: Text(m.label)))
                        .toList(),
                    selected: {_ctrl.initialIme},
                    onSelectionChanged: (s) => _ctrl.setInitialIme(s.first),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Text('타이핑 속도 프리셋', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: TypingProfile.presets.map((p) {
                final selected =
                    _ctrl.pressMs == p.pressMs && _ctrl.gapMs == p.gapMs;
                return ChoiceChip(
                  label: Text('${p.name} (${p.pressMs}/${p.gapMs}ms)'),
                  selected: selected,
                  onSelected: (_) => _ctrl.applyProfile(p),
                );
              }).toList(),
            ),
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: () => setState(() => _showAdvanced = !_showAdvanced),
              icon: Icon(
                _showAdvanced ? Icons.expand_less : Icons.expand_more,
              ),
              label: const Text('세부 설정 (한/영 키 · 딜레이 슬라이더)'),
            ),
            if (_showAdvanced) ...[
              const Divider(),
              DropdownButtonFormField<ImeSwitchKey>(
                key: ValueKey('${_ctrl.targetOs.name}_${_ctrl.imeSwitchKey.name}'),
                initialValue: _ctrl.imeSwitchKey,
                decoration: InputDecoration(
                  labelText: '${_ctrl.targetOs.label} 한/영 전환 단축키',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                items: ImeSwitchKey.values
                    .map(
                      (k) => DropdownMenuItem(
                        value: k,
                        child: Text(k.label),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v != null) _ctrl.setImeSwitchKey(v);
                },
              ),
              const SizedBox(height: 10),
              Text('키 누름 시간: ${_ctrl.pressMs} ms'),
              Slider(
                min: 5,
                max: 50,
                divisions: 45,
                value: _ctrl.pressMs.toDouble(),
                onChanged: (v) => _ctrl.setCustomDelays(pressMs: v.round()),
              ),
              Text('키 입력 간격: ${_ctrl.gapMs} ms'),
              Slider(
                min: 5,
                max: 80,
                divisions: 75,
                value: _ctrl.gapMs.toDouble(),
                onChanged: (v) => _ctrl.setCustomDelays(gapMs: v.round()),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('전송 중 화면 꺼짐 방지 (Wakelock)'),
                subtitle: const Text('긴 글·배치 전송 중 화면이 잠겨 전송이 중단되는 현상을 방지'),
                value: _ctrl.keepScreenAwake,
                onChanged: _ctrl.setKeepScreenAwake,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('전송 후 원래 한/영 상태로 복귀'),
                value: _ctrl.restoreInitialIme,
                onChanged: _ctrl.setRestoreInitialIme,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('전송 전 CapsLock 자동 해제 (Windows 권장)'),
                subtitle: const Text('macOS는 CapsLock을 한/영 전환으로 쓰므로 끄는 것을 권장'),
                value: _ctrl.ensureCapsOff,
                onChanged: _ctrl.setEnsureCapsOff,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

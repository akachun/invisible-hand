import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ble/dongle_controller.dart';
import '../protocol/hid_protocol.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.controller});

  final DongleController controller;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final TextEditingController _textController = TextEditingController();
  bool _showAdvanced = false;

  DongleController get _ctrl => widget.controller;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onControllerChanged);
    _textController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('클립보드가 비어 있습니다.')),
      );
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
    if (text.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('클립보드가 비어 있습니다.')),
      );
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

    return Scaffold(
      appBar: AppBar(
        title: const Text('Invisible Hand'),
        centerTitle: false,
        actions: [
          if (_ctrl.isConnected)
            TextButton.icon(
              onPressed: _ctrl.disconnect,
              icon: const Icon(Icons.bluetooth_disabled, size: 18),
              label: const Text('해제'),
            ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
            _buildConnectionCard(colorScheme),
            const SizedBox(height: 12),
            if (_ctrl.lastError != null) _buildBanner(_ctrl.lastError!, true),
            if (_ctrl.infoMessage != null)
              _buildBanner(_ctrl.infoMessage!, false),
            _buildTypingCard(colorScheme, busy),
            const SizedBox(height: 12),
            _buildQuickKeysCard(colorScheme),
            const SizedBox(height: 12),
            _buildSettingsCard(colorScheme),
          ],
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

  Widget _buildConnectionCard(ColorScheme cs) {
    final phase = _ctrl.phase;
    final connected = _ctrl.isConnected;

    final (statusText, statusColor, statusIcon) = switch (phase) {
      ConnectionPhase.connected => (
          '동글 연결됨 (${_ctrl.device?.platformName.isNotEmpty == true ? _ctrl.device!.platformName : IhProtocol.deviceName})',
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
              ..._ctrl.scanResults.map(
                (item) => ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.keyboard_alt_outlined),
                  title: Text(item.name),
                  subtitle: Text(
                    '${item.device.remoteId.str}  •  ${item.rssi} dBm',
                    style: const TextStyle(fontSize: 12),
                  ),
                  trailing: FilledButton(
                    onPressed: phase == ConnectionPhase.connecting
                        ? null
                        : () => _ctrl.connectToDevice(item.device),
                    child: const Text('연결'),
                  ),
                ),
              ),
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
                suffixIcon: _textController.text.isNotEmpty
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
            if (_ctrl.isSending) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: _ctrl.sendProgress),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: canSend && _textController.text.isNotEmpty
                        ? () => _ctrl.sendText(_textController.text)
                        : null,
                    icon: const Icon(Icons.keyboard_return),
                    label: Text(
                      '입력 텍스트 전송 (${_textController.text.length}자)',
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
                initialValue: _ctrl.imeSwitchKey,
                decoration: const InputDecoration(
                  labelText: '한/영 전환 단축키',
                  border: OutlineInputBorder(),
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
